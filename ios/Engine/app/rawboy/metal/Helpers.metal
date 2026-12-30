// Small hand-written Metal programs next to the generated develop shader (ios/build/generated, from <repo>/shaders).
#include <metal_stdlib>
using namespace metal;

/** A full-target quad in one solid colour; the caller limits it with a scissor rect (the fit view's frame). */
vertex float4 solidVertex(uint vid [[vertex_id]]) {
    const float2 p[4] = {float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)};
    return float4(p[vid], 0, 1);
}

fragment float4 solidFragment(constant float4& color [[buffer(0)]]) {
    return color;
}

// ---- The film frame or date stamp over the preview (ImprintPass): two blended draws, times and plus. ----

struct ImprintOut {
    float4 position [[position]];
    float2 uv;
};

vertex ImprintOut imprintVertex(uint vid [[vertex_id]], constant float4& place [[buffer(0)]]) {
    const float2 uv = float2(vid & 1, vid >> 1);
    ImprintOut o;
    o.position = float4(place.x + uv.x * place.z, place.y - uv.y * place.w, 0, 1);
    o.uv = uv;
    return o;
}

fragment float4 imprintFragment(ImprintOut in [[stage_in]], texture2d<float> overlay [[texture(0)]], sampler s [[sampler(0)]]) {
    return overlay.sample(s, in.uv);
}

// ---- Viewfinder passes (ViewfinderRenderer). Output row 0 = top of the upright image. ----

struct PassOut {
    float4 position [[position]];
    float2 uv;  // y = 0 at the top
};

vertex PassOut passVertex(uint vid [[vertex_id]]) {
    const float2 p[4] = {float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)};
    PassOut o;
    o.position = float4(p[vid], 0, 1);
    o.uv = float2(p[vid].x * 0.5 + 0.5, 0.5 - p[vid].y * 0.5);
    return o;
}

struct Linearize {
    float3x3 color;        // linear sRGB/P3 -> Rec.2020 (columns)
    float scale;           // linearised preview -> raw units (1.0 = sensor clip)
    int rotation;          // clockwise quarter turns from buffer to upright
    float mirror;          // 1: show a mirror image (selfie camera)
    float toneCurve;       // 1: map luminance through kCameraCurve (photo viewfinder), 0: unchanged
    float saturation;      // power of each channel over luminance (1 = unchanged)
    float displayInverse;  // 1: DisplayInverse (Tier 3 SDR video -> scene-linear Rec.2020), 0: off
    float zoom;            // digital zoom: the centre 1/zoom of the frame (>= 1)
    float3 cast;           // Rec.2020 colour of a neutral object in the frames, luminance 1 (1, 1, 1: none)
};

struct LinearizeYuv10 {
    float scale;    // scene-linear -> raw units (2^-0.7 for Apple Log, ~2.323242 for HLG)
    int rotation;   // clockwise quarter turns from buffer to upright
    float mirror;   // 1: show a mirror image (selfie camera)
    int transfer;   // 0: Apple Log (BT.2020), 1: HLG (BT.2020)
    float zoom;     // digital zoom: the centre 1/zoom of the frame (>= 1)
};

struct BlitFit {
    float4 uvRect;  // (u0, v0, uw, uh)
    float2 scale;   // (scaleX, scaleY) in NDC
    float2 _pad;
};

static float2 rotateUv(float2 uv, int turns) {
    if (turns == 1) return float2(uv.y, 1.0 - uv.x);
    if (turns == 2) return float2(1.0 - uv.x, 1.0 - uv.y);
    if (turns == 3) return float2(1.0 - uv.y, uv.x);
    return uv;
}

/**
 * The iPhone's video frame luminance -> the raw's, log2, at frame log2 -8, -7.5, ... 0 (1.0 = the frame's clip),
 * 0.18 kept at 0.18. Medians over ProRAW shots (viewfinder copy at the shutter vs the raw; ViewfinderRenderer.Frame):
 * the video lifts shadows a little and squeezes everything above ~0.3 into its last stop and a half.
 */
