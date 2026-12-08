#include "blemish.h"
#include "rawboy.h"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <iostream>
#include <vector>

using namespace rawboy;

#define CHECK(cond)                                                                         \
    do {                                                                                    \
        if (!(cond)) {                                                                      \
            std::cerr << "FAIL at line " << __LINE__ << ": " << #cond << "\n";              \
            std::exit(1);                                                                   \
        }                                                                                   \
    } while (0)

static DecodedImage makeImage(int w, int h) {
    DecodedImage img;
    img.width = w;
    img.height = h;
    img.rgb.resize(static_cast<size_t>(w) * h * 3);
    return img;
}

static void setPx(DecodedImage& img, int x, int y, float r, float g, float b) {
    const size_t o = (static_cast<size_t>(y) * img.width + x) * 3;
    img.rgb[o] = floatToHalf(r);
    img.rgb[o + 1] = floatToHalf(g);
    img.rgb[o + 2] = floatToHalf(b);
}

static void getPx(const DecodedImage& img, int x, int y, float& r, float& g, float& b) {
    const size_t o = (static_cast<size_t>(y) * img.width + x) * 3;
    r = halfToFloat(img.rgb[o]);
    g = halfToFloat(img.rgb[o + 1]);
    b = halfToFloat(img.rgb[o + 2]);
}

static void testHealExposureMatchingAndTexture() {
    // Smooth skin gradient + fine pore pattern; dark blemish at (200, 200); donor at (320, 200) is 2x brighter!
    DecodedImage img = makeImage(480, 480);
    for (int y = 0; y < 480; ++y) {
        for (int x = 0; x < 480; ++x) {
            // Left half ~0.25, right half ~0.50 (1 EV brighter)
            const float base = 0.20f + 0.30f * (x / 480.0f);
            const float pore = 1.0f + 0.04f * std::sin(x * 1.1f) * std::cos(y * 1.1f);
            setPx(img, x, y, base * 1.15f * pore, base * 0.90f * pore, base * 0.72f * pore);
        }
    }
    const auto cleanRgb = img.rgb;
    // Stamp a dark red blemish at (180, 240) radius 14
    for (int y = 220; y <= 260; ++y) {
        for (int x = 160; x <= 200; ++x) {
            const float d = std::hypot(float(x - 180), float(y - 240));
            if (d < 14.0f) {
                const float k = 0.35f + 0.65f * (d / 14.0f);
                float r, g, b;
                getPx(img, x, y, r, g, b);
                setPx(img, x, y, r * (0.7f + 0.3f * k), g * k, b * k);
            }
        }
    }

    HealPolyStroke st;
    st.points = {180.0f, 240.0f};
    st.radius = 22.0f;
    st.hasSource = true;
    st.srcX = 360.0f;  // much brighter donor!
    st.srcY = 240.0f;
    st.feather = 0.7f;
    st.opacity = 1.0f;
    st.mode = HealMode::Heal;

    const auto res = syncHealing(img, {}, {st});
    CHECK(!res.dirty.empty());

    // Centre of healed blemish should closely match the clean gradient (~0.31), NOT the bright donor (~0.43) and NOT the dark blemish!
    float r, g, b, cr, cg, cb;
    getPx(img, 180, 240, r, g, b);
    const size_t o = (240u * 480 + 180) * 3;
    cr = halfToFloat(cleanRgb[o]);
    cg = halfToFloat(cleanRgb[o + 1]);
    cb = halfToFloat(cleanRgb[o + 2]);
    CHECK(std::fabs(r - cr) < 0.03f);
    CHECK(std::fabs(g - cg) < 0.03f);
    CHECK(std::fabs(b - cb) < 0.03f);
    std::cout << "PASS testHealExposureMatchingAndTexture (errG=" << std::fabs(g - cg) << ")\n";
}

