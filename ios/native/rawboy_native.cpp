// RawBoy iOS: the decoder's C API (rawboy_native.h), the iOS counterpart of jni_bridge.cpp.

#include "rawboy_native.h"

#include "blemish.h"
#include "burst_merge.h"
#include "long_exposure.h"
#include "rawboy.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <new>
#include <string>

using rawboy::DecodedImage;

struct RBImage {
    DecodedImage image;
};

struct RBBurstMerger {
    int width;
    int height;
    rawboy::BurstMerger merger;

    RBBurstMerger(int w, int h, const float black[4], float white, float noiseScale, float noiseOffset,
                  bool levelsKnown, bool extendHighlights)
        : width(w),
          height(h),
          merger(w, h, black, white, noiseScale, noiseOffset, levelsKnown, extendHighlights) {}
};

struct RBLongExposure {
    int width;
    int height;
    rawboy::LongExposure stacker;

    RBLongExposure(int w, int h, bool lighten) : width(w), height(h), stacker(w, h, lighten) {}
    RBLongExposure(int w, int h, rawboy::LongExposureMode mode, const float* black4, float white, float noiseScale,
                   float noiseOffset, bool alignMicroShake, bool extendHighlights, float sigmaK)
        : width(w),
          height(h),
          stacker(w, h, mode, black4, white, noiseScale, noiseOffset, alignMicroShake, extendHighlights, sigmaK) {}
};

namespace {

void setError(char* error, size_t size, const std::string& message) {
    if (error && size) std::snprintf(error, size, "%s", message.c_str());
}

RBImage* openWith(const uint8_t* data, size_t size, float extraBlack, bool draft, const rawboy::BlackFix& black, char* error,
                  size_t errorSize) {
    if (!data || size == 0) {
        setError(error, errorSize, "file is empty");
        return nullptr;
    }
    try {
        auto handle = std::make_unique<RBImage>();
        std::string reason;
        if (!rawboy::decodeAny(data, size, handle->image, reason, extraBlack, draft, black)) {
            setError(error, errorSize, "Cannot decode file: " + reason);
            return nullptr;
        }
        return handle.release();
    } catch (const std::bad_alloc&) {
        setError(error, errorSize, "Not enough memory to decode this file");
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
    }
    return nullptr;
}

/**
 * findSensorClip for one frame of a series, which may have been through lossy JPEG XL (its pile of blown samples is then a sensor's
 * step or two wide, on a finer scale), and where often only the greens are blown: an iPhone's end in a thin tail over their pile.
 * [white] when nothing clips below it.
 */
float seriesClip(const uint16_t* samples, int stride, int width, int height, float black, float white) {
    const float range = white - black;
    if (!(range > 64.0f)) return white;
    // About one step of a 12-bit sensor.
    const int cell = std::max(1, static_cast<int>(std::lround(range / 3567.0f)));
    std::vector<uint32_t> hist[4];
    for (auto& h : hist) h.assign(65536 / cell + 1, 0);
    for (int y = 0; y < height; ++y) {
        const uint16_t* row = samples + size_t(y) * stride;
        for (int x = 0; x < width; ++x) ++hist[(y & 1) * 2 + (x & 1)][row[x] / cell];
    }
    const double pixels = double(width) * height;
    const int lowest = std::max(12, static_cast<int>((black + 0.7f * range) / cell));
    const int highest = std::min(static_cast<int>((white - std::max(8.0f, 0.005f * range)) / cell), 65536 / cell - 1);
    double level = 0.0, largest = 0.0;
    for (const auto& h : hist) {
        for (int v = highest; v >= lowest; --v) {
            const double pile = double(h[v - 1]) + h[v] + h[v + 1];
            if (pile < 1e-4 * pixels / 4 || pile <= largest) continue;  // not a step in the greens' tail
            double below = 0.0, above = 0.0;
            for (int i = v - 12; i < v - 8; ++i) below += h[i];
            if (pile < 4.0 * std::max(below, 1.0)) continue;
            // Nothing is lighter than a blown sample, but for a few.
            for (const auto& other : hist)
                for (size_t i = size_t(v) + 9; i < other.size(); ++i) above += other[i];
            if (above > std::max(0.5 * pile, 1e-5 * pixels)) continue;
            const double at = v + (double(h[v + 1]) - h[v - 1]) / pile;
            level = at * cell + (cell - 1) * 0.5;
            largest = pile;
        }
    }
    return level > 0.0 ? static_cast<float>(level) : white;
}

}  // namespace