constant float kCameraCurve[17] = {-6.679, -6.389, -6.071, -5.692, -5.304, -4.947, -4.566, -4.164, -3.800,
                                   -3.442, -3.016, -2.502, -1.959, -1.409, -0.782, -0.136, 0.556};

static float cameraCurve(float y) {
    float t = clamp((log2(y) + 8.0) * 2.0, 0.0, 16.0);
    int i = min(int(t), 15);
    float l = mix(kCameraCurve[i], kCameraCurve[i + 1], t - float(i));
    // Below the table, the first segment's slope.
    float below = min(log2(y) + 8.0, 0.0) * (kCameraCurve[1] - kCameraCurve[0]) * 2.0;
    return exp2(l + below);
}

/** Inverse of develop.glsl's agxSigmoid (exact bisection, matching display_inverse.cpp). */
static float inverseAgxSigmoid(float y) {
    float lo = 0.0, hi = 1.0;
    for (int i = 0; i < 16; ++i) {
        float mid = 0.5 * (lo + hi);
        float x2 = mid * mid;
        float x4 = x2 * x2;
        float v = 15.5 * x4 * x2 - 40.14 * x4 * mid + 31.96 * x4 - 6.868 * x2 * mid + 0.4298 * x2 + 0.1191 * mid - 0.00232;
        if (v < y) lo = mid; else hi = mid;
    }
    return 0.5 * (lo + hi);
}

/** Display-linear Rec.2020 -> scene-linear Rec.2020 for uDisplaySource = 1 (matches display_inverse.cpp). */
static float3 displayInverseRec2020(float3 rec) {
    const float agxMinEv = -12.47393;
    const float agxRange = 4.026069 - agxMinEv;
    const float baseEv = 0.7;
    float3 r = pow(max(rec, 0.0), float3(1.0 / 2.2));
    return float3(
        exp2(inverseAgxSigmoid(r.r) * agxRange + agxMinEv - baseEv),
        exp2(inverseAgxSigmoid(r.g) * agxRange + agxMinEv - baseEv),
        exp2(inverseAgxSigmoid(r.b) * agxRange + agxMinEv - baseEv)
    );
}

/** Apple Log inverse (Apple Log Profile white paper, 2023; matches film_form.glsl's appleLogEncode). */
static float3 appleLogDecode(float3 p) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
    const float PT = C * (RT - R0) * (RT - R0);
    float3 lo = sqrt(max(p, 0.0) / C) + R0;
    float3 hi = exp2((p - BETA) / G) - B;
    return mix(lo, hi, step(float3(PT), p));
}

/** ITU-R BT.2100 HLG inverse OETF ([0, 1] -> [0, 1], diffuse white E=0.75 -> 0.264963). */
static float3 hlgDecode(float3 e) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    float3 x = clamp(e, 0.0, 1.0);
    float3 lo = (x * x) / 3.0;
    float3 hi = (exp((x - c) / a) + b) / 12.0;
    return mix(lo, hi, step(float3(0.5), x));
}

/**
 * Camera frame (BGRA, sRGB-encoded, in the sensor's own landscape orientation) -> upright scene-linear Rec.2020.
 * Rotated and mirrored here, as on Android: AVFoundation ignored the selfie connection's rotation after a switch.
 */
