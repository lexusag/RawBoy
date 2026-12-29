#include "burst_merge.h"

#include "clip_plateau.h"
#include "rawboy.h"  // parallelRows

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <utility>

namespace rawboy {

namespace {

constexpr float PI_F = 3.14159265358979f;

using Plane = BurstMerger::Plane;
using Shift = BurstMerger::Shift;

/** Box-downsampled copy, [f] x [f] pixels -> 1 (edge pixels repeat where the size isn't a multiple). */
Plane downsample(const Plane& in, int f) {
    Plane out;
    out.w = std::max(1, (in.w + f - 1) / f);
    out.h = std::max(1, (in.h + f - 1) / f);
    out.px.assign(static_cast<size_t>(out.w) * out.h, 0.0f);
    const bool hasClip = !in.clipped.empty();
    if (hasClip) out.clipped.assign(static_cast<size_t>(out.w) * out.h, 0);
    const float inv = 1.0f / static_cast<float>(f * f);
    parallelRows(out.h, [&](int y0, int y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < out.w; ++x) {
                float s = 0.0f;
                int clipCount = 0;
                for (int j = 0; j < f; ++j) {
                    for (int i = 0; i < f; ++i) {
                        s += in.at(x * f + i, y * f + j);
                        if (hasClip) clipCount += in.isClipped(x * f + i, y * f + j);
                    }
                }
                const size_t idx = static_cast<size_t>(y) * out.w + x;
                out.px[idx] = s * inv;
                if (hasClip) out.clipped[idx] = (clipCount * 2 >= f * f) ? 1 : 0;
            }
        }
    });
    return out;
}

/**
 * One-sided difference between alternate [av] and reference [rv] accounting for saturation censoring: a clipped
 * sample only tells us true light >= its reading, so a brighter reading from the other frame is consistent (0), while
 * a darker reading contradicts clipping and flags motion/misalignment.
 */
inline float residual(float rv, uint8_t rClip, float av, uint8_t aClip) {
    // Cap alternate at reference white (1.0) so a 4x highlight spilling onto a dark edge doesn't outweigh a dark
    // edge spilling onto a clipped highlight by 16:1 and bias block alignment off dark silhouettes.
    const float d = std::min(av, 1.0f) - rv;
    if (rClip && d > 0.0f) return 0.0f;
    if (aClip && d < 0.0f) return 0.0f;
    return d;
}

/** Smooth 0 -> 1 Hermite ramp between [lo] and [hi]. */
inline float smoothstep(float lo, float hi, float x) {
    if (x <= lo) return 0.0f;
    if (x >= hi) return 1.0f;
    const float t = (x - lo) / std::max(1e-6f, hi - lo);
    return t * t * (3.0f - 2.0f * t);
}

/** Smooth 1 -> 0 weight between [satLo] and [satHi] so noisy clipped samples fade cleanly to darker frames. */
inline float unclippedWeight(float rawVal, float satLo, float satHi) {
    if (rawVal <= satLo) return 1.0f;
    if (rawVal >= satHi) return 0.0f;
    const float t = (rawVal - satLo) / std::max(1.0f, satHi - satLo);
    return 1.0f - t * t * (3.0f - 2.0f * t);
}

/** Margin below white where post-clip readout noise can pull saturated pixels down (at least 4 DN, at most 8% range). */
inline float saturationMargin(float range, float noiseScale, float noiseOffset) {
    if (noiseScale > 0.0f || noiseOffset > 0.0f) {
        const float stdDn = std::sqrt(std::max(1e-9f, noiseScale + noiseOffset)) * range;
        return std::clamp(3.5f * stdDn, 4.0f, 0.08f * range);
    }
    return std::max(4.0f, 0.06f * range);
}

std::vector<Plane> pyramid(Plane l0) {
    std::vector<Plane> p(4);
    p[0] = std::move(l0);
    p[1] = downsample(p[0], 2);
    p[2] = downsample(p[1], 4);
    p[3] = downsample(p[2], 4);
    return p;
}

/**
 * Raised-cosine window over one merge tile, per grey pixel (2x2 block) [k] of the tile: tiles overlapping at half
 * stride sum to exactly 1, and the window is constant within a block, so the block's weight sum needs one value.
 */
float window(int k) {
    const float s = std::sin(PI_F * (2.0f * static_cast<float>(k) + 1.0f) / BurstMerger::MERGE_TILE);
    return s * s;
}

/**
 * Grey noise variance from the difference of two frames: per 8x8 block the variance of (b - a) minus its mean, the
 * 10th percentile over blocks (texture and motion only add), halved (two frames).
 */
float estimateNoise(const Plane& a, const Plane& b) {
    std::vector<float> vars;
    for (int by = 0; by + 8 <= a.h; by += 8) {
        for (int bx = 0; bx + 8 <= a.w; bx += 8) {
            float s = 0.0f, s2 = 0.0f;
            for (int y = 0; y < 8; ++y) {
                for (int x = 0; x < 8; ++x) {
                    const float d = b.at(bx + x, by + y) - a.at(bx + x, by + y);
                    s += d;
                    s2 += d * d;
                }
            }
            vars.push_back(std::max(0.0f, s2 / 64.0f - (s / 64.0f) * (s / 64.0f)));
        }
    }
    if (vars.empty()) return 1e-6f;
    const size_t k = vars.size() / 10;
    std::nth_element(vars.begin(), vars.begin() + k, vars.end());
    return std::max(1e-8f, vars[k] * 0.5f);
}

}  // namespace

BurstMerger::BurstMerger(int width, int height, const float black[4], float white, float noiseScale, float noiseOffset,
                         bool levelsKnown, bool extendHighlights)
    : width_(width), height_(height), white_(white), clip_(white), noiseScale_(noiseScale), noiseOffset_(noiseOffset),
      tilesX_((width + MERGE_STRIDE - 1) / MERGE_STRIDE + 1), tilesY_((height + MERGE_STRIDE - 1) / MERGE_STRIDE + 1),
      extendHighlights_(extendHighlights), levelsKnown_(levelsKnown) {
    std::memcpy(black_, black, sizeof black_);
    std::memcpy(outputLevels_.black, black_, sizeof black_);
    outputLevels_.white = white_;
    worker_ = std::thread([this] { run(); });
}

BurstMerger::~BurstMerger() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        finishing_ = true;
    }
    changed_.notify_all();
    if (worker_.joinable()) worker_.join();
}

int BurstMerger::addFrame(const uint8_t* data, int rowStride, double gain) {
    std::vector<uint16_t> raw(static_cast<size_t>(width_) * height_);
    for (int y = 0; y < height_; ++y) {
        std::memcpy(raw.data() + static_cast<size_t>(y) * width_, data + static_cast<size_t>(y) * rowStride,
                    static_cast<size_t>(width_) * sizeof(uint16_t));
    }
    return addOwnedFrame(std::move(raw), gain);
}

int BurstMerger::addOwnedFrame(std::vector<uint16_t>&& raw, double gain) {
    if (raw.size() != static_cast<size_t>(width_) * height_) return -1;
    auto f = std::make_unique<Frame>();
    f->raw = std::move(raw);
    f->gain = gain;
    int index;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (finishing_) return -1;
        index = static_cast<int>(frames_.size());
        frames_.push_back(std::move(f));
        maxQueued_ = std::max(maxQueued_, ++queued_);
    }
    changed_.notify_all();
    return index;
}

void BurstMerger::setGain(int frame, double gain) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        // A frame already being merged keeps the exposure it started with.
        if (frame < static_cast<int>(next_) || frame >= static_cast<int>(frames_.size()) || !(gain > 0.0)) return;
        frames_[frame]->gain = gain;
    }
    changed_.notify_all();
}

void BurstMerger::setLevels(const float* black, float noiseScale, float noiseOffset) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (levelsKnown_ || finishing_) return;  // the worker may be reading them
        if (black) std::memcpy(black_, black, sizeof black_);
        noiseScale_ = noiseScale;
        noiseOffset_ = noiseOffset;
        levelsKnown_ = true;
    }
    changed_.notify_all();
}

void BurstMerger::setColor(const int cfa[4], const float neutral[3]) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (finishing_) return;
    if (cfa) {
        bool valid = true;
        for (int k = 0; k < 4; ++k) {
            if (cfa[k] < 0 || cfa[k] > 2) valid = false;
        }
        if (valid) {
            for (int k = 0; k < 4; ++k) cfa_[k] = cfa[k];
        }
    }
    if (neutral && neutral[0] > 1e-4f && neutral[1] > 1e-4f && neutral[2] > 1e-4f) {
        const float mx = std::max(neutral[0], std::max(neutral[1], neutral[2]));
        for (int c = 0; c < 3; ++c) neutral_[c] = neutral[c] / mx;
    }
}

