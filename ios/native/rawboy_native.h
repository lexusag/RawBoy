// RawBoy iOS: C API over the engine's decoder (RawBoyNative.framework), the iOS counterpart of jni_bridge.cpp and
// the web build's wasm_bridge.cpp. Swift calls it directly (ios/Engine/app/rawboy/raw/RawNative.swift).
//
// Strings and arrays returned by an RBImage are owned by it and valid until rb_close. Nothing here throws:
// failures return NULL/false with the reason in [error].

#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#if defined(RAWBOY_NATIVE_EXPORTS)
#define RB_API __declspec(dllexport)
#elif defined(RAWBOY_NATIVE_STATIC)
#define RB_API
#else
#define RB_API __declspec(dllimport)
#endif
#else
#define RB_API __attribute__((visibility("default")))
#endif

typedef struct RBImage RBImage;

/** The photo's EXIF essentials (rawboy::PhotoMetadata); unknown numbers are NaN (iso 0), unknown strings empty. */
typedef struct {
    const char* make;
    const char* model;
    const char* lensMake;
    const char* lensModel;
    const char* artist;
    const char* copyright;
    const char* dateTimeOriginal;  // "YYYY:MM:DD HH:MM:SS"
    const char* subSecTimeOriginal;
    const char* offsetTimeOriginal;
    double exposureTime;  // seconds
    double fNumber;
    double exposureBias;  // EV
    double focalLength;   // mm
    double focalLength35mm;
    float iso;
    bool hasGps;
    double gpsLatitude[3], gpsLongitude[3];  // degrees, minutes, seconds
    char gpsLatitudeRef, gpsLongitudeRef;
    double gpsAltitude;  // metres
    bool gpsBelowSeaLevel;
    double gpsTimeStamp[3];  // the fix's UTC hours, minutes, seconds (NaN if unknown)
    const char* gpsDateStamp;  // the fix's UTC date, "YYYY:MM:DD" (empty if unknown)
} RBMetadata;

/** True when the Adobe DNG SDK (DNG 1.7 / JPEG XL) is built in. */
RB_API bool rb_has_dng_sdk(void);

/**
 * Decodes a raw file's bytes into linear Rec.2020 half floats (see rawboy::decodeAny). [extraBlack]: black to
 * subtract beyond the file's, as a fraction of the white range (Camera only; 0 elsewhere).
 */
RB_API RBImage* rb_open(const uint8_t* data, size_t size, float extraBlack, char* error, size_t errorSize);
/**
 * rb_open at half size without demosaic, 2-4x faster, for small copies and the noise level only (raws with a CFA; others
 * decode in full). rb_width and rb_height give the decoded pixels' size, rb_full_width and rb_full_height the photo's.
 */
RB_API RBImage* rb_open_draft(const uint8_t* data, size_t size, float extraBlack, char* error, size_t errorSize);
/**
 * rb_open with a black-level fix for Bayer DNGs with a per-site BlackLevel (see rawboy::BlackFix): [exactBlack] takes
 * the file's fractional black off exactly, [pedestal] keeps that many DN of noise below black instead of clipping it
 * (< 0 = sized from the file's range, 0 = LibRaw's clip). Other raws decode as with rb_open.
 */
RB_API RBImage* rb_open_black(const uint8_t* data, size_t size, float extraBlack, bool exactBlack, float pedestal,
                              char* error, size_t errorSize);
/**
 * A HEIC or PNG decoded by ImageIO: [rgba] half-float RGBA in extended linear sRGB, [rowBytes] apart. [orientation] (1..8)
 * is applied here; [file] (optional) is the HEIF file, for its EXIF.
 */
RB_API RBImage* rb_open_pixels(const uint16_t* rgba, int width, int height, size_t rowBytes, int orientation,
                               const uint8_t* file, size_t fileSize, char* error, size_t errorSize);
