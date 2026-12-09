#pragma once

// .rbraw v1 binary container specification, 10-bit Bayer packing, and fast lossless Bayer codec.
// All fields are little-endian (native on ARM64 / x86_64).

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

namespace rbraw {

static constexpr char FILE_MAGIC[8] = {'R', 'B', 'R', 'A', 'W', '0', '0', '1'};
static constexpr char FRAME_MAGIC[4] = {'R', 'B', 'F', 'M'};
static constexpr char INDEX_MAGIC[4] = {'R', 'B', 'I', 'X'};

static constexpr uint32_t FORMAT_VERSION = 1;
static constexpr uint32_t FILE_HEADER_SIZE = 4096;
static constexpr uint32_t FRAME_ALIGN = 4096;

enum PixelFormat : uint32_t {
    PIXEL_PACKED10 = 1,       // 4x 10-bit samples tightly packed into 5 little-endian bytes
    PIXEL_RAW16 = 2,          // 16-bit little-endian samples (2 bytes/px)
    PIXEL_LOSSLESS10 = 3,     // Row-independent same-CFA DPCM + 16-px block bitpacking (bit-exact 10-bit)
    PIXEL_LOSSLESS10_2D = 4,  // 16-row strip 2D MED same-CFA DPCM + adaptive Golomb-Rice (bit-exact 10-bit)
    PIXEL_COMPAND8 = 5,       // Shot-noise-matched 10->8-bit companding LUT + same-CFA DPCM + block bitpacking
    PIXEL_WAVELET10 = 6,      // 16-row strip 2-level 2D 5/3 integer wavelet per Bayer plane + ISO-aware quant + Rice
};

static constexpr uint32_t ROW_FLAG_RAW_PACKED10 = 0x80000000u;
static constexpr uint32_t ROW_FLAG_RAW_8BIT = 0x80000000u;
static constexpr uint32_t STRIP_HEIGHT = 16u;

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

inline bool isVariablePayloadFormat(uint32_t pixelFormat) {
    return pixelFormat == PIXEL_LOSSLESS10 || pixelFormat == PIXEL_LOSSLESS10_2D ||
           pixelFormat == PIXEL_COMPAND8 || pixelFormat == PIXEL_WAVELET10;
}

inline uint32_t waveletStripCount(uint32_t height) {
    return (height + STRIP_HEIGHT - 1u) / STRIP_HEIGHT;
}

inline uint32_t packedRowBytes(uint32_t width, uint32_t pixelFormat) {
    if (pixelFormat == PIXEL_PACKED10 || pixelFormat == PIXEL_LOSSLESS10 ||
        pixelFormat == PIXEL_LOSSLESS10_2D || pixelFormat == PIXEL_WAVELET10) {
        return ((width + 3u) / 4u) * 5u;
    }
    if (pixelFormat == PIXEL_COMPAND8) {
        return width;
    }
    return width * 2u;
}

// Maximum payload bytes needed for one frame (exact for PACKED10/RAW16, strict upper bound for compressed formats).
inline uint32_t maxPayloadBytes(uint32_t width, uint32_t height, uint32_t pixelFormat) {
    if (pixelFormat == PIXEL_LOSSLESS10 || pixelFormat == PIXEL_LOSSLESS10_2D) {
        return height * static_cast<uint32_t>(sizeof(uint32_t)) + packedRowBytes(width, PIXEL_PACKED10) * height;
    }
    if (pixelFormat == PIXEL_COMPAND8) {
        return height * static_cast<uint32_t>(sizeof(uint32_t)) + width * height;
    }
    if (pixelFormat == PIXEL_WAVELET10) {
        const uint32_t strips = waveletStripCount(height);
        // Strip table + 4-byte header per strip + worst-case PACKED10 fallback for all rows.
        return strips * (static_cast<uint32_t>(sizeof(uint32_t)) + 4u) + packedRowBytes(width, PIXEL_PACKED10) * height;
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

// --- MIPI RAW10 (Android ImageFormat.RAW10) row unpacker ---
// Layout: every 4 pixels occupy 5 bytes: [p0_hi, p1_hi, p2_hi, p3_hi, (p3_lo<<6)|(p2_lo<<4)|(p1_lo<<2)|p0_lo].
// Supports any even `cropX` and `cropWidth` (multiple of 4).
inline void unpackMipiRaw10Row(const uint8_t* __restrict srcRow, uint16_t* __restrict dst, uint32_t cropX,
                               uint32_t cropWidth) {
    uint32_t x = cropX;
    uint32_t out = 0;
    if ((x & 3u) != 0u) {
        // Unpack the partial leading 4-pixel group (cropX is even, so offset is 2).
        const uint8_t* g = srcRow + (x >> 2) * 5u;
        const uint8_t lsb = g[4];
        dst[out++] = static_cast<uint16_t>((static_cast<uint32_t>(g[2]) << 2) | ((lsb >> 4) & 3u));
        dst[out++] = static_cast<uint16_t>((static_cast<uint32_t>(g[3]) << 2) | ((lsb >> 6) & 3u));
        x += 2u;
    }
    const uint8_t* g = srcRow + (x >> 2) * 5u;
    while (out + 4u <= cropWidth) {
        const uint8_t lsb = g[4];
        dst[out] = static_cast<uint16_t>((static_cast<uint32_t>(g[0]) << 2) | (lsb & 3u));
        dst[out + 1u] = static_cast<uint16_t>((static_cast<uint32_t>(g[1]) << 2) | ((lsb >> 2) & 3u));
        dst[out + 2u] = static_cast<uint16_t>((static_cast<uint32_t>(g[2]) << 2) | ((lsb >> 4) & 3u));
        dst[out + 3u] = static_cast<uint16_t>((static_cast<uint32_t>(g[3]) << 2) | ((lsb >> 6) & 3u));
        g += 5u;
        out += 4u;
    }
    if (out < cropWidth) {
        // Remaining 2 pixels when cropX % 4 == 2.
        const uint8_t lsb = g[4];
        dst[out++] = static_cast<uint16_t>((static_cast<uint32_t>(g[0]) << 2) | (lsb & 3u));
        dst[out++] = static_cast<uint16_t>((static_cast<uint32_t>(g[1]) << 2) | ((lsb >> 2) & 3u));
    }
}

// --- PIXEL_COMPAND8: shot-noise-matched 10-bit -> 8-bit companding LUT + DPCM + block bitpacking ---
// Piecewise power-of-2 steps covering 0..1023 with 256 codes:
//   0..79   -> 0..79   (step 1, exact 1:1 in shadows and around black level 64)
//   80..175 -> 80..127 (step 2, max error 1 DN)
//   176..431 -> 128..191 (step 4, max error 2 DN)
//   432..863 -> 192..245 (step 8, max error 4 DN)
//   864..1023 -> 246..255 (step 16, max error 8 DN; code 255 decodes to 1023)
inline uint8_t compand10To8(uint16_t v) {
    if (v > 1023u) v = 1023u;
    if (v < 80u) return static_cast<uint8_t>(v);
    if (v < 176u) return static_cast<uint8_t>(80u + ((v - 80u) >> 1));
    if (v < 432u) return static_cast<uint8_t>(128u + ((v - 176u) >> 2));
    if (v < 864u) return static_cast<uint8_t>(192u + ((v - 432u) >> 3));
    return static_cast<uint8_t>(246u + ((v - 864u) >> 4));
}

inline uint16_t expand8To10(uint8_t c) {
    if (c < 80u) return c;
    if (c < 128u) return static_cast<uint16_t>(80u + ((static_cast<uint32_t>(c) - 80u) << 1));
    if (c < 192u) return static_cast<uint16_t>(176u + ((static_cast<uint32_t>(c) - 128u) << 2) + 2u);
    if (c < 246u) return static_cast<uint16_t>(432u + ((static_cast<uint32_t>(c) - 192u) << 3) + 4u);
    return static_cast<uint16_t>(864u + ((static_cast<uint32_t>(c) - 246u) << 4) + 8u);
}

inline uint32_t encodeCompand8Row(const uint16_t* __restrict src, uint8_t* __restrict dst, uint32_t width) {
    if (width < 4u) {
        for (uint32_t x = 0; x < width; ++x) dst[x] = compand10To8(src[x]);
        return ROW_FLAG_RAW_8BIT | width;
    }

    const uint8_t c0 = compand10To8(src[0]);
    const uint8_t c1 = compand10To8(src[1]);
    dst[0] = c0;
    dst[1] = c1;
    uint32_t outPos = 2u;

    int32_t prev0 = static_cast<int32_t>(c0);
    int32_t prev1 = static_cast<int32_t>(c1);
    uint16_t u0[16];
    uint16_t u1[16];

    uint32_t x = 2u;
    while (x < width) {
        const uint32_t pairs = std::min<uint32_t>(16u, (width - x) >> 1);
        uint32_t m0 = 0u;
        uint32_t m1 = 0u;
        for (uint32_t i = 0; i < pairs; ++i) {
            const int32_t v0 = static_cast<int32_t>(compand10To8(src[x]));
            const int32_t v1 = static_cast<int32_t>(compand10To8(src[x + 1u]));
            const int32_t d0 = v0 - prev0;
            const int32_t d1 = v1 - prev1;
            prev0 = v0;
            prev1 = v1;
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
        if (outPos + 1u + bytes0 + bytes1 >= width) {
            for (uint32_t k = 0; k < width; ++k) dst[k] = compand10To8(src[k]);
            return ROW_FLAG_RAW_8BIT | width;
        }
        dst[outPos++] = static_cast<uint8_t>((b0 & 0x0Fu) | ((b1 & 0x0Fu) << 4));
        packBlockBits(u0, pairs, b0, dst + outPos);
        outPos += bytes0;
        packBlockBits(u1, pairs, b1, dst + outPos);
        outPos += bytes1;
    }
    return outPos;
}

inline bool decodeCompand8Row(const uint8_t* __restrict src, uint32_t rowDesc, uint16_t* __restrict dst,
                              uint32_t width) {
    const uint32_t len = rowDesc & 0x7FFFFFFFu;
    if ((rowDesc & ROW_FLAG_RAW_8BIT) != 0u) {
        if (len != width) return false;
        for (uint32_t x = 0; x < width; ++x) dst[x] = expand8To10(src[x]);
        return true;
    }
    if (width < 4u || len < 2u) return false;

    int32_t prev0 = static_cast<int32_t>(src[0]);
    int32_t prev1 = static_cast<int32_t>(src[1]);
    dst[0] = expand8To10(static_cast<uint8_t>(prev0));
    dst[1] = expand8To10(static_cast<uint8_t>(prev1));
    uint32_t inPos = 2u;

    uint16_t u0[16];
    uint16_t u1[16];
    uint32_t x = 2u;
    while (x < width) {
        if (inPos >= len) return false;
        const uint8_t hdr = src[inPos++];
        const uint32_t b0 = hdr & 0x0Fu;
        const uint32_t b1 = (hdr >> 4) & 0x0Fu;
        if (b0 > 9u || b1 > 9u) return false;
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
            prev0 += static_cast<int32_t>((z0 >> 1) ^ -static_cast<int32_t>(z0 & 1u));
            prev1 += static_cast<int32_t>((z1 >> 1) ^ -static_cast<int32_t>(z1 & 1u));
            dst[x] = expand8To10(static_cast<uint8_t>(std::clamp(prev0, 0, 255)));
            dst[x + 1u] = expand8To10(static_cast<uint8_t>(std::clamp(prev1, 0, 255)));
            x += 2u;
        }
    }
    return true;
}

// --- Bitstream & Adaptive Golomb-Rice helpers (shared by LOSSLESS10_2D and WAVELET10) ---
struct BitWriter {
    uint8_t* dst;
    uint32_t cap;
    uint32_t pos = 0;
    uint64_t acc = 0;
    uint32_t nbits = 0;
    bool overflow = false;

    BitWriter(uint8_t* out, uint32_t capacity) : dst(out), cap(capacity) {}

    inline void putBits(uint32_t val, uint32_t bits) {
        if (bits == 0u || overflow) return;
        acc |= static_cast<uint64_t>(val & ((1u << bits) - 1u)) << nbits;
        nbits += bits;
        if (nbits >= 32u) {
            if (pos + 4u <= cap) {
                const uint32_t w = static_cast<uint32_t>(acc);
                std::memcpy(dst + pos, &w, 4u);
                pos += 4u;
                acc >>= 32u;
                nbits -= 32u;
            } else {
                while (nbits >= 8u) {
                    if (pos >= cap) {
                        overflow = true;
                        return;
                    }
                    dst[pos++] = static_cast<uint8_t>(acc & 0xFFu);
                    acc >>= 8u;
                    nbits -= 8u;
                }
            }
        }
    }

    // Golomb-Rice with escape at q >= 16 (raw `escBits` value).
    inline void putRice(uint32_t z, uint32_t k, uint32_t escBits = 11u) {
        const uint32_t q = z >> k;
        if (q < 16u) {
            const uint32_t total = q + 1u + k;
            const uint32_t code = (1u << q) | ((z & ((1u << k) - 1u)) << (q + 1u));
            putBits(code, total);
        } else {
            putBits(1u << 16u, 17u);
            putBits(z, escBits);
        }
    }

    inline uint32_t finish() {
        if (overflow) return cap + 1u;
        while (nbits > 0u) {
            if (pos >= cap) {
                overflow = true;
                return cap + 1u;
            }
            dst[pos++] = static_cast<uint8_t>(acc & 0xFFu);
            acc >>= 8u;
            nbits = nbits > 8u ? (nbits - 8u) : 0u;
        }
        return pos;
    }
};

struct BitReader {
    const uint8_t* src;
    uint32_t len;
    uint32_t pos = 0;
    uint64_t acc = 0;
    uint32_t nbits = 0;
    bool eof = false;

    BitReader(const uint8_t* in, uint32_t length) : src(in), len(length) {}

    inline void refill(uint32_t need) {
        if (nbits < need) {
            if (pos + 4u <= len) {
                uint32_t w;
                std::memcpy(&w, src + pos, 4u);
                acc |= static_cast<uint64_t>(w) << nbits;
                pos += 4u;
                nbits += 32u;
            }
            while (nbits < need && pos < len) {
                acc |= static_cast<uint64_t>(src[pos++]) << nbits;
                nbits += 8u;
            }
        }
    }

    inline uint32_t getBits(uint32_t bits) {
        if (bits == 0u) return 0u;
        refill(bits);
        if (nbits < bits) {
            eof = true;
            return 0u;
        }
        const uint32_t v = static_cast<uint32_t>(acc & ((1u << bits) - 1u));
        acc >>= bits;
        nbits -= bits;
        return v;
    }

    inline uint32_t getRice(uint32_t k, uint32_t escBits = 11u) {
        refill(32u);
        if (nbits == 0u) {
            eof = true;
            return 0u;
        }
        const uint32_t tz = (acc == 0u) ? nbits : static_cast<uint32_t>(__builtin_ctzll(acc));
        if (tz < 16u && tz < nbits) {
            const uint32_t q = tz;
            acc >>= (q + 1u);
            nbits -= (q + 1u);
            return (q << k) | getBits(k);
        }
        if (tz == 16u && nbits > 16u) {
            acc >>= 17u;
            nbits -= 17u;
            return getBits(escBits);
        }
        eof = true;
        return 0u;
    }
};

struct RiceState {
    uint32_t sum = 16u;
    uint32_t cnt = 4u;

    inline uint32_t k(uint32_t maxK = 9u) const {
        if (sum <= cnt) return 0u;
        // Smallest k such that (cnt << k) >= sum.
        const uint32_t ratio = (sum - 1u) / cnt;
        const uint32_t kv = 32u - static_cast<uint32_t>(__builtin_clz(ratio));
        return kv < maxK ? kv : maxK;
    }

    inline void update(uint32_t z) {
        sum += z;
        cnt += 1u;
        if (cnt >= 32u) {
            sum >>= 1u;
            cnt >>= 1u;
        }
    }
};

inline int32_t medPredict(int32_t a, int32_t b, int32_t c) {
    const int32_t mn = std::min(a, b);
    const int32_t mx = std::max(a, b);
    if (c >= mx) return mn;
    if (c <= mn) return mx;
    return a + b - c;
}

// --- PIXEL_LOSSLESS10_2D: 16-row strip 2D MED same-CFA DPCM + adaptive Golomb-Rice (bit-exact 10-bit) ---
// Pass `srcPrev2 = nullptr` for the first 2 rows of each 16-row strip (horizontal prediction only).
inline uint32_t encodeLossless102dRow(const uint16_t* __restrict src, const uint16_t* __restrict srcPrev2,
                                      uint8_t* __restrict dst, uint32_t width) {
    const uint32_t rawBytes = packedRowBytes(width, PIXEL_PACKED10);
    if (width < 4u || rawBytes < 12u) {
        pack10Row(src, dst, width);
        return ROW_FLAG_RAW_PACKED10 | rawBytes;
    }

    BitWriter bw(dst, rawBytes - 1u);
    RiceState rs0, rs1;

    const int32_t v0Init = static_cast<int32_t>(src[0] > 1023u ? 1023u : src[0]);
    const int32_t v1Init = static_cast<int32_t>(src[1] > 1023u ? 1023u : src[1]);
    bw.putBits(static_cast<uint32_t>(v0Init), 10u);
    bw.putBits(static_cast<uint32_t>(v1Init), 10u);

    int32_t left0 = v0Init;
    int32_t left1 = v1Init;
    if (srcPrev2 == nullptr) {
        for (uint32_t x = 2u; x < width; x += 2u) {
            const int32_t cur0 = static_cast<int32_t>(src[x] > 1023u ? 1023u : src[x]);
            const int32_t cur1 = static_cast<int32_t>(src[x + 1u] > 1023u ? 1023u : src[x + 1u]);
            const int32_t d0 = cur0 - left0;
            const int32_t d1 = cur1 - left1;
            left0 = cur0;
            left1 = cur1;
            const uint32_t z0 = static_cast<uint32_t>((d0 << 1) ^ (d0 >> 31));
            const uint32_t z1 = static_cast<uint32_t>((d1 << 1) ^ (d1 >> 31));
            bw.putRice(z0, rs0.k());
            rs0.update(z0);
            bw.putRice(z1, rs1.k());
            rs1.update(z1);
            if (bw.overflow) break;
        }
    } else {
        int32_t tl0 = static_cast<int32_t>(srcPrev2[0] > 1023u ? 1023u : srcPrev2[0]);
        int32_t tl1 = static_cast<int32_t>(srcPrev2[1] > 1023u ? 1023u : srcPrev2[1]);
        for (uint32_t x = 2u; x < width; x += 2u) {
            const int32_t cur0 = static_cast<int32_t>(src[x] > 1023u ? 1023u : src[x]);
            const int32_t cur1 = static_cast<int32_t>(src[x + 1u] > 1023u ? 1023u : src[x + 1u]);
            const int32_t top0 = static_cast<int32_t>(srcPrev2[x] > 1023u ? 1023u : srcPrev2[x]);
            const int32_t top1 = static_cast<int32_t>(srcPrev2[x + 1u] > 1023u ? 1023u : srcPrev2[x + 1u]);
            const int32_t d0 = cur0 - medPredict(left0, top0, tl0);
            const int32_t d1 = cur1 - medPredict(left1, top1, tl1);
            left0 = cur0;
            left1 = cur1;
            tl0 = top0;
            tl1 = top1;
            const uint32_t z0 = static_cast<uint32_t>((d0 << 1) ^ (d0 >> 31));
            const uint32_t z1 = static_cast<uint32_t>((d1 << 1) ^ (d1 >> 31));
            bw.putRice(z0, rs0.k());
            rs0.update(z0);
            bw.putRice(z1, rs1.k());
            rs1.update(z1);
            if (bw.overflow) break;
        }
    }

    const uint32_t written = bw.finish();
    if (bw.overflow || written >= rawBytes) {
        pack10Row(src, dst, width);
        return ROW_FLAG_RAW_PACKED10 | rawBytes;
    }
    return written;
}

inline bool decodeLossless102dRow(const uint8_t* __restrict src, uint32_t rowDesc,
                                  const uint16_t* __restrict dstPrev2, uint16_t* __restrict dst, uint32_t width) {
    const uint32_t len = rowDesc & 0x7FFFFFFFu;
    if ((rowDesc & ROW_FLAG_RAW_PACKED10) != 0u) {
        if (len != packedRowBytes(width, PIXEL_PACKED10)) return false;
        unpack10Row(src, dst, width);
        return true;
    }
    if (width < 4u || len < 3u) return false;

    BitReader br(src, len);
    RiceState rs0, rs1;
    int32_t left0 = static_cast<int32_t>(br.getBits(10u));
    int32_t left1 = static_cast<int32_t>(br.getBits(10u));
    if (br.eof) return false;
    dst[0] = static_cast<uint16_t>(left0);
    dst[1] = static_cast<uint16_t>(left1);

    if (dstPrev2 == nullptr) {
        for (uint32_t x = 2u; x < width; x += 2u) {
            const uint32_t z0 = br.getRice(rs0.k());
            rs0.update(z0);
            const uint32_t z1 = br.getRice(rs1.k());
            rs1.update(z1);
            if (br.eof) return false;
            left0 += static_cast<int32_t>((z0 >> 1) ^ -static_cast<int32_t>(z0 & 1u));
            left1 += static_cast<int32_t>((z1 >> 1) ^ -static_cast<int32_t>(z1 & 1u));
            dst[x] = static_cast<uint16_t>(left0);
            dst[x + 1u] = static_cast<uint16_t>(left1);
        }
    } else {
        int32_t tl0 = static_cast<int32_t>(dstPrev2[0]);
        int32_t tl1 = static_cast<int32_t>(dstPrev2[1]);
        for (uint32_t x = 2u; x < width; x += 2u) {
            const uint32_t z0 = br.getRice(rs0.k());
            rs0.update(z0);
            const uint32_t z1 = br.getRice(rs1.k());
            rs1.update(z1);
            if (br.eof) return false;
            const int32_t top0 = static_cast<int32_t>(dstPrev2[x]);
            const int32_t top1 = static_cast<int32_t>(dstPrev2[x + 1u]);
            left0 = medPredict(left0, top0, tl0) + static_cast<int32_t>((z0 >> 1) ^ -static_cast<int32_t>(z0 & 1u));
            left1 = medPredict(left1, top1, tl1) + static_cast<int32_t>((z1 >> 1) ^ -static_cast<int32_t>(z1 & 1u));
            tl0 = top0;
            tl1 = top1;
            dst[x] = static_cast<uint16_t>(left0);
            dst[x + 1u] = static_cast<uint16_t>(left1);
        }
    }
    return true;
}

// --- PIXEL_WAVELET10: 16-row strip 2-level 2D LeGall 5/3 integer wavelet per Bayer plane + ISO quant + Rice ---
inline void forward53_1d(int32_t* x, int32_t* tmp, uint32_t n) {
    const uint32_t half = n >> 1;
    int32_t* lo = tmp;
    int32_t* hi = tmp + half;
    for (uint32_t i = 0; i < half; ++i) {
        lo[i] = x[i * 2u];
        hi[i] = x[i * 2u + 1u];
    }
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t r = lo[(i + 1u < half) ? (i + 1u) : (half - 1u)];
        hi[i] -= (lo[i] + r) >> 1;
    }
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t l = hi[(i > 0u) ? (i - 1u) : 0u];
        lo[i] += (l + hi[i] + 2) >> 2;
    }
    std::memcpy(x, tmp, n * sizeof(int32_t));
}

inline void inverse53_1d(int32_t* x, int32_t* tmp, uint32_t n) {
    const uint32_t half = n >> 1;
    int32_t* lo = x;
    int32_t* hi = x + half;
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t l = hi[(i > 0u) ? (i - 1u) : 0u];
        lo[i] -= (l + hi[i] + 2) >> 2;
    }
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t r = lo[(i + 1u < half) ? (i + 1u) : (half - 1u)];
        hi[i] += (lo[i] + r) >> 1;
    }
    for (uint32_t i = 0; i < half; ++i) {
        tmp[i * 2u] = lo[i];
        tmp[i * 2u + 1u] = hi[i];
    }
    std::memcpy(x, tmp, n * sizeof(int32_t));
}

