// Host test of engine/src/main/cpp/burst_merge.cpp on synthetic bursts: a continuous scene sampled with sub-pixel
// hand shake, Poisson-Gaussian noise, a moving square and clipped highlights. Run: tools/burst_merge/run.sh
#include <atomic>
#include <chrono>
#include <thread>
#include "burst_merge.h"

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

int main() {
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

    std::printf(failures ? "%d FAILED\n" : "all passed\n", failures);
    return failures ? 1 : 0;
}