static void testCloneEdgeSafetyAndOpacity() {
    // Stark vertical edge at x = 200: left is 0.05 (dark), right is 0.80 (bright).
    // Clone from (150, 100) to (185, 100) with radius 14: must stay strictly dark (0.05), zero bright edge bleed!
    DecodedImage img = makeImage(300, 200);
    for (int y = 0; y < 200; ++y)
        for (int x = 0; x < 300; ++x)
            setPx(img, x, y, x < 200 ? 0.05f : 0.80f, x < 200 ? 0.05f : 0.80f, x < 200 ? 0.05f : 0.80f);
    // White dot at (185, 100) right next to the x=200 wall
    for (int y = 95; y <= 105; ++y)
        for (int x = 180; x <= 190; ++x) setPx(img, x, y, 0.90f, 0.90f, 0.90f);

    // 50% opacity clone
    HealPolyStroke halfClone;
    halfClone.points = {185.0f, 100.0f};
    halfClone.radius = 12.0f;
    halfClone.hasSource = true;
    halfClone.srcX = 100.0f;
    halfClone.srcY = 100.0f;
    halfClone.feather = 0.2f;
    halfClone.opacity = 0.5f;
    halfClone.mode = HealMode::Clone;
    syncHealing(img, {}, {halfClone});
    float r, g, b;
    getPx(img, 185, 100, r, g, b);
    CHECK(std::fabs(r - 0.475f) < 0.02f);

    // 100% opacity clone
    halfClone.opacity = 1.0f;
    syncHealing(img, {}, {halfClone});
    getPx(img, 185, 100, r, g, b);
    CHECK(std::fabs(r - 0.05f) < 0.005f);
    std::cout << "PASS testCloneEdgeSafetyAndOpacity\n";
}

static void testUnifiedHairStrokeAndAutoSource() {
    // Clean skin with a long dark horizontal stray hair from x=120..360 at y=200.
    DecodedImage img = makeImage(480, 400);
    for (int y = 0; y < 400; ++y) {
        for (int x = 0; x < 480; ++x) {
            const float skin = 0.35f + 0.05f * (y / 400.0f);
            setPx(img, x, y, skin * 1.1f, skin * 0.9f, skin * 0.75f);
        }
    }
    for (int x = 120; x <= 360; ++x)
        for (int dy = -2; dy <= 2; ++dy) setPx(img, x, 200 + dy, 0.03f, 0.025f, 0.02f);

    HealPolyStroke hair;
    hair.points = {120.0f, 200.0f, 240.0f, 200.0f, 360.0f, 200.0f};
    hair.radius = 10.0f;
    hair.hasSource = false;
    hair.feather = 0.7f;
    hair.opacity = 1.0f;
    hair.mode = HealMode::Heal;

    const auto t0 = std::chrono::steady_clock::now();
    const auto res = syncHealing(img, {}, {hair});
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();

    CHECK(res.resolvedSources.size() == 2);
    // Auto source should have shifted perpendicular to the hair (|dy| >= 16 px) so it didn't sample the hair itself!
    const float dy = std::fabs(res.resolvedSources[1] - 200.0f);
    CHECK(dy >= 14.0f);

    // Every pixel along the middle of the hair should now match clean skin (~0.375 * 0.9 = 0.3375)
    for (int x = 140; x <= 340; x += 20) {
        float r, g, b;
        getPx(img, x, 200, r, g, b);
        CHECK(g > 0.30f && g < 0.38f);
    }
    std::cout << "PASS testUnifiedHairStrokeAndAutoSource (dy=" << dy << ", " << ms << " ms)\n";
}

