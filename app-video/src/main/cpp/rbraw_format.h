#pragma once

// .rbraw v1 binary container specification and 10-bit Bayer packing helpers.
// All fields are little-endian (native on ARM64 / x86_64).

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstring>

namespace rbraw {

static constexpr char FILE_MAGIC[8] = {'R', 'B', 'R', 'A', 'W', '0', '0', '1'};
static constexpr char FRAME_MAGIC[4] = {'R', 'B', 'F', 'M'};
static constexpr char INDEX_MAGIC[4] = {'R', 'B', 'I', 'X'};

static constexpr uint32_t FORMAT_VERSION = 1;
static constexpr uint32_t FILE_HEADER_SIZE = 4096;
static constexpr uint32_t FRAME_ALIGN = 4096;

enum PixelFormat : uint32_t {
    PIXEL_PACKED10 = 1,  // 4x 10-bit samples tightly packed into 5 little-endian bytes
    PIXEL_RAW16 = 2,     // 16-bit little-endian samples (2 bytes/px)
};

enum FrameFlags : uint32_t {
    FLAG_AE_LOCKED = 1u << 0,
    FLAG_MANUAL_EXPOSURE = 1u << 1,
    FLAG_HAS_SHADING = 1u << 2,
};

#pragma pack(push, 1)
struct RbrawFileHeader {
    char magic[8];
    uint32_t version;
    uint32_t headerSize;

    uint32_t sensorWidth;
    uint32_t sensorHeight;
    uint32_t cropX;
    uint32_t cropY;
    uint32_t cropWidth;
    uint32_t cropHeight;

    uint32_t cfaPattern;         // Camera2: 0=RGGB, 1=GRBG, 2=GBRG, 3=BGGR
    uint32_t pixelFormat;        // PixelFormat
    uint32_t whiteLevel;         // e.g. 1023
    uint32_t sensorOrientation;  // 0, 90, 180, 270

    uint32_t targetFpsNum;       // e.g. 24
    uint32_t targetFpsDen;       // e.g. 1

    uint32_t illuminant1;
    uint32_t illuminant2;

    float colorMatrix1[9];
    float colorMatrix2[9];
    float calibration1[9];
    float calibration2[9];
    float forwardMatrix1[9];
    float forwardMatrix2[9];
    float cameraToSrgb[9];

    float focalLengthMm;
    float apertureF;
    float extraBlack;

    char cameraModel[64];
    char lensLabel[16];

    uint32_t timestampSource;     // 1 = REALTIME (CLOCK_BOOTTIME), 0 = UNKNOWN
    uint32_t audioSampleRate;     // e.g. 48000
    uint32_t audioChannels;       // e.g. 2
    uint32_t audioBitsPerSample;  // e.g. 16

    int64_t audioOffsetUs;        // audioStartBoottimeUs - frame0MidpointBoottimeUs
    uint64_t indexOffset;         // byte offset of RBIX footer (0 if unfinalized)

    uint32_t frameCount;
    uint32_t droppedFrames;

