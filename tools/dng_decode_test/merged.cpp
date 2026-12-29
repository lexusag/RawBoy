// RawBoy Camera's multi-frame DNGs, re-saved as lossy JPEG XL: dng_merge_test in.dng out-dir (in.dng: a Bayer DNG).
//
// Makes the files the camera writes from that frame with the camera's own code (BurstMerger, LongExposure, the merged and
// the linear DNG writers): a burst merge, a long exposure, a double exposure, a burst and a long exposure with highlights
// recovered by -2 EV frames (black 256, white 65535, extra BaselineExposure), and the linear DNG of a video long exposure.
// Each is re-saved as the app does it and both files are decoded as the app decodes them. They have to agree: size,
// orientation, as-shot white, clip level, every channel's mean, colour in blown highlights, the deep shadows, and the tags.
#include "burst_merge.h"
#include "long_exposure.h"
#include "rawboy.h"

#include "dng_auto_ptr.h"
#include "dng_exif.h"
#include "dng_host.h"
#include "dng_info.h"
#include "dng_negative.h"
#include "dng_orientation.h"
#include "dng_stream.h"

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <iterator>
#include <random>
#include <string>
#include <vector>

// The depth trailer lives in decode.cpp, which this test leaves out.
namespace rawboy {
void copyDngDepthTrailer(const uint8_t*, size_t, std::vector<uint8_t>&) {}
}

