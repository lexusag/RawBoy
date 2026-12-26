
// Wide colour: the finished picture in Display P3 instead of sRGB. Assembled after develop.glsl by the builds that define
// RB_WIDE (Metal, ios/shaders/gen.sh); Android and the web leave this file out. uWide 0 (a photo without the mark in its
// recipe, DevelopParams.wideColor) is the develop as it always was, bit for bit.
//
// The develop works in linear Rec.2020 up to the tone mapper. With uWide on, what comes after it (LUT, curves, leaks, light
// effects) works on Display P3 values with sRGB's curve, 0..1 like the sRGB values those stages were written for. Greys are the
// same numbers in both. Colours are narrowed once: into P3 here, and only a file asked for in sRGB goes on to sRGB at the end.

// uniform float uWide (develop.glsl): 0 = off (sRGB, as always), 1 = Display P3 out, 2 = the same, narrowed to sRGB at the end
uniform float uPrintWide;  // 1 = uPrintLut gives Display P3, 0 = sRGB

const mat3 REC2020_TO_P3 = mat3(
    vec3(1.3435782526, -0.0652974528, 0.0028217873),
    vec3(-0.2821796705, 1.0757879158, -0.0195984945),
    vec3(-0.0613985821, -0.0104904631, 1.0167767073));
const mat3 SRGB_TO_P3 = mat3(
    vec3(0.8224619687, 0.0331941989, 0.0170826307),
    vec3(0.1775380313, 0.9668058011, 0.0723974407),
    vec3(0.0, 0.0, 0.9105199286));
const mat3 P3_TO_SRGB = mat3(
    vec3(1.2249401763, -0.0420569547, -0.0196375546),
    vec3(-0.2249401763, 1.0420569547, -0.0786360456),
    vec3(0.0, 0.0, 1.0982736001));

// compressGamut's limits for the other two conversions: the furthest a colour can lie outside, plus a little.
const vec3 GAMUT_LIMIT_P3 = vec3(1.34, 1.075, 1.03);         // Rec.2020 -> P3 reaches 1.327, 1.062, 1.018
const vec3 GAMUT_LIMIT_P3_TO_SRGB = vec3(1.23, 1.05, 1.11);  // P3 -> sRGB reaches 1.216, 1.034, 1.098

// The tone mapped colour as the sRGB picture has it (encoded, what a LUT is made for) and as the wide one does (linear P3).
vec3 rbNarrow;
vec3 rbWide;

vec3 srgbDecode(vec3 c) {
    return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
}

// compressGamut with other limits.
vec3 compressInto(vec3 c, vec3 limit) {
    float ach = max(max(c.r, c.g), c.b);
    if (ach <= 0.0) return c;
    vec3 d = (ach - c) / ach;
    vec3 span = limit - GAMUT_THRESHOLD;
    vec3 scale = span / pow(pow((1.0 - GAMUT_THRESHOLD) / span, vec3(-GAMUT_POWER)) - 1.0, vec3(1.0 / GAMUT_POWER));
    vec3 n = max(d - GAMUT_THRESHOLD, 0.0) / scale;
    vec3 dc = GAMUT_THRESHOLD + scale * n / pow(1.0 + pow(n, vec3(GAMUT_POWER)), vec3(1.0 / GAMUT_POWER));
    d = mix(d, dc, step(GAMUT_THRESHOLD, d) * uGamutSoft);
    return ach - d * ach;
}

// A colour a little outside 0..1 taken back along its own hue: towards the grey of the same mean, no further than needed.
vec3 intoRange(vec3 c) {
    float m = clamp((c.r + c.g + c.b) * (1.0 / 3.0), 0.0, 1.0);
    float lo = min(min(c.r, c.g), c.b), hi = max(max(c.r, c.g), c.b);
    float k = 1.0;
    if (lo < 0.0) k = min(k, m / max(m - lo, 1e-6));
    if (hi > 1.0) k = min(k, (1.0 - m) / max(hi - m, 1e-6));
    return clamp(m + (c - m) * k, 0.0, 1.0);
}

vec3 encodedP3(vec3 srgb) {
    return srgbEncode(clamp(SRGB_TO_P3 * srgbDecode(srgb), 0.0, 1.0));
}

// develop()'s last step: linear Rec.2020 from the tone mapper -> encoded P3. Keeps both versions for wideLut().
vec3 wideDisplay(vec3 c, vec3 narrow) {
    rbNarrow = narrow;
    vec3 p = REC2020_TO_P3 * c;
    rbWide = clamp(uDisplaySource > 0.5 ? p : compressInto(p, GAMUT_LIMIT_P3), 0.0, 1.0);
    return srgbEncode(rbWide);
}

vec3 wideFilm(vec3 film) { return uPrintWide > 0.5 ? film : encodedP3(film); }