extern "C" {

bool rb_has_dng_sdk(void) { return RAWBOY_WITH_DNG_SDK != 0; }

RBImage* rb_open_black(const uint8_t* data, size_t size, float extraBlack, bool exactBlack, float pedestal, char* error,
                       size_t errorSize) {
    rawboy::BlackFix black;
    black.exact = exactBlack;
    black.pedestal = pedestal;
    // RawBoy Camera's shots (the only caller that takes the black exactly and sizes the pedestal from the file) clip
    // below the white level after burst merges and DR tail frames: find each channel's real clip so blown white stays
    // neutral instead of magenta. Pro, Auto and Desktop decode as before.
    black.clipPlateau = exactBlack && pedestal < 0.0f;
    // The raws it compressed as JPEG XL (only the DNG SDK reads those) must open as the original did: same level, white, highlights.
    black.sdkAsLibRaw = black.clipPlateau;
    return openWith(data, size, extraBlack, false, black, error, errorSize);
}

RBImage* rb_open(const uint8_t* data, size_t size, float extraBlack, char* error, size_t errorSize) {
    return rb_open_black(data, size, extraBlack, false, 0.0f, error, errorSize);
}

RBImage* rb_open_draft(const uint8_t* data, size_t size, float extraBlack, char* error, size_t errorSize) {
    return openWith(data, size, extraBlack, true, {}, error, errorSize);
}

RBImage* rb_open_mosaic(const uint8_t* data, size_t size, bool exactBlack, float pedestal, RBMosaic* out, char* error,
                        size_t errorSize) {
    if (!out) return nullptr;
    std::memset(out, 0, sizeof(*out));
    try {
        rawboy::BlackFix black;
        black.exact = exactBlack;
        black.pedestal = pedestal;
        auto handle = std::make_unique<RBImage>();
        rawboy::Mosaic m;
        std::string reason;
        bool read = rawboy::readMosaic(data, size, handle->image, m, reason, black);
#if RAWBOY_WITH_DNG_SDK
        // A raw RawBoy Camera compressed: only the DNG SDK reads it.
        if (!read) {
            handle->image = rawboy::DecodedImage();
            m = rawboy::Mosaic();
            std::string compressed;
            read = rawboy::readCompressedMosaic(data, size, handle->image, m, compressed, black);
        }
#endif
        if (!read) {
            setError(error, errorSize, reason);
            return nullptr;
        }
        out->gains = static_cast<float*>(std::malloc(m.gains.size() * sizeof(float)));
        if (!out->gains) throw std::bad_alloc();
        std::memcpy(out->gains, m.gains.data(), m.gains.size() * sizeof(float));
        out->width = m.width;
        out->height = m.height;
        out->left = m.left;
        out->top = m.top;
        std::memcpy(out->colour, m.colour, sizeof(m.colour));
        std::memcpy(out->black, m.black, sizeof(m.black));
        std::memcpy(out->gain, m.gain, sizeof(m.gain));
        std::memcpy(out->clip, m.clip, sizeof(m.clip));
        const float blown = m.blown > 0.0f ? m.blown : 1.0f;
        for (int c = 0; c < 3; ++c) out->blown[c] = m.clip[c] * blown;
        handle->image.clipLevel *= blown;
        std::memcpy(out->toRec2020, m.toRec2020, sizeof(m.toRec2020));
        out->keepBelow = m.keepBelow;
        out->nearBlack = m.nearBlack;
        out->pointsV = m.pointsV;
        out->pointsH = m.pointsH;
        out->spacingV = m.spacingV;
        out->spacingH = m.spacingH;
        out->originV = m.originV;
        out->originH = m.originH;
        return handle.release();
    } catch (const std::bad_alloc&) {
        setError(error, errorSize, "Not enough memory to open this file");
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
    }
    return nullptr;
}

void rb_mosaic_find_clip(RBImage* image, RBMosaic* mosaic, const uint16_t* samples, int stride) {
    // The file may have said it already.
    if (!image || !mosaic || !samples || mosaic->blown[1] < mosaic->clip[1]) return;
    const float white = mosaic->black[1] + mosaic->clip[1] / mosaic->gain[1];
    float level = white;
    try {
        level = seriesClip(samples + size_t(mosaic->top) * stride + mosaic->left, stride, mosaic->width, mosaic->height,
                           mosaic->black[1], white);
    } catch (const std::bad_alloc&) {
    }
    if (!(level < white)) return;
    float before = 0.0f, after = 0.0f;
    for (int c = 0; c < 3; ++c) {
        mosaic->blown[c] = (level - mosaic->black[c]) * mosaic->gain[c];
        before += mosaic->clip[c];
        after += mosaic->blown[c];
    }
    image->image.clipLevel *= after / before;
}

RBImage* rb_open_pixels(const uint16_t* rgba, int width, int height, size_t rowBytes, int orientation,
                        const uint8_t* file, size_t fileSize, char* error, size_t errorSize) {
    try {
        auto handle = std::make_unique<RBImage>();
        std::string reason;
        if (!rawboy::decodeDisplayPixels(rgba, rawboy::DisplayPixels::LinearHalf, width, height, rowBytes,
                                         orientation, file, fileSize, handle->image, reason)) {
            setError(error, errorSize, "Cannot decode file: " + reason);
            return nullptr;
        }
        return handle.release();
    } catch (const std::bad_alloc&) {
        setError(error, errorSize, "Not enough memory to decode this file");
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
    }
    return nullptr;
}

RBImage* rb_open_halves(const uint16_t* rgb, int width, int height, bool displayReferred) {
    if (!rgb || width <= 0 || height <= 0) return nullptr;
    try {
        auto handle = std::make_unique<RBImage>();
        DecodedImage& image = handle->image;
        image.width = image.sensorWidth = width;
        image.height = image.sensorHeight = height;
        image.displayReferred = displayReferred;
        image.rgb.assign(rgb, rgb + static_cast<size_t>(width) * height * 3);
        return handle.release();
    } catch (const std::bad_alloc&) {
        return nullptr;
    }
}

void rb_close(RBImage* image) { delete image; }
bool rb_display_referred(const RBImage* image) { return image->image.displayReferred; }

int rb_width(const RBImage* image) { return image->image.width; }
int rb_height(const RBImage* image) { return image->image.height; }
int rb_full_width(const RBImage* image) { return image->image.fullWidth ? image->image.fullWidth : image->image.width; }
int rb_full_height(const RBImage* image) { return image->image.fullHeight ? image->image.fullHeight : image->image.height; }

void rb_as_shot_white(const RBImage* image, double* out) {
    out[0] = image->image.whiteX;
    out[1] = image->image.whiteY;
}

float rb_iso(const RBImage* image) { return image->image.iso; }
float rb_baseline_exposure(const RBImage* image) { return image->image.baselineExposure; }
float rb_clip_level(const RBImage* image) { return image->image.clipLevel; }


void rb_shadow_desaturate(RBImage* image, float lowSigma, float highSigma) {
    if (!image || !(highSigma > lowSigma) || !(lowSigma > 0.0f)) return;
    auto& px = image->image.rgb;
    const int w = image->image.width, h = image->image.height;
    if (w < 64 || h < 64 || px.size() < size_t(w) * h * 3) return;
    auto luma = [&](const uint16_t* p) {
        return 0.2627f * rawboy::halfToFloat(p[0]) + 0.6780f * rawboy::halfToFloat(p[1]) + 0.0593f * rawboy::halfToFloat(p[2]);
    };
    // Noise of the darkest part: neighbour-pixel luma differences over the darkest 20% of 16-px blocks.
    const int block = 16;
    std::vector<std::pair<float, int>> blocks;
    for (int by = 0; by + block <= h; by += block)
        for (int bx = 0; bx + block <= w; bx += block) {
            float sum = 0;
            for (int y = by; y < by + block; y += 2)
                for (int x = bx; x < bx + block; x += 2) {
                    const float l = luma(px.data() + (size_t(y) * w + x) * 3);
                    if (std::isfinite(l)) sum += l;  // a NaN sum would break the sort's ordering
                }
            blocks.emplace_back(sum, (by / block) * 100000 + bx / block);
        }
    if (blocks.size() < 10) return;
    std::sort(blocks.begin(), blocks.end());
    double s1 = 0, s2 = 0, n = 0;
    for (size_t k = 0; k < blocks.size() / 5; ++k) {
        const int by = (blocks[k].second / 100000) * block, bx = (blocks[k].second % 100000) * block;
        for (int y = by; y < by + block; y += 2)
            for (int x = bx; x + 1 < bx + block; x += 2) {
                const float d = luma(px.data() + (size_t(y) * w + x) * 3) - luma(px.data() + (size_t(y) * w + x + 1) * 3);
                if (!std::isfinite(d)) continue;
                s1 += d; s2 += double(d) * d; n += 1;
            }
    }
    if (n < 100) return;
    const float sigma = float(std::sqrt(std::max(0.0, s2 / n - (s1 / n) * (s1 / n)) / 2.0));
    if (!(sigma > 0.0f)) return;
    const float lo = lowSigma * sigma, hi = highSigma * sigma;
    const size_t count = size_t(w) * h;
    for (size_t i = 0; i < count; ++i) {
        uint16_t* p = px.data() + i * 3;
        const float r = rawboy::halfToFloat(p[0]), g = rawboy::halfToFloat(p[1]), b = rawboy::halfToFloat(p[2]);
        const float l = 0.2627f * r + 0.6780f * g + 0.0593f * b;
        if (!std::isfinite(l) || l >= hi) continue;
        float t = (l - lo) / (hi - lo);
        t = std::min(std::max(t, 0.0f), 1.0f);
        t = t * t * (3.0f - 2.0f * t);
        const float lp = std::max(l, 0.0f);
        p[0] = rawboy::floatToHalfSigned(lp + (r - l) * t, 0.0f);
        p[1] = rawboy::floatToHalfSigned(lp + (g - l) * t, 0.0f);
        p[2] = rawboy::floatToHalfSigned(lp + (b - l) * t, 0.0f);
    }
}
const char* rb_camera(const RBImage* image) { return image->image.camera.c_str(); }
const char* rb_decoder(const RBImage* image) { return image->image.decoder.c_str(); }
const char* rb_lens_name(const RBImage* image) { return image->image.lensName.c_str(); }

void rb_metadata(const RBImage* image, RBMetadata* out) {
    const rawboy::PhotoMetadata& m = image->image.metadata;
    out->make = m.make.c_str();
    out->model = m.model.c_str();
    out->lensMake = m.lensMake.c_str();
    out->lensModel = m.lensModel.c_str();
    out->artist = m.artist.c_str();
    out->copyright = m.copyright.c_str();
    out->dateTimeOriginal = m.dateTimeOriginal.c_str();
    out->subSecTimeOriginal = m.subSecTimeOriginal.c_str();
    out->offsetTimeOriginal = m.offsetTimeOriginal.c_str();
    out->exposureTime = m.exposureTime;
    out->fNumber = m.fNumber;
    out->exposureBias = m.exposureBias;
    out->focalLength = m.focalLength;
    out->focalLength35mm = m.focalLength35mm;
    out->iso = m.iso;
    out->hasGps = m.hasGps;
    std::memcpy(out->gpsLatitude, m.gpsLatitude, sizeof m.gpsLatitude);
    std::memcpy(out->gpsLongitude, m.gpsLongitude, sizeof m.gpsLongitude);
    out->gpsLatitudeRef = m.gpsLatitudeRef;
    out->gpsLongitudeRef = m.gpsLongitudeRef;
    out->gpsAltitude = m.gpsAltitude;
    out->gpsBelowSeaLevel = m.gpsBelowSeaLevel;
    std::memcpy(out->gpsTimeStamp, m.gpsTimeStamp, sizeof m.gpsTimeStamp);
    out->gpsDateStamp = m.gpsDateStamp.c_str();
}

// Same layout as jni_bridge.cpp's lensInfo.
void rb_lens_info(const RBImage* image, double* v) {
    const DecodedImage* img = &image->image;
    const rawboy::LensOpcodes& l = img->lens;
    std::fill(v, v + 41, 0.0);
    v[0] = img->orientation;
    v[1] = img->sensorWidth;
    v[2] = img->sensorHeight;
    v[3] = l.hasWarp;
    v[4] = l.warp.planes;
    for (int p = 0; p < 3; ++p)
        for (int k = 0; k < 6; ++k) v[5 + p * 6 + k] = l.warp.coef[p][k];
    v[23] = l.warp.centerX;
    v[24] = l.warp.centerY;
    v[25] = l.hasVignette;
    for (int k = 0; k < 5; ++k) v[26 + k] = l.vignette.k[k];
    v[31] = l.vignette.centerX;
    v[32] = l.vignette.centerY;
    const rawboy::ShadingGrid& s = img->shading;
    v[33] = !s.empty();
    v[34] = s.pointsV;
    v[35] = s.pointsH;
    v[36] = s.originV;
    v[37] = s.originH;
    v[38] = s.spacingV;
    v[39] = s.spacingH;
    v[40] = static_cast<double>(l.gainMaps.size());
}

const float* rb_lens_shading(const RBImage* image, size_t* count) {
    const rawboy::ShadingGrid& s = image->image.shading;
    *count = s.gains.size();
    return s.gains.empty() ? nullptr : s.gains.data();
}

void rb_downsample(const RBImage* image, int dstW, int dstH, uint16_t* dst, bool boostHighlights) {
    rawboy::downsample(image->image, dstW, dstH, dst, boostHighlights);
}

bool rb_copy_tile(const RBImage* image, int x, int y, int width, int height, uint16_t* dst) {
    const DecodedImage& img = image->image;
    if (x < 0 || y < 0 || width <= 0 || height <= 0 || width > img.width - x || height > img.height - y) return false;
    rawboy::copyTile(img, x, y, width, height, dst);
    return true;
}

bool rb_depth_info(const RBImage* image, int32_t* out) {
    const DecodedImage::DepthData& d = image->image.depth;
    if (d.empty()) return false;
    out[0] = d.width;
    out[1] = d.height;
    out[2] = d.hardware ? 1 : 0;
    out[3] = d.subjectDetected ? 1 : 0;
    out[4] = std::clamp(static_cast<int32_t>(std::lround(d.focusDepth * 65535.0f)), 0, 65535);
    return true;
}

const uint8_t* rb_depth_data(const RBImage* image, size_t* count) {
    *count = image->image.depth.data.size();
    return *count ? image->image.depth.data.data() : nullptr;
}

const uint16_t* rb_depth_millimetres(const RBImage* image, size_t* count) {
    *count = image->image.depth.millimetres.size();
    return *count ? image->image.depth.millimetres.data() : nullptr;
}

void rb_noise_level(const RBImage* image, float* out) {
    out[0] = out[1] = 0.0f;
    try {
        const rawboy::NoiseLevel n = rawboy::estimateNoise(image->image);
        out[0] = n.luma;
        out[1] = n.chroma;
    } catch (const std::exception&) {
        // Out of memory: not measured.
    }
}

float* rb_detect_blemishes(const RBImage* image, const float* mask, int maskW, int maskH, float faceDiameter,
                           size_t* count) {
    *count = 0;
    try {
        const auto spots = rawboy::detectBlemishes(image->image, {mask, maskW, maskH}, faceDiameter);
        if (spots.empty()) return nullptr;
        auto* flat = static_cast<float*>(std::malloc(spots.size() * 4 * sizeof(float)));
        if (!flat) return nullptr;
        for (size_t i = 0; i < spots.size(); ++i) {
            flat[i * 4] = spots[i].x;
            flat[i * 4 + 1] = spots[i].y;
            flat[i * 4 + 2] = spots[i].radius;
            flat[i * 4 + 3] = spots[i].score;
        }
        *count = spots.size() * 4;
        return flat;
    } catch (const std::exception&) {
        return nullptr;
    }
}

void rb_free_floats(float* values) { std::free(values); }

bool rb_downsample_region(const RBImage* image, int dstW, int dstH, int ox, int oy, int ow, int oh, uint16_t* dst,
                          bool boostHighlights) {
    if (!image || !dst || dstW <= 0 || dstH <= 0 || ow <= 0 || oh <= 0 || ox < 0 || oy < 0 || ow > dstW - ox ||
        oh > dstH - oy) {
        return false;
    }
    try {
        rawboy::downsampleRegion(image->image, dstW, dstH, ox, oy, ow, oh, dst, boostHighlights);
        return true;
    } catch (const std::exception&) {
        return false;
    }
}

size_t rb_sync_heal(RBImage* image, const float* spots, size_t spotCount, const float* packedStrokes,
                    size_t strokeFloats, const float* mask, int maskW, int maskH, int32_t* dirtyOut,
                    float* resolvedOut, size_t resolvedCap) {
    if (dirtyOut) dirtyOut[0] = dirtyOut[1] = dirtyOut[2] = dirtyOut[3] = 0;
    if (!image) return 0;
    try {
        std::vector<rawboy::Blemish> blemishes;
        blemishes.reserve(spotCount / 4);
        for (size_t i = 0; i + 3 < spotCount; i += 4) {
            blemishes.push_back({spots[i], spots[i + 1], spots[i + 2], spots[i + 3]});
        }
        const auto strokes = rawboy::unpackPolyStrokes(packedStrokes, strokeFloats);
        rawboy::SkinMaskView skinView;
        if (mask && maskW >= 2 && maskH >= 2) skinView = {mask, maskW, maskH};
        const auto res = rawboy::syncHealing(image->image, blemishes, strokes, skinView);
        if (dirtyOut) {
            dirtyOut[0] = res.dirty.x;
            dirtyOut[1] = res.dirty.y;
            dirtyOut[2] = res.dirty.width;
            dirtyOut[3] = res.dirty.height;
        }
        const size_t n = std::min(res.resolvedSources.size(), resolvedCap);
        if (resolvedOut && n > 0) std::copy_n(res.resolvedSources.data(), n, resolvedOut);
        return res.resolvedSources.size();
    } catch (const std::exception&) {
        return 0;
    }
}

int rb_dng_rewrite(const uint8_t* dng, size_t dngSize, const uint8_t* previewJpeg, size_t previewSize,
                   float baselineExposureDelta, bool lossyJxl, bool lossyLinear, uint8_t** out, size_t* outSize,
                   char* error, size_t errorSize) {
    if (out) *out = nullptr;
    if (outSize) *outSize = 0;
#if RAWBOY_WITH_DNG_SDK
    const bool hasPreview = previewJpeg != nullptr && previewSize > 0;
    const bool hasBaseline = std::isfinite(baselineExposureDelta) && baselineExposureDelta != 0.0f;
    if (!dng || dngSize == 0 || (!hasPreview && !hasBaseline && !lossyJxl && !lossyLinear) || !out || !outSize) return 1;
    try {
        std::vector<uint8_t> result;
        std::string err;
        const auto r = rawboy::rewriteDng(dng, dngSize, lossyJxl, 0.2f, 5, hasPreview ? previewJpeg : nullptr,
                                          hasPreview ? previewSize : 0, result, err,
                                          hasBaseline ? baselineExposureDelta : 0.0f, false, lossyLinear);
        if (r == rawboy::TranscodeResult::NotApplicable) return 1;
        if (r == rawboy::TranscodeResult::Failed) {
            if (error && errorSize > 0) {
                std::snprintf(error, errorSize, "%s", err.c_str());
            }
            return -1;
        }
        auto* buf = static_cast<uint8_t*>(std::malloc(result.size()));
        if (!buf) {
            if (error && errorSize > 0) std::snprintf(error, errorSize, "out of memory");
            return -1;
        }
        std::memcpy(buf, result.data(), result.size());
        *out = buf;
        *outSize = result.size();
        return 0;
    } catch (const std::exception& e) {
        if (error && errorSize > 0) std::snprintf(error, errorSize, "%s", e.what());
        return -1;
    }
#else
    (void)dng;
    (void)dngSize;
    (void)previewJpeg;
    (void)previewSize;
    (void)baselineExposureDelta;
    (void)error;
    (void)errorSize;
    return 2;
#endif
}

int rb_dng_embed_preview(const uint8_t* dng, size_t dngSize, const uint8_t* previewJpeg, size_t previewSize,
                         uint8_t** out, size_t* outSize, char* error, size_t errorSize) {
    if (!previewJpeg || previewSize == 0) {
        if (out) *out = nullptr;
        if (outSize) *outSize = 0;
        return 1;
    }
    return rb_dng_rewrite(dng, dngSize, previewJpeg, previewSize, 0.0f, false, false, out, outSize, error, errorSize);
}

void rb_dng_free(uint8_t* buffer) { std::free(buffer); }

#if RAWBOY_WITH_DNG_SDK
static void fillStage1(const rawboy::DngStage1& s1, RBDngStage1& out) {
    out.width = s1.width;
    out.height = s1.height;
    std::memcpy(out.black, s1.black, sizeof(out.black));
    out.white = s1.white;
    std::memcpy(out.cfa, s1.cfa, sizeof(out.cfa));
    std::memcpy(out.asShotNeutral, s1.asShotNeutral, sizeof(out.asShotNeutral));
    out.noiseScale = s1.noiseScale;
    out.noiseOffset = s1.noiseOffset;
}
#endif

int rb_dng_extract_stage1(const uint8_t* dng, size_t dngSize, RBDngStage1* out, char* error, size_t errorSize) {
    if (out) std::memset(out, 0, sizeof(*out));
#if RAWBOY_WITH_DNG_SDK
    if (!dng || dngSize == 0 || !out) {
        setError(error, errorSize, "invalid arguments");
        return -1;
    }
    try {
        rawboy::DngStage1 s1;
        std::string err;
        if (!rawboy::extractDngStage1(dng, dngSize, s1, err)) {
            setError(error, errorSize, err);
            return -1;
        }
        const size_t bytes = s1.pixels.size() * sizeof(uint16_t);
        auto* buf = static_cast<uint16_t*>(std::malloc(bytes));
        if (!buf) {
            setError(error, errorSize, "out of memory");
            return -1;
        }
        std::memcpy(buf, s1.pixels.data(), bytes);
        fillStage1(s1, *out);
        out->pixels = buf;
        return 0;
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
        return -1;
    }
#else
    (void)dng;
    (void)dngSize;
    (void)error;
    (void)errorSize;
    return 2;
#endif
}

int rb_dng_extract_stage1_into(const uint8_t* dng, size_t dngSize, RBDngStage1* out, uint16_t* (*place)(void* context, int width, int height),
                               void* context, char* error, size_t errorSize) {
    if (out) std::memset(out, 0, sizeof(*out));
#if RAWBOY_WITH_DNG_SDK
    if (!dng || dngSize == 0 || !out || !place) {
        setError(error, errorSize, "invalid arguments");
        return -1;
    }
    try {
        rawboy::DngStage1 s1;
        std::string err;
        const auto at = [&](int w, int h) { return place(context, w, h); };
        std::string compressed;
        if (!rawboy::extractDngStage1(dng, dngSize, s1, err, at) &&
            !rawboy::extractCompressedMosaic(dng, dngSize, s1, compressed, at)) {
            setError(error, errorSize, err);
            return -1;
        }
        fillStage1(s1, *out);
        return 0;
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
        return -1;
    }
#else
    (void)dng;
    (void)dngSize;
    (void)place;
    (void)context;
    (void)error;
    (void)errorSize;
    return 2;
#endif
}

void rb_dng_stage1_free(uint16_t* pixels) { std::free(pixels); }

int rb_dng_write_merged_cfa(const uint8_t* refDng, size_t refDngSize, const uint16_t* pixels, int width, int height,
                            const float* black4, float white, float extraBaselineEv, float effectiveFrames,
                            const uint8_t* previewJpeg, size_t previewSize, uint8_t** out, size_t* outSize,
                            char* error, size_t errorSize) {
    if (out) *out = nullptr;
    if (outSize) *outSize = 0;
#if RAWBOY_WITH_DNG_SDK
    if (!refDng || refDngSize == 0 || !pixels || width < 2 || height < 2 || !out || !outSize) {
        setError(error, errorSize, "invalid arguments");
        return -1;
    }
    try {
        std::vector<uint8_t> result;
        std::string err;
        if (!rawboy::writeMergedCfaDng(refDng, refDngSize, pixels, width, height, black4, white, extraBaselineEv,
                                       effectiveFrames, previewJpeg, previewSize, result, err)) {
            setError(error, errorSize, err);
            return -1;
        }
        auto* buf = static_cast<uint8_t*>(std::malloc(result.size()));
        if (!buf) {
            setError(error, errorSize, "out of memory");
            return -1;
        }
        std::memcpy(buf, result.data(), result.size());
        *out = buf;
        *outSize = result.size();
        return 0;
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
        return -1;
    }
#else
    (void)refDng;
    (void)refDngSize;
    (void)pixels;
    (void)width;
    (void)height;
    (void)black4;
    (void)white;
    (void)extraBaselineEv;
    (void)effectiveFrames;
    (void)previewJpeg;
    (void)previewSize;
    (void)error;
    (void)errorSize;
    return 2;
#endif
}

int rb_dng_write_linear_rgb(const uint16_t* pixels, int width, int height, float baselineExposure, int orientation,
                            const RBMetadata* metadata, const uint8_t* previewJpeg, size_t previewSize, uint8_t** out,
                            size_t* outSize, char* error, size_t errorSize) {
    if (out) *out = nullptr;
    if (outSize) *outSize = 0;
#if RAWBOY_WITH_DNG_SDK
    if (!pixels || width < 2 || height < 2 || !out || !outSize) {
        setError(error, errorSize, "invalid arguments");
        return -1;
    }
    try {
        rawboy::PhotoMetadata meta;
        const rawboy::PhotoMetadata* metaPtr = nullptr;
        if (metadata) {
            if (metadata->make) meta.make = metadata->make;
            if (metadata->model) meta.model = metadata->model;
            if (metadata->lensMake) meta.lensMake = metadata->lensMake;
            if (metadata->lensModel) meta.lensModel = metadata->lensModel;
            if (metadata->artist) meta.artist = metadata->artist;
            if (metadata->copyright) meta.copyright = metadata->copyright;
            if (metadata->dateTimeOriginal) meta.dateTimeOriginal = metadata->dateTimeOriginal;
            if (metadata->subSecTimeOriginal) meta.subSecTimeOriginal = metadata->subSecTimeOriginal;
            if (metadata->offsetTimeOriginal) meta.offsetTimeOriginal = metadata->offsetTimeOriginal;
            meta.exposureTime = metadata->exposureTime;
            meta.fNumber = metadata->fNumber;
            meta.exposureBias = metadata->exposureBias;
            meta.focalLength = metadata->focalLength;
            meta.focalLength35mm = metadata->focalLength35mm;
            meta.iso = metadata->iso;
            meta.hasGps = metadata->hasGps;
            std::memcpy(meta.gpsLatitude, metadata->gpsLatitude, sizeof(meta.gpsLatitude));
            std::memcpy(meta.gpsLongitude, metadata->gpsLongitude, sizeof(meta.gpsLongitude));
            meta.gpsLatitudeRef = metadata->gpsLatitudeRef;
            meta.gpsLongitudeRef = metadata->gpsLongitudeRef;
            meta.gpsAltitude = metadata->gpsAltitude;
            meta.gpsBelowSeaLevel = metadata->gpsBelowSeaLevel;
            std::memcpy(meta.gpsTimeStamp, metadata->gpsTimeStamp, sizeof(meta.gpsTimeStamp));
            if (metadata->gpsDateStamp) meta.gpsDateStamp = metadata->gpsDateStamp;
            metaPtr = &meta;
        }
        std::vector<uint8_t> result;
        std::string err;
        if (!rawboy::writeLinearRgbDng(pixels, width, height, baselineExposure, orientation, metaPtr, previewJpeg,
                                       previewSize, result, err)) {
            setError(error, errorSize, err);
            return -1;
        }
        auto* buf = static_cast<uint8_t*>(std::malloc(result.size()));
        if (!buf) {
            setError(error, errorSize, "out of memory");
            return -1;
        }
        std::memcpy(buf, result.data(), result.size());
        *out = buf;
        *outSize = result.size();
        return 0;
    } catch (const std::exception& e) {
        setError(error, errorSize, e.what());
        return -1;
    }
#else
    (void)pixels;
    (void)width;
    (void)height;
    (void)baselineExposure;
    (void)orientation;
    (void)metadata;
    (void)previewJpeg;
    (void)previewSize;
    (void)error;
    (void)errorSize;
    return 2;
#endif
}

RBBurstMerger* rb_burst_create(int width, int height, const float* black, float white, float noiseScale,
                               float noiseOffset, bool levelsKnown, bool extendHighlights) {
    if (width < 2 || height < 2 || !black) return nullptr;
    try {
        return new RBBurstMerger(width, height, black, white, noiseScale, noiseOffset, levelsKnown, extendHighlights);
    } catch (...) {
        return nullptr;
    }
}

int rb_burst_add_frame(RBBurstMerger* merger, const uint8_t* data, int rowStride, double gain) {
    if (!merger || !data || rowStride < merger->width * 2) return -1;
    try {
        return merger->merger.addFrame(data, rowStride, gain);
    } catch (...) {
        return -1;
    }
}

void rb_burst_set_gain(RBBurstMerger* merger, int frame, double gain) {
    if (!merger) return;
    merger->merger.setGain(frame, gain);
}

void rb_burst_set_levels(RBBurstMerger* merger, const float* black, float noiseScale, float noiseOffset) {
    if (!merger) return;
    merger->merger.setLevels(black, noiseScale, noiseOffset);
}

void rb_burst_set_color(RBBurstMerger* merger, const int* cfa, const float* neutral) {
    if (!merger) return;
    merger->merger.setColor(cfa, neutral);
}

void rb_burst_detect_clip(RBBurstMerger* merger) {
    if (!merger) return;
    merger->merger.detectClip();
}

const uint16_t* rb_burst_finish(RBBurstMerger* merger) {
    if (!merger) return nullptr;
    try {
        return merger->merger.finish();
    } catch (...) {
        return nullptr;
    }
}

void rb_burst_output_levels(const RBBurstMerger* merger, float* out) {
    if (!out) return;
    std::fill(out, out + 6, 0.0f);
    if (!merger) return;
    const auto levels = merger->merger.outputLevels();
    out[0] = levels.black[0];
    out[1] = levels.black[1];
    out[2] = levels.black[2];
    out[3] = levels.black[3];
    out[4] = levels.white;
    out[5] = levels.extraBaselineEv;
}

float rb_burst_recovered_ev(const RBBurstMerger* merger) { return merger ? merger->merger.outputLevels().recoveredEv : 0.0f; }

size_t rb_burst_frame_weights(const RBBurstMerger* merger, float* out, size_t cap) {
    if (!merger) return 0;
    const std::vector<float> weights = merger->merger.frameWeights();
    if (out && cap > 0 && !weights.empty()) {
        std::copy_n(weights.data(), std::min(weights.size(), cap), out);
    }
    return weights.size();
}

int rb_burst_frames(const RBBurstMerger* merger) { return merger ? merger->merger.frames() : 0; }

int rb_burst_max_queued(const RBBurstMerger* merger) { return merger ? merger->merger.maxQueued() : 0; }

void rb_burst_destroy(RBBurstMerger* merger) { delete merger; }

RBLongExposure* rb_long_exposure_create(int width, int height, bool lighten) {
    if (width < 2 || height < 2) return nullptr;
    try {
        return new RBLongExposure(width, height, lighten);
    } catch (...) {
        return nullptr;
    }
}

RBLongExposure* rb_long_exposure_create_ex(int width, int height, int mode, const float* black4, float white,
                                           float noiseScale, float noiseOffset, bool alignMicroShake,
                                           bool extendHighlights, float sigmaK) {
    if (width < 2 || height < 2 || mode < 0 || mode > 3) return nullptr;
    try {
        return new RBLongExposure(width, height, static_cast<rawboy::LongExposureMode>(mode), black4, white,
                                  noiseScale, noiseOffset, alignMicroShake, extendHighlights, sigmaK);
    } catch (...) {
        return nullptr;
    }
}

int rb_long_exposure_add_frame(RBLongExposure* stacker, const uint8_t* data, int rowStride) {
    if (!stacker || !data || rowStride < stacker->width * 2) return -1;
    try {
        return stacker->stacker.addFrame(data, rowStride);
    } catch (...) {
        return -1;
    }
}

int rb_long_exposure_add_highlight_frame(RBLongExposure* stacker, const uint8_t* data, int rowStride, float relGain) {
    if (!stacker || !data || rowStride < stacker->width * 2) return -1;
    try {
        return stacker->stacker.addHighlightFrame(data, rowStride, relGain);
    } catch (...) {
        return -1;
    }
}

void rb_long_exposure_detect_clip(RBLongExposure* stacker) {
    if (!stacker) return;
    stacker->stacker.detectClip();
}

const uint16_t* rb_long_exposure_finish(RBLongExposure* stacker) {
    if (!stacker) return nullptr;
    try {
        return stacker->stacker.finish();
    } catch (...) {
        return nullptr;
    }
}

const uint16_t* rb_long_exposure_finish_max(RBLongExposure* stacker) {
    if (!stacker) return nullptr;
    try {
        return stacker->stacker.finishMax();
    } catch (...) {
        return nullptr;
    }
}

const uint16_t* rb_long_exposure_finish_diff(RBLongExposure* stacker) {
    if (!stacker) return nullptr;
    try {
        return stacker->stacker.finishDiff();
    } catch (...) {
        return nullptr;
    }
}

void rb_long_exposure_output_levels(const RBLongExposure* stacker, float* out) {
    if (!out) return;
    std::fill(out, out + 6, 0.0f);
    if (!stacker) return;
    const auto levels = stacker->stacker.outputLevels();
    out[0] = levels.black[0];
    out[1] = levels.black[1];
    out[2] = levels.black[2];
    out[3] = levels.black[3];
    out[4] = levels.white;
    out[5] = levels.extraBaselineEv;
}

int rb_long_exposure_frames(const RBLongExposure* stacker) { return stacker ? stacker->stacker.frames() : 0; }

int rb_long_exposure_highlight_frames(const RBLongExposure* stacker) {
    return stacker ? stacker->stacker.highlightFrames() : 0;
}

void rb_long_exposure_destroy(RBLongExposure* stacker) { delete stacker; }

}  // extern "C"
