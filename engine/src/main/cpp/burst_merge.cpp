#include "burst_merge.h"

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
                uint8_t c = 0;
                for (int j = 0; j < f; ++j) {
                    for (int i = 0; i < f; ++i) {
                        s += in.at(x * f + i, y * f + j);
                        if (hasClip) c |= in.isClipped(x * f + i, y * f + j);
                    }
                }
                const size_t idx = static_cast<size_t>(y) * out.w + x;
                out.px[idx] = s * inv;
                if (hasClip) out.clipped[idx] = c;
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
    const float d = av - rv;
    if (rClip && d > 0.0f) return 0.0f;
    if (aClip && d < 0.0f) return 0.0f;
    return d;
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
    : width_(width), height_(height), white_(white), noiseScale_(noiseScale), noiseOffset_(noiseOffset),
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
    const float satLo = white_ - margin - 0.08f * range;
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
    refPyramid_ = pyramid(grey(f.raw, f.gain));
    num_.resize(f.raw.size());
    if (extendHighlights_) {
        // Per-pixel weight fades smoothly to 0 well below sensor clip so noisy saturated pixels never drag down
        // recovered highlights from underexposed bracket frames.
        const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
        const float range = std::max(1.0f, white_ - meanBlack);
        const float satHi = white_ - saturationMargin(range, noiseScale_, noiseOffset_);
        const float satLo = satHi - 0.08f * range;
        denomPix_.resize(f.raw.size());
        parallelRows(height_, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) {
                for (int x = 0; x < width_; ++x) {
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    const float b = black_[(y & 1) * 2 + (x & 1)];
                    const float rawVal = static_cast<float>(f.raw[i]);
                    const float rw = unclippedWeight(rawVal, satLo, satHi);
                    num_[i] = rw * (rawVal - b);
                    denomPix_[i] = rw;
                }
            }
        });
    } else {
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
}

