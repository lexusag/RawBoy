// RawBoy Desktop: RawBoy Video's `.rbraw` takes behind a C API (rawboy_native.h), for Video mode's import (the take is
// developed and saved as an Apple Log ProRes file). The reader is app-video's own (raw_video_reader.cpp), used in place.
// macOS builds only (CMake).

#include "rawboy_native.h"

#include "raw_video_reader.h"

#include <cstdio>
#include <cstring>
#include <new>
#include <string>
#include <vector>

struct RBRawTake {
    rbraw::RawVideoReader reader;
};

namespace {

void setError(char* error, size_t size, const std::string& message) {
    if (error && size) std::snprintf(error, size, "%s", message.c_str());
}

}  // namespace

RB_API RBRawTake* rb_rbraw_open(const char* path, RBRawTakeInfo* info, char* error, size_t errorSize) {
    if (!path || !info) {
        setError(error, errorSize, "No take");
        return nullptr;
    }
    auto* take = new (std::nothrow) RBRawTake();
    if (!take) {
        setError(error, errorSize, "Out of memory");
        return nullptr;
    }
    if (!take->reader.openPath(path)) {
        setError(error, errorSize, take->reader.lastError().empty() ? "Not a RawBoy Video take" : take->reader.lastError());
        delete take;
        return nullptr;
    }
    const rbraw::RbrawFileHeader& h = take->reader.header();
    std::memset(info, 0, sizeof(*info));
    info->width = static_cast<int>(h.cropWidth);
    info->height = static_cast<int>(h.cropHeight);
    info->sensorWidth = static_cast<int>(h.sensorWidth);
    info->sensorHeight = static_cast<int>(h.sensorHeight);
    info->cropX = static_cast<int>(h.cropX);
    info->cropY = static_cast<int>(h.cropY);
    info->cfa = static_cast<int>(h.cfaPattern);
    info->whiteLevel = static_cast<int>(h.whiteLevel);
    info->orientation = static_cast<int>(h.sensorOrientation);
    info->fps = h.targetFpsDen > 0 ? static_cast<double>(h.targetFpsNum) / h.targetFpsDen : 0.0;
    info->frameCount = static_cast<int>(take->reader.frameCount());
    info->droppedFrames = static_cast<int>(h.droppedFrames);
    std::memcpy(info->cameraToSrgb, h.cameraToSrgb, sizeof(info->cameraToSrgb));
    info->extraBlack = h.extraBlack;
    info->audioSampleRate = static_cast<int>(h.audioSampleRate);
    info->audioChannels = static_cast<int>(h.audioChannels);
    info->audioOffsetUs = static_cast<long long>(h.audioOffsetUs);
    std::memcpy(info->cameraModel, h.cameraModel, sizeof(info->cameraModel) - 1);
    info->cameraModel[sizeof(info->cameraModel) - 1] = 0;
    return take;
}

RB_API long long rb_rbraw_timestamp(RBRawTake* take, int index) {
    if (!take || index < 0 || static_cast<uint32_t>(index) >= take->reader.frameCount()) return -1;
    return static_cast<long long>(take->reader.frameTimestampNs(static_cast<uint32_t>(index)));
}

RB_API bool rb_rbraw_read(RBRawTake* take, int index, uint16_t* raw, RBRawFrameInfo* frame, float* shading,
                          size_t shadingCapacity, char* error, size_t errorSize) {
    if (!take || !raw || !frame || index < 0 || static_cast<uint32_t>(index) >= take->reader.frameCount()) {
        setError(error, errorSize, "No such frame");
        return false;
    }
    rbraw::DecodedFrameMeta meta;
    if (!take->reader.readFrameUnpacked(static_cast<uint32_t>(index), raw, meta)) {
        setError(error, errorSize, take->reader.lastError().empty() ? "Cannot read the frame" : take->reader.lastError());
        return false;
    }
    std::memset(frame, 0, sizeof(*frame));
    frame->timestampNs = static_cast<long long>(meta.header.timestampNs);
    frame->postRawBoost = static_cast<int>(meta.header.postRawBoost);
    std::memcpy(frame->blackLevel, meta.header.blackLevel, sizeof(frame->blackLevel));
    std::memcpy(frame->asShotNeutral, meta.header.asShotNeutral, sizeof(frame->asShotNeutral));
    const size_t count = static_cast<size_t>(meta.activeShadingCols) * meta.activeShadingRows * 4;
    if (count > 0 && count == meta.activeShading.size() && shading && shadingCapacity >= count) {
        std::memcpy(shading, meta.activeShading.data(), count * sizeof(float));
        frame->shadingCols = meta.activeShadingCols;
        frame->shadingRows = meta.activeShadingRows;
    }
    return true;
}

RB_API void rb_rbraw_close(RBRawTake* take) { delete take; }
