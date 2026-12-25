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
// PIXEL_LOSSLESS10_2D and PIXEL_COMPAND8: this row is coded as PIXEL_LOSSLESS10's are, because the phone ran out of time
// for the frame (PIXEL_WAVELET10 has strip mode 2 for the same).
// Readers from before 2026-12-25 refuse such a frame (its length reads as far too long).
static constexpr uint32_t ROW_FLAG_LOSSLESS10 = 0x40000000u;
static constexpr uint32_t ROW_LENGTH_MASK = 0x3FFFFFFFu;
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
    if ((rowDesc & ROW_FLAG_LOSSLESS10) != 0u) return decodeLossless10Row(src, rowDesc & ~ROW_FLAG_LOSSLESS10, dst, width);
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
        // Smallest k such that (cnt << k) >= sum, i.e. the bit length of (sum - 1) / cnt, without the division
        // (one per coded sample): cnt << d has the bit length of sum - 1, so k is d or d + 1.
        const uint32_t a = sum - 1u;
        const uint32_t d = static_cast<uint32_t>(__builtin_clz(cnt)) - static_cast<uint32_t>(__builtin_clz(a));
        const uint32_t kv = d + ((cnt << d) <= a ? 1u : 0u);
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
    if ((rowDesc & ROW_FLAG_LOSSLESS10) != 0u) return decodeLossless10Row(src, rowDesc & ~ROW_FLAG_LOSSLESS10, dst, width);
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

// Bit writer for the Wavelet encoder's hot loops. Writes the same LSB-first stream as BitWriter, but keeps its state
// in locals while a band is coded (stores through `dst` may alias anything, so a struct's fields were reloaded after
// every byte store) and flushes whole bytes after every code without a branch. Overflow means the stream needs more than
// `cap` bytes, exactly when BitWriter would overflow, and the caller then falls back to raw packing.
struct WaveletBitWriter {
    uint8_t* dst;
    uint32_t cap;
    uint32_t pos = 0;
    uint64_t acc = 0;
    uint32_t nbits = 0;  // < 8 between codes
    bool overflow = false;

    WaveletBitWriter(uint8_t* out, uint32_t capacity) : dst(out), cap(capacity) {}

    inline uint32_t finish() {
        BitWriter bw(dst, cap);
        bw.pos = pos;
        bw.acc = acc;
        bw.nbits = nbits;
        bw.overflow = overflow;
        const uint32_t n = bw.finish();
        overflow = bw.overflow;
        return n;
    }
};

