#pragma once
// Finds where a raw's channels really clip, from the pixels themselves.
//
// LibRaw's per-channel clip is the white level times the white balance multiplier. A merged or re-saved raw (RawBoy
// Camera's bursts: base frames at one exposure plus darker tail frames, BaselineExposure raised) can clip all channels
// at the same lower raw level instead. Unclipped, that level is a *magenta* white after the multipliers
// (R x1.7, B x2.2 against G), and blendClipped never fires because nothing reaches 90% of the theoretical clip.
// A real clip is a pile of pixels at one value with nothing above it: the histogram top has a sharp edge.
#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace rawboy {

/**
 * The smallest gap between populated bins in the 2048 bins under [v]: 1 for real sensor data, the quantization step for
 * a raw whose 10/12-bit values were scaled up to 16 bits (only every 64th bin is ever populated).
 */
inline int populatedStep(const std::vector<uint32_t>& hist, int v) {
    int step = 0, last = -1;
    for (int i = std::max(0, v - 2048); i < v; ++i) {
        if (hist[i] == 0) continue;
        if (last >= 0 && (step == 0 || i - last < step)) step = i - last;
        last = i;
    }
    return std::clamp(step, 1, 256);
}

/**
 * The plateau of one channel's histogram [hist] (65536 bins, [pixels] in total), or -1. It is the highest value whose
 * three neighbouring bins hold at least [minShare] of the pixels, with that pile at least [edgeRatio] times what the
 * bins 8..12 below it hold: a sharp edge, not the tail of a smooth distribution (a bright wall's noise has none).
 * Quantized data (a populated bin only every q-th) is measured in cells of q bins: neighbourhood and the 8..12 range
 * are scaled by q, else its empty bins read as a cliff under any smooth slope.
 */
inline int findClipPlateau(const std::vector<uint32_t>& hist, size_t pixels, double minShare = 1e-4,
                           double edgeRatio = 4.0) {
    if (hist.size() != 65536 || pixels == 0) return -1;
    const double minCount = minShare * double(pixels);
    for (int v = 65534; v >= 64; --v) {
        if (double(hist[v - 1]) + hist[v] + hist[v + 1] < minCount) continue;
        const int q = populatedStep(hist, v);
        const int r = std::max(1, q / 2);
        if (v + r > 65535 || v - 12 * q < 0) return -1;
        double s = 0.0;
        for (int i = v - r; i <= v + r; ++i) s += hist[i];
        double below = 0.0;
        for (int i = v - 12 * q; i < v - 8 * q; ++i) below += hist[i];
        if (s < edgeRatio * std::max(below, 1.0)) return -1;  // a smooth slope: no plateau under the highest dense bin
        int best = v - r;
        for (int i = v - r; i <= v + r; ++i)
            if (hist[i] > hist[best]) best = i;
        return best;
    }
    return -1;
}

/**
 * findClipPlateau for samples that went through lossy compression, which spreads the pile over about [step] bins: looked for in
 * cells of [step], at four offsets, since the pile may lie across two cells. The pile's own mean, or -1.
 */
inline int findSpreadPlateau(const std::vector<uint32_t>& hist, size_t pixels, int step) {
    if (hist.size() != 65536 || step <= 1) return findClipPlateau(hist, pixels);
    for (int phase = 0; phase < 4; ++phase) {
        const int shift = phase * step / 4;
        std::vector<uint32_t> cells(65536, 0);
        for (int v = 0; v < 65536; ++v) cells[std::min(65535, (v + shift) / step * step)] += hist[v];
        const int cell = findClipPlateau(cells, pixels);
        if (cell < 0) continue;
        double sum = 0.0, count = 0.0;
        for (int v = std::max(0, cell - shift); v < std::min(65536, cell - shift + step); ++v) {
            sum += double(hist[v]) * v;
            count += hist[v];
        }
        if (count > 0.0) return static_cast<int>(sum / count + 0.5);
    }
    return -1;
}

/**
 * Lowers [clip] (per camera channel, in the output units of the decoder's loop: value * fixGain - blackOut) to each
 * channel's real plateau when it sits clearly under the theoretical clip (0.1 .. 0.995 of it). [src] is LibRaw's
 * white balanced image, [step] values per pixel. Channels without a plateau keep theirs.
 * [spread]: per channel, how many bins lossy compression spreads a value over (findSpreadPlateau); null for untouched samples.
 */
inline void detectClipPlateaus(const uint16_t* src, size_t pixels, int step, float fixGain, const float blackOut[3],
                               float clip[3], const int* spread = nullptr) {
    std::vector<uint32_t> hist[3] = {std::vector<uint32_t>(65536, 0), std::vector<uint32_t>(65536, 0),
                                     std::vector<uint32_t>(65536, 0)};
    const uint16_t* p = src;
    for (size_t i = 0; i < pixels; ++i, p += step) {
        ++hist[0][p[0]];
        ++hist[1][p[1]];
        ++hist[2][p[2]];
    }
    for (int c = 0; c < 3; ++c) {
        const int v = spread ? findSpreadPlateau(hist[c], pixels, spread[c]) : findClipPlateau(hist[c], pixels);
        if (v < 0) continue;
        const float out = float(v) * fixGain - blackOut[c];
        if (out >= 0.1f * clip[c] && out < 0.995f * clip[c]) clip[c] = out;
    }
}

}  // namespace rawboy
