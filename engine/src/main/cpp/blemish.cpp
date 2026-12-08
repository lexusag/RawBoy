// Automatic blemish detection and unified multi-grid Poisson / Clone / Spot healing.
// Operates on the full-resolution linear Rec.2020 half-float image, with incremental tagged backups
// and dirty-rectangle reporting so adding/editing a stroke only touches its local neighbourhood.

#include "blemish.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>
#include <utility>

namespace rawboy {
namespace {

using Plane = std::vector<float>;

/** One pass of a box blur with the given radius along rows, then columns. */
void boxBlur(Plane& img, int w, int h, int radius) {
    if (radius < 1 || w < 1 || h < 1) return;
    Plane tmp(img.size());
    const float inv = 1.0f / (2 * radius + 1);
    for (int y = 0; y < h; ++y) {
        const float* in = img.data() + static_cast<size_t>(y) * w;
        float* out = tmp.data() + static_cast<size_t>(y) * w;
        float acc = 0;
        for (int i = -radius; i <= radius; ++i) acc += in[std::clamp(i, 0, w - 1)];
        for (int x = 0; x < w; ++x) {
            out[x] = acc * inv;
            acc += in[std::min(x + radius + 1, w - 1)] - in[std::max(x - radius, 0)];
        }
    }
    for (int x = 0; x < w; ++x) {
        float acc = 0;
        for (int i = -radius; i <= radius; ++i) acc += tmp[static_cast<size_t>(std::clamp(i, 0, h - 1)) * w + x];
        for (int y = 0; y < h; ++y) {
            img[static_cast<size_t>(y) * w + x] = acc * inv;
            acc += tmp[static_cast<size_t>(std::min(y + radius + 1, h - 1)) * w + x] -
                   tmp[static_cast<size_t>(std::max(y - radius, 0)) * w + x];
        }
    }
}

/** Gaussian approximated by three box blurs. */
Plane gaussian(const Plane& src, int w, int h, float sigma) {
    Plane out = src;
    if (sigma < 0.5f || w < 2 || h < 2) return out;
    const int radius = std::max(1, static_cast<int>(std::lround((std::sqrt(4.0f * sigma * sigma + 1.0f) - 1.0f) / 2.0f)));
    for (int i = 0; i < 3; ++i) boxBlur(out, w, h, radius);
    return out;
}

/** Bilinear sample of the skin mask at full-resolution position (x, y). */
float maskAt(const SkinMaskView& m, float x, float y, int fullW, int fullH) {
    if (!m.valid()) return 0.0f;
    const float fx = std::clamp(x / fullW * m.width - 0.5f, 0.0f, m.width - 1.0f);
    const float fy = std::clamp(y / fullH * m.height - 0.5f, 0.0f, m.height - 1.0f);
    const int x0 = std::min(static_cast<int>(fx), m.width - 2 < 0 ? 0 : m.width - 2);
    const int y0 = std::min(static_cast<int>(fy), m.height - 2 < 0 ? 0 : m.height - 2);
    const int x1 = std::min(x0 + 1, m.width - 1);
    const int y1 = std::min(y0 + 1, m.height - 1);
    const float tx = fx - x0, ty = fy - y0;
    auto v = [&](int xx, int yy) { return m.data[static_cast<size_t>(yy) * m.width + xx]; };
    return (v(x0, y0) * (1 - tx) + v(x1, y0) * tx) * (1 - ty) + (v(x0, y1) * (1 - tx) + v(x1, y1) * tx) * ty;
}

// ---- Polyline distance & capsule rasterization ----

/** Squared distance from point (px, py) to segment (ax, ay)-(bx, by). */
inline float pointSegmentDistSq(float px, float py, float ax, float ay, float bx, float by) {
    const float dx = bx - ax, dy = by - ay;
    const float lenSq = dx * dx + dy * dy;
    if (lenSq <= 1e-8f) {
        const float ex = px - ax, ey = py - ay;
        return ex * ex + ey * ey;
    }
    const float t = std::clamp(((px - ax) * dx + (py - ay) * dy) / lenSq, 0.0f, 1.0f);
    const float ex = px - (ax + t * dx);
    const float ey = py - (ay + t * dy);
    return ex * ex + ey * ey;
}

/**
 * Computes minimum Euclidean distance to [points] (flat x, y pairs) for every pixel in [bx0..bx0+pw) x [by0..by0+ph).
 * Pixels farther than [maxDist] from every segment are capped at [maxDist] + 1.
 */
Plane polylineDistanceField(const std::vector<float>& points, int bx0, int by0, int pw, int ph, float maxDist) {
    const float cap = maxDist + 1.0f;
    const float capSq = cap * cap;
    Plane distSq(static_cast<size_t>(pw) * ph, capSq);
    const size_t nPts = points.size() / 2;
    if (nPts == 0) return distSq;

    if (nPts == 1) {
        const float ax = points[0], ay = points[1];
        const int x0 = std::max(0, static_cast<int>(std::floor(ax - cap)) - bx0);
        const int x1 = std::min(pw - 1, static_cast<int>(std::ceil(ax + cap)) - bx0);
        const int y0 = std::max(0, static_cast<int>(std::floor(ay - cap)) - by0);
        const int y1 = std::min(ph - 1, static_cast<int>(std::ceil(ay + cap)) - by0);
        for (int y = y0; y <= y1; ++y) {
            const float py = static_cast<float>(by0 + y);
            const float ey = py - ay;
            const float ey2 = ey * ey;
            float* row = distSq.data() + static_cast<size_t>(y) * pw;
            for (int x = x0; x <= x1; ++x) {
                const float ex = static_cast<float>(bx0 + x) - ax;
                const float d2 = ex * ex + ey2;
                if (d2 < row[x]) row[x] = d2;
            }
        }
    } else {
        for (size_t s = 0; s + 1 < nPts; ++s) {
            const float ax = points[s * 2], ay = points[s * 2 + 1];
            const float bx = points[(s + 1) * 2], by = points[(s + 1) * 2 + 1];
            const int x0 = std::max(0, static_cast<int>(std::floor(std::min(ax, bx) - cap)) - bx0);
            const int x1 = std::min(pw - 1, static_cast<int>(std::ceil(std::max(ax, bx) + cap)) - bx0);
            const int y0 = std::max(0, static_cast<int>(std::floor(std::min(ay, by) - cap)) - by0);
            const int y1 = std::min(ph - 1, static_cast<int>(std::ceil(std::max(ay, by) + cap)) - by0);
            for (int y = y0; y <= y1; ++y) {
                const float py = static_cast<float>(by0 + y);
                float* row = distSq.data() + static_cast<size_t>(y) * pw;
                for (int x = x0; x <= x1; ++x) {
                    const float d2 = pointSegmentDistSq(static_cast<float>(bx0 + x), py, ax, ay, bx, by);
                    if (d2 < row[x]) row[x] = d2;
                }
            }
        }
    }

    for (float& v : distSq) v = std::sqrt(v);
    return distSq;
}

// ---- Multi-grid V-cycle Laplace solver on arbitrary 2D masks ----

struct GridLevel {
    int w = 0, h = 0;
    std::vector<uint8_t> mask;  // 1 = unknown interior, 0 = fixed Dirichlet boundary
    int interiorCount = 0;
};

/** One Red-Black Gauss-Seidel (or SOR with omega) sweep for (u_L + u_R + u_U + u_D - 4u) = b on mask == 1. */
void smoothRedBlack(Plane& u, const Plane& b, const GridLevel& g, float omega) {
    const int w = g.w, h = g.h;
    const uint8_t* m = g.mask.data();
    const bool hasB = !b.empty();
    for (int parity = 0; parity < 2; ++parity) {
        for (int y = 1; y < h - 1; ++y) {
            const size_t row = static_cast<size_t>(y) * w;
            int x = 1 + ((y + parity) & 1);
            for (; x < w - 1; x += 2) {
                const size_t i = row + x;
                if (!m[i]) continue;
                const float rhs = hasB ? b[i] : 0.0f;
                const float target = 0.25f * (u[i - 1] + u[i + 1] + u[i - w] + u[i + w] - rhs);
                u[i] += omega * (target - u[i]);
            }
        }
    }
}

/** Bilinear prolongation of coarse grid [c] added into fine interior cells [f] (mask == 1). */
void prolongAdd(const Plane& c, const GridLevel& gc, Plane& f, const GridLevel& gf) {
    const int fw = gf.w, fh = gf.h;
    const int cw = gc.w, ch = gc.h;
    const uint8_t* fm = gf.mask.data();
    for (int y = 1; y < fh - 1; ++y) {
        const float fy = (y - 0.5f) * 0.5f;
        const int y0 = std::clamp(static_cast<int>(std::floor(fy)), 0, ch - 1);
        const int y1 = std::min(y0 + 1, ch - 1);
        const float ty = std::clamp(fy - y0, 0.0f, 1.0f);
        const size_t crow0 = static_cast<size_t>(y0) * cw;
        const size_t crow1 = static_cast<size_t>(y1) * cw;
        const size_t frow = static_cast<size_t>(y) * fw;
        for (int x = 1; x < fw - 1; ++x) {
            const size_t fi = frow + x;
            if (!fm[fi]) continue;
            const float fx = (x - 0.5f) * 0.5f;
            const int x0 = std::clamp(static_cast<int>(std::floor(fx)), 0, cw - 1);
            const int x1 = std::min(x0 + 1, cw - 1);
            const float tx = std::clamp(fx - x0, 0.0f, 1.0f);
            const float top = c[crow0 + x0] * (1.0f - tx) + c[crow0 + x1] * tx;
            const float bot = c[crow1 + x0] * (1.0f - tx) + c[crow1 + x1] * tx;
            f[fi] += top * (1.0f - ty) + bot * ty;
        }
    }
}

/** Bilinear prolongation of coarse grid [c] overwriting fine interior cells [f] (for FMG init). */
void prolongSet(const Plane& c, const GridLevel& gc, Plane& f, const GridLevel& gf) {
    const int fw = gf.w, fh = gf.h;
    const int cw = gc.w, ch = gc.h;
    const uint8_t* fm = gf.mask.data();
    for (int y = 1; y < fh - 1; ++y) {
        const float fy = (y - 0.5f) * 0.5f;
        const int y0 = std::clamp(static_cast<int>(std::floor(fy)), 0, ch - 1);
        const int y1 = std::min(y0 + 1, ch - 1);
        const float ty = std::clamp(fy - y0, 0.0f, 1.0f);
        const size_t crow0 = static_cast<size_t>(y0) * cw;
        const size_t crow1 = static_cast<size_t>(y1) * cw;
        const size_t frow = static_cast<size_t>(y) * fw;
        for (int x = 1; x < fw - 1; ++x) {
            const size_t fi = frow + x;
            if (!fm[fi]) continue;
            const float fx = (x - 0.5f) * 0.5f;
            const int x0 = std::clamp(static_cast<int>(std::floor(fx)), 0, cw - 1);
            const int x1 = std::min(x0 + 1, cw - 1);
            const float tx = std::clamp(fx - x0, 0.0f, 1.0f);
            const float top = c[crow0 + x0] * (1.0f - tx) + c[crow0 + x1] * tx;
            const float bot = c[crow1 + x0] * (1.0f - tx) + c[crow1 + x1] * tx;
            f[fi] = top * (1.0f - ty) + bot * ty;
        }
    }
}

void vcycle(const std::vector<GridLevel>& levels, size_t lv, Plane& u, const Plane& b) {
    const GridLevel& g = levels[lv];
    if (lv + 1 >= levels.size() || g.interiorCount == 0) {
        // Coarsest grid: direct SOR converges tightly in very few sweeps.
        for (int it = 0; it < 40; ++it) smoothRedBlack(u, b, g, 1.65f);
        return;
    }

    for (int it = 0; it < 3; ++it) smoothRedBlack(u, b, g, 1.0f);

    // Restrict residual r = b - A*u to coarse interior cells, scaled by 4 for h -> 2h.
    const GridLevel& gc = levels[lv + 1];
    Plane bc(static_cast<size_t>(gc.w) * gc.h, 0.0f);
    const int fw = g.w, fh = g.h;
    const uint8_t* fm = g.mask.data();
    const bool hasB = !b.empty();
    for (int cy = 1; cy < gc.h - 1; ++cy) {
        for (int cx = 1; cx < gc.w - 1; ++cx) {
            const size_t ci = static_cast<size_t>(cy) * gc.w + cx;
            if (!gc.mask[ci]) continue;
            float sum = 0.0f;
            int cnt = 0;
            for (int dy = 0; dy < 2; ++dy) {
                const int fy = std::min(cy * 2 + dy, fh - 2);
                for (int dx = 0; dx < 2; ++dx) {
                    const int fx = std::min(cx * 2 + dx, fw - 2);
                    const size_t fi = static_cast<size_t>(fy) * fw + fx;
                    if (!fm[fi]) continue;
                    const float rhs = hasB ? b[fi] : 0.0f;
                    const float lap = u[fi - 1] + u[fi + 1] + u[fi - fw] + u[fi + fw] - 4.0f * u[fi];
                    sum += (rhs - lap);
                    ++cnt;
                }
            }
            if (cnt > 0) bc[ci] = 4.0f * (sum / static_cast<float>(cnt));
        }
    }

    Plane ec(static_cast<size_t>(gc.w) * gc.h, 0.0f);
    vcycle(levels, lv + 1, ec, bc);
    prolongAdd(ec, gc, u, g);

    for (int it = 0; it < 3; ++it) smoothRedBlack(u, b, g, 1.0f);
}

/**
 * Solves the homogeneous Laplace equation (Delta u = 0) on [mask == 1], keeping [mask == 0] fixed at its
 * initial Dirichlet boundary values in [u]. Uses Full Multi-Grid initialization + V-cycles for O(N) convergence
 * regardless of stroke radius or shape.
 */
void solveLaplaceMultigrid(Plane& u, const std::vector<uint8_t>& mask, int w, int h) {
    GridLevel base;
    base.w = w;
    base.h = h;
    base.mask = mask;
    // Outer 1-pixel frame must always be fixed boundary so 4-neighbour indexing stays strictly in bounds.
    for (int x = 0; x < w; ++x) {
        base.mask[x] = 0;
        base.mask[static_cast<size_t>(h - 1) * w + x] = 0;
    }
    for (int y = 0; y < h; ++y) {
        base.mask[static_cast<size_t>(y) * w] = 0;
        base.mask[static_cast<size_t>(y) * w + (w - 1)] = 0;
    }
    int count = 0;
    for (uint8_t v : base.mask) count += v;
    base.interiorCount = count;
    if (count == 0) return;

    // Build grid pyramid.
    std::vector<GridLevel> levels;
    levels.push_back(std::move(base));
    while (levels.back().w > 6 && levels.back().h > 6) {
        const GridLevel& f = levels.back();
        GridLevel c;
        c.w = (f.w + 1) / 2;
        c.h = (f.h + 1) / 2;
        c.mask.assign(static_cast<size_t>(c.w) * c.h, 0);
        int cCount = 0;
        for (int cy = 1; cy < c.h - 1; ++cy) {
            for (int cx = 1; cx < c.w - 1; ++cx) {
                bool allInterior = true;
                for (int dy = 0; dy < 2 && allInterior; ++dy) {
                    const int fy = std::min(cy * 2 + dy, f.h - 1);
                    for (int dx = 0; dx < 2; ++dx) {
                        const int fx = std::min(cx * 2 + dx, f.w - 1);
                        if (!f.mask[static_cast<size_t>(fy) * f.w + fx]) {
                            allInterior = false;
                            break;
                        }
                    }
                }
                if (allInterior) {
                    c.mask[static_cast<size_t>(cy) * c.w + cx] = 1;
                    ++cCount;
                }
            }
        }
        c.interiorCount = cCount;
        if (cCount == 0) break;
        levels.push_back(std::move(c));
    }

    // Build boundary-restricted coarse values for FMG coarse-to-fine initialization.
    std::vector<Plane> coarseU(levels.size());
    coarseU[0] = u;
    for (size_t lv = 1; lv < levels.size(); ++lv) {
        const GridLevel& f = levels[lv - 1];
        const GridLevel& c = levels[lv];
        coarseU[lv].assign(static_cast<size_t>(c.w) * c.h, 0.0f);
        double bSum = 0.0;
        int bCnt = 0;
        for (int cy = 0; cy < c.h; ++cy) {
            for (int cx = 0; cx < c.w; ++cx) {
                const size_t ci = static_cast<size_t>(cy) * c.w + cx;
                if (c.mask[ci]) continue;
                double sum = 0.0;
                int cnt = 0;
                for (int dy = 0; dy < 2; ++dy) {
                    const int fy = std::min(cy * 2 + dy, f.h - 1);
                    for (int dx = 0; dx < 2; ++dx) {
                        const int fx = std::min(cx * 2 + dx, f.w - 1);
                        const size_t fi = static_cast<size_t>(fy) * f.w + fx;
                        if (!f.mask[fi]) {
                            sum += coarseU[lv - 1][fi];
                            ++cnt;
                        }
                    }
                }
                const float val = cnt > 0 ? static_cast<float>(sum / cnt) : 0.0f;
                coarseU[lv][ci] = val;
                if (cnt > 0) {
                    bSum += val;
                    ++bCnt;
                }
            }
        }
        const float meanB = bCnt > 0 ? static_cast<float>(bSum / bCnt) : 0.0f;
        for (size_t i = 0; i < coarseU[lv].size(); ++i)
            if (c.mask[i]) coarseU[lv][i] = meanB;
    }

    // Initialize interior of level 0 with mean of its adjacent boundary ring.
    {
        const GridLevel& g0 = levels[0];
        double bSum = 0.0;
        int bCnt = 0;
        for (int y = 1; y < h - 1; ++y) {
            for (int x = 1; x < w - 1; ++x) {
                const size_t i = static_cast<size_t>(y) * w + x;
                if (g0.mask[i]) continue;
                if (g0.mask[i - 1] || g0.mask[i + 1] || g0.mask[i - w] || g0.mask[i + w]) {
                    bSum += u[i];
                    ++bCnt;
                }
            }
        }
        const float meanB = bCnt > 0 ? static_cast<float>(bSum / bCnt) : 0.0f;
        for (size_t i = 0; i < u.size(); ++i)
            if (g0.mask[i]) u[i] = meanB;
    }

    // Coarse-to-fine FMG solve, then 6 V-cycles on level 0.
    const Plane emptyB;
    if (levels.size() > 1) {
        const size_t top = levels.size() - 1;
        for (int it = 0; it < 40; ++it) smoothRedBlack(coarseU[top], emptyB, levels[top], 1.65f);
        for (size_t lv = top; lv > 0; --lv) {
            Plane& dst = (lv == 1) ? u : coarseU[lv - 1];
            prolongSet(coarseU[lv], levels[lv], dst, levels[lv - 1]);
            for (int it = 0; it < 3; ++it) smoothRedBlack(dst, emptyB, levels[lv - 1], 1.0f);
        }
    }

    for (int cyc = 0; cyc < 6; ++cyc) vcycle(levels, 0, u, emptyB);

    // Small spots and thin polylines collapse the coarse pyramid early (levels.size() <= 2): finish with
    // over-relaxed SOR sweeps until tight convergence; deeper pyramids get a short polish near curved edges.
    if (levels.size() <= 2) {
        const GridLevel& g0 = levels[0];
        const int w0 = g0.w, h0 = g0.h;
        const uint8_t* m0 = g0.mask.data();
        const float omega = 1.65f;
        for (int it = 0; it < 60; ++it) {
            float maxDelta = 0.0f;
            for (int parity = 0; parity < 2; ++parity) {
                for (int y = 1; y < h0 - 1; ++y) {
                    const size_t row = static_cast<size_t>(y) * w0;
                    for (int x = 1 + ((y + parity) & 1); x < w0 - 1; x += 2) {
                        const size_t i = row + x;
                        if (!m0[i]) continue;
                        const float target = 0.25f * (u[i - 1] + u[i + 1] + u[i - w0] + u[i + w0]);
                        const float delta = omega * (target - u[i]);
                        u[i] += delta;
                        maxDelta = std::max(maxDelta, std::fabs(delta));
                    }
                }
            }
            if (maxDelta < 2e-4f) break;
        }
    } else {
        for (int it = 0; it < 4; ++it) smoothRedBlack(u, emptyB, levels[0], 1.4f);
    }
}

// ---- Smart Auto-Source Finder (unified across the entire stroke) ----

struct DonorOffset {
    int dx = 0;
    int dy = 0;
    bool valid = false;
};

/**
 * Finds the best single translation offset (dx, dy) in full-res pixels for an entire polyline stroke.
 * Searches multi-ring spiral offsets on a downscaled grid, rejecting self-overlap, out-of-bounds,
 * and non-skin donors when the stroke sits on skin. Scores boundary continuity + interior smoothness.
 */
DonorOffset findSmartDonor(const DecodedImage& img, const HealPolyStroke& stroke, const SkinMaskView& skin) {
    const int W = img.width, H = img.height;
    const size_t nPts = stroke.points.size() / 2;
    if (nPts == 0 || W < 4 || H < 4) return {};

    const float R = std::max(2.0f, stroke.radius);
    float minX = stroke.points[0], maxX = stroke.points[0];
    float minY = stroke.points[1], maxY = stroke.points[1];
    for (size_t i = 1; i < nPts; ++i) {
        minX = std::min(minX, stroke.points[i * 2]);
        maxX = std::max(maxX, stroke.points[i * 2]);
        minY = std::min(minY, stroke.points[i * 2 + 1]);
        maxY = std::max(maxY, stroke.points[i * 2 + 1]);
    }
    const float spanX = maxX - minX, spanY = maxY - minY;
    const float shortSpan = std::min(spanX, spanY);

    // Coarse grid where the brush diameter is ~8-12 px (keeps search < 3 ms even for huge strokes).
    const int step = std::max(1, static_cast<int>(std::lround(R / 5.0f)));
    const float ringWidth = std::max(static_cast<float>(step) * 2.0f, R * 0.45f);
    const float pad = R + ringWidth + step;
    const int bx0 = std::max(0, static_cast<int>(std::floor(minX - pad)));
    const int by0 = std::max(0, static_cast<int>(std::floor(minY - pad)));
    const int bx1 = std::min(W, static_cast<int>(std::ceil(maxX + pad)) + 1);
    const int by1 = std::min(H, static_cast<int>(std::ceil(maxY + pad)) + 1);
    const int cw = std::max(1, (bx1 - bx0 + step - 1) / step);
    const int ch = std::max(1, (by1 - by0 + step - 1) / step);

    // Sample core and boundary ring points in full-res coordinates.
    struct SamplePt {
        int x, y;
        float lum, red;
    };
    std::vector<SamplePt> corePts;
    std::vector<SamplePt> ringPts;
    std::vector<uint8_t> coreGrid(static_cast<size_t>(cw) * ch, 0);

    auto readFeatures = [&](int x, int y, float& lum, float& red) {
        const int cx = std::clamp(x, 0, W - 1);
        const int cy = std::clamp(y, 0, H - 1);
        const uint16_t* p = img.rgb.data() + (static_cast<size_t>(cy) * W + cx) * 3;
        const float r = std::max(halfToFloat(p[0]), 1e-5f);
        const float g = std::max(halfToFloat(p[1]), 1e-5f);
        const float b = std::max(halfToFloat(p[2]), 1e-5f);
        const float yv = std::max(0.2627f * r + 0.6780f * g + 0.0593f * b, 1e-5f);
        lum = std::log(yv);
        red = std::log(r / g);
    };

    double targetSkinSum = 0.0;
    for (int gy = 0; gy < ch; ++gy) {
        const int py = std::min(H - 1, by0 + gy * step + step / 2);
        for (int gx = 0; gx < cw; ++gx) {
            const int px = std::min(W - 1, bx0 + gx * step + step / 2);
            float minD2 = 1e30f;
            if (nPts == 1) {
                const float ex = px - stroke.points[0], ey = py - stroke.points[1];
                minD2 = ex * ex + ey * ey;
            } else {
                for (size_t s = 0; s + 1 < nPts; ++s) {
                    const float d2 = pointSegmentDistSq(static_cast<float>(px), static_cast<float>(py),
                                                        stroke.points[s * 2], stroke.points[s * 2 + 1],
                                                        stroke.points[(s + 1) * 2], stroke.points[(s + 1) * 2 + 1]);
                    if (d2 < minD2) minD2 = d2;
                }
            }
            const float d = std::sqrt(minD2);
            if (d < R) {
                float lum, red;
                readFeatures(px, py, lum, red);
                corePts.push_back({px, py, lum, red});
                coreGrid[static_cast<size_t>(gy) * cw + gx] = 1;
                if (skin.valid()) targetSkinSum += maskAt(skin, static_cast<float>(px), static_cast<float>(py), W, H);
            } else if (d < R + ringWidth) {
                float lum, red;
                readFeatures(px, py, lum, red);
                ringPts.push_back({px, py, lum, red});
                coreGrid[static_cast<size_t>(gy) * cw + gx] = 2;  // high-pass guard band around the stroke
            }
        }
    }
    if (corePts.empty()) return {};

    // Downsample point lists if the stroke is very long so candidate evaluation stays fast (< 250 samples each).
    auto thin = [](std::vector<SamplePt>& pts, size_t maxN) {
        if (pts.size() <= maxN) return;
        std::vector<SamplePt> out;
        out.reserve(maxN);
        const double stride = static_cast<double>(pts.size()) / maxN;
        for (size_t i = 0; i < maxN; ++i) out.push_back(pts[static_cast<size_t>(i * stride)]);
        pts.swap(out);
    };
    const bool onSkin = skin.valid() && (targetSkinSum / corePts.size()) > 0.55;
    thin(corePts, 200);
    thin(ringPts, 200);

    double targetRingL = 0.0, targetRingR = 0.0;
    for (const auto& p : ringPts) {
        targetRingL += p.lum;
        targetRingR += p.red;
    }
    if (!ringPts.empty()) {
        targetRingL /= ringPts.size();
        targetRingR /= ringPts.size();
    }

    const bool isClone = stroke.mode == HealMode::Clone;
    // Candidate ring distances: Heal/Spot prefers close clean skin (outside the high-pass guard band) so pore scale & focus match.
    const float baseReach = std::max(R * 2.5f, shortSpan * 0.6f + R * 1.9f);
    const std::array<float, 5> rings =
        isClone ? std::array<float, 5>{std::max(R * 2.0f + 2.0f, 4.0f),
                                       R * 2.8f + 3.0f,
                                       std::max(R * 4.0f + 4.0f, baseReach),
                                       std::max(R * 5.8f + 6.0f, baseReach * 1.45f),
                                       std::max(R * 8.0f + 8.0f, baseReach * 2.0f)}
                : std::array<float, 5>{std::max(R * 2.5f + 2.0f, 5.0f),
                                       std::max(R * 3.3f + 2.0f, baseReach * 0.95f),
                                       std::max(R * 4.2f + 3.0f, baseReach * 1.2f),
                                       std::max(R * 5.4f + 4.0f, baseReach * 1.55f),
                                       std::max(R * 7.0f + 6.0f, baseReach * 2.0f)};
    const float maxSearch = rings.back();
    // High-pass surround offset for local texture cleanliness: linear shading ramps cancel to 0 while blemishes/edges stand out.
    const int hpOff = std::clamp(static_cast<int>(std::lround(R * 0.3f)), 2, 16);

    auto evaluate = [&](int dx, int dy) -> float {
        int oob = 0;
        int overlap = 0;
        int guardHit = 0;
        double skinSum = 0.0;
        double sumL = 0.0, sumR = 0.0;
        double hpSumL = 0.0, hpSumL2 = 0.0;
        double hpSumR = 0.0, hpSumR2 = 0.0;
        for (const auto& p : corePts) {
            const int sx = p.x + dx, sy = p.y + dy;
            if (sx < 0 || sy < 0 || sx >= W || sy >= H) {
                ++oob;
                continue;
            }
            const int gx = (sx - bx0) / step;
            const int gy = (sy - by0) / step;
            if (gx >= 0 && gx < cw && gy >= 0 && gy < ch) {
                const uint8_t cell = coreGrid[static_cast<size_t>(gy) * cw + gx];
                if (cell == 1) ++overlap;
                else if (cell == 2) ++guardHit;
            }
            if (onSkin) skinSum += maskAt(skin, static_cast<float>(sx), static_cast<float>(sy), W, H);
            float lum, red;
            readFeatures(sx, sy, lum, red);
            sumL += lum;
            sumR += red;
            float lL, rL, lR, rR, lU, rU, lD, rD;
            readFeatures(sx - hpOff, sy, lL, rL);
            readFeatures(sx + hpOff, sy, lR, rR);
            readFeatures(sx, sy - hpOff, lU, rU);
            readFeatures(sx, sy + hpOff, lD, rD);
            const double hfL = lum - 0.25 * (lL + lR + lU + lD);
            const double hfR = red - 0.25 * (rL + rR + rU + rD);
            hpSumL += hfL;
            hpSumL2 += hfL * hfL;
            hpSumR += hfR;
            hpSumR2 += hfR * hfR;
        }
        const int validCore = static_cast<int>(corePts.size()) - oob;
        if (validCore <= 0 || oob * 8 > static_cast<int>(corePts.size())) return 1e30f;
        if ((!isClone && (overlap > 0 || guardHit > 0)) || overlap * 7 > static_cast<int>(corePts.size())) return 1e30f;
        if (onSkin && (skinSum / validCore) < 0.45) return 1e30f;         // stay on skin when healing skin

        const double meanCoreL = sumL / validCore;
        const double meanCoreR = sumR / validCore;
        const double meanHpL = hpSumL / validCore;
        const double meanHpR = hpSumR / validCore;
        const double varHpL = std::max(0.0, hpSumL2 / validCore - meanHpL * meanHpL);
        const double varHpR = std::max(0.0, hpSumR2 / validCore - meanHpR * meanHpR);
        const double interiorRoughness = std::sqrt(varHpL) + 0.5 * std::sqrt(varHpR);

        const double dist = std::hypot(static_cast<double>(dx), static_cast<double>(dy));
        if (!isClone) {
            // High-pass Heal solves tone harmonically from the target boundary, so pick the cleanest nearby texture
            // with similar brightness/colour (so grain & pore scale match) without penalizing smooth curved shading.
            const double toneDiff = std::fabs(meanCoreL - targetRingL) + 0.5 * std::fabs(meanCoreR - targetRingR);
            const double distPen = 0.08 * (dist / std::max(1.0f, maxSearch));
            return static_cast<float>(interiorRoughness + 0.45 * toneDiff + distPen);
        }

        // Clone mode: boundary ring continuity aligns crossing edges/contours and matches surrounding tone.
        double ringErr = 0.0;
        double donorRingL = 0.0, donorRingR = 0.0;
        int ringValid = 0;
        std::vector<std::pair<float, float>> dRing;
        dRing.reserve(ringPts.size());
        for (const auto& p : ringPts) {
            const int sx = p.x + dx, sy = p.y + dy;
            if (sx < 0 || sy < 0 || sx >= W || sy >= H) {
                dRing.push_back({0.0f, 0.0f});
                continue;
            }
            float lum, red;
            readFeatures(sx, sy, lum, red);
            dRing.push_back({lum, red});
            donorRingL += lum;
            donorRingR += red;
            ++ringValid;
        }
        double toneDiff = 0.0;
        if (ringValid > 0) {
            donorRingL /= ringValid;
            donorRingR /= ringValid;
            toneDiff = std::fabs(donorRingL - targetRingL) + 0.7 * std::fabs(donorRingR - targetRingR);
            double sq = 0.0;
            for (size_t i = 0; i < ringPts.size(); ++i) {
                const int sx = ringPts[i].x + dx, sy = ringPts[i].y + dy;
                if (sx < 0 || sy < 0 || sx >= W || sy >= H) continue;
                const double dl = dRing[i].first - ringPts[i].lum;
                const double dr = dRing[i].second - ringPts[i].red;
                sq += dl * dl + 0.5 * dr * dr;
            }
            ringErr = std::sqrt(sq / ringValid);
        }

        const double distPen = 0.02 * (dist / std::max(1.0f, maxSearch));
        return static_cast<float>(ringErr + 0.65 * interiorRoughness + 1.0 * toneDiff + distPen);
    };

    DonorOffset best;
    float bestCost = 1e29f;
    constexpr int kAngles = 24;
    for (size_t ri = 0; ri < rings.size(); ++ri) {
        const float reach = rings[ri];
        const double angleOffset = (ri & 1) ? (3.1415926535 / kAngles) : 0.0;
        for (int a = 0; a < kAngles; ++a) {
            const double ang = angleOffset + a * (6.28318530718 / kAngles);
            const int dx = static_cast<int>(std::lround(std::cos(ang) * reach));
            const int dy = static_cast<int>(std::lround(std::sin(ang) * reach));
            const float cost = evaluate(dx, dy);
            if (cost < bestCost) {
                bestCost = cost;
                best = {dx, dy, true};
            }
        }
    }

    // Local refinement around the best coarse offset to align crossing edges cleanly.
    if (best.valid) {
        int rad = std::max(2, step * 2);
        while (rad >= 1) {
            const int cx = best.dx, cy = best.dy;
            for (int oy = -1; oy <= 1; ++oy) {
                for (int ox = -1; ox <= 1; ++ox) {
                    if (ox == 0 && oy == 0) continue;
                    const float cost = evaluate(cx + ox * rad, cy + oy * rad);
                    if (cost < bestCost) {
                        bestCost = cost;
                        best = {cx + ox * rad, cy + oy * rad, true};
                    }
                }
            }
            rad /= 2;
        }
    }
    return best;
}

// ---- Unified Stroke Execution ----

/**
 * Heal/Spot mode's high-pass sigma for a stroke of radius [R]. Matches the pre-overhaul 0.3 R high-pass scale while
 * capping at 32 px so a maximum-size click (5% of the long side) stays bounded in memory; detail above ~32 px is tone,
 * which the harmonic fill replaces anyway.
 */
inline float spotSigma(float R) { return std::clamp(R * 0.3f, 1.5f, 32.0f); }

/** Relief mode's band: luminance detail between these Gaussian sigmas is the bump's light and shade. */
inline float reliefFine(float R) { return R * 0.12f; }
inline float reliefWide(float R) { return std::clamp(R, 2.0f, 32.0f); }
/** Share of the band Relief mode takes out: all of it read as retouched (no skin relief left at all). */
constexpr float kReliefAmount = 0.8f;

/**
 * Applies a single unified polyline stroke in place, recording its original pixels in [backups].
 * Returns the modified full-resolution rectangle and the resolved source anchor (srcX, srcY).
 */
HealRect applyUnifiedStroke(DecodedImage& img, const HealPolyStroke& stroke, const SkinMaskView& skin, uint64_t tag,
                            std::vector<HealBackup>& backups, float& outSrcX, float& outSrcY) {
    const int W = img.width, H = img.height;
    const size_t nPts = stroke.points.size() / 2;
    if (W <= 0 || H <= 0 || nPts == 0 || stroke.opacity <= 1e-4f) {
        outSrcX = stroke.hasSource ? stroke.srcX : (nPts > 0 ? stroke.points[0] : 0.0f);
        outSrcY = stroke.hasSource ? stroke.srcY : (nPts > 0 ? stroke.points[1] : 0.0f);
        return {};
    }

    const float R = std::max(2.0f, stroke.radius);
    const float opacity = std::clamp(stroke.opacity, 0.0f, 1.0f);
    const float feather = std::clamp(stroke.feather, 0.0f, 1.0f);
    const float sigma = spotSigma(R);

    // Resolve single coherent donor offset for the entire stroke.
    int dx = 0, dy = 0;
    bool hasDonor = false;
    if (stroke.hasSource) {
        dx = static_cast<int>(std::lround(stroke.srcX - stroke.points[0]));
        dy = static_cast<int>(std::lround(stroke.srcY - stroke.points[1]));
        hasDonor = true;
    } else if (stroke.mode != HealMode::Relief) {
        const DonorOffset found = findSmartDonor(img, stroke, skin);
        if (found.valid) {
            dx = found.dx;
            dy = found.dy;
            hasDonor = true;
        }
    }
    outSrcX = std::clamp(stroke.points[0] + dx, 0.0f, static_cast<float>(W - 1));
    outSrcY = std::clamp(stroke.points[1] + dy, 0.0f, static_cast<float>(H - 1));

    // Tight bounding box of the stroke.
    float minX = stroke.points[0], maxX = stroke.points[0];
    float minY = stroke.points[1], maxY = stroke.points[1];
    for (size_t i = 1; i < nPts; ++i) {
        minX = std::min(minX, stroke.points[i * 2]);
        maxX = std::max(maxX, stroke.points[i * 2]);
        minY = std::min(minY, stroke.points[i * 2 + 1]);
        maxY = std::max(maxY, stroke.points[i * 2 + 1]);
    }

    // Extra padding: 3 pixels for Poisson boundary (and 3*sigma for Heal/Spot high-pass blur).
    const bool isHighPassHeal = stroke.mode == HealMode::Heal || stroke.mode == HealMode::Spot;
    const int pad = isHighPassHeal                      ? (static_cast<int>(std::ceil(R + 3.0f * sigma)) + 3)
                    : (stroke.mode == HealMode::Relief) ? (static_cast<int>(std::ceil(R + 3.0f * reliefWide(R))) + 3)
                                                        : (static_cast<int>(std::ceil(R)) + 4);
    const int bx0 = static_cast<int>(std::floor(minX)) - pad;
    const int by0 = static_cast<int>(std::floor(minY)) - pad;
    const int bx1 = static_cast<int>(std::ceil(maxX)) + pad + 1;
    const int by1 = static_cast<int>(std::ceil(maxY)) + pad + 1;
    const int pw = bx1 - bx0;
    const int ph = by1 - by0;
    const size_t cells = static_cast<size_t>(pw) * ph;

    // Clamped backup rect strictly inside [0..W) x [0..H).
    const int ix0 = std::max(0, bx0), iy0 = std::max(0, by0);
    const int ix1 = std::min(W, bx1), iy1 = std::min(H, by1);
    if (ix1 <= ix0 || iy1 <= iy0) return {};

    // Save exact backup of the affected image rectangle before modifying.
    HealBackup backup{ix0, iy0, ix1 - ix0, iy1 - iy0, {}, tag, outSrcX, outSrcY};
    backup.pixels.resize(static_cast<size_t>(backup.width) * backup.height * 3);
    for (int y = 0; y < backup.height; ++y) {
        std::copy_n(img.rgb.data() + (static_cast<size_t>(iy0 + y) * W + ix0) * 3,
                    static_cast<size_t>(backup.width) * 3,
                    backup.pixels.data() + static_cast<size_t>(y) * backup.width * 3);
    }

    // Exact signed distance to the whole polyline inside the patch.
    const Plane dist = polylineDistanceField(stroke.points, bx0, by0, pw, ph, R + 2.0f);

    // ---- Mode: Relief (flatten a shadowed bump's light and shade, keep its colour and finest grain) ----
    if (stroke.mode == HealMode::Relief) {
        Plane L(cells);
        for (int y = 0; y < ph; ++y) {
            const int sy = std::clamp(by0 + y, 0, H - 1);
            for (int x = 0; x < pw; ++x) {
                const int sx = std::clamp(bx0 + x, 0, W - 1);
                const uint16_t* p = img.rgb.data() + (static_cast<size_t>(sy) * W + sx) * 3;
                const float Y = 0.2627f * halfToFloat(p[0]) + 0.6780f * halfToFloat(p[1]) + 0.0593f * halfToFloat(p[2]);
                L[static_cast<size_t>(y) * pw + x] = std::log(std::max(Y, 1e-5f));
            }
        }
        // [gaussian]'s smallest blur is sigma ~1.4 (three radius-1 boxes), more than a small bump's own highlight:
        // below sigma 1 the grain kept is the pixels themselves.
        const Plane fine = reliefFine(R) < 1.0f ? L : gaussian(L, pw, ph, reliefFine(R));
        const Plane wide = gaussian(L, pw, ph, reliefWide(R));
        const float fade = std::max(0.75f, feather * 0.5f * R);
        for (int y = iy0; y < iy1; ++y) {
            const int py = y - by0;
            for (int x = ix0; x < ix1; ++x) {
                const int px = x - bx0;
                const size_t i = static_cast<size_t>(py) * pw + px;
                const float d = dist[i];
                if (d >= R) continue;
                float a = std::clamp((R - d) / fade, 0.0f, 1.0f);
                a = a * a * (3.0f - 2.0f * a) * opacity;
                // One gain for all three channels: the colour stays, only the shading goes.
                const float gain = std::exp(-kReliefAmount * a * (fine[i] - wide[i]));
                const size_t dstOff = (static_cast<size_t>(y) * W + x) * 3;
                for (int c = 0; c < 3; ++c) img.rgb[dstOff + c] = floatToHalf(halfToFloat(img.rgb[dstOff + c]) * gain);
            }
        }
        backups.push_back(std::move(backup));
        return {ix0, iy0, ix1 - ix0, iy1 - iy0};
    }

    // ---- Mode: Clone (direct feathered linear-RGB copy, zero edge bleed) ----
    if (stroke.mode == HealMode::Clone) {
        if (!hasDonor) {
            backups.push_back(std::move(backup));
            return {ix0, iy0, ix1 - ix0, iy1 - iy0};
        }
        const float fade = std::max(0.75f, feather * R);
        for (int y = iy0; y < iy1; ++y) {
            const int py = y - by0;
            for (int x = ix0; x < ix1; ++x) {
                const int px = x - bx0;
                const float d = dist[static_cast<size_t>(py) * pw + px];
                if (d >= R) continue;
                float a = std::clamp((R - d) / fade, 0.0f, 1.0f);
                a = a * a * (3.0f - 2.0f * a) * opacity;
                const int sx = std::clamp(x + dx, 0, W - 1);
                const int sy = std::clamp(y + dy, 0, H - 1);
                const size_t srcOff = (static_cast<size_t>(sy) * W + sx) * 3;
                const size_t dstOff = (static_cast<size_t>(y) * W + x) * 3;
                // Read from backup when source overlaps backup rect (prevents recursive self-smear).
                const uint16_t* sp = img.rgb.data() + srcOff;
                if (sx >= ix0 && sx < ix1 && sy >= iy0 && sy < iy1) {
                    sp = backup.pixels.data() + (static_cast<size_t>(sy - iy0) * backup.width + (sx - ix0)) * 3;
                }
                const uint16_t* tp = backup.pixels.data() + (static_cast<size_t>(y - iy0) * backup.width + (x - ix0)) * 3;
                for (int c = 0; c < 3; ++c) {
                    const float tv = halfToFloat(tp[c]);
                    const float sv = halfToFloat(sp[c]);
                    img.rgb[dstOff + c] = floatToHalf(tv + a * (sv - tv));
                }
            }
        }
        backups.push_back(std::move(backup));
        return {ix0, iy0, ix1 - ix0, iy1 - iy0};
    }

    // ---- Modes: Heal (full-gradient Poisson) & Spot (high-pass texture + harmonic tone) ----
    // Helper to load log-RGB patch at shifted origin (ox, oy) with clamped borders.
    auto loadLog = [&](int ox, int oy) {
        std::array<Plane, 3> L = {Plane(cells), Plane(cells), Plane(cells)};
        for (int y = 0; y < ph; ++y) {
            const int sy = std::clamp(oy + y, 0, H - 1);
            for (int x = 0; x < pw; ++x) {
                const int sx = std::clamp(ox + x, 0, W - 1);
                const size_t src = (static_cast<size_t>(sy) * W + sx) * 3;
                const size_t i = static_cast<size_t>(y) * pw + x;
                for (int c = 0; c < 3; ++c) L[c][i] = std::log(std::max(halfToFloat(img.rgb[src + c]), 1e-5f));
            }
        }
        return L;
    };

    const std::array<Plane, 3> T = loadLog(bx0, by0);
    std::array<Plane, 3> D;
    if (!hasDonor) {
        for (int c = 0; c < 3; ++c) D[c].assign(cells, 0.0f);
    } else {
        // Heal & Spot: high-pass donor detail D = S - gauss(S, sigma), f = D + u, Delta(u) = 0, u|_boundary = T - D.
        // Transplants donor micro-texture/grain while harmonically matching surrounding tone so donor shading never bleeds in.
        const std::array<Plane, 3> S = loadLog(bx0 + dx, by0 + dy);
        for (int c = 0; c < 3; ++c) {
            const Plane low = gaussian(S[c], pw, ph, sigma);
            D[c].resize(cells);
            for (size_t i = 0; i < cells; ++i) D[c][i] = S[c][i] - low[i];
        }
    }

    // Build interior unknown mask (d < R, strictly inside the 1-px outer frame).
    std::vector<uint8_t> interiorMask(cells, 0);
    for (int y = 1; y < ph - 1; ++y) {
        for (int x = 1; x < pw - 1; ++x) {
            const size_t i = static_cast<size_t>(y) * pw + x;
            if (dist[i] < R) interiorMask[i] = 1;
        }
    }

    // Solve homogeneous Laplace Delta(u) = 0 per channel with u = T - D on the in-image boundary.
    // Out-of-image boundary cells take the mean of the real in-image boundary ring so a blemish sitting
    // right on the photo edge never gets replicated onto the Dirichlet boundary.
    std::array<Plane, 3> U;
    for (int c = 0; c < 3; ++c) {
        U[c].resize(cells);
        double realSum = 0.0;
        int realCnt = 0;
        for (int y = 0; y < ph; ++y) {
            const int iy = by0 + y;
            const bool inY = iy >= 0 && iy < H;
            for (int x = 0; x < pw; ++x) {
                const int ix = bx0 + x;
                const size_t i = static_cast<size_t>(y) * pw + x;
                const float val = T[c][i] - D[c][i];
                U[c][i] = val;
                if (inY && ix >= 0 && ix < W && !interiorMask[i] && dist[i] < R + 2.5f) {
                    realSum += val;
                    ++realCnt;
                }
            }
        }
        if (realCnt > 0) {
            const float realMean = static_cast<float>(realSum / realCnt);
            for (int y = 0; y < ph; ++y) {
                const int iy = by0 + y;
                const bool inY = iy >= 0 && iy < H;
                for (int x = 0; x < pw; ++x) {
                    const int ix = bx0 + x;
                    if (!inY || ix < 0 || ix >= W) U[c][static_cast<size_t>(y) * pw + x] = realMean;
                }
            }
        }
        solveLaplaceMultigrid(U[c], interiorMask, pw, ph);
    }

    // Composite healed log pixels f = D + U over target T with smoothstep feather * opacity.
    const float fade = std::max(0.75f, feather * 0.5f * R);
    for (int y = iy0; y < iy1; ++y) {
        const int py = y - by0;
        for (int x = ix0; x < ix1; ++x) {
            const int px = x - bx0;
            const size_t i = static_cast<size_t>(py) * pw + px;
            const float d = dist[i];
            if (d >= R) continue;
            float a = std::clamp((R - d) / fade, 0.0f, 1.0f);
            a = a * a * (3.0f - 2.0f * a) * opacity;
            const size_t dstOff = (static_cast<size_t>(y) * W + x) * 3;
            for (int c = 0; c < 3; ++c) {
                const float fVal = D[c][i] + U[c][i];
                img.rgb[dstOff + c] = floatToHalf(std::exp(T[c][i] + a * (fVal - T[c][i])));
            }
        }
    }

    backups.push_back(std::move(backup));
    return {ix0, iy0, ix1 - ix0, iy1 - iy0};
}

// ---- FNV-1a 64-bit hashing for incremental sync tags ----

inline void hashBytes(uint64_t& h, const void* ptr, size_t n) {
    const auto* p = static_cast<const uint8_t*>(ptr);
    for (size_t i = 0; i < n; ++i) {
        h ^= p[i];
        h *= 1099511628211ULL;
    }
}

inline void hashFloat(uint64_t& h, float v) {
    uint32_t bits = 0;
    std::memcpy(&bits, &v, sizeof bits);
    hashBytes(h, &bits, sizeof bits);
}

uint64_t hashBlemish(const Blemish& b) {
    uint64_t h = 14695981039346656037ULL ^ 0xB1E1ULL;
    hashFloat(h, b.x);
    hashFloat(h, b.y);
    hashFloat(h, b.radius);
    return h;
}

uint64_t hashPolyStroke(const HealPolyStroke& s, bool hasSkinMask) {
    uint64_t h = 14695981039346656037ULL ^ 0x570CEULL;
    const int mode = static_cast<int>(s.mode);
    const int flags = (s.hasSource ? 1 : 0) | (hasSkinMask ? 2 : 0);
    hashBytes(h, &mode, sizeof mode);
    hashBytes(h, &flags, sizeof flags);
    hashFloat(h, s.radius);
    if (s.hasSource) {
        hashFloat(h, s.srcX);
        hashFloat(h, s.srcY);
    }
    hashFloat(h, s.feather);
    hashFloat(h, s.opacity);
    const uint32_t cnt = static_cast<uint32_t>(s.points.size());
    hashBytes(h, &cnt, sizeof cnt);
    for (float v : s.points) hashFloat(h, v);
    return h;
}

/**
 * Splits a huge polyline whose padded bounding box would exceed ~1.4 MP into bounded segments
 * so peak working memory stays small (important inside 4 GB WASM heap).
 */
std::vector<HealPolyStroke> splitIfOversized(const HealPolyStroke& stroke) {
    constexpr int64_t kMaxCells = 1400000;
    const size_t nPts = stroke.points.size() / 2;
    if (nPts <= 1) return {stroke};
    const float R = std::max(2.0f, stroke.radius);
    const bool isHighPassHeal = stroke.mode == HealMode::Heal || stroke.mode == HealMode::Spot;
    const float pad = isHighPassHeal                      ? (R + 3.0f * spotSigma(R) + 4.0f)
                      : (stroke.mode == HealMode::Relief) ? (R + 3.0f * reliefWide(R) + 4.0f)
                                                          : (R + 5.0f);

    auto bboxCells = [&](size_t from, size_t to) -> int64_t {
        float x0 = stroke.points[from * 2], x1 = x0;
        float y0 = stroke.points[from * 2 + 1], y1 = y0;
        for (size_t i = from + 1; i <= to; ++i) {
            x0 = std::min(x0, stroke.points[i * 2]);
            x1 = std::max(x1, stroke.points[i * 2]);
            y0 = std::min(y0, stroke.points[i * 2 + 1]);
            y1 = std::max(y1, stroke.points[i * 2 + 1]);
        }
        const int64_t w = static_cast<int64_t>(std::ceil(x1 - x0 + 2.0f * pad)) + 2;
        const int64_t h = static_cast<int64_t>(std::ceil(y1 - y0 + 2.0f * pad)) + 2;
        return w * h;
    };

    if (bboxCells(0, nPts - 1) <= kMaxCells) return {stroke};

    std::vector<HealPolyStroke> chunks;
    size_t start = 0;
    while (start < nPts) {
        size_t end = start;
        while (end + 1 < nPts && bboxCells(start, end + 1) <= kMaxCells) ++end;
        if (end == start && start + 1 < nPts) end = start + 1;  // always advance by at least 1 segment
        HealPolyStroke sub = stroke;
        sub.points.assign(stroke.points.begin() + static_cast<ptrdiff_t>(start * 2),
                          stroke.points.begin() + static_cast<ptrdiff_t>((end + 1) * 2));
        if (stroke.hasSource) {
            sub.srcX = stroke.srcX + (sub.points[0] - stroke.points[0]);
            sub.srcY = stroke.srcY + (sub.points[1] - stroke.points[1]);
        }
        chunks.push_back(std::move(sub));
        if (end + 1 >= nPts) break;
        start = end;  // share the join vertex so chunks meet smoothly
    }
    return chunks;
}

/** Side light needed for shadowed bumps: the main axis's share of the bump-scale gradients over its fair share. */
constexpr double kBumpMinSideLight = 1.4;
/** How far below the brighter skin (80th percentile, log luminance) bumps are still looked for: ~1.7 stops. */
constexpr float kBumpLitRange = 1.2f;
/** Bump response (log units) above which it's a hole or an edge, not a bump. */
constexpr float kBumpMaxResponse = 0.5f;
/** Local significance a bump needs to be kept at all (blemishesToHeal's slider picks among these). */
constexpr float kBumpMinZ = 2.0f;
/** Response two sigma across the light, as a share of the centre's, above which the spot is a crease. */
constexpr float kBumpMaxCrossShare = 0.6f;
/** Response at 2.5x the smallest dark-spot radius, as a share of the bump's, above which it's an edge. */
constexpr float kBumpMaxLargeShare = 0.75f;
/** Bump z to blemish score: the slider's thresholds (3 at 100, 5 at 0) were set on dark spots' z. */
constexpr float kBumpScoreScale = 1.0f;

// ---- Shadowed bumps ----

/**
 * Small raised spots on skin under side light: each shows a highlight on the side facing the light and a shadow on
 * the other, a dipole along the light's direction, which the centre-minus-surround dark-spot detector mostly cancels.
 * Works on the face box at the dark-spot detector's reduced resolution ([bx0], [by0], factor [f], [w] x [h]).
 * Spots are returned with a negative radius (see [Blemish]). Tuned on a side-lit close portrait (2026-12-04): the
 * candidates were reviewed by eye and the rules below reject what was turned down (hair, lid creases, nostrils, lip
 * corners, the face's edge).
 */
std::vector<Blemish> detectShadowBumps(const DecodedImage& img, const SkinMaskView& mask, float faceDiameter, int bx0,
                                       int by0, int f, int w, int h) {
    std::vector<Blemish> out;
    const int W = img.width, H = img.height;
    const size_t n = static_cast<size_t>(w) * h;
    Plane L(n), skinW(n);
    parallelRows(h, [&](int r0, int r1) {
        for (int y = r0; y < r1; ++y)
            for (int x = 0; x < w; ++x) {
                float acc = 0;
                for (int dy = 0; dy < f; ++dy) {
                    const uint16_t* p = img.rgb.data() + (static_cast<size_t>(by0 + y * f + dy) * W + bx0 + x * f) * 3;
                    for (int dx = 0; dx < f; ++dx, p += 3)
                        acc += 0.2627f * halfToFloat(p[0]) + 0.6780f * halfToFloat(p[1]) + 0.0593f * halfToFloat(p[2]);
                }
                const size_t i = static_cast<size_t>(y) * w + x;
                L[i] = std::log(std::max(acc / (f * f), 1e-5f));
                skinW[i] = maskAt(mask, bx0 + (x + 0.5f) * f, by0 + (y + 0.5f) * f, W, H);
            }
    });

    // Bump-scale detail: log luminance minus its surroundings.
    const float rmin = 0.004f * faceDiameter;  // the dark-spot detector's smallest radius
    Plane hp = gaussian(L, w, h, 4.0f * rmin / f);
    for (size_t i = 0; i < n; ++i) hp[i] = L[i] - hp[i];

    // Only skin in the direct light: on the shadow side a bump casts no shadow, and what the response finds there is
    // noise and compression blocks. Lit = broad shading within kBumpLitRange (log) of the brighter skin.
    const Plane broad = gaussian(L, w, h, 0.05f * faceDiameter / f);
    std::vector<float> lit;
    for (size_t i = 0; i < n; ++i)
        if (skinW[i] >= 0.8f) lit.push_back(broad[i]);
    if (lit.size() < 64) return out;
    std::nth_element(lit.begin(), lit.begin() + lit.size() * 8 / 10, lit.end());
    const float litFloor = lit[lit.size() * 8 / 10] - kBumpLitRange;

    // The light's axis: under side light, the skin's small relief is shaded mostly along one axis (each bump and pit
    // is a highlight-shadow pair along it); a histogram of the bump-scale gradients' axes over lit skin finds it.
    // Under flat, frontal light there's no dominant axis and bumps cast no shadow worth healing: nothing to do.
    // Which way along the axis the light travels (a bump lit from one side looks like a pit lit from the other)
    // comes from the face's broad shading: brighter towards the light.
    constexpr int kAxes = 8;
    double axisW[kAxes] = {};
    double gx = 0, gy = 0;
    {
        const Plane g = gaussian(hp, w, h, rmin / f);
        for (int y = 1; y < h - 1; ++y)
            for (int x = 1; x < w - 1; ++x) {
                const size_t i = static_cast<size_t>(y) * w + x;
                if (skinW[i] < 0.8f || broad[i] < litFloor) continue;
                const float dx = g[i + 1] - g[i - 1], dy = g[i + w] - g[i - w];
                float ang = std::atan2(dy, dx);
                if (ang < 0) ang += 3.14159265f;
                axisW[std::min(kAxes - 1, static_cast<int>(ang / 3.14159265f * kAxes + 0.5f) % kAxes)] +=
                    std::sqrt(dx * dx + dy * dy);
                gx += broad[i + 1] - broad[i - 1];
                gy += broad[i + w] - broad[i - w];
            }
    }
    int axis = 0;
    double total = 0;
    for (int k = 0; k < kAxes; ++k) {
        total += axisW[k];
        if (axisW[k] > axisW[axis]) axis = k;
    }
    if (total <= 0 || axisW[axis] * kAxes / total < kBumpMinSideLight) return out;
    float lx = std::cos(axis * 3.14159265f / kAxes), ly = std::sin(axis * 3.14159265f / kAxes);
    if (lx * gx + ly * gy > 0) {  // the broad shading brightens along +axis: the light travels the other way
        lx = -lx;
        ly = -ly;
    }

    // Scale-normalised derivative along the light (positive = brightness falls the way the light goes), best of three
    // scales; the cross-light derivative must be smaller (the dipole points within 45 degrees of the light).
    constexpr int kScales = 3;
    Plane best(n, 0.0f), bestS(n, 0.0f), bestCross(n, 0.0f);
    std::vector<Plane> along(kScales);
    for (int k = 0; k < kScales; ++k) {
        const float s = rmin * (0.6f + 0.4f * k) / f;
        const Plane g = gaussian(hp, w, h, s);
        along[k].assign(n, 0.0f);
        for (int y = 1; y < h - 1; ++y)
            for (int x = 1; x < w - 1; ++x) {
                const size_t i = static_cast<size_t>(y) * w + x;
                const float dx = 0.5f * (g[i + 1] - g[i - 1]), dy = 0.5f * (g[i + w] - g[i - w]);
                const float a = -(dx * lx + dy * ly) * s;
                const float c = std::abs(-dx * ly + dy * lx) * s;
                along[k][i] = a;
                if (a > best[i] && c < a && skinW[i] >= 0.85f && broad[i] >= litFloor) {
                    best[i] = a;
                    bestS[i] = s;
                    bestCross[i] = c;
                }
            }
    }

    // The same derivative at a scale well above a bump's: a bump's (scale-normalised) response falls there, an edge's
    // (the hairline, a lid, the side of the nose) doesn't.
    Plane large(n, 0.0f);
    {
        const float s = 2.5f * rmin / f;
        const Plane g = gaussian(hp, w, h, s);
        for (int y = 1; y < h - 1; ++y)
            for (int x = 1; x < w - 1; ++x) {
                const size_t i = static_cast<size_t>(y) * w + x;
                large[i] = -(0.5f * (g[i + 1] - g[i - 1]) * lx + 0.5f * (g[i + w] - g[i - w]) * ly) * s;
            }
    }

    // Significance against the local spread of the same response (skin texture, noise).
    const float win = 6.0f * rmin / f;
    const Plane mean = gaussian(best, w, h, win);
    Plane sq(n);
    for (size_t i = 0; i < n; ++i) sq[i] = best[i] * best[i];
    sq = gaussian(sq, w, h, win);

    const int nms = std::max(1, static_cast<int>(std::lround(2.0f * rmin / f)));
    for (int y = nms + 2; y < h - nms - 2; ++y) {
        for (int x = nms + 2; x < w - nms - 2; ++x) {
            const size_t i = static_cast<size_t>(y) * w + x;
            const float b = best[i];
            if (b <= 0 || b > kBumpMaxResponse) continue;  // too strong: a nostril, the face's edge, hair on skin
            const float sd = std::sqrt(std::max(sq[i] - mean[i] * mean[i], 1e-8f));
            const float z = (b - mean[i]) / sd;
            if (z < kBumpMinZ) continue;
            bool isMax = true;
            for (int dy = -nms; dy <= nms && isMax; ++dy)
                for (int dx = -nms; dx <= nms; ++dx)
                    if ((dx || dy) && best[i + static_cast<ptrdiff_t>(dy) * w + dx] > b) {
                        isMax = false;
                        break;
                    }
            if (!isMax) continue;
            if (large[i] > kBumpMaxLargeShare * b) continue;

            // Round, not a crease: across the light, the response must fall off within ~2 sigma on both sides.
            const float s = bestS[i];
            const int k = std::clamp(static_cast<int>(std::lround((s * f / rmin - 0.6f) / 0.4f)), 0, kScales - 1);
            bool round = true;
            for (int side = -1; side <= 1 && round; side += 2) {
                const int ox = static_cast<int>(std::lround(x - side * 2.0f * s * ly));
                const int oy = static_cast<int>(std::lround(y + side * 2.0f * s * lx));
                if (ox < 0 || oy < 0 || ox >= w || oy >= h) {
                    round = false;
                    break;
                }
                round = along[k][static_cast<size_t>(oy) * w + ox] < kBumpMaxCrossShare * b;
            }
            if (!round) continue;

            // The whole neighbourhood must be skin (keeps away from eyes, lips, hairline), as for dark spots.
            const float r = 1.4f * s * f;
            const float fx = bx0 + (x + 0.5f) * f, fy = by0 + (y + 0.5f) * f;
            bool skin = true;
            for (int a = 0; a < 8 && skin; ++a) {
                const float ang = a * 0.785398f;
                skin = maskAt(mask, fx + std::cos(ang) * 2.5f * r, fy + std::sin(ang) * 2.5f * r, W, H) >= 0.6f;
            }
            if (!skin) continue;
            out.push_back({fx, fy, -r, z * kBumpScoreScale});
        }
    }

    return out;
}


}  // namespace

std::vector<Blemish> detectBlemishes(const DecodedImage& img, const SkinMaskView& mask, float faceDiameter) {
    std::vector<Blemish> spots;
    const int W = img.width, H = img.height;
    if (faceDiameter <= 0 || mask.width < 2 || mask.height < 2) return spots;

    // Face/skin bounding box in full-resolution pixels.
    int bx0 = W, by0 = H, bx1 = 0, by1 = 0;
    for (int y = 0; y < mask.height; ++y)
        for (int x = 0; x < mask.width; ++x)
            if (mask.data[static_cast<size_t>(y) * mask.width + x] > 0.5f) {
                bx0 = std::min(bx0, x * W / mask.width);
                by0 = std::min(by0, y * H / mask.height);
                bx1 = std::max(bx1, (x + 1) * W / mask.width);
                by1 = std::max(by1, (y + 1) * H / mask.height);
            }
    if (bx1 <= bx0 || by1 <= by0) return spots;

    // Spot radii from 0.4% to 1.4% of the face diameter, detected at a reduced
    // resolution where the smallest spot is ~3 px.
    const float rmin = 0.004f * faceDiameter, rmax = 0.014f * faceDiameter;
    const int f = std::max(1, static_cast<int>(rmin / 3.0f));
    const int w = (bx1 - bx0) / f, h = (by1 - by0) / f;
    if (w < 16 || h < 16) return spots;

    // Signal: dark and/or red relative to the surroundings (log units).
    Plane sig(static_cast<size_t>(w) * h), maskW(sig.size());
    parallelRows(h, [&](int r0, int r1) {
        for (int y = r0; y < r1; ++y)
            for (int x = 0; x < w; ++x) {
                float acc[3] = {0, 0, 0};
                for (int dy = 0; dy < f; ++dy) {
                    const uint16_t* p = img.rgb.data() + (static_cast<size_t>(by0 + y * f + dy) * W + bx0 + x * f) * 3;
                    for (int dx = 0; dx < f; ++dx, p += 3)
                        for (int c = 0; c < 3; ++c) acc[c] += halfToFloat(p[c]);
                }
                const float L = std::max(0.2627f * acc[0] + 0.6780f * acc[1] + 0.0593f * acc[2], 1e-6f);
                const float red = std::log(std::max(acc[0], 1e-6f) / std::max(acc[1], 1e-6f));
                sig[static_cast<size_t>(y) * w + x] = -std::log(L) + red;
                maskW[static_cast<size_t>(y) * w + x] =
                    maskAt(mask, bx0 + (x + 0.5f) * f, by0 + (y + 0.5f) * f, W, H);
            }
    });

    // Multi-scale centre-minus-surround response; keep the best scale per pixel.
    constexpr int kScales = 5;
    std::vector<Plane> responses(kScales);
    Plane best(sig.size(), -1e9f), bestR(sig.size(), 0.0f);
    std::vector<int> bestScale(sig.size(), 0);
    for (int k = 0; k < kScales; ++k) {
        const float r = rmin * std::pow(rmax / rmin, k / float(kScales - 1));
        const float s = r / std::sqrt(2.0f) / f;
        Plane centre = gaussian(sig, w, h, s);
        Plane surround = gaussian(sig, w, h, 3 * s);
        for (size_t i = 0; i < centre.size(); ++i) {
            centre[i] -= surround[i];
            if (centre[i] > best[i]) {
                best[i] = centre[i];
                bestR[i] = r;
                bestScale[i] = k;
            }
        }
        responses[k] = std::move(centre);
    }

    // Significance: how much a response stands out from the local spread (pores, noise).
    const int win = std::max(3, static_cast<int>(rmax * 8 / f) / 2);
    Plane mean = best, sq(best.size());
    for (size_t i = 0; i < best.size(); ++i) sq[i] = best[i] * best[i];
    boxBlur(mean, w, h, win);
    boxBlur(sq, w, h, win);

    const int nms = std::max(1, static_cast<int>(rmin * 1.5f / f));
    for (int y = nms; y < h - nms; ++y) {
        for (int x = nms; x < w - nms; ++x) {
            const size_t i = static_cast<size_t>(y) * w + x;
            const float b = best[i];
            // Too faint, or too strong: a hole in the face (nostril, tear duct, mouth corner)
            // or a mole, which is part of the person, not a blemish.
            if (b < 0.03f || b > 0.5f || maskW[i] < 0.8f) continue;
            const float sd = std::sqrt(std::max(sq[i] - mean[i] * mean[i], 1e-6f));
            const float z = (b - mean[i]) / sd;
            if (z < 3.0f) continue;
            bool isMax = true;
            for (int dy = -nms; dy <= nms && isMax; ++dy)
                for (int dx = -nms; dx <= nms; ++dx)
                    if ((dx || dy) && best[i + static_cast<ptrdiff_t>(dy) * w + dx] > b) {
                        isMax = false;
                        break;
                    }
            if (!isMax) continue;

            // Round, not a hair or an edge: Hessian of the response at its scale.
            const Plane& d = responses[bestScale[i]];
            const float dxx = d[i + 1] - 2 * d[i] + d[i - 1];
            const float dyy = d[i + w] - 2 * d[i] + d[i - w];
            const float dxy = (d[i + w + 1] - d[i + w - 1] - d[i - w + 1] + d[i - w - 1]) / 4;
            const float tr = dxx + dyy, det = dxx * dyy - dxy * dxy;
            if (det <= 0 || tr * tr / det > 5.0f) continue;

            // The whole neighbourhood must be skin (keeps away from eyes, lips, hairline).
            const float r = bestR[i];
            const float fx = bx0 + (x + 0.5f) * f, fy = by0 + (y + 0.5f) * f;
            bool skin = true;
            for (int a = 0; a < 8 && skin; ++a) {
                const float ang = a * 0.785398f;
                skin = maskAt(mask, fx + std::cos(ang) * 2.5f * r, fy + std::sin(ang) * 2.5f * r, W, H) >= 0.6f;
            }
            if (!skin) continue;
            spots.push_back({fx, fy, r, z});
        }
    }
    // Shadowed bumps, unless a dark spot already covers the place.
    for (const Blemish& b : detectShadowBumps(img, mask, faceDiameter, bx0, by0, f, w, h)) {
        bool covered = false;
        for (const Blemish& d : spots) {
            const float rr = std::abs(d.radius) + std::abs(b.radius);
            if (!d.isBump() && (d.x - b.x) * (d.x - b.x) + (d.y - b.y) * (d.y - b.y) < rr * rr) {
                covered = true;
                break;
            }
        }
        if (!covered) spots.push_back(b);
    }
    std::sort(spots.begin(), spots.end(), [](const Blemish& a, const Blemish& b) { return a.score > b.score; });
    return spots;
}

SyncHealResult syncHealing(DecodedImage& img, const std::vector<Blemish>& blemishes,
                           const std::vector<HealPolyStroke>& strokes, const SkinMaskView& skin) {
    SyncHealResult result;
    result.resolvedSources.assign(strokes.size() * 2, 0.0f);

    // Flatten into tagged atomic operations (blemishes first, then strokes, splitting oversized strokes if needed).
    struct Op {
        HealPolyStroke stroke;
        uint64_t tag;
        int strokeIndex;  // -1 for auto-blemish, >= 0 for user stroke index
        bool isFirstChunk;
    };
    std::vector<Op> ops;
    ops.reserve(blemishes.size() + strokes.size());

    for (const auto& b : blemishes) {
        HealPolyStroke s;
        s.points = {b.x, b.y};
        s.radius = std::max(3.0f, 2.0f * std::abs(b.radius));
        s.hasSource = false;
        s.feather = 0.8f;
        s.opacity = 1.0f;
        s.mode = b.isBump() ? HealMode::Relief : HealMode::Spot;
        ops.push_back({std::move(s), hashBlemish(b), -1, true});
    }

    for (size_t si = 0; si < strokes.size(); ++si) {
        const auto& st = strokes[si];
        if (st.points.size() < 2 || st.opacity <= 1e-4f) {
            result.resolvedSources[si * 2] = st.hasSource ? st.srcX : (st.points.size() >= 2 ? st.points[0] : 0.0f);
            result.resolvedSources[si * 2 + 1] = st.hasSource ? st.srcY : (st.points.size() >= 2 ? st.points[1] : 0.0f);
            continue;
        }
        // If an oversized auto-source stroke will be split, resolve its single coherent donor once upfront.
        HealPolyStroke resolved = st;
        auto chunks = splitIfOversized(resolved);
        if (chunks.size() > 1 && !resolved.hasSource) {
            const DonorOffset found = findSmartDonor(img, resolved, skin);
            if (found.valid) {
                resolved.hasSource = true;
                resolved.srcX = std::clamp(resolved.points[0] + found.dx, 0.0f, static_cast<float>(img.width - 1));
                resolved.srcY = std::clamp(resolved.points[1] + found.dy, 0.0f, static_cast<float>(img.height - 1));
                chunks = splitIfOversized(resolved);
            }
        }
        const uint64_t baseTag = hashPolyStroke(st, skin.valid());
        for (size_t ci = 0; ci < chunks.size(); ++ci) {
            const uint64_t tag = ci == 0 ? baseTag : (baseTag ^ (static_cast<uint64_t>(ci + 1) * 0x9e3779b97f4a7c15ULL));
            ops.push_back({std::move(chunks[ci]), tag, static_cast<int>(si), ci == 0});
        }
    }

    // Find longest unchanged prefix in img.healBackups.
    auto& backups = img.healBackups;
    size_t prefix = 0;
    const size_t commonMax = std::min(backups.size(), ops.size());
    while (prefix < commonMax && backups[prefix].tag != 0 && backups[prefix].tag == ops[prefix].tag) {
        if (ops[prefix].strokeIndex >= 0 && ops[prefix].isFirstChunk) {
            result.resolvedSources[static_cast<size_t>(ops[prefix].strokeIndex) * 2] = backups[prefix].resolvedSrcX;
            result.resolvedSources[static_cast<size_t>(ops[prefix].strokeIndex) * 2 + 1] = backups[prefix].resolvedSrcY;
        }
        ++prefix;
    }

    // Unwind only backups after [prefix], newest first, expanding dirty rect.
    while (backups.size() > prefix) {
        const HealBackup& b = backups.back();
        for (int y = 0; y < b.height; ++y) {
            uint16_t* dst = img.rgb.data() + (static_cast<size_t>(b.y + y) * img.width + b.x) * 3;
            std::copy_n(b.pixels.data() + static_cast<size_t>(y) * b.width * 3, static_cast<size_t>(b.width) * 3, dst);
        }
        result.dirty.expand(b.x, b.y, b.width, b.height);
        backups.pop_back();
    }

    // Apply only new/changed operations from [prefix] onward.
    for (size_t i = prefix; i < ops.size(); ++i) {
        float sx = 0.0f, sy = 0.0f;
        const HealRect r = applyUnifiedStroke(img, ops[i].stroke, skin, ops[i].tag, backups, sx, sy);
        result.dirty.expand(r.x, r.y, r.width, r.height);
        if (ops[i].strokeIndex >= 0 && ops[i].isFirstChunk) {
            result.resolvedSources[static_cast<size_t>(ops[i].strokeIndex) * 2] = sx;
            result.resolvedSources[static_cast<size_t>(ops[i].strokeIndex) * 2 + 1] = sy;
        }
    }

    return result;
}

std::vector<HealPolyStroke> unpackPolyStrokes(const float* data, size_t count) {
    std::vector<HealPolyStroke> out;
    if (!data || count < 8) return out;
    size_t i = 0;
    while (i + 8 <= count) {
        const int nPts = static_cast<int>(std::lround(data[i]));
        if (nPts < 1 || i + 8 + static_cast<size_t>(nPts) * 2 > count) break;
        HealPolyStroke s;
        s.radius = std::max(2.0f, data[i + 1]);
        s.hasSource = data[i + 2] > 0.5f;
        s.srcX = data[i + 3];
        s.srcY = data[i + 4];
        s.feather = std::clamp(data[i + 5], 0.0f, 1.0f);
        s.opacity = std::clamp(data[i + 6], 0.0f, 1.0f);
        const int m = static_cast<int>(std::lround(data[i + 7]));
        s.mode = m == 1 ? HealMode::Clone : m == 2 ? HealMode::Spot : m == 3 ? HealMode::Relief : HealMode::Heal;
        s.points.assign(data + i + 8, data + i + 8 + static_cast<size_t>(nPts) * 2);
        out.push_back(std::move(s));
        i += 8 + static_cast<size_t>(nPts) * 2;
    }
    return out;
}

}  // namespace rawboy