namespace wavelet53 {

// Codes `count` values of z through adaptive Rice (state `rs`, BitWriter::putRice's code), using locals for the
// writer's state. `zOf(i)` gives the i-th z. Returns false on overflow.
template <typename ZOf>
inline bool riceRun(WaveletBitWriter& w, RiceState& rs, uint32_t maxK, uint32_t escBits, uint32_t count, ZOf zOf) {
    uint8_t* const dst = w.dst;
    const uint32_t cap = w.cap;
    uint32_t pos = w.pos;
    uint64_t acc = w.acc;
    uint32_t nbits = w.nbits;
    uint32_t sum = rs.sum;
    uint32_t cnt = rs.cnt;
    const uint32_t escMask = (1u << escBits) - 1u;
    bool ok = true;
    for (uint32_t i = 0; i < count; ++i) {
        const uint32_t z = zOf(i);
        uint32_t k = 0u;
        if (sum > cnt) {
            const uint32_t a = sum - 1u;
            const uint32_t d = static_cast<uint32_t>(__builtin_clz(cnt)) - static_cast<uint32_t>(__builtin_clz(a));
            k = d + ((cnt << d) <= a ? 1u : 0u);
            k = k < maxK ? k : maxK;
        }
        const uint32_t q = z >> k;
        uint64_t code;
        uint32_t len;
        if (q < 16u) {
            len = q + 1u + k;
            code = (1u << q) | ((z & ((1u << k) - 1u)) << (q + 1u));
        } else {
            len = 17u + escBits;
            code = (1ull << 16u) | (static_cast<uint64_t>(z & escMask) << 17u);
        }
        acc |= code << nbits;
        nbits += len;
        // Flush whole bytes without a data-dependent branch: store 8 bytes, advance by the complete ones. The bytes
        // past them are rewritten by later stores, so the stream is BitWriter's. Near the end, byte by byte.
        if (pos + 8u <= cap) {
            std::memcpy(dst + pos, &acc, 8u);
            pos += nbits >> 3;
            acc >>= (nbits & ~7u);
            nbits &= 7u;
        } else {
            while (nbits >= 8u) {
                if (pos >= cap) {
                    ok = false;
                    break;
                }
                dst[pos++] = static_cast<uint8_t>(acc);
                acc >>= 8u;
                nbits -= 8u;
            }
            if (!ok) break;
        }
        sum += z;
        cnt += 1u;
        if (cnt >= 32u) {
            sum >>= 1u;
            cnt >>= 1u;
        }
    }
    w.pos = pos;
    w.acc = acc;
    w.nbits = nbits;
    rs.sum = sum;
    rs.cnt = cnt;
    if (!ok) w.overflow = true;
    return ok;
}

// riceRun over an array of z (n <= kRiceChunk), in three passes so most of the work vectorises: the Rice state's sums
// (serial, but only an add per value between the halvings), then every value's k, code and length (independent per
// value), then the bit packing. Same stream and end state as riceRun.
constexpr uint32_t kRiceChunk = 1024u;
inline bool riceArray(WaveletBitWriter& w, RiceState& rs, uint32_t maxK, uint32_t escBits, uint32_t n,
                      const uint32_t* __restrict z) {
    // Worst case 30 bits a value: past that the checked coder handles the end of the buffer.
    if (w.pos + n * 4u + 8u > w.cap) {
        return riceRun(w, rs, maxK, escBits, n, [z](uint32_t i) { return z[i]; });
    }
    alignas(16) uint32_t sumBefore[kRiceChunk];
    alignas(16) uint32_t cntBefore[kRiceChunk];
    alignas(16) uint32_t codes[kRiceChunk];
    alignas(16) uint32_t lens[kRiceChunk];

    uint32_t sum = rs.sum;
    uint32_t cnt = rs.cnt;
    for (uint32_t i = 0; i < n;) {
        const uint32_t seg = std::min(n - i, 32u - cnt);  // values until cnt reaches 32 and the state halves
        for (uint32_t j = 0; j < seg; ++j) {
            sumBefore[i + j] = sum;
            cntBefore[i + j] = cnt + j;
            sum += z[i + j];
        }
        cnt += seg;
        i += seg;
        if (cnt >= 32u) {
            sum >>= 1u;
            cnt >>= 1u;
        }
    }
    rs.sum = sum;
    rs.cnt = cnt;

    const uint32_t escMask = (1u << escBits) - 1u;
    const uint32_t escLen = 17u + escBits;
    for (uint32_t i = 0; i < n; ++i) {
        const uint32_t s = sumBefore[i];
        const uint32_t c = cntBefore[i];
        const uint32_t zi = z[i];
        // RiceState::k: d + 1 when cnt << d still falls short of sum, d = the difference of their bit lengths.
        const uint32_t a = s - 1u;
        const uint32_t d = static_cast<uint32_t>(__builtin_clz(c)) - static_cast<uint32_t>(__builtin_clz(a | 1u));
        uint32_t k = d + ((c << (d & 31u)) <= a ? 1u : 0u);
        k = k < maxK ? k : maxK;
        k = s > c ? k : 0u;
        const uint32_t q = zi >> k;
        const uint32_t code = (((zi << 1u) | 1u) & ((2u << k) - 1u)) << (q & 31u);
        const bool esc = q >= 16u;
        codes[i] = esc ? ((1u << 16u) | ((zi & escMask) << 17u)) : code;
        lens[i] = esc ? escLen : q + 1u + k;
    }

    uint8_t* const dst = w.dst;
    uint32_t pos = w.pos;
    uint64_t acc = w.acc;
    uint32_t nbits = w.nbits;
    for (uint32_t i = 0; i < n; ++i) {
        acc |= static_cast<uint64_t>(codes[i]) << nbits;
        nbits += lens[i];
        std::memcpy(dst + pos, &acc, 8u);
        pos += nbits >> 3;
        acc >>= (nbits & ~7u);
        nbits &= 7u;
    }
    w.pos = pos;
    w.acc = acc;
    w.nbits = nbits;
    return true;
}

// LL2: horizontal DPCM per row, one Rice state for the band.
inline void codeLL(WaveletBitWriter& w, const int32_t* plane, uint32_t stride, uint32_t h, uint32_t wd) {
    RiceState rs;
    alignas(16) uint32_t zs[kRiceChunk];
    for (uint32_t py = 0; py < h && !w.overflow; ++py) {
        const int32_t* row = plane + static_cast<size_t>(py) * stride;
        int32_t prev = 0;
        for (uint32_t xa = 0; xa < wd && !w.overflow; xa += kRiceChunk) {
            const uint32_t n = std::min(kRiceChunk, wd - xa);
            for (uint32_t i = 0; i < n; ++i) {
                const int32_t v = row[xa + i];
                const int32_t d = v - prev;
                prev = v;
                zs[i] = static_cast<uint32_t>((d << 1) ^ (d >> 31));
            }
            riceArray(w, rs, 10u, 13u, n, zs);
        }
    }
}

template <int Q>
inline void codeBandQ(WaveletBitWriter& w, const int32_t* plane, uint32_t stride, uint32_t y0, uint32_t y1, uint32_t x0,
                      uint32_t x1) {
    RiceState rs;
    rs.sum = 4u;
    rs.cnt = 4u;
    // Quantize and zigzag a row first (vectorises: the constant divisor becomes a multiply with quantDeadzone's
    // truncation), then run the serial Rice coder over it.
    alignas(16) uint32_t zs[kRiceChunk];
    for (uint32_t py = y0; py < y1 && !w.overflow; ++py) {
        const int32_t* row = plane + static_cast<size_t>(py) * stride;
        for (uint32_t xa = x0; xa < x1 && !w.overflow; xa += kRiceChunk) {
            const uint32_t n = std::min(kRiceChunk, x1 - xa);
            const int32_t* r = row + xa;
            for (uint32_t i = 0; i < n; ++i) {
                const int32_t c = r[i] / Q;
                zs[i] = static_cast<uint32_t>((c << 1) ^ (c >> 31));
            }
            riceArray(w, rs, 9u, 12u, n, zs);
        }
    }
}

// A detail band quantized by `q` (quantDeadzone) with one Rice state for the band.
inline void codeBand(WaveletBitWriter& w, const int32_t* plane, uint32_t stride, uint32_t y0, uint32_t y1, uint32_t x0,
                     uint32_t x1, int32_t q) {
    switch (q) {
#define RB_WAVELET_Q(n) \
    case n: codeBandQ<n>(w, plane, stride, y0, y1, x0, x1); return;
        RB_WAVELET_Q(2) RB_WAVELET_Q(3) RB_WAVELET_Q(4) RB_WAVELET_Q(5) RB_WAVELET_Q(6) RB_WAVELET_Q(7)
        RB_WAVELET_Q(8) RB_WAVELET_Q(9) RB_WAVELET_Q(10) RB_WAVELET_Q(11) RB_WAVELET_Q(12) RB_WAVELET_Q(13)
        RB_WAVELET_Q(14)
#undef RB_WAVELET_Q
        default:
            break;
    }
    if (q <= 1) {
        codeBandQ<1>(w, plane, stride, y0, y1, x0, x1);
        return;
    }
    RiceState rs;
    rs.sum = 4u;
    rs.cnt = 4u;
    for (uint32_t py = y0; py < y1 && !w.overflow; ++py) {
        const int32_t* row = plane + static_cast<size_t>(py) * stride + x0;
        riceRun(w, rs, 9u, 12u, x1 - x0, [row, q](uint32_t i) {
            const int32_t c = row[i] / q;
            return static_cast<uint32_t>((c << 1) ^ (c >> 31));
        });
    }
}

// forward53_1d's lifting on lo/hi halves already split out (in place), edges peeled so the loops vectorise.
inline void liftHalves(int32_t* __restrict lo, int32_t* __restrict hi, uint32_t half) {
    for (uint32_t i = 0; i + 1u < half; ++i) hi[i] -= (lo[i] + lo[i + 1u]) >> 1;
    hi[half - 1u] -= (lo[half - 1u] + lo[half - 1u]) >> 1;
    lo[0] += (hi[0] + hi[0] + 2) >> 2;
    for (uint32_t i = 1; i < half; ++i) lo[i] += (hi[i - 1u] + hi[i] + 2) >> 2;
}

// forward53_1d of one Bayer plane's row read straight from the mosaic row (plane sample j = row[2j + dx], clamped to
// 10 bits): low half then high half into `out` (2 * half samples).
inline void liftBayerRow(const uint16_t* __restrict row, uint32_t dx, int32_t* __restrict out, uint32_t half) {
    int32_t* lo = out;
    int32_t* hi = out + half;
    const uint16_t* s = row + dx;
    for (uint32_t i = 0; i < half; ++i) {
        const uint16_t e = s[i * 4u];
        const uint16_t o = s[i * 4u + 2u];
        lo[i] = static_cast<int32_t>(e > 1023u ? 1023u : e);
        hi[i] = static_cast<int32_t>(o > 1023u ? 1023u : o);
    }
    liftHalves(lo, hi, half);
}

// forward53_1d in place on n samples (n even), `tmp` holds n samples.
inline void liftRow(int32_t* __restrict x, int32_t* __restrict tmp, uint32_t n) {
    const uint32_t half = n >> 1;
    int32_t* lo = tmp;
    int32_t* hi = tmp + half;
    for (uint32_t i = 0; i < half; ++i) {
        lo[i] = x[i * 2u];
        hi[i] = x[i * 2u + 1u];
    }
    liftHalves(lo, hi, half);
    std::memcpy(x, tmp, n * sizeof(int32_t));
}

// forward53_rows from `src` (n rows, stride `srcStride`) into `dst` (n rows, stride `dstStride`): the same values,
// low rows first, then high rows, without the copies through a temporary.
inline void liftColumnsStrided(const int32_t* __restrict src, uint32_t srcStride, int32_t* __restrict dst,
                               uint32_t dstStride, uint32_t n, uint32_t width) {
    const uint32_t half = n >> 1;
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t* l0 = src + static_cast<size_t>(i * 2u) * srcStride;
        const int32_t* l1 = src + static_cast<size_t>((i + 1u < half) ? (i * 2u + 2u) : (i * 2u)) * srcStride;
        const int32_t* o = src + static_cast<size_t>(i * 2u + 1u) * srcStride;
        int32_t* h = dst + static_cast<size_t>(half + i) * dstStride;
        for (uint32_t x = 0; x < width; ++x) h[x] = o[x] - ((l0[x] + l1[x]) >> 1);
    }
    for (uint32_t i = 0; i < half; ++i) {
        const int32_t* e = src + static_cast<size_t>(i * 2u) * srcStride;
        const int32_t* h0 = dst + static_cast<size_t>(half + ((i > 0u) ? (i - 1u) : 0u)) * dstStride;
        const int32_t* h1 = dst + static_cast<size_t>(half + i) * dstStride;
        int32_t* l = dst + static_cast<size_t>(i) * dstStride;
        for (uint32_t x = 0; x < width; ++x) l[x] = e[x] + ((h0[x] + h1[x] + 2) >> 2);
    }
}

}  // namespace wavelet53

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

    // Per-thread scratch, reused across strips: every sample is written before it is read. Fresh vectors per strip
    // were ~64 KB each, past Android's small-allocation classes, so each strip paid an mmap/munmap pair and page
    // faults, which serialised the pack threads (Open Gate 4:3 W10 packed at ~55 ms a frame on a Pixel 9 Pro).
    thread_local std::vector<int32_t> scratch;
    const size_t planeSize = static_cast<size_t>(pw) * ph;
    const size_t need = planeSize * 3u;
    if (scratch.size() < need) scratch.resize(need);
    int32_t* const rowsLifted = scratch.data();          // level-1 horizontal result, source row order
    int32_t* const plane = rowsLifted + planeSize;       // level-1 (then level-2) result, band layout
    int32_t* const tmp = plane + planeSize;

    WaveletBitWriter bw{dst + 4u, rawStripBytes - 5u};

    for (uint32_t p = 0; p < 4u; ++p) {
        const uint32_t dy = p >> 1;
        const uint32_t dx = p & 1u;

        // Level 1: horizontal straight from the Bayer rows, then vertical into band layout (low rows, then high).
        for (uint32_t py = 0; py < ph; ++py) {
            wavelet53::liftBayerRow(srcRows[py * 2u + dy], dx, rowsLifted + static_cast<size_t>(py) * pw, w1);
        }
        wavelet53::liftColumnsStrided(rowsLifted, pw, plane, pw, ph, pw);

        // Level 2 on LL1 (h1 x w1)
        for (uint32_t py = 0; py < h1; ++py) {
            wavelet53::liftRow(plane + static_cast<size_t>(py) * pw, tmp, w1);
        }
        wavelet53::liftColumnsStrided(plane, pw, tmp, w1, h1, w1);
        for (uint32_t py = 0; py < h1; ++py) {
            std::memcpy(plane + static_cast<size_t>(py) * pw, tmp + static_cast<size_t>(py) * w1, w1 * sizeof(int32_t));
        }

        const int32_t q1 = static_cast<int32_t>(isGreenSubplane(cfaPattern, p) ? qGreen : qChroma);
        const int32_t q2 = std::max(1, q1 >> 1);

        // LL2 with horizontal DPCM + Rice, then the detail bands quantized by q2 (level 2) and q1 (level 1).
        wavelet53::codeLL(bw, plane, pw, h2, w2);
        wavelet53::codeBand(bw, plane, pw, 0, h2, w2, w1, q2);   // HL2
        wavelet53::codeBand(bw, plane, pw, h2, h1, 0, w1, q2);   // LH2 + HH2
        wavelet53::codeBand(bw, plane, pw, 0, h1, w1, pw, q1);   // HL1
        wavelet53::codeBand(bw, plane, pw, h1, ph, 0, pw, q1);   // LH1 + HH1
        if (bw.overflow) return writeFallback();
    }

    const uint32_t bodyBytes = bw.finish();
    if (bw.overflow || 4u + bodyBytes >= rawStripBytes) {
        return writeFallback();
    }
    return 4u + bodyBytes;
}

