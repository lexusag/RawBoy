// JPEG XL previews of DNG 1.7 files, for RawBoy Browser (web and Windows). Only in builds with the Adobe DNG SDK, whose
// libjxl it uses.

#pragma once

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

namespace rawboy {

struct RgbaImage {
    int width = 0;
    int height = 0;
    /** 8-bit sRGB. */
    std::vector<uint8_t> rgba;
};

/** Decodes a JPEG XL codestream or container on [threads] threads (0 = this one). False with the reason in [error]. */
bool decodeJxl(const uint8_t* data, size_t size, size_t threads, RgbaImage& out, std::string& error);

}  // namespace rawboy