/**
 * An image of finished pixels: linear Rec.2020 half floats, three per pixel, as rb_downsample gives them. For healing a
 * preview without its raw. [displayReferred]: as rb_display_referred. nullptr when there is no memory for it.
 */
RB_API RBImage* rb_open_halves(const uint16_t* rgb, int width, int height, bool displayReferred);
RB_API void rb_close(RBImage* image);

/** How to develop a Bayer DNG's own samples (rawboy::Mosaic). [gains]: pointsV x pointsH x 3, free with rb_free_floats. */
typedef struct RBMosaic {
    int width, height, left, top;
    int colour[4];
    float black[3], gain[3], clip[3];
    float blown[3];  // where highlights are blown: clip, until rb_mosaic_find_clip has seen the samples
    float toRec2020[9];
    float keepBelow, nearBlack;
    int pointsV, pointsH;
    float spacingV, spacingH, originV, originH;
    float* gains;
} RBMosaic;

/**
 * Opens a plain Bayer DNG without its pixels: the image has a size, lens, white and metadata only, so nothing that reads a
 * picture may be called on it. The samples come from rb_dng_extract_stage1. NULL for any other file.
 */
RB_API RBImage* rb_open_mosaic(const uint8_t* data, size_t size, bool exactBlack, float pedestal, RBMosaic* out, char* error,
                               size_t errorSize);
/**
 * Finds in the file's [samples] (its whole plane, [stride] a row) the level the sensor really clips at, which can be below the
 * white level (3567 of 4095 on an iPhone), and lowers mosaic->blown and the image's clip level to it. Nothing when a compressed
 * raw's own note has told rb_open_mosaic.
 */
RB_API void rb_mosaic_find_clip(RBImage* image, RBMosaic* mosaic, const uint16_t* samples, int stride);
/** A JPEG/HEIC (taken back to scene light by the decoder), not a raw. */
RB_API bool rb_display_referred(const RBImage* image);

RB_API int rb_width(const RBImage* image);
RB_API int rb_height(const RBImage* image);
/** The photo's size at full resolution: rb_width and rb_height unless it was opened with rb_open_draft. */
RB_API int rb_full_width(const RBImage* image);
RB_API int rb_full_height(const RBImage* image);
/** As-shot white chromaticity (CIE xy) into out[2]. */
RB_API void rb_as_shot_white(const RBImage* image, double* out);
RB_API float rb_iso(const RBImage* image);
/** DNG BaselineExposure in EV (already applied), NaN when the file has none. */
RB_API float rb_baseline_exposure(const RBImage* image);
/** Value of a photosite clipped in every channel (blown highlights), 0 when unknown (see DecodedImage::clipLevel). */
RB_API float rb_clip_level(const RBImage* image);
/** Fades colour to the luminance below [lowSigma..highSigma] x the dark-area noise sigma (shadows only). */
RB_API void rb_shadow_desaturate(RBImage* image, float lowSigma, float highSigma);
RB_API const char* rb_camera(const RBImage* image);
RB_API const char* rb_decoder(const RBImage* image);
RB_API const char* rb_lens_name(const RBImage* image);
RB_API void rb_metadata(const RBImage* image, RBMetadata* out);

/** Lens data for the GPU: 41 doubles, the layout of RawNative.lensInfo (see jni_bridge.cpp). */
RB_API void rb_lens_info(const RBImage* image, double* out);
/** Luminance shading gains (pointsV x pointsH), *count = 0 when there are none. */
RB_API const float* rb_lens_shading(const RBImage* image, size_t* count);

/**
 * The RawBoy Camera depth map in the file's "RBDP" trailer (DecodedImage::depth): false when there is none, else
 * out[0..4] = width, height, hardware (0/1), subject detected (0/1), focus depth (0..65535 = 0..1).
 */