void BurstMerger::detectClip() {
    std::lock_guard<std::mutex> lock(mutex_);
    if (frames_.empty()) detectClip_ = true;
}

float findSensorClip(const uint8_t* plane, int rowStride, int width, int height, const float black[4], float white) {
    if (!plane || width < 2 || height < 2) return white;
    std::vector<uint32_t> hist[4];
    for (auto& h : hist) h.assign(65536, 0);
    for (int y = 0; y < height; ++y) {
        const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y) * rowStride);
        for (int x = 0; x < width; ++x) ++hist[(y & 1) * 2 + (x & 1)][row[x]];
    }
    const float meanBlack = (black[0] + black[1] + black[2] + black[3]) * 0.25f;
    const float range = std::max(1.0f, white - meanBlack);
    const float lowest = meanBlack + 0.7f * range;
    const float highest = white - std::max(8.0f, 0.005f * range);
    const size_t pixels = static_cast<size_t>(width) * height;
    int best = -1;
    for (const auto& h : hist) {
        const int v = findClipPlateau(h, pixels / 4);
        if (v <= best || v < lowest || v >= highest) continue;
        // A real clip has nothing above it in any position but a few hot pixels; a flat bright thing does.
        const double pile = double(h[v - 1]) + h[v] + h[v + 1];
        double above = 0.0;
        for (const auto& other : hist)
            for (int i = v + 9; i < 65536; ++i) above += other[i];
        if (above <= std::max(0.1 * pile, 1e-5 * double(pixels))) best = v;
    }
    return best < 0 ? white : static_cast<float>(best);
}

int BurstMerger::frames() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return static_cast<int>(frames_.size());
}

BurstMerger::OutputLevels BurstMerger::outputLevels() const {
    return outputLevels_;
}

std::vector<float> BurstMerger::frameWeights() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return frameWeights_;
}

int BurstMerger::maxQueued() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return maxQueued_;
}

void BurstMerger::run() {
    for (;;) {
        Frame* f;
        size_t index;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            // Frames merge in order, each once its exposure and the reference's levels are known (or the burst ended).
            changed_.wait(lock, [this] {
                if (next_ >= frames_.size()) return finishing_;
                return (levelsKnown_ || finishing_) && (frames_[next_]->gain > 0.0 || finishing_);
            });
            if (next_ >= frames_.size()) return;
            index = next_;
            f = frames_[index].get();
            if (!(f->gain > 0.0)) f->gain = index == 0 ? 1.0 : refGain_;
        }
        if (index == 0) {
            startReference(*f);
        } else {
            mergeFrame(*f, index);
            std::vector<uint16_t>().swap(f->raw);
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            f->merged = true;
            ++next_;
            --queued_;
        }
    }
}

BurstMerger::Plane BurstMerger::grey(const std::vector<uint16_t>& raw, double gain) const {
    // Mean of each 2x2 CFA block, black subtracted, in units of the white-black range, at the reference's exposure.
    const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
    const float range = std::max(1.0f, white_ - meanBlack);
    const float scale = static_cast<float>(refGain_ / gain) / range * 0.25f;
    const float blackSum = black_[0] + black_[1] + black_[2] + black_[3];
    const float margin = saturationMargin(range, noiseScale_, noiseOffset_);
    const float satLo = clip_ - margin - 0.08f * range;
    Plane p;
    p.w = width_ / 2;
    p.h = height_ / 2;
    p.px.resize(static_cast<size_t>(p.w) * p.h);
    if (extendHighlights_) p.clipped.resize(static_cast<size_t>(p.w) * p.h);
    parallelRows(p.h, [&](int y0, int y1) {
        for (int y = y0; y < y1; ++y) {
            const uint16_t* r0 = raw.data() + static_cast<size_t>(2 * y) * width_;
            const uint16_t* r1 = r0 + width_;
            for (int x = 0; x < p.w; ++x) {
                const uint16_t v00 = r0[2 * x], v01 = r0[2 * x + 1], v10 = r1[2 * x], v11 = r1[2 * x + 1];
                const float s = static_cast<float>(v00) + v01 + v10 + v11 - blackSum;
                const size_t idx = static_cast<size_t>(y) * p.w + x;
                p.px[idx] = s * scale;
                if (extendHighlights_) {
                    p.clipped[idx] = (v00 >= satLo || v01 >= satLo || v10 >= satLo || v11 >= satLo) ? 1 : 0;
                }
            }
        }
    });
    return p;
}

void BurstMerger::startReference(Frame& f) {
    ref_ = &f;
    refGain_ = f.gain;
    if (detectClip_) {
        clip_ = findSensorClip(reinterpret_cast<const uint8_t*>(f.raw.data()), width_ * 2, width_, height_, black_, white_);
    }
    refPyramid_ = pyramid(grey(f.raw, f.gain));
    num_.resize(f.raw.size());
    // The reference counts with weight 1 everywhere (the windows sum to 1).
    parallelRows(height_, [&](int y0, int y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < width_; ++x) {
                const size_t i = static_cast<size_t>(y) * width_ + x;
                num_[i] = static_cast<float>(f.raw[i]) - black_[(y & 1) * 2 + (x & 1)];
            }
        }
    });
    denom_.assign(static_cast<size_t>(width_ / 2) * (height_ / 2), 1.0f);
}

