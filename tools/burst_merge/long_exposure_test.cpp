// Host tests for long_exposure.h: legacy Average/Lighten, SigmaClip outlier rejection (start/middle/end mover +
// sqrt(N) noise reduction), Triple (mean/max/diff), Bayer-safe global micro-shake alignment, and -2 EV static
// highlight protection.
#include "long_exposure.h"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <random>
#include <vector>

static int fails = 0;
#define CHECK(c)                                                              \
    do {                                                                      \
        if (!(c)) {                                                           \
            std::printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #c);           \
            ++fails;                                                          \
        }                                                                     \
    } while (0)

static std::vector<uint8_t> makeFrame(int w, int h, int stride, uint16_t (*f)(int, int, int), int n) {
    std::vector<uint8_t> b(static_cast<size_t>(stride) * h, 0);
    for (int y = 0; y < h; ++y) {
        auto* row = reinterpret_cast<uint16_t*>(b.data() + static_cast<size_t>(y) * stride);
        for (int x = 0; x < w; ++x) row[x] = f(x, y, n);
    }
    return b;
}

static uint16_t ramp(int x, int y, int n) { return static_cast<uint16_t>(100 + x * 3 + y + (n % 2 ? 7 : -7)); }
static uint16_t mover1d(int x, int, int n) { return x == n ? 1000 : 64; }

static void testLegacyAverageAndLighten() {
    const int w = 16, h = 8, stride = w * 2 + 6;
    rawboy::LongExposure avg(w, h, false);
    for (int n = 0; n < 4; ++n) avg.addFrame(makeFrame(w, h, stride, ramp, n).data(), stride);
    const uint16_t* a = avg.finish();
    CHECK(a && avg.frames() == 4);
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x) CHECK(a[y * w + x] == 100 + x * 3 + y);

    rawboy::LongExposure lt(w, h, true);
    for (int n = 0; n < w; ++n) lt.addFrame(makeFrame(w, h, stride, mover1d, n).data(), stride);
    const uint16_t* l = lt.finish();
    CHECK(l && lt.frames() == w);
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x) CHECK(l[y * w + x] == 1000);

    rawboy::LongExposure none(w, h, false);
    CHECK(none.finish() == nullptr);
    std::printf("ok   legacy average & lighten\n");
}

static void testSigmaClipMoverAndNoise() {
    const int w = 64, h = 64, stride = w * 2 + 4;
    const int N = 20;
    const float black[4] = {64.0f, 64.0f, 64.0f, 64.0f};
    const float white = 1023.0f;
    const float bgVal = 300.0f;
    const float moverVal = 820.0f;
    const float sigma = 6.0f;
    const float range = white - black[0];
    const float noiseOffset = (sigma / range) * (sigma / range);

    for (int caseIdx = 0; caseIdx < 2; ++caseIdx) {
        // Case 0: mover occupies 20% of frames in the middle (frames 8..11).
        // Case 1: mover occupies the FIRST 20% of frames (frames 0..3) to verify majority takeover.
        const int mStart = (caseIdx == 0) ? 8 : 0;
        const int mEnd = mStart + 4;

        rawboy::LongExposure sc(w, h, rawboy::LongExposureMode::SigmaClip, black, white, 0.0f, noiseOffset);
        std::mt19937 rng(42 + caseIdx);
        std::normal_distribution<float> noise(0.0f, sigma);

        std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0);
        for (int f = 0; f < N; ++f) {
            const bool moverPresent = (f >= mStart && f < mEnd);
            for (int y = 0; y < h; ++y) {
                auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
                for (int x = 0; x < w; ++x) {
                    const bool inMoverBox = moverPresent && (x >= 16 && x < 40 && y >= 16 && y < 40);
                    const float val = (inMoverBox ? moverVal : bgVal) + noise(rng);
                    row[x] = static_cast<uint16_t>(std::clamp(std::lround(val), 0L, 1023L));
                }
            }
            sc.addFrame(buf.data(), stride);
        }

        const uint16_t* out = sc.finish();
        CHECK(out && sc.frames() == N);

        double moverSumErr = 0.0, staticSqErr = 0.0;
        int moverCount = 0, staticCount = 0;
        for (int y = 0; y < h; ++y) {
            for (int x = 0; x < w; ++x) {
                const double err = static_cast<double>(out[y * w + x]) - bgVal;
                if (x >= 16 && x < 40 && y >= 16 && y < 40) {
                    moverSumErr += std::fabs(err);
                    ++moverCount;
                } else {
                    staticSqErr += err * err;
                    ++staticCount;
                }
            }
        }
        const double moverMeanAbsErr = moverSumErr / moverCount;
        const double staticRmse = std::sqrt(staticSqErr / staticCount);
        const double noiseReduction = sigma / std::max(1e-6, staticRmse);
        std::printf("sigma-clip case %d: moverMAE=%.2f DN, staticRMSE=%.2f DN (x%.2f)\n",
                    caseIdx, moverMeanAbsErr, staticRmse, noiseReduction);
        CHECK(moverMeanAbsErr < 3.0);
        CHECK(noiseReduction > 3.2);  // sqrt(20) = 4.47
    }
    std::printf("ok   sigma-clip erases 20%% mover (middle & start) and reduces static noise by ~sqrt(N)\n");
}