RB_API bool rb_depth_info(const RBImage* image, int32_t* out);
/** The 8-bit map (width x height, 0 = near, 255 = far), valid while the image is open; *count = 0 when there is none. */
RB_API const uint8_t* rb_depth_data(const RBImage* image, size_t* count);
/** Distance per map pixel in millimetres (0 unknown, 65535 farther), version 2 trailers only; *count = 0 otherwise. */
RB_API const uint16_t* rb_depth_millimetres(const RBImage* image, size_t* count);

/** Area-average downscale into dst (dstW x dstH RGB half floats); see rawboy::downsample. */
RB_API void rb_downsample(const RBImage* image, int dstW, int dstH, uint16_t* dst, bool boostHighlights);
/** Area-average downscale of sub-rectangle [ox, oy, ow, oh] of a dstW x dstH image into dst (ow*oh*3 half floats). */
RB_API bool rb_downsample_region(const RBImage* image, int dstW, int dstH, int ox, int oy, int ow, int oh,
                                 uint16_t* dst, bool boostHighlights);
/** Copies a full-resolution tile (RGB half floats, tightly packed); false if it's out of bounds. */
RB_API bool rb_copy_tile(const RBImage* image, int x, int y, int width, int height, uint16_t* dst);
/** Luma and colour noise std in the denoise domain (rawboy::estimateNoise) into out[2]; zeros if not measured. */
RB_API void rb_noise_level(const RBImage* image, float* out);

/**
 * Blemish candidates on skin, (x, y, radius, score) per spot, most obvious first; [mask] holds maskW x maskH skin
 * probabilities. Returns a malloc'd array of *count floats (free with rb_free_floats), NULL when there are none.
 */
RB_API float* rb_detect_blemishes(const RBImage* image, const float* mask, int maskW, int maskH, float faceDiameter,
                                  size_t* count);
RB_API void rb_free_floats(float* values);
/**
 * Incremental unified polyline healing/cloning (rawboy::syncHealing).
 * [packedStrokes]: packed unified stroke buffer (rawboy::unpackPolyStrokes).
 * [mask]/[maskW]/[maskH]: optional skin mask (NULL or <2x2 to omit).
 * [dirtyOut]: receives [x, y, width, height] in full-res pixels (width <= 0 if unchanged).
 * [resolvedOut]: optional buffer receiving (srcX, srcY) pairs per stroke; returns count of floats written.
 */
RB_API size_t rb_sync_heal(RBImage* image, const float* spots, size_t spotCount, const float* packedStrokes,
                           size_t strokeFloats, const float* mask, int maskW, int maskH, int32_t* dirtyOut,
                           float* resolvedOut, size_t resolvedCap);


// ---- RawBoy Packer (macOS and Windows builds only: dng_pack.cpp needs the Adobe DNG SDK; the iOS slices don't have these) ----

/** What a file is and what packing it did (rawboy::PackInfo); strings are NUL-terminated and may be empty. */
typedef struct {
    char make[64], model[64], lens[96], format[16];
    int width, height;
    bool dng, mosaic, bayer;
    char lensData[16];  // "Sony", "Fujifilm" or ""
    bool lensDistortion, lensVignetting, lensCa, adobeHints;
    int bits;
    char compression[48], dngVersion[16];
    // rb_pack only:
    int modeUsed;  // RBPackMode
    bool linear, lensWritten;
    char preview[16];  // "camera", "rendered", "none"
    int outWidth, outHeight;
    double seconds;
} RBPackInfo;

typedef enum { RB_PACK_LOSSLESS_JPEG = 0, RB_PACK_LOSSLESS_JXL = 1, RB_PACK_SMALL_RAW = 2, RB_PACK_MICRO = 3 } RBPackMode;

typedef struct {
    int mode;  // RBPackMode
    float distance;
    int effort, maxSize, previewSize;
    bool lensCorrections, keepGps;
    int threads;
    /** Optional: read while packing (from any thread); a non-zero value stops it with the error "cancelled". */
    const volatile int* cancel;
    /** Optional: overall progress 0..1 (from any thread, never going back), with [progressContext]. */
    void (*progress)(double fraction, void* context);
    void* progressContext;
} RBPackOptions;