std::vector<BurstMerger::Shift> BurstMerger::align(const std::vector<Plane>& alt, bool useClipResidual) const {
    // Coarse to fine: levels 3, 2, 1 use 8 px tiles side by side; level 0 uses the merge tiles (16 grey px, stride 8,
    // starting half a tile before the edge, as the merge does).
    const std::vector<Plane>& ref = refPyramid_;
    struct Grid { int originOffset, size, stride, nx, ny; };
    auto gridFor = [&](int level) {
        const Plane& p = ref[level];
        if (level == 0) return Grid{-GREY_STRIDE, GREY_TILE, GREY_STRIDE, tilesX_, tilesY_};
        return Grid{0, 8, 8, (p.w + 7) / 8, (p.h + 7) / 8};
    };
    static constexpr int FACTOR[4] = {1, 2, 4, 4};  // level L is FACTOR[L] x smaller than level L-1
    static constexpr int RADIUS[4] = {1, 4, 4, 4};

    // Sum of squared differences of one tile at a displacement. A tile reaching past either plane's edge counts only the
    // pixels inside both, scaled up to the full tile: edge pixels repeated past the edge made edge tiles prefer shifts
    // that kept them in view rather than the true one.
    auto error = [useClipResidual](const Plane& r, const Plane& a, int ox, int oy, int size, int dx, int dy, float bound) {
        float e = 0.0f;
        const bool hasClip = useClipResidual && !r.clipped.empty() && !a.clipped.empty();
        if (ox >= 0 && oy >= 0 && ox + size <= r.w && oy + size <= r.h && ox + dx >= 0 && oy + dy >= 0 &&
            ox + dx + size <= a.w && oy + dy + size <= a.h) {
            // Inside both planes (most tiles): no clamping.
            for (int y = 0; y < size; ++y) {
                const size_t rOff = static_cast<size_t>(oy + y) * r.w + ox;
                const size_t aOff = static_cast<size_t>(oy + y + dy) * a.w + ox + dx;
                const float* rp = &r.px[rOff];
                const float* ap = &a.px[aOff];
                if (hasClip) {
                    const uint8_t* rc = &r.clipped[rOff];
                    const uint8_t* ac = &a.clipped[aOff];
                    for (int x = 0; x < size; ++x) {
                        const float d = residual(rp[x], rc[x], ap[x], ac[x]);
                        e += d * d;
                    }
                } else {
                    for (int x = 0; x < size; ++x) {
                        const float d = ap[x] - rp[x];
                        e += d * d;
                    }
                }
                if (e >= bound) break;
            }
            return e;
        }
        int n = 0;
        for (int y = 0; y < size; ++y) {
            const int ry = oy + y, ay = ry + dy;
            if (ry < 0 || ry >= r.h || ay < 0 || ay >= a.h) continue;
            for (int x = 0; x < size; ++x) {
                const int rx = ox + x, ax = rx + dx;
                if (rx < 0 || rx >= r.w || ax < 0 || ax >= a.w) continue;
                const size_t ri = static_cast<size_t>(ry) * r.w + rx;
                const size_t ai = static_cast<size_t>(ay) * a.w + ax;
                const float d = hasClip ? residual(r.px[ri], r.clipped[ri], a.px[ai], a.clipped[ai])
                                        : a.px[ai] - r.px[ri];
                e += d * d;
                ++n;
            }
        }
        // Less than a quarter of the tile in view: no evidence for this shift.
        if (4 * n < size * size) return std::numeric_limits<float>::max();
        return e * static_cast<float>(size * size) / static_cast<float>(n);
    };

    std::vector<Shift> coarse;
    Grid coarseGrid{};
    for (int level = 3; level >= 0; --level) {
        const Grid g = gridFor(level);
        const Plane& r = ref[level];
        const Plane& a = alt[level];
        std::vector<Shift> shifts(static_cast<size_t>(g.nx) * g.ny);
        const int f = level < 3 ? FACTOR[level + 1] : 1;
        const int radius = RADIUS[level];
        parallelRows(g.ny, [&](int j0, int j1) {
            for (int j = j0; j < j1; ++j) {
                for (int i = 0; i < g.nx; ++i) {
                    const int ox = g.originOffset + i * g.stride;
                    const int oy = g.originOffset + j * g.stride;
                    // Candidates from the coarser level: the tile under this one's centre and its nearest neighbours
                    // in x and y (helps at the edges of moving things).
                    Shift guess;
                    if (!coarse.empty()) {
                        const float cx = (static_cast<float>(ox) + g.size * 0.5f) / f;
                        const float cy = (static_cast<float>(oy) + g.size * 0.5f) / f;
                        const float tx = (cx - coarseGrid.originOffset) / coarseGrid.stride - 0.5f;
                        const float ty = (cy - coarseGrid.originOffset) / coarseGrid.stride - 0.5f;
                        const int ci = std::clamp(static_cast<int>(std::lround(tx)), 0, coarseGrid.nx - 1);
                        const int cj = std::clamp(static_cast<int>(std::lround(ty)), 0, coarseGrid.ny - 1);
                        const int ni = std::clamp(ci + (tx > ci ? 1 : -1), 0, coarseGrid.nx - 1);
                        const int nj = std::clamp(cj + (ty > cj ? 1 : -1), 0, coarseGrid.ny - 1);
                        const Shift cands[3] = {coarse[static_cast<size_t>(cj) * coarseGrid.nx + ci],
                                                coarse[static_cast<size_t>(cj) * coarseGrid.nx + ni],
                                                coarse[static_cast<size_t>(nj) * coarseGrid.nx + ci]};
                        float best = std::numeric_limits<float>::max();
                        for (const Shift& c : cands) {
                            const float e = error(r, a, ox, oy, g.size, c.dx * f, c.dy * f, best);
                            if (e < best) {
                                best = e;
                                guess = {c.dx * f, c.dy * f};
                            }
                        }
                    }
                    Shift found = guess;
                    float best = std::numeric_limits<float>::max();
                    for (int dy = -radius; dy <= radius; ++dy) {
                        for (int dx = -radius; dx <= radius; ++dx) {
                            const float e = error(r, a, ox, oy, g.size, guess.dx + dx, guess.dy + dy, best);
                            // Ties stay at the coarse guess (so flat or clipped tiles keep the camera-shake shift).
                            if (e < best || (e == best && std::abs(dx) + std::abs(dy) <
                                                              std::abs(found.dx - guess.dx) + std::abs(found.dy - guess.dy))) {
                                best = e;
                                found = {guess.dx + dx, guess.dy + dy};
                            }
                        }
                    }
                    shifts[static_cast<size_t>(j) * g.nx + i] = found;
                }
            }
        });
        // Tiles that are 100% clipped have no reference texture of their own: inherit the frame's median shift from
        // unclipped tiles at this level so large blown-out skies track fine camera shake accurately.
        if (useClipResidual && !r.clipped.empty()) {
            std::vector<int> dxs, dys;
            std::vector<uint8_t> allClip(shifts.size(), 0);
            for (int j = 0; j < g.ny; ++j) {
                for (int i = 0; i < g.nx; ++i) {
                    const int ox = g.originOffset + i * g.stride;
                    const int oy = g.originOffset + j * g.stride;
                    bool clipped = true;
                    for (int y = std::max(0, oy); y < std::min(r.h, oy + g.size) && clipped; ++y)
                        for (int x = std::max(0, ox); x < std::min(r.w, ox + g.size) && clipped; ++x)
                            if (!r.clipped[static_cast<size_t>(y) * r.w + x]) clipped = false;
                    const size_t idx = static_cast<size_t>(j) * g.nx + i;
                    allClip[idx] = clipped ? 1 : 0;
                    if (!clipped) {
                        dxs.push_back(shifts[idx].dx);
                        dys.push_back(shifts[idx].dy);
                    }
                }
            }
            if (!dxs.empty()) {
                const size_t mid = dxs.size() / 2;
                std::nth_element(dxs.begin(), dxs.begin() + mid, dxs.end());
                std::nth_element(dys.begin(), dys.begin() + mid, dys.end());
                const Shift med{dxs[mid], dys[mid]};
                for (size_t idx = 0; idx < shifts.size(); ++idx)
                    if (allClip[idx]) shifts[idx] = med;
            }
        }
        coarse = std::move(shifts);
        coarseGrid = g;
    }
    return coarse;
}

float BurstMerger::greyVar(float level) const {
    // The sensor's model is per sample; the grey copy is a mean of 4.
    if (flatVar_ > 0.0f) return flatVar_;
    return std::max(1e-9f, (noiseScale_ * std::max(0.0f, level) + noiseOffset_) * 0.25f);
}

float BurstMerger::altGreyVar(float refLevel, float relGain) const {
    // An alternate frame exposed at relGain x reference sees signal (relGain x refLevel) and is scaled by 1/relGain,
    // so its variance in reference units scales by 1 / relGain^2.
    const float r = std::max(1e-3f, relGain);
    if (flatVar_ > 0.0f) return flatVar_ / (r * r);
    const float rawVar = std::max(1e-9f, (noiseScale_ * std::max(0.0f, refLevel * r) + noiseOffset_) * 0.25f);
    return rawVar / (r * r);
}

