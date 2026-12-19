// Metal compute kernels for live 30 fps video Long Exposure accumulation (Wave 6 / T5.2).
// Accumulates linear Rec.2020 frames into running mean (rgba32Float), max (rgba16Float), and positive luma
// motion-excess (r16Float) textures, composes Smooth / Trails / Hybrid previews, and packs 16-bit Linear RGB.
#include <metal_stdlib>
using namespace metal;

constant float3 kLeRec2020Luma = float3(0.2627, 0.6780, 0.0593);

struct LeAccumParams {
    uint frameIndex;  // 1-based frame counter (1 initializes buffers)
};

struct LeComposeParams {
    uint look;   // 0 = smooth (mean), 1 = trails (max), 2 = hybrid (motion-masked mean/max)
    float gain;  // linear scale (1.0 for preview, 1.0 / headroom for 16-bit packing)
};

struct LeAppleLogParams {
    float scale;  // scene-linear -> raw units (2^-0.7 for Apple Log)
};

static inline float3 leSanitize(float3 c) {
    return select(max(c, float3(0.0)), float3(0.0), isnan(c) | isinf(c));
}

static inline float3 leAppleLogDecode(float3 p) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
    const float PT = C * (RT - R0) * (RT - R0);
    float3 lo = sqrt(max(p, 0.0) / C) + R0;
    float3 hi = exp2((p - BETA) / G) - B;
    return mix(lo, hi, step(float3(PT), p));
}

static inline float3 leComposePixel(float3 meanVal, float3 maxVal, float diffVal, uint look) {
    if (look == 1) {
        return maxVal;
    }
    if (look == 2) {
        float yMean = dot(meanVal, kLeRec2020Luma);
        float rel = diffVal / max(yMean + 0.02, 0.02);
        // Require both relative excess over the mean and a small absolute floor so dark shadow noise stays on mean.
        float m = smoothstep(0.25, 1.20, rel) * smoothstep(0.015, 0.06, diffVal);
        return mix(meanVal, maxVal, m);
    }
    return meanVal;
}

/** Standalone Apple Log RGB -> linear Rec.2020 decode kernel (used by offline/unit tests). */
kernel void leAppleLogDecodeKernel(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    constant LeAppleLogParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    float3 encoded = src.read(gid).rgb;
    float3 lin = max(leAppleLogDecode(encoded), float3(0.0)) * p.scale;
    dst.write(float4(lin, 1.0), gid);
}

/** Tier-2 in-place accumulation (single set of mean/max/diff textures, ~54 MB at 1080p). */
kernel void leAccumulateInPlace(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::read_write> meanTex [[texture(1)]],
    texture2d<float, access::read_write> maxTex [[texture(2)]],
    texture2d<float, access::read_write> diffTex [[texture(3)]],
    constant LeAccumParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= meanTex.get_width() || gid.y >= meanTex.get_height()) return;
    float3 x = leSanitize(input.read(gid).rgb);
    if (p.frameIndex <= 1) {
        meanTex.write(float4(x, 1.0), gid);
        maxTex.write(float4(x, 1.0), gid);
        diffTex.write(float4(0.0), gid);
        return;
    }
    float3 prevMean = meanTex.read(gid).rgb;
    float3 prevMax = maxTex.read(gid).rgb;
    float prevDiff = diffTex.read(gid).r;

    float invN = 1.0 / float(p.frameIndex);
    float3 nextMean = prevMean + (x - prevMean) * invN;
    float3 nextMax = max(prevMax, x);
    float y = dot(x, kLeRec2020Luma);
    float yMean = dot(prevMean, kLeRec2020Luma);
    float excess = max(0.0, y - yMean);
    float nextDiff = max(prevDiff, excess);

    meanTex.write(float4(nextMean, 1.0), gid);
    maxTex.write(float4(nextMax, 1.0), gid);
    diffTex.write(float4(nextDiff, 0.0, 0.0, 1.0), gid);
}

/** Portable ping-pong accumulation fallback for GPUs without Tier-2 read-write textures. */
kernel void leAccumulatePingPong(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::read> prevMeanTex [[texture(1)]],
    texture2d<float, access::read> prevMaxTex [[texture(2)]],
    texture2d<float, access::read> prevDiffTex [[texture(3)]],
    texture2d<float, access::write> nextMeanTex [[texture(4)]],
    texture2d<float, access::write> nextMaxTex [[texture(5)]],
    texture2d<float, access::write> nextDiffTex [[texture(6)]],
    constant LeAccumParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= nextMeanTex.get_width() || gid.y >= nextMeanTex.get_height()) return;
    float3 x = leSanitize(input.read(gid).rgb);
    if (p.frameIndex <= 1) {
        nextMeanTex.write(float4(x, 1.0), gid);
        nextMaxTex.write(float4(x, 1.0), gid);
        nextDiffTex.write(float4(0.0), gid);
        return;
    }
    float3 prevMean = prevMeanTex.read(gid).rgb;
    float3 prevMax = prevMaxTex.read(gid).rgb;
    float prevDiff = prevDiffTex.read(gid).r;

    float invN = 1.0 / float(p.frameIndex);
    float3 nextMean = prevMean + (x - prevMean) * invN;
    float3 nextMax = max(prevMax, x);
    float y = dot(x, kLeRec2020Luma);
    float yMean = dot(prevMean, kLeRec2020Luma);
    float excess = max(0.0, y - yMean);
    float nextDiff = max(prevDiff, excess);

    nextMeanTex.write(float4(nextMean, 1.0), gid);
    nextMaxTex.write(float4(nextMax, 1.0), gid);
    nextDiffTex.write(float4(nextDiff, 0.0, 0.0, 1.0), gid);
}

