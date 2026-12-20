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

// ---- Sub-pixel homography refinement (after the whole-pixel search) ----
// Gauss-Newton on a robust (Cauchy-weighted) difference of sqrt(luma): H = I + P, 8 parameters
// p = (a b c d e f g h), P = [[a b c], [d e f], [g h 0]], on coordinates centred on the frame and divided by
// half the long side. H maps an output pixel to the pixel of the moved frame it should take. The whole-pixel
// result is the start; the lowest-cost iterate wins, so the start is a floor: the fit never ends worse than it.
// State buffer: p[0..7], best p[8..15], best cost [16]. Everything stays on the GPU.

constant int kLkVals = 46;     // 36 upper-triangle Hessian + 8 gradient + cost + count
constant int kLkThreads = 64;
constant int kLkGroups = 64;

struct LeLkParams {
    float delta;   // finite-difference step of the frame's gradient, in pixels
    float cap;     // residual at which a sample's weight halves (movers and water drop out)
    int stride;    // sample grid spacing in pixels
    int margin;    // sample grid inset in pixels
};

struct LeLkSolveParams {
    float minCount;   // fewer in-frame samples than this: the candidate is refused
    uint finalPass;   // only compare the iterate, don't step
    float scale;      // the normalising scale (half the long side) in pixels, for the shift limit
    float maxShift;   // pixels: a start or a fit moving the frame centre further is refused
};

/** p = a pure translation by the whole-pixel shift; best = p. */
kernel void leLkInitKernel(
    device const int2* shift [[buffer(0)]],
    device float* state [[buffer(1)]],
    constant float& scale [[buffer(2)]],
    uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    float2 t = float2(shift[0]) / scale;
    for (int i = 0; i < 8; i++) state[i] = 0.0;
    state[2] = t.x;
    state[5] = t.y;
    for (int i = 0; i < 8; i++) state[8 + i] = state[i];
    state[16] = 1e30;
}

/** 64 threadgroups of 64 threads: each folds a share of the sample grid into one row of normal-equation sums. */
kernel void leLkAccumKernel(
    texture2d<float, access::read> ref [[texture(0)]],
    texture2d<float, access::sample> cur [[texture(1)]],
    device const float* state [[buffer(0)]],
    device float* partials [[buffer(1)]],
    constant LeLkParams& p [[buffer(2)]],
    uint tid [[thread_index_in_threadgroup]],
    uint grp [[threadgroup_position_in_grid]]) {
    threadgroup float shared[kLkThreads * kLkVals];
    constexpr sampler smp(coord::pixel, address::clamp_to_edge, filter::linear);
    int w = int(ref.get_width());
    int h = int(ref.get_height());
    float s = 0.5 * float(max(w, h));
    float cx = 0.5 * float(w - 1);
    float cy = 0.5 * float(h - 1);
    int gw = max(1, (w - 2 * p.margin) / p.stride);
    int gh = max(1, (h - 2 * p.margin) / p.stride);
    int total = gw * gh;
    float pa = state[0], pb = state[1], pc = state[2], pd = state[3], pe = state[4], pf = state[5];
    float pg = state[6], ph = state[7];

    float v[kLkVals];
    for (int i = 0; i < kLkVals; i++) v[i] = 0.0;

    for (int i = int(grp * kLkThreads + tid); i < total; i += kLkThreads * kLkGroups) {
        int2 pos = int2(p.margin + (i % gw) * p.stride, p.margin + (i / gw) * p.stride);
        float u = (float(pos.x) - cx) / s;
        float vv = (float(pos.y) - cy) / s;
        float z = 1.0 + pg * u + ph * vv;
        if (z < 0.2) continue;
        float xn = ((1.0 + pa) * u + pb * vv + pc) / z;
        float yn = (pd * u + (1.0 + pe) * vv + pf) / z;
        float px = cx + s * xn;
        float py = cy + s * yn;
        if (px < p.delta + 1.0 || py < p.delta + 1.0 || px > float(w) - p.delta - 2.0 || py > float(h) - p.delta - 2.0) continue;
        float2 c = float2(px + 0.5, py + 0.5);
        float l0 = leAlignLuma(cur.sample(smp, c).rgb);
        float lxp = leAlignLuma(cur.sample(smp, c + float2(p.delta, 0)).rgb);
        float lxm = leAlignLuma(cur.sample(smp, c - float2(p.delta, 0)).rgb);
        float lyp = leAlignLuma(cur.sample(smp, c + float2(0, p.delta)).rgb);
        float lym = leAlignLuma(cur.sample(smp, c - float2(0, p.delta)).rgb);
        float gx = (lxp - lxm) / (2.0 * p.delta);
        float gy = (lyp - lym) / (2.0 * p.delta);
        float r = l0 - ref.read(uint2(pos)).r;
        float wt = 1.0 / (1.0 + (r * r) / (p.cap * p.cap));
        float iz = 1.0 / z;
        float J[8];
        J[0] = s * gx * u * iz;
        J[1] = s * gx * vv * iz;
        J[2] = s * gx * iz;
        J[3] = s * gy * u * iz;
        J[4] = s * gy * vv * iz;
        J[5] = s * gy * iz;
        J[6] = -s * (gx * xn + gy * yn) * u * iz;
        J[7] = -s * (gx * xn + gy * yn) * vv * iz;
        int k = 0;
        for (int a = 0; a < 8; a++) {
            for (int b = a; b < 8; b++) { v[k] += wt * J[a] * J[b]; k++; }
        }
        for (int a = 0; a < 8; a++) v[36 + a] += wt * J[a] * r;
        v[44] += min(fabs(r), p.cap * 2.0);
        v[45] += 1.0;
    }
    for (int i = 0; i < kLkVals; i++) shared[int(tid) * kLkVals + i] = v[i];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (tid < uint(kLkVals)) {
        float sum = 0.0;
        for (int t = 0; t < kLkThreads; t++) sum += shared[t * kLkVals + int(tid)];
        partials[grp * kLkVals + tid] = sum;
    }
}