void BurstMerger::mergeFrame(Frame& f, size_t index) {
    const float gain = static_cast<float>(refGain_ / f.gain);
    const float relGain = static_cast<float>(f.gain / refGain_);
    const bool darkerFrame = extendHighlights_ && gain > 1.15f;
    const std::vector<Plane> alt = pyramid(grey(f.raw, f.gain));
    const std::vector<Shift> shifts = align(alt, darkerFrame);
    const Plane& a = alt[0];
    const Plane& r0 = refPyramid_[0];
    if (flatVar_ == 0.0f && !(noiseScale_ > 0.0f || noiseOffset_ > 0.0f)) {
        const float pairRatio = 1.0f + 1.0f / std::max(1e-4f, relGain * relGain);
        flatVar_ = estimateNoise(r0, a) * 2.0f / pairRatio;
    }

    const std::vector<uint16_t>& refRaw = ref_->raw;  // the reference is never freed before finish()
    const float sat = clip_ - 2.0f;  // samples this close to the clip count as clipped
    const int gw = width_ / 2;
    if (darkerFrame) {
        if (hlNum_.empty()) {
            hlNum_.assign(num_.size(), 0.0f);
            hlDenom_.assign(denom_.size(), 0.0f);
        }
        hlRelGain_ = std::min(hlRelGain_, relGain);
    }
    float win[GREY_TILE];
    for (int k = 0; k < GREY_TILE; ++k) win[k] = window(k);
    double weightSum = 0.0;

    // Tiles overlap their neighbours by half; rows two apart don't, so even and odd tile rows run in two passes.
    for (int parity = 0; parity < 2; ++parity) {
        const int rows = (tilesY_ - parity + 1) / 2;
        std::vector<double> rowWeights(rows, 0.0);
        parallelRows(rows, [&](int k0, int k1) {
            std::vector<float> pixW(GREY_TILE * GREY_TILE);
            std::vector<float> diff((GREY_TILE + 2) * (GREY_TILE + 2));
            std::vector<float> subpix(darkerFrame ? (GREY_TILE + 2) * (GREY_TILE + 2) : 0);
            for (int k = k0; k < k1; ++k) {
                const int tj = parity + 2 * k;
                const int oy = -MERGE_STRIDE + tj * MERGE_STRIDE;
                for (int ti = 0; ti < tilesX_; ++ti) {
                    const int ox = -MERGE_STRIDE + ti * MERGE_STRIDE;
                    const int gx = ox / 2, gy = oy / 2;
                    const Shift s = shifts[static_cast<size_t>(tj) * tilesX_ + ti];

                    // Mean grey level of the reference tile (inside the image) sets the noise.
                    float mean = 0.0f;
                    int count = 0;
                    for (int y = std::max(0, gy); y < std::min(r0.h, gy + GREY_TILE); ++y) {
                        for (int x = std::max(0, gx); x < std::min(r0.w, gx + GREY_TILE); ++x) {
                            mean += r0.px[static_cast<size_t>(y) * r0.w + x];
                            ++count;
                        }
                    }
                    if (count == 0) continue;
                    const float level = mean / count;
                    const float varRef = greyVar(level);
                    const float varAlt = darkerFrame ? altGreyVar(level, relGain) : varRef;
                    const float pairVar = varRef + varAlt;
                    const float pixelVar = pixelSigmas * pixelSigmas * pairVar / 9.0f;

                    // Tile weight: the aligned tile's mean squared difference beyond the noise of two frames, over the
                    // pixels inside both frames (an alternate shifted past the edge has nothing there; see below).
                    float d2 = 0.0f;
                    int m = 0;
                    for (int y = -1; y <= GREY_TILE; ++y) {
                        for (int x = -1; x <= GREY_TILE; ++x) {
                            const int px = gx + x, py = gy + y;
                            const int ax = px + s.dx, ay = py + s.dy;
                            const bool altIn = ax >= 0 && ay >= 0 && ax < a.w && ay < a.h;
                            const float d = altIn
                                ? (darkerFrame
                                       ? residual(r0.at(px, py), r0.isClipped(px, py), a.at(ax, ay), a.isClipped(ax, ay))
                                       : a.at(ax, ay) - r0.at(px, py))
                                : 0.0f;
                            diff[(y + 1) * (GREY_TILE + 2) + (x + 1)] = d;
                            float spVar = 0.0f;
                            if (darkerFrame) {
                                // Integer 2x2 block alignment leaves up to +/-0.5 grey-px sub-pixel shift in x and y.
                                // Bound the expected step-edge residual by the local 4-neighbor jump in r0 or a so
                                // static high-contrast edges (including diagonal silhouettes next to clipped highlights)
                                // don't collapse tileW/pixW. Trade-off: a moving high-contrast edge also gets forgiven
                                // right on the 1-px boundary, while flat interiors of moving objects keep spVar = 0 and
                                // finish()'s consistConf still rejects mismatched pixels.
                                const float rc = r0.at(px, py);
                                float jump = std::max({std::abs(r0.at(px + 1, py) - rc),
                                                       std::abs(r0.at(px - 1, py) - rc),
                                                       std::abs(r0.at(px, py + 1) - rc),
                                                       std::abs(r0.at(px, py - 1) - rc)});
                                if (altIn) {
                                    const float ac = a.at(ax, ay);
                                    jump = std::max(jump, std::max({std::abs(a.at(ax + 1, ay) - ac),
                                                                    std::abs(a.at(ax - 1, ay) - ac),
                                                                    std::abs(a.at(ax, ay + 1) - ac),
                                                                    std::abs(a.at(ax, ay - 1) - ac)}));
                                }
                                spVar = jump * jump;
                                subpix[(y + 1) * (GREY_TILE + 2) + (x + 1)] = spVar;
                            }
                            if (altIn && x >= 0 && y >= 0 && x < GREY_TILE && y < GREY_TILE && px >= 0 && py >= 0 &&
                                px < r0.w && py < r0.h) {
                                d2 += darkerFrame ? std::max(0.0f, d * d - spVar) : d * d;
                                ++m;
                            }
                        }
                    }
                    if (m == 0) continue;  // the whole tile falls outside this frame
                    const float excess = std::max(0.0f, d2 / m - pairVar);
                    const float tileW = 1.0f / (1.0f + excess / (tileK * 0.5f * pairVar));
                    rowWeights[k] += tileW;
                    // Pixel weight: the 3x3 mean difference against its own noise.
                    for (int y = 0; y < GREY_TILE; ++y) {
                        for (int x = 0; x < GREY_TILE; ++x) {
                            float md = 0.0f;
                            float msp = 0.0f;
                            for (int j = 0; j < 3; ++j) {
                                for (int i = 0; i < 3; ++i) {
                                    const int idx = (y + j) * (GREY_TILE + 2) + (x + i);
                                    md += diff[idx];
                                    if (darkerFrame) msp += subpix[idx];
                                }
                            }
                            md /= 9.0f;
                            const float denomVar = darkerFrame ? (pixelVar + msp / 9.0f) : pixelVar;
                            const float q = md * md / denomVar;
                            pixW[y * GREY_TILE + x] = tileW / (1.0f + q * q);
                        }
                    }

                    if (darkerFrame) {
                        // Accumulate underexposed highlight-bracket frames per 2x2 Bayer block into the highlight
                        // bucket only, preserving base 0 EV midtone/shadow weights cleanly and coupling all 4 Bayer
                        // channels of every block.
                        for (int qy = std::max(0, gy); qy < std::min(height_ / 2, gy + GREY_TILE); ++qy) {
                            const int ky = qy - gy;
                            if (qy + s.dy < 0 || qy + s.dy >= height_ / 2) continue;
                            for (int qx = std::max(0, gx); qx < std::min(gw, gx + GREY_TILE); ++qx) {
                                const int kx = qx - gx;
                                if (qx + s.dx < 0 || qx + s.dx >= gw) continue;
                                const float w = win[ky] * win[kx] * pixW[ky * GREY_TILE + kx];
                                if (w <= 0.0f) continue;
                                hlDenom_[static_cast<size_t>(qy) * gw + qx] += w;
                                for (int j = 0; j < 2; ++j) {
                                    const int y = 2 * qy + j;
                                    const int ay = y + 2 * s.dy;
                                    for (int i = 0; i < 2; ++i) {
                                        const int x = 2 * qx + i;
                                        const int ax = x + 2 * s.dx;
                                        const size_t pi = static_cast<size_t>(y) * width_ + x;
                                        const float b = black_[j * 2 + i];
                                        const float v =
                                            (static_cast<float>(f.raw[static_cast<size_t>(ay) * width_ + ax]) - b) *
                                            gain;
                                        hlNum_[pi] += w * v;
                                    }
                                }
                            }
                        }
                    } else {
                        // Accumulate per 2x2 block: the weight (and window) is the block's, so the block's weight sum is
                        // one value. A block this frame doesn't have (shifted past its edge; shifts are whole blocks) adds
                        // nothing, so near the edges the merge averages the frames it really has and denom_ counts them
                        // (see finish). It used to add the reference's own sample there, which left the edge strip with
                        // one frame's noise while counting as merged. A clipped alternate sample counts as the
                        // reference's, which keeps the block's sums consistent.
                        for (int qy = std::max(0, gy); qy < std::min(height_ / 2, gy + GREY_TILE); ++qy) {
                            const int ky = qy - gy;
                            if (qy + s.dy < 0 || qy + s.dy >= height_ / 2) continue;
                            for (int qx = std::max(0, gx); qx < std::min(gw, gx + GREY_TILE); ++qx) {
                                const int kx = qx - gx;
                                if (qx + s.dx < 0 || qx + s.dx >= gw) continue;
                                const float w = win[ky] * win[kx] * pixW[ky * GREY_TILE + kx];
                                if (w <= 0.0f) continue;
                                denom_[static_cast<size_t>(qy) * gw + qx] += w;
                                for (int j = 0; j < 2; ++j) {
                                    const int y = 2 * qy + j;
                                    const int ay = y + 2 * s.dy;
                                    for (int i = 0; i < 2; ++i) {
                                        const int x = 2 * qx + i;
                                        const int ax = x + 2 * s.dx;
                                        const size_t pi = static_cast<size_t>(y) * width_ + x;
                                        const float b = black_[j * 2 + i];
                                        float v = static_cast<float>(refRaw[pi]) - b;
                                        const uint16_t av = f.raw[static_cast<size_t>(ay) * width_ + ax];
                                        if (av < sat) v = (static_cast<float>(av) - b) * gain;
                                        num_[pi] += w * v;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        for (double w : rowWeights) weightSum += w;
    }
    const float meanTileW = static_cast<float>(weightSum / (static_cast<double>(tilesX_) * tilesY_));
    if (extendHighlights_ && gain > 1.15f && meanTileW >= 0.05f) {
        maxHeadroomSeen_ = std::max(maxHeadroomSeen_, std::min(maxHighlightHeadroom, gain));
    }
    // Scale an underexposed frame's reported weight by its midtone SNR share so effectiveFrames stays honest for denoise.
    const float reportedWeight = (extendHighlights_ && relGain < 0.95f) ? meanTileW * std::min(1.0f, relGain) : meanTileW;
    std::lock_guard<std::mutex> lock(mutex_);
    frameWeights_.resize(index, 0.0f);
    frameWeights_[index - 1] = reportedWeight;
}

void BurstMerger::desaturateClippedBlock(const float base[4], float out[4], float satLoFrac, float satHiFrac,
                                         float range, bool capToRange) const {
    for (int k = 0; k < 4; ++k) out[k] = base[k];
    float rawSum[3] = {0.0f, 0.0f, 0.0f};
    int cnt[3] = {0, 0, 0};
    float rawMax = 0.0f;
    const float invRange = 1.0f / std::max(1.0f, range);
    for (int k = 0; k < 4; ++k) {
        const int ch = cfa_[k];
        rawSum[ch] += base[k];
        ++cnt[ch];
        rawMax = std::max(rawMax, base[k] * invRange);
    }
    if (cnt[0] == 0 || cnt[1] == 0 || cnt[2] == 0 || !(rawMax > satLoFrac)) return;

    float rawCh[3];
    float c[3];
    for (int ch = 0; ch < 3; ++ch) {
        rawCh[ch] = rawSum[ch] / static_cast<float>(cnt[ch]);
        c[ch] = std::max(0.0f, rawCh[ch] * invRange) / std::max(1e-4f, neutral_[ch]);
    }
    const float lowest = std::min(satHiFrac / std::max(1e-4f, neutral_[0]),
                                  std::min(satHiFrac / std::max(1e-4f, neutral_[1]),
                                           satHiFrac / std::max(1e-4f, neutral_[2])));
    const float cMin = std::min(c[0], std::min(c[1], c[2]));
    const float rMin = cMin / std::max(1e-4f, lowest);
    const float uMax = std::clamp((rawMax - satLoFrac) / std::max(1e-4f, satHiFrac - satLoFrac), 0.0f, 1.0f);
    const float uMin = std::clamp((rMin - 0.5f) / 0.3f, 0.0f, 1.0f);
    const float u = uMax * uMin;
    const float t = u * u * (3.0f - 2.0f * u);
    if (!(t > 0.0f)) return;

    // Chrominance-preserving soft blend toward neutral luminance above the lowest-headroom clip (matches blendClipped).
    const float k[3] = {std::min(c[0], lowest), std::min(c[1], lowest), std::min(c[2], lowest)};
    const float a0 = 1.7320508f * (c[0] - c[1]), b0 = 2.0f * c[2] - c[0] - c[1];
    const float a1 = 1.7320508f * (k[0] - k[1]), b1 = 2.0f * k[2] - k[0] - k[1];
    const float s0 = a0 * a0 + b0 * b0;
    const float ratio = s0 > 0.0f ? std::sqrt((a1 * a1 + b1 * b1) / s0) : 1.0f;
    const float l = (c[0] + c[1] + c[2]) / 3.0f, a = a0 * ratio / 3.0f, b = b0 * ratio / 3.0f;
    float blended[3] = {l + 0.8660254f * a - 0.5f * b, l - 0.8660254f * a - 0.5f * b, l + b};
    if (capToRange) {
        // Keep every raw channel <= range so clamping at output WhiteLevel never introduces a colour cast when
        // blending clipped -2 EV highlights with baseSafe.
        float maxRawFrac = 0.0f;
        for (int ch = 0; ch < 3; ++ch) maxRawFrac = std::max(maxRawFrac, blended[ch] * neutral_[ch]);
        if (maxRawFrac > 1.0f) {
            const float invMax = 1.0f / maxRawFrac;
            for (int ch = 0; ch < 3; ++ch) blended[ch] *= invMax;
        }
    }

    float delta[3];
    for (int ch = 0; ch < 3; ++ch) {
        const float targetRaw = (c[ch] + (blended[ch] - c[ch]) * t) * neutral_[ch] * range;
        delta[ch] = targetRaw - rawCh[ch];
    }
    for (int p = 0; p < 4; ++p) {
        out[p] = std::max(0.0f, base[p] + delta[cfa_[p]]);
    }
}

const uint16_t* BurstMerger::finish() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        finishing_ = true;
    }
    changed_.notify_all();
    if (worker_.joinable()) worker_.join();
    if (frames_.empty()) return nullptr;
    std::vector<uint16_t>& raw = frames_[0]->raw;
    if (finished_ || frames_.size() == 1) {
        std::memcpy(outputLevels_.black, black_, sizeof black_);
        outputLevels_.white = white_;
        outputLevels_.extraBaselineEv = 0.0f;
        finished_ = true;
        return raw.data();
    }
    // The result goes over the reference's samples (no second full-size buffer).
    const float sat = clip_ - 2.0f;
    const float top = std::min(white_, 65535.0f);
    const int gw = width_ / 2, gh = height_ / 2;
    const bool extended = extendHighlights_ && maxHeadroomSeen_ > 1.15f && !hlDenom_.empty();
    float outScale = 1.0f;
    float outPedestal = 0.0f;
    if (extended) {
        // Pack [0 .. headroom x refRange] into 16-bit integer DNG with a clean integer pedestal and extra BaselineExposure
        // so default renders stay identical while highlights above reference white survive linearly for postprocessing.
        const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
        const float range = std::max(1.0f, white_ - meanBlack);
        // The levels samples can really reach: the sensor's clip, which some put below WhiteLevel.
        const float clipRange = std::max(1.0f, clip_ - meanBlack);
        const float satHi = clip_ - saturationMargin(range, noiseScale_, noiseOffset_);
        const float satLo = satHi - 0.10f * range;
        const float satLoFrac = (satLo - meanBlack) / clipRange;
        const float satHiFrac = (satHi - meanBlack) / clipRange;
        // The output ends where the darkest frame clips, so a light clipped in every frame sits at WhiteLevel.
        // Above 1: callers tell an extended result by a positive extra BaselineExposure.
        const float headroom = std::max(1.01f, maxHeadroomSeen_ * (clipRange / range));
        outPedestal = 256.0f;
        constexpr float outWhite = 65535.0f;
        outScale = (outWhite - outPedestal) / (range * headroom);
        for (int c = 0; c < 4; ++c) outputLevels_.black[c] = outPedestal;
        outputLevels_.white = outWhite;
        outputLevels_.extraBaselineEv = std::log2(headroom);
        outputLevels_.recoveredEv = std::log2(maxHeadroomSeen_);
        // One 2x2 block's merged 0 EV samples, how far below the clip it is (uBase), and the -2 EV samples with how far
        // they can be trusted (the return value). Reads raw, so it only holds for blocks not yet written.
        auto evaluate = [&](int qx, int qy, float base[4], float hl[4], float& uBase) -> float {
            const size_t q = static_cast<size_t>(qy) * gw + qx;
            const float bd = denom_[q];
            uBase = 1.0f;
            for (int k = 0; k < 4; ++k) {
                const size_t pi = static_cast<size_t>(2 * qy + (k >> 1)) * width_ + 2 * qx + (k & 1);
                const float b = black_[k];
                base[k] = (raw[pi] >= sat) ? static_cast<float>(raw[pi]) - b : (num_[pi] / bd);
                uBase = std::min(uBase, unclippedWeight(base[k] + b, satLo, satHi));
            }
            const float hd = hlDenom_[q];
            if (!(uBase < 1.0f) || !(hd > 0.15f)) return 0.0f;
            float consistConf = 1.0f;
            for (int k = 0; k < 4; ++k) {
                const size_t pi = static_cast<size_t>(2 * qy + (k >> 1)) * width_ + 2 * qx + (k & 1);
                hl[k] = hlNum_[pi] / hd;
                const float refLvl = std::clamp(base[k] / range, 0.0f, 1.0f);
                const float altStd = std::sqrt(altGreyVar(refLvl, hlRelGain_) * 4.0f) * range;
                const float tolLo = std::max(0.03f * range, 3.5f * altStd);
                const float tolHi = std::max(0.18f * range, 4.0f * altStd);
                const float uPix = unclippedWeight(base[k] + black_[k], satLo, satHi);
                const float cLo = 1.0f - smoothstep(tolLo, tolLo + 0.15f * range, base[k] - hl[k]);
                const float cHi = 1.0f - uPix * smoothstep(tolHi, tolHi + 0.25f * range, hl[k] - base[k]);
                consistConf = std::min(consistConf, std::min(cLo, cHi));
            }
            return smoothstep(0.15f, 0.55f, hd) * consistConf;
        };

        // A clipped block whose -2 EV samples are rejected (the frame saw a dark edge there) still is at least as bright
        // as the clip, usually far brighter: falling back to the 0 EV clip punched 2 EV holes into blown areas. It takes
        // the level of the trusted clipped blocks around it, from a coarse grid spread over the gaps.
        constexpr int CELL = 8;   // blocks
        constexpr int REACH = 8;  // cells the levels spread into gaps
        const int cw = (gw + CELL - 1) / CELL, ch = (gh + CELL - 1) / CELL;
        struct Fill { float v[4]; float w; };
        std::vector<Fill> fill(static_cast<size_t>(cw) * ch, Fill{});
        parallelRows(ch, [&](int cy0, int cy1) {
            for (int cy = cy0; cy < cy1; ++cy) {
                for (int qy = cy * CELL; qy < std::min(gh, (cy + 1) * CELL); ++qy) {
                    for (int qx = 0; qx < gw; ++qx) {
                        if (!highlightFill || !(hlDenom_[static_cast<size_t>(qy) * gw + qx] > 0.15f)) continue;
                        float base[4], hl[4], uBase;
                        const float valid = evaluate(qx, qy, base, hl, uBase);
                        const float w = valid * (1.0f - uBase);
                        if (w < 0.9f) continue;
                        // Desaturated: a filled value can land below WhiteLevel, where a raw clipped channel shows purple.
                        float hlSafe[4];
                        desaturateClippedBlock(hl, hlSafe, satLoFrac, satHiFrac, range * headroom,
                                               /*capToRange=*/true);
                        Fill& c = fill[static_cast<size_t>(cy) * cw + qx / CELL];
                        for (int k = 0; k < 4; ++k) c.v[k] += w * hlSafe[k];
                        c.w += w;
                    }
                }
            }
        });
        for (Fill& c : fill) {
            if (!(c.w > 0.0f)) continue;
            for (float& v : c.v) v /= c.w;
            c.w = 1.0f;
        }
        std::vector<Fill> next;
        for (int pass = 0; pass < REACH; ++pass) {
            next = fill;
            for (int cy = 0; cy < ch; ++cy) {
                for (int cx = 0; cx < cw; ++cx) {
                    Fill& out = next[static_cast<size_t>(cy) * cw + cx];
                    if (out.w > 0.0f) continue;
                    int n = 0;
                    for (int y = std::max(0, cy - 1); y <= std::min(ch - 1, cy + 1); ++y) {
                        for (int x = std::max(0, cx - 1); x <= std::min(cw - 1, cx + 1); ++x) {
                            const Fill& c = fill[static_cast<size_t>(y) * cw + x];
                            if (!(c.w > 0.0f)) continue;
                            for (int k = 0; k < 4; ++k) out.v[k] += c.v[k];
                            ++n;
                        }
                    }
                    if (n == 0) continue;
                    for (float& v : out.v) v /= static_cast<float>(n);
                    out.w = 1.0f;
                }
            }
            fill.swap(next);
        }
        auto fillAt = [&](int qx, int qy, float out[4]) -> bool {
            const float fx = (qx + 0.5f) / CELL - 0.5f, fy = (qy + 0.5f) / CELL - 0.5f;
            const int x0 = static_cast<int>(std::floor(fx)), y0 = static_cast<int>(std::floor(fy));
            float sum = 0.0f;
            for (int k = 0; k < 4; ++k) out[k] = 0.0f;
            for (int j = 0; j < 2; ++j) {
                for (int i = 0; i < 2; ++i) {
                    const Fill& c = fill[static_cast<size_t>(std::clamp(y0 + j, 0, ch - 1)) * cw +
                                         std::clamp(x0 + i, 0, cw - 1)];
                    const float w = c.w * (i ? fx - x0 : 1.0f - (fx - x0)) * (j ? fy - y0 : 1.0f - (fy - y0));
                    for (int k = 0; k < 4; ++k) out[k] += w * c.v[k];
                    sum += w;
                }
            }
            if (!(sum > 1e-4f)) return false;
            for (int k = 0; k < 4; ++k) out[k] /= sum;
            return true;
        };

        parallelRows(gh, [&](int qy0, int qy1) {
            for (int qy = qy0; qy < qy1; ++qy) {
                for (int qx = 0; qx < gw; ++qx) {
                    float base[4];
                    float hl[4] = {};
                    float uBase = 1.0f;
                    const float hlValid = evaluate(qx, qy, base, hl, uBase);
                    if (uBase < 1.0f) {
                        float baseSafe[4];
                        desaturateClippedBlock(base, baseSafe, satLoFrac, satHiFrac, clipRange);
                        float hlSafe[4] = {};
                        if (hlDenom_[static_cast<size_t>(qy) * gw + qx] > 0.15f) {
                            desaturateClippedBlock(hl, hlSafe, satLoFrac, satHiFrac, range * headroom,
                                                   /*capToRange=*/true);
                        }
                        float fallback[4];
                        float around[4];
                        float fillT = smoothstep(0.7f, 1.0f, 1.0f - uBase);
                        const bool filled = fillT > 0.0f && fillAt(qx, qy, around);
                        if (filled) {
                            // uBase is the most clipped channel's. A channel that isn't clipped is measured, and the
                            // level from around must not contradict it (a red light with only R clipped, by a white wall).
                            float agree = 1.0f;
                            for (int k = 0; k < 4; ++k) {
                                const float uPix = unclippedWeight(base[k] + black_[k], satLo, satHi);
                                agree = std::min(agree, 1.0f - uPix * smoothstep(0.18f * range, 0.43f * range,
                                                                                around[k] - base[k]));
                            }
                            fillT *= agree;
                        }
                        for (int k = 0; k < 4; ++k) {
                            fallback[k] = filled ? baseSafe[k] + std::max(0.0f, around[k] - baseSafe[k]) * fillT
                                                 : baseSafe[k];
                        }
                        const float wHl = (1.0f - uBase) * hlValid;
                        const float wFallback = (1.0f - uBase) * (1.0f - hlValid);
                        // Preserve the raw clipped ceiling when hl is used at full weight (wHl == 1) so downstream raw
                        // decoders still see true WhiteLevel on double-clipped highlights instead of a desaturated
                        // lower ceiling; whenever wHl < 1 pulls pixels below WhiteLevel, desaturate hl via hlSafe so
                        // blended transitions never turn purple.
                        const float keepRawHl = smoothstep(0.99f, 1.0f, wHl);
                        for (int k = 0; k < 4; ++k) {
                            const float hlUse = hlSafe[k] + (hl[k] - hlSafe[k]) * keepRawHl;
                            // Crossfade unclipped base -> hlUse directly when hl is valid (avoiding a desaturated
                            // grey dip on warm highlight transitions); only use baseSafe where hl is rejected.
                            const float outLin = uBase * base[k] + wHl * hlUse + wFallback * fallback[k];
                            const int y = 2 * qy + (k >> 1);
                            const int x = 2 * qx + (k & 1);
                            const size_t pi = static_cast<size_t>(y) * width_ + x;
                            const float v = outPedestal + outLin * outScale;
                            raw[pi] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, 65535L));
                        }
                    } else {
                        for (int k = 0; k < 4; ++k) {
                            const int y = 2 * qy + (k >> 1);
                            const int x = 2 * qx + (k & 1);
                            const size_t pi = static_cast<size_t>(y) * width_ + x;
                            const float v = outPedestal + base[k] * outScale;
                            raw[pi] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, 65535L));
                        }
                    }
                }
            }
        });
        if (height_ > 2 * gh) {
            for (int y = 2 * gh; y < height_; ++y) {
                for (int x = 0; x < width_; ++x) {
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    const float lin = static_cast<float>(raw[i]) - black_[(y & 1) * 2 + (x & 1)];
                    const float v = outPedestal + lin * outScale;
                    raw[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, 65535L));
                }
            }
        }
        if (width_ > 2 * gw) {
            for (int y = 0; y < 2 * gh; ++y) {
                for (int x = 2 * gw; x < width_; ++x) {
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    const float lin = static_cast<float>(raw[i]) - black_[(y & 1) * 2 + (x & 1)];
                    const float v = outPedestal + lin * outScale;
                    raw[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, 65535L));
                }
            }
        }
    } else {
        std::memcpy(outputLevels_.black, black_, sizeof black_);
        outputLevels_.white = white_;
        outputLevels_.extraBaselineEv = 0.0f;
        parallelRows(2 * gh, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) {
                for (int x = 0; x < 2 * gw; ++x) {  // an odd last row or column stays the reference's
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    if (raw[i] >= sat) continue;  // clipped in the reference: stays clipped
                    const float d = denom_[static_cast<size_t>(y >> 1) * gw + (x >> 1)];
                    const float v = num_[i] / d + black_[(y & 1) * 2 + (x & 1)];
                    raw[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, static_cast<long>(top)));
                }
            }
        });
    }
    std::vector<float>().swap(num_);
    std::vector<float>().swap(hlNum_);
    std::vector<float>().swap(hlDenom_);
    if (underMergedDenoise) denoiseUnderMerged(raw, outScale, outPedestal);
    std::vector<float>().swap(denom_);
    refPyramid_.clear();
    finished_ = true;
    return raw.data();
}

