#pragma once

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <cstring>
#include <string>
#include <system_error>
#include <thread>
#include <vector>
#ifdef __EMSCRIPTEN__
#include <emscripten/threading.h>
#endif

#include "lens.h"

namespace rawboy {

/** Original pixels under a healed blemish or stroke, so healing can be undone and synced incrementally. */
struct HealBackup {
    int x, y, width, height;
    std::vector<uint16_t> pixels;  // RGB half floats
    uint64_t tag = 0;              // content hash of the spot/stroke that produced this backup
    float resolvedSrcX = 0.0f;     // resolved donor anchor (full-res px), for incremental auto-source reporting
    float resolvedSrcY = 0.0f;
};

/**
 * The photo's EXIF essentials, read by the decoder, for exports that can't copy EXIF from the file themselves
 * (RawBoy Web; Android copies it with ExifInterface). Empty strings and NaN mean unknown.
 */
struct PhotoMetadata {
    std::string make, model, lensMake, lensModel, artist, copyright;
    std::string dateTimeOriginal;  // "YYYY:MM:DD HH:MM:SS"
    std::string subSecTimeOriginal, offsetTimeOriginal;
    double exposureTime = NAN;  // seconds
    double fNumber = NAN;
    double exposureBias = NAN;  // EV
    double focalLength = NAN;   // mm
    double focalLength35mm = NAN;
    float iso = 0;
    bool hasGps = false;
    double gpsLatitude[3] = {}, gpsLongitude[3] = {};  // degrees, minutes, seconds
    char gpsLatitudeRef = 'N', gpsLongitudeRef = 'E';
    double gpsAltitude = NAN;  // metres
    bool gpsBelowSeaLevel = false;
    double gpsTimeStamp[3] = {NAN, NAN, NAN};  // the fix's UTC hours, minutes, seconds
    std::string gpsDateStamp;                  // the fix's UTC date, "YYYY:MM:DD"
};

// Scene-referred image handed to the GPU pipeline.
// Pixels are interleaved RGB half floats in linear Rec.2020 (D65), already
// white balanced for the as-shot illuminant and oriented for display.
// Roughly 1.0 is the sensor clipping level; clipLevel has the exact value of blown highlights.
struct DecodedImage {
    int width = 0;
    int height = 0;
    std::vector<uint16_t> rgb;
    double whiteX = 0.3127;  // as-shot white chromaticity (CIE xy)
    double whiteY = 0.3290;
    std::string decoder;
    std::string camera;
    std::string lensName;
    float iso = 0;  // ISO speed from the file, 0 if unknown
    // DNG BaselineExposure in EV, already applied to rgb; NaN if the file has none. Phones store their own auto
    // exposure decision here (the raw itself is exposed to protect highlights).
    float baselineExposure = NAN;
    // Value of a photosite clipped in every channel, in rgb's units (blown highlights are blended to this neutral,
    // see blendClipped); the shader keeps them neutral under other white balances (uClipLevel). 0 = unknown.
    float clipLevel = 0;
    PhotoMetadata metadata;

    // Geometry before orientation, so sensor-space lens corrections can be mapped.
    int sensorWidth = 0;
    int sensorHeight = 0;
    int orientation = 1;  // TIFF orientation applied to reach width x height
    // A draft decode (decodeAny's draft: LibRaw's half size, no demosaic) holds rgb at about half the photo's size;
    // these are the photo's oriented size at full resolution, and sensorWidth/Height stay full resolution too.
    // 0 = rgb is full size. Small copies and the noise level only: no tiles, healing or export from a draft.
    int fullWidth = 0;
    int fullHeight = 0;

    // Embedded lens corrections. Gain maps are already applied to rgb; the warp,
    // radial vignette and luminance shading are applied (or undone) on the GPU.
    LensOpcodes lens;
    ShadingGrid shading;  // luminance (green) gain map, empty if none

    // A JPEG/HEIC taken back to scene light by display_inverse.h; rendered with uDisplaySource (AgX per channel).
    bool displayReferred = false;

    // Blemish healing applied to rgb, newest last (see blemish.cpp).
    std::vector<HealBackup> healBackups;