fragment float4 linearizeFragment(PassOut in [[stage_in]], texture2d<float> camera [[texture(0)]],
                                  sampler s [[sampler(0)]], constant Linearize& p [[buffer(0)]]) {
    float2 zoomed = 0.5 + (in.uv - 0.5) / max(p.zoom, 1.0);
    float2 uv = float2(mix(zoomed.x, 1.0 - zoomed.x, p.mirror), zoomed.y);
    float2 b = rotateUv(uv, p.rotation);
    float3 c = clamp(camera.sample(s, b).rgb, 0.0, 1.0);
    float3 lin = mix(c / 12.92, pow((c + 0.055) / 1.055, float3(2.4)), step(float3(0.04045), c));
    float3 rec = max(p.color * lin, 1e-6);
    if (p.displayInverse > 0.5) {
        return float4(displayInverseRec2020(rec), 1.0);
    }
    float y = dot(rec, float3(0.2627, 0.6780, 0.0593));
    float yOut = p.toneCurve > 0.5 ? cameraCurve(y) : y;
    // The saturation undo is about the frames' neutral, which carries the cast of white set by hand (1 under auto,
    // which leaves this exactly as rec = yOut * pow(rec / y, saturation)). The cast comes with luminance 1.
    rec = yOut * p.cast * pow(rec / (y * p.cast), float3(p.saturation));
    return float4(rec * p.scale, 1.0);
}

/**
 * 10-bit bi-planar YUV video-range frame (x420: plane 0 r16Unorm Y, plane 1 rg16Unorm CbCr, BT.2020 NCL) ->
 * upright scene-linear Rec.2020 half-float in RawBoy raw units (Apple Log or HLG).
 */
fragment float4 linearizeYuv10Fragment(PassOut in [[stage_in]], texture2d<float> luma [[texture(0)]],
                                       texture2d<float> chroma [[texture(1)]], sampler s [[sampler(0)]],
                                       constant LinearizeYuv10& p [[buffer(0)]]) {
    float2 zoomed = 0.5 + (in.uv - 0.5) / max(p.zoom, 1.0);
    float2 uv = float2(mix(zoomed.x, 1.0 - zoomed.x, p.mirror), zoomed.y);
    float2 b = rotateUv(uv, p.rotation);
    const float scale10 = 65535.0 / 64.0;
    float y = (luma.sample(s, b).r * scale10 - 64.0) / 876.0;
    float2 cbcr = chroma.sample(s, b).rg;
    float cb = (cbcr.x * scale10 - 512.0) / 896.0;
    float cr = (cbcr.y * scale10 - 512.0) / 896.0;
    float3 rgb = float3(
        y + 1.4746 * cr,
        y - 0.16455313 * cb - 0.57135313 * cr,
        y + 1.8814 * cb
    );
    float3 lin = p.transfer == 0 ? appleLogDecode(rgb) : hlgDecode(rgb);
    return float4(max(lin, 1e-6) * p.scale, 1.0);
}

/** Aspect-fit or cropped blit of an already-developed frame to the viewfinder drawable. */
vertex PassOut blitFitVertex(uint vid [[vertex_id]], constant BlitFit& p [[buffer(0)]]) {
    const float2 q[4] = {float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1)};
    PassOut o;
    o.position = float4(q[vid] * p.scale, 0, 1);
    float2 uv = float2(q[vid].x * 0.5 + 0.5, 0.5 - q[vid].y * 0.5);
    o.uv = p.uvRect.xy + uv * p.uvRect.zw;
    return o;
}

/** Trilinear copy from the source's mipmaps (the ~512 px linear HDR base — must stay unclamped). */
fragment float4 copyFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]]) {
    return float4(source.sample(s, in.uv).rgb, 1.0);
}

/** Where DOUBLE mode's held first shot sits: its uv under target uv (u, v) is origin + u * alongX + v * alongY. */
struct HeldMap {
    float2 origin;
    float2 alongX;
    float2 alongY;
    /** Non-zero for Screen blend: clamps the source to 0...1 so (1 - src) * dst never goes negative. */
    uint clampToUnit;
};

/**
 * DOUBLE mode's held first shot over pass 1's linear frame (`ViewfinderRenderer.HeldFrame`); the pipeline's blending
 * does Mix (half each), Lighten (max), Screen (`a + (1 - a) * b`), or Darken (min). Outside the held frame (the phone
 * was turned between the shots) the live frame stays.
 */
