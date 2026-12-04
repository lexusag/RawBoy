#pragma once

#include "rawboy.h"

#include <cstddef>
#include <cstdint>
#include <vector>

namespace rawboy {

/**
 * A detected spot in full-resolution (display-oriented) pixels; higher score = more obvious.
 * A negative [radius] marks a shadowed bump (a small raised spot under side light, see detectBlemishes), healed by
 * flattening its light and shade ([HealMode::Relief]) instead of patching in donor skin: |radius| is its size. The
 * sign keeps the (x, y, radius, score) float layout the bridges and app code already pass around.
 */
struct Blemish {
    float x, y, radius, score;
    bool isBump() const { return radius < 0; }
};

/** How a healing/retouch stroke repairs pixels inside its mask. */
enum class HealMode : int {
    /** Seamless Poisson cloning in log-RGB (preserves donor texture + shading, matches boundary tone). */
    Heal = 0,
    /** Direct feathered linear-RGB copy from source (edge-safe near eyelids, jawlines, collars). */
    Clone = 1,
    /** High-pass donor texture + harmonic smooth tone fill (best for isolated blemishes on uniform skin). */
    Spot = 2,
    /**
     * Shadowed bumps (Blemish removal's bumps, the brush's Bump mode): takes out most of the bump-sized luminance band (about R/6..R) inside the
     * mask, keeping colour and the finest grain. Donor patches don't work there: bumps come in fields, and the donor
     * skin next to one is as bumpy as the bump.
     */
    Relief = 3,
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

/**
 * Blemish candidates on skin, most obvious first: dark/red spots, plus shadowed bumps (negative radius) when the face
 * is lit from one side: a small highlight next to a small shadow along the light's direction, round (not a crease).
 */
std::vector<Blemish> detectBlemishes(const DecodedImage& img, const SkinMaskView& mask, float faceDiameter);

/**
 * Incrementally synchronizes [img]'s healed pixels to match exactly [blemishes] followed by [strokes].
 * Unwinds backups only back to the first changed operation and applies only new/changed operations.
 * Optional [skin] improves auto-source donor selection on skin (ignored if not valid).
 */
SyncHealResult syncHealing(DecodedImage& img, const std::vector<Blemish>& blemishes,
                           const std::vector<HealPolyStroke>& strokes, const SkinMaskView& skin = {});

/**
 * Unpacks flat float buffer of unified strokes:
 *   per stroke: [pointCount, radius, hasSource(1/0), srcX, srcY, feather, opacity, mode(0 heal / 1 clone / 2 spot / 3 relief), x0, y0, ...]
 */
std::vector<HealPolyStroke> unpackPolyStrokes(const float* data, size_t count);

}  // namespace rawboy
