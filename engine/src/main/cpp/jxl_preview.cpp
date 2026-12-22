// JPEG XL previews (see jxl_preview.h).

#include "jxl_preview.h"

#include <jxl/decode_cxx.h>
#include <jxl/thread_parallel_runner_cxx.h>

namespace rawboy {

bool decodeJxl(const uint8_t* data, size_t size, size_t threads, RgbaImage& out, std::string& error) {
    auto decoder = JxlDecoderMake(nullptr);
    auto runner = JxlThreadParallelRunnerMake(nullptr, threads);
    const JxlPixelFormat format{4, JXL_TYPE_UINT8, JXL_NATIVE_ENDIAN, 0};
    JxlBasicInfo info{};
    if (!decoder || !runner ||
        JxlDecoderSubscribeEvents(decoder.get(), JXL_DEC_BASIC_INFO | JXL_DEC_COLOR_ENCODING | JXL_DEC_FULL_IMAGE) != JXL_DEC_SUCCESS ||
        JxlDecoderSetParallelRunner(decoder.get(), JxlThreadParallelRunner, runner.get()) != JXL_DEC_SUCCESS ||
        JxlDecoderSetInput(decoder.get(), data, size) != JXL_DEC_SUCCESS) {
        error = "JPEG XL decoder setup failed";
        return false;
    }
    JxlDecoderCloseInput(decoder.get());
    for (;;) {
        const JxlDecoderStatus status = JxlDecoderProcessInput(decoder.get());
        if (status == JXL_DEC_BASIC_INFO) {
            if (JxlDecoderGetBasicInfo(decoder.get(), &info) != JXL_DEC_SUCCESS) break;
        } else if (status == JXL_DEC_COLOR_ENCODING) {
            // Lossy (XYB) images convert to it; lossless ones keep their own space (DNG previews are sRGB).
            JxlColorEncoding srgb{};
            srgb.color_space = JXL_COLOR_SPACE_RGB;
            srgb.white_point = JXL_WHITE_POINT_D65;
            srgb.primaries = JXL_PRIMARIES_SRGB;
            srgb.transfer_function = JXL_TRANSFER_FUNCTION_SRGB;
            srgb.rendering_intent = JXL_RENDERING_INTENT_PERCEPTUAL;
            JxlDecoderSetPreferredColorProfile(decoder.get(), &srgb);
        } else if (status == JXL_DEC_NEED_IMAGE_OUT_BUFFER) {
            size_t bytes = 0;
            if (JxlDecoderImageOutBufferSize(decoder.get(), &format, &bytes) != JXL_DEC_SUCCESS) break;
            out.rgba.resize(bytes);
            if (JxlDecoderSetImageOutBuffer(decoder.get(), &format, out.rgba.data(), bytes) != JXL_DEC_SUCCESS) break;
        } else if (status == JXL_DEC_FULL_IMAGE) {
            out.width = static_cast<int>(info.xsize);
            out.height = static_cast<int>(info.ysize);
            return true;
        } else {
            break;  // error, or the input ended early
        }
    }
    error = "Cannot decode the JPEG XL preview";
    return false;
}

}  // namespace rawboy
