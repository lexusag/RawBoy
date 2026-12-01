#include "rawboy.h"

#include "display_inverse.h"

namespace rawboy {

void downsample(const DecodedImage& img, int dstW, int dstH, uint16_t* dst, bool boostHighlights) {
    // A display source's white is AgX's inverted top (~10, 6.5 EV over grey): as light to scatter it counts only up
    // to kDisplayScatterWhite, where a raw's clip sits, and is boosted relative to that (see shaders' scatterLight).
    const bool display = boostHighlights && img.displayReferred;
    const float unit = display ? kDisplayScatterWhite : 1.0f;
    const int64_t sw = img.width;
    const int64_t sh = img.height;
    rawboy::parallelRows(dstH, [&](int rowBegin, int rowEnd) {
        for (int y = rowBegin; y < rowEnd; ++y) {
            const int64_t y0 = y * sh / dstH;
            const int64_t y1 = std::max(y0 + 1, (y + 1) * sh / dstH);
            for (int x = 0; x < dstW; ++x) {
                const int64_t x0 = x * sw / dstW;
                const int64_t x1 = std::max(x0 + 1, (x + 1) * sw / dstW);
                float acc[3] = {0, 0, 0};
                for (int64_t sy = y0; sy < y1; ++sy) {
                    const uint16_t* row = img.rgb.data() + (sy * sw + x0) * 3;
                    for (int64_t sx = x0; sx < x1; ++sx, row += 3) {
                        const float r = rawboy::halfToFloat(row[0]);
                        const float g = rawboy::halfToFloat(row[1]);
                        const float b = rawboy::halfToFloat(row[2]);
                        float k = 1.0f;
                        if (boostHighlights) {
                            float m = std::max({r, g, b});
                            if (display && m > unit) {
                                k = unit / m;
                                m = unit;
                            }
                            const float t = std::clamp((m / unit - 0.6f) / 0.4f, 0.0f, 1.25f);
                            k *= 1.0f + 6.0f * t * t;
                        }
                        acc[0] += r * k;
                        acc[1] += g * k;
                        acc[2] += b * k;
                    }
                }
                const float inv = 1.0f / static_cast<float>((y1 - y0) * (x1 - x0));
                uint16_t* out = dst + (static_cast<size_t>(y) * dstW + x) * 3;
                out[0] = rawboy::floatToHalf(acc[0] * inv);
                out[1] = rawboy::floatToHalf(acc[1] * inv);
                out[2] = rawboy::floatToHalf(acc[2] * inv);
            }
        }
    });
}

void downsampleCopies(const DecodedImage& img, int baseW, int baseH, uint16_t* baseDst, uint16_t* haloDst, int tailW,
                      int tailH, uint16_t* tailDst) {
    const bool display = img.displayReferred;
    const float unit = display ? kDisplayScatterWhite : 1.0f;
    const float invUnit = 1.0f / unit;
    const int64_t sw = img.width;
    const int64_t sh = img.height;
    rawboy::parallelRows(baseH, [&](int rowBegin, int rowEnd) {
        for (int y = rowBegin; y < rowEnd; ++y) {
            const int64_t y0 = y * sh / baseH;
            const int64_t y1 = std::max(y0 + 1, (y + 1) * sh / baseH);
            for (int x = 0; x < baseW; ++x) {
                const int64_t x0 = x * sw / baseW;
                const int64_t x1 = std::max(x0 + 1, (x + 1) * sw / baseW);
                float baseAcc[3] = {0, 0, 0};
                float haloAcc[3] = {0, 0, 0};
                for (int64_t sy = y0; sy < y1; ++sy) {
                    const uint16_t* row = img.rgb.data() + (sy * sw + x0) * 3;
                    for (int64_t sx = x0; sx < x1; ++sx, row += 3) {
                        const float r = rawboy::halfToFloat(row[0]);
                        const float g = rawboy::halfToFloat(row[1]);
                        const float b = rawboy::halfToFloat(row[2]);
                        baseAcc[0] += r;
                        baseAcc[1] += g;
                        baseAcc[2] += b;
                        float m = std::max({r, g, b});
                        float k = 1.0f;
                        if (display && m > unit) {
                            k = unit / m;
                            m = unit;
                        }
                        if (m * invUnit > 0.6f) {
                            const float t = std::min((m * invUnit - 0.6f) / 0.4f, 1.25f);
                            k *= 1.0f + 6.0f * t * t;
                        }
                        haloAcc[0] += r * k;
                        haloAcc[1] += g * k;
                        haloAcc[2] += b * k;
                    }
                }
                const float inv = 1.0f / static_cast<float>((y1 - y0) * (x1 - x0));
                const size_t o = (static_cast<size_t>(y) * baseW + x) * 3;
                baseDst[o] = rawboy::floatToHalf(baseAcc[0] * inv);
                baseDst[o + 1] = rawboy::floatToHalf(baseAcc[1] * inv);
                baseDst[o + 2] = rawboy::floatToHalf(baseAcc[2] * inv);
                haloDst[o] = rawboy::floatToHalf(haloAcc[0] * inv);
                haloDst[o + 1] = rawboy::floatToHalf(haloAcc[1] * inv);
                haloDst[o + 2] = rawboy::floatToHalf(haloAcc[2] * inv);
            }
        }
    });
    // Tail (64 px) is an area average of the already-boosted 512 px halo copy (~200k px, <0.3 ms).
    const int64_t bw = baseW;
    const int64_t bh = baseH;
    for (int y = 0; y < tailH; ++y) {
        const int64_t y0 = y * bh / tailH;
        const int64_t y1 = std::max(y0 + 1, (y + 1) * bh / tailH);
        for (int x = 0; x < tailW; ++x) {
            const int64_t x0 = x * bw / tailW;
            const int64_t x1 = std::max(x0 + 1, (x + 1) * bw / tailW);
            float acc[3] = {0, 0, 0};
            for (int64_t sy = y0; sy < y1; ++sy) {
                const uint16_t* row = haloDst + (sy * bw + x0) * 3;
                for (int64_t sx = x0; sx < x1; ++sx, row += 3) {
                    acc[0] += rawboy::halfToFloat(row[0]);
                    acc[1] += rawboy::halfToFloat(row[1]);
                    acc[2] += rawboy::halfToFloat(row[2]);
                }
            }
            const float inv = 1.0f / static_cast<float>((y1 - y0) * (x1 - x0));
            uint16_t* out = tailDst + (static_cast<size_t>(y) * tailW + x) * 3;
            out[0] = rawboy::floatToHalf(acc[0] * inv);
            out[1] = rawboy::floatToHalf(acc[1] * inv);
            out[2] = rawboy::floatToHalf(acc[2] * inv);
        }
    }
}

void copyTile(const DecodedImage& img, int x, int y, int w, int h, uint16_t* dst) {
    for (int row = 0; row < h; ++row) {
        const uint16_t* src = img.rgb.data() + (static_cast<size_t>(y + row) * img.width + x) * 3;
        std::memcpy(dst + static_cast<size_t>(row) * w * 3, src, static_cast<size_t>(w) * 6);
    }
}

}  // namespace rawboy
