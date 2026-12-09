#include "raw_video_reader.h"
#include "raw_video_writer.h"

#include <cstring>
#include <fcntl.h>
#include <sys/vfs.h>
#include <unistd.h>
#include <jni.h>
#include <string>

namespace {

void copyJStringFixed(JNIEnv* env, jstring src, char* dst, size_t dstSize) {
    std::memset(dst, 0, dstSize);
    if (!src || dstSize == 0) return;
    const char* utf = env->GetStringUTFChars(src, nullptr);
    if (!utf) return;
    std::strncpy(dst, utf, dstSize - 1);
    env->ReleaseStringUTFChars(src, utf);
}

void writeStatsArrays(JNIEnv* env, const rbraw::WriterStats& s, jlongArray outLongs, jdoubleArray outDoubles) {
    if (outLongs && env->GetArrayLength(outLongs) >= 7) {
        jlong longs[7] = {
            static_cast<jlong>(s.framesWritten),
            static_cast<jlong>(s.droppedFrames),
            static_cast<jlong>(s.queuedFrames),
            static_cast<jlong>(s.maxQueueDepth),
            static_cast<jlong>(s.ringCapacity),
            static_cast<jlong>(s.bytesWritten),
            static_cast<jlong>(s.ioError ? 1 : 0),
        };
        env->SetLongArrayRegion(outLongs, 0, 7, longs);
    }
    if (outDoubles && env->GetArrayLength(outDoubles) >= 2) {
        jdouble doubles[2] = {s.throughputMBps, s.lastPackMs};
        env->SetDoubleArrayRegion(outDoubles, 0, 2, doubles);
    }
}

}  // namespace