static void testTripleAccumulator() {
    const int w = 32, h = 32, stride = w * 2;
    const int N = 10;
    rawboy::LongExposure tri(w, h, rawboy::LongExposureMode::Triple);
    std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0);

    for (int f = 0; f < N; ++f) {
        for (int y = 0; y < h; ++y) {
            auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
            for (int x = 0; x < w; ++x) {
                // Moving headlight along y == 16 from x = 4..13.
                const bool light = (y == 16 && x == 4 + f);
                row[x] = light ? 900 : 100;
            }
        }
        tri.addFrame(buf.data(), stride);
    }

    const uint16_t* mean = tri.finish();
    const uint16_t* mx = tri.finishMax();
    const uint16_t* diff = tri.finishDiff();
    CHECK(mean && mx && diff && tri.frames() == N);

    // Along the trail: max == 900, mean == (9*100 + 900)/10 == 180, diff == 720.
    for (int f = 0; f < N; ++f) {
        const int idx = 16 * w + (4 + f);
        CHECK(mean[idx] == 180);
        CHECK(mx[idx] == 900);
        CHECK(diff[idx] == 720);
    }
    // Off the trail: mean == 100, max == 100, diff == 0.
    CHECK(mean[2 * w + 2] == 100);
    CHECK(mx[2 * w + 2] == 100);
    CHECK(diff[2 * w + 2] == 0);
    std::printf("ok   triple accumulator (mean, max, diff)\n");
}

static uint16_t staticScenePixel(int x, int y) {
    // Non-periodic static scene (skyline silhouettes, diagonal roof, pillar, plus fine stone/brick texture).
    float v = 120.0f + 1.2f * static_cast<float>(x) + 1.5f * static_cast<float>(y);
    if (x >= 20 && x < 54 && y >= 28 && y < 86) v += 240.0f;            // left building
    if (x >= 68 && x < 96 && y >= 14 && y < 78) v -= 80.0f;             // dark tower
    if (x >= 32 && x < 44 && y >= 40 && y < 56) v = 680.0f;             // bright window
    if (std::abs((x - 75) - (y - 50) * 2) <= 3 && y < 88) v += 210.0f;  // diagonal ridge
    if ((x - 130) * (x - 130) + (y - 72) * (y - 72) < 196) v += 220.0f; // circular rock
    const uint32_t h = static_cast<uint32_t>((x >> 1) * 73856093u ^ (y >> 1) * 19349663u);
    v += static_cast<float>(static_cast<int>(h & 127u) - 64);
    return static_cast<uint16_t>(std::clamp(std::lround(v), 64L, 900L));
}

