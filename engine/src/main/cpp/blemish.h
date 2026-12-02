#pragma once

#include "rawboy.h"

#include <cstddef>
#include <cstdint>
#include <vector>

namespace rawboy {

/** A detected spot in full-resolution (display-oriented) pixels; higher score = more obvious. */
struct Blemish {
    float x, y, radius, score;
};

/**
 * Legacy single-disk healing stroke (kept for backwards-compatible callers).
 * New callers should use [HealPolyStroke] + [syncHealing].
 */
struct HealStroke {
    float x, y, radius;
    bool hasSource;
    float srcX, srcY;
    float feather;
};

/** How a healing/retouch stroke repairs pixels inside its mask. */
enum class HealMode : int {
    /** Seamless Poisson cloning in log-RGB (preserves donor texture + shading, matches boundary tone). */
    Heal = 0,
    /** Direct feathered linear-RGB copy from source (edge-safe near eyelids, jawlines, collars). */
    Clone = 1,
    /** High-pass donor texture + harmonic smooth tone fill (best for isolated blemishes on uniform skin). */
    Spot = 2,
};

/**
 * One complete retouch stroke (click or drag polyline) in full-resolution display pixels, solved as a single
 * unified mask domain instead of sequential overlapping disks.
 */
struct HealPolyStroke {
    /** Flat (x0, y0, x1, y1, ...) in full-resolution pixels; at least 2 floats (1 point). */
    std::vector<float> points;
    float radius = 10.0f;
    bool hasSource = false;
    /** Source anchor corresponding to points[0..1]; the rest of the stroke keeps the same offset. */
    float srcX = 0.0f;
    float srcY = 0.0f;
    /** 0..1: outer edge transition softness. */
    float feather = 0.8f;
    /** 0..1: blend weight over the original image. */
    float opacity = 1.0f;
    HealMode mode = HealMode::Heal;
};

/** Axis-aligned pixel rectangle in full-resolution image coordinates. */
struct HealRect {
    int x = 0, y = 0, width = 0, height = 0;
    bool empty() const { return width <= 0 || height <= 0; }
    void expand(int rx, int ry, int rw, int rh) {
        if (rw <= 0 || rh <= 0) return;
        if (empty()) {
            x = rx;
            y = ry;
            width = rw;
            height = rh;
            return;
        }
        const int x0 = std::min(x, rx);
        const int y0 = std::min(y, ry);
        const int x1 = std::max(x + width, rx + rw);
        const int y1 = std::max(y + height, ry + rh);
        x = x0;
        y = y0;
        width = x1 - x0;
        height = y1 - y0;
    }
};

/** Result of an incremental [syncHealing] call. */
struct SyncHealResult {
    /** Bounding rectangle of all full-resolution pixels modified (unwound or newly healed). */
    HealRect dirty;
    /** Resolved (srcX, srcY) in full-resolution pixels for each input stroke (2 floats per stroke). */
    std::vector<float> resolvedSources;
};

/** The skin probability map (whole image, display orientation). */
struct SkinMaskView {
    const float* data = nullptr;
    int width = 0, height = 0;
    bool valid() const { return data != nullptr && width >= 2 && height >= 2; }
};

std::vector<Blemish> detectBlemishes(const DecodedImage& img, const SkinMaskView& mask, float faceDiameter);

/** Heals one automatic spot in place, recording the original pixels in [backups]. */
void healBlemish(DecodedImage& img, const Blemish& spot, std::vector<HealBackup>& backups);

/** Legacy single-disk heal, routed through the unified solver. */
void healStroke(DecodedImage& img, const HealStroke& spot, std::vector<HealBackup>& backups);

/**
 * Incrementally synchronizes [img]'s healed pixels to match exactly [blemishes] followed by [strokes].
 * Unwinds backups only back to the first changed operation and applies only new/changed operations.
 * Optional [skin] improves auto-source donor selection on skin (ignored if not valid).
 */
SyncHealResult syncHealing(DecodedImage& img, const std::vector<Blemish>& blemishes,
                           const std::vector<HealPolyStroke>& strokes, const SkinMaskView& skin = {});

/**
 * Unpacks flat float buffer of unified strokes:
 *   per stroke: [pointCount, radius, hasSource(1/0), srcX, srcY, feather, opacity, mode(0/1/2), x0, y0, ...]
 */
std::vector<HealPolyStroke> unpackPolyStrokes(const float* data, size_t count);

/** Undoes all healing recorded in [backups]. */
void restoreBackups(DecodedImage& img, std::vector<HealBackup>& backups);

}  // namespace rawboy
