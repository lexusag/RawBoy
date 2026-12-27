#include "rawboy.h"
#include "blemish.h"
#include "burst_merge.h"
#include "long_exposure.h"

#include <android/bitmap.h>
#include <jni.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <memory>
#include <thread>

using rawboy::DecodedImage;

namespace {

void throwJava(JNIEnv* env, const char* cls, const std::string& msg) {
    jclass c = env->FindClass(cls);
    if (c) env->ThrowNew(c, msg.c_str());
}

DecodedImage* fromHandle(jlong handle) { return reinterpret_cast<DecodedImage*>(handle); }

bool readAll(int fd, std::vector<uint8_t>& data, std::string& error) {
    const int own = dup(fd);
    if (own < 0) {
        error = "cannot duplicate file descriptor";
        return false;
    }
    lseek(own, 0, SEEK_SET);  // may fail on pipes; that's fine
    struct stat st{};
    if (fstat(own, &st) == 0 && st.st_size > 0) data.reserve(static_cast<size_t>(st.st_size));

    uint8_t chunk[1 << 16];
    for (;;) {
        const ssize_t n = read(own, chunk, sizeof chunk);
        if (n == 0) break;
        if (n < 0) {
            close(own);
            error = "read failed";
            return false;
        }
        data.insert(data.end(), chunk, chunk + n);
    }
    close(own);
    if (data.empty()) {
        error = "file is empty";
        return false;
    }
    return true;
}

}  // namespace

