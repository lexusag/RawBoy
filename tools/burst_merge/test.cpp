// Host test of engine/src/main/cpp/burst_merge.cpp on synthetic bursts: a continuous scene sampled with sub-pixel
// hand shake, Poisson-Gaussian noise, a moving square and clipped highlights. Run: tools/burst_merge/run.sh
#include <atomic>
#include <chrono>
#include <thread>
#include "burst_merge.h"
#include "long_exposure.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <random>
#include <vector>

using rawboy::BurstMerger;

namespace {

constexpr int W = 1024, H = 768;
constexpr float BLACK = 64.0f, WHITE = 1023.0f;
// Noise in units of the white-black range (about a phone sensor at ISO ~800).
constexpr float NOISE_S = 4e-4f, NOISE_O = 4e-6f;

/** Test 6: a plain wall (slow shading only), where a noisy edge strip shows most. */
bool flatScene = false;

/** Scene light at a raw position (0..1 of the range, before the CFA's channel gains). */
float scene(double x, double y) {
    if (flatScene) return static_cast<float>(0.12 + 0.04 * std::sin(x * 0.01) * std::cos(y * 0.013));
    double v = 0.18 + 0.08 * std::sin(x * 0.05) * std::cos(y * 0.037) + 0.04 * std::sin((x + 2 * y) * 0.21);
    if (x > 600 && x < 900 && y > 80 && y < 300) v = 0.5 + 0.2 * std::sin(x * 0.4);  // fine stripes
    if ((x - 300) * (x - 300) + (y - 550) * (y - 550) < 60 * 60) v = 1.2;             // a clipped light
    if (y > 400 && y < 420) v = 0.05;                                                    // a dark bar
    return static_cast<float>(v);
}

const float CHANNEL[4] = {0.5f, 1.0f, 1.0f, 0.6f};  // RGGB response

struct Square { double x, y; };
constexpr double SQ = 60;  // moving square size

float clean(double sx, double sy, int x, int y, const Square* sq) {
    const double px = x + sx, py = y + sy;
    float v = scene(px, py);
    if (sq && px >= sq->x && px < sq->x + SQ && py >= sq->y && py < sq->y + SQ) v = 0.7f;
    return v * CHANNEL[(y & 1) * 2 + (x & 1)];
}

std::vector<uint16_t> frame(double sx, double sy, const Square* sq, std::mt19937& rng) {
    std::vector<uint16_t> f(W * H);
    std::normal_distribution<float> g(0.0f, 1.0f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            const float s = std::min(1.0f, clean(sx, sy, x, y, sq));
            const float v = s + g(rng) * std::sqrt(NOISE_S * s + NOISE_O);
            f[y * W + x] = static_cast<uint16_t>(std::clamp(std::lround(BLACK + v * (WHITE - BLACK)), 0L, 1023L));
        }
    }
    return f;
}

/** RMS error of a frame against the clean reference, in DN, over a box (x0..x1, y0..y1). */
double rmse(const std::vector<uint16_t>& f, const Square* sq, int x0, int y0, int x1, int y1) {
    double s = 0;
    long n = 0;
    for (int y = y0; y < y1; ++y) {
        for (int x = x0; x < x1; ++x) {
            const double c = BLACK + std::min(1.0f, clean(0, 0, x, y, sq)) * (WHITE - BLACK);
            const double d = f[y * W + x] - c;
            s += d * d;
            ++n;
        }
    }
    return std::sqrt(s / n);
}

double mean(const std::vector<uint16_t>& f, int x0, int y0, int x1, int y1) {
    double s = 0;
    long n = 0;
    for (int y = y0; y < y1; y += 2)
        for (int x = x0; x < x1; x += 2) s += f[y * W + x + 1], ++n;  // G samples (even rows, odd columns)
    return s / n;
}

int failures = 0;
void check(bool ok, const char* what) {
    std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) ++failures;
}

}  // namespace

/**
 * An iPhone-like Bayer sensor that clips at raw 3567 although the DNG says 4095: a window (only green clipped at 0 EV)
 * and a lamp (clipped in the -2 EV frames too), merged with the highlight bracket through both mergers.
 */
