// The DNG SDK decoder against LibRaw: dng_decode_test in.dng.
//
// A Packer Small raw (lossy JPEG XL) is decoded by the DNG SDK, the same photo's original DNG by LibRaw. Both must put
// the scene at the same level: the SDK path once left green at 1 where LibRaw normalises its white balance to the
// largest multiplier, so a Small raw opened a stop or more brighter in Auto (a Pixel 9 Pro's blue multiplier is 2).
// Compares the mean of both images and the clip levels (the original's gain maps lift its corners a little, so the
// means may differ by a few percent; a DNG with only AsShotWhiteXY, like a Pixel night shot, gets a slightly different
// white balance from LibRaw than from the SDK, which moves the clip level by about 9%).
//
// Then the same as RawBoy Camera does it (BlackFix::sdkAsLibRaw, on a lossyLinear rewrite): there the re-saved file has to
// open as the original did, with the same white (saved edits hold it), levels per channel and blown highlights.
#include "rawboy.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iterator>
#include <vector>

// The depth trailer lives in decode.cpp, which this test leaves out.
namespace rawboy {
void copyDngDepthTrailer(const uint8_t*, size_t, std::vector<uint8_t>&) {}
}

namespace {

int failures = 0;
void check(bool ok, const char* what) {
    std::printf("%s: %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) failures++;
}

float halfToFloat(uint16_t h) {
    const int e = (h >> 10) & 0x1f, f = h & 0x3ff;
    if (e == 0) return static_cast<float>(f) / 16777216.0f;
    if (e == 31) return INFINITY;
    return std::ldexp(1.0f + static_cast<float>(f) / 1024.0f, e - 15);
}

double meanOf(const rawboy::DecodedImage& image) {
    double sum = 0;
    uint64_t count = 0;
    for (size_t i = 0; i < image.rgb.size(); i += 97) {
        sum += halfToFloat(image.rgb[i]);
        count++;
    }
    return sum / static_cast<double>(count);
}

/** Mean of channel [c], of all pixels or only of those where [like] is at least [from] in green. */
double channelMean(const rawboy::DecodedImage& image, int c, const rawboy::DecodedImage& like, float from) {
    double sum = 0;
    uint64_t count = 0;
    for (size_t i = 0; i + 2 < image.rgb.size(); i += 3 * 31) {
        if (halfToFloat(like.rgb[i + 1]) < from) continue;
        sum += halfToFloat(image.rgb[i + c]);
        count++;
    }
    return count ? sum / static_cast<double>(count) : 0;
}

/** [save]: where to write the re-saved file, for apple_raw.swift; null = nowhere. */
void checkCameraWay(const std::vector<uint8_t>& original, const char* save) {
    std::string error;
    std::vector<uint8_t> small;
    if (rawboy::rewriteDng(original.data(), original.size(), true, 0.2f, 5, nullptr, 0, small, error, 0.0f, false, true) !=
        rawboy::TranscodeResult::Done) {
        std::printf("FAIL: could not re-save the input as RawBoy Camera does (%s)\n", error.c_str());
        failures++;
        return;
    }
    if (save) {
        std::ofstream out(save, std::ios::binary);
        out.write(reinterpret_cast<const char*>(small.data()), static_cast<std::streamsize>(small.size()));
    }
    rawboy::BlackFix black;
    black.exact = true;
    black.pedestal = -1.0f;
    black.clipPlateau = true;
    black.sdkAsLibRaw = true;
    rawboy::DecodedImage a, b;
    if (!rawboy::decodeWithLibRaw(original.data(), original.size(), a, error, 0.0f, false, black) ||
        !rawboy::decodeWithDngSdk(small.data(), small.size(), b, error, black)) {
        std::printf("FAIL: %s\n", error.c_str());
        failures++;
        return;
    }
    std::printf("Camera: white %.4f,%.4f and %.4f,%.4f; clip level %.4f and %.4f\n", a.whiteX, a.whiteY, b.whiteX, b.whiteY,
                a.clipLevel, b.clipLevel);
    check(std::fabs(a.whiteX - b.whiteX) < 5e-4 && std::fabs(a.whiteY - b.whiteY) < 5e-4, "the as-shot white is the same");
    check(std::fabs(b.clipLevel / a.clipLevel - 1.0) < 0.02, "the clip level is the same (within 2%)");
    check(a.rgb.size() == b.rgb.size(), "the size is the same");
    if (a.rgb.size() != b.rgb.size()) return;
    for (const float from : {0.0f, 0.8f * a.clipLevel}) {
        double worst = 0;
        for (int c = 0; c < 3; ++c) {
            const double x = channelMean(a, c, a, from), y = channelMean(b, c, a, from);
            if (x > 0 && y > 0) worst = std::max(worst, std::fabs(std::log2(y / x)));
        }
        std::printf("%s: at most %.3f EV apart\n", from > 0 ? "blown highlights" : "whole picture", worst);
        check(worst < 0.05, "every channel's mean is the same (within 0.05 EV)");
    }

    // The other apps (Pro, Auto, Desktop) open both without any of that: only measured, docs/camera.md has the numbers.
    rawboy::DecodedImage c, d;
    if (rawboy::decodeWithLibRaw(original.data(), original.size(), c, error) &&
        rawboy::decodeWithDngSdk(small.data(), small.size(), d, error)) {
        std::printf("other apps: white %.4f,%.4f and %.4f,%.4f;", c.whiteX, c.whiteY, d.whiteX, d.whiteY);
        for (int k = 0; k < 3; ++k) std::printf(" %+.3f", std::log2(channelMean(d, k, c, 0) / channelMean(c, k, c, 0)));
        std::printf(" EV\n");
    }
}

/** A JPEG XL DNG that RawBoy Camera didn't compress opens in the camera as it does everywhere else. */
void checkForeign(const std::vector<uint8_t>& small) {
    rawboy::BlackFix black;
    black.exact = true;
    black.pedestal = -1.0f;
    black.clipPlateau = true;
    black.sdkAsLibRaw = true;
    std::string error;
    rawboy::DecodedImage plain, camera;
    check(rawboy::decodeWithDngSdk(small.data(), small.size(), plain, error) &&
              rawboy::decodeWithDngSdk(small.data(), small.size(), camera, error, black) && plain.rgb == camera.rgb &&
              plain.clipLevel == camera.clipLevel && plain.whiteX == camera.whiteX,
          "a file without RawBoy Camera's note opens the usual way");
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2) {
        std::fprintf(stderr, "usage: %s in.dng [re-saved.dng]\n", argv[0]);
        return 2;
    }
    std::ifstream in(argv[1], std::ios::binary);
    std::vector<uint8_t> original((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());

    std::string error;
    std::vector<uint8_t> small;
    const auto made = rawboy::transcodeToLossyJxlDng(original.data(), original.size(), 0.2f, 3, small, error);
    if (made == rawboy::TranscodeResult::NotApplicable) {
        std::printf("no mosaic: only as RawBoy Camera re-saves it\n");
        checkCameraWay(original, argc > 2 ? argv[2] : nullptr);
        return failures ? 1 : 0;
    }
    if (made != rawboy::TranscodeResult::Done) {
        std::printf("FAIL: could not make a Small raw of the input (%s)\n", error.c_str());
        return 1;
    }
    rawboy::DecodedImage libraw, sdk;
    if (!rawboy::decodeWithLibRaw(original.data(), original.size(), libraw, error, 0.0f, true)) {
        std::printf("FAIL: LibRaw: %s\n", error.c_str());
        return 1;
    }
    if (!rawboy::decodeWithDngSdk(small.data(), small.size(), sdk, error)) {
        std::printf("FAIL: DNG SDK: %s\n", error.c_str());
        return 1;
    }
    const double a = meanOf(libraw), b = meanOf(sdk);
    std::printf("mean: LibRaw %.4f, DNG SDK %.4f; clip level: LibRaw %.3f, DNG SDK %.3f\n", a, b, libraw.clipLevel,
                sdk.clipLevel);
    check(std::fabs(b / a - 1.0) < 0.15, "the mean level matches (within 15%)");
    check(std::fabs(sdk.clipLevel / libraw.clipLevel - 1.0) < 0.12, "the clip level matches (within 12%)");
    checkForeign(small);
    checkCameraWay(original, argc > 2 ? argv[2] : nullptr);
    return failures ? 1 : 0;
}