static void testMicroShakeAlignmentAndStaticHighlights() {
    const int w = 160, h = 128, stride = w * 2;
    const float black[4] = {64.0f, 64.0f, 64.0f, 64.0f};
    const float white = 1023.0f;
    const float range = white - black[0];

    // Known Bayer-safe (even) micro-shake offsets in raw pixels.
    const int shifts[6][2] = {{0, 0}, {4, -2}, {-6, 4}, {2, 6}, {-4, -4}, {6, 2}};

    rawboy::LongExposure aligned(w, h, rawboy::LongExposureMode::Average, black, white, 0.0f, 0.0f,
                                 /*alignMicroShake=*/true, /*extendHighlights=*/true);

    std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0);
    auto fillShifted = [&](int sx, int sy, int frameIdx, float gainScale) {
        for (int y = 0; y < h; ++y) {
            auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
            for (int x = 0; x < w; ++x) {
                // Sample scene at (x - sx, y - sy) so that alt(x + sx, y + sy) == ref(x, y).
                const int ox = std::clamp(x - sx, 0, w - 1);
                const int oy = std::clamp(y - sy, 0, h - 1);

                float sig;
                // Moving water band in bottom quarter (y >= 96): fast-moving waves that should blur, not steer align.
                if (oy >= 96) {
                    const float wave = std::sin(0.35f * static_cast<float>(ox + frameIdx * 11));
                    sig = 250.0f + 160.0f * wave;
                } else if (ox >= 112 && ox < 136 && oy >= 20 && oy < 44) {
                    // Bright lamp: linear intensity 2.5x above 0 EV clip, with 4.5x double-clipped core.
                    const bool core = (ox >= 120 && ox < 128 && oy >= 28 && oy < 36);
                    sig = (core ? 4.5f : 2.5f) * range;
                } else {
                    sig = static_cast<float>(staticScenePixel(ox, oy)) - black[0];
                }
                const float rawVal = black[0] + sig * gainScale;
                row[x] = static_cast<uint16_t>(std::clamp(std::lround(rawVal), 0L, 1023L));
            }
        }
    };

    for (int f = 0; f < 6; ++f) {
        fillShifted(shifts[f][0], shifts[f][1], f, 1.0f);
        aligned.addFrame(buf.data(), stride);
        const auto detected = aligned.lastShift();
        CHECK(detected.dx == shifts[f][0] && detected.dy == shifts[f][1]);
    }

    // Two -2 EV tail frames (gainScale = 0.25 -> relGain = 4.0), also with micro-shake.
    const int hlShifts[2][2] = {{-4, 2}, {2, -4}};
    for (int hIdx = 0; hIdx < 2; ++hIdx) {
        fillShifted(hlShifts[hIdx][0], hlShifts[hIdx][1], 10 + hIdx, 0.25f);
        aligned.addHighlightFrame(buf.data(), stride, 4.0f);
        const auto detected = aligned.lastShift();
        CHECK(detected.dx == hlShifts[hIdx][0] && detected.dy == hlShifts[hIdx][1]);
    }

    const uint16_t* out = aligned.finish();
    const auto levels = aligned.outputLevels();
    CHECK(out && aligned.frames() == 6 && aligned.highlightFrames() == 2);
    CHECK(std::fabs(levels.extraBaselineEv - 2.0f) < 0.05f);
    CHECK(levels.white == 65535.0f);

    const float headroom = std::pow(2.0f, levels.extraBaselineEv);
    const float outScale = (levels.white - levels.black[0]) / (headroom * range);

    // Check static region (interior away from border and lamp/water) stayed crisp!
    double staticSqErr = 0.0;
    int staticCount = 0;
    for (int y = 16; y < 88; ++y) {
        for (int x = 16; x < 104; ++x) {
            const float expectedSig = static_cast<float>(staticScenePixel(x, y)) - black[0];
            const float gotSig = (static_cast<float>(out[y * w + x]) - levels.black[0]) / outScale;
            const double err = static_cast<double>(gotSig - expectedSig);
            staticSqErr += err * err;
            ++staticCount;
        }
    }
    const double staticRmse = std::sqrt(staticSqErr / staticCount);

    // Check recovered lamp (expected ~2.5 * range) and double-clipped core (expected ~4.0 * range).
    const float lampGot = (static_cast<float>(out[22 * w + 116]) - levels.black[0]) / (outScale * range);
    const float coreGot = (static_cast<float>(out[32 * w + 124]) - levels.black[0]) / (outScale * range);

    std::printf("micro-shake + hl: staticRMSE=%.2f DN, lamp=%.2fx, core=%.2fx, extraEv=%.2f\n",
                staticRmse, lampGot, coreGot, levels.extraBaselineEv);
    CHECK(staticRmse < 2.0);
    CHECK(std::fabs(lampGot - 2.5f) < 0.15f);
    CHECK(coreGot >= 3.8f);
    std::printf("ok   micro-shake alignment & -2 EV static highlight protection\n");
}

static void testSigmaClipFiftyPercentTie() {
    // 50% bimodal mover (5 frames at 300 DN, 5 frames at 820 DN): verifies exact-tie rule keeps incumbent cluster A
    // (rather than blending to an artificial ~560 DN ghost).
    const int w = 16, h = 16, stride = w * 2 + 6;
    const float black[4] = {64.0f, 64.0f, 64.0f, 64.0f};
    const float white = 1023.0f;
    rawboy::LongExposure sc(w, h, rawboy::LongExposureMode::SigmaClip, black, white, 0.0f, 1e-4f);
    std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0);
    for (int f = 0; f < 10; ++f) {
        const uint16_t val = (f < 5) ? 300 : 820;
        for (int y = 0; y < h; ++y) {
            auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
            for (int x = 0; x < w; ++x) row[x] = val;
        }
        sc.addFrame(buf.data(), stride);
    }
    const uint16_t* out = sc.finish();
    CHECK(out && sc.frames() == 10);
    for (int i = 0; i < w * h; ++i) CHECK(out[i] == 300);
    std::printf("ok   sigma-clip 50%% tie keeps incumbent cluster without ghost blend\n");
}