/** Encodes 8-bit sRGB RGB as a JPEG: on success *jpeg is a malloc'd buffer (the packer frees it) and true is returned. */
typedef bool (*RBPreviewEncoder)(const uint8_t* rgb, int width, int height, uint8_t** jpeg, size_t* size, void* context);

/** Reads what [data] (a camera raw or a DNG) is without decoding the image. false with [error] when it can't. */
RB_API bool rb_pack_inspect(const uint8_t* data, size_t size, RBPackInfo* info, char* error, size_t errorSize);

/**
 * Packs [data] into a DNG: *out is a malloc'd buffer of *outSize bytes (free with rb_pack_free). Blocks until done
 * (seconds, 100+ MB of memory): run it on its own thread, with a big stack. false with [error] when it fails.
 */
RB_API bool rb_pack(const uint8_t* data, size_t size, const RBPackOptions* options, RBPreviewEncoder encoder, void* context,
                    uint8_t** out, size_t* outSize, RBPackInfo* info, char* error, size_t errorSize);

/**
 * As rb_pack, but the DNG is written to the file at [path] as it is made (created or truncated: a failed or cancelled
 * pack leaves a partial file for the caller to remove). [path] is UTF-8 on every platform. Less memory than rb_pack: the
 * result is never held whole.
 */
RB_API bool rb_pack_to_file(const uint8_t* data, size_t size, const RBPackOptions* options, RBPreviewEncoder encoder,
                            void* context, const char* path, RBPackInfo* info, char* error, size_t errorSize);

RB_API void rb_pack_free(uint8_t* buffer);

// ---- JPEG XL previews of DNG 1.7 files (Windows builds only: needs the Adobe DNG SDK's libjxl) ----

/**
 * Decodes a JPEG XL image into 8-bit sRGB RGBA: width x height x 4 bytes, malloc'd (free with rb_jxl_free). NULL with
 * [error] when it can't.
 */
RB_API uint8_t* rb_jxl_decode(const uint8_t* data, size_t size, int* width, int* height, char* error, size_t errorSize);
RB_API void rb_jxl_free(uint8_t* rgba);

// ---- DNG rewriting & preview embedding (RawBoy Camera; needs Adobe DNG SDK) ----

/**
 * Re-saves [dng], optionally embedding [previewJpeg] (an sRGB JPEG in the negative's native/sensor orientation,
 * matching IFD0's Orientation tag; pass NULL/0 to omit) and/or shifting DNG BaselineExposure by
 * [baselineExposureDelta] EV (0 = unchanged; quantised to 0.01 EV by the DNG SDK). Note: WriteDNG re-encodes stage-1
 * raw data and drops any previously embedded previews unless [previewJpeg] is supplied in the same call. Preserves
 * orientation and any RawBoy Camera depth trailer ("RBDP").
 * [lossyJxl] compresses a Bayer mosaic, [lossyLinear] a demosaiced 3-channel raw (ProRAW), both as lossy JPEG XL
 * (DNG 1.7); without [previewJpeg] and a baseline shift, the source's own JPEG preview is then kept if it has one.
 * Returns 0 on success (*out is a malloc'd buffer of *outSize bytes, free with rb_dng_free),
 * 1 if unchanged, 2 if built without the Adobe DNG SDK, or -1 on error (with [error] populated).
 */
RB_API int rb_dng_rewrite(const uint8_t* dng, size_t dngSize, const uint8_t* previewJpeg, size_t previewSize,
                          float baselineExposureDelta, bool lossyJxl, bool lossyLinear, uint8_t** out, size_t* outSize,
                          char* error, size_t errorSize);

/**
 * Re-saves [dng] with [previewJpeg] (an sRGB JPEG in the negative's native/sensor orientation, matching IFD0's
 * Orientation tag) embedded as its primary DNG preview.
 * Returns 0 on success (*out is a malloc'd buffer of *outSize bytes, free with rb_dng_free),
 * 1 if unchanged, 2 if built without the Adobe DNG SDK, or -1 on error (with [error] populated).
 */
