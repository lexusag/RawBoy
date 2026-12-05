#include "raw_video_writer.h"

#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <unistd.h>

namespace rbraw {

namespace {
constexpr uint32_t SHADING_KEYFRAME_INTERVAL = 24;  // Re-emit shading every 1 s so random seeks stay cheap.
constexpr uint64_t WRITEBACK_KICK_BYTES = 16ULL * 1024ULL * 1024ULL;
constexpr uint64_t CACHE_KEEP_BEHIND_BYTES = 32ULL * 1024ULL * 1024ULL;
}

RawVideoWriter::RawVideoWriter(int fd, const RbrawFileHeader& header, uint32_t ringCapacity, uint32_t packThreads)
    : fd_(fd),
      header_(header),
      ringCapacity_(std::max(4u, ringCapacity)),
      maxPayloadSize_(maxPayloadBytes(header.cropWidth, header.cropHeight, header.pixelFormat)),
      packThreads_(std::max(1u, std::min(4u, packThreads))) {
    std::memcpy(header_.magic, FILE_MAGIC, sizeof(FILE_MAGIC));
    header_.version = FORMAT_VERSION;
    header_.headerSize = FILE_HEADER_SIZE;
    header_.indexOffset = 0;
    header_.frameCount = 0;
    header_.droppedFrames = 0;

    if (fd_ < 0 || header_.cropWidth == 0 || header_.cropHeight == 0 || (header_.cropWidth % 4u) != 0) {
        ioError_.store(true, std::memory_order_release);
        std::lock_guard<std::mutex> lk(errMu_);
        lastError_ = "Invalid fd or crop geometry (cropWidth must be a multiple of 4)";
        return;
    }

    // Write initial 4 KB file header.
    if (lseek(fd_, 0, SEEK_SET) != 0 || !writeAll(&header_, sizeof(header_))) {
        ioError_.store(true, std::memory_order_release);
        return;
    }
    currentOffset_ = FILE_HEADER_SIZE;
    bytesWritten_.store(FILE_HEADER_SIZE, std::memory_order_relaxed);

    // Preallocate off-heap ring buffer slots. For LOSSLESS10, preallocate ~60% of worst-case so a
    // 60+ frame (~2.5 s) ring fits comfortably in ~350 MB RAM (grows only if a noisy frame needs more).
    const size_t initialSlotBytes = (header_.pixelFormat == PIXEL_LOSSLESS10)
        ? std::min<size_t>(maxPayloadSize_, (static_cast<size_t>(maxPayloadSize_) * 62u) / 100u + 256u * 1024u)
        : static_cast<size_t>(maxPayloadSize_);
    pool_.reserve(ringCapacity_);
    for (uint32_t i = 0; i < ringCapacity_; ++i) {
        auto slot = std::make_unique<Slot>();
        slot->payload.resize(initialSlotBytes);
        freeSlots_.push_back(slot.get());
        pool_.push_back(std::move(slot));
    }

    if (header_.pixelFormat == PIXEL_LOSSLESS10) {
        const uint32_t rowCap = packedRowBytes(header_.cropWidth, PIXEL_PACKED10);
        losslessRowScratch_.resize(static_cast<size_t>(header_.cropHeight) * rowCap);
        losslessRowDesc_.resize(header_.cropHeight);
    }

    // Start helper threads for parallel row-stripe packing (caller handles stripe 0).
    for (uint32_t w = 1; w < packThreads_; ++w) {
        packWorkers_.emplace_back(&RawVideoWriter::packWorkerLoop, this, w);
    }

    open_.store(true, std::memory_order_release);
    writerThread_ = std::thread(&RawVideoWriter::writerLoop, this);
}

RawVideoWriter::~RawVideoWriter() {
    if (open_.load(std::memory_order_acquire)) {
        finish(header_.audioOffsetUs);
    }
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
}

void RawVideoWriter::encodeStripe(const uint8_t* rawPlane, uint32_t rowStrideBytes, uint8_t* dstPayload, uint32_t y0,
                                  uint32_t y1) {
    const uint32_t dstRowBytes = packedRowBytes(header_.cropWidth, header_.pixelFormat);
    if (header_.pixelFormat == PIXEL_LOSSLESS10) {
        for (uint32_t y = y0; y < y1; ++y) {
            const uint8_t* srcRow = rawPlane + static_cast<size_t>(header_.cropY + y) * rowStrideBytes +
                                    static_cast<size_t>(header_.cropX) * 2u;
            uint8_t* dstRow = losslessRowScratch_.data() + static_cast<size_t>(y) * dstRowBytes;
            losslessRowDesc_[y] = encodeLossless10Row(reinterpret_cast<const uint16_t*>(srcRow), dstRow, header_.cropWidth);
        }
    } else if (header_.pixelFormat == PIXEL_PACKED10) {
        for (uint32_t y = y0; y < y1; ++y) {
            const uint8_t* srcRow = rawPlane + static_cast<size_t>(header_.cropY + y) * rowStrideBytes +
                                    static_cast<size_t>(header_.cropX) * 2u;
            uint8_t* dstRow = dstPayload + static_cast<size_t>(y) * dstRowBytes;
            pack10Row(reinterpret_cast<const uint16_t*>(srcRow), dstRow, header_.cropWidth);
        }
    } else {
        for (uint32_t y = y0; y < y1; ++y) {
            const uint8_t* srcRow = rawPlane + static_cast<size_t>(header_.cropY + y) * rowStrideBytes +
                                    static_cast<size_t>(header_.cropX) * 2u;
            uint8_t* dstRow = dstPayload + static_cast<size_t>(y) * dstRowBytes;
            std::memcpy(dstRow, srcRow, dstRowBytes);
        }
    }
}

void RawVideoWriter::packWorkerLoop(uint32_t workerIdx) {
    uint64_t seenGen = 0;
    while (true) {
        PackJob job;
        {
            std::unique_lock<std::mutex> lk(packMu_);
            packStartCv_.wait(lk, [&] { return packShutdown_ || packJob_.generation != seenGen; });
            if (packShutdown_) return;
            job = packJob_;
            seenGen = job.generation;
        }

        const uint32_t h = header_.cropHeight;
        const uint32_t y0 = (h * workerIdx) / packThreads_;
        const uint32_t y1 = (h * (workerIdx + 1)) / packThreads_;
        encodeStripe(job.rawPlane, job.rowStrideBytes, job.dstPayload, y0, y1);

        {
            std::lock_guard<std::mutex> lk(packMu_);
            if (--packRemaining_ == 0) {
                packDoneCv_.notify_one();
            }
        }
    }
}

uint32_t RawVideoWriter::packBands(const uint8_t* rawPlane, uint32_t rowStrideBytes, std::vector<uint8_t>& dstVec) {
    const uint32_t h = header_.cropHeight;
    if (header_.pixelFormat != PIXEL_LOSSLESS10 && dstVec.size() < maxPayloadSize_) {
        dstVec.resize(maxPayloadSize_);
    }

    if (packThreads_ <= 1 || h < 64) {
        encodeStripe(rawPlane, rowStrideBytes, dstVec.data(), 0, h);
    } else {
        {
            std::lock_guard<std::mutex> lk(packMu_);
            packJob_.rawPlane = rawPlane;
            packJob_.rowStrideBytes = rowStrideBytes;
            packJob_.dstPayload = dstVec.data();
            packJob_.generation++;
            packRemaining_ = packThreads_ - 1;
        }
        packStartCv_.notify_all();

        // Caller runs stripe 0.
        encodeStripe(rawPlane, rowStrideBytes, dstVec.data(), 0, h / packThreads_);

        std::unique_lock<std::mutex> lk(packMu_);
        packDoneCv_.wait(lk, [&] { return packRemaining_ == 0; });
    }

    if (header_.pixelFormat != PIXEL_LOSSLESS10) {
        return maxPayloadSize_;
    }

    // Compute exact compressed byte size first and ensure slot buffer can hold it.
    const uint32_t tableBytes = h * static_cast<uint32_t>(sizeof(uint32_t));
    uint32_t totalBytes = tableBytes;
    for (uint32_t y = 0; y < h; ++y) {
        totalBytes += (losslessRowDesc_[y] & 0x7FFFFFFFu);
    }
    if (dstVec.size() < totalBytes) {
        dstVec.resize(totalBytes);
    }

    // Compact row descriptors + compressed rows into one contiguous buffer for a single write().
    uint8_t* dstPayload = dstVec.data();
    std::memcpy(dstPayload, losslessRowDesc_.data(), tableBytes);
    uint32_t pos = tableBytes;
    const uint32_t rowCap = packedRowBytes(header_.cropWidth, PIXEL_PACKED10);
    for (uint32_t y = 0; y < h; ++y) {
        const uint32_t len = losslessRowDesc_[y] & 0x7FFFFFFFu;
        std::memcpy(dstPayload + pos, losslessRowScratch_.data() + static_cast<size_t>(y) * rowCap, len);
        pos += len;
    }
    return pos;
}

bool RawVideoWriter::submitFrame(const uint8_t* rawPlane, uint32_t rawWidth, uint32_t rawHeight,
                                 uint32_t rowStrideBytes, const FrameMetadata& meta) {
    if (!open_.load(std::memory_order_acquire) || ioError_.load(std::memory_order_acquire)) {
        return false;
    }
    if (!rawPlane || header_.cropX + header_.cropWidth > rawWidth || header_.cropY + header_.cropHeight > rawHeight ||
        rowStrideBytes < rawWidth * 2u) {
        droppedFrames_.fetch_add(1, std::memory_order_relaxed);
        return false;
    }

    Slot* slot = nullptr;
    {
        std::lock_guard<std::mutex> lk(queueMu_);
        if (stopping_ || freeSlots_.empty()) {
            droppedFrames_.fetch_add(1, std::memory_order_relaxed);
            return false;
        }
        slot = freeSlots_.front();
        freeSlots_.pop_front();
    }

    const auto t0 = std::chrono::steady_clock::now();
    const uint32_t encodedBytes = packBands(rawPlane, rowStrideBytes, slot->payload);
    const auto t1 = std::chrono::steady_clock::now();
    const double packMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
    lastPackMs_.store(packMs, std::memory_order_relaxed);

    const uint32_t seq = frameSeq_.fetch_add(1, std::memory_order_relaxed);
    RbrawFrameHeader& fh = slot->header;
    std::memset(&fh, 0, sizeof(fh));
    std::memcpy(fh.magic, FRAME_MAGIC, sizeof(FRAME_MAGIC));
    fh.frameIndex = seq;
    fh.timestampNs = meta.timestampNs;
    fh.exposureTimeNs = meta.exposureTimeNs;
    fh.frameDurationNs = meta.frameDurationNs;
    fh.iso = meta.iso;
    fh.postRawBoost = meta.postRawBoost;
    fh.focusDistance = meta.focusDistance;
    for (int i = 0; i < 4; ++i) fh.blackLevel[i] = meta.blackLevel[i];
    for (int i = 0; i < 3; ++i) fh.asShotNeutral[i] = meta.asShotNeutral[i];
    fh.noiseProfile[0] = meta.noiseProfile[0];
    fh.noiseProfile[1] = meta.noiseProfile[1];
    fh.payloadSize = encodedBytes;
    fh.flags = meta.flags;

    if (meta.shading && meta.shadingCols > 0 && meta.shadingRows > 0) {
        const size_t count = static_cast<size_t>(meta.shadingCols) * meta.shadingRows * 4u;
        slot->shading.assign(meta.shading, meta.shading + count);
        fh.shadingCols = meta.shadingCols;
        fh.shadingRows = meta.shadingRows;
        fh.shadingBytes = static_cast<uint32_t>(count * sizeof(float));
    } else {
        slot->shading.clear();
        fh.shadingCols = 0;
        fh.shadingRows = 0;
        fh.shadingBytes = 0;
    }

    {
        std::lock_guard<std::mutex> lk(queueMu_);
        readySlots_.push_back(slot);
        const uint32_t q = static_cast<uint32_t>(readySlots_.size());
        queuedFrames_.store(q, std::memory_order_relaxed);
        uint32_t prevMax = maxQueueDepth_.load(std::memory_order_relaxed);
        while (q > prevMax && !maxQueueDepth_.compare_exchange_weak(prevMax, q, std::memory_order_relaxed)) {
        }
    }
    readyCv_.notify_one();
    return true;
}

void RawVideoWriter::writerLoop() {
    static const uint8_t zeroPad[FRAME_ALIGN] = {0};

    auto windowStart = std::chrono::steady_clock::now();
    uint64_t windowBytes = 0;
    uint64_t lastKickOffset = FILE_HEADER_SIZE;
    uint64_t lastEvictOffset = FILE_HEADER_SIZE;

    while (true) {
        Slot* slot = nullptr;
        {
            std::unique_lock<std::mutex> lk(queueMu_);
            readyCv_.wait(lk, [&] { return stopping_ || !readySlots_.empty(); });
            if (readySlots_.empty()) {
                if (stopping_) break;
                continue;
            }
            slot = readySlots_.front();
            readySlots_.pop_front();
            queuedFrames_.store(static_cast<uint32_t>(readySlots_.size()), std::memory_order_relaxed);
        }

        if (!ioError_.load(std::memory_order_acquire)) {
            RbrawFrameHeader& fh = slot->header;

            // Deduplicate shading map unless changed or on a keyframe interval.
            bool writeShading = false;
            if (!slot->shading.empty() && fh.shadingCols > 0 && fh.shadingRows > 0) {
                const bool keyframe = (fh.frameIndex % SHADING_KEYFRAME_INTERVAL) == 0;
                const bool changed = fh.shadingCols != lastShadingCols_ || fh.shadingRows != lastShadingRows_ ||
                                     slot->shading != lastShading_;
                if (keyframe || changed) {
                    writeShading = true;
                    lastShading_ = slot->shading;
                    lastShadingCols_ = fh.shadingCols;
                    lastShadingRows_ = fh.shadingRows;
                }
            }
            if (writeShading) {
                fh.flags |= FLAG_HAS_SHADING;
            } else {
                fh.shadingCols = 0;
                fh.shadingRows = 0;
                fh.shadingBytes = 0;
                fh.flags &= ~FLAG_HAS_SHADING;
            }

            const uint64_t frameOffset = currentOffset_;
            bool ok = writeAll(&fh, sizeof(fh));
            if (ok && writeShading) {
                ok = writeAll(slot->shading.data(), fh.shadingBytes);
            }
            if (ok) {
                ok = writeAll(slot->payload.data(), fh.payloadSize);
            }
            const uint64_t unalignedEnd = frameOffset + sizeof(fh) + fh.shadingBytes + fh.payloadSize;
            const uint64_t alignedEnd = alignUp(unalignedEnd, FRAME_ALIGN);
            const size_t pad = static_cast<size_t>(alignedEnd - unalignedEnd);
            if (ok && pad > 0) {
                ok = writeAll(zeroPad, pad);
            }

            if (ok) {
                currentOffset_ = alignedEnd;
                const uint64_t chunkBytes = alignedEnd - frameOffset;
                bytesWritten_.fetch_add(chunkBytes, std::memory_order_relaxed);
                framesWritten_.fetch_add(1, std::memory_order_relaxed);

                RbrawIndexEntry entry{};
                entry.fileOffset = frameOffset;
                entry.timestampNs = fh.timestampNs;
                entry.payloadSize = fh.payloadSize;
                entry.flags = fh.flags;
                index_.push_back(entry);

#if defined(__linux__)
                // Stream dirty pages continuously to UFS and evict older clean pages so Linux's
                // dirty_ratio never triggers a multi-second writeback cliff around 3-4 GB.
                if (currentOffset_ - lastKickOffset >= WRITEBACK_KICK_BYTES) {
                    const uint64_t kickLen = currentOffset_ - lastKickOffset;
                    ::sync_file_range(fd_, static_cast<off64_t>(lastKickOffset), static_cast<off64_t>(kickLen),
                                      SYNC_FILE_RANGE_WRITE);
                    lastKickOffset = currentOffset_;
                    if (currentOffset_ > lastEvictOffset + CACHE_KEEP_BEHIND_BYTES + WRITEBACK_KICK_BYTES) {
                        const uint64_t evictEnd = currentOffset_ - CACHE_KEEP_BEHIND_BYTES;
                        ::posix_fadvise(fd_, static_cast<off_t>(lastEvictOffset),
                                        static_cast<off_t>(evictEnd - lastEvictOffset), POSIX_FADV_DONTNEED);
                        lastEvictOffset = evictEnd;
                    }
                }
#endif

                windowBytes += chunkBytes;
                const auto now = std::chrono::steady_clock::now();
                const double dt = std::chrono::duration<double>(now - windowStart).count();
                if (dt >= 0.4) {
                    const double mbps = (static_cast<double>(windowBytes) / (1024.0 * 1024.0)) / dt;
                    throughputMBps_.store(mbps, std::memory_order_relaxed);
                    windowStart = now;
                    windowBytes = 0;
                }
            } else {
                ioError_.store(true, std::memory_order_release);
            }
        }

        {
            std::lock_guard<std::mutex> lk(queueMu_);
            freeSlots_.push_back(slot);
        }
    }
}

bool RawVideoWriter::writeAll(const void* data, size_t len) {
    const uint8_t* p = static_cast<const uint8_t*>(data);
    size_t remaining = len;
    while (remaining > 0) {
        const ssize_t n = ::write(fd_, p, remaining);
        if (n < 0) {
            if (errno == EINTR) continue;
            std::lock_guard<std::mutex> lk(errMu_);
            lastError_ = std::string("write failed: ") + std::strerror(errno);
            return false;
        }
        if (n == 0) {
            std::lock_guard<std::mutex> lk(errMu_);
            lastError_ = "write returned 0 (disk full?)";
            return false;
        }
        p += n;
        remaining -= static_cast<size_t>(n);
    }
    return true;
}

WriterStats RawVideoWriter::finish(int64_t audioOffsetUs) {
    if (!open_.exchange(false, std::memory_order_acq_rel)) {
        return stats();
    }

    {
        std::lock_guard<std::mutex> lk(queueMu_);
        stopping_ = true;
    }
    readyCv_.notify_all();

    if (writerThread_.joinable()) {
        writerThread_.join();
    }

    {
        std::lock_guard<std::mutex> lk(packMu_);
        packShutdown_ = true;
    }
    packStartCv_.notify_all();
    for (auto& t : packWorkers_) {
        if (t.joinable()) t.join();
    }
    packWorkers_.clear();

    if (fd_ >= 0 && !ioError_.load(std::memory_order_acquire)) {
        const uint64_t idxOffset = currentOffset_;
        RbrawIndexHeader idxHeader{};
        std::memcpy(idxHeader.magic, INDEX_MAGIC, sizeof(INDEX_MAGIC));
        idxHeader.count = static_cast<uint32_t>(index_.size());

        bool ok = writeAll(&idxHeader, sizeof(idxHeader));
        if (ok && !index_.empty()) {
            ok = writeAll(index_.data(), index_.size() * sizeof(RbrawIndexEntry));
        }
        if (ok) {
            bytesWritten_.fetch_add(sizeof(idxHeader) + index_.size() * sizeof(RbrawIndexEntry),
                                    std::memory_order_relaxed);
            header_.audioOffsetUs = audioOffsetUs;
            header_.indexOffset = idxOffset;
            header_.frameCount = static_cast<uint32_t>(index_.size());
            header_.droppedFrames = droppedFrames_.load(std::memory_order_relaxed);
            if (lseek(fd_, 0, SEEK_SET) == 0) {
                ok = writeAll(&header_, sizeof(header_));
            } else {
                ok = false;
            }
        }
        if (!ok) {
            ioError_.store(true, std::memory_order_release);
        }
        ::fsync(fd_);
    }

    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }

    return stats();
}

WriterStats RawVideoWriter::stats() const {
    WriterStats s{};
    s.framesWritten = framesWritten_.load(std::memory_order_relaxed);
    s.droppedFrames = droppedFrames_.load(std::memory_order_relaxed);
    s.queuedFrames = queuedFrames_.load(std::memory_order_relaxed);
    s.maxQueueDepth = maxQueueDepth_.load(std::memory_order_relaxed);
    s.ringCapacity = ringCapacity_;
    s.bytesWritten = bytesWritten_.load(std::memory_order_relaxed);
    s.throughputMBps = throughputMBps_.load(std::memory_order_relaxed);
    s.lastPackMs = lastPackMs_.load(std::memory_order_relaxed);
    s.ioError = ioError_.load(std::memory_order_acquire);
    return s;
}

std::string RawVideoWriter::lastError() const {
    std::lock_guard<std::mutex> lk(errMu_);
    return lastError_;
}

}  // namespace rbraw
