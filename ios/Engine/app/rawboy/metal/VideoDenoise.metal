#include <metal_stdlib>
using namespace metal;

// VideoDenoise.swift's passes. The method is WaveletDenoise's and the develop shader's (shaders/develop.glsl, denoise());
// only the size each part of it runs at differs.

struct VideoPass {
    float4 position [[position]];
    float2 uv;  // y = 0 at the top
};

struct VideoColor {
    float sigma;
    float wide;   // 0..1: the coarse colour stage
    float scale;  // texels of the picture before it was halved, per full-resolution pixel
};

struct VideoMerge {
    float threshold;
    float keep;
    float k;
    float offset;  // c of sqrt(x + c)
};

constexpr sampler videoLinear(filter::linear, address::clamp_to_edge);

/** 2x2 means: the middle of four pixels, read once. */
fragment float4 videoHalfFragment(VideoPass in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    float2 at = floor(in.position.xy) * 2.0 + 1.0;
    return float4(src.sample(videoLinear, at / float2(src.get_width(), src.get_height())).rgb, 1.0);
}

static uint videoHash(uint2 p) {
    uint v = p.x * 1664525u + p.y * 1013904223u + 374761393u;
    v = (v ^ (v >> 15u)) * 2246822519u;
    v = (v ^ (v >> 13u)) * 3266489917u;
    return v ^ (v >> 16u);
}

constant int kVideoTaps = 16;

constant float kVideoRatio = 0.02;

/** One stage of develop.glsl's colour denoise on a half-size picture: a spiral of taps within [radius] full-resolution
 * pixels, turned by [turn] at each pixel, where that has 7x7 of them: the picture is half of clean already. */
static float3 videoColorStage(texture2d<float> src, float2 uv, float2 texel, float turn, float3 from, float cl,
                              float radius, float spatial, float sigma, float scale) {
    float invLuma = 1.0 / (16.0 * sigma * sigma), invChroma = 1.0 / (18.0 * sigma * sigma);
    float3 sum = from * 1e-6;
    float weight = 1e-6;
    float2 dir = float2(cos(turn), sin(turn));
    // The golden angle from tap to tap.
    const float2x2 step = float2x2(float2(-0.7373688, 0.6754903), float2(-0.6754903, -0.7373688));
    for (int i = 0; i < kVideoTaps; ++i) {
        float2 o = dir * (radius * sqrt((float(i) + 0.75) / float(kVideoTaps)));
        dir = step * dir;
        float3 s = sqrt(max(src.sample(videoLinear, uv + o * (0.5 * scale) * texel).rgb, 0.0));
        float l = (s.r + s.g + s.b) / 3.0;
        float3 sc = (s - l) * ((cl + kVideoRatio) / (l + kVideoRatio));
        float3 d = sc - from;
        float dl = l - cl;
        float w = exp(-dot(o, o) * spatial - dl * dl * invLuma - dot(d, d) * invChroma);
        sum += sc * w;
        weight += w;
    }
    return sum / weight;
}

fragment float4 videoColorFragment(VideoPass in [[stage_in]], texture2d<float> src [[texture(0)]], constant VideoColor& u [[buffer(0)]]) {
    uint2 pixel = uint2(in.position.xy);
    float2 texel = 1.0 / float2(src.get_width(), src.get_height());
    float2 uv = in.position.xy * texel;
    float3 c = sqrt(max(src.read(pixel).rgb, 0.0));
    float l = (c.r + c.g + c.b) / 3.0;
    float sigma = max(u.sigma, 1e-5);
    float turn = float(videoHash(pixel) >> 8u) * (6.2831853 / 16777216.0);
    // Colours are weighed by how near they are to the 3x3 mean, not to this pixel's own: one that the noise threw far off
    // has nothing like itself around and would stay as a coloured speck.
    float3 around = 0.0;
    for (int j = -1; j <= 1; j += 2) {
        for (int i = -1; i <= 1; i += 2) around += sqrt(max(src.sample(videoLinear, uv + float2(i, j) * 0.75 * texel).rgb, 0.0));
    }
    around *= 0.25;
    float al = (around.r + around.g + around.b) / 3.0;
    float3 mean = (around - al) * ((l + kVideoRatio) / (al + kVideoRatio));
    float3 color = videoColorStage(src, uv, texel, turn, mean, l, 9.0, 1.0 / 72.0, sigma, u.scale);
    if (u.wide > 0.0) {
        float3 d = videoColorStage(src, uv, texel, turn + 1.3, color, l, 18.0, 1.0 / 288.0, sigma, u.scale) - color;
        float g = dot(d, d) / (2.0 * 0.35 * 0.35 * sigma * sigma);
        color += d * (u.wide * exp(-g * g));
    }
    float3 s = max(l + color, 0.0);
    return float4(s * s, 1.0);
}

static float videoLuma(float3 c, float offset) {
    float3 s = sqrt(max(c + offset, 0.0));
    return (s.r + s.g + s.b) / 3.0;
}

/** What the half-size picture lacks of the brightness. */
fragment float4 videoDetailFragment(VideoPass in [[stage_in]], texture2d<float> src [[texture(0)]], texture2d<float> small [[texture(1)]],
                                    constant VideoMerge& u [[buffer(0)]]) {
    float2 uv = in.position.xy / (2.0 * float2(small.get_width(), small.get_height()));
    return float4(videoLuma(src.read(uint2(in.position.xy)).rgb, u.offset) - videoLuma(small.sample(videoLinear, uv).rgb, u.offset), 0.0, 0.0, 1.0);
}

/** The clean half-size picture, with the fine detail that stands out of the noise and some of what doesn't. */
fragment float4 videoMergeFragment(VideoPass in [[stage_in]], texture2d<float> detail [[texture(0)]], texture2d<float> low [[texture(1)]],
                                   constant VideoMerge& u [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int2 hi = int2(detail.get_width(), detail.get_height()) - 1;
    float energy = 0.0;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            float d = detail.read(uint2(clamp(p + int2(i, j), int2(0), hi))).r;
            energy += ((i == 0 && j == 0) ? 2.0 : 1.0) * d * d;
        }
    }
    energy /= 10.0;
    float3 s = sqrt(max(low.sample(videoLinear, in.position.xy / (2.0 * float2(low.get_width(), low.get_height()))).rgb + u.offset, 0.0));
    float l = (s.r + s.g + s.b) / 3.0;
    float x = max(l * l - u.offset, 0.0);
    float t = u.threshold * sqrt((x + 0.25 * u.offset) / max(x + u.offset, 1e-9));
    float kept = max(1.0 - t * t / max(energy, 1e-12), 0.0);
    float v = max(l + detail.read(uint2(p)).r * mix(kept, 1.0, u.keep), 0.0);
    float3 c = max(v + (s - l) * ((v + u.k) / (l + u.k)), 0.0);
    return float4(max(c * c - u.offset, 0.0), 1.0);
}