RB_API int rb_dng_embed_preview(const uint8_t* dng, size_t dngSize, const uint8_t* previewJpeg, size_t previewSize,
                                uint8_t** out, size_t* outSize, char* error, size_t errorSize);

RB_API void rb_dng_free(uint8_t* buffer);

/** Unpacked stage-1 16-bit Bayer CFA image and levels extracted from a DNG (free pixels with rb_dng_stage1_free). */
typedef struct {
    int width;
    int height;
    float black[4];
    float white;
    int cfa[4];
    float asShotNeutral[3];
    float noiseScale;
    float noiseOffset;
    uint16_t* pixels;
} RBDngStage1;

/**
 * Extracts 16-bit Bayer stage-1 pixels, levels, CFA pattern, neutral WB, and noise profile from [dng].
 * Returns 0 on success (free out->pixels with rb_dng_stage1_free), 2 if built without Adobe DNG SDK, -1 on error.
 */
RB_API int rb_dng_extract_stage1(const uint8_t* dng, size_t dngSize, RBDngStage1* out, char* error, size_t errorSize);
/**
 * The same with the samples written straight where [place] says (given the width and height; NULL gives up), so that a video's
 * frames aren't copied from buffer to buffer. out->pixels stays NULL.
 */
RB_API int rb_dng_extract_stage1_into(const uint8_t* dng, size_t dngSize, RBDngStage1* out, uint16_t* (*place)(void* context, int width, int height),
                                      void* context, char* error, size_t errorSize);
RB_API void rb_dng_stage1_free(uint16_t* pixels);

/**
 * Clones [refDng], replaces its stage-1 image with [pixels] ([width] x [height] 16-bit Bayer), optionally updates
 * BlackLevel ([black4] if non-NULL), WhiteLevel ([white] if > 0), BaselineExposure (+= [extraBaselineEv]), scales
 * NoiseProfile by headroom and [effectiveFrames], embeds an optional native-orientation JPEG preview, and writes a
 * lossless DNG preserving calibration, opcodes, EXIF, GPS, orientation, and any "RBDP" depth trailer.
 * Returns 0 on success (*out is malloc'd, free with rb_dng_free), 2 if built without Adobe DNG SDK, -1 on error.
 */
RB_API int rb_dng_write_merged_cfa(const uint8_t* refDng, size_t refDngSize, const uint16_t* pixels, int width,
                                   int height, const float* black4, float white, float extraBaselineEv,
                                   float effectiveFrames, const uint8_t* previewJpeg, size_t previewSize,
                                   uint8_t** out, size_t* outSize, char* error, size_t errorSize);

/**
 * Writes a 16-bit 3-channel LinearRaw DNG (PhotometricInterpretation = 34892) in linear Rec.2020 (D65) via the
 * Adobe DNG SDK with exact XYZ D65 -> Rec.2020 ColorMatrix1/2, AsShotNeutral = (1, 1, 1), [baselineExposure],
 * TIFF [orientation] (1..8), optional EXIF/GPS [metadata], and optional native-orientation sRGB JPEG preview.
 * [pixels]: interleaved width * height * 3 uint16_t samples.
 * Returns 0 on success (*out is malloc'd, free with rb_dng_free), 2 if built without Adobe DNG SDK, -1 on error.
 */
RB_API int rb_dng_write_linear_rgb(const uint16_t* pixels, int width, int height, float baselineExposure,
                                   int orientation, const RBMetadata* metadata, const uint8_t* previewJpeg,
                                   size_t previewSize, uint8_t** out, size_t* outSize, char* error, size_t errorSize);

// ---- Multi-frame Bayer burst merge & long-exposure stacking (RawBoy Camera) ----

typedef struct RBBurstMerger RBBurstMerger;
typedef struct RBLongExposure RBLongExposure;