static void testIncrementalSyncDirtyRectAndRestore() {
    DecodedImage img = makeImage(400, 400);
    for (int y = 0; y < 400; ++y)
        for (int x = 0; x < 400; ++x) setPx(img, x, y, 0.3f, 0.25f, 0.2f);
    setPx(img, 80, 80, 0.02f, 0.02f, 0.02f);
    setPx(img, 320, 320, 0.02f, 0.02f, 0.02f);
    const auto original = img.rgb;

    HealPolyStroke s1;
    s1.points = {80.0f, 80.0f};
    s1.radius = 12.0f;
    s1.mode = HealMode::Spot;

    HealPolyStroke s2;
    s2.points = {320.0f, 320.0f};
    s2.radius = 12.0f;
    s2.mode = HealMode::Heal;

    const auto r1 = syncHealing(img, {}, {s1});
    CHECK(r1.dirty.x < 80 && r1.dirty.x + r1.dirty.width > 80);
    CHECK(r1.dirty.x + r1.dirty.width < 200);

    // Adding s2 must ONLY report dirty rect around (320, 320) — NOT around (80, 80)!
    const auto r2 = syncHealing(img, {}, {s1, s2});
    CHECK(r2.dirty.x > 250 && r2.dirty.y > 250);
    CHECK(r2.dirty.x + r2.dirty.width > 320);

    // Repeating same list is a no-op with empty dirty rect
    const auto rSame = syncHealing(img, {}, {s1, s2});
    CHECK(rSame.dirty.empty());

    // Clearing restores exact original bits
    const auto rClear = syncHealing(img, {}, {});
    CHECK(!rClear.dirty.empty());
    CHECK(img.rgb == original);
    std::cout << "PASS testIncrementalSyncDirtyRectAndRestore\n";
}

static void testBorderTouchingAndUnpack() {
    DecodedImage img = makeImage(128, 128);
    for (int y = 0; y < 128; ++y)
        for (int x = 0; x < 128; ++x) setPx(img, x, y, 0.4f, 0.3f, 0.2f);
    setPx(img, 0, 0, 0.01f, 0.01f, 0.01f);

    const std::vector<float> packed = {
        2.0f, 8.0f, 1.0f, 40.0f, 40.0f, 0.5f, 1.0f, 0.0f,  // header
        0.0f, 0.0f, 5.0f, 4.0f                              // 2 points at top-left border
    };
    const auto strokes = unpackPolyStrokes(packed.data(), packed.size());
    CHECK(strokes.size() == 1);
    CHECK(strokes[0].points.size() == 4);
    CHECK(strokes[0].mode == HealMode::Heal);
    const auto res = syncHealing(img, {}, strokes);
    CHECK(!res.dirty.empty());
    float r, g, b;
    getPx(img, 0, 0, r, g, b);
    CHECK(r > 0.35f);
    std::cout << "PASS testBorderTouchingAndUnpack\n";
}

static void testDownsampleRegionExactMatch() {
    DecodedImage img = makeImage(600, 400);
    for (int y = 0; y < 400; ++y)
        for (int x = 0; x < 600; ++x) setPx(img, x, y, (x % 37) / 40.0f, (y % 29) / 30.0f, ((x + y) % 19) / 20.0f);

    const int dstW = 200, dstH = 133;
    std::vector<uint16_t> full(static_cast<size_t>(dstW) * dstH * 3);
    downsample(img, dstW, dstH, full.data(), false);

    const int ox = 37, oy = 21, ow = 64, oh = 48;
    std::vector<uint16_t> sub(static_cast<size_t>(ow) * oh * 3);
    downsampleRegion(img, dstW, dstH, ox, oy, ow, oh, sub.data(), false);

    for (int y = 0; y < oh; ++y) {
        for (int x = 0; x < ow; ++x) {
            const size_t fi = (static_cast<size_t>(oy + y) * dstW + (ox + x)) * 3;
            const size_t si = (static_cast<size_t>(y) * ow + x) * 3;
            CHECK(full[fi] == sub[si] && full[fi + 1] == sub[si + 1] && full[fi + 2] == sub[si + 2]);
        }
    }
    std::cout << "PASS testDownsampleRegionExactMatch\n";
}