/** Composes Smooth / Trails / Hybrid from the running textures into an rgba16Float output texture (live preview). */
kernel void leComposeKernel(
    texture2d<float, access::read> meanTex [[texture(0)]],
    texture2d<float, access::read> maxTex [[texture(1)]],
    texture2d<float, access::read> diffTex [[texture(2)]],
    texture2d<float, access::write> outTex [[texture(3)]],
    constant LeComposeParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    float3 rgb = leComposePixel(meanTex.read(gid).rgb, maxTex.read(gid).rgb, diffTex.read(gid).r, p.look);
    outTex.write(float4(max(rgb * p.gain, float3(0.0)), 1.0), gid);
}

/** A quarter-size luma copy of a frame, for telling what moved between it and the next. */
kernel void leSmallLumaKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    uint2 last = uint2(input.get_width() - 1, input.get_height() - 1);
    float sum = 0.0;
    for (uint j = 0; j < 4; j++) {
        for (uint i = 0; i < 4; i++) {
            sum += dot(leSanitize(input.read(min(gid * 4 + uint2(i, j), last)).rgb), kLeRec2020Luma);
        }
    }
    outTex.write(float4(sum / 16.0, 0.0, 0.0, 1.0), gid);
}

/** The composed look with the frozen subject mixed over it: `mask` is sampled, so it may be smaller than the frame. */
kernel void leSubjectKernel(
    texture2d<float, access::read> meanTex [[texture(0)]],
    texture2d<float, access::read> maxTex [[texture(1)]],
    texture2d<float, access::read> diffTex [[texture(2)]],
    texture2d<float, access::write> outTex [[texture(3)]],
    texture2d<float, access::read> snapshot [[texture(4)]],
    texture2d<float, access::sample> mask [[texture(5)]],
    constant LeComposeParams& p [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float m = mask.sample(s, (float2(gid) + 0.5) / float2(outTex.get_width(), outTex.get_height()), level(0)).r;
    float3 rgb = leComposePixel(meanTex.read(gid).rgb, maxTex.read(gid).rgb, diffTex.read(gid).r, p.look);
    rgb = mix(rgb, leSanitize(snapshot.read(gid).rgb), m);
    outTex.write(float4(max(rgb * p.gain, float3(0.0)), 1.0), gid);
}

/** Finds the per-threadgroup maximum RGB channel value of the composed image so HDR highlights pack cleanly. */
kernel void leFindPeakKernel(
    texture2d<float, access::read> meanTex [[texture(0)]],
    texture2d<float, access::read> maxTex [[texture(1)]],
    texture2d<float, access::read> diffTex [[texture(2)]],
    device float* groupPeaks [[buffer(0)]],
    constant LeComposeParams& p [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 tid [[thread_position_in_threadgroup]],
    uint2 tgId [[threadgroup_position_in_grid]],
    uint2 tgSize [[threads_per_threadgroup]],
    uint2 tgCount [[threadgroups_per_grid]]) {
    threadgroup float sharedPeak[256];
    uint localIdx = tid.y * tgSize.x + tid.x;
    float v = 0.0;
    if (gid.x < meanTex.get_width() && gid.y < meanTex.get_height()) {
        float3 rgb = leComposePixel(meanTex.read(gid).rgb, maxTex.read(gid).rgb, diffTex.read(gid).r, p.look);
        rgb = leSanitize(rgb);
        v = max(rgb.r, max(rgb.g, rgb.b));
    }
    sharedPeak[localIdx] = v;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint n = tgSize.x * tgSize.y;
    for (uint stride = n / 2; stride > 0; stride >>= 1) {
        if (localIdx < stride) {
            sharedPeak[localIdx] = max(sharedPeak[localIdx], sharedPeak[localIdx + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (localIdx == 0) {
        groupPeaks[tgId.y * tgCount.x + tgId.x] = sharedPeak[0];
    }
}

/** Composes Smooth / Trails / Hybrid, scales by [p.gain] (1 / headroom), and packs interleaved 16-bit RGB. */
kernel void lePackLinear16Kernel(
    texture2d<float, access::read> meanTex [[texture(0)]],
    texture2d<float, access::read> maxTex [[texture(1)]],
    texture2d<float, access::read> diffTex [[texture(2)]],
    device ushort* outRgb [[buffer(0)]],
    constant LeComposeParams& p [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint w = meanTex.get_width();
    uint h = meanTex.get_height();
    if (gid.x >= w || gid.y >= h) return;
    float3 rgb = leComposePixel(meanTex.read(gid).rgb, maxTex.read(gid).rgb, diffTex.read(gid).r, p.look);
    rgb = clamp(leSanitize(rgb) * p.gain, float3(0.0), float3(1.0));
    uint base = (gid.y * w + gid.x) * 3;
    outRgb[base + 0] = ushort(rgb.r * 65535.0 + 0.5);
    outRgb[base + 1] = ushort(rgb.g * 65535.0 + 0.5);
    outRgb[base + 2] = ushort(rgb.b * 65535.0 + 0.5);
}

// ---- Frame alignment (handheld video long exposures): a whole-pixel shift of each frame onto the first one. ----
// Two searches over shifts, truncated L1 on sqrt(luma): a coarse one on a sparse grid (4 px steps), then a fine one
// (1 px steps) around the coarse result. Everything stays on the GPU: the shift goes through a buffer.

struct LeAlignParams {
    int step;      // shift step in pixels
    int radius;     // candidates run from -radius to +radius in x and y
    int stride;    // sample grid spacing in pixels
    float cap;     // a single sample counts at most this much (movers and water don't pull the fit)
    uint useCenter;
};

static inline float leAlignLuma(float3 rgb) {
    return sqrt(max(dot(leSanitize(rgb), kLeRec2020Luma), 0.0));
}

/** The first frame's luma at full size (what every later frame is fitted to). */
kernel void leAlignRefKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    outTex.write(float4(leAlignLuma(input.read(gid).rgb), 0.0, 0.0, 1.0), gid);
}

/** One threadgroup per candidate shift: the summed truncated difference between the reference and the shifted frame. */
kernel void leAlignCostKernel(
    texture2d<float, access::read> ref [[texture(0)]],
    texture2d<float, access::read> cur [[texture(1)]],
    device const int2* center [[buffer(0)]],
    device float* costs [[buffer(1)]],
    constant LeAlignParams& p [[buffer(2)]],
    uint tid [[thread_index_in_threadgroup]],
    uint cand [[threadgroup_position_in_grid]]) {
    threadgroup float partial[256];
    int n = 2 * p.radius + 1;
    int2 shift = (p.useCenter != 0 ? center[0] : int2(0)) + int2((int(cand) % n - p.radius) * p.step,
                                                                   (int(cand) / n - p.radius) * p.step);
    int w = int(ref.get_width());
    int h = int(ref.get_height());
    int margin = p.radius * p.step + 8;
    int gw = max(1, (w - 2 * margin) / p.stride);
    int gh = max(1, (h - 2 * margin) / p.stride);
    int total = gw * gh;
    float sum = 0.0;
    for (int i = int(tid); i < total; i += 256) {
        int2 pos = int2(margin + (i % gw) * p.stride, margin + (i / gw) * p.stride);
        int2 q = pos + shift;
        if (q.x < 0 || q.y < 0 || q.x >= w || q.y >= h) { sum += p.cap; continue; }
        float a = ref.read(uint2(pos)).r;
        float b = leAlignLuma(cur.read(uint2(q)).rgb);
        sum += min(fabs(a - b), p.cap);
    }
    partial[tid] = sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint s = 128; s > 0; s >>= 1) {
        if (tid < s) partial[tid] += partial[tid + s];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) costs[cand] = partial[0] / float(total);
}

struct LePickParams {
    int step;
    int radius;
    float lambda;  // cost per pixel of shift, so a flat scene stays put
    uint useCenter;
    int maxShift;  // beyond this (from zero) the fit is refused and the shift stays zero
};

/** Picks the cheapest candidate and writes the total shift (centre + offset). One thread. */
kernel void leAlignPickKernel(
    device const float* costs [[buffer(0)]],
    device const int2* center [[buffer(1)]],
    device int2* outShift [[buffer(2)]],
    constant LePickParams& p [[buffer(3)]],
    uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    int n = 2 * p.radius + 1;
    int2 base = p.useCenter != 0 ? center[0] : int2(0);
    float best = 1e30;
    int2 bestShift = base;
    for (int c = 0; c < n * n; c++) {
        int2 off = int2((c % n - p.radius) * p.step, (c / n - p.radius) * p.step);
        float v = costs[c] + p.lambda * float(abs(off.x) + abs(off.y));
        if (v < best) { best = v; bestShift = base + off; }
    }
    if (abs(bestShift.x) > p.maxShift || abs(bestShift.y) > p.maxShift) bestShift = int2(0);
    outShift[0] = bestShift;
}

/** The frame moved by the shift (what the accumulation and the kept frames take). Edges repeat. */
kernel void leAlignApplyKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    device const int2* shift [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    int2 q = clamp(int2(gid) + shift[0], int2(0), int2(int(input.get_width()) - 1, int(input.get_height()) - 1));
    outTex.write(input.read(uint2(q)), gid);
}