/**
 * Creates a streaming Bayer burst merger (rawboy::BurstMerger). [black]: 4 per-CFA-site black levels (row-major 2x2).
 * [noiseScale]/[noiseOffset]: variance = scale * signal + offset (0, 0 = estimate from frames). [levelsKnown]: false
 * defers merging until rb_burst_set_levels is called. [extendHighlights]: true recovers clipped highlights from
 * darker frames into a 16-bit extended range (see rb_burst_output_levels). Returns NULL on invalid input or OOM.
 */
RB_API RBBurstMerger* rb_burst_create(int width, int height, const float* black, float white, float noiseScale,
                                      float noiseOffset, bool levelsKnown, bool extendHighlights);
/** Copies one 16-bit Bayer plane ([rowStride] bytes/row); returns frame index (0 = reference) or -1 on error. */
RB_API int rb_burst_add_frame(RBBurstMerger* merger, const uint8_t* data, int rowStride, double gain);
/** Sets exposure gain (time x ISO) for [frame]; triggers streaming merge once levels are known. */
RB_API void rb_burst_set_gain(RBBurstMerger* merger, int frame, double gain);
/** Sets reference black levels (NULL = keep create's) and noise model; unblocks queued frames. */
RB_API void rb_burst_set_levels(RBBurstMerger* merger, const float* black, float noiseScale, float noiseOffset);
/** Sets 2x2 CFA channel map (0=R, 1=G, 2=B, row-major) and camera neutral [nR, nG, nB] for highlight fallback. */
RB_API void rb_burst_set_color(RBBurstMerger* merger, const int* cfa, const float* neutral);
/** Takes the clip level from the reference frame (BurstMerger::detectClip). Call before the first frame. */
RB_API void rb_burst_detect_clip(RBBurstMerger* merger);
/** Finishes merging and returns width x height 16-bit samples (valid until rb_burst_destroy), or NULL if empty. */
RB_API const uint16_t* rb_burst_finish(RBBurstMerger* merger);
/** Writes [black0, black1, black2, black3, white, extraBaselineEv] into out[6]; valid after rb_burst_finish. */
RB_API void rb_burst_output_levels(const RBBurstMerger* merger, float* out);
/** How far (EV) darker frames reach above where the reference clips, 0 without them; valid after rb_burst_finish. */
RB_API float rb_burst_recovered_ev(const RBBurstMerger* merger);
/** Copies up to [cap] per-frame mean tile weights (0..1) into [out]; returns total weight count. */
RB_API size_t rb_burst_frame_weights(const RBBurstMerger* merger, float* out, size_t cap);
RB_API int rb_burst_frames(const RBBurstMerger* merger);
RB_API int rb_burst_max_queued(const RBBurstMerger* merger);
RB_API void rb_burst_destroy(RBBurstMerger* merger);

/** Creates a running Bayer long-exposure stacker (average when [lighten] is false, per-sample max when true). */
RB_API RBLongExposure* rb_long_exposure_create(int width, int height, bool lighten);
/**
 * Creates a running Bayer long-exposure stacker with extended mode and T4.3 options:
 * [mode]: 0 = Average, 1 = Lighten, 2 = SigmaClip (2-cluster majority outlier rejection), 3 = Triple (mean/max/diff).
 * [black4]: optional 4 per-CFA-site black levels; [white]: clip level; [noiseScale]/[noiseOffset]: sensor noise model.
 * [alignMicroShake]: true enables Bayer-safe 4-level grey pyramid global alignment.
 * [extendHighlights]: true accepts underexposed tail frames via rb_long_exposure_add_highlight_frame.
 * [sigmaK]: sigma rejection multiplier for SigmaClip (<= 0 defaults to 3.5).
 */
RB_API RBLongExposure* rb_long_exposure_create_ex(int width, int height, int mode, const float* black4, float white,
                                                  float noiseScale, float noiseOffset, bool alignMicroShake,
                                                  bool extendHighlights, float sigmaK);