fragment float4 heldBlendFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                                  sampler s [[sampler(0)]], constant HeldMap& m [[buffer(0)]]) {
    float2 p = m.origin + in.uv.x * m.alongX + in.uv.y * m.alongY;
    if (p.x < 0.0 || p.x > 1.0 || p.y < 0.0 || p.y > 1.0) discard_fragment();
    float3 rgb = max(source.sample(s, p).rgb, 0.0);
    if (m.clampToUnit != 0u) rgb = min(rgb, 1.0);
    return float4(rgb, 1.0);
}

/** Clamped display blit for an already-developed video frame into the viewfinder drawable. */
fragment float4 blitFitFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]]) {
    return float4(clamp(source.sample(s, in.uv).rgb, 0.0, 1.0), 1.0);
}

/**
 * Interleaved gradient noise (Jimenez), [-0.5, 0.5) per target pixel. Fixed in place, so a still scene gives the
 * video encoder nothing new to code frame to frame.
 */
static float ditherNoise(float2 pixel) {
    return fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) - 0.5;
}

/** Source uv of an encode pass: the quarter turns in the low two bits of [turns], bit 2 flips the upright frame left to right. */
static float2 uprightUv(float2 uv, int turns) {
    float2 p = rotateUv(uv, turns & 3);
    if ((turns & 4) != 0) p.x = 1.0 - p.x;
    return p;
}

/**
 * Rotates an upright developed frame clockwise by [turns] quarter turns (video recorded sideways or upside down).
 * Its target is the 8-bit sink buffer, so the half-float frame is dithered by +-0.5 of an 8-bit step before the
 * target rounds it: smooth skies and walls no longer band.
 */
fragment float4 turnFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                             sampler s [[sampler(0)]], constant int& turns [[buffer(0)]]) {
    float3 rgb = source.sample(s, uprightUv(in.uv, turns)).rgb;
    rgb = clamp(rgb + ditherNoise(in.position.xy) * (1.0 / 255.0), 0.0, 1.0);
    return float4(rgb, 1.0);
}

/**
 * Upright developed display-encoded BT.709 RGB -> rotated 10-bit video-range luma (x420 plane 0, r16Unorm).
 * Values are left-aligned in 16 bits (`code10 << 6`, so `* 64 / 65535`).
 */
fragment float4 encodeYuv10LumaFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                                        sampler s [[sampler(0)]], constant int& turns [[buffer(0)]]) {
    float3 rgb = clamp(source.sample(s, uprightUv(in.uv, turns)).rgb, 0.0, 1.0);
    float y = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    float yUnorm = (64.0 + 876.0 * y) * (64.0 / 65535.0);
    return float4(yUnorm, 0.0, 0.0, 1.0);
}

/**
 * Upright developed display-encoded BT.709 RGB -> rotated 10-bit video-range chroma (x420 plane 1, rg16Unorm).
 * Target is half-resolution; linear sampling at each chroma texel centre averages the 2x2 RGB block cleanly.
 */
fragment float4 encodeYuv10ChromaFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                                          sampler s [[sampler(0)]], constant int& turns [[buffer(0)]]) {
    float3 rgb = clamp(source.sample(s, uprightUv(in.uv, turns)).rgb, 0.0, 1.0);
    float cb = dot(rgb, float3(-0.11457211, -0.38542789, 0.5));
    float cr = dot(rgb, float3(0.5, -0.45415291, -0.04584709));
    const float k = 64.0 / 65535.0;
    return float4((512.0 + 896.0 * cb) * k, (512.0 + 896.0 * cr) * k, 0.0, 1.0);
}

/** Same-size copy with the shader's bloomBoost (and the native downsample's); scatterUnit = 2.5 for display sources. */
fragment float4 boostFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                              sampler s [[sampler(0)]], constant float& scatterUnit [[buffer(0)]]) {
    float3 c = max(source.sample(s, in.uv).rgb, 0.0);
    float m = max(c.r, max(c.g, c.b));
    if (scatterUnit > 1.5 && m > scatterUnit) c *= scatterUnit / m;
    float t = clamp((max(c.r, max(c.g, c.b)) / scatterUnit - 0.6) / 0.4, 0.0, 1.25);
    return float4(c * (1.0 + 6.0 * t * t), 1.0);
}