void sensorClipTests() {
    constexpr int w = 512, h = 384;
    constexpr float black4[4] = {528, 528, 528, 528};
    constexpr float black = 528, white = 4095, clip = 3567, range = white - black;
    const int cfa[4] = {0, 1, 1, 2};
    const float neutral[3] = {0.5f, 1.0f, 0.6f};
    const float channel[4] = {0.5f, 1.0f, 1.0f, 0.6f};
    std::mt19937 rng(7);
    std::normal_distribution<float> g(0.0f, 1.0f);
    // Light in green, in units of the white-black range.
    auto light = [](int x, int y) {
        if (x >= 64 && x < 224 && y >= 64 && y < 192) return 1.2f;   // window
        if (x >= 320 && x < 416 && y >= 64 && y < 192) return 8.0f;  // lamp
        return 0.2f + 0.05f * static_cast<float>(std::sin(x * 0.11) * std::cos(y * 0.07));
    };
    auto shot = [&](float exposure) {
        std::vector<uint16_t> f(w * h);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const float v = light(x, y) * channel[(y & 1) * 2 + (x & 1)] * exposure * range;
                const float raw = black + v + 3.0f * g(rng);
                f[y * w + x] = static_cast<uint16_t>(std::lround(std::clamp(raw, 0.0f, clip)));
            }
        return f;
    };
    std::vector<std::vector<uint16_t>> normal, dark;
    for (int i = 0; i < 4; ++i) normal.push_back(shot(1.0f));
    for (int i = 0; i < 2; ++i) dark.push_back(shot(0.25f));
    auto bytes = [](const std::vector<uint16_t>& v) { return reinterpret_cast<const uint8_t*>(v.data()); };

    // Mean R, G, B of a box, linear in units of the white-black range at 0 EV.
    auto rgb = [&](const uint16_t* px, const BurstMerger::OutputLevels& lv, int x0, int y0, float out[3]) {
        double s[4] = {};
        for (int y = y0; y < y0 + 32; ++y)
            for (int x = x0; x < x0 + 32; ++x) s[(y & 1) * 2 + (x & 1)] += px[y * w + x];
        float n[4];
        for (int k = 0; k < 4; ++k)
            n[k] = static_cast<float>((s[k] / 256 - lv.black[k]) / (lv.white - lv.black[k]) *
                                      std::exp2(lv.extraBaselineEv));
        out[0] = n[0];
        out[1] = 0.5f * (n[1] + n[2]);
        out[2] = n[3];
    };
    auto verify = [&](const char* name, const uint16_t* px, const BurstMerger::OutputLevels& lv) {
        float win[3], mid[3], lamp[3];
        rgb(px, lv, 128, 112, win);
        rgb(px, lv, 240, 250, mid);
        rgb(px, lv, 352, 112, lamp);
        std::printf("sensor clip %s: window %.3f %.3f %.3f, lamp %.3f %.3f %.3f, extraEv %.2f\n", name, win[0], win[1],
                    win[2], lamp[0], lamp[1], lamp[2], lv.extraBaselineEv);
        check(std::abs(win[1] - 1.2f) < 0.03f && std::abs(win[0] / win[1] - 0.5f) < 0.02f &&
                  std::abs(win[2] / win[1] - 0.6f) < 0.02f,
              "sensor clip: window keeps its colour and level (not pink)");
        check(px[112 * w + 353] >= 65530, "sensor clip: lamp clipped in every frame sits at WhiteLevel");
        check(std::abs(mid[1] - 0.2f) < 0.06f && std::abs(mid[0] / mid[1] - 0.5f) < 0.02f,
              "sensor clip: midtones unchanged");
    };

    BurstMerger m(w, h, black4, white, 1e-6f, 1e-7f, true, true);
    m.setColor(cfa, neutral);
    m.detectClip();
    for (const auto& f : normal) m.addFrame(bytes(f), w * 2, 1.0);
    for (const auto& f : dark) m.addFrame(bytes(f), w * 2, 0.25);
    const uint16_t* merged = m.finish();
    verify("burst", merged, m.outputLevels());
    // The DR curve goes by what the -2 EV frames won over the 0 EV ones, not by where that lies under WhiteLevel.
    check(std::abs(m.outputLevels().recoveredEv - 2.0f) < 0.01f && m.outputLevels().extraBaselineEv < 1.8f,
          "sensor clip: the highlight frames still recover 2 EV");

    rawboy::LongExposure le(w, h, rawboy::LongExposureMode::Average, black4, white, 1e-6f, 1e-7f, false, true);
    le.detectClip();
    for (const auto& f : normal) le.addFrame(bytes(f), w * 2);
    for (const auto& f : dark) le.addHighlightFrame(bytes(f), w * 2, 4.0f);
    const uint16_t* stacked = le.finish();
    verify("long exposure", stacked, le.outputLevels());

    check(rawboy::findSensorClip(bytes(normal[0]), w * 2, w, h, black4, white) == clip, "sensor clip: found at 3567");
    // Nothing clipped: a noisy bright wall, a flat bright field, a dark frame and a uniform bright thing under brighter ones.
    auto none = [&](float level, float noise, float gradient, const char* what) {
        std::vector<uint16_t> f(w * h);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const float v = black + (level + gradient * x / w) * range + noise * g(rng);
                f[y * w + x] = static_cast<uint16_t>(std::lround(std::clamp(v, 0.0f, white)));
            }
        check(rawboy::findSensorClip(bytes(f), w * 2, w, h, black4, white) == white, what);
    };
    none(0.6f, 40.0f, 0.3f, "sensor clip: none on a smooth bright wall");
    none(0.78f, 10.0f, 0.0f, "sensor clip: none on a noisy flat bright field");
    none(0.0f, 4.0f, 0.0f, "sensor clip: none on a dark frame");
    none(0.3f, 0.0f, 0.0f, "sensor clip: none on a flat grey");

    // A flat bright unclipped area through both mergers: detectClip() must change nothing. The noise is a very clean
    // sensor's (variance 2e-5 x + 1e-6 of the range, about 15 levels here). With a lamp clipped at 3567 beside it,
    // the clip is still found and the area keeps its level and colour.
    auto flat = [&](float level, bool lamp, float exposure) {
        std::vector<uint16_t> f(w * h);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const bool isLamp = lamp && x >= 320 && x < 416 && y >= 64 && y < 192;
                const float l = isLamp ? 8.0f : x < 256 ? level : 0.2f;
                const float s = l * channel[(y & 1) * 2 + (x & 1)] * exposure;
                const float v = black + s * range + std::sqrt(2e-5f * std::min(s, 1.0f) + 1e-6f) * range * g(rng);
                f[y * w + x] = static_cast<uint16_t>(std::lround(std::clamp(v, 0.0f, lamp ? clip : white)));
            }
        return f;
    };
    for (const float level : {0.75f, 0.8f, 0.9f, 0.95f}) {
        for (const bool lamp : {false, true}) {
            if (lamp && level > 0.8f) continue;  // the area has to stay under the lamp's clip
            std::vector<std::vector<uint16_t>> n4, d2;
            for (int i = 0; i < 4; ++i) n4.push_back(flat(level, lamp, 1.0f));
            for (int i = 0; i < 2; ++i) d2.push_back(flat(level, lamp, 0.25f));
            check(rawboy::findSensorClip(bytes(n4[0]), w * 2, w, h, black4, white) == (lamp ? clip : white),
                  "flat bright: clip found only with the lamp");
            auto run = [&](bool longExposure, bool detect, BurstMerger::OutputLevels& lv) {
                if (!longExposure) {
                    BurstMerger bm(w, h, black4, white, 2e-5f, 1e-6f, true, true);
                    bm.setColor(cfa, neutral);
                    if (detect) bm.detectClip();
                    for (const auto& f : n4) bm.addFrame(bytes(f), w * 2, 1.0);
                    for (const auto& f : d2) bm.addFrame(bytes(f), w * 2, 0.25);
                    const uint16_t* px = bm.finish();
                    lv = bm.outputLevels();
                    return std::vector<uint16_t>(px, px + w * h);
                }
                rawboy::LongExposure l(w, h, rawboy::LongExposureMode::Average, black4, white, 2e-5f, 1e-6f, false, true);
                if (detect) l.detectClip();
                for (const auto& f : n4) l.addFrame(bytes(f), w * 2);
                for (const auto& f : d2) l.addHighlightFrame(bytes(f), w * 2, 4.0f);
                const uint16_t* px = l.finish();
                lv = l.outputLevels();
                return std::vector<uint16_t>(px, px + w * h);
            };
            for (const bool longExposure : {false, true}) {
                BurstMerger::OutputLevels lv{}, plainLv{};
                const auto px = run(longExposure, true, lv);
                const auto plain = run(longExposure, false, plainLv);
                float area[3], was[3];
                rgb(px.data(), lv, 112, 250, area);
                rgb(plain.data(), plainLv, 112, 250, was);
                std::printf("flat bright %.2f%s %s: %.3f %.3f %.3f, without detection %.3f %.3f %.3f\n", level,
                            lamp ? " + lamp" : "", longExposure ? "long exposure" : "burst", area[0], area[1], area[2],
                            was[0], was[1], was[2]);
                check(std::abs(area[1] - level) < 0.01f && std::abs(area[0] / area[1] - 0.5f) < 0.01f &&
                          std::abs(area[2] / area[1] - 0.6f) < 0.01f,
                      "flat bright: area keeps its level and colour");
                if (!lamp) {
                    check(px == plain && lv.white == plainLv.white && lv.extraBaselineEv == plainLv.extraBaselineEv,
                          "flat bright: detection changes nothing without a clip");
                }
            }
        }
    }
}

