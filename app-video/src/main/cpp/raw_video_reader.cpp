#include "raw_video_reader.h"

#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>

namespace rbraw {

RawVideoReader::~RawVideoReader() {
    close();
}

void RawVideoReader::close() {
    if (fd_ >= 0) {
        ::close(fd_);
        fd_ = -1;
    }
    index_.clear();
    shadingFrameOffset_.clear();
    packedScratch_.clear();
    cachedShading_.clear();
    cachedShadingOffset_ = UINT64_MAX;
    fileSize_ = 0;
}

bool RawVideoReader::openPath(const std::string& path) {
    close();
    const int fd = ::open(path.c_str(), O_RDONLY);
    if (fd < 0) {
        lastError_ = std::string("open failed: ") + std::strerror(errno);
        return false;
    }
    return openFd(fd);
}

bool RawVideoReader::openFd(int fd) {
    close();
    if (fd < 0) {
        lastError_ = "Invalid file descriptor";
        return false;
    }
    fd_ = fd;

    struct stat st{};
    if (::fstat(fd_, &st) != 0 || st.st_size < static_cast<off_t>(FILE_HEADER_SIZE)) {
        lastError_ = "File too small to be .rbraw";
        close();
        return false;
    }
    fileSize_ = static_cast<uint64_t>(st.st_size);

    if (!readExactAt(0, &header_, sizeof(header_))) {
        close();
        return false;
    }
    if (std::memcmp(header_.magic, FILE_MAGIC, sizeof(FILE_MAGIC)) != 0 || header_.version != FORMAT_VERSION ||
        header_.headerSize != FILE_HEADER_SIZE) {
        lastError_ = "Not a valid .rbraw v1 file";
        close();
        return false;
    }
    if (header_.cropWidth == 0 || header_.cropHeight == 0 || (header_.cropWidth % 4u) != 0) {
        lastError_ = "Invalid crop dimensions in header";
        close();
        return false;
    }

    if (!loadIndexOrRecover()) {
        close();
        return false;
    }

    // Build shading lookup table (index entry FLAG_HAS_SHADING lets us resolve shading in O(1)).
    shadingFrameOffset_.resize(index_.size(), UINT64_MAX);
    uint64_t lastShadingOff = UINT64_MAX;
    for (size_t i = 0; i < index_.size(); ++i) {
        if ((index_[i].flags & FLAG_HAS_SHADING) != 0) {
            lastShadingOff = index_[i].fileOffset;
        }
        shadingFrameOffset_[i] = lastShadingOff;
    }

    packedScratch_.resize(payloadBytes(header_.cropWidth, header_.cropHeight, header_.pixelFormat));
    return true;
}

bool RawVideoReader::loadIndexOrRecover() {
    index_.clear();
    if (header_.indexOffset >= FILE_HEADER_SIZE && header_.indexOffset + sizeof(RbrawIndexHeader) <= fileSize_) {
        RbrawIndexHeader ih{};
        if (readExactAt(header_.indexOffset, &ih, sizeof(ih)) &&
            std::memcmp(ih.magic, INDEX_MAGIC, sizeof(INDEX_MAGIC)) == 0) {
            const uint64_t bytes = static_cast<uint64_t>(ih.count) * sizeof(RbrawIndexEntry);
            if (header_.indexOffset + sizeof(ih) + bytes <= fileSize_) {
                index_.resize(ih.count);
                if (ih.count == 0 || readExactAt(header_.indexOffset + sizeof(ih), index_.data(), bytes)) {
                    return true;
                }
            }
        }
    }

    // Fallback crash recovery: scan sequential RBFM chunks from FILE_HEADER_SIZE.
    uint64_t off = FILE_HEADER_SIZE;
    while (off + sizeof(RbrawFrameHeader) <= fileSize_) {
        RbrawFrameHeader fh{};
        if (!readExactAt(off, &fh, sizeof(fh))) break;
        if (std::memcmp(fh.magic, FRAME_MAGIC, sizeof(FRAME_MAGIC)) != 0) break;
        const uint64_t unalignedEnd = off + sizeof(fh) + fh.shadingBytes + fh.payloadSize;
        if (unalignedEnd > fileSize_) break;  // Truncated trailing frame
        RbrawIndexEntry entry{};
        entry.fileOffset = off;
        entry.timestampNs = fh.timestampNs;
        entry.payloadSize = fh.payloadSize;
        entry.flags = fh.flags;
        index_.push_back(entry);
        off = alignUp(unalignedEnd, FRAME_ALIGN);
    }
    return true;
}

bool RawVideoReader::readExactAt(uint64_t offset, void* dst, size_t len) {
    uint8_t* p = static_cast<uint8_t*>(dst);
    size_t remaining = len;
    uint64_t cur = offset;
    while (remaining > 0) {
        const ssize_t n = ::pread(fd_, p, remaining, static_cast<off_t>(cur));
        if (n < 0) {
            if (errno == EINTR) continue;
            lastError_ = std::string("pread failed: ") + std::strerror(errno);
            return false;
        }
        if (n == 0) {
            lastError_ = "Unexpected EOF while reading .rbraw";
            return false;
        }
        p += n;
        cur += static_cast<uint64_t>(n);
        remaining -= static_cast<size_t>(n);
    }
    return true;
}

int64_t RawVideoReader::frameTimestampNs(uint32_t index) const {
    if (index >= index_.size()) return 0;
    return index_[index].timestampNs;
}

bool RawVideoReader::loadShadingAt(uint64_t frameOffset, uint16_t& cols, uint16_t& rows, std::vector<float>& out) {
    if (frameOffset == UINT64_MAX) {
        cols = 0;
        rows = 0;
        out.clear();
        return true;
    }
    if (frameOffset == cachedShadingOffset_) {
        cols = cachedShadingCols_;
        rows = cachedShadingRows_;
        out = cachedShading_;
        return true;
    }
    RbrawFrameHeader fh{};
    if (!readExactAt(frameOffset, &fh, sizeof(fh))) return false;
    if (fh.shadingBytes == 0 || fh.shadingCols == 0 || fh.shadingRows == 0) {
        cols = 0;
        rows = 0;
        out.clear();
        return true;
    }
    const size_t count = fh.shadingBytes / sizeof(float);
    cachedShading_.resize(count);
    if (!readExactAt(frameOffset + sizeof(fh), cachedShading_.data(), fh.shadingBytes)) return false;
    cachedShadingOffset_ = frameOffset;
    cachedShadingCols_ = fh.shadingCols;
    cachedShadingRows_ = fh.shadingRows;
    cols = cachedShadingCols_;
    rows = cachedShadingRows_;
    out = cachedShading_;
    return true;
}

bool RawVideoReader::readFrameUnpacked(uint32_t index, uint16_t* outRaw16, DecodedFrameMeta& outMeta) {
    if (fd_ < 0 || index >= index_.size() || !outRaw16) {
        lastError_ = "Frame index out of range";
        return false;
    }

    const RbrawIndexEntry& entry = index_[index];
    if (!readExactAt(entry.fileOffset, &outMeta.header, sizeof(outMeta.header))) return false;
    if (std::memcmp(outMeta.header.magic, FRAME_MAGIC, sizeof(FRAME_MAGIC)) != 0) {
        lastError_ = "Corrupt frame header";
        return false;
    }

    const uint32_t maxBytes = maxPayloadBytes(header_.cropWidth, header_.cropHeight, header_.pixelFormat);
    if (header_.pixelFormat == PIXEL_WAVELET10) {
        const uint32_t tableBytes = waveletStripCount(header_.cropHeight) * static_cast<uint32_t>(sizeof(uint32_t));
        if (outMeta.header.payloadSize < tableBytes || outMeta.header.payloadSize > maxBytes) {
            lastError_ = "Invalid wavelet payload size";
            return false;
        }
    } else if (isVariablePayloadFormat(header_.pixelFormat)) {
        const uint32_t tableBytes = header_.cropHeight * static_cast<uint32_t>(sizeof(uint32_t));
        if (outMeta.header.payloadSize < tableBytes || outMeta.header.payloadSize > maxBytes) {
            lastError_ = "Invalid compressed payload size";
            return false;
        }
    } else if (outMeta.header.payloadSize != maxBytes) {
        lastError_ = "Unexpected payload size";
        return false;
    }

    if (outMeta.header.shadingBytes > 0) {
        const size_t count = outMeta.header.shadingBytes / sizeof(float);
        cachedShading_.resize(count);
        if (!readExactAt(entry.fileOffset + sizeof(outMeta.header), cachedShading_.data(), outMeta.header.shadingBytes)) {
            return false;
        }
        cachedShadingOffset_ = entry.fileOffset;
        cachedShadingCols_ = outMeta.header.shadingCols;
        cachedShadingRows_ = outMeta.header.shadingRows;
        outMeta.activeShadingCols = cachedShadingCols_;
        outMeta.activeShadingRows = cachedShadingRows_;
        outMeta.activeShading = cachedShading_;
    } else {
        loadShadingAt(shadingFrameOffset_[index], outMeta.activeShadingCols, outMeta.activeShadingRows,
                      outMeta.activeShading);
    }

    const uint64_t payloadOffset = entry.fileOffset + sizeof(outMeta.header) + outMeta.header.shadingBytes;
    if (header_.pixelFormat == PIXEL_RAW16) {
        return readExactAt(payloadOffset, outRaw16, maxBytes);
    }

    if (!readExactAt(payloadOffset, packedScratch_.data(), outMeta.header.payloadSize)) return false;

    const uint32_t w = header_.cropWidth;
    const uint32_t h = header_.cropHeight;
    constexpr uint32_t DECODE_THREADS = 4u;

    if (header_.pixelFormat == PIXEL_WAVELET10) {
        const uint32_t strips = waveletStripCount(h);
        const uint32_t tableBytes = strips * static_cast<uint32_t>(sizeof(uint32_t));
        std::vector<uint32_t> offsets(strips);
        std::vector<uint32_t> lengths(strips);
        uint32_t pos = tableBytes;
        for (uint32_t s = 0; s < strips; ++s) {
            uint32_t stripLen = 0;
            std::memcpy(&stripLen, packedScratch_.data() + static_cast<size_t>(s) * sizeof(uint32_t), sizeof(uint32_t));
            if (pos + stripLen > outMeta.header.payloadSize) {
                lastError_ = "Truncated wavelet strip";
                return false;
            }
            offsets[s] = pos;
            lengths[s] = stripLen;
            pos += stripLen;
        }
        std::atomic<bool> failed{false};
        auto decodeRange = [&](uint32_t s0, uint32_t s1) {
            for (uint32_t s = s0; s < s1; ++s) {
                if (failed.load(std::memory_order_relaxed)) return;
                const uint32_t y0 = s * STRIP_HEIGHT;
                const uint32_t stripH = std::min<uint32_t>(STRIP_HEIGHT, h - y0);
                if (!decodeWavelet10Strip(packedScratch_.data() + offsets[s], lengths[s], w, stripH, header_.cfaPattern,
                                          outRaw16 + static_cast<size_t>(y0) * w, w)) {
                    failed.store(true, std::memory_order_relaxed);
                    return;
                }
            }
        };
        const uint32_t nThreads = (strips >= DECODE_THREADS * 2u) ? DECODE_THREADS : 1u;
        if (nThreads == 1u) {
            decodeRange(0, strips);
        } else {
            std::vector<std::thread> workers;
            workers.reserve(nThreads - 1u);
            for (uint32_t t = 1u; t < nThreads; ++t) {
                const uint32_t s0 = (strips * t) / nThreads;
                const uint32_t s1 = (strips * (t + 1u)) / nThreads;
                workers.emplace_back(decodeRange, s0, s1);
            }
            decodeRange(0, strips / nThreads);
            for (auto& th : workers) th.join();
        }
        if (failed.load(std::memory_order_acquire)) {
            lastError_ = "Failed to decode wavelet strip";
            return false;
        }
        return true;
    }

    if (header_.pixelFormat == PIXEL_LOSSLESS10 || header_.pixelFormat == PIXEL_LOSSLESS10_2D ||
        header_.pixelFormat == PIXEL_COMPAND8) {
        const uint32_t tableBytes = h * static_cast<uint32_t>(sizeof(uint32_t));
        std::vector<uint32_t> offsets(h);
        std::vector<uint32_t> descs(h);
        uint32_t pos = tableBytes;
        for (uint32_t y = 0; y < h; ++y) {
            uint32_t desc = 0;
            std::memcpy(&desc, packedScratch_.data() + static_cast<size_t>(y) * sizeof(uint32_t), sizeof(uint32_t));
            const uint32_t rowLen = desc & ROW_LENGTH_MASK;
            if (pos + rowLen > outMeta.header.payloadSize) {
                lastError_ = "Truncated compressed row";
                return false;
            }
            offsets[y] = pos;
            descs[y] = desc;
            pos += rowLen;
        }
        std::atomic<bool> failed{false};
        const uint32_t fmt = header_.pixelFormat;
        auto decodeRows = [&](uint32_t y0, uint32_t y1) {
            for (uint32_t y = y0; y < y1; ++y) {
                if (failed.load(std::memory_order_relaxed)) return;
                bool ok = false;
                if (fmt == PIXEL_LOSSLESS10) {
                    ok = decodeLossless10Row(packedScratch_.data() + offsets[y], descs[y],
                                             outRaw16 + static_cast<size_t>(y) * w, w);
                } else if (fmt == PIXEL_LOSSLESS10_2D) {
                    const uint16_t* prev2 =
                        ((y % STRIP_HEIGHT) >= 2u) ? (outRaw16 + static_cast<size_t>(y - 2u) * w) : nullptr;
                    ok = decodeLossless102dRow(packedScratch_.data() + offsets[y], descs[y], prev2,
                                               outRaw16 + static_cast<size_t>(y) * w, w);
                } else {
                    ok = decodeCompand8Row(packedScratch_.data() + offsets[y], descs[y],
                                           outRaw16 + static_cast<size_t>(y) * w, w);
                }
                if (!ok) {
                    failed.store(true, std::memory_order_relaxed);
                    return;
                }
            }
        };
        const uint32_t strips = waveletStripCount(h);
        const uint32_t nThreads = (strips >= DECODE_THREADS * 2u) ? DECODE_THREADS : 1u;
        if (nThreads == 1u) {
            decodeRows(0, h);
        } else {
            std::vector<std::thread> workers;
            workers.reserve(nThreads - 1u);
            for (uint32_t t = 1u; t < nThreads; ++t) {
                const uint32_t y0 = std::min(h, ((strips * t) / nThreads) * STRIP_HEIGHT);
                const uint32_t y1 = std::min(h, ((strips * (t + 1u)) / nThreads) * STRIP_HEIGHT);
                workers.emplace_back(decodeRows, y0, y1);
            }
            decodeRows(0, std::min(h, (strips / nThreads) * STRIP_HEIGHT));
            for (auto& th : workers) th.join();
        }
        if (failed.load(std::memory_order_acquire)) {
            lastError_ = "Failed to decode compressed row";
            return false;
        }
        return true;
    }

    const uint32_t srcRowBytes = packedRowBytes(w, PIXEL_PACKED10);
    for (uint32_t y = 0; y < h; ++y) {
        unpack10Row(packedScratch_.data() + static_cast<size_t>(y) * srcRowBytes,
                    outRaw16 + static_cast<size_t>(y) * w, w);
    }
    return true;
}

double RawVideoReader::benchmarkSequentialWrite(const std::string& tempFilePath, uint32_t sizeMb, std::string& error) {
    const int fd = ::open(tempFilePath.c_str(), O_CREAT | O_TRUNC | O_WRONLY, 0644);
    if (fd < 0) {
        error = std::string("open failed: ") + std::strerror(errno);
        return -1.0;
    }
    const double mbps = benchmarkSequentialWriteFd(fd, sizeMb, error);
    ::unlink(tempFilePath.c_str());
    return mbps;
}

double RawVideoReader::benchmarkSequentialWriteFd(int fd, uint32_t sizeMb, std::string& error) {
    if (fd < 0) {
        error = "invalid fd";
        return -1.0;
    }

    constexpr size_t CHUNK = 4u * 1024u * 1024u;  // 4 MB sequential chunks
    std::vector<uint8_t> buf(CHUNK);
    // Non-zero pseudo-random pattern so flash controllers cannot deduplicate/zero-compress it.
    uint32_t x = 0x12345678u;
    for (size_t i = 0; i < CHUNK; i += 4) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
        std::memcpy(&buf[i], &x, 4);
    }

    const uint64_t totalBytes = static_cast<uint64_t>(sizeMb) * 1024u * 1024u;
    uint64_t written = 0;
    const auto t0 = std::chrono::steady_clock::now();

    while (written < totalBytes) {
        const size_t toWrite = static_cast<size_t>(std::min<uint64_t>(CHUNK, totalBytes - written));
        const uint8_t* p = buf.data();
        size_t rem = toWrite;
        while (rem > 0) {
            const ssize_t n = ::write(fd, p, rem);
            if (n < 0) {
                if (errno == EINTR) continue;
                error = std::string("write failed: ") + std::strerror(errno);
                ::close(fd);
                return -1.0;
            }
            if (n == 0) {
                error = "write returned 0 (disk full?)";
                ::close(fd);
                return -1.0;
            }
            p += n;
            rem -= static_cast<size_t>(n);
        }
        written += toWrite;
    }
    ::fsync(fd);
    const auto t1 = std::chrono::steady_clock::now();
    ::close(fd);

    const double secs = std::chrono::duration<double>(t1 - t0).count();
    if (secs <= 0.0) return 0.0;
    return static_cast<double>(sizeMb) / secs;
}

}  // namespace rbraw