extern "C" {

JNIEXPORT jlong JNICALL Java_app_rawboy_raw_RawNative_open(JNIEnv* env, jclass, jint fd, jfloat extraBlack,
                                                           jboolean exactBlack, jfloat pedestal, jfloatArray blackOffset,
                                                           jboolean clipPlateau, jboolean draft) {
    try {
        std::vector<uint8_t> data;
        std::string error;
        if (!readAll(fd, data, error)) {
            throwJava(env, "java/io/IOException", error);
            return 0;
        }

        rawboy::BlackFix black;
        black.exact = exactBlack;
        black.pedestal = pedestal;
        black.clipPlateau = clipPlateau == JNI_TRUE;
        if (blackOffset && env->GetArrayLength(blackOffset) >= 3)
            env->GetFloatArrayRegion(blackOffset, 0, 3, black.offset);
        auto image = std::make_unique<DecodedImage>();
        if (!rawboy::decodeAny(data.data(), data.size(), *image, error, extraBlack, draft == JNI_TRUE, black)) {
            throwJava(env, "java/io/IOException", "Cannot decode file: " + error);
            return 0;
        }
        return reinterpret_cast<jlong>(image.release());
    } catch (const std::bad_alloc&) {
        throwJava(env, "java/lang/OutOfMemoryError", "Not enough memory to decode this file");
    } catch (const std::exception& e) {
        throwJava(env, "java/io/IOException", e.what());
    }
    return 0;
}

/**
 * A HEIC or PNG decoded by Android's ImageDecoder: [bitmap] RGBA_F16 in linear extended sRGB, already upright; [fd]
 * the file, read again for its EXIF.
 */
JNIEXPORT jlong JNICALL Java_app_rawboy_raw_RawNative_openBitmap(JNIEnv* env, jclass, jobject bitmap, jint fd) {
    try {
        std::vector<uint8_t> file;
        std::string error;
        if (fd >= 0 && !readAll(fd, file, error)) file.clear();  // EXIF is optional
        AndroidBitmapInfo info{};
        if (AndroidBitmap_getInfo(env, bitmap, &info) != ANDROID_BITMAP_RESULT_SUCCESS ||
            info.format != ANDROID_BITMAP_FORMAT_RGBA_F16) {
            throwJava(env, "java/io/IOException", "Cannot decode file: unexpected bitmap format");
            return 0;
        }
        void* pixels = nullptr;
        if (AndroidBitmap_lockPixels(env, bitmap, &pixels) != ANDROID_BITMAP_RESULT_SUCCESS) {
            throwJava(env, "java/io/IOException", "Cannot decode file: bitmap not readable");
            return 0;
        }
        auto image = std::make_unique<DecodedImage>();
        const bool ok = rawboy::decodeDisplayPixels(pixels, rawboy::DisplayPixels::LinearHalf, static_cast<int>(info.width),
                                                    static_cast<int>(info.height), info.stride, 1,
                                                    file.empty() ? nullptr : file.data(), file.size(), *image, error);
        AndroidBitmap_unlockPixels(env, bitmap);
        if (!ok) {
            throwJava(env, "java/io/IOException", "Cannot decode file: " + error);
            return 0;
        }
        return reinterpret_cast<jlong>(image.release());
    } catch (const std::bad_alloc&) {
        throwJava(env, "java/lang/OutOfMemoryError", "Not enough memory to decode this file");
    } catch (const std::exception& e) {
        throwJava(env, "java/io/IOException", e.what());
    }
    return 0;
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_raw_RawNative_displayReferred(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->displayReferred ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_RawNative_close(JNIEnv*, jclass, jlong handle) {
    delete fromHandle(handle);
}

JNIEXPORT jint JNICALL Java_app_rawboy_raw_RawNative_width(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->width;
}

JNIEXPORT jint JNICALL Java_app_rawboy_raw_RawNative_height(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->height;
}

/** The photo's own size where [handle] is a draft (DecodedImage::fullWidth), else the pixels'. */
JNIEXPORT jint JNICALL Java_app_rawboy_raw_RawNative_fullWidth(JNIEnv*, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    return img->fullWidth ? img->fullWidth : img->width;
}

JNIEXPORT jint JNICALL Java_app_rawboy_raw_RawNative_fullHeight(JNIEnv*, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    return img->fullHeight ? img->fullHeight : img->height;
}

JNIEXPORT jdoubleArray JNICALL Java_app_rawboy_raw_RawNative_asShotWhite(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    const jdouble xy[2] = {img->whiteX, img->whiteY};
    jdoubleArray result = env->NewDoubleArray(2);
    env->SetDoubleArrayRegion(result, 0, 2, xy);
    return result;
}

JNIEXPORT jfloat JNICALL Java_app_rawboy_raw_RawNative_iso(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->iso;
}

JNIEXPORT jfloat JNICALL Java_app_rawboy_raw_RawNative_baselineExposure(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->baselineExposure;
}

JNIEXPORT jfloat JNICALL Java_app_rawboy_raw_RawNative_clipLevel(JNIEnv*, jclass, jlong handle) {
    return fromHandle(handle)->clipLevel;
}

JNIEXPORT jstring JNICALL Java_app_rawboy_raw_RawNative_make(JNIEnv* env, jclass, jlong handle) {
    return env->NewStringUTF(fromHandle(handle)->metadata.make.c_str());
}

// Exposure essentials for the editor's info line: exposure time (s), f-number, focal length (mm), 35 mm equivalent
// focal length, ISO. NaN (or 0 for ISO) when unknown.
JNIEXPORT jdoubleArray JNICALL Java_app_rawboy_raw_RawNative_shotInfo(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    const rawboy::PhotoMetadata& m = img->metadata;
    const jdouble values[5] = {m.exposureTime, m.fNumber, m.focalLength, m.focalLength35mm, img->iso};
    jdoubleArray result = env->NewDoubleArray(5);
    env->SetDoubleArrayRegion(result, 0, 5, values);
    return result;
}

JNIEXPORT jstring JNICALL Java_app_rawboy_raw_RawNative_camera(JNIEnv* env, jclass, jlong handle) {
    return env->NewStringUTF(fromHandle(handle)->camera.c_str());
}

JNIEXPORT jstring JNICALL Java_app_rawboy_raw_RawNative_describe(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    const std::string text = img->camera + " · " + std::to_string(img->width) + "×" +
                             std::to_string(img->height) + " · " + img->decoder;
    return env->NewStringUTF(text.c_str());
}

// Finds blemish candidates on skin. [mask]: direct FloatBuffer of maskW*maskH skin
// probabilities. Returns (x, y, radius, score) per spot, most obvious first.
JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_RawNative_detectBlemishes(JNIEnv* env, jclass, jlong handle,
                                                                             jobject mask, jint maskW, jint maskH,
                                                                             jfloat faceDiameter) {
    const DecodedImage* img = fromHandle(handle);
    const auto* data = static_cast<const float*>(env->GetDirectBufferAddress(mask));
    if (!data || env->GetDirectBufferCapacity(mask) < static_cast<jlong>(maskW) * maskH) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid skin mask");
        return nullptr;
    }
    const auto spots = rawboy::detectBlemishes(*img, {data, maskW, maskH}, faceDiameter);
    std::vector<float> flat;
    flat.reserve(spots.size() * 4);
    for (const auto& s : spots) flat.insert(flat.end(), {s.x, s.y, s.radius, s.score});
    jfloatArray result = env->NewFloatArray(static_cast<jsize>(flat.size()));
    if (!flat.empty()) env->SetFloatArrayRegion(result, 0, static_cast<jsize>(flat.size()), flat.data());
    return result;
}

// Incremental unified polyline healing/cloning. Writes [x, y, width, height] into dirtyOut (length >= 4)
// and returns flat (srcX, srcY) pixel coordinates per stroke.
JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_RawNative_syncHeal(JNIEnv* env, jclass, jlong handle,
                                                                      jfloatArray spots, jfloatArray packedStrokes,
                                                                      jobject mask, jint maskW, jint maskH,
                                                                      jintArray dirtyOut) {
    DecodedImage* img = fromHandle(handle);
    jint dirty[4] = {0, 0, 0, 0};
    try {
        std::vector<rawboy::Blemish> blemishes;
        if (spots) {
            const jsize n = env->GetArrayLength(spots);
            std::vector<float> v(static_cast<size_t>(n));
            if (n > 0) env->GetFloatArrayRegion(spots, 0, n, v.data());
            blemishes.reserve(static_cast<size_t>(n) / 4);
            for (jsize i = 0; i + 3 < n; i += 4) {
                blemishes.push_back({v[i], v[i + 1], v[i + 2], v[i + 3]});
            }
        }
        std::vector<float> packed;
        if (packedStrokes) {
            const jsize n = env->GetArrayLength(packedStrokes);
            packed.resize(static_cast<size_t>(n));
            if (n > 0) env->GetFloatArrayRegion(packedStrokes, 0, n, packed.data());
        }
        const auto strokes = rawboy::unpackPolyStrokes(packed.data(), packed.size());
        rawboy::SkinMaskView skinView;
        if (mask && maskW >= 2 && maskH >= 2) {
            const auto* data = static_cast<const float*>(env->GetDirectBufferAddress(mask));
            if (data && env->GetDirectBufferCapacity(mask) >= static_cast<jlong>(maskW) * maskH) {
                skinView = {data, maskW, maskH};
            }
        }
        const auto res = rawboy::syncHealing(*img, blemishes, strokes, skinView);
        dirty[0] = res.dirty.x;
        dirty[1] = res.dirty.y;
        dirty[2] = res.dirty.width;
        dirty[3] = res.dirty.height;
        if (dirtyOut && env->GetArrayLength(dirtyOut) >= 4) {
            env->SetIntArrayRegion(dirtyOut, 0, 4, dirty);
        }
        jfloatArray out = env->NewFloatArray(static_cast<jsize>(res.resolvedSources.size()));
        if (!res.resolvedSources.empty()) {
            env->SetFloatArrayRegion(out, 0, static_cast<jsize>(res.resolvedSources.size()), res.resolvedSources.data());
        }
        return out;
    } catch (const std::exception&) {
        if (dirtyOut && env->GetArrayLength(dirtyOut) >= 4) env->SetIntArrayRegion(dirtyOut, 0, 4, dirty);
        return env->NewFloatArray(0);
    }
}

// Lens data for the GPU, as doubles:
// [0] orientation, [1] sensorW, [2] sensorH,
// [3] hasWarp, [4] warpPlanes, [5..22] 3x(kr0..kr3, kt0, kt1), [23] cx, [24] cy,
// [25] hasVignette, [26..30] k0..k4, [31] cx, [32] cy,
// [33] hasShading, [34] pointsV, [35] pointsH, [36] originV, [37] originH, [38] spacingV, [39] spacingH,
// [40] gain maps applied at decode (count)
JNIEXPORT jdoubleArray JNICALL Java_app_rawboy_raw_RawNative_lensInfo(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage* img = fromHandle(handle);
    const rawboy::LensOpcodes& l = img->lens;
    jdouble v[41] = {};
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
    jdoubleArray result = env->NewDoubleArray(41);
    env->SetDoubleArrayRegion(result, 0, 41, v);
    return result;
}

JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_RawNative_lensShading(JNIEnv* env, jclass, jlong handle) {
    const rawboy::ShadingGrid& s = fromHandle(handle)->shading;
    jfloatArray result = env->NewFloatArray(static_cast<jsize>(s.gains.size()));
    if (!s.gains.empty()) env->SetFloatArrayRegion(result, 0, static_cast<jsize>(s.gains.size()), s.gains.data());
    return result;
}

JNIEXPORT jstring JNICALL Java_app_rawboy_raw_RawNative_lensName(JNIEnv* env, jclass, jlong handle) {
    return env->NewStringUTF(fromHandle(handle)->lensName.c_str());
}

// [0] width, [1] height, [2] hardware (0/1), [3] subjectDetected (0/1), [4] focusDepth (0..65535); empty if none.
JNIEXPORT jintArray JNICALL Java_app_rawboy_raw_RawNative_depthInfo(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage::DepthData& d = fromHandle(handle)->depth;
    if (d.empty()) return env->NewIntArray(0);
    const jint focusU16 = std::clamp(static_cast<int>(std::lround(d.focusDepth * 65535.0f)), 0, 65535);
    const jint v[5] = {d.width, d.height, d.hardware ? 1 : 0, d.subjectDetected ? 1 : 0, focusU16};
    jintArray result = env->NewIntArray(5);
    env->SetIntArrayRegion(result, 0, 5, v);
    return result;
}

JNIEXPORT jbyteArray JNICALL Java_app_rawboy_raw_RawNative_depthData(JNIEnv* env, jclass, jlong handle) {
    const DecodedImage::DepthData& d = fromHandle(handle)->depth;
    jbyteArray result = env->NewByteArray(static_cast<jsize>(d.data.size()));
    if (!d.data.empty()) {
        env->SetByteArrayRegion(result, 0, static_cast<jsize>(d.data.size()),
                                reinterpret_cast<const jbyte*>(d.data.data()));
    }
    return result;
}

// Area-average downscale into a direct buffer of dstW*dstH RGB half floats.
// With boostHighlights, each full-resolution pixel near/above clipping is scaled up
// first (pre-clip highlight reconstruction), so small light sources keep
// their energy in the bloom source images. Must match bloomBoost() in Shaders.kt.
JNIEXPORT void JNICALL Java_app_rawboy_raw_RawNative_downsample(JNIEnv* env, jclass, jlong handle, jint dstW,
                                                                 jint dstH, jobject buffer, jboolean boostHighlights) {
    const DecodedImage* img = fromHandle(handle);
    auto* dst = static_cast<uint16_t*>(env->GetDirectBufferAddress(buffer));
    if (!dst || env->GetDirectBufferCapacity(buffer) < static_cast<jlong>(dstW) * dstH * 6) {
        throwJava(env, "java/lang/IllegalArgumentException", "preview buffer too small");
        return;
    }
    rawboy::downsample(*img, dstW, dstH, dst, boostHighlights);
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_RawNative_downsampleRegion(JNIEnv* env, jclass, jlong handle, jint dstW,
                                                                       jint dstH, jint ox, jint oy, jint ow, jint oh,
                                                                       jobject buffer, jboolean boostHighlights) {
    const DecodedImage* img = fromHandle(handle);
    auto* dst = static_cast<uint16_t*>(env->GetDirectBufferAddress(buffer));
    if (!dst || dstW <= 0 || dstH <= 0 || ow <= 0 || oh <= 0 || ox < 0 || oy < 0 || ox + ow > dstW ||
        oy + oh > dstH || env->GetDirectBufferCapacity(buffer) < static_cast<jlong>(ow) * oh * 6) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid downsample region");
        return;
    }
    rawboy::downsampleRegion(*img, dstW, dstH, ox, oy, ow, oh, dst, boostHighlights);
}

// Single-pass build of the 512 px base, 512 px boosted halo, and 64 px boosted tail copies.
JNIEXPORT void JNICALL Java_app_rawboy_raw_RawNative_downsampleCopies(JNIEnv* env, jclass, jlong handle, jint baseW,
                                                                       jint baseH, jobject baseBuf, jobject haloBuf,
                                                                       jint tailW, jint tailH, jobject tailBuf) {
    const DecodedImage* img = fromHandle(handle);
    auto* baseDst = static_cast<uint16_t*>(env->GetDirectBufferAddress(baseBuf));
    auto* haloDst = static_cast<uint16_t*>(env->GetDirectBufferAddress(haloBuf));
    auto* tailDst = static_cast<uint16_t*>(env->GetDirectBufferAddress(tailBuf));
    const jlong baseBytes = static_cast<jlong>(baseW) * baseH * 6;
    const jlong tailBytes = static_cast<jlong>(tailW) * tailH * 6;
    if (!baseDst || !haloDst || !tailDst || env->GetDirectBufferCapacity(baseBuf) < baseBytes ||
        env->GetDirectBufferCapacity(haloBuf) < baseBytes || env->GetDirectBufferCapacity(tailBuf) < tailBytes) {
        throwJava(env, "java/lang/IllegalArgumentException", "copy buffer too small");
        return;
    }
    rawboy::downsampleCopies(*img, baseW, baseH, baseDst, haloDst, tailW, tailH, tailDst);
}

// Copies a full-resolution tile (RGB half floats, tightly packed) into a direct buffer.
JNIEXPORT void JNICALL Java_app_rawboy_raw_RawNative_copyTile(JNIEnv* env, jclass, jlong handle, jint x, jint y,
                                                               jint w, jint h, jobject buffer) {
    const DecodedImage* img = fromHandle(handle);
    auto* dst = static_cast<uint16_t*>(env->GetDirectBufferAddress(buffer));
    if (!dst || env->GetDirectBufferCapacity(buffer) < static_cast<jlong>(w) * h * 6 || x < 0 || y < 0 ||
        x + w > img->width || y + h > img->height) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid tile");
        return;
    }
    rawboy::copyTile(*img, x, y, w, h, dst);
}

// [luma, chroma] noise std in the denoise domain (rawboy::estimateNoise); zeros if not measured.
JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_RawNative_noiseLevel(JNIEnv* env, jclass, jlong handle) {
    const rawboy::NoiseLevel n = rawboy::estimateNoise(*fromHandle(handle));
    const jfloat v[2] = {n.luma, n.chroma};
    jfloatArray result = env->NewFloatArray(2);
    env->SetFloatArrayRegion(result, 0, 2, v);
    return result;
}

// ---- Burst merge (RawBoy Camera; BurstNative.kt) ----

namespace {
rawboy::BurstMerger* burstOf(jlong handle) { return reinterpret_cast<rawboy::BurstMerger*>(handle); }
}  // namespace

// A merger whose frames wait for setLevels (the reference's own levels) before they merge.
JNIEXPORT jlong JNICALL Java_app_rawboy_raw_BurstNative_create(JNIEnv* env, jclass, jint width, jint height,
                                                              jfloatArray black, jfloat white,
                                                              jboolean extendHighlights) {
    if (width < 2 || height < 2 || env->GetArrayLength(black) != 4) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid burst geometry");
        return 0;
    }
    float b[4];
    env->GetFloatArrayRegion(black, 0, 4, b);
    return reinterpret_cast<jlong>(
        new rawboy::BurstMerger(width, height, b, white, 0.0f, 0.0f, false, extendHighlights == JNI_TRUE));
}