inline bool isGreenSubplane(uint32_t cfaPattern, uint32_t planeIdx) {
    // planeIdx: 0=(0,0), 1=(0,1), 2=(1,0), 3=(1,1)
    // CFA: 0=RGGB (G at 1,2), 1=GRBG (G at 0,3), 2=GBRG (G at 0,3), 3=BGGR (G at 1,2)
    const bool diag = (cfaPattern == 0u || cfaPattern == 3u);
    return diag ? (planeIdx == 1u || planeIdx == 2u) : (planeIdx == 0u || planeIdx == 3u);
}

inline int32_t quantDeadzone(int32_t v, int32_t q) {
    return (q <= 1) ? v : (v / q);
}

inline int32_t dequantDeadzone(int32_t c, int32_t q) {
    if (q <= 1 || c == 0) return c;
    return (c > 0) ? (c * q + (q >> 1)) : (c * q - (q >> 1));
}

// Encodes one Bayer strip (height `stripH` <= 16, width `width` multiple of 4) into `dst` (capacity >= maxStripBytes).
// Returns encoded byte count. Strip header is 4 bytes: [mode (0=wavelet, 1=raw packed10), qGreen, qChroma, 0].
inline uint32_t encodeWavelet10Strip(const uint16_t* const* srcRows, uint32_t width, uint32_t stripH,
                                     uint32_t cfaPattern, uint32_t iso, uint8_t* __restrict dst, uint32_t dstCap) {
    const uint32_t rawRowBytes = packedRowBytes(width, PIXEL_PACKED10);
    const uint32_t rawStripBytes = 4u + rawRowBytes * stripH;
    auto writeFallback = [&]() -> uint32_t {
        dst[0] = 1u;
        dst[1] = 0u;
        dst[2] = 0u;
        dst[3] = 0u;
        for (uint32_t r = 0; r < stripH; ++r) {
            pack10Row(srcRows[r], dst + 4u + r * rawRowBytes, width);
        }
        return rawStripBytes;
    };

    if (stripH < 8u || (stripH & 3u) != 0u || (width & 7u) != 0u || dstCap < rawStripBytes) {
        return writeFallback();
    }

    const uint32_t qGreen = std::clamp<uint32_t>(3u + iso / 400u, 3u, 10u);
    const uint32_t qChroma = std::clamp<uint32_t>(4u + iso / 300u, 4u, 14u);
    dst[0] = 0u;
    dst[1] = static_cast<uint8_t>(qGreen);
    dst[2] = static_cast<uint8_t>(qChroma);
    dst[3] = 0u;

    const uint32_t pw = width >> 1;
    const uint32_t ph = stripH >> 1;  // 4..8
    const uint32_t w1 = pw >> 1;
    const uint32_t h1 = ph >> 1;      // 2..4
    const uint32_t w2 = w1 >> 1;
    const uint32_t h2 = h1 >> 1;      // 1..2

    // Small per-strip scratch (at 4K: 2040 * 8 * 4 = 65 KB on stack/heap; use vector once or fixed-size stack?
    // Keep stack light: use a small reusable vector or stack-allocated row buffer).
    std::vector<int32_t> plane(static_cast<size_t>(pw) * ph);
    std::vector<int32_t> tmp(std::max(pw, ph));
    std::vector<int32_t> col(ph);

    BitWriter bw(dst + 4u, rawStripBytes - 5u);

    for (uint32_t p = 0; p < 4u; ++p) {
        const uint32_t dy = p >> 1;
        const uint32_t dx = p & 1u;
        for (uint32_t py = 0; py < ph; ++py) {
            const uint16_t* row = srcRows[py * 2u + dy];
            int32_t* out = plane.data() + static_cast<size_t>(py) * pw;
            for (uint32_t px = 0; px < pw; ++px) {
                const uint16_t v = row[px * 2u + dx];
                out[px] = static_cast<int32_t>(v > 1023u ? 1023u : v);
            }
        }

        // Level 1: 1D horizontal then 1D vertical
        for (uint32_t py = 0; py < ph; ++py) {
            forward53_1d(plane.data() + static_cast<size_t>(py) * pw, tmp.data(), pw);
        }
        for (uint32_t px = 0; px < pw; ++px) {
            for (uint32_t py = 0; py < ph; ++py) col[py] = plane[static_cast<size_t>(py) * pw + px];
            forward53_1d(col.data(), tmp.data(), ph);
            for (uint32_t py = 0; py < ph; ++py) plane[static_cast<size_t>(py) * pw + px] = col[py];
        }

        // Level 2 on LL1 (h1 x w1)
        for (uint32_t py = 0; py < h1; ++py) {
            forward53_1d(plane.data() + static_cast<size_t>(py) * pw, tmp.data(), w1);
        }
        for (uint32_t px = 0; px < w1; ++px) {
            for (uint32_t py = 0; py < h1; ++py) col[py] = plane[static_cast<size_t>(py) * pw + px];
            forward53_1d(col.data(), tmp.data(), h1);
            for (uint32_t py = 0; py < h1; ++py) plane[static_cast<size_t>(py) * pw + px] = col[py];
        }

        const int32_t q1 = static_cast<int32_t>(isGreenSubplane(cfaPattern, p) ? qGreen : qChroma);
        const int32_t q2 = std::max(1, q1 >> 1);

        // Encode LL2 with horizontal DPCM + Rice
        {
            RiceState rs;
            for (uint32_t py = 0; py < h2; ++py) {
                int32_t prev = 0;
                for (uint32_t px = 0; px < w2; ++px) {
                    const int32_t v = plane[static_cast<size_t>(py) * pw + px];
                    const int32_t d = v - prev;
                    prev = v;
                    const uint32_t z = static_cast<uint32_t>((d << 1) ^ (d >> 31));
                    bw.putRice(z, rs.k(10u), 13u);
                    rs.update(z);
                }
            }
        }
        // Encode Level-2 detail (LH2, HL2, HH2) quantized by q2
        auto encodeBand = [&](uint32_t y0, uint32_t y1, uint32_t x0, uint32_t x1, int32_t q) {
            RiceState rs;
            rs.sum = 4u;
            rs.cnt = 4u;
            for (uint32_t py = y0; py < y1; ++py) {
                const int32_t* row = plane.data() + static_cast<size_t>(py) * pw;
                for (uint32_t px = x0; px < x1; ++px) {
                    const int32_t c = quantDeadzone(row[px], q);
                    const uint32_t z = static_cast<uint32_t>((c << 1) ^ (c >> 31));
                    bw.putRice(z, rs.k(9u), 12u);
                    rs.update(z);
                }
            }
        };
        encodeBand(0, h2, w2, w1, q2);       // HL2
        encodeBand(h2, h1, 0, w1, q2);       // LH2 + HH2
        encodeBand(0, h1, w1, pw, q1);       // HL1
        encodeBand(h1, ph, 0, pw, q1);       // LH1 + HH1
        if (bw.overflow) return writeFallback();
    }

    const uint32_t bodyBytes = bw.finish();
    if (bw.overflow || 4u + bodyBytes >= rawStripBytes) {
        return writeFallback();
    }
    return 4u + bodyBytes;
}