void BurstMerger::denoiseUnderMerged(std::vector<uint16_t>& raw, float outScale, float outPedestal) {
    // denom_ is now the frame count map: how many reference-equivalent frames (by weight) went into each block. Most of
    // the frame has the full count; the strip along the edges that the hand shake took out of view in some frames has
    // fewer, as have moving things the merge kept from the reference. Those parts keep more of a single frame's noise
    // than the rest, which the develop's denoise (set for the whole frame from the burst's effective frames) left
    // visible as a noisy border. Here they get a raw-domain denoise that brings their noise down towards the rest: an
    // edge-aware average of the 5x5 nearest samples of the same CFA colour, blended in by how many frames are missing.
    const int gw = width_ / 2, gh = height_ / 2;
    if (gw < 3 || gh < 3) return;
    const bool scaled = outScale != 1.0f || outPedestal != 0.0f;
    const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
    const float range = std::max(1.0f, white_ - meanBlack);
    const float refRange = range * outScale;
    const float satLo = clip_ - saturationMargin(range, noiseScale_, noiseOffset_) - 0.10f * range;
    const float sat = scaled ? outPedestal + (satLo - meanBlack) * outScale : (clip_ - 2.0f);

    // The full count: a high percentile over blocks, so occasional lower weights don't distort the baseline count.
    std::vector<float> sample;
    sample.reserve(static_cast<size_t>(gw / 8 + 1) * (gh / 8 + 1));
    for (int y = 4; y < gh; y += 8) {
        for (int x = 4; x < gw; x += 8) {
            sample.push_back(denom_[static_cast<size_t>(y) * gw + x]);
        }
    }
    if (sample.empty()) return;
    const size_t k = sample.size() * 9 / 10;
    std::nth_element(sample.begin(), sample.begin() + k, sample.end());
    const float full = sample[k];
    if (full < 1.5f) return;  // nothing was merged anywhere

    // Blend t for a block with `count` frames: its noise variance is about full/count times the rest's. Averaging n
    // similar samples (the centre among them) and blending by t leaves 1 - a(2t - t^2) of the variance, a = 1 - 1/n;
    // t is solved for count/full of it, at most 1. n is the average's effective sample count on flat areas.
    constexpr float N_AVERAGE = 10.0f;
    constexpr float A = 1.0f - 1.0f / N_AVERAGE;
    constexpr float MIN_RATIO = 1.25f;  // closer to the full count than this: left alone
    auto blendFor = [&](float count) {
        const float ratio = full / std::max(count, 1.0f);
        if (ratio < MIN_RATIO) return 0.0f;
        const float u = (1.0f - 1.0f / ratio) / A;
        return u >= 1.0f ? 1.0f : 1.0f - std::sqrt(1.0f - u);
    };

    // Spatial weights over the 5x5 same-colour taps (2 raw px apart), Gaussian sigma 1.5 taps.
    float spatial[5][5];
    for (int j = 0; j < 5; ++j)
        for (int i = 0; i < 5; ++i) spatial[j][i] = std::exp(-((i - 2) * (i - 2) + (j - 2) * (j - 2)) / (2.0f * 2.25f));

    // Results go to a list per row and are written after all rows are done: the average reads unfiltered neighbours.
    std::vector<std::vector<std::pair<int, uint16_t>>> changed(height_);
    parallelRows(2 * gh, [&](int y0, int y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < 2 * gw; ++x) {
                const size_t i = static_cast<size_t>(y) * width_ + x;
                if (raw[i] >= sat) continue;  // clipped or extended highlight: keep crisp
                const float count = denom_[static_cast<size_t>(y >> 1) * gw + (x >> 1)];
                const float t = blendFor(count);
                if (t <= 0.0f) continue;
                const float b = scaled ? outPedestal : black_[(y & 1) * 2 + (x & 1)];
                const float c = static_cast<float>(raw[i]) - b;
                // Range weight: differences beyond ~2.5 sigma of this block's noise (one frame's over its count) are
                // detail and stay.
                const float var = greyVar(std::max(0.0f, c) / refRange) * 4.0f * refRange * refRange / std::max(count, 1.0f);
                const float inv = 1.0f / (2.0f * 6.25f * 2.0f * var);
                float sum = 0.0f, wsum = 0.0f;
                for (int j = -2; j <= 2; ++j) {
                    const int ny = y + 2 * j;
                    if (ny < 0 || ny >= 2 * gh) continue;
                    for (int ii = -2; ii <= 2; ++ii) {
                        const int nx = x + 2 * ii;
                        if (nx < 0 || nx >= 2 * gw) continue;
                        const uint16_t nv = raw[static_cast<size_t>(ny) * width_ + nx];
                        if (nv >= sat) continue;
                        const float d = static_cast<float>(nv) - b - c;
                        const float w = spatial[j + 2][ii + 2] * std::exp(-d * d * inv);
                        sum += w * (static_cast<float>(nv) - b);
                        wsum += w;
                    }
                }
                const float v = c + t * (sum / wsum - c) + b;  // the centre is a tap with weight 1: wsum >= 1
                changed[y].emplace_back(x, static_cast<uint16_t>(std::clamp(std::lround(v), 0L, static_cast<long>(sat))));
            }
        }
    });
    for (int y = 0; y < height_; ++y)
        for (const auto& [x, v] : changed[y]) raw[static_cast<size_t>(y) * width_ + x] = v;
}

