#pragma once

#include <array>
#include <cmath>

namespace rawboy {

using Vec3 = std::array<double, 3>;

struct Mat3 {
    double m[3][3];
};

inline Mat3 multiply(const Mat3& a, const Mat3& b) {
    Mat3 r{};
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            for (int k = 0; k < 3; ++k) r.m[i][j] += a.m[i][k] * b.m[k][j];
    return r;
}

inline Vec3 multiply(const Mat3& a, const Vec3& v) {
    return {a.m[0][0] * v[0] + a.m[0][1] * v[1] + a.m[0][2] * v[2],
            a.m[1][0] * v[0] + a.m[1][1] * v[1] + a.m[1][2] * v[2],
            a.m[2][0] * v[0] + a.m[2][1] * v[1] + a.m[2][2] * v[2]};
}

inline bool invert(const Mat3& a, Mat3& out) {
    const auto& m = a.m;
    const double det = m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) -
                       m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0]) +
                       m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
    if (std::fabs(det) < 1e-12) return false;
    const double inv = 1.0 / det;
    out.m[0][0] = (m[1][1] * m[2][2] - m[1][2] * m[2][1]) * inv;
    out.m[0][1] = (m[0][2] * m[2][1] - m[0][1] * m[2][2]) * inv;
    out.m[0][2] = (m[0][1] * m[1][2] - m[0][2] * m[1][1]) * inv;
    out.m[1][0] = (m[1][2] * m[2][0] - m[1][0] * m[2][2]) * inv;
    out.m[1][1] = (m[0][0] * m[2][2] - m[0][2] * m[2][0]) * inv;
    out.m[1][2] = (m[0][2] * m[1][0] - m[0][0] * m[1][2]) * inv;
    out.m[2][0] = (m[1][0] * m[2][1] - m[1][1] * m[2][0]) * inv;
    out.m[2][1] = (m[0][1] * m[2][0] - m[0][0] * m[2][1]) * inv;
    out.m[2][2] = (m[0][0] * m[1][1] - m[0][1] * m[1][0]) * inv;
    return true;
}

inline Vec3 xyToXYZ(double x, double y) { return {x / y, 1.0, (1.0 - x - y) / y}; }

constexpr Mat3 kXyzToRec2020 = {{{1.7166511880, -0.3556707838, -0.2533662814},
                                 {-0.6666843518, 1.6164812366, 0.0157685458},
                                 {0.0176398574, -0.0427706133, 0.9421031212}}};

constexpr Mat3 kSrgbToRec2020 = {{{0.6274040, 0.3292820, 0.0433136},
                                  {0.0690970, 0.9195400, 0.0113612},
                                  {0.0163916, 0.0880132, 0.8955950}}};

/** Linear sRGB -> XYZ (D65), with LibRaw's digits. */
constexpr Mat3 kSrgbToXyz = {{{0.4124564, 0.3575761, 0.1804375},
                              {0.2126729, 0.7151522, 0.0721750},
                              {0.0193339, 0.1191920, 0.9503041}}};

constexpr Mat3 kBradford = {{{0.8951, 0.2664, -0.1614},
                             {-0.7502, 1.7135, 0.0367},
                             {0.0389, -0.0685, 1.0296}}};

// Bradford chromatic adaptation from one white (XYZ) to another.
inline Mat3 bradfordAdaptation(const Vec3& srcWhite, const Vec3& dstWhite) {
    Mat3 inv{};
    invert(kBradford, inv);
    const Vec3 s = multiply(kBradford, srcWhite);
    const Vec3 d = multiply(kBradford, dstWhite);
    Mat3 scale{};
    for (int i = 0; i < 3; ++i) scale.m[i][i] = d[i] / s[i];
    return multiply(inv, multiply(scale, kBradford));
}

/** The chromaticity of a camera neutral, into (x, y); left alone when it is no plausible white. */
inline void whiteOfNeutral(const Mat3& xyzFromCam, const Vec3& neutral, double& x, double& y) {
    const Vec3 xyz = multiply(xyzFromCam, neutral);
    const double sum = xyz[0] + xyz[1] + xyz[2];
    if (!(sum > 0)) return;
    const double cx = xyz[0] / sum;
    const double cy = xyz[1] / sum;
    if (cx > 0.2 && cx < 0.6 && cy > 0.2 && cy < 0.5) {
        x = cx;
        y = cy;
    }
}

/**
 * Highlight blending (dcraw's blend_highlights) for one white balanced camera RGB pixel [c], where [clip] holds each
 * channel's value at the sensor's clip. Near clip the pixel keeps its lightness (channel sum) and hue but takes the
 * chroma of a copy clipped at the lowest of [clip], so a blown highlight comes out neutral (at the mean of [clip]).
 * Blending to neutral is only applied when all channels have substantial light (min(c) / lowest approaching 1.0), as
 * in blown white highlights. Saturated coloured light (red gels, stage lighting) has only one or two channels near
 * clip while the others are dark; blending those desaturates pure colour into harsh pink/white. Only pixels with a
 * channel within 10% of its own clip are touched.
 */
inline void blendClipped(float c[3], const float clip[3]) {
    const float rMax = std::fmax(c[0] / clip[0], std::fmax(c[1] / clip[1], c[2] / clip[2]));
    if (!(rMax > 0.9f)) return;
    const float lowest = std::fmin(clip[0], std::fmin(clip[1], clip[2]));
    const float cMin = std::fmin(c[0], std::fmin(c[1], c[2]));
    const float rMin = cMin / lowest;
    // Blend to neutral only for highlights where every channel has substantial light (rMin = min(c) / lowest
    // approaching 1.0), as in blown white highlights. Saturated coloured light (red gels, stage lighting) has
    // only one or two channels near clip while the others are dark; blending those desaturates pure colour into
    // harsh pink/white.
    const float uMax = std::fmin(1.0f, (rMax - 0.9f) / 0.1f);
    const float uMin = std::fmax(0.0f, std::fmin(1.0f, (rMin - 0.5f) / 0.3f));
    const float u = uMax * uMin;
    const float t = u * u * (3.0f - 2.0f * u);
    if (!(t > 0.0f)) return;
    const float k[3] = {std::fmin(c[0], lowest), std::fmin(c[1], lowest), std::fmin(c[2], lowest)};
    // Lightness and two opponent axes (dcraw's trans matrix for three colours).
    const float a0 = 1.7320508f * (c[0] - c[1]), b0 = 2.0f * c[2] - c[0] - c[1];
    const float a1 = 1.7320508f * (k[0] - k[1]), b1 = 2.0f * k[2] - k[0] - k[1];
    const float s0 = a0 * a0 + b0 * b0;
    const float ratio = s0 > 0.0f ? std::sqrt((a1 * a1 + b1 * b1) / s0) : 1.0f;
    const float l = (c[0] + c[1] + c[2]) / 3.0f, a = a0 * ratio / 3.0f, b = b0 * ratio / 3.0f;
    const float blended[3] = {l + 0.8660254f * a - 0.5f * b, l - 0.8660254f * a - 0.5f * b, l + b};
    for (int i = 0; i < 3; ++i) c[i] += (blended[i] - c[i]) * t;
}

}  // namespace rawboy