extern "C" {

// Builds the header from the Java arrays and starts a writer on `fd` (owned from here on, closed on failure).
static jlong openWriterOnFd(JNIEnv* env, int fd, jintArray jInts, jfloatArray jFloats, jstring jModel, jstring jLens,
                            jint ringCapacity, jint packThreads) {
    if (fd < 0) return 0;
    if (!jInts || !jFloats || env->GetArrayLength(jInts) < 18 || env->GetArrayLength(jFloats) < 66) {
        ::close(fd);
        return 0;
    }

    jint ints[18];
    env->GetIntArrayRegion(jInts, 0, 18, ints);
    jfloat floats[66];
    env->GetFloatArrayRegion(jFloats, 0, 66, floats);

    rbraw::RbrawFileHeader h{};
    std::memcpy(h.magic, rbraw::FILE_MAGIC, sizeof(rbraw::FILE_MAGIC));
    h.version = rbraw::FORMAT_VERSION;
    h.headerSize = rbraw::FILE_HEADER_SIZE;
    h.sensorWidth = static_cast<uint32_t>(ints[0]);
    h.sensorHeight = static_cast<uint32_t>(ints[1]);
    h.cropX = static_cast<uint32_t>(ints[2]);
    h.cropY = static_cast<uint32_t>(ints[3]);
    h.cropWidth = static_cast<uint32_t>(ints[4]);
    h.cropHeight = static_cast<uint32_t>(ints[5]);
    h.cfaPattern = static_cast<uint32_t>(ints[6]);
    h.pixelFormat = static_cast<uint32_t>(ints[7]);
    h.whiteLevel = static_cast<uint32_t>(ints[8]);
    h.sensorOrientation = static_cast<uint32_t>(ints[9]);
    h.targetFpsNum = static_cast<uint32_t>(ints[10]);
    h.targetFpsDen = static_cast<uint32_t>(ints[11]);
    h.illuminant1 = static_cast<uint32_t>(ints[12]);
    h.illuminant2 = static_cast<uint32_t>(ints[13]);
    h.timestampSource = static_cast<uint32_t>(ints[14]);
    h.audioSampleRate = static_cast<uint32_t>(ints[15]);
    h.audioChannels = static_cast<uint32_t>(ints[16]);
    h.audioBitsPerSample = static_cast<uint32_t>(ints[17]);

    std::memcpy(h.colorMatrix1, &floats[0], 9 * sizeof(float));
    std::memcpy(h.colorMatrix2, &floats[9], 9 * sizeof(float));
    std::memcpy(h.calibration1, &floats[18], 9 * sizeof(float));
    std::memcpy(h.calibration2, &floats[27], 9 * sizeof(float));
    std::memcpy(h.forwardMatrix1, &floats[36], 9 * sizeof(float));
    std::memcpy(h.forwardMatrix2, &floats[45], 9 * sizeof(float));
    std::memcpy(h.cameraToSrgb, &floats[54], 9 * sizeof(float));
    h.focalLengthMm = floats[63];
    h.apertureF = floats[64];
    h.extraBlack = floats[65];

    copyJStringFixed(env, jModel, h.cameraModel, sizeof(h.cameraModel));
    copyJStringFixed(env, jLens, h.lensLabel, sizeof(h.lensLabel));

    auto* writer = new rbraw::RawVideoWriter(fd, h, static_cast<uint32_t>(ringCapacity),
                                             static_cast<uint32_t>(packThreads));
    if (!writer->isOpen()) {
        delete writer;
        return 0;
    }
    return reinterpret_cast<jlong>(writer);
}

JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerOpen(
    JNIEnv* env, jclass, jstring jPath, jintArray jInts, jfloatArray jFloats, jstring jModel, jstring jLens,
    jint ringCapacity, jint packThreads) {
    if (!jPath) return 0;
    const char* pathUtf = env->GetStringUTFChars(jPath, nullptr);
    if (!pathUtf) return 0;
    const int fd = ::open(pathUtf, O_CREAT | O_TRUNC | O_RDWR, 0644);
    env->ReleaseStringUTFChars(jPath, pathUtf);
    return openWriterOnFd(env, fd, jInts, jFloats, jModel, jLens, ringCapacity, packThreads);
}

// `fd`: a detached, seekable read-write descriptor (an external drive's file opened through the Storage Access
// Framework). The writer owns it from here on.
JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerOpenFd(
    JNIEnv* env, jclass, jint fd, jintArray jInts, jfloatArray jFloats, jstring jModel, jstring jLens,
    jint ringCapacity, jint packThreads) {
    return openWriterOnFd(env, fd, jInts, jFloats, jModel, jLens, ringCapacity, packThreads);
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerSubmit(
    JNIEnv* env, jclass, jlong handle, jobject rawBuffer, jint rawWidth, jint rawHeight, jint rowStride,
    jlongArray jMetaLongs, jintArray jMetaInts, jfloatArray jMetaFloats, jfloatArray jShading, jint shadingCols,
    jint shadingRows) {
    if (handle == 0 || !rawBuffer || !jMetaLongs || !jMetaInts || !jMetaFloats) return JNI_FALSE;
    auto* writer = reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    auto* rawPtr = static_cast<const uint8_t*>(env->GetDirectBufferAddress(rawBuffer));
    if (!rawPtr) return JNI_FALSE;

    jlong longs[3];
    jint ints[3];
    jfloat floats[10];
    env->GetLongArrayRegion(jMetaLongs, 0, 3, longs);
    env->GetIntArrayRegion(jMetaInts, 0, 3, ints);
    env->GetFloatArrayRegion(jMetaFloats, 0, 10, floats);

    rbraw::FrameMetadata meta{};
    meta.timestampNs = longs[0];
    meta.exposureTimeNs = longs[1];
    meta.frameDurationNs = longs[2];
    meta.iso = static_cast<uint32_t>(ints[0]);
    meta.postRawBoost = static_cast<uint32_t>(ints[1]);
    meta.flags = static_cast<uint32_t>(ints[2]);
    meta.focusDistance = floats[0];
    for (int i = 0; i < 4; ++i) meta.blackLevel[i] = floats[1 + i];
    for (int i = 0; i < 3; ++i) meta.asShotNeutral[i] = floats[5 + i];
    meta.noiseProfile[0] = floats[8];
    meta.noiseProfile[1] = floats[9];

    jfloat* shadingPtr = nullptr;
    if (jShading && shadingCols > 0 && shadingRows > 0) {
        const jsize needed = shadingCols * shadingRows * 4;
        if (env->GetArrayLength(jShading) >= needed) {
            shadingPtr = env->GetFloatArrayElements(jShading, nullptr);
            meta.shading = shadingPtr;
            meta.shadingCols = static_cast<uint16_t>(shadingCols);
            meta.shadingRows = static_cast<uint16_t>(shadingRows);
        }
    }

    const bool ok = writer->submitFrame(rawPtr, static_cast<uint32_t>(rawWidth), static_cast<uint32_t>(rawHeight),
                                        static_cast<uint32_t>(rowStride), meta);

    if (shadingPtr) {
        env->ReleaseFloatArrayElements(jShading, shadingPtr, JNI_ABORT);
    }
    return ok ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerSubmitRaw10(
    JNIEnv* env, jclass, jlong handle, jobject rawBuffer, jint rawWidth, jint rawHeight, jint rowStride,
    jlongArray jMetaLongs, jintArray jMetaInts, jfloatArray jMetaFloats, jfloatArray jShading, jint shadingCols,
    jint shadingRows) {
    if (handle == 0 || !rawBuffer || !jMetaLongs || !jMetaInts || !jMetaFloats) return JNI_FALSE;
    auto* writer = reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    auto* rawPtr = static_cast<const uint8_t*>(env->GetDirectBufferAddress(rawBuffer));
    if (!rawPtr) return JNI_FALSE;

    jlong longs[3];
    jint ints[3];
    jfloat floats[10];
    env->GetLongArrayRegion(jMetaLongs, 0, 3, longs);
    env->GetIntArrayRegion(jMetaInts, 0, 3, ints);
    env->GetFloatArrayRegion(jMetaFloats, 0, 10, floats);

    rbraw::FrameMetadata meta{};
    meta.timestampNs = longs[0];
    meta.exposureTimeNs = longs[1];
    meta.frameDurationNs = longs[2];
    meta.iso = static_cast<uint32_t>(ints[0]);
    meta.postRawBoost = static_cast<uint32_t>(ints[1]);
    meta.flags = static_cast<uint32_t>(ints[2]);
    meta.focusDistance = floats[0];
    for (int i = 0; i < 4; ++i) meta.blackLevel[i] = floats[1 + i];
    for (int i = 0; i < 3; ++i) meta.asShotNeutral[i] = floats[5 + i];
    meta.noiseProfile[0] = floats[8];
    meta.noiseProfile[1] = floats[9];

    jfloat* shadingPtr = nullptr;
    if (jShading && shadingCols > 0 && shadingRows > 0) {
        const jsize needed = shadingCols * shadingRows * 4;
        if (env->GetArrayLength(jShading) >= needed) {
            shadingPtr = env->GetFloatArrayElements(jShading, nullptr);
            meta.shading = shadingPtr;
            meta.shadingCols = static_cast<uint16_t>(shadingCols);
            meta.shadingRows = static_cast<uint16_t>(shadingRows);
        }
    }

    const bool ok = writer->submitFrameRaw10(rawPtr, static_cast<uint32_t>(rawWidth), static_cast<uint32_t>(rawHeight),
                                             static_cast<uint32_t>(rowStride), meta);

    if (shadingPtr) {
        env->ReleaseFloatArrayElements(jShading, shadingPtr, JNI_ABORT);
    }
    return ok ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_video_raw_RawVideoNative_unpackMipiRaw10(
    JNIEnv* env, jclass, jobject raw10Buffer, jint width, jint height, jint rowStride, jobject outRaw16Buffer) {
    if (!raw10Buffer || !outRaw16Buffer || width <= 0 || height <= 0 || (width & 3) != 0) return JNI_FALSE;
    auto* src = static_cast<const uint8_t*>(env->GetDirectBufferAddress(raw10Buffer));
    auto* dst = static_cast<uint16_t*>(env->GetDirectBufferAddress(outRaw16Buffer));
    const jlong dstCap = env->GetDirectBufferCapacity(outRaw16Buffer);
    const jlong needed = static_cast<jlong>(width) * height * 2;
    const uint32_t minStride = ((static_cast<uint32_t>(width) + 3u) / 4u) * 5u;
    if (!src || !dst || dstCap < needed || static_cast<uint32_t>(rowStride) < minStride) return JNI_FALSE;
    for (int y = 0; y < height; ++y) {
        rbraw::unpackMipiRaw10Row(src + static_cast<size_t>(y) * rowStride, dst + static_cast<size_t>(y) * width, 0u,
                                  static_cast<uint32_t>(width));
    }
    return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerStats(
    JNIEnv* env, jclass, jlong handle, jlongArray outLongs, jdoubleArray outDoubles) {
    if (handle == 0) return JNI_FALSE;
    auto* writer = reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    writeStatsArrays(env, writer->stats(), outLongs, outDoubles);
    return JNI_TRUE;
}

JNIEXPORT jboolean JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerFinish(
    JNIEnv* env, jclass, jlong handle, jlong audioOffsetUs, jlongArray outLongs, jdoubleArray outDoubles) {
    if (handle == 0) return JNI_FALSE;
    auto* writer = reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    const rbraw::WriterStats s = writer->finish(audioOffsetUs);
    writeStatsArrays(env, s, outLongs, outDoubles);
    return s.ioError ? JNI_FALSE : JNI_TRUE;
}

JNIEXPORT jstring JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerLastError(JNIEnv* env, jclass, jlong handle) {
    if (handle == 0) return env->NewStringUTF("");
    auto* writer = reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    return env->NewStringUTF(writer->lastError().c_str());
}

JNIEXPORT void JNICALL Java_app_rawboy_video_raw_RawVideoNative_writerDestroy(JNIEnv*, jclass, jlong handle) {
    if (handle != 0) {
        delete reinterpret_cast<rbraw::RawVideoWriter*>(handle);
    }
}

// Fills the Java arrays from an open reader and returns it as a handle (deletes it and returns 0 on bad arrays).
static jlong publishReader(JNIEnv* env, rbraw::RawVideoReader* reader, jintArray outInts, jfloatArray outFloats,
                           jlongArray outLongs, jobjectArray outStrings) {
    if (!outInts || !outFloats || !outLongs || !outStrings || env->GetArrayLength(outInts) < 20 ||
        env->GetArrayLength(outFloats) < 66 || env->GetArrayLength(outLongs) < 2 ||
        env->GetArrayLength(outStrings) < 2) {
        delete reader;
        return 0;
    }
    const rbraw::RbrawFileHeader& h = reader->header();
    jint ints[20] = {
        static_cast<jint>(h.sensorWidth),
        static_cast<jint>(h.sensorHeight),
        static_cast<jint>(h.cropX),
        static_cast<jint>(h.cropY),
        static_cast<jint>(h.cropWidth),
        static_cast<jint>(h.cropHeight),
        static_cast<jint>(h.cfaPattern),
        static_cast<jint>(h.pixelFormat),
        static_cast<jint>(h.whiteLevel),
        static_cast<jint>(h.sensorOrientation),
        static_cast<jint>(h.targetFpsNum),
        static_cast<jint>(h.targetFpsDen),
        static_cast<jint>(h.illuminant1),
        static_cast<jint>(h.illuminant2),
        static_cast<jint>(h.timestampSource),
        static_cast<jint>(h.audioSampleRate),
        static_cast<jint>(h.audioChannels),
        static_cast<jint>(h.audioBitsPerSample),
        static_cast<jint>(reader->frameCount()),
        static_cast<jint>(h.droppedFrames),
    };
    env->SetIntArrayRegion(outInts, 0, 20, ints);

    jfloat floats[66];
    std::memcpy(&floats[0], h.colorMatrix1, 9 * sizeof(float));
    std::memcpy(&floats[9], h.colorMatrix2, 9 * sizeof(float));
    std::memcpy(&floats[18], h.calibration1, 9 * sizeof(float));
    std::memcpy(&floats[27], h.calibration2, 9 * sizeof(float));
    std::memcpy(&floats[36], h.forwardMatrix1, 9 * sizeof(float));
    std::memcpy(&floats[45], h.forwardMatrix2, 9 * sizeof(float));
    std::memcpy(&floats[54], h.cameraToSrgb, 9 * sizeof(float));
    floats[63] = h.focalLengthMm;
    floats[64] = h.apertureF;
    floats[65] = h.extraBlack;
    env->SetFloatArrayRegion(outFloats, 0, 66, floats);

    jlong longs[2] = {h.audioOffsetUs, static_cast<jlong>(h.indexOffset)};
    env->SetLongArrayRegion(outLongs, 0, 2, longs);

    char modelBuf[65] = {};
    char lensBuf[17] = {};
    std::memcpy(modelBuf, h.cameraModel, 64);
    std::memcpy(lensBuf, h.lensLabel, 16);
    env->SetObjectArrayElement(outStrings, 0, env->NewStringUTF(modelBuf));
    env->SetObjectArrayElement(outStrings, 1, env->NewStringUTF(lensBuf));

    return reinterpret_cast<jlong>(reader);
}

JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_readerOpen(
    JNIEnv* env, jclass, jstring jPath, jintArray outInts, jfloatArray outFloats, jlongArray outLongs,
    jobjectArray outStrings) {
    if (!jPath) return 0;
    const char* pathUtf = env->GetStringUTFChars(jPath, nullptr);
    if (!pathUtf) return 0;
    auto* reader = new rbraw::RawVideoReader();
    const bool ok = reader->openPath(pathUtf);
    env->ReleaseStringUTFChars(jPath, pathUtf);
    if (!ok) {
        delete reader;
        return 0;
    }
    return publishReader(env, reader, outInts, outFloats, outLongs, outStrings);
}

// `fd`: a detached read-only descriptor (an external drive's take through the Storage Access Framework), owned by
// the reader from here on.
JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_readerOpenFd(
    JNIEnv* env, jclass, jint fd, jintArray outInts, jfloatArray outFloats, jlongArray outLongs,
    jobjectArray outStrings) {
    if (fd < 0) return 0;
    auto* reader = new rbraw::RawVideoReader();
    if (!reader->openFd(fd)) {
        delete reader;
        return 0;
    }
    return publishReader(env, reader, outInts, outFloats, outLongs, outStrings);
}

JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_readerFrameTimestamp(JNIEnv*, jclass, jlong handle,
                                                                                      jint index) {
    if (handle == 0 || index < 0) return 0;
    auto* reader = reinterpret_cast<rbraw::RawVideoReader*>(handle);
    return reader->frameTimestampNs(static_cast<uint32_t>(index));
}

JNIEXPORT jfloatArray JNICALL Java_app_rawboy_video_raw_RawVideoNative_readerReadFrame(
    JNIEnv* env, jclass, jlong handle, jint index, jobject outRaw16, jlongArray outMetaLongs, jintArray outMetaInts,
    jfloatArray outMetaFloats) {
    if (handle == 0 || index < 0 || !outRaw16 || !outMetaLongs || !outMetaInts || !outMetaFloats) return nullptr;
    auto* reader = reinterpret_cast<rbraw::RawVideoReader*>(handle);
    auto* dst = static_cast<uint16_t*>(env->GetDirectBufferAddress(outRaw16));
    const jlong dstCap = env->GetDirectBufferCapacity(outRaw16);
    const jlong needed = static_cast<jlong>(reader->header().cropWidth) * reader->header().cropHeight * 2;
    if (!dst || dstCap < needed) return nullptr;

    rbraw::DecodedFrameMeta meta{};
    if (!reader->readFrameUnpacked(static_cast<uint32_t>(index), dst, meta)) {
        return nullptr;
    }

    if (env->GetArrayLength(outMetaLongs) >= 3) {
        jlong longs[3] = {meta.header.timestampNs, meta.header.exposureTimeNs, meta.header.frameDurationNs};
        env->SetLongArrayRegion(outMetaLongs, 0, 3, longs);
    }
    if (env->GetArrayLength(outMetaInts) >= 6) {
        jint ints[6] = {
            static_cast<jint>(meta.header.frameIndex),
            static_cast<jint>(meta.header.iso),
            static_cast<jint>(meta.header.postRawBoost),
            static_cast<jint>(meta.header.flags),
            static_cast<jint>(meta.activeShadingCols),
            static_cast<jint>(meta.activeShadingRows),
        };
        env->SetIntArrayRegion(outMetaInts, 0, 6, ints);
    }
    if (env->GetArrayLength(outMetaFloats) >= 10) {
        jfloat floats[10] = {
            meta.header.focusDistance,
            meta.header.blackLevel[0],
            meta.header.blackLevel[1],
            meta.header.blackLevel[2],
            meta.header.blackLevel[3],
            meta.header.asShotNeutral[0],
            meta.header.asShotNeutral[1],
            meta.header.asShotNeutral[2],
            meta.header.noiseProfile[0],
            meta.header.noiseProfile[1],
        };
        env->SetFloatArrayRegion(outMetaFloats, 0, 10, floats);
    }

    if (!meta.activeShading.empty()) {
        jfloatArray arr = env->NewFloatArray(static_cast<jsize>(meta.activeShading.size()));
        if (arr) {
            env->SetFloatArrayRegion(arr, 0, static_cast<jsize>(meta.activeShading.size()), meta.activeShading.data());
        }
        return arr;
    }
    // Return empty array to distinguish success-without-shading from null (read error).
    return env->NewFloatArray(0);
}

JNIEXPORT void JNICALL Java_app_rawboy_video_raw_RawVideoNative_readerClose(JNIEnv*, jclass, jlong handle) {
    if (handle != 0) {
        delete reinterpret_cast<rbraw::RawVideoReader*>(handle);
    }
}

JNIEXPORT jdouble JNICALL Java_app_rawboy_video_raw_RawVideoNative_benchmarkWrite(JNIEnv* env, jclass, jstring jPath,
                                                                                  jint sizeMb) {
    if (!jPath || sizeMb <= 0) return -1.0;
    const char* pathUtf = env->GetStringUTFChars(jPath, nullptr);
    if (!pathUtf) return -1.0;
    std::string err;
    const double mbps = rbraw::RawVideoReader::benchmarkSequentialWrite(pathUtf, static_cast<uint32_t>(sizeMb), err);
    env->ReleaseStringUTFChars(jPath, pathUtf);
    return mbps;
}

// Sequential write benchmark on an open, writable `fd` (closed here); the caller deletes the file.
JNIEXPORT jdouble JNICALL Java_app_rawboy_video_raw_RawVideoNative_benchmarkWriteFd(JNIEnv*, jclass, jint fd,
                                                                                    jint sizeMb) {
    if (fd < 0 || sizeMb <= 0) {
        if (fd >= 0) ::close(fd);
        return -1.0;
    }
    std::string err;
    return rbraw::RawVideoReader::benchmarkSequentialWriteFd(fd, static_cast<uint32_t>(sizeMb), err);
}

// The file system's magic number (statfs f_type) of the file behind `fd`, or 0 if unknown. Not owned.
JNIEXPORT jlong JNICALL Java_app_rawboy_video_raw_RawVideoNative_fileSystemType(JNIEnv*, jclass, jint fd) {
    struct statfs st {};
    if (fd < 0 || ::fstatfs(fd, &st) != 0) return 0;
    return static_cast<jlong>(static_cast<uint64_t>(st.f_type) & 0xffffffffULL);
}

}  // extern "C"