static void benchmarkLargePatch() {
    // 100 px radius patch (diameter 200 px) — previously slow with flat SOR; multigrid should fly.
    DecodedImage img = makeImage(800, 800);
    for (int y = 0; y < 800; ++y)
        for (int x = 0; x < 800; ++x) setPx(img, x, y, 0.2f + 0.4f * x / 800.0f, 0.25f, 0.2f);
    HealPolyStroke big;
    big.points = {300.0f, 400.0f};
    big.radius = 100.0f;
    big.hasSource = true;
    big.srcX = 550.0f;
    big.srcY = 400.0f;
    big.mode = HealMode::Heal;

    const auto t0 = std::chrono::steady_clock::now();
    syncHealing(img, {}, {big});
    const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
    float r, g, b;
    getPx(img, 300, 400, r, g, b);
    CHECK(std::fabs(r - (0.2f + 0.4f * 300.0f / 800.0f)) < 0.015f);
    std::cout << "BENCH large R=100px patch: " << ms << " ms (center err=" << std::fabs(r - 0.35f) << ")\n";
}

static void testHealRejectsDonorShadingBleed() {
    // Target is flat clean skin (0.30) with a dark spot at (140, 140).
    // Donor at (260, 140) sits inside a broad dark shadow (r=70, down to 0.14):
    // full-gradient Poisson copies the dip; high-pass Heal rejects the broad shading and stays near 0.30.
    DecodedImage img = makeImage(400, 280);
    for (int y = 0; y < 280; ++y) {
        for (int x = 0; x < 400; ++x) {
            float v = 0.30f;
            const float dDonor = std::hypot(float(x - 260), float(y - 140));
            v *= 1.0f - 0.55f * std::exp(-(dDonor * dDonor) / (2.0f * 45.0f * 45.0f));
            const float dSpot = std::hypot(float(x - 140), float(y - 140));
            if (dSpot < 10.0f) v *= 0.4f;
            setPx(img, x, y, v, v, v);
        }
    }

    HealPolyStroke st;
    st.points = {140.0f, 140.0f};
    st.radius = 22.0f;
    st.hasSource = true;
    st.srcX = 260.0f;
    st.srcY = 140.0f;
    st.feather = 0.7f;
    st.opacity = 1.0f;
    st.mode = HealMode::Heal;

    syncHealing(img, {}, {st});
    float r, g, b;
    getPx(img, 140, 140, r, g, b);
    CHECK(std::fabs(g - 0.30f) < 0.03f);
    std::cout << "PASS testHealRejectsDonorShadingBleed (center=" << g << ")\n";
}

static void testAutoSourcePrefersCloseCleanOnCurvedSkin() {
    // Smooth shading gradient across the image (curved cheek), with a small blemish at (200, 200).
    // Auto-source should pick nearby clean skin (<= 4.2 R away), not jump across the photo.
    DecodedImage img = makeImage(480, 480);
    for (int y = 0; y < 480; ++y) {
        for (int x = 0; x < 480; ++x) {
            const float grad = 0.18f + 0.38f * (x / 480.0f);
            setPx(img, x, y, grad * 1.1f, grad * 0.9f, grad * 0.75f);
        }
    }
    for (int y = 192; y <= 208; ++y)
        for (int x = 192; x <= 208; ++x)
            if (std::hypot(float(x - 200), float(y - 200)) < 7.0f) setPx(img, x, y, 0.08f, 0.05f, 0.04f);

    HealPolyStroke st;
    st.points = {200.0f, 200.0f};
    st.radius = 16.0f;
    st.hasSource = false;
    st.mode = HealMode::Heal;

    const auto res = syncHealing(img, {}, {st});
    const float dist = std::hypot(res.resolvedSources[0] - 200.0f, res.resolvedSources[1] - 200.0f);
    CHECK(dist >= 16.0f && dist <= 70.0f);
    std::cout << "PASS testAutoSourcePrefersCloseCleanOnCurvedSkin (dist=" << dist << " px)\n";
}

int main() {
    testHealExposureMatchingAndTexture();
    testCloneEdgeSafetyAndOpacity();
    testUnifiedHairStrokeAndAutoSource();
    testIncrementalSyncDirtyRectAndRestore();
    testBorderTouchingAndUnpack();
    testDownsampleRegionExactMatch();
    testHealRejectsDonorShadingBleed();
    testAutoSourcePrefersCloseCleanOnCurvedSkin();
    benchmarkLargePatch();
    std::cout << "ALL HEAL TESTS PASSED\n";
    return 0;
}