/** Folds one 16-bit Bayer plane ([rowStride] bytes/row) into the stack; returns total frame count or -1 on error. */
RB_API int rb_long_exposure_add_frame(RBLongExposure* stacker, const uint8_t* data, int rowStride);
/** Folds one underexposed static highlight frame ([relGain] = refGain / frameGain > 1.15); returns highlight count. */
RB_API int rb_long_exposure_add_highlight_frame(RBLongExposure* stacker, const uint8_t* data, int rowStride,
                                                float relGain);
/** Returns width x height 16-bit stacked samples (valid until rb_long_exposure_destroy), or NULL if no frames. */
RB_API const uint16_t* rb_long_exposure_finish(RBLongExposure* stacker);
/** Takes the clip level from the first frame (LongExposure::detectClip). Call before it. */
RB_API void rb_long_exposure_detect_clip(RBLongExposure* stacker);
/** In Triple (or Lighten) mode, returns width x height 16-bit max samples after finish, or NULL. */
RB_API const uint16_t* rb_long_exposure_finish_max(RBLongExposure* stacker);
/** In Triple mode, returns width x height 16-bit diff (max - mean) samples after finish, or NULL. */
RB_API const uint16_t* rb_long_exposure_finish_diff(RBLongExposure* stacker);
/** Writes [black0, black1, black2, black3, white, extraBaselineEv] into out[6]; valid after rb_long_exposure_finish. */
RB_API void rb_long_exposure_output_levels(const RBLongExposure* stacker, float* out);
RB_API int rb_long_exposure_frames(const RBLongExposure* stacker);
RB_API int rb_long_exposure_highlight_frames(const RBLongExposure* stacker);
RB_API void rb_long_exposure_destroy(RBLongExposure* stacker);


// ---- RawBoy Video takes (.rbraw, app-video's raw_video_reader.cpp; macOS builds only: RawBoy Desktop's Video mode) ----

/** A take's header (rbraw::RbrawFileHeader): the recorded Bayer frame and how to develop it. */
typedef struct {
    int width, height;     // recorded Bayer frame
    int sensorWidth, sensorHeight, cropX, cropY; // the whole sensor and the frame's top left corner on it
    int cfa;               // Camera2: 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR
    int whiteLevel;
    int orientation;       // clockwise degrees to upright
    double fps;
    int frameCount, droppedFrames;
    float cameraToSrgb[9]; // white-balanced camera RGB -> linear sRGB, row-major
    float extraBlack;
    int audioSampleRate, audioChannels;
    long long audioOffsetUs;
    char cameraModel[64];
} RBRawTakeInfo;

/** One frame's metadata (rbraw::RbrawFrameHeader) and its lens shading map's size (0 x 0 = none). */
typedef struct {
    long long timestampNs;
    int postRawBoost;      // 100 = 1x
    float blackLevel[4];   // 2x2, row-major
    float asShotNeutral[3];
    int shadingCols, shadingRows;
} RBRawFrameInfo;

typedef struct RBRawTake RBRawTake;

/** Opens a take; NULL with [error] when it can't. */
RB_API RBRawTake* rb_rbraw_open(const char* path, RBRawTakeInfo* info, char* error, size_t errorSize);
/** Frame [index]'s capture time in ns (sensor clock), or -1. */
RB_API long long rb_rbraw_timestamp(RBRawTake* take, int index);
/**
 * Reads frame [index] into [raw] (width x height samples) and its metadata; the shading map (cols x rows x 4 floats,
 * R, G averaged, B, 1; over the whole sensor, not the recorded frame) goes into [shading] when it holds [shadingCapacity] floats. false with [error] on failure.
 */
RB_API bool rb_rbraw_read(RBRawTake* take, int index, uint16_t* raw, RBRawFrameInfo* frame, float* shading,
                          size_t shadingCapacity, char* error, size_t errorSize);
RB_API void rb_rbraw_close(RBRawTake* take);

#ifdef __cplusplus
}
#endif