/** The boosted copy's highlights (develop.glsl's bloomKnee) times their light, for haloGatherFragment (HalationPrepass). */
fragment float4 haloKneeFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                                 constant float& exposure [[buffer(0)]]) {
    float3 c = source.read(uint2(in.position.xy)).rgb;
    return float4(c * smoothstep(0.36, 1.44, max(c.r, max(c.g, c.b)) * exposure), 1.0);
}

/**
 * filmOptics' halation sum (film_form.glsl) at each point of a grid of twice the copy's size: keep them in step
 * (HalationPrepass.taps has its weights). grid = 1 / copy size, number of taps; taps = offset from the nearest texel's
 * centre, weight.
 */
fragment float4 haloGatherFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]],
                                   constant float4& grid [[buffer(0)]], constant float4* taps [[buffer(1)]]) {
    float2 st = in.position.xy * 0.5 - 0.5; // in copy texels, centres on whole numbers
    float2 t0 = floor(st + 0.5);
    // A grid point lies a quarter texel from its nearest one, either way: the taps are those for +0.25, mirrored.
    float2 side = sign(st - t0);
    float3 halo = float3(0.0);
    for (int i = 0; i < int(grid.z); ++i) halo += taps[i].z * source.sample(s, (t0 + 0.5 + taps[i].xy * side) * grid.xy).rgb;
    return float4(halo, 1.0);
}

/** 8x box downscale: 4x4 bilinear taps, each the mean of 2x2 source texels. */
fragment float4 boxDownFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]],
                                constant float2& texel [[buffer(0)]]) {
    float3 sum = float3(0.0);
    for (int j = 0; j < 4; ++j) {
        for (int i = 0; i < 4; ++i) {
            sum += source.sample(s, in.uv + float2(float(2 * i - 3), float(2 * j - 3)) * texel).rgb;
        }
    }
    return float4(sum * 0.0625, 1.0);
}

/**
 * BloomTail's kernel and bands (keep the two in step): the target is the source's size x 6 bands high, band k kneed
 * at exposure 2^k; edges clamped by the sampler.
 */
fragment float4 tailScatterFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]],
                                    constant float2& texel [[buffer(0)]]) {
    float band = floor(in.uv.y * 6.0);
    float2 uv = float2(in.uv.x, in.uv.y * 6.0 - band);
    float gain = exp2(band);
    float3 sum = float3(0.0);
    float ws = 0.0;
    for (int j = -6; j <= 6; ++j) {
        for (int i = -6; i <= 6; ++i) {
            float r2 = float(i * i + j * j);
            float rim = 1.0 - r2 / 49.0;
            if (rim <= 0.0) continue;
            float w = pow(1.0 + sqrt(r2) / 0.6, -2.2) * rim * rim;
            float3 c = source.sample(s, uv + float2(float(i), float(j)) * texel).rgb;
            sum += w * smoothstep(0.36, 1.44, max(c.r, max(c.g, c.b)) * gain) * c; // develop.glsl's bloomKnee
            ws += w;
        }
    }
    return float4(sum / ws, 1.0);
}

// ---- Wavelet denoise pre-pass (WaveletDenoise.swift). Hand ports of <repo>/shaders/denoise_*.frag (the source of
// truth, used by Android and the web): keep them in step. Texels are addressed by position; Metal's row 0 is the top
// in every pass, so they agree with each other as GL's bottom-up rows do. ----

struct DenoiseSplit {
    float k;       // ratio chroma offset
    float offset;  // c of sqrt(x + c)
};

