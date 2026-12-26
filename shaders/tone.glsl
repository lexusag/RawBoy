// Levels and curves of RawBoy Camera's photo editor (develop/Tone.swift), after the film or LUT and before the effects, on the
// finished picture's own values: Display P3 for a photo with wide colour, sRGB for the others. Assembled after wide_color.glsl by
// the Metal builds only (ios/shaders/gen.sh). The older 33 point uCurve (applyCurves) stays as it is for the photos that have it.
//
// uToneTable: three rows of TONE_SIZE texels. Levels, then curves: r, g, b: what becomes of a channel's value; a: of the lightness, as the
// grey that is as light. Then the curves of OKLab's a (r) and b (g): how far they move a value, as a part of the whole way from
// -LAB_RANGE to LAB_RANGE. The photo's
// own tone is the first TONE_ROWS rows, the first mask layer's the next ones, and so on. A texture without a
// sampler: with one more the light pass (StagedDevelop) would have more than Metal's 16.
layout(binding = 20) uniform highp texture2D uToneTable;
// 1 = that part is there: levels of the channels, levels of the lightness, curves, curve of the lightness (+ 2: curves of a and b)
uniform vec4 uToneParts;
uniform vec4 uLayerToneParts[MAX_LAYERS]; // the same of each mask layer

const int TONE_SIZE = 1024;
const int TONE_ROWS = 3;     // ToneTable.rows
const float LAB_RANGE = 0.4; // Tone.labRange

const mat3 P3_TO_LMS = mat3(vec3(0.48137985, 0.22883194, 0.08394576), vec3(0.46211837, 0.65321681, 0.22416527), vec3(0.05650178, 0.11795124, 0.69188898));
const mat3 LMS_TO_P3 = mat3(vec3(3.12776899, -1.09100905, -0.02601081), vec3(-2.25713580, 2.41333176, -0.50804133), vec3(0.12936681, -0.32232271, 1.53405214));
const mat3 SRGB_TO_LMS = mat3(vec3(0.41222147, 0.21190350, 0.08830246), vec3(0.53633254, 0.68069955, 0.28171884), vec3(0.05144599, 0.10739696, 0.62997870));
const mat3 LMS_TO_SRGB = mat3(vec3(4.07674166, -1.26843800, -0.00419609), vec3(-3.30771159, 2.60975740, -0.70341861), vec3(0.23096993, -0.34131940, 1.70761470));

vec4 toneRow(float x, int row) {
    float t = clamp(x, 0.0, 1.0) * float(TONE_SIZE - 1);
    int i = min(int(t), TONE_SIZE - 2);
    return mix(texelFetch(uToneTable, ivec2(i, row), 0), texelFetch(uToneTable, ivec2(i + 1, row), 0), t - float(i));
}

vec3 toneChannels(vec3 c, int row) { return vec3(toneRow(c.r, row).r, toneRow(c.g, row).g, toneRow(c.b, row).b); }

// The lightness is OKLab's, read as the encoded value of the grey that has it: on greys this is the RGB curve. A colour made
// lighter keeps its a and b; made darker they shrink with it, or shadows would come out as pure colour.
vec3 toneLight(vec3 c, int row) {
    bool wide = uWide > 0.0;
    vec3 lms = pow(max((wide ? P3_TO_LMS : SRGB_TO_LMS) * srgbDecode(clamp(c, 0.0, 1.0)), 0.0), vec3(1.0 / 3.0));
    float l = dot(lms, vec3(0.2104542553, 0.7936177850, -0.0040720403));
    float to = toneRow(srgbEncode(vec3(l * l * l)).r, row).a;
    float l2 = pow(srgbDecode(vec3(to)).r, 1.0 / 3.0);
    vec3 q = l2 + (lms - l) * min(l2 / max(l, 1e-5), 1.0);
    return srgbEncode(intoRange((wide ? LMS_TO_P3 : LMS_TO_SRGB) * (q * q * q)));
}