// A LUT made for sRGB on a wide picture. The LUT changes the narrowed copy; what narrowing took away is then given back to the
// LUT's own result: its colour (the part across the grey axis) grows by as much as narrowing had shrunk the photo's. So a LUT
// that greys gives grey, and a colour sRGB holds is the LUT's own. Narrowing also bends hues a little; that is undone only as far
// as the LUT keeps the photo's hue: one that turns greens pink has its own hue there, which must not turn with it.
vec3 wideLut() {
    const float S6 = 0.4082482905; // 1 / sqrt(6)
    const float S2 = 0.7071067812; // 1 / sqrt(2)
    vec3 l = SRGB_TO_P3 * srgbDecode(clamp(applyLut(rbNarrow), 0.0, 1.0));
    vec3 n = SRGB_TO_P3 * srgbDecode(rbNarrow);
    vec3 w = rbWide;
    vec2 lc = vec2((2.0 * l.r - l.g - l.b) * S6, (l.g - l.b) * S2);
    vec2 nc = vec2((2.0 * n.r - n.g - n.b) * S6, (n.g - n.b) * S2);
    vec2 wc = vec2((2.0 * w.r - w.g - w.b) * S6, (w.g - w.b) * S2);
    float n2 = dot(nc, nc);
    if (n2 < 1e-9) return srgbEncode(intoRange(l));
    vec2 r = vec2(wc.x * nc.x + wc.y * nc.y, wc.y * nc.x - wc.x * nc.y) / n2; // wc / nc as complex numbers: growth and turn
    float growth = length(r);
    float same = dot(lc, nc) / sqrt(max(dot(lc, lc) * n2, 1e-18)); // 1 = the LUT keeps the hue
    vec2 turn = normalize(mix(vec2(1.0, 0.0), r / max(growth, 1e-6), smoothstep(0.5, 1.0, same)));
    r = min(growth, 2.0) * turn - vec2(1.0, 0.0);
    vec2 a = vec2(r.x * lc.x - r.y * lc.y, r.x * lc.y + r.y * lc.x);
    float m = dot(w - n, vec3(1.0 / 3.0)) * min(sqrt(dot(lc, lc) / n2), 1.0);
    return srgbEncode(intoRange(l + vec3(m + 2.0 * S6 * a.x, m - S6 * a.x + S2 * a.y, m - S6 * a.x - S2 * a.y)));
}

// Saturation in OKLab (Bjorn Ottosson's published matrices, multiplied out for linear Rec.2020), for photos with the mark
// DevelopParams.labSaturation; saturateByPurity for the others. Colours move straight away from grey in OKLab, so skin, orange and
// sky keep their hue much better than on a line through grey in linear light. The luminance is put back to what it was: the
// slider is no exposure, and -100 gives the very same black and white.
const mat3 REC2020_TO_LMS = mat3(
    vec3(0.6167557872, 0.2651330640, 0.1001026342),
    vec3(0.3601983994, 0.6358393641, 0.2039065194),
    vec3(0.0230458134, 0.0990275718, 0.6959908464));
const mat3 LMS_TO_REC2020 = mat3(
    vec3(2.1399067, -0.8847358, -0.0485737),
    vec3(-1.2463895, 2.1632309, -0.4545031),
    vec3(0.1064828, -0.2784951, 1.5030768));

vec3 saturateLab(vec3 c, float s) {
    float y = dot(c, LUMA_REC2020);
    if (s == 1.0 || y <= 0.0) return c;
    vec3 lms = pow(max(REC2020_TO_LMS * c, 0.0), vec3(1.0 / 3.0));
    float l = dot(lms, vec3(0.2104542553, 0.7936177850, -0.0040720468)); // OKLab's L; a = b = 0 is l in all three
    vec3 d = lms - l;
    if (s > 1.0) {
        // As saturateByPurity: how far this colour can go before a channel reaches 0 (Newton's steps, from inside) limits the
        // boost, with a soft knee at 80%.
        float a = s - 1.0;
        float far = 1.0 + a / 0.8;
        float t = 1.0;
        for (int i = 0; i < 4; ++i) {
            vec3 q = l + t * d;
            vec3 v = max(LMS_TO_REC2020 * (q * q * q), 0.0);
            vec3 fall = -(LMS_TO_REC2020 * (3.0 * q * q * d));
            vec3 room = mix(vec3(1e6), v / max(fall, 1e-9), step(1e-9, fall));
            t = min(t + min(min(room.r, room.g), room.b), far);
        }
        float headroom = t - 1.0;
        float knee = 0.8 * headroom;
        if (a > knee) {
            float r = max(headroom - knee, 1e-10);
            a = knee + r * (1.0 - exp(-(a - knee) / r));
        }
        s = 1.0 + a;
    }
    vec3 q = l + s * d;
    vec3 o = LMS_TO_REC2020 * (q * q * q);
    o *= y / max(dot(o, LUMA_REC2020), 1e-10);
    // The steps can end a little too far: back towards grey, not cut channel by channel.
    float m = min(min(o.r, o.g), o.b);
    if (m < 0.0) o = y + (o - y) * (y / (y - m));
    return max(o, 0.0);
}

// The very end, for a file asked for in sRGB: the narrowing the sRGB picture always had, after every effect.
vec3 narrowed(vec3 c) {
    return srgbEncode(clamp(compressInto(P3_TO_SRGB * srgbDecode(clamp(c, 0.0, 1.0)), GAMUT_LIMIT_P3_TO_SRGB), 0.0, 1.0));
}
