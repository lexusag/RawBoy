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
 * The plateau of one channel's histogram [hist] (65536 bins, [pixels] in total), or -1. It is the highest value whose
 * three neighbouring bins hold at least [minShare] of the pixels, with that pile at least [edgeRatio] times what the
 * bins 8..12 below it hold: a sharp edge, not the tail of a smooth distribution (a bright wall's noise has none).
 */
inline int findClipPlateau(const std::vector<uint32_t>& hist, size_t pixels, double minShare = 1e-4,
                           double edgeRatio = 4.0) {
    if (hist.size() != 65536 || pixels == 0) return -1;
    const double minCount = minShare * double(pixels);
    for (int v = 65534; v >= 64; --v) {
        const double s = double(hist[v - 1]) + hist[v] + hist[v + 1];
        if (s < minCount) continue;
        double below = 0.0;
        for (int i = v - 12; i < v - 8; ++i) below += hist[i];
        if (s < edgeRatio * std::max(below, 1.0)) return -1;  // a smooth slope: no plateau under the highest dense bin
        int best = v - 1;
        for (int i = v; i <= v + 1; ++i)
            if (hist[i] > hist[best]) best = i;
        return best;
    }
    return -1;
}

/**
 * Lowers [clip] (per camera channel, in the output units of the decoder's loop: value * fixGain - blackOut) to each
 * channel's real plateau when it sits clearly under the theoretical clip (0.1 .. 0.995 of it). [src] is LibRaw's
 * white balanced image, [step] values per pixel. Channels without a plateau keep theirs.
 */
inline void detectClipPlateaus(const uint16_t* src, size_t pixels, int step, float fixGain, const float blackOut[3],
                               float clip[3]) {
    std::vector<uint32_t> hist[3] = {std::vector<uint32_t>(65536, 0), std::vector<uint32_t>(65536, 0),
                                     std::vector<uint32_t>(65536, 0)};
    const uint16_t* p = src;
    for (size_t i = 0; i < pixels; ++i, p += step) {
        ++hist[0][p[0]];
        ++hist[1][p[1]];
        ++hist[2][p[2]];
    }
    for (int c = 0; c < 3; ++c) {
        const int v = findClipPlateau(hist[c], pixels);
        if (v < 0) continue;
        const float out = float(v) * fixGain - blackOut[c];
        if (out >= 0.1f * clip[c] && out < 0.995f * clip[c]) clip[c] = out;
    }
}

}  // namespace rawboy