inline bool decodeWavelet10Strip(const uint8_t* __restrict src, uint32_t srcLen, uint32_t width, uint32_t stripH,
                                 uint32_t cfaPattern, uint16_t* __restrict dstBase, uint32_t dstStridePixels) {
    if (srcLen < 4u) return false;
    const uint8_t mode = src[0];
    if (mode == 1u) {
        const uint32_t rawRowBytes = packedRowBytes(width, PIXEL_PACKED10);
        if (srcLen != 4u + rawRowBytes * stripH) return false;
        for (uint32_t r = 0; r < stripH; ++r) {
            unpack10Row(src + 4u + r * rawRowBytes, dstBase + static_cast<size_t>(r) * dstStridePixels, width);
        }
        return true;
    }
    if (mode != 0u || stripH < 8u || (stripH & 3u) != 0u || (width & 7u) != 0u) return false;

    const int32_t qGreen = std::max<int32_t>(1, src[1]);
    const int32_t qChroma = std::max<int32_t>(1, src[2]);
    const uint32_t pw = width >> 1;
    const uint32_t ph = stripH >> 1;
    const uint32_t w1 = pw >> 1;
    const uint32_t h1 = ph >> 1;
    const uint32_t w2 = w1 >> 1;
    const uint32_t h2 = h1 >> 1;

    std::vector<int32_t> plane(static_cast<size_t>(pw) * ph, 0);
    std::vector<int32_t> tmp(std::max(pw, ph));
    std::vector<int32_t> col(ph);

    BitReader br(src + 4u, srcLen - 4u);

    for (uint32_t p = 0; p < 4u; ++p) {
        const int32_t q1 = isGreenSubplane(cfaPattern, p) ? qGreen : qChroma;
        const int32_t q2 = std::max(1, q1 >> 1);

        // Decode LL2
        {
            RiceState rs;
            for (uint32_t py = 0; py < h2; ++py) {
                int32_t prev = 0;
                for (uint32_t px = 0; px < w2; ++px) {
                    const uint32_t z = br.getRice(rs.k(10u), 13u);
                    rs.update(z);
                    if (br.eof) return false;
                    prev += static_cast<int32_t>((z >> 1) ^ -static_cast<int32_t>(z & 1u));
                    plane[static_cast<size_t>(py) * pw + px] = prev;
                }
            }
        }
        auto decodeBand = [&](uint32_t y0, uint32_t y1, uint32_t x0, uint32_t x1, int32_t q) -> bool {
            RiceState rs;
            rs.sum = 4u;
            rs.cnt = 4u;
            for (uint32_t py = y0; py < y1; ++py) {
                int32_t* row = plane.data() + static_cast<size_t>(py) * pw;
                for (uint32_t px = x0; px < x1; ++px) {
                    const uint32_t z = br.getRice(rs.k(9u), 12u);
                    rs.update(z);
                    if (br.eof) return false;
                    const int32_t c = static_cast<int32_t>((z >> 1) ^ -static_cast<int32_t>(z & 1u));
                    row[px] = dequantDeadzone(c, q);
                }
            }
            return true;
        };
        if (!decodeBand(0, h2, w2, w1, q2)) return false;
        if (!decodeBand(h2, h1, 0, w1, q2)) return false;
        if (!decodeBand(0, h1, w1, pw, q1)) return false;
        if (!decodeBand(h1, ph, 0, pw, q1)) return false;

        // Inverse Level 2 on LL1
        for (uint32_t px = 0; px < w1; ++px) {
            for (uint32_t py = 0; py < h1; ++py) col[py] = plane[static_cast<size_t>(py) * pw + px];
            inverse53_1d(col.data(), tmp.data(), h1);
            for (uint32_t py = 0; py < h1; ++py) plane[static_cast<size_t>(py) * pw + px] = col[py];
        }
        for (uint32_t py = 0; py < h1; ++py) {
            inverse53_1d(plane.data() + static_cast<size_t>(py) * pw, tmp.data(), w1);
        }

        // Inverse Level 1
        for (uint32_t px = 0; px < pw; ++px) {
            for (uint32_t py = 0; py < ph; ++py) col[py] = plane[static_cast<size_t>(py) * pw + px];
            inverse53_1d(col.data(), tmp.data(), ph);
            for (uint32_t py = 0; py < ph; ++py) plane[static_cast<size_t>(py) * pw + px] = col[py];
        }
        for (uint32_t py = 0; py < ph; ++py) {
            inverse53_1d(plane.data() + static_cast<size_t>(py) * pw, tmp.data(), pw);
        }

        // Scatter back into interleaved Bayer
        const uint32_t dy = p >> 1;
        const uint32_t dx = p & 1u;
        for (uint32_t py = 0; py < ph; ++py) {
            uint16_t* dstRow = dstBase + static_cast<size_t>(py * 2u + dy) * dstStridePixels;
            const int32_t* srcRow = plane.data() + static_cast<size_t>(py) * pw;
            for (uint32_t px = 0; px < pw; ++px) {
                dstRow[px * 2u + dx] = static_cast<uint16_t>(std::clamp(srcRow[px], 0, 1023));
            }
        }
    }
    return true;
}

}  // namespace rbraw