// Copies one RAW_SENSOR plane (direct buffer, rowStride bytes per row); returns its index (0 = the reference).
JNIEXPORT jint JNICALL Java_app_rawboy_raw_BurstNative_addFrame(JNIEnv* env, jclass, jlong handle, jobject plane,
                                                               jint width, jint height, jint rowStride) {
    const auto* data = static_cast<const uint8_t*>(env->GetDirectBufferAddress(plane));
    if (!data || rowStride < width * 2 ||
        env->GetDirectBufferCapacity(plane) < static_cast<jlong>(rowStride) * (height - 1) + width * 2) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid raw plane");
        return -1;
    }
    return burstOf(handle)->addFrame(data, rowStride, 0.0);
}

// A frame's exposure (time x ISO), once its capture result is in.
JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_setGain(JNIEnv*, jclass, jlong handle, jint frame,
                                                              jdouble gain) {
    burstOf(handle)->setGain(frame, gain);
}

// The reference's black levels per 2x2 CFA position (null: keep create's) and noise model (0, 0 = estimate).
JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_setLevels(JNIEnv* env, jclass, jlong handle, jfloatArray black,
                                                                jfloat noiseScale, jfloat noiseOffset) {
    float b[4];
    const bool hasBlack = black && env->GetArrayLength(black) == 4;
    if (hasBlack) env->GetFloatArrayRegion(black, 0, 4, b);
    burstOf(handle)->setLevels(hasBlack ? b : nullptr, noiseScale, noiseOffset);
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_setColor(JNIEnv* env, jclass, jlong handle, jintArray cfa,
                                                               jfloatArray neutral) {
    int c[4];
    float n[3];
    const bool hasCfa = cfa && env->GetArrayLength(cfa) == 4;
    const bool hasNeutral = neutral && env->GetArrayLength(neutral) == 3;
    if (hasCfa) env->GetIntArrayRegion(cfa, 0, 4, c);
    if (hasNeutral) env->GetFloatArrayRegion(neutral, 0, 3, n);
    burstOf(handle)->setColor(hasCfa ? c : nullptr, hasNeutral ? n : nullptr);
}

// Merges what is still waiting; returns a direct buffer over the merged 16-bit samples, valid until destroy.
JNIEXPORT jobject JNICALL Java_app_rawboy_raw_BurstNative_finish(JNIEnv* env, jclass, jlong handle, jint width,
                                                                jint height) {
    const uint16_t* merged = burstOf(handle)->finish();
    if (!merged) {
        throwJava(env, "java/lang/IllegalStateException", "no frames");
        return nullptr;
    }
    return env->NewDirectByteBuffer(const_cast<uint16_t*>(merged), static_cast<jlong>(width) * height * 2);
}

// Output levels of the finished buffer: [black0, black1, black2, black3, white, extraBaselineEv].
JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_BurstNative_outputLevels(JNIEnv* env, jclass, jlong handle) {
    const auto levels = burstOf(handle)->outputLevels();
    const float out[6] = {levels.black[0], levels.black[1], levels.black[2],
                          levels.black[3], levels.white,    levels.extraBaselineEv};
    jfloatArray result = env->NewFloatArray(6);
    env->SetFloatArrayRegion(result, 0, 6, out);
    return result;
}

// Mean tile weight of each merged frame after the reference (0 = rejected everywhere, 1 = fully used).
JNIEXPORT jfloatArray JNICALL Java_app_rawboy_raw_BurstNative_frameWeights(JNIEnv* env, jclass, jlong handle) {
    const std::vector<float> w = burstOf(handle)->frameWeights();
    jfloatArray result = env->NewFloatArray(static_cast<jsize>(w.size()));
    env->SetFloatArrayRegion(result, 0, static_cast<jsize>(w.size()), w.data());
    return result;
}

// Most frames that waited at once (copied, not yet merged).
JNIEXPORT jint JNICALL Java_app_rawboy_raw_BurstNative_maxQueued(JNIEnv*, jclass, jlong handle) {
    return burstOf(handle)->maxQueued();
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_destroy(JNIEnv*, jclass, jlong handle) {
    delete burstOf(handle);
}

// ---- Continuous RAW ring buffer (RawBoy Camera; BurstNative.kt) ----

namespace {
rawboy::RawRingBuffer* ringOf(jlong handle) { return reinterpret_cast<rawboy::RawRingBuffer*>(handle); }
}  // namespace

JNIEXPORT jlong JNICALL Java_app_rawboy_raw_BurstNative_ringCreate(JNIEnv* env, jclass, jint capacity, jint width,
                                                                   jint height) {
    if (capacity < 1 || width < 2 || height < 2) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid ring geometry");
        return 0;
    }
    return reinterpret_cast<jlong>(new rawboy::RawRingBuffer(capacity, width, height));
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_raw_BurstNative_ringPush(JNIEnv* env, jclass, jlong handle, jobject plane,
                                                                    jint width, jint height, jint rowStride,
                                                                    jlong timestampNs) {
    auto* ring = ringOf(handle);
    if (!ring || width != ring->width() || height != ring->height()) return JNI_FALSE;
    const auto* data = static_cast<const uint8_t*>(env->GetDirectBufferAddress(plane));
    if (!data || rowStride < width * 2 ||
        env->GetDirectBufferCapacity(plane) < static_cast<jlong>(rowStride) * (height - 1) + width * 2) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid raw plane");
        return JNI_FALSE;
    }
    return ring->push(data, rowStride, static_cast<int64_t>(timestampNs)) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jlongArray JNICALL Java_app_rawboy_raw_BurstNative_ringTimestamps(JNIEnv* env, jclass, jlong handle) {
    auto* ring = ringOf(handle);
    if (!ring) return env->NewLongArray(0);
    const std::vector<int64_t> ts = ring->timestamps();
    jlongArray out = env->NewLongArray(static_cast<jsize>(ts.size()));
    if (!ts.empty()) {
        std::vector<jlong> tmp(ts.begin(), ts.end());
        env->SetLongArrayRegion(out, 0, static_cast<jsize>(tmp.size()), tmp.data());
    }
    return out;
}

JNIEXPORT jlongArray JNICALL Java_app_rawboy_raw_BurstNative_ringDrainTo(JNIEnv* env, jclass, jlong ringHandle,
                                                                         jlong mergerHandle,
                                                                         jlongArray orderedTimestamps) {
    auto* ring = ringOf(ringHandle);
    auto* merger = burstOf(mergerHandle);
    if (!ring || !merger || !orderedTimestamps) return env->NewLongArray(0);
    const jsize n = env->GetArrayLength(orderedTimestamps);
    std::vector<int64_t> req(static_cast<size_t>(n));
    if (n > 0) {
        std::vector<jlong> tmp(static_cast<size_t>(n));
        env->GetLongArrayRegion(orderedTimestamps, 0, n, tmp.data());
        for (jsize i = 0; i < n; ++i) req[static_cast<size_t>(i)] = static_cast<int64_t>(tmp[static_cast<size_t>(i)]);
    }
    const std::vector<int64_t> moved = ring->drainTo(*merger, req);
    jlongArray out = env->NewLongArray(static_cast<jsize>(moved.size()));
    if (!moved.empty()) {
        std::vector<jlong> tmp(moved.begin(), moved.end());
        env->SetLongArrayRegion(out, 0, static_cast<jsize>(tmp.size()), tmp.data());
    }
    return out;
}

JNIEXPORT jlong JNICALL Java_app_rawboy_raw_BurstNative_ringCopyFrame(JNIEnv* env, jclass, jlong handle,
                                                                      jlong timestampNs, jobject dest) {
    auto* ring = ringOf(handle);
    if (!ring || !dest) return 0;
    auto* dst = static_cast<uint8_t*>(env->GetDirectBufferAddress(dest));
    const jlong cap = env->GetDirectBufferCapacity(dest);
    if (!dst || cap <= 0) return 0;
    return static_cast<jlong>(ring->copyFrame(static_cast<int64_t>(timestampNs), dst, static_cast<size_t>(cap)));
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_ringClear(JNIEnv*, jclass, jlong handle) {
    if (auto* ring = ringOf(handle)) ring->clear();
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_ringDestroy(JNIEnv*, jclass, jlong handle) {
    delete ringOf(handle);
}

JNIEXPORT jobject JNICALL Java_app_rawboy_raw_BurstNative_ringPin(JNIEnv* env, jclass, jlong handle, jlong timestampNs,
                                                                  jlongArray pinnedTs) {
    auto* ring = ringOf(handle);
    if (!ring) return nullptr;
    int64_t ts = 0;
    const uint16_t* data = ring->pin(static_cast<int64_t>(timestampNs), &ts);
    if (!data) return nullptr;
    if (pinnedTs && env->GetArrayLength(pinnedTs) > 0) {
        const jlong value = static_cast<jlong>(ts);
        env->SetLongArrayRegion(pinnedTs, 0, 1, &value);
    }
    const jlong bytes = static_cast<jlong>(ring->width()) * ring->height() * static_cast<jlong>(sizeof(uint16_t));
    jobject buffer = env->NewDirectByteBuffer(const_cast<uint16_t*>(data), bytes);
    if (!buffer) ring->unpin();
    return buffer;
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_BurstNative_ringUnpin(JNIEnv*, jclass, jlong handle) {
    if (auto* ring = ringOf(handle)) ring->unpin();
}

}  // extern "C"

// ---- Long exposure stack (RawBoy Camera; LongExposureNative.kt) ----

extern "C" {

namespace {
rawboy::LongExposure* longOf(jlong handle) { return reinterpret_cast<rawboy::LongExposure*>(handle); }
}  // namespace

JNIEXPORT jlong JNICALL Java_app_rawboy_raw_LongExposureNative_create(JNIEnv* env, jclass, jint width, jint height,
                                                                     jboolean lighten) {
    if (width < 2 || height < 2) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid long exposure geometry");
        return 0;
    }
    try {
        return reinterpret_cast<jlong>(new rawboy::LongExposure(width, height, lighten));
    } catch (const std::bad_alloc&) {
        throwJava(env, "java/lang/OutOfMemoryError", "Not enough memory for the long exposure");
    }
    return 0;
}

// The extended stack: mode = rawboy::LongExposureMode (0 Average, 1 Lighten, 2 SigmaClip, 3 Triple), black4 = the
// 2x2 black levels in sensor order ((y & 1) * 2 + (x & 1)) or null, white = the white level; align lines each frame up
// on the first (alignMicroShake). No noise model: SigmaClip falls back to each pixel's own spread.
JNIEXPORT jlong JNICALL Java_app_rawboy_raw_LongExposureNative_createStack(JNIEnv* env, jclass, jint width, jint height,
                                                                          jint mode, jfloatArray black4, jfloat white,
                                                                          jboolean align) {
    if (width < 2 || height < 2 || mode < 0 || mode > 3) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid long exposure geometry or mode");
        return 0;
    }
    float black[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    const bool hasBlack = black4 && env->GetArrayLength(black4) >= 4;
    if (hasBlack) env->GetFloatArrayRegion(black4, 0, 4, black);
    try {
        return reinterpret_cast<jlong>(new rawboy::LongExposure(width, height, static_cast<rawboy::LongExposureMode>(mode),
                                                                hasBlack ? black : nullptr, white, 0.0f, 0.0f,
                                                                align == JNI_TRUE, false));
    } catch (const std::bad_alloc&) {
        throwJava(env, "java/lang/OutOfMemoryError", "Not enough memory for the long exposure");
    }
    return 0;
}

// Folds one RAW_SENSOR plane (direct buffer, rowStride bytes per row) in; returns the frame count.
JNIEXPORT jint JNICALL Java_app_rawboy_raw_LongExposureNative_addFrame(JNIEnv* env, jclass, jlong handle, jobject plane,
                                                                      jint width, jint height, jint rowStride) {
    if (!handle) {
        throwJava(env, "java/lang/IllegalStateException", "invalid long exposure handle");
        return -1;
    }
    const auto* data = static_cast<const uint8_t*>(env->GetDirectBufferAddress(plane));
    if (!data || rowStride < width * 2 ||
        env->GetDirectBufferCapacity(plane) < static_cast<jlong>(rowStride) * (height - 1) + width * 2) {
        throwJava(env, "java/lang/IllegalArgumentException", "invalid raw plane");
        return -1;
    }
    return longOf(handle)->addFrame(data, rowStride);
}

// The stacked 16-bit samples as a direct buffer, valid until destroy.
JNIEXPORT jobject JNICALL Java_app_rawboy_raw_LongExposureNative_finish(JNIEnv* env, jclass, jlong handle, jint width,
                                                                       jint height) {
    if (!handle) {
        throwJava(env, "java/lang/IllegalStateException", "invalid long exposure handle");
        return nullptr;
    }
    const uint16_t* out = longOf(handle)->finish();
    if (!out) {
        throwJava(env, "java/lang/IllegalStateException", "no frames");
        return nullptr;
    }
    return env->NewDirectByteBuffer(const_cast<uint16_t*>(out), static_cast<jlong>(width) * height * 2);
}

JNIEXPORT void JNICALL Java_app_rawboy_raw_LongExposureNative_destroy(JNIEnv*, jclass, jlong handle) {
    delete longOf(handle);
}

}  // extern "C"

// ---- Lossy JPEG XL & preview DNG rewrite (RawBoy Camera; DngJxlNative.kt) ----

// Re-saves the DNG behind fd (read and write access), optionally compressing as lossy JPEG XL and/or embedding an
// upright sRGB JPEG preview. The file is only touched once the new one is complete.
// [lossless] re-saves the raw data as lossless JPEG when nothing else applies.
// Returns 0 done, 1 left as it was (neither compression nor preview applied), 2 build without the DNG SDK;
// throws IOException on failure.
extern "C" JNIEXPORT jint JNICALL Java_app_rawboy_raw_DngJxlNative_rewriteNative(JNIEnv* env, jclass, jint fd,
                                                                                 jboolean lossyJxl, jfloat distance,
                                                                                 jint effort, jbyteArray previewJpeg,
                                                                                 jboolean lossless) {
#if RAWBOY_WITH_DNG_SDK
    try {
        std::vector<uint8_t> preview;
        if (previewJpeg != nullptr) {
            const jsize n = env->GetArrayLength(previewJpeg);
            if (n > 0) {
                preview.resize(static_cast<size_t>(n));
                env->GetByteArrayRegion(previewJpeg, 0, n, reinterpret_cast<jbyte*>(preview.data()));
                if (env->ExceptionCheck()) return 0;
            }
        }
        std::string error;
        std::vector<uint8_t> result;
        {
            std::vector<uint8_t> data;
            if (!readAll(fd, data, error)) {
                throwJava(env, "java/io/IOException", error);
                return 0;
            }
            const auto r = rawboy::rewriteDng(data.data(), data.size(), lossyJxl != JNI_FALSE, distance, effort,
                                              preview.empty() ? nullptr : preview.data(), preview.size(), result,
                                              error, 0.0f, lossless != JNI_FALSE);
            if (r == rawboy::TranscodeResult::NotApplicable) return 1;
            if (r == rawboy::TranscodeResult::Failed) {
                throwJava(env, "java/io/IOException", error);
                return 0;
            }
        }
        if (ftruncate(fd, 0) != 0 || lseek(fd, 0, SEEK_SET) < 0) {
            throwJava(env, "java/io/IOException", "cannot rewrite the DNG");
            return 0;
        }
        size_t done = 0;
        while (done < result.size()) {
            const ssize_t n = write(fd, result.data() + done, result.size() - done);
            if (n <= 0) {
                throwJava(env, "java/io/IOException", "cannot write the DNG");
                return 0;
            }
            done += static_cast<size_t>(n);
        }
        return 0;
    } catch (const std::bad_alloc&) {
        throwJava(env, "java/lang/OutOfMemoryError", "Not enough memory to rewrite this DNG");
    } catch (const std::exception& e) {
        throwJava(env, "java/io/IOException", e.what());
    }
    return 0;
#else
    (void)env; (void)fd; (void)lossyJxl; (void)distance; (void)effort; (void)previewJpeg; (void)lossless;
    return 2;
#endif
}

extern "C" JNIEXPORT jint JNICALL Java_app_rawboy_raw_DngJxlNative_transcodeNative(JNIEnv* env, jclass cls, jint fd,
                                                                                   jfloat distance, jint effort) {
    return Java_app_rawboy_raw_DngJxlNative_rewriteNative(env, cls, fd, JNI_TRUE, distance, effort, nullptr, JNI_FALSE);
}
