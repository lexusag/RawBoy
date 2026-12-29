#pragma once
// Long exposure stacking (RawBoy Camera's Long exposure mode): raw frames of one long exposure are folded into a
// running accumulator as they arrive, so memory is fixed per-pixel independent of frame count (not growing with N):
//   Average:   running integer sum (uint32, 48 MB at 12 MP) divided by frame count at finish. Byte-identical to the
//              original Android implementation when alignMicroShake == false and extendHighlights == false.
//   Lighten:   per-sample maximum (uint16, 24 MB at 12 MP): moving lights leave trails, stars become star trails.
//   SigmaClip: 2-cluster majority outlier-rejecting mean (14 B/px ≈ 168 MB at 12 MP; Remove People & tripod night
//              stacking): erases transients crossing a minority of frames (start, middle, or end) while reducing
//              static noise by ~sqrt(accepted frames). Callers on memory-constrained devices should gate on available
//              RAM and fall back to Average.
//   Triple:    running mean + max + diff (= max - mean), 72 MB during accumulation at 12 MP.
//
// Bayer 2x2 order: `black4` is indexed as `(y & 1) * 2 + (x & 1)` in unrotated sensor coordinates (even ActiveArea
// origin, matching `extractDngStage1` and `BurstMerger`).
//
// Optional T4.3 features (opt-in, zero cost when disabled):
//   alignMicroShake:  coarse-to-fine global Bayer-safe translation alignment (4-level grey pyramid, truncated L1 cost)
//                     so braced handheld shots keep static edges crisp while water/clouds blur smoothly. Note: under
//                     large shake, the narrow out-of-frame border strip receives fewer samples (SigmaClip's border
//                     threshold seed can be slightly noisier than the interior).
//   extendHighlights: optional underexposed (-2 EV) tail frames recover stationary sun/lamp highlights into a 16-bit
//                     extended linear range ([256..65535]) with 2x2-block-coupled blending (+6 B/px ≈ 72 MB lazily
//                     allocated at 12 MP while tail frames are folded) and outputLevels().
#include "burst_merge.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <vector>

namespace rawboy {

enum class LongExposureMode : int {
    Average = 0,
    Lighten = 1,
    SigmaClip = 2,
    Triple = 3,
};

class LongExposure {
public:
    /** Legacy Android-compatible constructor: Average (lighten = false) or Lighten (lighten = true), byte-identical. */
    LongExposure(int width, int height, bool lighten)
        : LongExposure(width, height, lighten ? LongExposureMode::Lighten : LongExposureMode::Average) {}

    /**
     * Extended constructor supporting SigmaClip, Triple, optional global micro-shake alignment, and optional -2 EV
     * static highlight protection.
     */
    LongExposure(int width, int height, LongExposureMode mode, const float* black4 = nullptr, float white = 0.0f,
                 float noiseScale = 0.0f, float noiseOffset = 0.0f, bool alignMicroShake = false,
                 bool extendHighlights = false, float sigmaK = 3.5f)
        : width_(width), height_(height), mode_(mode), white_(white), noiseScale_(noiseScale),
          noiseOffset_(noiseOffset), alignMicroShake_(alignMicroShake), extendHighlights_(extendHighlights),
          sigmaK_(sigmaK > 0.5f ? sigmaK : 3.5f) {
        if (black4) {
            std::memcpy(black_, black4, sizeof(black_));
        }
        std::memcpy(outputLevels_.black, black_, sizeof(black_));
        outputLevels_.white = white_;
        outputLevels_.extraBaselineEv = 0.0f;

        const size_t n = static_cast<size_t>(width) * height;
        switch (mode_) {
            case LongExposureMode::Average:
                sum_.assign(n, 0);
                if (alignMicroShake_) count_.assign(n, 0);
                break;
            case LongExposureMode::Lighten:
                max_.assign(n, 0);
                break;
            case LongExposureMode::SigmaClip:
                sumA_.assign(n, 0.0f);
                sumB_.assign(n, 0.0f);
                countA_.assign(n, 0);
                countB_.assign(n, 0);
                madA16_.assign(n, 0);
                break;
            case LongExposureMode::Triple:
                sum_.assign(n, 0);
                max_.assign(n, 0);
                if (alignMicroShake_) count_.assign(n, 0);
                break;
        }
    }

    /**
     * As [BurstMerger::detectClip]: the highlight frames take over at the level the first frame really clips at. Call
     * before the first frame; only matters with extendHighlights.
     */
    void detectClip() {
        if (frames_ == 0) detectClip_ = extendHighlights_;
    }

