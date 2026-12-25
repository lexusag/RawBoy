#include "raw_video_writer.h"

#include <cerrno>
#include <chrono>
#include <cstring>
#include <algorithm>
#include <fcntl.h>
#if defined(__ANDROID__)
#include <android/log.h>
#include <dlfcn.h>
#endif
#include <unistd.h>

namespace rbraw {

namespace {
constexpr uint32_t SHADING_KEYFRAME_INTERVAL = 24;  // Re-emit shading every 1 s so random seeks stay cheap.
constexpr uint64_t WRITEBACK_KICK_BYTES = 16ULL * 1024ULL * 1024ULL;
constexpr uint64_t CACHE_KEEP_BEHIND_BYTES = 32ULL * 1024ULL * 1024ULL;

int32_t currentTid() {
#if defined(__ANDROID__)
    return static_cast<int32_t>(gettid());
#else
    return 0;
#endif
}

#if defined(__ANDROID__)
// ADPF performance hint (Android 13+, looked up at run time: minSdk is 29). The pack threads each run only part of
// the frame interval, so the governor clocked the big cores at ~1.4 GHz of 2.6-3.1 GHz on a Pixel 9 Pro and Open
// Gate Wavelet packing ran past the frame time; reporting each frame's pack time against a target lets it clock up.
struct PerfHintApi {
    using GetManager = void* (*)();
    using CreateSession = void* (*)(void*, const int32_t*, size_t, int64_t);
    using ReportActual = int (*)(void*, int64_t);
    using CloseSession = void (*)(void*);
    GetManager getManager = nullptr;
    CreateSession createSession = nullptr;
    ReportActual reportActual = nullptr;
    CloseSession closeSession = nullptr;