    // Upright 8-bit normalized depth map (0 = near, 255 = far) from a RawBoy Camera DNG trailer ("RBDP"), if present.
    struct DepthData {
        int width = 0;
        int height = 0;
        bool hardware = false;
        bool subjectDetected = false;
        float focusDepth = 0.2f;
        std::vector<uint8_t> data;
        // Distance per pixel in millimetres (0 = unknown, 65535 = farther), from a version 2 trailer; else empty.
        std::vector<uint16_t> millimetres;
        bool empty() const { return data.empty(); }
    } depth;
};

/**
 * Worker thread count for parallel loops. Defaults to a cap of 8 (matching the web's fixed pthread pool and mobile
 * builds); define RAWBOY_MAX_THREADS=0 to use all logical cores (Windows native build).
 */
inline int workerThreads(int maxTasks) {
#ifdef __EMSCRIPTEN__
    if (!emscripten_has_threading_support()) return 1;
#endif
    const int hw = std::max(1, static_cast<int>(std::thread::hardware_concurrency()));
#if !defined(RAWBOY_MAX_THREADS)
    const int cap = std::min(8, hw);
#elif RAWBOY_MAX_THREADS > 0
    const int cap = std::min(RAWBOY_MAX_THREADS, hw);
#else
    const int cap = hw;
#endif
    return maxTasks > 0 ? std::max(1, std::min(cap, maxTasks)) : cap;
}

/** Runs fn(rowBegin, rowEnd) across worker threads (the calling thread takes a slice too). */
template <typename Fn>
void parallelRows(int rows, Fn&& fn) {
    if (rows <= 0) return;
    const int threads = workerThreads(rows);
    const int step = (rows + threads - 1) / threads;
    std::vector<std::thread> pool;
    pool.reserve(static_cast<size_t>(threads - 1));
    int fallbackBegin = rows;
    for (int t = 1; t < threads; ++t) {
        const int begin = t * step;
        const int end = std::min(rows, begin + step);
        if (begin >= end) break;
        try {
            pool.emplace_back([&fn, begin, end] { fn(begin, end); });
        } catch (const std::system_error&) {
            // Pool exhausted or threads unavailable (e.g. WebKit/iOS): run the rest here instead of aborting.
            fallbackBegin = begin;
            break;
        }
    }
    fn(0, std::min(rows, step));
    if (fallbackBegin < rows) fn(fallbackBegin, rows);
    for (auto& th : pool) th.join();
}

/** Float -> half float bits; negatives and NaN -> 0, saturates at 65504, rounds to nearest even. */
inline uint16_t floatToHalf(float f) {
#if defined(__aarch64__)
    // The hardware conversion (FCVT), much faster than the bit arithmetic below and bit-identical to it
    // (checked over 44M float patterns, subnormals and saturation included).
    f = f > 0.0f ? (f < 65504.0f ? f : 65504.0f) : 0.0f;  // the comparison is false for NaN -> 0
    const __fp16 h = static_cast<__fp16>(f);
    uint16_t bits;
    std::memcpy(&bits, &h, sizeof bits);
    return bits;
#else
    if (!(f > 0.0f)) return 0;          // negatives and NaN -> 0
    if (f > 65504.0f) f = 65504.0f;     // largest finite half
    uint32_t x;
    std::memcpy(&x, &f, sizeof x);
    int32_t exp = static_cast<int32_t>((x >> 23) & 0xff) - 127 + 15;
    uint32_t mant = x & 0x7fffff;
    if (exp <= 0) {  // subnormal half
        if (exp < -10) return 0;
        mant |= 0x800000;
        const uint32_t shift = static_cast<uint32_t>(14 - exp);
        uint32_t h = mant >> shift;
        const uint32_t rem = mant & ((1u << shift) - 1);
        const uint32_t halfway = 1u << (shift - 1);
        if (rem > halfway || (rem == halfway && (h & 1))) ++h;
        return static_cast<uint16_t>(h);
    }
    uint32_t h = (static_cast<uint32_t>(exp) << 10) | (mant >> 13);
    const uint32_t rem = mant & 0x1fff;
    if (rem > 0x1000 || (rem == 0x1000 && (h & 1))) ++h;
    return static_cast<uint16_t>(h);
#endif
}

// floatToHalf keeping negatives down to [floor] (<= 0): noise below black that BlackFix::pedestal keeps.
inline uint16_t floatToHalfSigned(float f, float floor) {
    if (!(f >= 0.0f)) {
        if (!(f < 0.0f)) return 0;  // NaN
        return static_cast<uint16_t>(floatToHalf(-std::max(f, floor)) | 0x8000u);
    }
    return floatToHalf(f);
}

inline float halfToFloat(uint16_t h) {
#if defined(__aarch64__)
    // Hardware FCVT (mandatory in AArch64): bit-identical IEEE 754 binary16 -> binary32, vectorises with NEON.
    __fp16 fp;
    std::memcpy(&fp, &h, sizeof fp);
    return static_cast<float>(fp);
#else
    const uint32_t sign = static_cast<uint32_t>(h & 0x8000) << 16;
    const uint32_t exp = (h >> 10) & 0x1f;
    const uint32_t mant = h & 0x3ff;
    if (exp == 0) {
        const float f = static_cast<float>(mant) * (1.0f / 16777216.0f);
        return sign ? -f : f;
    }
    uint32_t bits;
    if (exp == 31) {
        bits = sign | 0x7f800000u | (mant << 13);
    } else {
        bits = sign | ((exp + 112) << 23) | (mant << 13);
    }
    float f;
    std::memcpy(&f, &bits, sizeof f);
    return f;
#endif
}

/**
 * How the black level of a raw with a 2x2 per-site BlackLevel (DNG BlackLevelRepeatDim 2 2, as Android's DngCreator
 * writes) is taken off, beyond LibRaw's own handling; the default is LibRaw's (RawBoy Camera sets it per phone).
 * LibRaw keeps such blacks as integers, dropping their fraction (a phone's 64.81 becomes 64), and clips what falls
 * below black at zero, which lifts and tints the deepest shadows of a noisy frame. Ignored for other raws.
 */
struct BlackFix {
    /** Subtract the file's fractional per-site black exactly instead of its integer part. */
    bool exact = false;
    /** DN of noise kept below black instead of clipped at zero (0 = LibRaw's clip, < 0 = sized from the file's range); the output may go negative. */
    float pedestal = 0.0f;
    /** DN of black beyond the file's per camera colour (R, G, B): the sensor's black where the file's is off. */
    float offset[3] = {0.0f, 0.0f, 0.0f};
    /** Find each channel's real clip from the pixels (clip_plateau.h) instead of assuming white level x multiplier; off by default and not part of any(). */
    bool clipPlateau = false;
    /**
     * A DNG that RawBoy Camera compressed (it has the kPrivateBrightest note) is converted as decodeWithLibRaw converts the same
     * photo's original (level, white, matrix, lens corrections left to the GPU): only the DNG SDK reads its JPEG XL, and the saved
     * edits hold LibRaw's white. DNGs without the note, other apps' JPEG XL included, are not touched by it. Off by default and not part of any(); Apple's portrait CFA DNGs, whose originals the SDK reads too, stay as they were.
     */
    bool sdkAsLibRaw = false;

