#pragma once

// .rbraw v1 binary container specification, 10-bit Bayer packing, and fast lossless Bayer codec.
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
    PIXEL_PACKED10 = 1,    // 4x 10-bit samples tightly packed into 5 little-endian bytes
    PIXEL_RAW16 = 2,       // 16-bit little-endian samples (2 bytes/px)
    PIXEL_LOSSLESS10 = 3,  // Row-independent same-CFA DPCM + adaptive Golomb-Rice (bit-exact 10-bit)
};

static constexpr uint32_t ROW_FLAG_RAW_PACKED10 = 0x80000000u;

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
    uint32_t payloadSize;         // packed/compressed pixel payload bytes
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
    if (pixelFormat == PIXEL_PACKED10 || pixelFormat == PIXEL_LOSSLESS10) {
        return ((width + 3u) / 4u) * 5u;
    }
    return width * 2u;
}

// Maximum payload bytes needed for one frame (exact for PACKED10/RAW16, strict upper bound for LOSSLESS10).
inline uint32_t maxPayloadBytes(uint32_t width, uint32_t height, uint32_t pixelFormat) {
    if (pixelFormat == PIXEL_LOSSLESS10) {
        return height * sizeof(uint32_t) + packedRowBytes(width, PIXEL_PACKED10) * height;
    }
    return packedRowBytes(width, pixelFormat) * height;
}

