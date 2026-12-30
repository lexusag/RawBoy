#include <metal_stdlib>
using namespace metal;

// A Bayer frame of a video from the sensor's samples to scene-linear Rec.2020 (MosaicDevelop.swift). Black, white balance, clipped
// highlights, lens shading and the matrix as decoder_libraw.cpp has them; the demosaic is a plain edge-directed one (the green along
// the smoother of the two directions, then the colour differences), which holds up here because the picture is made smaller after it.

struct MosaicUniforms {
    int2 size;        // visible area
    int2 origin;      // its first sample
    int stride;
    int4 colour;      // of the 2x2 pattern: 0 R, 1 G, 2 B
    float4 black;     // by colour
    float4 gain;
    float4 clip;      // the white level
    float4 blown;     // where the sensor clips, often lower
    float4 red;       // rows of the matrix to Rec.2020
    float4 green;
    float4 blue;
    float keepBelow;
    float nearBlack;
    float noiseScale;
    float noiseOffset;
    float4 grid;      // shading: spacing h, v, origin h, v
    int2 points;
};

static int mosaicColour(int2 p, constant MosaicUniforms& u) { return u.colour[(p.y & 1) * 2 + (p.x & 1)]; }

/** Mirrored at the edges, which keeps the colour. */
static int2 mosaicInside(int2 p, int2 size) {
    p = select(p, -p, p < 0);
    return select(p, 2 * (size - 1) - p, p >= size);
}

/** Noise of a balanced sample of colour [c] where the light is [x]: its gain has grown the noise with it. */
static float mosaicNoise(float x, int c, constant MosaicUniforms& u) {
    return u.clip[c] * sqrt(max(u.noiseScale * max(x, 0.0) / u.clip[c] + u.noiseOffset, 1e-9));
}

static float mosaicSample(device const ushort* raw, int2 p, constant MosaicUniforms& u) {
    p = mosaicInside(p, u.size);
    int c = mosaicColour(p, u);
    int2 at = p + u.origin;
    return (float(raw[at.y * u.stride + at.x]) - u.black[c]) * u.gain[c];
}