    /** Folds one 0 EV 16-bit Bayer plane (rowStride bytes per row) in; returns total normal frame count. */
    int addFrame(const uint8_t* plane, int rowStride) {
        if (!plane || rowStride < width_ * 2 || finished_) return frames_;
        if (frames_ == 0 && detectClip_) clip_ = findSensorClip(plane, rowStride, width_, height_, black_, white_);

        int sx = 0, sy = 0;
        if (alignMicroShake_) {
            if (frames_ == 0) {
                refPyr_ = buildGreyPyramid(plane, rowStride, width_, height_, black_, white_, 1.0f, extendHighlights_, clip_);
            } else if (!refPyr_.empty()) {
                auto altPyr = buildGreyPyramid(plane, rowStride, width_, height_, black_, white_, 1.0f, false);
                const auto s = alignGlobalPyramid(refPyr_, altPyr, false);
                sx = s.dx * 2;
                sy = s.dy * 2;
            }
        }
        lastShift_ = {sx, sy};

        // Fast, byte-identical paths for unaligned Average / Lighten.
        if (!alignMicroShake_ && mode_ == LongExposureMode::Average) {
            for (int y = 0; y < height_; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y) * rowStride);
                uint32_t* s = sum_.data() + static_cast<size_t>(y) * width_;
                for (int x = 0; x < width_; ++x) s[x] += row[x];
            }
            return ++frames_;
        }
        if (!alignMicroShake_ && mode_ == LongExposureMode::Lighten) {
            for (int y = 0; y < height_; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y) * rowStride);
                uint16_t* m = max_.data() + static_cast<size_t>(y) * width_;
                for (int x = 0; x < width_; ++x) m[x] = std::max(m[x], row[x]);
            }
            return ++frames_;
        }

        const int x0 = std::max(0, -sx);
        const int x1 = std::min(width_, width_ - sx);
        const int y0 = std::max(0, -sy);
        const int y1 = std::min(height_, height_ - sy);

        if (mode_ == LongExposureMode::Average) {
            for (int y = y0; y < y1; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y + sy) * rowStride);
                const size_t base = static_cast<size_t>(y) * width_;
                uint32_t* s = sum_.data() + base;
                uint16_t* c = count_.data() + base;
                for (int x = x0; x < x1; ++x) {
                    s[x] += row[x + sx];
                    if (c[x] < 65535) ++c[x];
                }
            }
        } else if (mode_ == LongExposureMode::Lighten) {
            for (int y = y0; y < y1; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y + sy) * rowStride);
                uint16_t* m = max_.data() + static_cast<size_t>(y) * width_;
                for (int x = x0; x < x1; ++x) m[x] = std::max(m[x], row[x + sx]);
            }
        } else if (mode_ == LongExposureMode::Triple) {
            const bool hasCount = !count_.empty();
            for (int y = y0; y < y1; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y + sy) * rowStride);
                const size_t base = static_cast<size_t>(y) * width_;
                uint32_t* s = sum_.data() + base;
                uint16_t* m = max_.data() + base;
                uint16_t* c = hasCount ? (count_.data() + base) : nullptr;
                for (int x = x0; x < x1; ++x) {
                    const uint16_t v = row[x + sx];
                    s[x] += v;
                    if (v > m[x]) m[x] = v;
                    if (c && c[x] < 65535) ++c[x];
                }
            }
        } else if (mode_ == LongExposureMode::SigmaClip) {
            const bool hasNoiseModel = (white_ > blackMean() + 1.0f) && (noiseScale_ > 0.0f || noiseOffset_ > 0.0f);
            const float bMean = blackMean();
            const float range = (white_ > bMean + 1.0f) ? (white_ - bMean) : 1023.0f;
            for (int y = y0; y < y1; ++y) {
                const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y + sy) * rowStride);
                const size_t base = static_cast<size_t>(y) * width_;
                const int siteRow = (y & 1) * 2;
                for (int x = x0; x < x1; ++x) {
                    const size_t idx = base + x;
                    const float v = static_cast<float>(row[x + sx]);
                    uint16_t ca = countA_[idx];
                    if (ca == 0) {
                        sumA_[idx] = v;
                        countA_[idx] = 1;
                        madA16_[idx] = 0;
                        continue;
                    }
                    const float meanA = sumA_[idx] / static_cast<float>(ca);
                    const float bk = black_[siteRow + (x & 1)];
                    const float threshA = sigmaThreshold(meanA, bk, range, hasNoiseModel, ca, madA16_[idx]);
                    const float diffA = std::fabs(v - meanA);
                    if (diffA <= threshA) {
                        if (ca < 65535) {
                            sumA_[idx] += v;
                            countA_[idx] = static_cast<uint16_t>(ca + 1);
                            const float prevMad = static_cast<float>(madA16_[idx]) * (1.0f / 16.0f);
                            const float denom = static_cast<float>(std::min<int>(ca + 1, 16));
                            const float nextMad = prevMad + (diffA - prevMad) / denom;
                            madA16_[idx] = static_cast<uint16_t>(std::clamp(nextMad * 16.0f, 0.0f, 65535.0f));
                        }
                        continue;
                    }

                    uint16_t cb = countB_[idx];
                    if (cb == 0) {
                        sumB_[idx] = v;
                        countB_[idx] = 1;
                        continue;
                    }
                    const float meanB = sumB_[idx] / static_cast<float>(cb);
                    const float threshB = sigmaThreshold(meanB, bk, range, hasNoiseModel, cb, madA16_[idx]);
                    if (std::fabs(v - meanB) <= threshB) {
                        if (cb < 65535) {
                            sumB_[idx] += v;
                            cb = static_cast<uint16_t>(cb + 1);
                            countB_[idx] = cb;
                        }
                        if (cb > ca) {
                            // Challenger overtook primary: swap so cluster A always holds the majority.
                            std::swap(sumA_[idx], sumB_[idx]);
                            std::swap(countA_[idx], countB_[idx]);
                            madA16_[idx] = 0;
                        }
                    } else if (cb <= 2) {
                        // Replace a tiny stale challenger so a persistent true background can still form.
                        sumB_[idx] = v;
                        countB_[idx] = 1;
                    }
                }
            }
        }

        return ++frames_;
    }

    /**
     * Folds one underexposed static highlight-protection tail frame (e.g. -2 EV, relGain ~= 4.0) into the highlight
     * accumulator. Only active when extendHighlights was enabled at construction and at least one 0 EV frame arrived.
     * Returns total highlight frames folded so far.
     */
    int addHighlightFrame(const uint8_t* plane, int rowStride, float relGain) {
        if (!extendHighlights_ || !plane || rowStride < width_ * 2 || frames_ == 0 || finished_ || !(relGain > 1.15f)) {
            return hlFrames_;
        }
        const size_t n = static_cast<size_t>(width_) * height_;
        if (hlSum_.empty()) {
            hlSum_.assign(n, 0);
            hlCount_.assign(n, 0);
        }

        int sx = 0, sy = 0;
        if (alignMicroShake_ && !refPyr_.empty()) {
            auto altPyr = buildGreyPyramid(plane, rowStride, width_, height_, black_, white_, relGain, true, clip_);
            const auto s = alignGlobalPyramid(refPyr_, altPyr, true);
            sx = s.dx * 2;
            sy = s.dy * 2;
        }
        lastShift_ = {sx, sy};

        const int x0 = std::max(0, -sx);
        const int x1 = std::min(width_, width_ - sx);
        const int y0 = std::max(0, -sy);
        const int y1 = std::min(height_, height_ - sy);
        for (int y = y0; y < y1; ++y) {
            const auto* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y + sy) * rowStride);
            const size_t base = static_cast<size_t>(y) * width_;
            uint32_t* hs = hlSum_.data() + base;
            uint16_t* hc = hlCount_.data() + base;
            for (int x = x0; x < x1; ++x) {
                hs[x] += row[x + sx];
                if (hc[x] < 65535) ++hc[x];
            }
        }
        hlGainSum_ += relGain;
        return ++hlFrames_;
    }

    int frames() const { return frames_; }
    int highlightFrames() const { return hlFrames_; }
    BurstMerger::Shift lastShift() const { return lastShift_; }
    BurstMerger::OutputLevels outputLevels() const { return outputLevels_; }

    /**
     * Finalizes the stack and returns width * height 16-bit samples (valid until destruction), or nullptr before the
     * first frame. In Triple mode, returns the mean buffer (call finishMax() / finishDiff() afterwards).
     */
    const uint16_t* finish() {
        if (frames_ == 0) return nullptr;
        if (finished_) {
            return out_.empty() ? max_.data() : out_.data();
        }
        finished_ = true;
        std::vector<BurstMerger::Plane>().swap(refPyr_);

        const size_t n = static_cast<size_t>(width_) * height_;
        const bool doHl = extendHighlights_ && hlFrames_ > 0 && (white_ > blackMean() + 1.0f);

        if (mode_ == LongExposureMode::Lighten && !doHl) {
            return max_.data();
        }

        out_.resize(n);
        if (mode_ == LongExposureMode::Average || mode_ == LongExposureMode::Triple) {
            if (count_.empty()) {
                const uint32_t half = static_cast<uint32_t>(frames_) / 2;
                for (size_t i = 0; i < n; ++i) {
                    out_[i] = static_cast<uint16_t>((sum_[i] + half) / static_cast<uint32_t>(frames_));
                }
            } else {
                for (size_t i = 0; i < n; ++i) {
                    const uint32_t c = count_[i];
                    out_[i] = c > 0 ? static_cast<uint16_t>((sum_[i] + c / 2) / c) : 0;
                }
            }
            std::vector<uint32_t>().swap(sum_);
            std::vector<uint16_t>().swap(count_);
            if (mode_ == LongExposureMode::Triple) {
                diff_.resize(n);
                for (size_t i = 0; i < n; ++i) {
                    diff_[i] = max_[i] > out_[i] ? static_cast<uint16_t>(max_[i] - out_[i]) : 0;
                }
            }
        } else if (mode_ == LongExposureMode::Lighten) {
            std::memcpy(out_.data(), max_.data(), n * sizeof(uint16_t));
        } else if (mode_ == LongExposureMode::SigmaClip) {
            for (size_t i = 0; i < n; ++i) {
                const uint16_t ca = countA_[i];
                const uint16_t cb = countB_[i];
                float val = 0.0f;
                // With only 2 frames (1 vs 1), average both; for larger exact ties (e.g. a 50% bimodal mover), keep
                // primary cluster A (the earlier/incumbent cluster) rather than blending two distinct scene values.
                if (ca == 1 && cb == 1) {
                    val = 0.5f * (sumA_[i] + sumB_[i]);
                } else if (ca > 0) {
                    val = sumA_[i] / static_cast<float>(ca);
                }
                out_[i] = static_cast<uint16_t>(std::clamp(std::lround(val), 0L, 65535L));
            }
            std::vector<float>().swap(sumA_);
            std::vector<float>().swap(sumB_);
            std::vector<uint16_t>().swap(countA_);
            std::vector<uint16_t>().swap(countB_);
            std::vector<uint16_t>().swap(madA16_);
        }

        if (doHl) {
            applyStaticHighlights();
        } else {
            std::vector<uint32_t>().swap(hlSum_);
            std::vector<uint16_t>().swap(hlCount_);
        }

        return out_.data();
    }

    /** In Triple mode (after finish()), returns the per-sample max buffer. In Lighten mode returns finish(). */
    const uint16_t* finishMax() {
        if (!finished_) finish();
        if (frames_ == 0) return nullptr;
        if (mode_ == LongExposureMode::Triple || mode_ == LongExposureMode::Lighten) return max_.data();
        return nullptr;
    }

    /** In Triple mode (after finish()), returns the motion/trail diff buffer (max - mean). */
    const uint16_t* finishDiff() {
        if (!finished_) finish();
        if (frames_ == 0 || mode_ != LongExposureMode::Triple) return nullptr;
        return diff_.data();
    }