inline uint32_t payloadBytes(uint32_t width, uint32_t height, uint32_t pixelFormat) {
    return maxPayloadBytes(width, height, pixelFormat);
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

inline uint32_t bitWidth11(uint32_t mask) {
    return mask == 0u ? 0u : (32u - static_cast<uint32_t>(__builtin_clz(mask)));
}

inline void packBlockBits(const uint16_t* __restrict u, uint32_t count, uint32_t bits, uint8_t* __restrict dst) {
    if (bits == 0u) return;
    uint64_t acc = 0;
    uint32_t nbits = 0;
    uint32_t pos = 0;
    for (uint32_t i = 0; i < count; ++i) {
        acc |= static_cast<uint64_t>(u[i]) << nbits;
        nbits += bits;
        if (nbits >= 32u) {
            const uint32_t w = static_cast<uint32_t>(acc);
            std::memcpy(dst + pos, &w, 4u);
            pos += 4u;
            acc >>= 32u;
            nbits -= 32u;
        }
    }
    while (nbits > 0u) {
        dst[pos++] = static_cast<uint8_t>(acc & 0xFFu);
        acc >>= 8u;
        nbits = nbits > 8u ? (nbits - 8u) : 0u;
    }
}

inline void unpackBlockBits(const uint8_t* __restrict src, uint32_t byteLen, uint32_t count, uint32_t bits,
                            uint16_t* __restrict u) {
    if (bits == 0u) {
        std::memset(u, 0, count * sizeof(uint16_t));
        return;
    }
    const uint32_t mask = (1u << bits) - 1u;
    uint64_t acc = 0;
    uint32_t nbits = 0;
    uint32_t pos = 0;
    for (uint32_t i = 0; i < count; ++i) {
        if (nbits < bits) {
            if (pos + 4u <= byteLen) {
                uint32_t w;
                std::memcpy(&w, src + pos, 4u);
                acc |= static_cast<uint64_t>(w) << nbits;
                pos += 4u;
                nbits += 32u;
            } else {
                while (nbits < bits && pos < byteLen) {
                    acc |= static_cast<uint64_t>(src[pos++]) << nbits;
                    nbits += 8u;
                }
            }
        }
        u[i] = static_cast<uint16_t>(acc & mask);
        acc >>= bits;
        nbits -= bits;
    }
}

// Fast bit-exact lossless 10-bit Bayer row encoder: same-CFA horizontal DPCM + 16-pixel block bitpacking.
// Each block of up to 16 even/odd pixel pairs stores a 1-byte header `(b0 | (b1 << 4))` followed by
// byte-aligned packed zigzag deltas (`(count * b + 7) / 8` bytes per channel). Zero per-pixel branches.
// Falls back to PACKED10 (`ROW_FLAG_RAW_PACKED10`) if compressed size >= PACKED10.
inline uint32_t encodeLossless10Row(const uint16_t* __restrict src, uint8_t* __restrict dst, uint32_t width) {
    const uint32_t rawBytes = packedRowBytes(width, PIXEL_PACKED10);
    if (width < 4u || rawBytes < 12u) {
        pack10Row(src, dst, width);
        return ROW_FLAG_RAW_PACKED10 | rawBytes;
    }

    uint32_t p0 = src[0] > 1023u ? 1023u : src[0];
    uint32_t p1 = src[1] > 1023u ? 1023u : src[1];
    // 3-byte seed: p0 (10 bits) | p1 (10 bits)
    const uint32_t seed = p0 | (p1 << 10);
    dst[0] = static_cast<uint8_t>(seed);
    dst[1] = static_cast<uint8_t>(seed >> 8);
    dst[2] = static_cast<uint8_t>(seed >> 16);
    uint32_t outPos = 3u;

    int32_t prev0 = static_cast<int32_t>(p0);
    int32_t prev1 = static_cast<int32_t>(p1);
    uint16_t u0[16];
    uint16_t u1[16];

    uint32_t x = 2u;
    while (x < width) {
        const uint32_t pairs = std::min<uint32_t>(16u, (width - x) >> 1);
        uint32_t m0 = 0u;
        uint32_t m1 = 0u;
        for (uint32_t i = 0; i < pairs; ++i) {
            const int32_t v0 = static_cast<int32_t>(src[x] > 1023u ? 1023u : src[x]);
            const int32_t v1 = static_cast<int32_t>(src[x + 1u] > 1023u ? 1023u : src[x + 1u]);
            const int32_t d0 = v0 - prev0;
            const int32_t d1 = v1 - prev1;
            prev0 = v0;
            prev1 = v1;
            // Branchless ZigZag for signed int32
            const uint32_t z0 = static_cast<uint32_t>((d0 << 1) ^ (d0 >> 31));
            const uint32_t z1 = static_cast<uint32_t>((d1 << 1) ^ (d1 >> 31));
            u0[i] = static_cast<uint16_t>(z0);
            u1[i] = static_cast<uint16_t>(z1);
            m0 |= z0;
            m1 |= z1;
            x += 2u;
        }
        const uint32_t b0 = bitWidth11(m0);
        const uint32_t b1 = bitWidth11(m1);
        const uint32_t bytes0 = (pairs * b0 + 7u) >> 3;
        const uint32_t bytes1 = (pairs * b1 + 7u) >> 3;
        if (outPos + 1u + bytes0 + bytes1 >= rawBytes) {
            pack10Row(src, dst, width);
            return ROW_FLAG_RAW_PACKED10 | rawBytes;
        }
        dst[outPos++] = static_cast<uint8_t>((b0 & 0x0Fu) | ((b1 & 0x0Fu) << 4));
        packBlockBits(u0, pairs, b0, dst + outPos);
        outPos += bytes0;
        packBlockBits(u1, pairs, b1, dst + outPos);
        outPos += bytes1;
    }
    return outPos;
}

// Decodes one row encoded by `encodeLossless10Row` back into `width` 16-bit samples (0..1023).
inline bool decodeLossless10Row(const uint8_t* __restrict src, uint32_t rowDesc, uint16_t* __restrict dst,
                                uint32_t width) {
    const uint32_t len = rowDesc & 0x7FFFFFFFu;
    if ((rowDesc & ROW_FLAG_RAW_PACKED10) != 0u) {
        if (len != packedRowBytes(width, PIXEL_PACKED10)) return false;
        unpack10Row(src, dst, width);
        return true;
    }
    if (width < 4u || len < 3u) return false;

    const uint32_t seed = static_cast<uint32_t>(src[0]) | (static_cast<uint32_t>(src[1]) << 8) |
                          (static_cast<uint32_t>(src[2]) << 16);
    int32_t prev0 = static_cast<int32_t>(seed & 0x3FFu);
    int32_t prev1 = static_cast<int32_t>((seed >> 10) & 0x3FFu);
    dst[0] = static_cast<uint16_t>(prev0);
    dst[1] = static_cast<uint16_t>(prev1);
    uint32_t inPos = 3u;

    uint16_t u0[16];
    uint16_t u1[16];
    uint32_t x = 2u;
    while (x < width) {
        if (inPos >= len) return false;
        const uint8_t hdr = src[inPos++];
        const uint32_t b0 = hdr & 0x0Fu;
        const uint32_t b1 = (hdr >> 4) & 0x0Fu;
        if (b0 > 11u || b1 > 11u) return false;
        const uint32_t pairs = std::min<uint32_t>(16u, (width - x) >> 1);
        const uint32_t bytes0 = (pairs * b0 + 7u) >> 3;
        const uint32_t bytes1 = (pairs * b1 + 7u) >> 3;
        if (inPos + bytes0 + bytes1 > len) return false;

        unpackBlockBits(src + inPos, bytes0, pairs, b0, u0);
        inPos += bytes0;
        unpackBlockBits(src + inPos, bytes1, pairs, b1, u1);
        inPos += bytes1;

        for (uint32_t i = 0; i < pairs; ++i) {
            const uint32_t z0 = u0[i];
            const uint32_t z1 = u1[i];
            const int32_t d0 = static_cast<int32_t>((z0 >> 1) ^ -static_cast<int32_t>(z0 & 1u));
            const int32_t d1 = static_cast<int32_t>((z1 >> 1) ^ -static_cast<int32_t>(z1 & 1u));
            prev0 += d0;
            prev1 += d1;
            dst[x] = static_cast<uint16_t>(prev0);
            dst[x + 1u] = static_cast<uint16_t>(prev1);
            x += 2u;
        }
    }
    return true;
}

}  // namespace rbraw