RawRingBuffer::RawRingBuffer(int capacity, int width, int height)
    : capacity_(std::max(1, capacity)), width_(width), height_(height), slots_(static_cast<size_t>(capacity_)) {}

RawRingBuffer::~RawRingBuffer() {
    std::unique_lock<std::mutex> lock(mutex_);
    unpinned_.wait(lock, [this] { return pinned_ < 0; });
}

bool RawRingBuffer::push(const uint8_t* data, int rowStride, int64_t timestampNs) {
    if (!data || width_ < 2 || height_ < 2 || rowStride < width_ * 2) return false;
    std::lock_guard<std::mutex> lock(mutex_);
    // The viewfinder is uploading the oldest frame: it stays, the next oldest is replaced.
    if (writePos_ == pinned_) {
        if (capacity_ < 2) return false;
        writePos_ = (writePos_ + 1) % capacity_;
    }
    Slot& slot = slots_[static_cast<size_t>(writePos_)];
    const size_t pixels = static_cast<size_t>(width_) * height_;
    if (slot.raw.size() != pixels) slot.raw.resize(pixels);
    for (int y = 0; y < height_; ++y) {
        std::memcpy(slot.raw.data() + static_cast<size_t>(y) * width_, data + static_cast<size_t>(y) * rowStride,
                    static_cast<size_t>(width_) * sizeof(uint16_t));
    }
    slot.timestampNs = timestampNs;
    slot.seq = nextSeq_++;
    slot.valid = true;
    writePos_ = (writePos_ + 1) % capacity_;
    return true;
}

