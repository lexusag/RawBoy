#version 300 es
// RAW video denoise (RawBoy Video's graded export and the web video page's RAW-take export): one pass over a developed
// frame in scene-linear Rec.2020, before the grade. A recursive temporal filter where the picture holds still, a small
// edge-aware spatial filter (mostly colour) everywhere. Every threshold is in units of the frame's own noise, from
// the sensor's noise profile (variance = A * luminance + B per channel; engine rawvideo/VideoDenoise.kt and
// web/src/video/denoise.ts work A and B out), so a clean low-ISO take is left almost as it is.
// Complete shader: any vertex shader drawing the whole target (texels are addressed by gl_FragCoord).
precision highp float;
precision highp int;
precision highp sampler2D;
uniform sampler2D uCur;    // this frame
uniform sampler2D uPrev;   // the last frame's output (same size)
uniform float uHasPrev;    // 0 on the first frame, after a jump or a size change
uniform vec3 uNoiseA;      // per channel noise variance = uNoiseA * luminance + uNoiseB, in the frame's units
uniform vec3 uNoiseB;
uniform float uTemporal;   // most weight the history gets (0 = no temporal filter)
uniform float uSpatial;    // spatial filter radius in noise sigmas (0 = none)
out vec4 o;

const vec3 LUMA = vec3(0.2627, 0.6780, 0.0593);

ivec2 gSize;
vec3 cur(ivec2 p) { return texelFetch(uCur, clamp(p, ivec2(0), gSize - 1), 0).rgb; }
vec3 prev(ivec2 p) { return texelFetch(uPrev, clamp(p, ivec2(0), gSize - 1), 0).rgb; }

void main() {
    gSize = textureSize(uCur, 0);
    ivec2 p = ivec2(gl_FragCoord.xy);
    vec3 c = cur(p);

    // 3x3 neighbourhood: its mean, range, and the history's mean.
    vec3 mc = vec3(0.0), mp = vec3(0.0);
    vec3 lo = c, hi = c;
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            vec3 v = cur(p + ivec2(dx, dy));
            mc += v;
            lo = min(lo, v);
            hi = max(hi, v);
        }
    }
    mc /= 9.0;
    float y = max(dot(mc, LUMA), 0.0);
    vec3 sigma = sqrt(max(uNoiseA * y + uNoiseB, vec3(1e-12)));

    // Spatial: a 5x5 range-weighted mean. Luma keeps edges at uSpatial sigmas; colour is averaged over twice that.
    vec3 s = c;
    if (uSpatial > 0.0) {
        vec3 inv = 1.0 / (sigma * uSpatial);
        vec3 sumL = vec3(0.0), sumC = vec3(0.0);
        float wL = 0.0, wC = 0.0;
        for (int dy = -2; dy <= 2; dy++) {
            for (int dx = -2; dx <= 2; dx++) {
                vec3 v = cur(p + ivec2(dx, dy));
                vec3 d = (v - c) * inv;
                float e = dot(d, d) / 3.0;
                float a = exp(-0.5 * e);
                float b = exp(-0.125 * e);
                sumL += a * v;
                wL += a;
                sumC += b * v;
                wC += b;
            }
        }
        vec3 l = sumL / wL;
        vec3 ch = sumC / wC;
        // The luma of the edge-keeping mean with the colour of the wider one. Near black the matrix's negative terms
        // can leave either luma tiny or below 0: the ratio is capped (no coloured specks), else the plain mean stays.
        float yl = dot(l, LUMA), yc = dot(ch, LUMA);
        s = (yl > 0.0 && yc > 1e-6) ? ch * clamp(yl / yc, 0.0, 2.0) : l;
    }

    vec3 outc = s;
    if (uHasPrev > 0.5 && uTemporal > 0.0) {
        for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) mp += prev(p + ivec2(dx, dy));
        }
        mp /= 9.0;
        // At rest the two 3x3 means differ by well under 0.6 sigma (their noise, the neighbours' correlation after
        // demosaicing); a change of the scene moves them further apart and the history fades out.
        vec3 z = (mc - mp) / (0.6 * sigma);
        float q = dot(z, z) / 3.0;
        float w = uTemporal * clamp(1.5 - 0.5 * q, 0.0, 1.0);
        // The history may not leave the range of this frame's neighbourhood (plus a sigma): no trails behind edges.
        vec3 h = clamp(prev(p), lo - sigma, hi + sigma);
        outc = mix(s, h, w);
    }
    o = vec4(max(outc, vec3(0.0)), 1.0);
}