fragment float4 denoiseSplitFragment(PassOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                     constant DenoiseSplit& u [[buffer(0)]]) {
    float3 c = sqrt(max(src.read(uint2(in.position.xy)).rgb + u.offset, 0.0));
    float l = (c.r + c.g + c.b) / 3.0;
    return float4(l, (c.r - l) / (l + u.k), (c.b - l) / (l + u.k), 0.0);
}

/** Local tone pre-pass (LocalTone.swift): the input times a smooth per-region gain, looked up in image fractions. */
struct LocalToneU {
    int2 origin;     // the texture's first pixel in full-resolution image pixels
    int2 imageSize;  // the whole image's size in pixels
};

fragment float4 localToneFragment(PassOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                  texture2d<float> gain [[texture(1)]], constant LocalToneU& u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    uint2 p = uint2(in.position.xy);
    float4 c = src.read(p);
    float2 uv = (float2(u.origin) + float2(p) + 0.5) / float2(u.imageSize);
    return float4(c.rgb * gain.sample(s, uv).r, c.a);
}

struct DenoiseLevelOut {
    float4 low [[color(0)]];
    float4 detail [[color(1)]];
};

// denoise_level.frag's 5x5 sum is a product of two rows of weights: here it is taken across and then down, 11 reads in place of 26.
constant float denoiseTaps[5] = {0.0625, 0.25, 0.375, 0.25, 0.0625};