// OKLab of an encoded colour, and an encoded colour of OKLab whose lightness and hue hold: what the picture's colours can't be is
// taken back towards grey.
vec3 toLab(vec3 c) {
    vec3 lms = pow(max((uWide > 0.0 ? P3_TO_LMS : SRGB_TO_LMS) * srgbDecode(clamp(c, 0.0, 1.0)), 0.0), vec3(1.0 / 3.0));
    return vec3(dot(lms, vec3(0.2104542553, 0.7936177850, -0.0040720403)), dot(lms, vec3(1.9779984951, -2.4285922050, 0.4505937099)),
                dot(lms, vec3(0.0259040371, 0.7827717662, -0.8086758033)));
}

vec3 labColor(float l, vec3 k) {
    vec3 q = l + k;
    return (uWide > 0.0 ? LMS_TO_P3 : LMS_TO_SRGB) * (q * q * q);
}

// [ab]: where the curves put a and b, [moved]: how far from where they were. A colour within four fifths of what the picture can hold at
// this lightness and hue stays as it is; further out it nears that limit softly. Colours that were out there to begin with would be
// dulled by that, so it comes in with the distance the curves moved them.
vec3 fromLab(float l, vec2 ab, float moved) {
    vec3 k = vec3(0.3963377774 * ab.x + 0.2158037573 * ab.y, -0.1055613458 * ab.x - 0.0638541728 * ab.y, -0.0894841775 * ab.x - 1.2914855480 * ab.y);
    const float KNEE = 0.8;
    vec3 far = labColor(l, k / KNEE);
    if (min(min(far.r, far.g), far.b) < 0.0 || max(max(far.r, far.g), far.b) > 1.0) {
        float lo = 0.0, hi = 1.0 / KNEE;
        for (int i = 0; i < 10; ++i) {
            float t = 0.5 * (lo + hi);
            vec3 v = labColor(l, t * k);
            if (min(min(v.r, v.g), v.b) < -1e-5 || max(max(v.r, v.g), v.b) > 1.00001) hi = t; else lo = t;
        }
        lo = max(lo, 1e-4); // the limit, in lengths of k
        float soft = lo * (KNEE + (1.0 - KNEE) * (1.0 - exp((KNEE - max(1.0 / lo, KNEE)) / (1.0 - KNEE))));
        k *= mix(1.0, min(soft, 1.0), clamp(moved / 0.02, 0.0, 1.0));
    }
    return srgbEncode(intoRange(labColor(l, k)));
}

// A colour of lightness [l] whose a and b the curves [move], as a part of their whole way. In the deepest shadows that fades out: black
// stays black, and what is left there is mostly noise.
vec3 labMoved(float l, vec2 ab, vec2 move) {
    move *= 2.0 * LAB_RANGE * smoothstep(0.0, 0.2, l);
    return fromLab(l, ab + move, length(move));
}

// The curves of Lab: the lightness as toneLight() has it, then a and b.
vec3 toneLab(vec3 c, int row, bool light) {
    vec3 lab = toLab(c);
    float l = lab.x;
    vec2 ab = lab.yz;
    if (light) {
        l = pow(srgbDecode(vec3(toneRow(srgbEncode(vec3(l * l * l)).r, row).a)).r, 1.0 / 3.0);
        ab *= min(l / max(lab.x, 1e-5), 1.0);
    }
    vec2 at = ab / (2.0 * LAB_RANGE) + 0.5;
    return labMoved(l, ab, vec2(toneRow(at.x, row + 1).r, toneRow(at.y, row + 1).g));
}

vec3 applyTone(vec3 c, vec4 parts, int row) {
    if (parts.x > 0.0) c = toneChannels(c, row);
    if (parts.y > 0.0) c = toneLight(c, row);
    if (parts.z > 0.0) c = toneChannels(c, row + 1);
    if (parts.w > 1.5) c = toneLab(c, row + 1, parts.w > 2.5);
    else if (parts.w > 0.0) c = toneLight(c, row + 1);
    return c;
}

// The mask layers' own levels and curves, one after another, each as far as its mask lets it.
vec3 applyLayerTones(vec3 c, float lm[MAX_LAYERS]) {
    for (int i = 0; i < uLayerCount; ++i) {
        if (lm[i] > 0.0 && dot(uLayerToneParts[i], vec4(1.0)) > 0.0) c = mix(c, applyTone(c, uLayerToneParts[i], TONE_ROWS * (i + 1)), lm[i]);
    }
    return c;
}