static void testTinyPaddedAlignedPaths() {
    // Tiny non-multiple-of-16 dimensions with padded rowStride > width * 2 across all aligned modes.
    const int w = 14, h = 10, stride = w * 2 + 10;
    const float black[4] = {64.0f, 64.0f, 64.0f, 64.0f};
    const float white = 1023.0f;
    const rawboy::LongExposureMode modes[4] = {
        rawboy::LongExposureMode::Average,
        rawboy::LongExposureMode::Lighten,
        rawboy::LongExposureMode::SigmaClip,
        rawboy::LongExposureMode::Triple,
    };
    std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0xCC);
    for (auto mode : modes) {
        rawboy::LongExposure le(w, h, mode, black, white, 0.0f, 1e-4f, /*alignMicroShake=*/true);
        for (int f = 0; f < 4; ++f) {
            for (int y = 0; y < h; ++y) {
                auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
                for (int x = 0; x < w; ++x) row[x] = static_cast<uint16_t>(200 + x * 4 + y * 5 + (f == 2 ? 100 : 0));
            }
            le.addFrame(buf.data(), stride);
        }
        const uint16_t* out = le.finish();
        CHECK(out && le.frames() == 4);
        if (mode == rawboy::LongExposureMode::Triple) {
            CHECK(le.finishMax() != nullptr);
            CHECK(le.finishDiff() != nullptr);
        }
    }
    std::printf("ok   tiny padded-stride frames across all aligned modes\n");
}

static void testAlignedTripleWithCount() {
    // Exercises Triple mode's aligned `count_` path with known Bayer-safe micro-shake and a moving headlight.
    const int w = 160, h = 128, stride = w * 2 + 8;
    const float black[4] = {64.0f, 64.0f, 64.0f, 64.0f};
    const float white = 1023.0f;
    const int shifts[4][2] = {{0, 0}, {4, -2}, {-4, 4}, {2, 2}};

    rawboy::LongExposure tri(w, h, rawboy::LongExposureMode::Triple, black, white, 0.0f, 0.0f,
                             /*alignMicroShake=*/true);
    std::vector<uint8_t> buf(static_cast<size_t>(stride) * h, 0);

    for (int f = 0; f < 4; ++f) {
        const int sx = shifts[f][0];
        const int sy = shifts[f][1];
        for (int y = 0; y < h; ++y) {
            auto* row = reinterpret_cast<uint16_t*>(buf.data() + static_cast<size_t>(y) * stride);
            for (int x = 0; x < w; ++x) {
                const int ox = std::clamp(x - sx, 0, w - 1);
                const int oy = std::clamp(y - sy, 0, h - 1);
                uint16_t val = staticScenePixel(ox, oy);
                // Moving headlight along oy == 60 at ox = 40 + f * 6.
                if (oy == 60 && ox == 40 + f * 6) val = 1000;
                row[x] = val;
            }
        }
        tri.addFrame(buf.data(), stride);
        const auto d = tri.lastShift();
        CHECK(d.dx == sx && d.dy == sy);
    }

    const uint16_t* mean = tri.finish();
    const uint16_t* mx = tri.finishMax();
    const uint16_t* diff = tri.finishDiff();
    CHECK(mean && mx && diff && tri.frames() == 4);

    // Static interior pixel matches static scene cleanly with diff == 0.
    const int sxPx = 60 * w + 25;
    CHECK(mean[sxPx] == staticScenePixel(25, 60));
    CHECK(mx[sxPx] == staticScenePixel(25, 60));
    CHECK(diff[sxPx] == 0);

    // Moving headlight pixel at f=1 (ox=46, oy=60): max == 1000, diff > 0.
    const int hlPx = 60 * w + 46;
    CHECK(mx[hlPx] == 1000);
    CHECK(diff[hlPx] > 100);
    std::printf("ok   aligned triple accumulator (count_ path + mean/max/diff)\n");
}

int main() {
    testLegacyAverageAndLighten();
    testSigmaClipMoverAndNoise();
    testTripleAccumulator();
    testMicroShakeAlignmentAndStaticHighlights();
    testSigmaClipFiftyPercentTie();
    testTinyPaddedAlignedPaths();
    testAlignedTripleWithCount();
    std::printf(fails ? "FAILED (%d)\n" : "all long_exposure tests passed\n", fails);
    return fails ? 1 : 0;
}
