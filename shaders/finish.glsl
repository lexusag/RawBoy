// Finish of RawBoy Camera's photo editor (develop/Finish.swift): the last step, after the film, the curves, the leaks and the
// effects, on the finished picture's own values: Display P3 for a photo with wide colour, sRGB for the others. Assembled after
// tone.glsl, whose matrices it uses, by the Metal builds only (ios/shaders/gen.sh).
//
// uFinishTable: three rows of FINISH_SIZE texels. Row 0: r, g, b with exposure, warmth and contrast. Row 1: r, g, b after the curves of
// the channels; a: the lightness after its own curve, as the grey that is as light. Row 2: how far the
// curves of OKLab's a (r) and b (g) move a value, as in uToneTable. A texture without a sampler, as uToneTable.
layout(binding = 21) uniform highp texture2D uFinishTable;
uniform vec4 uFinishParts; // row 0 is there, saturation -1..1, curves of the channels, curve of the lightness (+ 2: curves of a and b); all 0 = off

#ifndef FINISH_ROW
#define FINISH_ROW 0 // Android keeps these rows below the tone's, in one texture (gl/Shaders.kt)
#endif
const int FINISH_SIZE = 1024;

vec4 finishRow(float x, int row) {
    float t = clamp(x, 0.0, 1.0) * float(FINISH_SIZE - 1);
    int i = min(int(t), FINISH_SIZE - 2);
    return mix(texelFetch(uFinishTable, ivec2(i, FINISH_ROW + row), 0), texelFetch(uFinishTable, ivec2(i + 1, FINISH_ROW + row), 0), t - float(i));
}

vec3 finishChannels(vec3 c, int row) { return vec3(finishRow(c.r, row).r, finishRow(c.g, row).g, finishRow(c.b, row).b); }

vec3 finishLms(vec3 c) {
    return pow(max((uWide > 0.0 ? P3_TO_LMS : SRGB_TO_LMS) * srgbDecode(clamp(c, 0.0, 1.0)), 0.0), vec3(1.0 / 3.0));
}

vec3 finishFromLms(vec3 q) { return srgbEncode(intoRange((uWide > 0.0 ? LMS_TO_P3 : LMS_TO_SRGB) * (q * q * q))); }

float finishLightness(vec3 lms) { return dot(lms, vec3(0.2104542553, 0.7936177850, -0.0040720403)); }

vec3 applyFinish(vec3 c) {
    if (uFinishParts.x > 0.0) c = finishChannels(c, 0);
    if (uFinishParts.y != 0.0) {
        // Straight away from the grey that is as light, in OKLab: hues stay.
        vec3 lms = finishLms(c);
        float l = finishLightness(lms);
        c = finishFromLms(l + (lms - l) * (1.0 + uFinishParts.y));
    }
    if (uFinishParts.z > 0.0) c = finishChannels(c, 1);
    if (uFinishParts.w > 1.5) {
        // As toneLab().
        vec3 lab = toLab(c);
        float l = lab.x;
        vec2 ab = lab.yz;
        if (uFinishParts.w > 2.5) {
            l = pow(srgbDecode(vec3(finishRow(srgbEncode(vec3(l * l * l)).r, 1).a)).r, 1.0 / 3.0);
            ab *= min(l / max(lab.x, 1e-5), 1.0);
        }
        vec2 at = ab / (2.0 * LAB_RANGE) + 0.5;
        c = labMoved(l, ab, vec2(finishRow(at.x, 2).r, finishRow(at.y, 2).g));
    } else if (uFinishParts.w > 0.0) {
        // As toneLight().
        vec3 lms = finishLms(c);
        float l = finishLightness(lms);
        float to = finishRow(srgbEncode(vec3(l * l * l)).r, 1).a;
        float l2 = pow(srgbDecode(vec3(to)).r, 1.0 / 3.0);
        c = finishFromLms(l2 + (lms - l) * min(l2 / max(l, 1e-5), 1.0));
    }
    return c;
}