    uint8_t reserved[FILE_HEADER_SIZE - 456];
};

struct RbrawFrameHeader {
    char magic[4];                // "RBFM"
    uint32_t frameIndex;
    int64_t timestampNs;          // SENSOR_TIMESTAMP (exposure start)
    int64_t exposureTimeNs;       // SENSOR_EXPOSURE_TIME
    int64_t frameDurationNs;      // SENSOR_FRAME_DURATION
    uint32_t iso;                 // SENSOR_SENSITIVITY
    uint32_t postRawBoost;        // CONTROL_POST_RAW_SENSITIVITY_BOOST (100 = 1.0x)
    float focusDistance;          // LENS_FOCUS_DISTANCE (diopters)
    float blackLevel[4];          // SENSOR_DYNAMIC_BLACK_LEVEL (2x2 row-major)
    float asShotNeutral[3];       // SENSOR_NEUTRAL_COLOR_POINT
    float noiseProfile[2];        // mean S, mean O
    uint16_t shadingCols;         // 0 if unchanged since previous frame
    uint16_t shadingRows;
    uint32_t payloadSize;         // packed pixel payload bytes
    uint32_t shadingBytes;        // shadingCols * shadingRows * 4 * sizeof(float)
    uint32_t flags;               // FrameFlags
    uint32_t reserved[8];
};

struct RbrawIndexHeader {
    char magic[4];                // "RBIX"
    uint32_t count;
};

struct RbrawIndexEntry {
    uint64_t fileOffset;
    int64_t timestampNs;
    uint32_t payloadSize;
    uint32_t flags;
};
#pragma pack(pop)

static_assert(sizeof(RbrawFileHeader) == FILE_HEADER_SIZE, "RbrawFileHeader must be 4096 bytes");
static_assert(sizeof(RbrawFrameHeader) == 128, "RbrawFrameHeader must be 128 bytes");
static_assert(sizeof(RbrawIndexHeader) == 8, "RbrawIndexHeader must be 8 bytes");
static_assert(sizeof(RbrawIndexEntry) == 24, "RbrawIndexEntry must be 24 bytes");

inline uint32_t packedRowBytes(uint32_t width, uint32_t pixelFormat) {
    if (pixelFormat == PIXEL_PACKED10) {
        return ((width + 3u) / 4u) * 5u;
    }
    return width * 2u;
}

inline uint32_t payloadBytes(uint32_t width, uint32_t height, uint32_t pixelFormat) {
    return packedRowBytes(width, pixelFormat) * height;
}

inline uint64_t alignUp(uint64_t offset, uint64_t align) {
    return (offset + align - 1u) & ~(align - 1u);
}

// Packs `width` 16-bit sensor samples (0..1023) into 5 bytes per 4 pixels (little-endian 40-bit word).
// `width` must be a multiple of 4.
inline void pack10Row(const uint16_t* __restrict src, uint8_t* __restrict dst, uint32_t width) {
    const uint32_t groups = width >> 2;
    for (uint32_t g = 0; g < groups; ++g) {
        uint64_t p0 = src[0] > 1023u ? 1023u : src[0];
        uint64_t p1 = src[1] > 1023u ? 1023u : src[1];
        uint64_t p2 = src[2] > 1023u ? 1023u : src[2];
        uint64_t p3 = src[3] > 1023u ? 1023u : src[3];
        uint64_t w = p0 | (p1 << 10) | (p2 << 20) | (p3 << 30);
        dst[0] = static_cast<uint8_t>(w);
        dst[1] = static_cast<uint8_t>(w >> 8);
        dst[2] = static_cast<uint8_t>(w >> 16);
        dst[3] = static_cast<uint8_t>(w >> 24);
        dst[4] = static_cast<uint8_t>(w >> 32);
        src += 4;
        dst += 5;
    }
}

// Unpacks `width` pixels from 5-byte groups back into 16-bit samples (0..1023).
// `width` must be a multiple of 4.
inline void unpack10Row(const uint8_t* __restrict src, uint16_t* __restrict dst, uint32_t width) {
    const uint32_t groups = width >> 2;
    for (uint32_t g = 0; g < groups; ++g) {
        uint64_t w = static_cast<uint64_t>(src[0]) |
                     (static_cast<uint64_t>(src[1]) << 8) |
                     (static_cast<uint64_t>(src[2]) << 16) |
                     (static_cast<uint64_t>(src[3]) << 24) |
                     (static_cast<uint64_t>(src[4]) << 32);
        dst[0] = static_cast<uint16_t>(w & 0x3FFu);
        dst[1] = static_cast<uint16_t>((w >> 10) & 0x3FFu);
        dst[2] = static_cast<uint16_t>((w >> 20) & 0x3FFu);
        dst[3] = static_cast<uint16_t>((w >> 30) & 0x3FFu);
        src += 5;
        dst += 4;
    }
}

}  // namespace rbraw
