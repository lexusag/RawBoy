// JPEG XL previews over the C API (rawboy_native.h): Windows builds with the Adobe DNG SDK only.

#include "rawboy_native.h"

#include "jxl_preview.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <exception>
#include <new>
#include <string>
#include <thread>

extern "C" {

uint8_t* rb_jxl_decode(const uint8_t* data, size_t size, int* width, int* height, char* error, size_t errorSize) {
    std::string reason;
    try {
        rawboy::RgbaImage image;
        if (rawboy::decodeJxl(data, size, std::max(1u, std::thread::hardware_concurrency()), image, reason)) {
            if (auto* rgba = static_cast<uint8_t*>(std::malloc(image.rgba.size()))) {
                std::memcpy(rgba, image.rgba.data(), image.rgba.size());
                *width = image.width;
                *height = image.height;
                return rgba;
            }
            reason = "Not enough memory to decode the JPEG XL preview";
        }
    } catch (const std::bad_alloc&) {
        reason = "Not enough memory to decode the JPEG XL preview";
    } catch (const std::exception& e) {
        reason = e.what();
    }
    if (error && errorSize) std::snprintf(error, errorSize, "%s", reason.c_str());
    return nullptr;
}

void rb_jxl_free(uint8_t* rgba) { std::free(rgba); }

}  // extern "C"