fragment float4 denoiseAcrossFragment(PassOut in [[stage_in]], texture2d<float> low [[texture(0)]],
                                      constant int& stride [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int hi = int(low.get_width()) - 1;
    float4 s = 0.0;
    for (int i = 0; i < 5; ++i) s += denoiseTaps[i] * low.read(uint2(clamp(p.x + (i - 2) * stride, 0, hi), p.y));
    return s;
}

fragment DenoiseLevelOut denoiseLevelFragment(PassOut in [[stage_in]], texture2d<float> low [[texture(0)]],
                                              texture2d<float> across [[texture(1)]], constant int& stride [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int hi = int(low.get_height()) - 1;
    float4 s = 0.0;
    for (int j = 0; j < 5; ++j) s += denoiseTaps[j] * across.read(uint2(p.x, clamp(p.y + (j - 2) * stride, 0, hi)));
    DenoiseLevelOut o;
    o.low = s;
    o.detail = float4(low.read(uint2(p)).xyz - s.xyz, s.x);
    return o;
}

struct DenoiseShrink {
    float lumaThreshold;
    float chromaThreshold;  // sqrt units, divided by L + k here; 0 = keep
    float k;
    float offset;
    float keep;
    float keepC;
    int stride;
    int first;
};

/** What is left of a band at one pixel: [d] the band and, in w, the luma around it; [el], [ec] its energy there. */
static float3 denoiseShrunk(float4 d, float el, float ec, constant DenoiseShrink& u) {
    float x = max(d.w * d.w - u.offset, 0.0);
    float slope = sqrt((x + 0.25 * u.offset) / (x + u.offset));
    float tl = u.lumaThreshold * slope;
    float tc = u.chromaThreshold * slope / (max(d.w, 0.0) + u.k);
    float fl = max(1.0 - tl * tl / max(el, 1e-20), 0.0);
    float fc = max(1.0 - tc * tc / max(ec, 1e-20), 0.0);
    fc = max(fc, fl);
    return float3(d.x * mix(fl, 1.0, u.keep), d.yz * mix(fc, 1.0, u.keepC));
}

fragment float4 denoiseShrinkFragment(PassOut in [[stage_in]], texture2d<float> detail [[texture(0)]],
                                      texture2d<float> acc [[texture(1)]], constant DenoiseShrink& u [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int2 hi = int2(detail.get_width(), detail.get_height()) - 1;
    float4 d = detail.read(uint2(p));
    float el = 0.0, ec = 0.0, w = 0.0;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            float4 n = detail.read(uint2(clamp(p + int2(i, j) * u.stride, int2(0), hi)));
            float wt = (i == 0 && j == 0) ? 2.0 : 1.0;
            el += wt * n.x * n.x;
            ec += wt * dot(n.yz, n.yz);
            w += wt;
        }
    }
    float4 a = u.first == 1 ? float4(0.0) : acc.read(uint2(p));
    return a + float4(denoiseShrunk(d, el / w, ec / w, u), 0.0);
}

static float4 denoiseMerged(float3 v, float k, float offset) {
    float m = max(v.x, 0.0) + k;
    float3 c = max(float3(v.x + v.y * m, v.x - (v.y + v.z) * m, v.x + v.z * m), 0.0);
    return float4(max(c * c - offset, 0.0), 1.0);
}

fragment float4 denoiseMergeFragment(PassOut in [[stage_in]], texture2d<float> low [[texture(0)]],
                                     texture2d<float> acc [[texture(1)]], constant DenoiseSplit& u [[buffer(0)]]) {
    uint2 p = uint2(in.position.xy);
    return denoiseMerged(low.read(p).xyz + acc.read(p).xyz, u.k, u.offset);
}

// While the strength is dragged the bands and their energy are kept (WaveletDenoise.encodeLive), and only what depends on it is
// worked out again: the shrink of all the bands and the merge, in one pass.

/** The square roots of denoiseShrinkFragment's two energies: squares of a quiet band are too small for a half float. */
fragment float4 denoiseEnergyFragment(PassOut in [[stage_in]], texture2d<float> detail [[texture(0)]], constant int& stride [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int2 hi = int2(detail.get_width(), detail.get_height()) - 1;
    float2 e = 0.0;
    for (int j = -1; j <= 1; ++j) {
        for (int i = -1; i <= 1; ++i) {
            float3 n = detail.read(uint2(clamp(p + int2(i, j) * stride, int2(0), hi))).xyz;
            e += ((i == 0 && j == 0) ? 2.0 : 1.0) * float2(n.x * n.x, dot(n.yz, n.yz));
        }
    }
    return float4(sqrt(e / 10.0), 0.0, 1.0);
}

fragment float4 denoiseLiveFragment(PassOut in [[stage_in]], texture2d<float> low [[texture(0)]],
                                    array<texture2d<float>, 5> detail [[texture(1)]], array<texture2d<float>, 5> energy [[texture(6)]],
                                    constant DenoiseShrink* u [[buffer(0)]], constant int& count [[buffer(1)]]) {
    uint2 p = uint2(in.position.xy);
    float3 v = low.read(p).xyz;
    for (int i = 0; i < count; ++i) {
        float2 e = energy[i].read(p).rg;
        v += denoiseShrunk(detail[i].read(p), e.x * e.x, e.y * e.y, u[i]);
    }
    return denoiseMerged(v, u[0].k, u[0].offset);
}

// ---- Lens blur, pass 2 of 2 (BokehTexture; shaders/bokeh_gather.frag): a round disc gather over the small
// premultiplied copy bokehPrepFragment wrote (rgb * fade, radius in texels). Every texel inside the radius is read,
// so small bright lights become clean discs. A sample spreads only as far as the smaller of its own radius and this
// texel's: the masks stand in for depth with the sharp subject in front, so sharp texels never smear and the blurred
// background never covers them. Output premultiplied (rgb * v, v), v = 0 where no blurred sample reaches.
fragment float4 bokehGatherFragment(PassOut in [[stage_in]], texture2d<float> src [[texture(0)]],
                                    constant int& maxRadius [[buffer(0)]]) {
    int2 p = int2(in.position.xy);
    int2 size = int2(src.get_width(), src.get_height());
    float rp = src.read(uint2(p)).a;
    int reach = min(int(ceil(rp)) + 1, maxRadius + 1);
    float4 acc = float4(0.0);
    for (int dy = -reach; dy <= reach; ++dy) {
        for (int dx = -reach; dx <= reach; ++dx) {
            int2 q = p + int2(dx, dy);
            if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) continue;
            float4 s = src.read(uint2(q));
            float r = min(s.a, rp);
            // Coverage of this texel by the sample's disc, with a one-texel soft edge.
            float cover = clamp(r - length(float2(dx, dy)) + 0.5, 0.0, 1.0);
            if (cover <= 0.0) continue;
            // Each disc spreads its light over its area; s.rgb is already weighted by the fade-in (bokehFade).
            float w = cover / max(r * r, 0.25);
            acc += float4(s.rgb, clamp(s.a / 1.5, 0.0, 1.0)) * w;
        }
    }
    float v = acc.a > 1e-6 ? 1.0 : 0.0;
    return float4(v * acc.rgb / max(acc.a, 1e-6), v);
}

// Halation as its own effect (FilmHalo.swift): the light of its copy above the knee, blurred with three Gaussians at once, first
// across and then down, where they are added up.

struct FilmHaloKernel {
    float4 setup;     // taps to each side, exposure, output texel x, output texel y
    float4 shares;    // of the three Gaussians, in all 1
    float4 mode;      // x: post-exposure soft cap (>0 = Extreme mode), y: live clip unit (>0 = boost unboosted live source), z: knee lo, w: knee hi
    float4 taps[32];  // each Gaussian's weight at this distance
};

struct FilmHaloOut {
    float4 a [[color(0)]];
    float4 b [[color(1)]];
    float4 c [[color(2)]];
};

fragment FilmHaloOut filmHaloAcrossFragment(PassOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                                            constant FilmHaloKernel& u [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    int2 at = int2(in.position.xy);
    int reach = int(u.setup.x);
    float exposure = u.setup.y;
    float2 texel = u.setup.zw;
    float cap = u.mode.x;
    float liveClip = u.mode.y;
    float kneeLo = u.mode.z;
    float kneeHi = u.mode.w;
    float3 a = 0.0, b = 0.0, c = 0.0;
    for (int i = -reach; i <= reach; ++i) {
        float2 uv = (float2(float(at.x + i), float(at.y)) + 0.5) * texel;
        float3 sample = max(source.sample(s, uv).rgb, 0.0);
        if (liveClip > 0.0) {
            // Viewfinder source (`small`) is unboosted: apply the same per-channel highlight lift as FilmHalo.source.
            float extra = max(10.4 / liveClip, 2.0) - 1.0;
            float3 t = clamp((sample / liveClip - 0.6) / 0.4, 0.0, 1.25) / 1.25;
            sample += sample * t * t * extra;
        }
        float e = max(sample.r, max(sample.g, sample.b)) * exposure;
        sample *= smoothstep(kneeLo, kneeHi, e);
        if (cap > 0.0) {
            // Extreme halation: soft-compress post-exposure emission so night (+2 EV) and daylight (0 EV),
            // and viewfinder vs saved RAW, produce the same controlled glow without blowing out.
            sample *= cap / (cap + e);
        }
        float4 w = u.taps[abs(i)];
        a += w.x * sample;
        b += w.y * sample;
        c += w.z * sample;
    }
    return { float4(a, 1.0), float4(b, 1.0), float4(c, 1.0) };
}

fragment float4 filmHaloDownFragment(PassOut in [[stage_in]], texture2d<float> a [[texture(0)]], texture2d<float> b [[texture(1)]],
                                     texture2d<float> c [[texture(2)]], constant FilmHaloKernel& u [[buffer(0)]]) {
    int2 at = int2(in.position.xy);
    int last = int(a.get_height()) - 1, reach = int(u.setup.x);
    float3 sum = 0.0;
    for (int i = -reach; i <= reach; ++i) {
        uint2 p = uint2(at.x, clamp(at.y + i, 0, last));
        float4 w = u.taps[abs(i)] * u.shares;
        sum += w.x * a.read(p).rgb + w.y * b.read(p).rgb + w.z * c.read(p).rgb;
    }
    return float4(max(sum, 0.0), 1.0);
}