std::vector<BurstMerger::Shift> BurstMerger::align(const std::vector<Plane>& alt) const {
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
    auto error = [](const Plane& r, const Plane& a, int ox, int oy, int size, int dx, int dy, float bound) {
        float e = 0.0f;
        const bool hasClip = !r.clipped.empty() && !a.clipped.empty();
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
        if (!r.clipped.empty()) {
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
    const std::vector<Plane> alt = pyramid(grey(f.raw, f.gain));
    const std::vector<Shift> shifts = align(alt);
    const Plane& a = alt[0];
    const Plane& r0 = refPyramid_[0];
    const float gain = static_cast<float>(refGain_ / f.gain);
    const float relGain = static_cast<float>(f.gain / refGain_);
    if (flatVar_ == 0.0f && !(noiseScale_ > 0.0f || noiseOffset_ > 0.0f)) {
        const float pairRatio = 1.0f + 1.0f / std::max(1e-4f, relGain * relGain);
        flatVar_ = estimateNoise(r0, a) * 2.0f / pairRatio;
    }

    const std::vector<uint16_t>& refRaw = ref_->raw;  // the reference is never freed before finish()
    const float sat = white_ - 2.0f;  // samples this close to the clip count as clipped
    const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
    const float range = std::max(1.0f, white_ - meanBlack);
    const float satHi = white_ - saturationMargin(range, noiseScale_, noiseOffset_);
    const float satLo = satHi - 0.08f * range;
    const int gw = width_ / 2;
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
                    const float varAlt = extendHighlights_ ? altGreyVar(level, relGain) : varRef;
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
                                ? (extendHighlights_
                                       ? residual(r0.at(px, py), r0.isClipped(px, py), a.at(ax, ay), a.isClipped(ax, ay))
                                       : a.at(ax, ay) - r0.at(px, py))
                                : 0.0f;
                            diff[(y + 1) * (GREY_TILE + 2) + (x + 1)] = d;
                            if (altIn && x >= 0 && y >= 0 && x < GREY_TILE && y < GREY_TILE && px >= 0 && py >= 0 &&
                                px < r0.w && py < r0.h) {
                                d2 += d * d;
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
                            for (int j = 0; j < 3; ++j) {
                                for (int i = 0; i < 3; ++i) md += diff[(y + j) * (GREY_TILE + 2) + (x + i)];
                            }
                            md /= 9.0f;
                            const float q = md * md / pixelVar;
                            pixW[y * GREY_TILE + x] = tileW / (1.0f + q * q);
                        }
                    }

                    if (extendHighlights_) {
                        // Inverse-variance weight relative to a 0 EV frame: underexposed frames barely touch shadows
                        // (so they never add amplified noise), while seamlessly taking over where the reference clips.
                        const float snrW = relGain != 1.0f ? std::min(1.0f, varRef / std::max(1e-12f, varAlt)) : 1.0f;
                        const float altPixStd = std::sqrt(varAlt * 4.0f) * range;
                        const bool darkerFrame = gain > 1.05f;
                        for (int qy = std::max(0, gy); qy < std::min(height_ / 2, gy + GREY_TILE); ++qy) {
                            const int ky = qy - gy;
                            if (qy + s.dy < 0 || qy + s.dy >= height_ / 2) continue;
                            for (int qx = std::max(0, gx); qx < std::min(gw, gx + GREY_TILE); ++qx) {
                                const int kx = qx - gx;
                                if (qx + s.dx < 0 || qx + s.dx >= gw) continue;
                                const float wBlock = win[ky] * win[kx] * pixW[ky * GREY_TILE + kx];
                                if (wBlock <= 0.0f) continue;
                                for (int j = 0; j < 2; ++j) {
                                    const int y = 2 * qy + j;
                                    const int ay = y + 2 * s.dy;
                                    for (int i = 0; i < 2; ++i) {
                                        const int x = 2 * qx + i;
                                        const int ax = x + 2 * s.dx;
                                        const size_t pi = static_cast<size_t>(y) * width_ + x;
                                        const int ch = j * 2 + i;
                                        const float b = black_[ch];
                                        const float refSample = static_cast<float>(refRaw[pi]);
                                        const float altSample = static_cast<float>(f.raw[static_cast<size_t>(ay) * width_ + ax]);
                                        const float aw = unclippedWeight(altSample, satLo, satHi);
                                        if (aw > 0.0f) {
                                            const float v = (altSample - b) * gain;
                                            // If the reference saturated here, a darker reading from a bracket frame
                                            // contradicts clipping (e.g. a small bright highlight moved away).
                                            if (darkerFrame && refSample >= satLo && v < (refSample - b) - 3.5f * altPixStd) {
                                                continue;
                                            }
                                            const float w = wBlock * snrW * aw;
                                            num_[pi] += w * v;
                                            denomPix_[pi] += w;
                                        } else if (darkerFrame && refSample >= satHi) {
                                            // Both reference and darker frame saturated (e.g. the sun's disc): keep a
                                            // tiny floor at the darker frame's clip so the core doesn't drop darker
                                            // than its recovered halo, while any unclipped frame easily overrides it.
                                            const float wClip = 1e-4f * wBlock;
                                            num_[pi] += wClip * ((white_ - b) * gain);
                                            denomPix_[pi] += wClip;
                                        }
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
    const float sat = white_ - 2.0f;
    const float top = std::min(white_, 65535.0f);
    const int gw = width_ / 2, gh = height_ / 2;
    const bool extended = extendHighlights_ && maxHeadroomSeen_ > 1.15f;
    float outScale = 1.0f;
    float outPedestal = 0.0f;
    if (extended) {
        // Pack [0 .. headroom x refRange] into 16-bit integer DNG with a clean integer pedestal and extra BaselineExposure
        // so default renders stay identical while highlights above reference white survive linearly for postprocessing.
        const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
        const float range = std::max(1.0f, white_ - meanBlack);
        outPedestal = 256.0f;
        constexpr float outWhite = 65535.0f;
        outScale = (outWhite - outPedestal) / (range * maxHeadroomSeen_);
        for (int c = 0; c < 4; ++c) outputLevels_.black[c] = outPedestal;
        outputLevels_.white = outWhite;
        outputLevels_.extraBaselineEv = std::log2(maxHeadroomSeen_);
        parallelRows(height_, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) {
                for (int x = 0; x < width_; ++x) {
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    const float b = black_[(y & 1) * 2 + (x & 1)];
                    float lin;
                    if (y < 2 * gh && x < 2 * gw && denomPix_[i] > 1e-5f) {
                        lin = num_[i] / denomPix_[i];
                    } else {
                        lin = static_cast<float>(raw[i]) - b;
                    }
                    const float v = outPedestal + lin * outScale;
                    raw[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, 65535L));
                }
            }
        });
    } else if (extendHighlights_) {
        std::memcpy(outputLevels_.black, black_, sizeof black_);
        outputLevels_.white = white_;
        outputLevels_.extraBaselineEv = 0.0f;
        parallelRows(2 * gh, [&](int y0, int y1) {
            for (int y = y0; y < y1; ++y) {
                for (int x = 0; x < 2 * gw; ++x) {
                    const size_t i = static_cast<size_t>(y) * width_ + x;
                    if (raw[i] >= sat || denomPix_[i] <= 1e-5f) continue;
                    const float v = num_[i] / denomPix_[i] + black_[(y & 1) * 2 + (x & 1)];
                    raw[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, static_cast<long>(top)));
                }
            }
        });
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
    if (underMergedDenoise) denoiseUnderMerged(raw, outScale, outPedestal);
    std::vector<float>().swap(denom_);
    std::vector<float>().swap(denomPix_);
    refPyramid_.clear();
    finished_ = true;
    return raw.data();
}

void BurstMerger::denoiseUnderMerged(std::vector<uint16_t>& raw, float outScale, float outPedestal) {
    // denom_ (or denomPix_ in extendHighlights mode) is now the frame count map: how many reference-equivalent frames
    // (by weight) went into each block/pixel. Most of the frame has the full count; the strip along the edges that the
    // hand shake took out of view in some frames has fewer, as have moving things the merge kept from the reference.
    // Those parts keep more of a single frame's noise than the rest, which the develop's denoise (set for the whole
    // frame from the burst's effective frames) left visible as a noisy border. Here they get a raw-domain denoise that
    // brings their noise down towards the rest: an edge-aware average of the 5x5 nearest samples of the same CFA
    // colour, blended in by how many frames are missing.
    const int gw = width_ / 2, gh = height_ / 2;
    if (gw < 3 || gh < 3) return;
    const bool perPixel = extendHighlights_;
    const bool scaled = outScale != 1.0f || outPedestal != 0.0f;
    const float meanBlack = (black_[0] + black_[1] + black_[2] + black_[3]) * 0.25f;
    const float refRange = std::max(1.0f, white_ - meanBlack) * outScale;
    const float sat = scaled ? outPedestal + (white_ - 2.0f - meanBlack) * outScale : (white_ - 2.0f);

    // The full count: a high percentile over unclipped areas, so ordinary per-pixel weights a little under 1 (or large
    // clipped highlights that used only bracket frames) don't distort the baseline count.
    std::vector<float> sample;
    sample.reserve(static_cast<size_t>(gw / 8 + 1) * (gh / 8 + 1));
    for (int y = 4; y < gh; y += 8) {
        for (int x = 4; x < gw; x += 8) {
            if (perPixel) {
                const size_t pi = static_cast<size_t>(2 * y) * width_ + (2 * x);
                if (raw[pi] < sat && denomPix_[pi] > 0.5f) sample.push_back(denomPix_[pi]);
            } else {
                sample.push_back(denom_[static_cast<size_t>(y) * gw + x]);
            }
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
                const float count = perPixel ? denomPix_[i] : denom_[static_cast<size_t>(y >> 1) * gw + (x >> 1)];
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

}  // namespace rawboy