/** Samples in camera colour, white balanced; a photosite far above all of its colour around it, with dark neighbours, is a hot one. */
kernel void mosaicBalance(device const ushort* raw [[buffer(0)]], constant MosaicUniforms& u [[buffer(1)]],
                          texture2d<float, access::write> out [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    float v = mosaicSample(raw, p, u);
    int c = mosaicColour(p, u);
    float n[8];
    n[0] = mosaicSample(raw, p + int2(0, -2), u);
    n[1] = mosaicSample(raw, p + int2(-2, 0), u);
    n[2] = mosaicSample(raw, p + int2(2, 0), u);
    n[3] = mosaicSample(raw, p + int2(0, 2), u);
    // Nearly every photosite is settled by these four: a hot one is above all of its colour but one at most.
    float top = max(n[0], n[1]), low = min(n[0], n[1]), top2 = max(n[2], n[3]), low2 = min(n[2], n[3]);
    float second4 = max(min(top, top2), top > top2 ? low : low2);
    if (v - second4 > 5.0 * mosaicNoise(0.0, c, u)) {
        n[4] = mosaicSample(raw, p + int2(-2, -2), u);
        n[5] = mosaicSample(raw, p + int2(2, -2), u);
        n[6] = mosaicSample(raw, p + int2(-2, 2), u);
        n[7] = mosaicSample(raw, p + int2(2, 2), u);
        float first = -1e9, second = -1e9, sum = 0.0;
        for (int i = 0; i < 8; ++i) {
            float s = n[i];
            sum += s;
            if (s > first) { second = first; first = s; } else if (s > second) { second = s; }
        }
        float rest = (sum - first) / 7.0;
        float sigma = mosaicNoise(rest, c, u);
        if (v - second > 5.0 * sigma && v < 0.9 * u.clip[c]) {
            constexpr int2 around[8] = {int2(-1, -1), int2(0, -1), int2(1, -1), int2(-1, 0), int2(1, 0), int2(-1, 1), int2(0, 1), int2(1, 1)};
            float limit = rest + 0.25 * (v - rest) + 2.0 * sigma;
            int raised = 0;
            for (int i = 0; i < 8; ++i) raised += mosaicSample(raw, p + around[i], u) > limit ? 1 : 0;
            if (raised <= 1) v = rest;
        }
    }
    out.write(float4(v), gid);
}

/** r: the green of every pixel, g: what the photosite's own colour differs from it by. */
kernel void mosaicGreen(texture2d<float> cfa [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                        constant MosaicUniforms& u [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    #define AT(x, y) cfa.read(uint2(mosaicInside(p + int2(x, y), u.size))).r
    float v = AT(0, 0);
    if (mosaicColour(p, u) == 1) {
        out.write(float4(v, 0.0, 0.0, 0.0), gid);
        return;
    }
    float l = AT(-1, 0), r = AT(1, 0), t = AT(0, -1), b = AT(0, 1);
    float ch = 2.0 * v - AT(-2, 0) - AT(2, 0), cv = 2.0 * v - AT(0, -2) - AT(0, 2);
    #undef AT
    float gh = abs(l - r) + abs(ch), gv = abs(t - b) + abs(cv);
    float mean = (l + r + t + b) * 0.25;
    float own = mosaicNoise(mean, mosaicColour(p, u), u), near = mosaicNoise(mean, 1, u);
    // The curve of the other colour helps where there is one; in flat noise it would only bring its own.
    float flat = 24.0 * own * own;
    float h = (l + r) * 0.5 + 0.25 * ch * (ch * ch / (ch * ch + flat)), w = (t + b) * 0.5 + 0.25 * cv * (cv * cv / (cv * cv + flat));
    // Along the smoother direction, evenly where noise is all there is.
    float even = 1e-9 + 4e-4 * v * v + 24.0 * own * own + 8.0 * near * near;
    float wh = 1.0 / (gh * gh + even), wv = 1.0 / (gv * gv + even);
    float g = (h * wh + w * wv) / (wh + wv);
    // Overshoot at an edge stays between the greens around it.
    float lo = min(min(l, r), min(t, b)), hi = max(max(l, r), max(t, b)), slack = 0.5 * (hi - lo);
    g = clamp(g, lo - slack, hi + slack);
    out.write(float4(g, v - g, 0.0, 0.0), gid);
}

/** decoder_libraw's blendClipped (color_math.h): blown highlights go to neutral, coloured light keeps its colour. */
static float3 mosaicBlend(float3 c, float3 clip) {
    float most = max(c.r / clip.r, max(c.g / clip.g, c.b / clip.b));
    float lowest = min(clip.r, min(clip.g, clip.b));
    float t = clamp((most - 0.9) / 0.1, 0.0, 1.0) * clamp((min(c.r, min(c.g, c.b)) / lowest - 0.5) / 0.3, 0.0, 1.0);
    t = t * t * (3.0 - 2.0 * t);
    if (!(t > 0.0)) return c;
    float3 k = min(c, lowest);
    float a0 = 1.7320508 * (c.r - c.g), b0 = 2.0 * c.b - c.r - c.g;
    float a1 = 1.7320508 * (k.r - k.g), b1 = 2.0 * k.b - k.r - k.g;
    float s0 = a0 * a0 + b0 * b0;
    float ratio = s0 > 0.0 ? sqrt((a1 * a1 + b1 * b1) / s0) : 1.0;
    float l = (c.r + c.g + c.b) / 3.0, a = a0 * ratio / 3.0, b = b0 * ratio / 3.0;
    return mix(c, float3(l + 0.8660254 * a - 0.5 * b, l - 0.8660254 * a - 0.5 * b, l + b), t);
}

/** Balanced camera colour at [at] (fractions of the visible area) to Rec.2020. */
static float4 mosaicColourOf(float3 c, float2 at, texture2d<float> shading, constant MosaicUniforms& u) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    c = mosaicBlend(c, u.blown.rgb);
    if (u.points.x * u.points.y > 1) {
        c *= shading.sample(s, ((at - u.grid.zw) / u.grid.xy + 0.5) / float2(u.points)).rgb;
    }
    float3 v = float3(dot(u.red.rgb, c), dot(u.green.rgb, c), dot(u.blue.rgb, c));
    bool dark = max(c.r, max(c.g, c.b)) < u.nearBlack;
    return float4(max(v, dark ? u.keepBelow : 0.0), 1.0);
}

/** The two other colours of a pixel: the green, and the differences of the photosites next to it. */
kernel void mosaicColours(texture2d<float> green [[texture(1)]], texture2d<float> shading [[texture(2)]],
                          texture2d<float, access::write> out [[texture(3)]], constant MosaicUniforms& u [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    int2 p = int2(gid);
    float2 own = green.read(gid).rg;
    #define DIFF(x, y) green.read(uint2(mosaicInside(p + int2(x, y), u.size))).g
    float red, blue;
    int c = mosaicColour(p, u);
    if (c == 1) {
        float across = 0.5 * (DIFF(-1, 0) + DIFF(1, 0)), along = 0.5 * (DIFF(0, -1) + DIFF(0, 1));
        bool redRow = mosaicColour(p + int2(1, 0), u) == 0;
        red = redRow ? across : along;
        blue = redRow ? along : across;
    } else {
        float other = 0.25 * (DIFF(-1, -1) + DIFF(1, -1) + DIFF(-1, 1) + DIFF(1, 1));
        red = c == 0 ? own.g : other;
        blue = c == 0 ? other : own.g;
    }
    #undef DIFF
    out.write(mosaicColourOf(float3(own.r + red, own.r, own.r + blue), (float2(p) + 0.5) / float2(u.size), shading, u), gid);
}

static float mosaicLuma(float3 c) { return dot(c, float3(0.2627, 0.6780, 0.0593)); }

/** Of every 16 px block: its light, and the sums of neighbours' differences. For the noise of the shadows (rb_shadow_desaturate). */
kernel void mosaicBlocks(texture2d<float> src [[texture(0)]], device float4* out [[buffer(0)]], constant int& across [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    float sum = 0.0, s1 = 0.0, s2 = 0.0;
    for (uint y = 0; y < 16; y += 2) {
        for (uint x = 0; x < 16; x += 2) {
            uint2 p = gid * 16 + uint2(x, y);
            float l = mosaicLuma(src.read(p).rgb), d = l - mosaicLuma(src.read(p + uint2(1, 0)).rgb);
            sum += l;
            s1 += d;
            s2 += d * d;
        }
    }
    out[int(gid.y) * across + int(gid.x)] = float4(sum, s1, s2, 64.0);
}

struct MosaicTurn {
    int orientation;  // TIFF: how the picture is turned upright
};

/**
 * rb_shadow_desaturate: under range.x of light colour is only noise, from range.y it is all kept. On the photo's own pixels, before
 * they are averaged: what the noise takes below black is cut off here, which decides how bright the deepest shadows come out.
 */
kernel void mosaicGrey(texture2d<float, access::read_write> picture [[texture(0)]], constant float2& range [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    float3 c = picture.read(gid).rgb;
    float l = mosaicLuma(c);
    if (!(l < range.y)) return;
    float t = clamp((l - range.x) / (range.y - range.x), 0.0, 1.0);
    picture.write(float4(max(l, 0.0) + (c - l) * (t * t * (3.0 - 2.0 * t)), 1.0), gid);
}

struct MosaicPass {
    float4 position [[position]];
    float2 uv;  // y = 0 at the top
};

/** Upright, and at the size of the target (from the source's down to a third of it). */
fragment float4 mosaicTurnFragment(MosaicPass in [[stage_in]], texture2d<float> src [[texture(0)]], constant MosaicTurn& u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 du = float2(dfdx(in.uv.x), dfdy(in.uv.y)) * 0.25;
    float3 sum = 0.0;
    for (int j = -1; j <= 1; j += 2) {
        for (int i = -1; i <= 1; i += 2) {
            float2 t = in.uv + float2(i, j) * du;
            float2 at = t;
            switch (u.orientation) {
                case 2: at = float2(1.0 - t.x, t.y); break;
                case 3: at = 1.0 - t; break;
                case 4: at = float2(t.x, 1.0 - t.y); break;
                case 5: at = t.yx; break;
                case 6: at = float2(t.y, 1.0 - t.x); break;
                case 7: at = 1.0 - t.yx; break;
                case 8: at = float2(1.0 - t.y, t.x); break;
                default: break;
            }
            sum += src.sample(s, at).rgb;
        }
    }
    return float4(sum * 0.25, 1.0);
}

struct MosaicCopy {
    int2 size;
    int boost;  // 1: as rawboy::downsample's boosted copies, for bloom and halation
    float unit;  // the light that counts as clipped: 1, or kDisplayScatterWhite for a finished photo, whose white is far above it
};

/** Area averages, as rawboy::downsample's; of a large picture four pixels are read at once, by the sampler. */
kernel void mosaicCopy(texture2d<float> src [[texture(0)]], device packed_half3* out [[buffer(0)]], constant MosaicCopy& u [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int2 whole = int2(src.get_width(), src.get_height()), p = int2(gid);
    int2 from = p * whole / u.size, to = max(from + 1, (p + 1) * whole / u.size);
    int2 n = to - from;
    int step = min(n.x, n.y) >= 4 ? 2 : 1;
    int2 taps = (n + step - 1) / step;
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 across = float2(n) / float2(taps);
    float3 sum = 0.0;
    for (int y = 0; y < taps.y; ++y) {
        for (int x = 0; x < taps.x; ++x) {
            float2 at = float2(from) + (float2(x, y) + 0.5) * across;
            float3 c = src.sample(s, at / float2(whole), level(0)).rgb;
            if (u.boost != 0) {
                float m = max(c.r, max(c.g, c.b));
                if (u.unit > 1.0 && m > u.unit) {
                    c *= u.unit / m;
                    m = u.unit;
                }
                m /= u.unit;
                if (m > 0.6) {
                    float t = min((m - 0.6) / 0.4, 1.25);
                    c *= 1.0 + 6.0 * t * t;
                }
            }
            sum += c;
        }
    }
    out[gid.y * uint(u.size.x) + gid.x] = packed_half3(half3(sum / float(taps.x * taps.y)));
}

/** A finished photo's sRGB pixels (BGRA) back to the scene's light, as display_inverse.cpp's toScene: [curve] is PictureFrame.toScene. */
kernel void mosaicDisplay(device const uchar4* in [[buffer(0)]], constant int2& size [[buffer(1)]], constant float* curve [[buffer(2)]],
                          constant int& points [[buffer(3)]], texture2d<float, access::write> out [[texture(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    float3 v = float3(in[gid.y * uint(size.x) + gid.x].zyx) / 255.0;
    float3 light = select(pow((v + 0.055) / 1.055, 2.4), v / 12.92, v <= 0.04045);
    float3 wide = float3(dot(light, float3(0.6274039, 0.3292830, 0.0433131)), dot(light, float3(0.0690973, 0.9195404, 0.0113623)),
                         dot(light, float3(0.0163914, 0.0880133, 0.8955953)));
    float3 at = clamp(pow(max(wide, 0.0), 1.0 / 2.2), 0.0, 1.0) * float(points - 1);
    int3 i = min(int3(at), points - 2);
    float3 a = float3(curve[i.x], curve[i.y], curve[i.z]), b = float3(curve[i.x + 1], curve[i.y + 1], curve[i.z + 1]);
    out.write(float4(exp2(mix(a, b, at - float3(i))), 1.0), gid);
}
