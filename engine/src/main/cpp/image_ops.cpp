#include "rawboy.h"

#include "display_inverse.h"

namespace rawboy {

void downsampleRegion(const DecodedImage& img, int dstW, int dstH, int ox, int oy, int ow, int oh, uint16_t* dst,
                      bool boostHighlights) {
    if (ow <= 0 || oh <= 0 || dstW <= 0 || dstH <= 0) return;
    // A display source's white is AgX's inverted top (~10, 6.5 EV over grey): as light to scatter it counts only up
    // to kDisplayScatterWhite, where a raw's clip sits, and is boosted relative to that (see shaders' scatterLight).
    const bool display = boostHighlights && img.displayReferred;
    const float unit = display ? kDisplayScatterWhite : 1.0f;
    const int64_t sw = img.width;
    const int64_t sh = img.height;
    rawboy::parallelRows(oh, [&](int rowBegin, int rowEnd) {
        for (int dy = rowBegin; dy < rowEnd; ++dy) {
            const int y = oy + dy;
            const int64_t y0 = y * sh / dstH;
            const int64_t y1 = std::max(y0 + 1, (y + 1) * sh / dstH);
            for (int dx = 0; dx < ow; ++dx) {
                const int x = ox + dx;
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
                uint16_t* out = dst + (static_cast<size_t>(dy) * ow + dx) * 3;
                out[0] = rawboy::floatToHalf(acc[0] * inv);
                out[1] = rawboy::floatToHalf(acc[1] * inv);
                out[2] = rawboy::floatToHalf(acc[2] * inv);
            }
        }
    });
}

void downsample(const DecodedImage& img, int dstW, int dstH, uint16_t* dst, bool boostHighlights) {
    downsampleRegion(img, dstW, dstH, 0, 0, dstW, dstH, dst, boostHighlights);
}

void downsampleCopies(const DecodedImage& img, int baseW, int baseH, uint16_t* baseDst, uint16_t* haloDst, int tailW,
                      int tailH, uint16_t* tailDst) {
    const bool display = img.displayReferred;
    const float unit = display ? kDisplayScatterWhite : 1.0f;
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
                        // m / unit exactly as downsample() divides (1 / 2.5 isn't exact in float), so the halo matches it.
                        if (m / unit > 0.6f) {
                            const float t = std::min((m / unit - 0.6f) / 0.4f, 1.25f);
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
    // Tail (64 px): its own area average of the boosted full-resolution pixels, as downsample() makes it on every
    // platform. Averaging the 512 px halo instead weighs its unequal blocks equally and adds a half-float rounding,
    // so Android's bloom tail would no longer match the web's and iOS's.
    downsample(img, tailW, tailH, tailDst, true);
}

void copyTile(const DecodedImage& img, int x, int y, int w, int h, uint16_t* dst) {
    for (int row = 0; row < h; ++row) {
        const uint16_t* src = img.rgb.data() + (static_cast<size_t>(y + row) * img.width + x) * 3;
        std::memcpy(dst + static_cast<size_t>(row) * w * 3, src, static_cast<size_t>(w) * 6);
    }
}

}  // namespace rawboy