int main() {
    sensorClipTests();
    std::mt19937 rng(7);
    std::uniform_real_distribution<double> shake(-6.0, 6.0);
    const float black[4] = {BLACK, BLACK, BLACK, BLACK};
    const int N = 8;

    // 1. Static scene, sub-pixel hand shake: noise down, no misregistration.
    {
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O);
        std::vector<std::vector<uint16_t>> fs;
        for (int i = 0; i < N; ++i) {
            const double sx = i == 0 ? 0 : shake(rng), sy = i == 0 ? 0 : shake(rng);
            fs.push_back(frame(sx, sy, nullptr, rng));
            m.addFrame(reinterpret_cast<const uint8_t*>(fs.back().data()), W * 2, 1.0);
        }
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double flatRef = rmse(fs[0], nullptr, 40, 40, 560, 380), flatOut = rmse(out, nullptr, 40, 40, 560, 380);
        const double stripeRef = rmse(fs[0], nullptr, 610, 90, 890, 290), stripeOut = rmse(out, nullptr, 610, 90, 890, 290);
        const double darkRef = rmse(fs[0], nullptr, 40, 402, 1000, 418), darkOut = rmse(out, nullptr, 40, 402, 1000, 418);
        std::printf("static: flat rmse %.2f -> %.2f DN (x%.2f), stripes %.2f -> %.2f, dark bar %.2f -> %.2f\n",
                    flatRef, flatOut, flatRef / flatOut, stripeRef, stripeOut, darkRef, darkOut);
        std::printf("  frame weights:");
        for (float w : m.frameWeights()) std::printf(" %.2f", w);
        std::printf("\n");
        check(flatRef / flatOut > 1.8, "static: flat noise at least 1.8x lower");
        check(stripeOut < stripeRef, "static: fine stripes not worse than the reference");
        check(darkRef / darkOut > 1.5, "static: dark bar noise at least 1.5x lower");
        // The light is at the clip, so with noise about half its samples read the white level.
        const double lightRef = mean(fs[0], 270, 520, 330, 580), lightOut = mean(out, 270, 520, 330, 580);
        std::printf("  clipped light: reference %.1f DN, merged %.1f DN\n", lightRef, lightOut);
        check(lightOut > lightRef - 2, "static: clipped light not darkened");
    }

    // 2. A square moving across the frame: the merge must not ghost it.
    {
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O);
        std::vector<std::vector<uint16_t>> fs;
        const Square refSq{100, 120};
        for (int i = 0; i < N; ++i) {
            const Square sq{100.0 + i * 50.0, 120.0 + i * 10.0};
            const double sx = i == 0 ? 0 : shake(rng) * 0.3, sy = i == 0 ? 0 : shake(rng) * 0.3;
            fs.push_back(frame(sx, sy, &sq, rng));
            m.addFrame(reinterpret_cast<const uint8_t*>(fs.back().data()), W * 2, 1.0);
        }
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        // Where the square is in the reference: it must stay; where only other frames had it: background.
        const double inRef = mean(out, 110, 130, 150, 170);
        const double expected = BLACK + 0.7 * (WHITE - BLACK);
        // Square of frame 4 (x 300..360, y 160..220), clear of the reference's square.
        const double ghostArea = rmse(out, &refSq, 305, 165, 355, 215), ghostRef = rmse(fs[0], &refSq, 305, 165, 355, 215);
        std::printf("moving: square in reference %.1f DN (expected %.1f), ghost-area rmse %.2f (reference alone %.2f)\n",
                    inRef, expected, ghostArea, ghostRef);
        check(std::abs(inRef - expected) < 8, "moving: reference's square kept");
        check(ghostArea < ghostRef * 1.5, "moving: no ghost of the square elsewhere");
    }

    // 3. Exposure normalisation: half the frames at half the exposure.
    {
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O);
        std::vector<std::vector<uint16_t>> fs;
        for (int i = 0; i < 4; ++i) {
            std::vector<uint16_t> f = frame(0, 0, nullptr, rng);
            const double gain = (i % 2) ? 0.5 : 1.0;
            if (gain != 1.0) for (auto& v : f) v = static_cast<uint16_t>(std::lround(BLACK + (v - BLACK) * gain));
            fs.push_back(f);
            m.addFrame(reinterpret_cast<const uint8_t*>(fs.back().data()), W * 2, gain);
        }
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double a = mean(fs[0], 40, 40, 560, 380), b = mean(out, 40, 40, 560, 380);
        std::printf("exposure: reference mean %.2f, merged %.2f\n", a, b);
        check(std::abs(a - b) < 1.0, "exposure: frames scaled to the reference's exposure");
    }

    // 4. Unknown noise model: estimated from the frames.
    {
        BurstMerger m(W, H, black, WHITE, 0, 0);
        std::vector<std::vector<uint16_t>> fs;
        for (int i = 0; i < N; ++i) {
            fs.push_back(frame(i == 0 ? 0 : shake(rng), i == 0 ? 0 : shake(rng), nullptr, rng));
            m.addFrame(reinterpret_cast<const uint8_t*>(fs.back().data()), W * 2, 1.0);
        }
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double r = rmse(fs[0], nullptr, 40, 40, 560, 380) / rmse(out, nullptr, 40, 40, 560, 380);
        std::printf("estimated noise: flat x%.2f\n", r);
        check(r > 1.5, "estimated noise: flat noise at least 1.5x lower");
    }

    // 5. As the camera feeds it: levels and exposures arrive after the frames (results lag the images).
    {
        const float staticBlack[4] = {60, 60, 60, 60};
        BurstMerger m(W, H, staticBlack, WHITE, 0, 0, /* levelsKnown */ false);
        std::vector<std::vector<uint16_t>> fs;
        for (int i = 0; i < N; ++i) {
            fs.push_back(frame(i == 0 ? 0 : shake(rng), i == 0 ? 0 : shake(rng), nullptr, rng));
            const int index = m.addFrame(reinterpret_cast<const uint8_t*>(fs.back().data()), W * 2, 0.0);
            if (i == 1) m.setLevels(black, NOISE_S, NOISE_O);  // the reference's result comes in late
            if (i >= 1) m.setGain(index - 1, 1.0);             // each result a frame behind
        }
        // The last frame's exposure never arrives: finish() takes the reference's.
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double r = rmse(fs[0], nullptr, 40, 40, 560, 380) / rmse(out, nullptr, 40, 40, 560, 380);
        const double a = mean(fs[0], 40, 40, 560, 380), b = mean(out, 40, 40, 560, 380);
        std::printf("streamed: flat x%.2f, mean %.2f -> %.2f, %zu frame weights, at most %d frames waiting\n", r, a, b,
                    m.frameWeights().size(), m.maxQueued());
        check(r > 1.8 && std::abs(a - b) < 1.0 && m.frameWeights().size() == N - 1,
              "streamed: late levels and exposures, all frames merged");
    }

    // 6. Strong hand shake: the strip along the edges that some frames don't have. Its noise should be close to the
    // interior's (frames it does have averaged, the rest made up by the under-merged denoise), not one frame's.
    {
        flatScene = true;
        std::uniform_real_distribution<double> big(-14.0, 14.0);
        std::vector<std::vector<uint16_t>> fs;
        for (int i = 0; i < N; ++i) fs.push_back(frame(i == 0 ? 0 : big(rng), i == 0 ? 0 : big(rng), nullptr, rng));
        // RMS error in bands at a distance from the left and right edges (rows 40..380) and the top (columns 40..560).
        const int bands[] = {0, 4, 8, 16, 32, 64, 128};
        auto profile = [&](const std::vector<uint16_t>& f, std::vector<double>& out) {
            out.clear();
            for (int b = 0; b + 1 < 7; ++b) {
                const int d0 = bands[b], d1 = bands[b + 1];
                const double l = rmse(f, nullptr, d0, 40, d1, 380), r = rmse(f, nullptr, W - d1, 40, W - d0, 380);
                const double t = rmse(f, nullptr, 40, d0, 560, d1);
                out.push_back((l + r + t) / 3);
            }
        };
        std::vector<double> ref, plain, mapped;
        profile(fs[0], ref);
        for (int pass = 0; pass < 2; ++pass) {
            BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O);
            m.underMergedDenoise = pass == 1;
            for (auto& f : fs) m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1.0);
            const uint16_t* merged = m.finish();
            profile(std::vector<uint16_t>(merged, merged + W * H), pass == 0 ? plain : mapped);
        }
        std::printf("edges: rmse by distance from the edge (0-4, 4-8, 8-16, 16-32, 32-64, 64-128 px)\n");
        auto row = [](const char* name, const std::vector<double>& v) {
            std::printf("  %-10s", name);
            for (double x : v) std::printf(" %6.2f", x);
            std::printf("\n");
        };
        row("reference", ref);
        row("merged", plain);
        row("+ map", mapped);
        const double interior = mapped[5];
        check(mapped[0] < 1.4 * interior && mapped[1] < 1.4 * interior && mapped[2] < 1.4 * interior,
              "edges: strip noise within 1.4x of the interior's");
        check(std::abs(mapped[5] - plain[5]) < 0.05 * plain[5], "edges: interior unchanged by the map");
        flatScene = false;
    }

    // 7. Continuous RAW ring buffer: wrap-around keeps the newest N frames, drainTo moves them into BurstMerger
    //    (newest frame as reference) without copying, and leaves the ring empty.
    {
        rawboy::RawRingBuffer ring(N, W, H);
        std::vector<uint16_t> latestRef;
        // Push N + 3 frames so the ring wraps around 3 times; the very last frame has zero shift (reference).
        for (int i = 0; i < N + 3; ++i) {
            const bool isLast = i == N + 2;
            const double sx = isLast ? 0 : shake(rng), sy = isLast ? 0 : shake(rng);
            auto f = frame(sx, sy, nullptr, rng);
            if (isLast) latestRef = f;
            ring.push(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1000LL + i * 33LL);
        }
        const auto ts = ring.timestamps();
        check(static_cast<int>(ts.size()) == N && ts.front() == 1000LL + 3 * 33LL && ts.back() == 1000LL + (N + 2) * 33LL,
              "ring: keeps newest N timestamps in oldest-to-newest order");
        // Drain newest-first so the shutter-moment frame is index 0 (the reference).
        std::vector<int64_t> ordered(ts.rbegin(), ts.rend());
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O, /*levelsKnown=*/false);
        const auto moved = ring.drainTo(m, ordered);
        check(moved == ordered, "ring: drainTo moves all requested frames in order");
        check(ring.timestamps().empty(), "ring: empty after drainTo");
        m.setLevels(black, NOISE_S, NOISE_O);
        for (size_t i = 0; i < moved.size(); ++i) m.setGain(static_cast<int>(i), 1.0);
        const uint16_t* merged = m.finish();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double flatRef = rmse(latestRef, nullptr, 40, 40, 560, 380);
        const double flatOut = rmse(out, nullptr, 40, 40, 560, 380);
        std::printf("ring: flat rmse %.2f -> %.2f DN (x%.2f), %zu frames\n", flatRef, flatOut, flatRef / flatOut, moved.size());
        check(flatRef / flatOut > 1.8, "ring: drained merge lowers noise at least 1.8x");
        // Pushing after drainTo works, copyFrame reads without emptying the ring, and clear() empties the ring.
        ring.push(reinterpret_cast<const uint8_t*>(latestRef.data()), W * 2, 9999LL);
        check(ring.timestamps().size() == 1 && ring.timestamps()[0] == 9999LL, "ring: reusable after drainTo");
        std::vector<uint16_t> copied(W * H, 0);
        const int64_t copiedTs = ring.copyFrame(9999LL, reinterpret_cast<uint8_t*>(copied.data()), copied.size() * 2);
        check(copiedTs == 9999LL && copied == latestRef, "ring: copyFrame copies matching frame identically");
        check(ring.copyFrame(0, reinterpret_cast<uint8_t*>(copied.data()), copied.size() * 2) == 9999LL,
              "ring: copyFrame(0) returns newest frame");
        check(ring.copyFrame(1234LL, reinterpret_cast<uint8_t*>(copied.data()), copied.size() * 2) == 0,
              "ring: copyFrame returns 0 on missing timestamp");
        check(ring.timestamps().size() == 1, "ring: copyFrame leaves ring intact");
        ring.clear();
        check(ring.timestamps().empty(), "ring: empty after clear");
    }

    // 8. Pinning (the raw viewfinder uploads a ring frame in place): pushes skip the pinned slot, drainTo / clear /
    //    the destructor wait for unpin, and the pinned samples stay the frame's own meanwhile.
    {
        const int cap = 3;
        std::vector<uint16_t> a(W * H, 100), b(W * H, 200);
        auto ring = std::make_unique<rawboy::RawRingBuffer>(cap, W, H);
        int64_t ts = 0;
        check(ring->pin(0, &ts) == nullptr, "pin: nothing to pin in an empty ring");
        ring->push(reinterpret_cast<const uint8_t*>(a.data()), W * 2, 1);
        const uint16_t* p = ring->pin(0, &ts);
        check(p != nullptr && ts == 1 && p[0] == 100, "pin: newest frame");
        check(ring->pin(0, &ts) == nullptr, "pin: one pin at a time");
        // Wrap the ring several times: slot 0 (pinned) must keep frame 1.
        for (int i = 0; i < 3 * cap; ++i) ring->push(reinterpret_cast<const uint8_t*>(b.data()), W * 2, 10 + i);
        check(p[0] == 100 && p[W * H - 1] == 100, "pin: pushes leave the pinned frame alone");
        const auto held = ring->timestamps();
        check(static_cast<int>(held.size()) == cap && held.front() == 1, "pin: the pinned frame stays in the ring");
        std::atomic<bool> cleared{false};
        std::thread clearer([&] {
            ring->clear();
            cleared = true;
        });
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        check(!cleared.load() && p[0] == 100, "pin: clear waits for unpin");
        ring->unpin();
        clearer.join();
        check(cleared.load() && ring->timestamps().empty(), "pin: clear runs after unpin");
        ring->push(reinterpret_cast<const uint8_t*>(a.data()), W * 2, 50);
        ring->push(reinterpret_cast<const uint8_t*>(b.data()), W * 2, 51);
        p = ring->pin(50, &ts);
        check(p != nullptr && ts == 50 && p[0] == 100, "pin: by timestamp");
        // The viewfinder unpins through the handle it pinned with, while the camera thread destroys the ring.
        rawboy::RawRingBuffer* held2 = ring.get();
        std::atomic<bool> destroyed{false};
        std::thread destroyer([&] {
            ring.reset();
            destroyed = true;
        });
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        check(!destroyed.load() && p[0] == 100, "pin: destruction waits for unpin");
        held2->unpin();
        destroyer.join();
        check(destroyed.load(), "pin: destroyed after unpin");
    }

    // 9. Highlight-extending bracket (6 x 0 EV + 2 x -2 EV) with hand shake: recovers linear detail above reference
    //    clip into 16-bit DNG space, keeps midtone exposure identical (no HDR look), keeps shadow noise down, and
    //    leaves a super-bright core clipped in both brackets at full extended white (no dark hole).
    {
        auto hdrScene = [](double x, double y) -> float {
            // Bright cloud band above 0 EV clip (1.5..2.8), sun core clipped even at -2 EV (6.0), dark bar and midtones.
            if ((x - 820) * (x - 820) + (y - 560) * (y - 560) < 40 * 40) return 6.0f;
            if (x > 580 && x < 940 && y > 440 && y < 680) return static_cast<float>(2.1 + 0.6 * std::sin(x * 0.11));
            return scene(x, y);
        };
        auto hdrFrame = [&](double sx, double sy, double gain, std::mt19937& gen) {
            std::vector<uint16_t> f(W * H);
            std::normal_distribution<float> g(0.0f, 1.0f);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    const float c = hdrScene(x + sx, y + sy) * CHANNEL[(y & 1) * 2 + (x & 1)];
                    const float s = std::min(1.0f, static_cast<float>(c * gain));
                    const float v = s + g(gen) * std::sqrt(NOISE_S * s + NOISE_O);
                    f[y * W + x] = static_cast<uint16_t>(std::clamp(std::lround(BLACK + v * (WHITE - BLACK)), 0L, 1023L));
                }
            }
            return f;
        };
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O, /*levelsKnown=*/true, /*extendHighlights=*/true);
        std::vector<uint16_t> refFrame;
        const double gains[N] = {1.0, 0.25, 0.25, 1.0, 1.0, 1.0, 1.0, 1.0};
        for (int i = 0; i < N; ++i) {
            const double sx = i == 0 ? 0 : shake(rng), sy = i == 0 ? 0 : shake(rng);
            auto f = hdrFrame(sx, sy, gains[i], rng);
            if (i == 0) refFrame = f;
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, gains[i]);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        const double headroom = std::exp2(levels.extraBaselineEv);
        auto toLinear = [&](uint16_t dn, int x, int y) {
            const float b = levels.black[(y & 1) * 2 + (x & 1)];
            return (static_cast<double>(dn) - b) / (levels.white - b) * headroom;
        };
        auto refToLinear = [&](uint16_t dn) { return (static_cast<double>(dn) - BLACK) / (WHITE - BLACK); };

        // Midtones (40..560, 40..380): same mean exposure, strong noise reduction.
        double refMidMean = 0, outMidMean = 0, refMidErr2 = 0, outMidErr2 = 0;
        long midN = 0;
        for (int y = 40; y < 380; y += 2) {
            for (int x = 40; x < 560; x += 2) {
                const int gx = x + 1;
                const double truth = hdrScene(gx, y) * CHANNEL[1];
                const double r = refToLinear(refFrame[y * W + gx]);
                const double o = toLinear(merged[y * W + gx], gx, y);
                refMidMean += r;
                outMidMean += o;
                refMidErr2 += (r - truth) * (r - truth);
                outMidErr2 += (o - truth) * (o - truth);
                ++midN;
            }
        }
        refMidMean /= midN;
        outMidMean /= midN;
        const double midRatio = std::sqrt(refMidErr2 / midN) / std::sqrt(outMidErr2 / midN);

        // Dark bar (shadows): -2 EV frames must not pollute shadows.
        double refDarkErr2 = 0, outDarkErr2 = 0;
        long darkN = 0;
        for (int y = 402; y < 418; ++y) {
            for (int x = 40; x < 560; ++x) {
                const double truth = hdrScene(x, y) * CHANNEL[(y & 1) * 2 + (x & 1)];
                const double r = refToLinear(refFrame[y * W + x]);
                const double o = toLinear(merged[y * W + x], x, y);
                refDarkErr2 += (r - truth) * (r - truth);
                outDarkErr2 += (o - truth) * (o - truth);
                ++darkN;
            }
        }
        const double darkRatio = std::sqrt(refDarkErr2 / darkN) / std::sqrt(outDarkErr2 / darkN);

        // Clipped cloud band (x 600..750, y 460..660): G channel truth is 1.5..2.7 (completely clipped at 1.0 in ref).
        double refCloudErr2 = 0, outCloudErr2 = 0;
        long cloudN = 0;
        for (int y = 460; y < 660; y += 2) {
            for (int x = 600; x < 750; x += 2) {
                const int gx = x + 1;
                const double truth = hdrScene(gx, y) * CHANNEL[1];
                const double r = refToLinear(refFrame[y * W + gx]);
                const double o = toLinear(merged[y * W + gx], gx, y);
                refCloudErr2 += (r - truth) * (r - truth);
                outCloudErr2 += (o - truth) * (o - truth);
                ++cloudN;
            }
        }
        const double refCloudRmse = std::sqrt(refCloudErr2 / cloudN);
        const double outCloudRmse = std::sqrt(outCloudErr2 / cloudN);

        // Super-bright sun core (clipped in both 0 EV and -2 EV): must stay near headroom (4.0), never drop to 1.0.
        double sunMean = 0;
        long sunN = 0;
        for (int y = 540; y < 580; y += 2) {
            for (int x = 800; x < 840; x += 2) {
                sunMean += toLinear(merged[y * W + x + 1], x + 1, y);
                ++sunN;
            }
        }
        sunMean /= sunN;

        std::printf("highlights: +%.2f EV (white %.0f black %.0f), mid mean %.4f -> %.4f (noise x%.2f), dark x%.2f, "
                    "clouds rmse %.3f -> %.3f, sun %.2f\n",
                    levels.extraBaselineEv, levels.white, levels.black[0], refMidMean, outMidMean, midRatio, darkRatio,
                    refCloudRmse, outCloudRmse, sunMean);
        check(std::abs(levels.extraBaselineEv - 2.0f) < 0.05f && levels.white == 65535.0f,
              "highlights: +2 EV headroom in 16-bit output");
        check(std::abs(outMidMean - refMidMean) < 0.003, "highlights: midtone exposure unchanged (no HDR look)");
        check(midRatio > 1.8, "highlights: midtone noise at least 1.8x lower");
        check(darkRatio > 1.5, "highlights: shadows clean (-2 EV didn't add noise)");
        check(outCloudRmse < 0.12 && refCloudRmse > 1.0, "highlights: cloud detail above 0 EV clip recovered linearly");
        check(sunMean > 3.7, "highlights: double-clipped sun stays at extended white (no dark hole)");
    }

    // 10. Moving clipped highlight in bracketed merge: must not be erased to dark background or ghosted elsewhere.
    {
        auto movingHdrFrame = [&](double sqX, double sqY, double gain, std::mt19937& gen) {
            std::vector<uint16_t> f(W * H);
            std::normal_distribution<float> g(0.0f, 1.0f);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    float v = scene(x, y);
                    if (x >= sqX && x < sqX + SQ && y >= sqY && y < sqY + SQ) v = 2.5f;  // clipped in 0 EV, unclipped in -2 EV
                    const float s = std::min(1.0f, static_cast<float>(v * CHANNEL[(y & 1) * 2 + (x & 1)] * gain));
                    const float noisy = s + g(gen) * std::sqrt(NOISE_S * s + NOISE_O);
                    f[y * W + x] = static_cast<uint16_t>(std::clamp(std::lround(BLACK + noisy * (WHITE - BLACK)), 0L, 1023L));
                }
            }
            return f;
        };
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O, /*levelsKnown=*/true, /*extendHighlights=*/true);
        const double gains[6] = {1.0, 0.25, 0.25, 1.0, 1.0, 1.0};
        for (int i = 0; i < 6; ++i) {
            // Moves well clear of the reference position on the -2 EV frames.
            const double sqX = i == 0 ? 120.0 : (i <= 2 ? 320.0 : 120.0 + i * 60.0);
            auto f = movingHdrFrame(sqX, 140.0, gains[i], rng);
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, gains[i]);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        const double headroom = std::exp2(levels.extraBaselineEv);
        auto linMean = [&](int x0, int y0, int x1, int y1) {
            double s = 0;
            long n = 0;
            for (int y = y0; y < y1; y += 2) {
                for (int x = x0; x < x1; x += 2) {
                    const float b = levels.black[1];
                    s += (static_cast<double>(merged[y * W + x + 1]) - b) / (levels.white - b) * headroom;
                    ++n;
                }
            }
            return s / n;
        };
        const double atRef = linMean(130, 150, 170, 190);    // bright square in ref: must stay bright (>= 0.9)
        const double atMoved = linMean(330, 150, 370, 190);  // where -2 EV had the bright square: must stay background (~0.18)
        std::printf("moving highlights: ref square %.2f, moved-in-bracket area %.2f\n", atRef, atMoved);
        check(atRef > 0.9, "moving highlights: clipped reference object not erased to background");
        check(atMoved < 0.35, "moving highlights: no bright ghost where -2 EV square moved");
    }

    // 11. Highlight mode fallback: if all frames arrived at 0 EV, keep native levels (extraBaselineEv == 0).
    {
        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O, /*levelsKnown=*/true, /*extendHighlights=*/true);
        std::vector<uint16_t> refFrame;
        for (int i = 0; i < N; ++i) {
            auto f = frame(i == 0 ? 0 : shake(rng), i == 0 ? 0 : shake(rng), nullptr, rng);
            if (i == 0) refFrame = f;
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1.0);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        std::vector<uint16_t> out(merged, merged + W * H);
        const double r = rmse(refFrame, nullptr, 40, 40, 560, 380) / rmse(out, nullptr, 40, 40, 560, 380);
        std::printf("highlights fallback: extraEv %.2f, white %.0f, flat noise x%.2f\n",
                    levels.extraBaselineEv, levels.white, r);
        check(levels.extraBaselineEv == 0.0f && levels.white == WHITE && r > 1.8,
              "highlights fallback: native levels kept when no darker frame arrived");
    }

    // 12. Highlight-bracket artifacts (GBRG + unequal white balance {0.5, 1.0, 0.6}):
    //     (a) moving partially-clipped edge (no neon green/magenta or G1/G2 split),
    //     (b) double-clipped doorway stripe (no pixels trapped at 1.0),
    //     (c) moving all-clipped white patch fallback (neutral white, zero magenta),
    //     (d) static bright cloud edge with sub-pixel shake (recovers cloud without color fringe).
    {
        const int gbrgCfa[4] = {1, 2, 0, 1};
        const float gbrgNeutral[3] = {0.5f, 1.0f, 0.6f};
        auto smooth = [](double lo, double hi, double x) {
            if (x <= lo) return 0.0;
            if (x >= hi) return 1.0;
            const double t = (x - lo) / (hi - lo);
            return t * t * (3.0 - 2.0 * t);
        };
        auto sceneVal = [&](double px, double py, bool darkFrame) -> float {
            double yLum = 0.22 + 0.04 * std::sin(px * 0.03) * std::cos(py * 0.025);
            // Double-clipped static doorway with super-bright central stripe.
            if (px >= 80 && px < 240 && py >= 80 && py < 240) {
                yLum = (px >= 130 && px < 140) ? 8.5 : 5.2;
            }
            // Moving partially-clipped neutral white patch (large shift + 4 px shift edge).
            const double dxB = darkFrame ? 32.0 : 0.0;
            if (px >= 380 + dxB && px < 500 + dxB && py >= 100 && py < 220) yLum = 1.6;
            const double dxB2 = darkFrame ? 4.0 : 0.0;
            if (px >= 380 + dxB2 && px < 500 + dxB2 && py >= 260 && py < 380) yLum = 1.6;
            // Moving all-clipped neutral white patch.
            const double dxC = darkFrame ? 40.0 : 0.0;
            if (px >= 600 + dxC && px < 720 + dxC && py >= 100 && py < 220) yLum = 3.0;
            // Static bright cloud with 10 px optical ramp so Bayer phase stays bandlimited.
            const double cloudMask = smooth(750.0, 760.0, px) * (1.0 - smooth(890.0, 900.0, px)) *
                                     smooth(440.0, 450.0, py) * (1.0 - smooth(590.0, 600.0, py));
            if (cloudMask > 0.0) yLum = yLum + (2.8 - yLum) * cloudMask;
            return static_cast<float>(yLum);
        };
        auto gbrgFrame = [&](double sx, double sy, float exp, bool darkFrame) {
            std::vector<uint16_t> f(W * H);
            std::normal_distribution<float> g(0.0f, 1.0f);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    const int ch = gbrgCfa[(y & 1) * 2 + (x & 1)];
                    const float yLum = sceneVal(x + sx, y + sy, darkFrame);
                    const float s = std::min(1.0f, yLum * gbrgNeutral[ch] * exp);
                    const float v = s + g(rng) * std::sqrt(NOISE_S * s + NOISE_O);
                    f[y * W + x] = static_cast<uint16_t>(std::clamp(std::lround(BLACK + v * (WHITE - BLACK)), 0L, 1023L));
                }
            }
            return f;
        };

        BurstMerger m(W, H, black, WHITE, NOISE_S, NOISE_O, /*levelsKnown=*/true, /*extendHighlights=*/true);
        m.setColor(gbrgCfa, gbrgNeutral);
        for (int i = 0; i < 6; ++i) {
            const double sx = i == 0 ? 0.0 : shake(rng);
            const double sy = i == 0 ? 0.0 : shake(rng);
            auto f = gbrgFrame(sx, sy, 1.0f, /*darkFrame=*/false);
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1.0);
        }
        // Two -2 EV frames with sub-block shake (leaves sub-pixel shift after integer-block align).
        const double darkSx[2] = {3.75, -2.75};
        const double darkSy[2] = {-2.25, 1.75};
        for (int i = 0; i < 2; ++i) {
            auto f = gbrgFrame(darkSx[i], darkSy[i], 0.25f, /*darkFrame=*/true);
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 0.25);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        const float headroom = std::exp2(levels.extraBaselineEv);
        const float outSpan = std::max(1.0f, levels.white - levels.black[0]);

        auto blockWb = [&](int qx, int qy, float wb[4], float rawRel[4]) {
            for (int k = 0; k < 4; ++k) {
                const int y = 2 * qy + (k >> 1);
                const int x = 2 * qx + (k & 1);
                const size_t pi = static_cast<size_t>(y) * W + x;
                rawRel[k] = (static_cast<float>(merged[pi]) - levels.black[k]) / outSpan * headroom;
                wb[k] = rawRel[k] / gbrgNeutral[gbrgCfa[k]];
            }
        };

        // (a) Moving partially-clipped edges: no green/magenta tint or G1/G2 split.
        float worstRatioB = 1.0f, worstSplitB = 0.0f;
        for (int y = 96; y < 384; y += 2) {
            for (int x = 368; x < 536; x += 2) {
                float wb[4], rr[4];
                blockWb(x / 2, y / 2, wb, rr);
                const float mx = std::max({wb[0], wb[1], wb[2], wb[3]});
                const float mn = std::min({wb[0], wb[1], wb[2], wb[3]});
                worstRatioB = std::max(worstRatioB, mx / std::max(0.05f, mn));
                const float gMean = 0.5f * (wb[0] + wb[3]);
                worstSplitB = std::max(worstSplitB, std::abs(wb[0] - wb[3]) / std::max(0.1f, gMean));
            }
        }
        // (b) Double-clipped doorway & stripe: no samples trapped at 1.0.
        float minDoorRaw = 100.0f, minStripeRaw = 100.0f;
        for (int y = 96; y < 224; y += 2) {
            for (int x = 96; x < 224; x += 2) {
                float wb[4], rr[4];
                blockWb(x / 2, y / 2, wb, rr);
                const float blkMin = std::min({rr[0], rr[1], rr[2], rr[3]});
                minDoorRaw = std::min(minDoorRaw, blkMin);
                if (x >= 132 && x < 138) minStripeRaw = std::min(minStripeRaw, blkMin);
            }
        }
        // (c) Moving all-clipped white patch fallback: neutralized, zero magenta.
        float worstRatioC = 1.0f;
        for (int y = 106; y < 214; y += 2) {
            for (int x = 606; x < 636; x += 2) {
                float wb[4], rr[4];
                blockWb(x / 2, y / 2, wb, rr);
                const float mx = std::max({wb[0], wb[1], wb[2], wb[3]});
                const float mn = std::min({wb[0], wb[1], wb[2], wb[3]});
                worstRatioC = std::max(worstRatioC, mx / std::max(0.05f, mn));
            }
        }
        // (d) Static cloud edge with sub-pixel shake: neutral edge (column-aligned RGB & centered G1/G2) & headroom.
        float worstRatioD = 1.0f, worstSplitD = 0.0f;
        double cloudSum = 0.0;
        long cloudCnt = 0;
        for (int y = 456; y < 584; y += 2) {
            float prevG2 = 0.0f;
            for (int x = 720; x < 888; x += 2) {
                float wb[4], rr[4];
                blockWb(x / 2, y / 2, wb, rr);
                const float gr = std::max(wb[0] / std::max(0.05f, wb[2]), wb[2] / std::max(0.05f, wb[0]));
                const float gb = std::max(wb[3] / std::max(0.05f, wb[1]), wb[1] / std::max(0.05f, wb[3]));
                worstRatioD = std::max(worstRatioD, std::max(gr, gb));
                if (x > 720) {
                    const float g2Center = 0.5f * (prevG2 + wb[3]);
                    const float gMeanC = 0.5f * (wb[0] + g2Center);
                    worstSplitD = std::max(worstSplitD, std::abs(wb[0] - g2Center) / std::max(0.1f, gMeanC));
                }
                prevG2 = wb[3];
                if (x >= 772 && x < 880) {
                    cloudSum += 0.5f * (wb[0] + wb[3]);
                    ++cloudCnt;
                }
            }
        }
        const float cloudMean = static_cast<float>(cloudSum / std::max(1L, cloudCnt));
        std::printf(
            "gbrg hl artifacts: moveRatio=%.2f moveGsplit=%.2f, doorMin=%.2f stripeMin=%.2f, "
            "fallbackRatio=%.2f, cloudRatio=%.2f cloudGsplit=%.2f cloudMean=%.2f\n",
            worstRatioB, worstSplitB, minDoorRaw, minStripeRaw, worstRatioC, worstRatioD, worstSplitD, cloudMean);
        check(worstRatioB < 1.35f && worstSplitB < 0.30f, "gbrg hl: moving partial-clip edge keeps neutral color and G1/G2");
        check(minDoorRaw >= 2.2f && minStripeRaw >= 3.2f, "gbrg hl: double-clipped doorway stays above clip without 1.0 drop");
        check(worstRatioC < 1.30f, "gbrg hl: moving all-clipped fallback stays neutral (zero magenta)");
        check(worstRatioD < 1.30f && worstSplitD < 0.28f && cloudMean > 2.3f,
              "gbrg hl: static cloud edge stays neutral under sub-pixel shake and recovers headroom");
    }

    // Highlight bracket regression (iPhone BGGR lamp-shade edge + warm highlight ramp):
    // 1. Dark circular silhouette (0.01) next to a double-clipped wall (6.0x) with +/-1 raw px sub-pixel shift on -2 EV
    //    frames must NOT produce periodic 16-px dark/purple dots along the silhouette edge.
    // 2. Warm highlight ramp (R/G=1.12, B/G=0.86) crossing satLo..satHi must NOT dip toward neutral grey-blue.
    {
        constexpr int W = 512, H = 512;
        const int bggrCfa[4] = {2, 1, 1, 0};  // B, G, G, R
        const float tungstenNeutral[3] = {0.594f, 1.0f, 0.349f};
        const float span = 4095.0f - 256.0f;
        const float black4[4] = {256.0f, 256.0f, 256.0f, 256.0f};

        auto sceneAt = [&](float x, float y, int ch) -> float {
            // Left half: dark lamp disc (radius 90 centered at (130, 160)) on a 6x double-clipped bright wall.
            if (x < 256.0f) {
                const float dx = x - 130.0f, dy = y - 160.0f;
                const float dist = std::sqrt(dx * dx + dy * dy);
                const float edge = std::clamp((dist - 90.0f) * 0.5f, 0.0f, 1.0f);
                const float lum = 0.01f + edge * 5.99f;
                return lum * tungstenNeutral[ch];
            }
            // Right half: warm highlight ramp from 0.6x to 2.2x along x in [256, 512).
            const float t = (x - 256.0f) / 256.0f;
            const float lum = 0.6f + 1.6f * t;
            const float tint[3] = {1.12f, 1.00f, 0.86f};
            return lum * tint[ch] * tungstenNeutral[ch];
        };

        auto makeFrame = [&](float sx, float sy, float relGain) {
            std::vector<uint16_t> raw(static_cast<size_t>(W) * H);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    const int k = (y & 1) * 2 + (x & 1);
                    const int ch = bggrCfa[k];
                    const float sig = sceneAt(x - sx, y - sy, ch) * relGain;
                    const float dn = 256.0f + sig * span;
                    raw[static_cast<size_t>(y) * W + x] =
                        static_cast<uint16_t>(std::clamp(std::lround(dn), 0L, 4095L));
                }
            }
            return raw;
        };

        BurstMerger m(W, H, black4, 4095.0f, 1e-5f, 1e-8f, true, /*extendHighlights=*/true);
        m.setColor(bggrCfa, tungstenNeutral);
        auto f0 = makeFrame(0.0f, 0.0f, 1.0f);
        m.addFrame(reinterpret_cast<const uint8_t*>(f0.data()), W * 2, 1.0);
        for (int i = 0; i < 3; ++i) {
            auto fi = makeFrame(0.0f, 0.0f, 1.0f);
            m.addFrame(reinterpret_cast<const uint8_t*>(fi.data()), W * 2, 1.0);
        }
        // Two -2 EV frames with 1 raw-pixel (= 0.5 grey-pixel) sub-pixel shift.
        for (int i = 0; i < 2; ++i) {
            auto fd = makeFrame(1.0f, 1.0f, 0.25f);
            m.addFrame(reinterpret_cast<const uint8_t*>(fd.data()), W * 2, 0.25);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        const float headroom = std::exp2(levels.extraBaselineEv);
        const float outSpan = std::max(1.0f, levels.white - levels.black[0]);

        // Check outside the dark lamp disc (dist >= 96, well inside the 6x wall): no dark dots (< 3.2) and no purple.
        float minWallG = 100.0f;
        float maxNonClipPurple = 1.0f;
        for (int y = 40; y < 280; y += 2) {
            for (int x = 40; x < 236; x += 2) {
                const float dx = x - 130.0f, dy = y - 160.0f;
                if (std::sqrt(dx * dx + dy * dy) < 96.0f) continue;
                const uint16_t rawB = merged[static_cast<size_t>(y) * W + x];
                const uint16_t rawG = merged[static_cast<size_t>(y) * W + x + 1];
                const uint16_t rawR = merged[static_cast<size_t>(y + 1) * W + x + 1];
                const float g = (rawG - levels.black[1]) / outSpan * headroom;
                minWallG = std::min(minWallG, g);
                // Any pixel pulled below WhiteLevel must stay neutral (not purple).
                if (rawG < 65000) {
                    const float rWb = ((rawR - levels.black[3]) / outSpan * headroom) / tungstenNeutral[0];
                    const float bWb = ((rawB - levels.black[0]) / outSpan * headroom) / tungstenNeutral[2];
                    maxNonClipPurple = std::max(maxNonClipPurple, std::max(rWb, bWb) / std::max(0.1f, g));
                }
            }
        }

        // Check warm highlight ramp across the satLo..satHi crossfade (x in [290, 380]): R_wb/G_wb stays warm (>= 1.08).
        float minRampRG = 10.0f;
        for (int y = 128; y < 384; y += 2) {
            for (int x = 290; x < 380; x += 2) {
                const float g = (merged[static_cast<size_t>(y) * W + x + 1] - levels.black[1]) / outSpan * headroom;
                const float r = (merged[static_cast<size_t>(y + 1) * W + x + 1] - levels.black[3]) / outSpan * headroom;
                const float rg = (r / tungstenNeutral[0]) / std::max(0.1f, g);
                minRampRG = std::min(minRampRG, rg);
            }
        }
        std::printf("bggr lamp/ramp: minWallG=%.2f maxNonClipPurple=%.2f minRampRG=%.3f\n", minWallG, maxNonClipPurple,
                    minRampRG);
        check(minWallG >= 3.2f && maxNonClipPurple < 1.25f,
              "bggr hl: dark silhouette next to double-clipped wall has no dark/purple dots under sub-pixel shift");
        check(minRampRG >= 1.08f, "bggr hl: warm highlight ramp keeps warm tint across satLo..satHi without grey dip");
    }

    // Highlight bracket regression: the -2 EV frames see a dark lamp shade a few pixels away from where the reference has
    // it (parallax, or an alignment a tile got wrong), so they are rejected on blocks the reference has clipped. Those
    // blocks must take their level from the valid -2 EV blocks around them; falling back to the 0 EV clip left 2 EV
    // deep holes in the white wall (iPhone, 2026-12-16).
    {
        constexpr int W = 512, H = 512;
        const int cfa[4] = {2, 1, 1, 0};
        const float neutral[3] = {0.594f, 1.0f, 0.349f};
        const float span = 4095.0f - 256.0f;
        const float black4[4] = {256.0f, 256.0f, 256.0f, 256.0f};
        auto makeFrame = [&](float cx, float cy, float relGain) {
            std::vector<uint16_t> raw(static_cast<size_t>(W) * H);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    const int ch = cfa[(y & 1) * 2 + (x & 1)];
                    float lum;
                    if (x < 320) {
                        const float dist = std::hypot(x - cx, y - cy);
                        lum = 0.01f + std::clamp((dist - 90.0f) * 0.5f, 0.0f, 1.0f) * 5.99f;
                    } else {
                        // Static texture, so the frame as a whole has something to align to.
                        lum = 0.25f + 0.15f * std::sin(x * 0.21f) * std::sin(y * 0.17f);
                    }
                    const float dn = 256.0f + lum * neutral[ch] * relGain * span;
                    raw[static_cast<size_t>(y) * W + x] =
                        static_cast<uint16_t>(std::clamp(std::lround(dn), 0L, 4095L));
                }
            }
            return raw;
        };
        const float offsets[][2] = {{4, 0}, {6, 2}, {-4, 6}, {10, -6}};
        float minWallG = 100.0f;
        int purple[2] = {0, 0};  // without and with the fill
        int holes = 0;
        for (int fillOn = 0; fillOn < 2; ++fillOn)
        for (const auto& o : offsets) {
            BurstMerger m(W, H, black4, 4095.0f, 1e-5f, 1e-8f, true, /*extendHighlights=*/true);
            m.setColor(cfa, neutral);
            m.highlightFill = fillOn != 0;
            for (int i = 0; i < 4; ++i) {
                auto f = makeFrame(160.0f, 256.0f, 1.0f);
                m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1.0);
            }
            for (int i = 0; i < 2; ++i) {
                auto f = makeFrame(160.0f + o[0], 256.0f + o[1], 0.25f);
                m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 0.25);
            }
            const uint16_t* merged = m.finish();
            const auto levels = m.outputLevels();
            const float headroom = std::exp2(levels.extraBaselineEv);
            const float outSpan = std::max(1.0f, levels.white - levels.black[0]);
            for (int y = 100; y < 412; y += 2) {
                for (int x = 40; x < 290; x += 2) {
                    const float dist = std::hypot(x - 160.0f, y - 256.0f);
                    if (dist < 90.0f) continue;
                    const uint16_t rawG = merged[static_cast<size_t>(y) * W + x + 1];
                    const float g = (rawG - levels.black[1]) / outSpan * headroom;
                    // Highlights below WhiteLevel, the shade's edge band included. Bayer sampling of the sharp edge
                    // makes some purple by itself, so the fill is held against the same merge without it.
                    if (rawG < 65000 && g > 0.8f) {
                        const float r = (merged[static_cast<size_t>(y + 1) * W + x + 1] - levels.black[3]) / outSpan *
                                        headroom / neutral[0];
                        const float b = (merged[static_cast<size_t>(y) * W + x] - levels.black[0]) / outSpan * headroom /
                                        neutral[2];
                        if (std::max(r, b) / g > 1.25f) ++purple[fillOn];
                    }
                    if (!fillOn || dist < 96.0f) continue;
                    minWallG = std::min(minWallG, g);
                    if (g < 3.2f) ++holes;
                }
            }
        }
        std::printf("bggr displaced shade: minWallG=%.2f holes=%d purple=%d (%d without fill)\n", minWallG, holes,
                    purple[1], purple[0]);
        check(purple[1] <= purple[0] + 10, "bggr hl: the fill adds no purple below WhiteLevel");
        check(holes == 0, "bggr hl: blocks where the -2 EV frames are rejected don't drop to the 0 EV clip");
    }

    // A saturated red patch with only R clipped, gone from there by the time of the -2 EV frames, next to a blown wall:
    // the wall's level must not be filled into the patch's unclipped G and B.
    {
        constexpr int W = 512, H = 512;
        const int cfa[4] = {2, 1, 1, 0};
        const float neutral[3] = {0.594f, 1.0f, 0.349f};
        const float span = 4095.0f - 256.0f;
        const float black4[4] = {256.0f, 256.0f, 256.0f, 256.0f};
        auto makeFrame = [&](int patchY, float relGain) {
            std::vector<uint16_t> raw(static_cast<size_t>(W) * H);
            for (int y = 0; y < H; ++y) {
                for (int x = 0; x < W; ++x) {
                    const int ch = cfa[(y & 1) * 2 + (x & 1)];
                    float v;
                    if (x < 200) {
                        v = 6.0f * neutral[ch];
                    } else if (x >= 224 && x < 288 && y >= patchY && y < patchY + 64) {
                        const float red[3] = {1.3f, 0.10f, 0.05f};
                        v = red[ch];
                    } else {
                        v = (0.25f + 0.15f * std::sin(x * 0.21f) * std::sin(y * 0.17f)) * neutral[ch];
                    }
                    const float dn = 256.0f + v * relGain * span;
                    raw[static_cast<size_t>(y) * W + x] =
                        static_cast<uint16_t>(std::clamp(std::lround(dn), 0L, 4095L));
                }
            }
            return raw;
        };
        BurstMerger m(W, H, black4, 4095.0f, 1e-5f, 1e-8f, true, /*extendHighlights=*/true);
        m.setColor(cfa, neutral);
        for (int i = 0; i < 4; ++i) {
            auto f = makeFrame(96, 1.0f);
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 1.0);
        }
        for (int i = 0; i < 2; ++i) {
            auto f = makeFrame(4096, 0.25f);
            m.addFrame(reinterpret_cast<const uint8_t*>(f.data()), W * 2, 0.25);
        }
        const uint16_t* merged = m.finish();
        const auto levels = m.outputLevels();
        const float headroom = std::exp2(levels.extraBaselineEv);
        const float outSpan = std::max(1.0f, levels.white - levels.black[0]);
        float maxG = 0.0f;
        for (int y = 104; y < 152; y += 2) {
            for (int x = 232; x < 280; x += 2)
                maxG = std::max(maxG, (merged[static_cast<size_t>(y) * W + x + 1] - levels.black[1]) / outSpan * headroom);
        }
        std::printf("bggr red patch: maxG=%.2f\n", maxG);
        check(maxG < 0.6f, "bggr hl: a red patch with only R clipped keeps its G next to a blown wall");
    }

    std::printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