// Bytes `encodeQuickStrip` may write: the strip's header, a descriptor per row and the rows, packed at worst.
inline uint32_t quickStripBound(uint32_t width) {
    return 4u + STRIP_HEIGHT * (static_cast<uint32_t>(sizeof(uint32_t)) + packedRowBytes(width, PIXEL_PACKED10));
}

// A Wavelet strip coded the quick way (mode 2): its rows as PIXEL_LOSSLESS10's, after their descriptors. Bit-exact and
// about twice as fast, but larger. `dst` holds quickStripBound(width) bytes. Rows that don't compress make it a packed
// strip (mode 1), so it never takes more than that.
inline uint32_t encodeQuickStrip(const uint16_t* const* srcRows, uint32_t width, uint32_t stripH, uint8_t* __restrict dst) {
    const uint32_t rawRowBytes = packedRowBytes(width, PIXEL_PACKED10);
    const uint32_t rawStripBytes = 4u + rawRowBytes * stripH;
    const uint32_t descBytes = stripH * static_cast<uint32_t>(sizeof(uint32_t));
    uint32_t pos = 4u + descBytes;
    uint32_t descs[STRIP_HEIGHT] = {};
    for (uint32_t r = 0; r < stripH; ++r) {
        descs[r] = encodeLossless10Row(srcRows[r], dst + pos, width);
        pos += descs[r] & 0x7FFFFFFFu;
    }
    std::memset(dst, 0, 4u);
    if (pos > rawStripBytes) {
        dst[0] = 1u;
        for (uint32_t r = 0; r < stripH; ++r) pack10Row(srcRows[r], dst + 4u + r * rawRowBytes, width);
        return rawStripBytes;
    }
    dst[0] = 2u;
    std::memcpy(dst + 4u, descs, descBytes);
    return pos;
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
    if (mode == 2u) {
        const uint32_t descBytes = stripH * static_cast<uint32_t>(sizeof(uint32_t));
        if (stripH > STRIP_HEIGHT || srcLen < 4u + descBytes) return false;
        uint32_t pos = 4u + descBytes;
        for (uint32_t r = 0; r < stripH; ++r) {
            uint32_t desc = 0;
            std::memcpy(&desc, src + 4u + static_cast<size_t>(r) * sizeof(uint32_t), sizeof(uint32_t));
            const uint32_t len = desc & 0x7FFFFFFFu;
            if (len > srcLen - pos) return false;
            if (!decodeLossless10Row(src + pos, desc, dstBase + static_cast<size_t>(r) * dstStridePixels, width)) return false;
            pos += len;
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