    bool any() const { return exact || pedestal != 0.0f || offset[0] != 0.0f || offset[1] != 0.0f || offset[2] != 0.0f; }
};

// extraBlack: black to subtract beyond the file's, as a fraction of the white range (0 = none).
// draft: half size without demosaic, about 2-4x faster (see DecodedImage::fullWidth).
// black: see BlackFix (LibRaw's handling by default).
bool decodeWithLibRaw(const uint8_t* data, size_t size, DecodedImage& out, std::string& error, float extraBlack = 0.0f,
                      bool draft = false, const BlackFix& black = BlackFix());

/** What it takes to develop a Bayer DNG's own samples on the GPU (RawBoy Camera's series export). */
struct Mosaic {
    int width = 0, height = 0;      // the visible area, sensor orientation
    int left = 0, top = 0;          // its first sample in the file's picture
    int colour[4] = {0, 1, 1, 2};   // 0 R, 1 G, 2 B, by row and column of the visible area
    float black[3] = {}, gain[3] = {};  // camera colour, white balanced: (sample - black) * gain
    float clip[3] = {};             // that at the white level
    float blown = 0;                // where the sensor clips, of the range between black and white; 0 = the file doesn't say
    float toRec2020[9] = {};        // rows; with BaselineExposure
    float keepBelow = 0, nearBlack = 0;  // see decodeWithLibRaw
    int pointsV = 1, pointsH = 1;   // lens shading, in fractions of the visible area
    float spacingV = 1, spacingH = 1, originV = 0, originH = 0;
    std::vector<float> gains;       // pointsV * pointsH * 3
};

/**
 * Reads everything decodeWithLibRaw does but the pixels: [out] has the size, lens, white and metadata, and no picture. False for
 * whatever isn't a plain 2x2 Bayer DNG with one known black: those take the full decode.
 */
bool readMosaic(const uint8_t* data, size_t size, DecodedImage& out, Mosaic& mosaic, std::string& error, const BlackFix& black);

/** The lens shading of [lens] as Mosaic holds it (by colour, mosaic.colour telling a gain map's site), and out.shading. */
void mosaicShading(const LensOpcodes& lens, Mosaic& mosaic, DecodedImage& out);

/**
 * Decodes a JPEG (decodeJpeg), or a raw with LibRaw, falling back to the Adobe DNG SDK (when built in) for DNGs
 * LibRaw can't read, and to decodeTiff for TIFFs neither takes.
 * On failure, [error] holds both decoders' reasons.
 */
bool decodeAny(const uint8_t* data, size_t size, DecodedImage& out, std::string& error, float extraBlack = 0.0f,
               bool draft = false, const BlackFix& black = BlackFix());

bool looksLikeJpeg(const uint8_t* data, size_t size);

/** A JPEG (its ICC profile or sRGB; Ultra HDR gain map restored near white) as a display source. */
bool decodeJpeg(const uint8_t* data, size_t size, DecodedImage& out, std::string& error);

/**
 * A plain image TIFF (8/16-bit RGB or gray; strips or tiles; none, LZW, Deflate or PackBits; ICC, orientation, EXIF)
 * as a display source. decodeAny tries it only after the raw decoders, since most raws are TIFF files too.
 */
bool decodeTiff(const uint8_t* data, size_t size, DecodedImage& out, std::string& error);

/** RGBA pixel layouts a platform decoder hands over. */
enum class DisplayPixels {
    LinearHalf,   // linear extended sRGB, half floats (Android's RGBA_F16 bitmaps)
    LinearFloat,  // linear extended sRGB, floats (iOS ImageIO)
    Srgb8,        // sRGB-encoded bytes (a browser canvas)
    DisplayP3_8,  // Display P3-encoded bytes (a browser canvas in display-p3)
};

/**
 * A platform-decoded display image (HEIC or PNG, SDR): [pixels] RGBA in [format], [rowBytes] apart. [orientation]
 * (1..8) is still to be applied (1 when the platform already turned the pixels upright). [file] (optional): the HEIF or
 * PNG file, for its EXIF.
 */
bool decodeDisplayPixels(const void* pixels, DisplayPixels format, int width, int height, size_t rowBytes,
                         int orientation, const uint8_t* file, size_t fileSize, DecodedImage& out, std::string& error);

/** Reads an embedded RawBoy Camera depth map trailer ("RBDP") from the end of [data], if present. */
bool readDngDepth(const uint8_t* data, size_t size, DecodedImage::DepthData& out);

/** Copies a RawBoy Camera depth map trailer ("RBDP") from [src] to the end of [dst], if [src] has one. */
void copyDngDepthTrailer(const uint8_t* src, size_t srcSize, std::vector<uint8_t>& dst);

#if RAWBOY_WITH_DNG_SDK
/**
 * What a [lossyLinear] rewrite keeps in the file's DNGPrivateData: this name (with its 0), then as text the original's brightest
 * sample and, for a mosaic, the level each colour (R, G, B) piles up at where it clips (clip_plateau.h; 0 = no pile), all as
 * fractions of its black..white range. The camera opens the original with both, and the compression loses them: it smears a pile,
 * and a smooth bright wall of a clean frame can then pass for one. The name also marks the file as RawBoy Camera's (BlackFix::sdkAsLibRaw).
 */
constexpr char kPrivateBrightest[] = "RawBoy brightest";

/** [black]: only its sdkAsLibRaw and clipPlateau count here. */
bool decodeWithDngSdk(const uint8_t* data, size_t size, DecodedImage& out, std::string& error,
                      const BlackFix& black = BlackFix());

enum class TranscodeResult { Done, NotApplicable, Failed };

/**
 * Re-saves the DNG in [data] into [out], optionally compressing a 2x2 Bayer mosaic as lossy JPEG XL (DNG 1.7.1,
 * [lossyJxl] with libjxl [distance] and [effort] 1..9), embedding an already-encoded sRGB JPEG preview in the negative's
 * native/sensor orientation ([previewJpeg]/[previewSize]), and/or shifting DNG BaselineExposure by
 * [baselineExposureDelta] EV (0 = unchanged; quantised to 0.01 EV by the DNG SDK). Note: WriteDNG re-encodes stage-1
 * raw data and drops any previously embedded previews unless [previewJpeg] is supplied in the same call; a compressing
 * [lossyLinear] rewrite without one (and without a baseline shift) keeps the source's largest JPEG preview.
 * [lossyLinear]: RawBoy Camera's compression: also compress a demosaiced 3-channel raw (Apple ProRAW, a video long exposure's
 * linear DNG) at full size, keep Apple's MakerNote and a mosaic's noise below black (its curve in a LinearizationTable), and note the original's clip levels (kPrivateBrightest).
 * Preserves orientation and any RawBoy Camera depth trailer ("RBDP").
 * [lossless]: re-save even when nothing else applies. WriteDNG packs integer raw data as lossless JPEG, about half the size of
 * the uncompressed DNGs Android writes.
 * NotApplicable: none of lossy JXL, a valid preview, a non-zero baseline delta or [lossless] applied; [out] is untouched.
 * Failed: [error] says why.
 */
TranscodeResult rewriteDng(const uint8_t* data, size_t size, bool lossyJxl, float distance, int effort,
                           const uint8_t* previewJpeg, size_t previewSize, std::vector<uint8_t>& out,
                           std::string& error, float baselineExposureDelta = 0.0f, bool lossless = false,
                           bool lossyLinear = false);

/** Convenience wrapper: lossy JPEG XL transcode without an embedded preview. */
TranscodeResult transcodeToLossyJxlDng(const uint8_t* data, size_t size, float distance, int effort,
                                       std::vector<uint8_t>& out, std::string& error);

/** Unpacked stage-1 16-bit Bayer CFA image and levels extracted from a DNG (dng_cfa_write.cpp). */
struct DngStage1 {
    int width = 0;
    int height = 0;
    float black[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    float white = 0.0f;
    int cfa[4] = {0, 1, 1, 2};
    float asShotNeutral[3] = {1.0f, 1.0f, 1.0f};
    float noiseScale = 0.0f;
    float noiseOffset = 0.0f;
    std::vector<uint16_t> pixels;
};

/** Extracts 16-bit single-plane Bayer pixels, levels, CFA pattern, neutral WB, and noise profile from a DNG. */
bool extractDngStage1(const uint8_t* data, size_t size, DngStage1& out, std::string& error);

/** The same into memory of the caller's: [place] gets the size and returns where the samples go (null: give up); out.pixels stays empty. */
bool extractDngStage1(const uint8_t* data, size_t size, DngStage1& out, std::string& error,
                      const std::function<uint16_t*(int, int)>& place);

#if RAWBOY_WITH_DNG_SDK
/**
 * readMosaic's answer for a Bayer raw that RawBoy Camera compressed (lossy JPEG XL with its kPrivateBrightest note), which
 * LibRaw can't open. White is the file's, as readMosaic keeps it, so compressed and original frames of one series develop alike.
 * False for any other file. Reads no pixels.
 */
bool readCompressedMosaic(const uint8_t* data, size_t size, DecodedImage& out, Mosaic& mosaic, std::string& error,
                          const BlackFix& black);
/** Its samples, on the scale of readCompressedMosaic's black and gain. */
bool extractCompressedMosaic(const uint8_t* data, size_t size, DngStage1& out, std::string& error,
                             const std::function<uint16_t*(int, int)>& place);
#endif

/**
 * Clones [refDng] via the Adobe DNG SDK, replaces its stage-1 image with [pixels] ([width] x [height] 16-bit CFA),
 * optionally updates BlackLevel ([black4] if non-null), WhiteLevel ([white] if > 0), BaselineExposure (+=
 * [extraBaselineEv]), scales NoiseProfile by headroom and [effectiveFrames], embeds an optional native-orientation
 * JPEG preview, and writes a lossless DNG preserving ColorMatrix, Calibration, OpcodeLists, EXIF, GPS, Orientation,
 * and any "RBDP" depth trailer.
 */
bool writeMergedCfaDng(const uint8_t* refDng, size_t refDngSize, const uint16_t* pixels, int width, int height,
                       const float* black4, float white, float extraBaselineEv, float effectiveFrames,
                       const uint8_t* previewJpeg, size_t previewSize, std::vector<uint8_t>& out, std::string& error);

/**
 * Writes a 16-bit 3-channel LinearRaw DNG (PhotometricInterpretation = 34892) in linear Rec.2020 (D65) via the
 * Adobe DNG SDK, with exact XYZ D65 -> Rec.2020 ColorMatrix1/2, AsShotNeutral = (1, 1, 1), BaselineExposure,
 * TIFF/EXIF Orientation (1..8), optional EXIF/GPS metadata, and optional native-orientation sRGB JPEG preview.
 * [pixels]: interleaved width * height * 3 uint16_t samples in [0..65535].
 */
bool writeLinearRgbDng(const uint16_t* pixels, int width, int height, float baselineExposure, int orientation,
                       const PhotoMetadata* metadata, const uint8_t* previewJpeg, size_t previewSize,
                       std::vector<uint8_t>& out, std::string& error);
#endif

/**
 * Area-average downscale into [dstW] x [dstH] RGB half floats. With [boostHighlights], each full-resolution pixel
 * near/above clipping is scaled up first (pre-clip highlight reconstruction), so small light sources keep
 * their energy in the bloom source images. Must match bloomBoost() in the shader.
 */
void downsample(const DecodedImage& img, int dstW, int dstH, uint16_t* dst, bool boostHighlights);

/**
 * Area-average downscale of a sub-rectangle [ox, oy, ow, oh] of a [dstW] x [dstH] output image, written tightly
 * packed into [dst] (ow * oh * 3 half floats). Matches downsample() pixel-for-pixel inside the sub-rectangle.
 */
void downsampleRegion(const DecodedImage& img, int dstW, int dstH, int ox, int oy, int ow, int oh, uint16_t* dst,
                      bool boostHighlights);

/**
 * Builds the 512 px base, 512 px highlight-boosted halo, and 64 px boosted tail: base and halo share one scan of the
 * full-resolution image; the tail is downsample(..., true) as before, so all three equal the separate calls'.
 */
void downsampleCopies(const DecodedImage& img, int baseW, int baseH, uint16_t* baseDst, uint16_t* haloDst, int tailW,
                      int tailH, uint16_t* tailDst);

/** Copies a full-resolution tile (RGB half floats, tightly packed) into [dst]; the caller checks bounds. */
void copyTile(const DecodedImage& img, int x, int y, int w, int h, uint16_t* dst);

/** Noise std in the develop shader's denoise domain (sqrt of decoded linear values); 0 = not measured. */
struct NoiseLevel {
    float luma = 0.0f;
    float chroma = 0.0f;
};

/**
 * Measures luma and colour noise on the full-resolution image (noise.cpp); zeros for display sources. A draft reads as
 * its full decode would, through fitted factors.
 */
NoiseLevel estimateNoise(const DecodedImage& img);

// Applies a TIFF/EXIF orientation (1..8) in place.
void applyOrientation(DecodedImage& image, int tiffOrientation);

/**
 * Where source pixel (sx, sy) of a [w] x [h] image lands after TIFF/EXIF orientation [o], as an index into
 * the oriented image's RGB samples. For one source row it's linear in sx: start(sy) + sx * step.
 */
struct OrientedRow {
    size_t start;
    ptrdiff_t step;
};
OrientedRow orientedRow(int o, int w, int h, int sy);

}  // namespace rawboy