private:
    float blackMean() const {
        return 0.25f * (black_[0] + black_[1] + black_[2] + black_[3]);
    }

    float sigmaThreshold(float mu, float bk, float range, bool hasNoiseModel, uint16_t count, uint16_t mad16) const {
        if (hasNoiseModel) {
            const float sig = std::max(0.0f, (mu - bk) / range);
            const float sigmaDn = std::sqrt(std::max(1e-9f, noiseScale_ * sig + noiseOffset_)) * range;
            return std::max(sigmaK_ * sigmaDn, 8.0f);
        }
        // Without a sensor noise profile, seed from a conservative fraction of level until cluster MAD stabilizes.
        const float seedSigma = std::max(8.0f, 0.015f * std::max(0.0f, mu - bk));
        if (count < 4) return sigmaK_ * seedSigma;
        const float madSigma = (static_cast<float>(mad16) * (1.0f / 16.0f)) * 1.4826f;
        return sigmaK_ * std::max(madSigma, 6.0f);
    }

    /**
     * Blends stationary highlights from underexposed tail frames into `out_` using 2x2-block-coupled crossfading
     * and packs the result into 16-bit [256..65535] linear range, matching BurstMerger's highlight-extension contract.
     */
    void applyStaticHighlights() {
        const float bMean = blackMean();
        const float range = std::max(1.0f, white_ - bMean);
        // `hlGainSum_` averages the measured per-frame `refGain / tailGain` (from EXIF t*ISO); clamping at 4.5 allows
        // minor real-world exposure rounding above nominal 4.0 (-2 EV) while guarding against bad metadata.
        const float avgGain = hlGainSum_ / static_cast<float>(hlFrames_);
        const float headroom = std::clamp(avgGain, 1.0f, 4.5f);
        if (headroom <= 1.05f) {
            std::vector<uint32_t>().swap(hlSum_);
            std::vector<uint16_t>().swap(hlCount_);
            return;
        }

        const float outPedestal = 256.0f;
        const float outWhite = 65535.0f;
        // Where samples really clip; without [detectClip] the white level.
        const float top = detectClip_ ? clip_ : white_;
        const float clipFrac = detectClip_ ? std::max(1.0f, top - bMean) / range : 1.0f;
        const float ceiling = std::max(1.01f, headroom * clipFrac);  // above 1: see BurstMerger::finish
        const float outScale = (outWhite - outPedestal) / (ceiling * range);
        const float satLo = 0.85f * clipFrac;
        const float satHi = 0.96f * clipFrac;
        const float hlClipCut = top - std::max(4.0f, 0.02f * range);

        const int bw = width_ / 2;
        const int bh = height_ / 2;
        for (int by = 0; by < bh; ++by) {
            const int y0 = by * 2;
            const int y1 = y0 + 1;
            const size_t row0 = static_cast<size_t>(y0) * width_;
            const size_t row1 = static_cast<size_t>(y1) * width_;
            for (int bx = 0; bx < bw; ++bx) {
                const int x0 = bx * 2;
                const int x1 = x0 + 1;
                const size_t idx[4] = {row0 + x0, row0 + x1, row1 + x0, row1 + x1};

                float baseSig[4];
                float maxFrac = 0.0f;
                bool hasHl = true;
                for (int k = 0; k < 4; ++k) {
                    baseSig[k] = static_cast<float>(out_[idx[k]]) - black_[k];
                    maxFrac = std::max(maxFrac, baseSig[k] / range);
                    if (hlCount_[idx[k]] == 0) hasHl = false;
                }

                float uBase = 1.0f;
                if (hasHl && maxFrac > satLo) {
                    const float t = std::clamp((maxFrac - satLo) / (satHi - satLo), 0.0f, 1.0f);
                    uBase = 1.0f - t * t * (3.0f - 2.0f * t);
                }

                for (int k = 0; k < 4; ++k) {
                    float sig = baseSig[k];
                    if (uBase < 1.0f) {
                        const float hlRaw = static_cast<float>(hlSum_[idx[k]]) / static_cast<float>(hlCount_[idx[k]]);
                        float hlSig = (hlRaw - black_[k]) * avgGain;
                        if (hlRaw >= hlClipCut) hlSig = ceiling * range;
                        hlSig = std::clamp(hlSig, 0.0f, ceiling * range);
                        // Ensure static highlight recovery never dims a bright pixel below its unclipped 0 EV reading.
                        hlSig = std::max(hlSig, std::min(baseSig[k], range));
                        sig = uBase * baseSig[k] + (1.0f - uBase) * hlSig;
                    }
                    const float packed = outPedestal + sig * outScale;
                    out_[idx[k]] = static_cast<uint16_t>(std::clamp(std::lround(packed), 0L, 65535L));
                }
            }
        }

        for (int k = 0; k < 4; ++k) outputLevels_.black[k] = outPedestal;
        outputLevels_.white = outWhite;
        outputLevels_.extraBaselineEv = std::log2(ceiling);
        std::vector<uint32_t>().swap(hlSum_);
        std::vector<uint16_t>().swap(hlCount_);
    }

    int width_, height_;
    LongExposureMode mode_;
    float black_[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    float white_ = 0.0f;
    float clip_ = 0.0f;
    bool detectClip_ = false;
    float noiseScale_ = 0.0f;
    float noiseOffset_ = 0.0f;
    bool alignMicroShake_ = false;
    bool extendHighlights_ = false;
    float sigmaK_ = 3.5f;

    int frames_ = 0;
    int hlFrames_ = 0;
    float hlGainSum_ = 0.0f;
    bool finished_ = false;
    BurstMerger::Shift lastShift_{0, 0};
    BurstMerger::OutputLevels outputLevels_{};

    std::vector<BurstMerger::Plane> refPyr_;
    std::vector<uint32_t> sum_;
    std::vector<uint16_t> count_;
    std::vector<uint16_t> max_;
    std::vector<uint16_t> diff_;
    std::vector<float> sumA_;
    std::vector<float> sumB_;
    std::vector<uint16_t> countA_;
    std::vector<uint16_t> countB_;
    std::vector<uint16_t> madA16_;
    std::vector<uint32_t> hlSum_;
    std::vector<uint16_t> hlCount_;
    std::vector<uint16_t> out_;
};

}  // namespace rawboy
