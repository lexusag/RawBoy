#pragma once

#include "rbraw_format.h"

#include <cstdint>
#include <string>
#include <vector>

namespace rbraw {

struct DecodedFrameMeta {
    RbrawFrameHeader header{};
    uint16_t activeShadingCols = 0;
    uint16_t activeShadingRows = 0;
    std::vector<float> activeShading;
};

/**
 * Random-access reader for .rbraw v1 files (with automatic crash-recovery scan if unfinalized).
 * Used for on-phone 24 fps RAW playback and single-frame / CinemaDNG export.
 */
class RawVideoReader {
public:
    RawVideoReader() = default;
    ~RawVideoReader();

    RawVideoReader(const RawVideoReader&) = delete;
    RawVideoReader& operator=(const RawVideoReader&) = delete;

    // Takes ownership of `fd`.
    bool openFd(int fd);
    bool openPath(const std::string& path);
    void close();

    bool isOpen() const { return fd_ >= 0; }
    const RbrawFileHeader& header() const { return header_; }
    uint32_t frameCount() const { return static_cast<uint32_t>(index_.size()); }
    int64_t frameTimestampNs(uint32_t index) const;

    // Reads frame `index` and unpacks it into `outRaw16` (must hold cropWidth * cropHeight * 2 bytes).
    bool readFrameUnpacked(uint32_t index, uint16_t* outRaw16, DecodedFrameMeta& outMeta);

    std::string lastError() const { return lastError_; }

    // Sequential storage write benchmark (writes `sizeMb` MB in 4 MB chunks + fsync, then unlinks).
    // Returns sustained throughput in MB/s, or <= 0 on error.
    static double benchmarkSequentialWrite(const std::string& tempFilePath, uint32_t sizeMb, std::string& error);
    // The same on an already open, writable `fd` (an external drive's file through the Storage Access
    // Framework). Takes ownership of `fd` and closes it; the caller deletes the file.
    static double benchmarkSequentialWriteFd(int fd, uint32_t sizeMb, std::string& error);

private:
    bool readExactAt(uint64_t offset, void* dst, size_t len);
    bool loadIndexOrRecover();
    bool loadShadingAt(uint64_t frameOffset, uint16_t& cols, uint16_t& rows, std::vector<float>& out);

    int fd_ = -1;
    uint64_t fileSize_ = 0;
    RbrawFileHeader header_{};
    std::vector<RbrawIndexEntry> index_;
    std::vector<uint64_t> shadingFrameOffset_;  // nearest <= frame offset that carries shading
    std::vector<uint8_t> packedScratch_;

    // Cached last shading map to avoid redundant reads during sequential playback.
    uint64_t cachedShadingOffset_ = UINT64_MAX;
    uint16_t cachedShadingCols_ = 0;
    uint16_t cachedShadingRows_ = 0;
    std::vector<float> cachedShading_;

    std::string lastError_;
};

}  // namespace rbraw