    static const PerfHintApi& get() {
        static const PerfHintApi api = [] {
            PerfHintApi a;
            void* lib = dlopen("libandroid.so", RTLD_NOW | RTLD_LOCAL);
            if (!lib) return a;
            a.getManager = reinterpret_cast<GetManager>(dlsym(lib, "APerformanceHint_getManager"));
            a.createSession = reinterpret_cast<CreateSession>(dlsym(lib, "APerformanceHint_createSession"));
            a.reportActual = reinterpret_cast<ReportActual>(dlsym(lib, "APerformanceHint_reportActualWorkDuration"));
            a.closeSession = reinterpret_cast<CloseSession>(dlsym(lib, "APerformanceHint_closeSession"));
            if (!a.getManager || !a.createSession || !a.reportActual || !a.closeSession) a = PerfHintApi{};
            return a;
        }();
        return api;
    }
};
#endif
}

RawVideoWriter::RawVideoWriter(int fd, const RbrawFileHeader& header, uint32_t ringCapacity, uint32_t packThreads)
    : fd_(fd),
      header_(header),
      ringCapacity_(std::max(4u, ringCapacity)),
      maxPayloadSize_(maxPayloadBytes(header.cropWidth, header.cropHeight, header.pixelFormat)),
      packThreads_(std::max(1u, std::min({8u, packThreads, std::max(1u, std::thread::hardware_concurrency())}))) {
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

    // Preallocate off-heap ring buffer slots. For variable compressed formats, preallocate a realistic
    // fraction of worst-case so a deep ring fits comfortably in RAM (grows only if a noisy frame needs more).
    const size_t initialSlotBytes = [&]() -> size_t {
        switch (header_.pixelFormat) {
            case PIXEL_LOSSLESS10:
            case PIXEL_LOSSLESS10_2D:
                return std::min<size_t>(maxPayloadSize_, (static_cast<size_t>(maxPayloadSize_) * 62u) / 100u + 256u * 1024u);
            case PIXEL_COMPAND8:
                return std::min<size_t>(maxPayloadSize_, (static_cast<size_t>(maxPayloadSize_) * 45u) / 100u + 256u * 1024u);
            case PIXEL_WAVELET10:
                return std::min<size_t>(maxPayloadSize_, (static_cast<size_t>(maxPayloadSize_) * 35u) / 100u + 256u * 1024u);
            default:
                return static_cast<size_t>(maxPayloadSize_);
        }
    }();
    pool_.reserve(ringCapacity_);
    for (uint32_t i = 0; i < ringCapacity_; ++i) {
        auto slot = std::make_unique<Slot>();
        slot->payload.resize(initialSlotBytes);
        freeSlots_.push_back(slot.get());
        pool_.push_back(std::move(slot));
    }

    if (header_.pixelFormat == PIXEL_WAVELET10) {
        const uint32_t strips = waveletStripCount(header_.cropHeight);
        scratchUnitBytes_ = quickStripBound(header_.cropWidth);
        losslessRowScratch_.resize(static_cast<size_t>(strips) * scratchUnitBytes_);
        losslessRowDesc_.resize(strips);
    } else if (isVariablePayloadFormat(header_.pixelFormat)) {
        // Packed 10-bit rows at worst (Compand's own are smaller, but late ones are coded as Lossless10's).
        scratchUnitBytes_ = packedRowBytes(header_.cropWidth, PIXEL_PACKED10);
        losslessRowScratch_.resize(static_cast<size_t>(header_.cropHeight) * scratchUnitBytes_);
        losslessRowDesc_.resize(header_.cropHeight);
    }

    // Start helper threads for parallel row-stripe packing (caller handles stripe 0).
    for (uint32_t w = 1; w < packThreads_; ++w) {
        packWorkers_.emplace_back(&RawVideoWriter::packWorkerLoop, this, w);
    }

    constexpr uint32_t kStages = 4;
    for (uint32_t i = 0; i < kStages; ++i) {
        stagePool_.push_back(std::make_unique<Stage>());
        freeStages_.push_back(stagePool_.back().get());
    }

    open_.store(true, std::memory_order_release);
    writerThread_ = std::thread(&RawVideoWriter::writerLoop, this);
    packerThread_ = std::thread(&RawVideoWriter::packerLoop, this);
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

void RawVideoWriter::encodeStripe(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t iso,
                                  uint8_t* dstPayload, uint32_t y0, uint32_t y1) {
    if (y0 >= y1) return;
    const uint32_t w = header_.cropWidth;
    const uint32_t dstRowBytes = packedRowBytes(w, header_.pixelFormat);

    // Helper: returns a pointer to row `y` (0..cropHeight-1) as 16-bit samples, unpacking MIPI RAW10 into `buf` if needed.
    auto getRow16 = [&](uint32_t y, std::vector<uint16_t>& buf) -> const uint16_t* {
        const uint8_t* rawRow = rawPlane + static_cast<size_t>(header_.cropY + y) * rowStrideBytes;
        if (!isMipiRaw10) {
            return reinterpret_cast<const uint16_t*>(rawRow + static_cast<size_t>(header_.cropX) * 2u);
        }
        if (buf.size() < w) buf.resize(w);
        unpackMipiRaw10Row(rawRow, buf.data(), header_.cropX, w);
        return buf.data();
    };

    if (header_.pixelFormat == PIXEL_WAVELET10) {
        // y0 and y1 are aligned to STRIP_HEIGHT (except possibly y1 == cropHeight).
        // Reused per thread: a fresh 130 KB vector per call is an mmap/munmap pair on Android.
        thread_local std::vector<uint16_t> raw10Strip;
        if (isMipiRaw10 && raw10Strip.size() < static_cast<size_t>(STRIP_HEIGHT) * w) {
            raw10Strip.resize(static_cast<size_t>(STRIP_HEIGHT) * w);
        }
        const uint16_t* rowPtrs[STRIP_HEIGHT];
        for (uint32_t y = y0; y < y1; y += STRIP_HEIGHT) {
            const uint32_t stripIdx = y / STRIP_HEIGHT;
            const uint32_t stripH = std::min<uint32_t>(STRIP_HEIGHT, y1 - y);
            for (uint32_t r = 0; r < stripH; ++r) {
                const uint8_t* rawRow = rawPlane + static_cast<size_t>(header_.cropY + y + r) * rowStrideBytes;
                if (!isMipiRaw10) {
                    rowPtrs[r] = reinterpret_cast<const uint16_t*>(rawRow + static_cast<size_t>(header_.cropX) * 2u);
                } else {
                    uint16_t* dst16 = raw10Strip.data() + static_cast<size_t>(r) * w;
                    unpackMipiRaw10Row(rawRow, dst16, header_.cropX, w);
                    rowPtrs[r] = dst16;
                }
            }
            uint8_t* dstStrip = losslessRowScratch_.data() + static_cast<size_t>(stripIdx) * scratchUnitBytes_;
            if (packIsLate()) {  // see the 2D rows below
                losslessRowDesc_[stripIdx] = encodeQuickStrip(rowPtrs, w, stripH, dstStrip);
                quickRows_.fetch_add(stripH, std::memory_order_relaxed);
                continue;
            }
            losslessRowDesc_[stripIdx] = encodeWavelet10Strip(rowPtrs, w, stripH, header_.cfaPattern, iso, dstStrip,
                                                              scratchUnitBytes_);
        }
    } else if (header_.pixelFormat == PIXEL_LOSSLESS10_2D) {
        thread_local std::vector<uint16_t> ring[3];
        if (isMipiRaw10 && ring[0].size() < w) {
            ring[0].resize(w);
            ring[1].resize(w);
            ring[2].resize(w);
        }
        const uint16_t* prevRows[2] = {nullptr, nullptr};
        for (uint32_t y = y0; y < y1; ++y) {
            const uint32_t inStrip = y % STRIP_HEIGHT;
            const uint16_t* cur = getRow16(y, ring[y % 3u]);
            const uint16_t* prev2 = (inStrip >= 2u) ? prevRows[y & 1u] : nullptr;
            uint8_t* dstRow = losslessRowScratch_.data() + static_cast<size_t>(y) * scratchUnitBytes_;
            // Out of time: the rows left are coded like L10's, at half the work and nearly the same size (packed rows would
            // cost less still, but the disk can't take that many bytes). Checked on every row, since a slow core can take
            // many milliseconds over a strip.
            if (packIsLate()) {
                const uint32_t desc = encodeLossless10Row(cur, dstRow, w);
                losslessRowDesc_[y] = (desc & ROW_FLAG_RAW_PACKED10) != 0u ? desc : (desc | ROW_FLAG_LOSSLESS10);
                quickRows_.fetch_add(1, std::memory_order_relaxed);
            } else {
                losslessRowDesc_[y] = encodeLossless102dRow(cur, prev2, dstRow, w);
            }
            prevRows[y & 1u] = cur;
        }
    } else if (header_.pixelFormat == PIXEL_COMPAND8) {
        std::vector<uint16_t> tmp;
        for (uint32_t y = y0; y < y1; ++y) {
            const uint16_t* cur = getRow16(y, tmp);
            uint8_t* dstRow = losslessRowScratch_.data() + static_cast<size_t>(y) * scratchUnitBytes_;
            if (packIsLate()) {  // as the 2D rows above; Compand's own coding when that would be larger than 8 bits a pixel
                const uint32_t desc = encodeLossless10Row(cur, dstRow, w);
                quickRows_.fetch_add(1, std::memory_order_relaxed);
                if ((desc & ROW_FLAG_RAW_PACKED10) == 0u && desc <= w) {
                    losslessRowDesc_[y] = desc | ROW_FLAG_LOSSLESS10;
                    continue;
                }
            }
            losslessRowDesc_[y] = encodeCompand8Row(cur, dstRow, w);
        }
    } else if (header_.pixelFormat == PIXEL_LOSSLESS10) {
        std::vector<uint16_t> tmp;
        for (uint32_t y = y0; y < y1; ++y) {
            // Out of time: store the rows left packed, which costs almost nothing. The frame takes more room on the disk
            // instead of being lost.
            if (packIsLate()) {
                storeRows(rawPlane, rowStrideBytes, isMipiRaw10, y, y1);
                break;
            }
            const uint16_t* cur = getRow16(y, tmp);
            uint8_t* dstRow = losslessRowScratch_.data() + static_cast<size_t>(y) * scratchUnitBytes_;
            losslessRowDesc_[y] = encodeLossless10Row(cur, dstRow, w);
        }
    } else if (header_.pixelFormat == PIXEL_PACKED10) {
        std::vector<uint16_t> tmp;
        for (uint32_t y = y0; y < y1; ++y) {
            const uint16_t* cur = getRow16(y, tmp);
            uint8_t* dstRow = dstPayload + static_cast<size_t>(y) * dstRowBytes;
            pack10Row(cur, dstRow, w);
        }
    } else {
        std::vector<uint16_t> tmp;
        for (uint32_t y = y0; y < y1; ++y) {
            const uint16_t* cur = getRow16(y, tmp);
            uint8_t* dstRow = dstPayload + static_cast<size_t>(y) * dstRowBytes;
            std::memcpy(dstRow, cur, dstRowBytes);
        }
    }
}

void RawVideoWriter::packWorkerLoop(uint32_t workerIdx) {
    uint64_t seenGen = 0;
    {
        std::lock_guard<std::mutex> lk(packMu_);
        packTids_.push_back(currentTid());
    }
    packDoneCv_.notify_all();
    while (true) {
        PackJob job;
        {
            std::unique_lock<std::mutex> lk(packMu_);
            packStartCv_.wait(lk, [&] { return packShutdown_ || packJob_.generation != seenGen; });
            if (packShutdown_) return;
            job = packJob_;
            seenGen = job.generation;
        }

        if (job.dynamic) {
            encodeDynamic(job);
            std::lock_guard<std::mutex> lk(packMu_);
            if (--packRemaining_ == 0) packDoneCv_.notify_one();
            continue;
        }
        const uint32_t h = header_.cropHeight;
        const uint32_t totalStrips = waveletStripCount(h);
        const uint32_t s0 = (totalStrips * workerIdx) / packThreads_;
        const uint32_t s1 = (totalStrips * (workerIdx + 1)) / packThreads_;
        const uint32_t y0 = std::min(h, s0 * STRIP_HEIGHT);
        const uint32_t y1 = std::min(h, s1 * STRIP_HEIGHT);
        encodeStripe(job.rawPlane, job.rowStrideBytes, job.isMipiRaw10, job.iso, job.dstPayload, y0, y1);

        {
            std::lock_guard<std::mutex> lk(packMu_);
            if (--packRemaining_ == 0) {
                packDoneCv_.notify_one();
            }
        }
    }
}

void RawVideoWriter::encodeDynamic(const PackJob& job) {
    // Phones mix fast and slow cores, so a fixed equal slice per thread leaves the fast ones idle: claim 2 strips at a time.
    constexpr uint32_t kChunk = 2;
    const uint32_t h = header_.cropHeight;
    const uint32_t totalStrips = waveletStripCount(h);
    while (true) {
        const uint32_t s = nextStrip_.fetch_add(kChunk, std::memory_order_relaxed);
        if (s >= totalStrips) return;
        const uint32_t y0 = std::min(h, s * STRIP_HEIGHT);
        const uint32_t y1 = std::min(h, (s + kChunk) * STRIP_HEIGHT);
        encodeStripe(job.rawPlane, job.rowStrideBytes, job.isMipiRaw10, job.iso, job.dstPayload, y0, y1);
    }
}

bool RawVideoWriter::packIsLate() const {
    return packJob_.hasDeadline && std::chrono::steady_clock::now() >= packJob_.deadline;
}

void RawVideoWriter::storeRows(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t y0, uint32_t y1) {
    const uint32_t w = header_.cropWidth;
    thread_local std::vector<uint16_t> tmp;
    if (isMipiRaw10 && tmp.size() < w) tmp.resize(w);
    for (uint32_t y = y0; y < y1; ++y) {
        const uint8_t* rawRow = rawPlane + static_cast<size_t>(header_.cropY + y) * rowStrideBytes;
        const uint16_t* cur = reinterpret_cast<const uint16_t*>(rawRow + static_cast<size_t>(header_.cropX) * 2u);
        if (isMipiRaw10) {
            unpackMipiRaw10Row(rawRow, tmp.data(), header_.cropX, w);
            cur = tmp.data();
        }
        pack10Row(cur, losslessRowScratch_.data() + static_cast<size_t>(y) * scratchUnitBytes_, w);
        losslessRowDesc_[y] = ROW_FLAG_RAW_PACKED10 | packedRowBytes(w, PIXEL_PACKED10);
    }
    quickRows_.fetch_add(y1 - y0, std::memory_order_relaxed);
}

std::chrono::nanoseconds RawVideoWriter::packLimit(int64_t frameDurationNs) {
    constexpr std::chrono::nanoseconds kNone{-1};
    if (frameDurationNs <= 0) return kNone;
    if (hasQuickRows()) {
        if (quickLimitNs_ < 0) quickLimitNs_ = frameDurationNs / 3;
        return std::chrono::nanoseconds(quickLimitNs_);
    }
    if (header_.pixelFormat != PIXEL_LOSSLESS10) return kNone;
    std::lock_guard<std::mutex> lk(queueMu_);
    // A disk that has fallen behind needs smaller frames, not bigger ones.
    if (readySlots_.size() * 2u >= ringCapacity_) return kNone;
    // A fifth of the frame time stays free (the rows left still have to be stored and gathered), and with frames waiting
    // almost half, to catch up in.
    return std::chrono::nanoseconds(packQueue_.empty() ? frameDurationNs * 4 / 5 : frameDurationNs * 11 / 20);
}

void RawVideoWriter::steerPackLimit(int64_t frameDurationNs, int64_t packNs) {
    if (!hasQuickRows() || frameDurationNs <= 0) return;
    int64_t goal = frameDurationNs * 3 / 4;  // a quarter of the frame time stays free for hiccups
    {
        std::lock_guard<std::mutex> lk(queueMu_);
        if (!packQueue_.empty()) goal = frameDurationNs / 2;  // catch up
    }
    // Down at once, up slowly.
    const int64_t spare = goal - packNs;
    quickLimitNs_ = std::clamp<int64_t>(quickLimitNs_ + (spare < 0 ? spare : spare / 8), 0, frameDurationNs * 3 / 4);
}

uint32_t RawVideoWriter::packBands(const uint8_t* rawPlane, uint32_t rowStrideBytes, bool isMipiRaw10, uint32_t iso,
                                   std::chrono::nanoseconds limit, std::vector<uint8_t>& dstVec) {
    const uint32_t h = header_.cropHeight;
    const bool variable = isVariablePayloadFormat(header_.pixelFormat);
    if (!variable && dstVec.size() < maxPayloadSize_) {
        dstVec.resize(maxPayloadSize_);
    }

    {
        std::lock_guard<std::mutex> lk(packMu_);
        packJob_.hasDeadline = limit.count() >= 0;
        packJob_.deadline = std::chrono::steady_clock::now() + limit;
    }

    const uint32_t totalStrips = waveletStripCount(h);
    if (packThreads_ <= 1 || totalStrips < packThreads_) {
        encodeStripe(rawPlane, rowStrideBytes, isMipiRaw10, iso, dstVec.data(), 0, h);
    } else {
        {
            std::lock_guard<std::mutex> lk(packMu_);
            packJob_.rawPlane = rawPlane;
            packJob_.rowStrideBytes = rowStrideBytes;
            packJob_.isMipiRaw10 = isMipiRaw10;
            packJob_.iso = iso;
            packJob_.dstPayload = dstVec.data();
            packJob_.dynamic = variable;
            nextStrip_.store(0, std::memory_order_relaxed);
            packJob_.generation++;
            packRemaining_ = packThreads_ - 1;
        }
        packStartCv_.notify_all();

        if (packJob_.dynamic) {
            encodeDynamic(packJob_);
        } else {
            // Caller runs stripe 0 (aligned to STRIP_HEIGHT).
            const uint32_t s1 = totalStrips / packThreads_;
            encodeStripe(rawPlane, rowStrideBytes, isMipiRaw10, iso, dstVec.data(), 0, std::min(h, s1 * STRIP_HEIGHT));
        }

        std::unique_lock<std::mutex> lk(packMu_);
        packDoneCv_.wait(lk, [&] { return packRemaining_ == 0; });
    }

    if (!variable) {
        return maxPayloadSize_;
    }

    // Compute exact compressed byte size first and ensure slot buffer can hold it.
    const uint32_t unitCount = static_cast<uint32_t>(losslessRowDesc_.size());
    const uint32_t tableBytes = unitCount * static_cast<uint32_t>(sizeof(uint32_t));
    uint32_t totalBytes = tableBytes;
    for (uint32_t i = 0; i < unitCount; ++i) {
        totalBytes += (losslessRowDesc_[i] & ROW_LENGTH_MASK);
    }
    if (dstVec.size() < totalBytes) {
        dstVec.resize(totalBytes);
    }

    // Compact descriptors + compressed rows/strips into one contiguous buffer for a single write().
    uint8_t* dstPayload = dstVec.data();
    std::memcpy(dstPayload, losslessRowDesc_.data(), tableBytes);
    uint32_t pos = tableBytes;
    for (uint32_t i = 0; i < unitCount; ++i) {
        const uint32_t len = losslessRowDesc_[i] & ROW_LENGTH_MASK;
        std::memcpy(dstPayload + pos, losslessRowScratch_.data() + static_cast<size_t>(i) * scratchUnitBytes_, len);
        pos += len;
    }
    return pos;
}

bool RawVideoWriter::submitFrame(const uint8_t* rawPlane, uint32_t rawWidth, uint32_t rawHeight,
                                 uint32_t rowStrideBytes, const FrameMetadata& meta) {
    return submitFrameInternal(rawPlane, rawWidth, rawHeight, rowStrideBytes, false, meta);
}

bool RawVideoWriter::submitFrameRaw10(const uint8_t* raw10Plane, uint32_t rawWidth, uint32_t rawHeight,
                                      uint32_t rowStrideBytes, const FrameMetadata& meta) {
    return submitFrameInternal(raw10Plane, rawWidth, rawHeight, rowStrideBytes, true, meta);
}

bool RawVideoWriter::submitFrameInternal(const uint8_t* rawPlane, uint32_t rawWidth, uint32_t rawHeight,
                                         uint32_t rowStrideBytes, bool isMipiRaw10, const FrameMetadata& meta) {
    if (!open_.load(std::memory_order_acquire) || ioError_.load(std::memory_order_acquire)) {
        return false;
    }
    const uint32_t minStride = isMipiRaw10 ? (((rawWidth + 3u) / 4u) * 5u) : (rawWidth * 2u);
    if (!rawPlane || header_.cropX + header_.cropWidth > rawWidth || header_.cropY + header_.cropHeight > rawHeight ||
        rowStrideBytes < minStride) {
        droppedFrames_.fetch_add(1, std::memory_order_relaxed);
        return false;
    }

    Slot* slot = nullptr;
    Stage* stage = nullptr;
    {
        std::unique_lock<std::mutex> lk(queueMu_);
        // A busy packer is the only reason to wait here: give it up to half a frame to free a staging buffer.
        stageCv_.wait_for(lk, std::chrono::milliseconds(20), [&] { return stopping_ || packerStop_ || !freeStages_.empty(); });
        if (stopping_ || packerStop_ || freeSlots_.empty() || freeStages_.empty()) {
            droppedFrames_.fetch_add(1, std::memory_order_relaxed);
            return false;
        }
        slot = freeSlots_.front();
        freeSlots_.pop_front();
        stage = freeStages_.front();
        freeStages_.pop_front();
    }

    // Copy only the rows the pack reads, so the camera's Image can be released at once.
    const size_t firstByte = static_cast<size_t>(header_.cropY) * rowStrideBytes;
    const size_t copyBytes = static_cast<size_t>(header_.cropHeight - 1u) * rowStrideBytes + minStride;
    if (stage->buf.size() < firstByte + copyBytes) stage->buf.resize(firstByte + copyBytes);
    std::memcpy(stage->buf.data() + firstByte, rawPlane + firstByte, copyBytes);

    if (meta.shading && meta.shadingCols > 0 && meta.shadingRows > 0) {
        const size_t count = static_cast<size_t>(meta.shadingCols) * meta.shadingRows * 4u;
        slot->shading.assign(meta.shading, meta.shading + count);
    } else {
        slot->shading.clear();
    }

    PackItem item;
    item.slot = slot;
    item.stage = stage;
    item.rowStrideBytes = rowStrideBytes;
    item.isMipiRaw10 = isMipiRaw10;
    item.meta = meta;
    item.meta.shading = nullptr;
    {
        std::lock_guard<std::mutex> lk(queueMu_);
        if (stopping_ || packerStop_) {
            freeSlots_.push_back(slot);
            freeStages_.push_back(stage);
            return false;
        }
        packQueue_.push_back(item);
    }
    packerCv_.notify_one();
    return true;
}

void RawVideoWriter::startPerfHint(int64_t frameDurationNs) {
#if defined(__ANDROID__)
    const PerfHintApi& api = PerfHintApi::get();
    if (!api.getManager) return;
    void* manager = api.getManager();
    if (!manager) return;
    std::vector<int32_t> tids;
    {
        // The workers register as they start; they are normally all up long before the first frame.
        std::unique_lock<std::mutex> lk(packMu_);
        packDoneCv_.wait_for(lk, std::chrono::milliseconds(200), [&] { return packTids_.size() + 1u >= packThreads_; });
        tids = packTids_;
    }
    tids.push_back(currentTid());
    // Aim well inside the frame time so bursts (a noisy frame, a busy GPU) still fit.
    const int64_t frameNs = frameDurationNs > 0 ? frameDurationNs : 41'666'667;
    perfHint_ = api.createSession(manager, tids.data(), tids.size(), frameNs * 3 / 4);
    __android_log_print(ANDROID_LOG_INFO, "RawBoyPack", "performance hint %s for %zu threads", perfHint_ ? "on" : "unavailable",
                        tids.size());
#else
    (void)frameDurationNs;
#endif
}

void RawVideoWriter::reportPackTime(int64_t packNs) {
#if defined(__ANDROID__)
    if (perfHint_) PerfHintApi::get().reportActual(perfHint_, packNs > 0 ? packNs : 1);
#else
    (void)packNs;
#endif
}

void RawVideoWriter::stopPerfHint() {
#if defined(__ANDROID__)
    if (perfHint_) PerfHintApi::get().closeSession(perfHint_);
#endif
    perfHint_ = nullptr;
}

void RawVideoWriter::packerLoop() {
    bool hintStarted = false;
    while (true) {
        PackItem item;
        {
            std::unique_lock<std::mutex> lk(queueMu_);
            packerCv_.wait(lk, [&] { return packerStop_ || !packQueue_.empty(); });
            if (packQueue_.empty()) break;  // stop requested and drained
            item = packQueue_.front();
            packQueue_.pop_front();
        }
        Slot* slot = item.slot;
        const FrameMetadata& meta = item.meta;
        if (!hintStarted && packThreads_ > 1) {
            hintStarted = true;
            startPerfHint(meta.frameDurationNs);
        }

        const std::chrono::nanoseconds limit = packLimit(meta.frameDurationNs);
        const auto t0 = std::chrono::steady_clock::now();
        const uint32_t encodedBytes =
            packBands(item.stage->buf.data(), item.rowStrideBytes, item.isMipiRaw10, meta.iso, limit, slot->payload);
        const auto t1 = std::chrono::steady_clock::now();
        const double packMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
        const int64_t packNs = std::chrono::duration_cast<std::chrono::nanoseconds>(t1 - t0).count();
        reportPackTime(packNs);
        steerPackLimit(meta.frameDurationNs, packNs);
        lastPackMs_.store(packMs, std::memory_order_relaxed);
        packMsSum_.store(packMsSum_.load(std::memory_order_relaxed) + packMs, std::memory_order_relaxed);
        if (packMs > packMsMax_.load(std::memory_order_relaxed)) packMsMax_.store(packMs, std::memory_order_relaxed);
        const uint32_t n = packMsCount_.fetch_add(1, std::memory_order_relaxed) + 1;
#if defined(__ANDROID__)
        if (n % 120 == 0) {  // every ~5 s at 24 fps
            __android_log_print(ANDROID_LOG_INFO, "RawBoyPack", "pack avg %.1f ms, max %.1f ms over %u frames (budget %.1f ms), %.1f%% of rows coded quickly",
                                packMsSum_.load() / n, packMsMax_.load(), n,
                                meta.frameDurationNs > 0 ? meta.frameDurationNs / 1e6 : 0.0,
                                100.0 * quickRows_.load() / (static_cast<double>(n) * header_.cropHeight));
        }
#else
        (void)n;
#endif

        {
            std::lock_guard<std::mutex> lk(queueMu_);
            freeStages_.push_back(item.stage);
        }
        stageCv_.notify_one();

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
        if (!slot->shading.empty() && meta.shadingCols > 0 && meta.shadingRows > 0) {
            fh.shadingCols = meta.shadingCols;
            fh.shadingRows = meta.shadingRows;
            fh.shadingBytes = static_cast<uint32_t>(slot->shading.size() * sizeof(float));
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
    }
    stopPerfHint();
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
        packerStop_ = true;
    }
    packerCv_.notify_all();
    stageCv_.notify_all();
    if (packerThread_.joinable()) {
        packerThread_.join();  // drains queued packs into readySlots_ first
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