std::vector<int64_t> RawRingBuffer::timestamps() const {
    std::lock_guard<std::mutex> lock(mutex_);
    std::vector<std::pair<uint64_t, int64_t>> ordered;
    ordered.reserve(slots_.size());
    for (const auto& s : slots_) {
        if (s.valid) ordered.emplace_back(s.seq, s.timestampNs);
    }
    std::sort(ordered.begin(), ordered.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    std::vector<int64_t> out;
    out.reserve(ordered.size());
    for (const auto& p : ordered) out.push_back(p.second);
    return out;
}

std::vector<int64_t> RawRingBuffer::drainTo(BurstMerger& merger, const std::vector<int64_t>& orderedTimestamps) {
    std::vector<std::pair<int64_t, std::vector<uint16_t>>> picked;
    {
        std::unique_lock<std::mutex> lock(mutex_);
        unpinned_.wait(lock, [this] { return pinned_ < 0; });
        picked.reserve(orderedTimestamps.size());
        for (int64_t ts : orderedTimestamps) {
            for (auto& s : slots_) {
                if (s.valid && s.timestampNs == ts) {
                    s.valid = false;
                    picked.emplace_back(ts, std::move(s.raw));
                    std::vector<uint16_t>().swap(s.raw);
                    break;
                }
            }
        }
        // Release any unpicked slots as well so native RAM stays flat while the merger runs.
        for (auto& s : slots_) {
            s.valid = false;
            std::vector<uint16_t>().swap(s.raw);
        }
        writePos_ = 0;
    }
    std::vector<int64_t> moved;
    moved.reserve(picked.size());
    for (auto& [ts, raw] : picked) {
        if (merger.addOwnedFrame(std::move(raw), 0.0) >= 0) moved.push_back(ts);
    }
    return moved;
}

int64_t RawRingBuffer::copyFrame(int64_t timestampNs, uint8_t* dst, size_t dstBytes) const {
    const size_t needed = static_cast<size_t>(width_) * height_ * sizeof(uint16_t);
    if (!dst || dstBytes < needed) return 0;
    std::lock_guard<std::mutex> lock(mutex_);
    const Slot* chosen = nullptr;
    if (timestampNs != 0) {
        for (const auto& s : slots_) {
            if (s.valid && s.timestampNs == timestampNs) {
                chosen = &s;
                break;
            }
        }
    } else {
        for (const auto& s : slots_) {
            if (s.valid && (!chosen || s.seq > chosen->seq)) chosen = &s;
        }
    }
    if (!chosen || chosen->raw.size() * sizeof(uint16_t) != needed) return 0;
    std::memcpy(dst, chosen->raw.data(), needed);
    return chosen->timestampNs;
}

void RawRingBuffer::clear() {
    std::unique_lock<std::mutex> lock(mutex_);
    unpinned_.wait(lock, [this] { return pinned_ < 0; });
    for (auto& s : slots_) {
        s.valid = false;
        std::vector<uint16_t>().swap(s.raw);
    }
    writePos_ = 0;
}

const uint16_t* RawRingBuffer::pin(int64_t timestampNs, int64_t* pinnedTs) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (pinned_ >= 0) return nullptr;
    const size_t pixels = static_cast<size_t>(width_) * height_;
    int chosen = -1;
    for (int i = 0; i < capacity_; ++i) {
        const Slot& s = slots_[static_cast<size_t>(i)];
        if (!s.valid || s.raw.size() != pixels) continue;
        if (timestampNs != 0 && s.timestampNs == timestampNs) {
            chosen = i;
            break;
        }
        if (chosen < 0 || s.seq > slots_[static_cast<size_t>(chosen)].seq) chosen = i;
    }
    if (chosen < 0) return nullptr;
    pinned_ = chosen;
    if (pinnedTs) *pinnedTs = slots_[static_cast<size_t>(chosen)].timestampNs;
    return slots_[static_cast<size_t>(chosen)].raw.data();
}

