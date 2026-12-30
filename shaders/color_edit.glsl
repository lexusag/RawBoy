// RawBoy Camera's Color Editor (develop/ColorEdit.swift): the hue, saturation and lightness of one picked colour and its
// neighbours, in OKLab, after the film or LUT and before curves and levels. Assembled after tone.glsl, whose toLab and fromLab it
// uses, by the Metal builds only (ios/shaders/gen.sh). ColorEdit.applied is the same maths on the CPU: keep them in step.
//
// uColorTable: a row of the photo's colours, then one of each mask layer's, in the layers' packed order. Texel 0 of a row: r = how
// many colours change the picture. Then two texels a colour: (picked hue, width, width + fall-off, chroma where it starts),
// (chroma where it is full, hue turn, saturation, lightness); angles in radians, the last two -1..1. A texture without a sampler:
// with one more the light pass (StagedDevelop) would have more than Metal's 16.
layout(binding = 23) uniform highp texture2D uColorTable;
// x: the photo has colours to apply, y: a layer has. z: the view "grey outside the range": row of the viewed colour + 1, 0 = off.
// w: the viewed colour's place in that row.
uniform vec4 uColorEdit;

// How much of the viewed colour's range the pixel is in, taken where the colours are; colorOutside() draws it at the very end.
float colorSeen = 0.0;

float colorWeight(vec3 lab, float chroma, int row, int k) {
    vec4 a = texelFetch(uColorTable, ivec2(1 + 2 * k, row), 0);
    vec4 b = texelFetch(uColorTable, ivec2(2 + 2 * k, row), 0);
    float m = smoothstep(a.w, b.x, chroma) * smoothstep(0.02, 0.15, lab.x);
    if (m <= 0.0) return 0.0; // greys leave here: they have no hue, and atan(0, 0) may be anything
    vec2 to = vec2(cos(a.x), sin(a.x));
    float off = abs(atan(to.x * lab.z - to.y * lab.y, dot(to, lab.yz)));
    return m * (1.0 - smoothstep(a.y, a.z, off));
}

// The colours of one row. A pixel that none of them reaches keeps its very bits: no way there and back through OKLab.
vec3 colorRow(vec3 c, int row, float mask) {
    int count = int(texelFetch(uColorTable, ivec2(0, row), 0).r + 0.5);
    bool viewed = int(uColorEdit.z + 0.5) == row + 1;
    if (count == 0 && !viewed) return c;
    vec3 lab = toLab(c);
    float chroma = length(lab.yz);
    if (viewed) colorSeen = mask * colorWeight(lab, chroma, row, int(uColorEdit.w + 0.5));
    // All weights from the colour as it comes in, then summed: overlapping ranges add up smoothly, in any order.
    vec3 sum = vec3(0.0); // hue turn, saturation, lightness
    for (int k = 0; k < count; ++k) {
        float m = colorWeight(lab, chroma, row, k);
        if (m > 0.0) sum += m * texelFetch(uColorTable, ivec2(2 + 2 * k, row), 0).yzw;
    }
    if (sum == vec3(0.0)) return c;
    float turnCos = cos(sum.x), turnSin = sin(sum.x);
    vec2 ab = vec2(turnCos * lab.y - turnSin * lab.z, turnSin * lab.y + turnCos * lab.z) * max(1.0 + sum.y, 0.0);
    float l = pow(max(lab.x, 0.0), exp2(-sum.z));
    return fromLab(l, ab, length(ab - lab.yz) + abs(l - lab.x));
}

// The photo's colours, then each mask layer's on top of them, as far as its mask lets it.
vec3 applyColorEdits(vec3 c, float lm[MAX_LAYERS]) {
    if (uColorEdit.x > 0.0 || uColorEdit.z > 0.0) c = colorRow(c, 0, 1.0);
    if (uColorEdit.y > 0.0 || uColorEdit.z > 1.5) {
        for (int i = 0; i < uLayerCount; ++i) {
            if (lm[i] <= 0.0) continue;
            vec3 to = colorRow(c, i + 1, lm[i]);
            if (to != c) c = mix(c, to, lm[i]); // mix() of two equal values need not give the same bits
        }
    }
    return c;
}

// The preview's view of a colour's range: all it doesn't reach is grey (not tinted, which would hide the colour being judged).
vec3 colorOutside(vec3 c) {
    return mix(fromLab(toLab(c).x, vec2(0.0), 0.0), c, colorSeen);
}