/** One thread: sums the rows, keeps the cheapest iterate, takes a damped Gauss-Newton step (unless final). */
kernel void leLkSolveKernel(
    device const float* partials [[buffer(0)]],
    device float* state [[buffer(1)]],
    constant LeLkSolveParams& sp [[buffer(2)]],
    uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    float v[kLkVals];
    for (int i = 0; i < kLkVals; i++) {
        float sum = 0.0;
        for (int g = 0; g < kLkGroups; g++) sum += partials[g * kLkVals + i];
        v[i] = sum;
    }
    float count = v[45];
    float cost = count >= sp.minCount ? v[44] / count : 1e30;
    // Refuse a fit that moves the frame centre further than the shift limit (a different scene).
    if (fabs(state[2]) * sp.scale > sp.maxShift || fabs(state[5]) * sp.scale > sp.maxShift) cost = 1e30;
    if (cost < state[16]) {
        state[16] = cost;
        for (int i = 0; i < 8; i++) state[8 + i] = state[i];
    }
    if (sp.finalPass != 0 || count < sp.minCount) return;

    float A[8][9];
    int k = 0;
    for (int a = 0; a < 8; a++) {
        for (int b = a; b < 8; b++) {
            A[a][b] = v[k];
            A[b][a] = v[k];
            k++;
        }
        A[a][8] = -v[36 + a];
    }
    for (int a = 0; a < 8; a++) A[a][a] += 1e-3 * A[a][a] + 1e-6;
    for (int col = 0; col < 8; col++) {
        int piv = col;
        for (int r = col + 1; r < 8; r++) if (fabs(A[r][col]) > fabs(A[piv][col])) piv = r;
        if (fabs(A[piv][col]) < 1e-12) return;
        if (piv != col) for (int c = 0; c < 9; c++) { float t = A[col][c]; A[col][c] = A[piv][c]; A[piv][c] = t; }
        for (int r = col + 1; r < 8; r++) {
            float f = A[r][col] / A[col][col];
            for (int c = col; c < 9; c++) A[r][c] -= f * A[col][c];
        }
    }
    float d[8];
    for (int r = 7; r >= 0; r--) {
        float sum = A[r][8];
        for (int c = r + 1; c < 8; c++) sum -= A[r][c] * d[c];
        d[r] = sum / A[r][r];
    }
    float limit[8] = {0.02, 0.02, 0.02, 0.02, 0.02, 0.02, 0.05, 0.05};
    float next[8];
    for (int i = 0; i < 8; i++) {
        if (isnan(d[i]) || isinf(d[i])) return;
        next[i] = state[i] + clamp(d[i], -limit[i], limit[i]);
    }
    // The linear part stays a small distortion of the identity.
    if (fabs(next[0]) > 0.25 || fabs(next[1]) > 0.25 || fabs(next[3]) > 0.25 || fabs(next[4]) > 0.25
        || fabs(next[6]) > 0.5 || fabs(next[7]) > 0.5) return;
    for (int i = 0; i < 8; i++) state[i] = next[i];
}

static inline float4 leCubicWeights(float t) {
    // Catmull-Rom.
    float t2 = t * t, t3 = t2 * t;
    return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
}

/** The frame resampled through the best homography (Catmull-Rom, kept inside its 2x2 neighbours so no ringing). */
kernel void leLkApplyKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    device const float* state [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) return;
    int w = int(input.get_width());
    int h = int(input.get_height());
    float s = 0.5 * float(max(w, h));
    float cx = 0.5 * float(w - 1);
    float cy = 0.5 * float(h - 1);
    float u = (float(gid.x) - cx) / s;
    float v = (float(gid.y) - cy) / s;
    float z = 1.0 + state[14] * u + state[15] * v;
    if (z < 0.2) {
        outTex.write(input.read(gid), gid);
        return;
    }
    float xn = ((1.0 + state[8]) * u + state[9] * v + state[10]) / z;
    float yn = (state[11] * u + (1.0 + state[12]) * v + state[13]) / z;
    float px = clamp(cx + s * xn, 0.0, float(w - 1));
    float py = clamp(cy + s * yn, 0.0, float(h - 1));
    int x0 = int(floor(px));
    int y0 = int(floor(py));
    float4 wx = leCubicWeights(px - float(x0));
    float4 wy = leCubicWeights(py - float(y0));
    int2 hi = int2(w - 1, h - 1);
    float3 acc = float3(0.0);
    float3 lo = float3(1e30);
    float3 up = float3(-1e30);
    for (int j = 0; j < 4; j++) {
        float3 row = float3(0.0);
        for (int i = 0; i < 4; i++) {
            int2 q = clamp(int2(x0 - 1 + i, y0 - 1 + j), int2(0), hi);
            float3 c = leSanitize(input.read(uint2(q)).rgb);
            row += wx[i] * c;
            if ((i == 1 || i == 2) && (j == 1 || j == 2)) { lo = min(lo, c); up = max(up, c); }
        }
        acc += wy[j] * row;
    }
    outTex.write(float4(clamp(acc, lo, up), 1.0), gid);
}