void RawRingBuffer::unpin() {
    std::lock_guard<std::mutex> lock(mutex_);
    pinned_ = -1;
    // Notified under the lock: the destructor may be waiting, and must not free the variable before this returns.
    unpinned_.notify_all();
}

std::vector<BurstMerger::Plane> buildGreyPyramid(const uint8_t* plane, int rowStride, int width, int height,
                                                 const float black[4], float white, float relGain,
                                                 bool trackClipped, float clip) {
    Plane l0;
    l0.w = width / 2;
    l0.h = height / 2;
    if (l0.w < 1 || l0.h < 1 || !plane) return {};
    l0.px.assign(static_cast<size_t>(l0.w) * l0.h, 0.0f);
    if (trackClipped) l0.clipped.assign(static_cast<size_t>(l0.w) * l0.h, 0);

    const float b0 = black ? black[0] : 0.0f;
    const float b1 = black ? black[1] : 0.0f;
    const float b2 = black ? black[2] : 0.0f;
    const float b3 = black ? black[3] : 0.0f;
    const float bMean = 0.25f * (b0 + b1 + b2 + b3);
    const float range = (white > bMean + 1.0f) ? (white - bMean) : 1023.0f;
    const float invRange = (relGain > 0.0f ? relGain : 1.0f) / range;
    const float top = clip > 0.0f ? clip : white;
    const float clipCut = (white > bMean + 1.0f) ? (top - std::max(4.0f, 0.02f * range)) : 65535.0f;

    parallelRows(l0.h, [&](int y0, int y1) {
        for (int gy = y0; gy < y1; ++gy) {
            const auto* r0 = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(gy * 2) * rowStride);
            const auto* r1 = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(gy * 2 + 1) * rowStride);
            float* dst = l0.px.data() + static_cast<size_t>(gy) * l0.w;
            uint8_t* clp = trackClipped ? (l0.clipped.data() + static_cast<size_t>(gy) * l0.w) : nullptr;
            for (int gx = 0; gx < l0.w; ++gx) {
                const float s0 = static_cast<float>(r0[gx * 2]);
                const float s1 = static_cast<float>(r0[gx * 2 + 1]);
                const float s2 = static_cast<float>(r1[gx * 2]);
                const float s3 = static_cast<float>(r1[gx * 2 + 1]);
                const float avg = 0.25f * ((s0 - b0) + (s1 - b1) + (s2 - b2) + (s3 - b3));
                dst[gx] = std::max(0.0f, avg) * invRange;
                if (clp) {
                    clp[gx] = (s0 >= clipCut || s1 >= clipCut || s2 >= clipCut || s3 >= clipCut) ? 1 : 0;
                }
            }
        }
    });
    return pyramid(std::move(l0));
}

BurstMerger::Shift alignGlobalPyramid(const std::vector<BurstMerger::Plane>& refPyr,
                                      const std::vector<BurstMerger::Plane>& altPyr,
                                      bool useClipResidual, float cap) {
    Shift best{0, 0};
    if (refPyr.size() < 4 || altPyr.size() < 4) return best;
    const float safeCap = std::max(1e-4f, cap);
    static constexpr int kScaleDown[3] = {2, 4, 4};

    bool initialized = false;
    for (int lvl = 3; lvl >= 0; --lvl) {
        const Plane& r = refPyr[static_cast<size_t>(lvl)];
        const Plane& a = altPyr[static_cast<size_t>(lvl)];
        if (r.w != a.w || r.h != a.h || r.w < 16 || r.h < 16) continue;

        int radius;
        if (!initialized) {
            best = {0, 0};
            const int baseRadius = (lvl == 3) ? 2 : (lvl == 2 ? 4 : 6);
            radius = std::min(baseRadius, std::max(1, std::min(r.w, r.h) / 4));
            initialized = true;
        } else {
            best.dx *= kScaleDown[lvl];
            best.dy *= kScaleDown[lvl];
            const int baseRadius = (lvl == 0) ? 2 : kScaleDown[lvl];
            radius = std::min(baseRadius, std::max(1, std::min(r.w, r.h) / 4));
        }

        const int step = (lvl == 0 && static_cast<size_t>(r.w) * r.h > 250000) ? 2 : 1;
        const bool clipMode = useClipResidual && !r.clipped.empty() && !a.clipped.empty();
        // Evaluate every candidate on the same interior reference window so shifting a moving region (e.g. water at
        // the bottom edge) out of frame cannot artificially reduce the mean residual.
        const int maxAbsX = std::abs(best.dx) + radius;
        const int maxAbsY = std::abs(best.dy) + radius;
        const bool fixedWindow = (r.w > 2 * maxAbsX + 4) && (r.h > 2 * maxAbsY + 4);
        const int64_t minOverlap = std::max<int64_t>(16, (static_cast<int64_t>(r.w / step) * (r.h / step)) / 4);

        Shift lvlBest = best;
        double bestCost = std::numeric_limits<double>::infinity();
        for (int oy = -radius; oy <= radius; ++oy) {
            for (int ox = -radius; ox <= radius; ++ox) {
                const int sx = best.dx + ox;
                const int sy = best.dy + oy;
                const int x0 = fixedWindow ? maxAbsX : std::max(0, -sx);
                const int x1 = fixedWindow ? (r.w - maxAbsX) : std::min(r.w, r.w - sx);
                const int y0 = fixedWindow ? maxAbsY : std::max(0, -sy);
                const int y1 = fixedWindow ? (r.h - maxAbsY) : std::min(r.h, r.h - sy);
                if (x0 >= x1 || y0 >= y1) continue;

                double sum = 0.0;
                int64_t count = 0;
                for (int y = y0; y < y1; y += step) {
                    const float* rRow = r.px.data() + static_cast<size_t>(y) * r.w;
                    const float* aRow = a.px.data() + static_cast<size_t>(y + sy) * a.w + sx;
                    if (clipMode) {
                        const uint8_t* rcRow = r.clipped.data() + static_cast<size_t>(y) * r.w;
                        const uint8_t* acRow = a.clipped.data() + static_cast<size_t>(y + sy) * a.w + sx;
                        for (int x = x0; x < x1; x += step) {
                            const float d = std::fabs(residual(rRow[x], rcRow[x], aRow[x], acRow[x]));
                            sum += std::min(d, safeCap);
                            ++count;
                        }
                    } else {
                        for (int x = x0; x < x1; x += step) {
                            const float d = std::fabs(aRow[x] - rRow[x]);
                            sum += std::min(d, safeCap);
                            ++count;
                        }
                    }
                }
                if (!fixedWindow && count < minOverlap) continue;
                if (count == 0) continue;
                const double cost = sum / static_cast<double>(count);
                const int dist = sx * sx + sy * sy;
                const int bestDist = lvlBest.dx * lvlBest.dx + lvlBest.dy * lvlBest.dy;
                if (cost + 1e-7 < bestCost || (std::fabs(cost - bestCost) <= 1e-7 && dist < bestDist)) {
                    bestCost = cost;
                    lvlBest = {sx, sy};
                }
            }
        }
        best = lvlBest;
    }
    return best;
}

}  // namespace rawboy
