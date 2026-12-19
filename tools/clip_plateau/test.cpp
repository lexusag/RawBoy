// Host test for clip_plateau.h: a pile of equal values with an edge is found, a smooth bright wall is not.
#include <cassert>
#include <cmath>
#include <cstdio>
#include <random>
#include <vector>
#include "clip_plateau.h"
using namespace rawboy;
int main() {
    const size_t n = 400 * 300;
    std::mt19937 rng(7);
    std::normal_distribution<float> noise(0.0f, 300.0f);
    std::vector<uint16_t> img(n * 3);
    // Wall: smooth noisy bright values around 20000 per channel, no clip.
    for (auto& v : img) v = uint16_t(std::min(65000.0f, std::max(0.0f, 20000.0f + noise(rng))));
    float clip[3] = {49448, 29668, 65535}, black[3] = {0, 0, 0};
    detectClipPlateaus(img.data(), n, 3, 1.0f, black, clip);
    assert(clip[0] == 49448 && clip[1] == 29668 && clip[2] == 65535);  // untouched
    // Lamp: 2% of the pixels pile up at 0.95 of each channel's clip.
    for (size_t i = 0; i < n / 50; ++i) {
        img[i * 3] = 46975;
        img[i * 3 + 1] = 28185;
        img[i * 3 + 2] = 62258;
    }
    detectClipPlateaus(img.data(), n, 3, 1.0f, black, clip);
    assert(std::fabs(clip[0] - 46975) < 2 && std::fabs(clip[1] - 28185) < 2 && std::fabs(clip[2] - 62258) < 2);
    // A pile at the theoretical clip itself is not an override.
    float clip2[3] = {46975, 28185, 62258};
    detectClipPlateaus(img.data(), n, 3, 1.0f, black, clip2);
    assert(clip2[0] == 46975 && clip2[1] == 28185 && clip2[2] == 62258);
    std::puts("clip_plateau ok");
}