namespace {

using Bytes = std::vector<uint8_t>;

int failures = 0;
void check(bool ok, const char* what) {
    std::printf("  %s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) failures++;
}

float halfToFloat(uint16_t h) {
    const int e = (h >> 10) & 0x1f, f = h & 0x3ff;
    const float sign = h & 0x8000 ? -1.0f : 1.0f;
    if (e == 0) return sign * static_cast<float>(f) / 16777216.0f;
    if (e == 31) return sign * INFINITY;
    return sign * std::ldexp(1.0f + static_cast<float>(f) / 1024.0f, e - 15);
}

Bytes readFile(const std::string& path) {
    std::ifstream in(path, std::ios::binary);
    return Bytes(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

void writeFile(const std::string& path, const Bytes& data) {
    std::ofstream out(path, std::ios::binary);
    out.write(reinterpret_cast<const char*>(data.data()), static_cast<std::streamsize>(data.size()));
}

/** As the camera app opens a raw (rb_open_black with exactBlack and an automatic pedestal; decodeAny's order). */
bool open(const Bytes& file, rawboy::DecodedImage& out) {
    rawboy::BlackFix black;
    black.exact = true;
    black.pedestal = -1.0f;
    black.clipPlateau = true;
    black.sdkAsLibRaw = true;
    std::string error, dngError;
    if (rawboy::decodeWithLibRaw(file.data(), file.size(), out, error, 0.0f, false, black)) return true;
    out = rawboy::DecodedImage();
    if (rawboy::decodeWithDngSdk(file.data(), file.size(), out, dngError, black)) return true;
    std::printf("  decode failed: %s; %s\n", error.c_str(), dngError.c_str());
    return false;
}

struct Tags {
    double baseline = 0, noiseScale = 0, noiseOffset = 0;
    unsigned orientation = 0, iso = 0;
    double exposureTime = 0;
    std::string model, date, latitudeRef;
};

Tags tagsOf(const Bytes& file) {
    Tags t;
    dng_host host;
    dng_stream stream(file.data(), static_cast<uint32>(file.size()));
    dng_info info;
    info.Parse(host, stream);
    info.PostParse(host);
    AutoPtr<dng_negative> negative(host.Make_dng_negative());
    negative->Parse(host, stream, info);
    negative->PostParse(host, stream, info);
    negative->SynchronizeMetadata();
    t.baseline = negative->BaselineExposure();
    t.orientation = negative->Orientation().GetTIFF();
    if (negative->HasNoiseProfile() && negative->NoiseProfile().NumFunctions() > 0) {
        t.noiseScale = negative->NoiseProfile().NoiseFunction(0).Scale();
        t.noiseOffset = negative->NoiseProfile().NoiseFunction(0).Offset();
    }
    if (const dng_exif* e = negative->GetExif()) {
        t.iso = e->fISOSpeedRatings[0];
        if (e->fExposureTime.d) t.exposureTime = double(e->fExposureTime.n) / e->fExposureTime.d;
        t.model = e->fModel.Get();
        t.latitudeRef = e->fGPSLatitudeRef.Get();
        if (e->fDateTimeOriginal.IsValid()) {
            const dng_date_time& d = e->fDateTimeOriginal.DateTime();
            char text[32];
            std::snprintf(text, sizeof text, "%u-%u-%u %u:%u:%u", d.fYear, d.fMonth, d.fDay, d.fHour, d.fMinute, d.fSecond);
            t.date = text;
        }
    }
    return t;
}

/** The pixels of [like] a bucket takes: by the green of the uncompressed file. */
std::vector<size_t> bucket(const rawboy::DecodedImage& like, float from, float to) {
    std::vector<size_t> at;
    for (size_t i = 0; i + 2 < like.rgb.size(); i += 3 * 7) {
        const float g = halfToFloat(like.rgb[i + 1]);
        if (g >= from && g < to) at.push_back(i);
    }
    return at;
}

void means(const rawboy::DecodedImage& image, const std::vector<size_t>& at, double out[3]) {
    for (int c = 0; c < 3; ++c) {
        double sum = 0;
        for (size_t i : at) sum += halfToFloat(image.rgb[i + c]);
        out[c] = at.empty() ? 0 : sum / static_cast<double>(at.size());
    }
}

float percentile(const rawboy::DecodedImage& image, double p) {
    std::vector<float> g;
    for (size_t i = 1; i < image.rgb.size(); i += 3 * 101) g.push_back(halfToFloat(image.rgb[i]));
    const size_t k = static_cast<size_t>(p * static_cast<double>(g.size() - 1));
    std::nth_element(g.begin(), g.begin() + k, g.end());
    return g[k];
}

/** RMS of the green channel's step to the next pixel over [at]: the noise, where the picture is flat. */
double grain(const rawboy::DecodedImage& image, const std::vector<size_t>& at) {
    double sum = 0;
    size_t n = 0;
    for (size_t i : at) {
        if (i + 4 >= image.rgb.size()) continue;
        const double d = halfToFloat(image.rgb[i + 4]) - halfToFloat(image.rgb[i + 1]);
        sum += d * d;
        n++;
    }
    return n ? std::sqrt(sum / static_cast<double>(n)) : 0;
}

/**
 * [flat]: the brightest thing is a smooth unclipped surface. LibRaw's path can take its narrow peak in the demosaiced
 * channels for a clip; the note in the small file comes from the mosaic, which doesn't. So the two may differ there: what
 * must hold is that the small file finds no pile (the levels are printed, not checked).
 */
void compare(const char* name, const Bytes& original, const std::string& dir, bool expectBlown, bool flat = false) {
    std::printf("== %s\n", name);
    Bytes small;
    std::string error;
    if (rawboy::rewriteDng(original.data(), original.size(), true, 0.2f, 5, nullptr, 0, small, error, 0.0f, false, true) !=
        rawboy::TranscodeResult::Done) {
        std::printf("  FAIL not re-saved (%s)\n", error.c_str());
        failures++;
        return;
    }
    writeFile(dir + "/" + name + ".dng", original);
    writeFile(dir + "/" + name + "-jxl.dng", small);
    std::printf("  %zu -> %zu bytes\n", original.size(), small.size());

    rawboy::DecodedImage a, b;
    if (!open(original, a) || !open(small, b)) {
        failures++;
        return;
    }
    std::printf("  decoders %s / %s, %dx%d, white %.4f,%.4f / %.4f,%.4f, clip %.4f / %.4f\n", a.decoder.c_str(),
                b.decoder.c_str(), a.width, a.height, a.whiteX, a.whiteY, b.whiteX, b.whiteY, a.clipLevel, b.clipLevel);
    check(a.width == b.width && a.height == b.height && a.rgb.size() == b.rgb.size(), "same size");
    if (a.rgb.size() != b.rgb.size()) return;
    check(std::fabs(a.whiteX - b.whiteX) < 5e-4 && std::fabs(a.whiteY - b.whiteY) < 5e-4, "same as-shot white");
    if (flat)
        check(b.clipLevel >= 0.995f * a.clipLevel, "no false clip in the small file");
    else
        check(std::fabs(b.clipLevel / a.clipLevel - 1.0) < 0.02, "same clip level (2%)");

    const Tags x = tagsOf(original), y = tagsOf(small);
    std::printf("  baseline %.3f / %.3f, noise %.3g %.3g / %.3g %.3g, orientation %u / %u\n", x.baseline, y.baseline,
                x.noiseScale, x.noiseOffset, y.noiseScale, y.noiseOffset, x.orientation, y.orientation);
    check(std::fabs(x.baseline - y.baseline) < 0.006, "BaselineExposure kept");
    check(x.orientation == y.orientation, "orientation kept");
    check(std::fabs(x.noiseScale - y.noiseScale) <= 1e-3 * x.noiseScale && std::fabs(x.noiseOffset - y.noiseOffset) <= 1e-3 * x.noiseOffset,
          "NoiseProfile kept");
    check(x.iso == y.iso && std::fabs(x.exposureTime - y.exposureTime) < 1e-6 && x.model == y.model && x.date == y.date &&
              x.latitudeRef == y.latitudeRef,
          "EXIF and GPS kept");

    const auto judge = [&](const char* what, const std::vector<size_t>& at, double limit) {
        double m[3], n[3], worst = 0;
        means(a, at, m);
        means(b, at, n);
        for (int c = 0; c < 3; ++c)
            worst = std::max(worst, m[c] > 1e-5 && n[c] > 1e-5 ? std::fabs(std::log2(n[c] / m[c])) : std::fabs(n[c] - m[c]) * 1e3);
        double apart = 0;
        for (int c = 0; c < 3; ++c) apart = std::max(apart, std::fabs(n[c] - m[c]));
        std::printf("  %s: %zu px, %.5f %.5f %.5f / %.5f %.5f %.5f, at most %.3f EV apart, %.4f%% of the clip level\n", what,
                    at.size(), m[0], m[1], m[2], n[0], n[1], n[2], worst, 100 * apart / a.clipLevel);
        // In the deepest shadows the levels are near zero, where EV means little, and the two decoders differ by themselves
        // (demosaic, hot pixels): 1/1000 of the clip level (-10 EV) also passes there.
        if (flat) return;
        check(at.size() > 100 && (worst < limit || (limit > 0.05 && apart < a.clipLevel / 1000)), what);
    };
    judge("whole picture", bucket(a, -1.0f, 1e9f), 0.05);
    const auto blown = bucket(a, 0.95f * a.clipLevel, 1e9f);
    if (expectBlown) {
        judge("blown highlights", blown, 0.05);
        double n[3];
        means(b, blown, n);
        std::printf("  blown in the small file: R/G %.3f, B/G %.3f\n", n[0] / n[1], n[2] / n[1]);
    }
    judge("above the middle", bucket(a, percentile(a, 0.9), 1e9f), 0.05);
    const auto dark = bucket(a, -1e9f, percentile(a, 0.05));
    judge("deep shadows (darkest 5%)", dark, 0.1);
    std::printf("  shadow grain %.6f / %.6f\n", grain(a, dark), grain(b, dark));
}

struct Frames {
    rawboy::DngStage1 s;
    float black4[4];
    std::mt19937 random{7};

    /** What the reference's clipped samples are taken to be, of the sensor's range. */
    float blownLevel = 2.0f;

    /** The frame's brightest sample: what the sensor clips at, under the file's WhiteLevel on an iPhone. */
    uint16_t pile = 0;

    /**
     * The frame's light times [light], exposed at [exposure] of it, with the sensor's noise. Clipped samples are exact, at
     * [top] (0: where this sensor clips, the frame's own brightest sample).
     */
    std::vector<uint16_t> shot(float light, float exposure, float top = 0) {
        if (!pile) {
            std::vector<size_t> count(65536, 0);
            for (uint16_t v : s.pixels) count[v]++;
            size_t most = 0;
            for (int v = 65535; v > s.white * 0.6f; --v)
                if (count[v] > most) {
                    most = count[v];
                    pile = static_cast<uint16_t>(v);
                }
        }
        const float ceiling = top > 0 ? top : static_cast<float>(pile);
        std::normal_distribution<float> unit(0.0f, 1.0f);
        std::vector<uint16_t> out(s.pixels.size());
        for (int y = 0; y < s.height; ++y) {
            for (int x = 0; x < s.width; ++x) {
                const size_t i = static_cast<size_t>(y) * s.width + x;
                const float black = s.black[(y & 1) * 2 + (x & 1)], range = s.white - black;
                // A sample the reference clipped is taken to be far brighter than the clip.
                const bool blown = s.pixels[i] + 2 >= pile;
                const float level = (blown ? blownLevel : std::max(0.0f, (s.pixels[i] - black) / range)) * light * exposure;
                const float sigma = std::sqrt(std::max(0.0f, s.noiseScale * level * 0.5f + s.noiseOffset * 0.5f));
                const float clean = black + level * range;
                const bool clipped = clean >= ceiling || (blown && light * exposure >= 1);
                const float v = clipped ? ceiling : std::min(ceiling, clean + sigma * unit(random) * range);
                out[i] = static_cast<uint16_t>(std::clamp(std::lround(v), 0L, static_cast<long>(s.white)));
            }
        }
        return out;
    }
};

const uint8_t* bytes(const std::vector<uint16_t>& v) { return reinterpret_cast<const uint8_t*>(v.data()); }

bool merged(const Bytes& reference, const Frames& f, const uint16_t* pixels, const float* black4, float white, float extraEv,
            float frames, Bytes& out) {
    std::string error;
    if (!rawboy::writeMergedCfaDng(reference.data(), reference.size(), pixels, f.s.width, f.s.height, black4, white, extraEv,
                                   frames, nullptr, 0, out, error)) {
        std::printf("FAIL: merged DNG: %s\n", error.c_str());
        failures++;
        return false;
    }
    return true;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 3) {
        std::fprintf(stderr, "usage: %s bayer.dng out-dir | --rewrite in.dng\n", argv[0]);
        return 2;
    }
    // One rewrite alone, for /usr/bin/time -l.
    if (std::string(argv[1]) == "--rewrite") {
        const Bytes in = readFile(argv[2]);
        Bytes out;
        std::string error;
        const auto r = rawboy::rewriteDng(in.data(), in.size(), true, 0.2f, 5, nullptr, 0, out, error, 0.0f, false, true);
        std::printf("%s: %zu -> %zu bytes\n", argv[2], in.size(), out.size());
        return r == rawboy::TranscodeResult::Done ? 0 : 1;
    }
    const Bytes reference = readFile(argv[1]);
    const std::string dir = argv[2];
    Frames f;
    std::string error;
    if (!rawboy::extractDngStage1(reference.data(), reference.size(), f.s, error)) {
        std::printf("FAIL: %s\n", error.c_str());
        return 1;
    }
    const int w = f.s.width, h = f.s.height, stride = w * 2;
    std::printf("reference %dx%d, black %.0f, white %.0f, noise %.3g %.3g\n", w, h, f.s.black[0], f.s.white, f.s.noiseScale,
                f.s.noiseOffset);
    compare("single", reference, dir, false);

    Bytes file;
    {  // Nothing clipped: the brightest thing is a large flat surface with noise, as a lit wall or a sky.
        f.blownLevel = 1.2f;
        const auto p = f.shot(0.5f, 1, f.s.white);
        f.blownLevel = 2.0f;
        if (merged(reference, f, p.data(), nullptr, 0, 0, 1, file)) compare("wall", file, dir, false, true);
        // The same at a low ISO, where the noise is a small fraction.
        const float scale = f.s.noiseScale, offset = f.s.noiseOffset;
        f.blownLevel = 1.2f;
        f.s.noiseScale = scale / 30;
        f.s.noiseOffset = offset / 30;
        const auto q = f.shot(0.5f, 1, f.s.white);
        f.blownLevel = 2.0f;
        f.s.noiseScale = scale;
        f.s.noiseOffset = offset;
        if (merged(reference, f, q.data(), nullptr, 0, 0, 1, file)) compare("wall-clean", file, dir, false, true);
    }
    {  // Burst merge.
        rawboy::BurstMerger merger(w, h, f.s.black, f.s.white, f.s.noiseScale, f.s.noiseOffset);
        for (int i = 0; i < 6; ++i) merger.addFrame(bytes(f.shot(1, 1)), stride, 1.0);
        const uint16_t* p = merger.finish();
        if (p && merged(reference, f, p, nullptr, 0, 0, 6, file)) compare("burst", file, dir, false);
    }
    {  // Long exposure: the mean.
        rawboy::LongExposure stack(w, h, rawboy::LongExposureMode::Average, f.s.black, f.s.white, f.s.noiseScale, f.s.noiseOffset);
        for (int i = 0; i < 12; ++i) stack.addFrame(bytes(f.shot(1, 1)), stride);
        const uint16_t* p = stack.finish();
        if (p && merged(reference, f, p, nullptr, 0, 0, 12, file)) compare("long", file, dir, false);
    }
    {  // Double exposure, lighten: the frame over itself moved by an even step (the same colour sites).
        std::vector<uint16_t> p = f.s.pixels;
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
                p[size_t(y) * w + x] = std::max(f.s.pixels[size_t(y) * w + x],
                                                f.s.pixels[size_t((y + 600) % (h & ~1)) * w + (x + 800) % (w & ~1)]);
        if (merged(reference, f, p.data(), nullptr, 0, 0, 1, file)) compare("double", file, dir, false);
    }
    // Highlights recovered: the scene four times as bright clips the 0 EV frames; -2 EV frames see it.
    const float neutral[3] = {f.s.asShotNeutral[0], f.s.asShotNeutral[1], f.s.asShotNeutral[2]};
    for (const float light : {4.0f, 1.5f}) {
        rawboy::BurstMerger merger(w, h, f.s.black, f.s.white, f.s.noiseScale, f.s.noiseOffset, true, true);
        merger.setColor(f.s.cfa, neutral);
        for (int i = 0; i < 4; ++i) merger.addFrame(bytes(f.shot(light, 1, f.s.white)), stride, 1.0);
        for (int i = 0; i < 2; ++i) merger.addFrame(bytes(f.shot(light, 0.25f, f.s.white)), stride, 0.25);
        const uint16_t* p = merger.finish();
        const auto l = merger.outputLevels();
        std::printf("burst highlights x%.1f: black %.0f white %.0f +%.2f EV\n", light, l.black[0], l.white, l.extraBaselineEv);
        if (p && l.extraBaselineEv > 0 && merged(reference, f, p, l.black, l.white, l.extraBaselineEv, 4, file))
            compare(light > 2 ? "burst-hl-bright" : "burst-hl", file, dir, light > 2);
    }
    {
        rawboy::LongExposure stack(w, h, rawboy::LongExposureMode::Average, f.s.black, f.s.white, f.s.noiseScale, f.s.noiseOffset,
                                   false, true);
        for (int i = 0; i < 8; ++i) stack.addFrame(bytes(f.shot(4, 1, f.s.white)), stride);
        for (int i = 0; i < 2; ++i) stack.addHighlightFrame(bytes(f.shot(4, 0.25f, f.s.white)), stride, 4.0f);
        const uint16_t* p = stack.finish();
        const auto l = stack.outputLevels();
        std::printf("long highlights: black %.0f white %.0f +%.2f EV\n", l.black[0], l.white, l.extraBaselineEv);
        if (p && l.extraBaselineEv > 0 && merged(reference, f, p, l.black, l.white, l.extraBaselineEv, 8, file))
            compare("long-hl", file, dir, true);
    }
    {  // The same with frames that clip where this sensor does, under WhiteLevel, and the merge measuring that clip.
        rawboy::BurstMerger merger(w, h, f.s.black, f.s.white, f.s.noiseScale, f.s.noiseOffset, true, true);
        merger.setColor(f.s.cfa, neutral);
        merger.detectClip();
        for (int i = 0; i < 4; ++i) merger.addFrame(bytes(f.shot(4, 1)), stride, 1.0);
        for (int i = 0; i < 2; ++i) merger.addFrame(bytes(f.shot(4, 0.25f)), stride, 0.25);
        const uint16_t* p = merger.finish();
        const auto l = merger.outputLevels();
        std::printf("burst highlights, sensor clip: black %.0f white %.0f +%.2f EV\n", l.black[0], l.white, l.extraBaselineEv);
        check(l.extraBaselineEv > 1.5f && l.extraBaselineEv < 1.95f, "the merge found the sensor's clip");
        if (p && merged(reference, f, p, l.black, l.white, l.extraBaselineEv, 4, file)) compare("burst-hl-clip", file, dir, true);
    }
    {  // The video long exposure's linear DNG: this frame's picture as 16-bit linear Rec.2020, with blown areas.
        rawboy::DecodedImage image;
        if (!open(reference, image)) return 1;
        std::vector<uint16_t> p(image.rgb.size());
        const float baseline = 1.5f, scale = 65535.0f / std::exp2(baseline) * 4.0f;
        const float top = percentile(image, 0.98);
        for (size_t i = 0; i < p.size(); ++i)
            p[i] = halfToFloat(image.rgb[i - i % 3 + 1]) >= top
                       ? 65535
                       : static_cast<uint16_t>(std::clamp(halfToFloat(image.rgb[i]) * scale, 0.0f, 65535.0f));
        rawboy::PhotoMetadata m;
        m.make = "Apple";
        m.model = "iPhone 15 Pro Max";
        m.iso = 80;
        m.exposureTime = 4.0;
        m.dateTimeOriginal = "2026:12:29 12:00:00";
        m.hasGps = true;
        m.gpsLatitude[0] = 50;
        m.gpsLongitude[0] = 30;
        m.gpsLatitudeRef = 'N';
        m.gpsLongitudeRef = 'E';
        if (rawboy::writeLinearRgbDng(p.data(), image.width, image.height, baseline, 6, &m, nullptr, 0, file, error)) {
            compare("linear", file, dir, true);
        } else {
            std::printf("FAIL: linear DNG: %s\n", error.c_str());
            failures++;
        }
    }
    std::printf("%d failures\n", failures);
    return failures ? 1 : 0;
}
