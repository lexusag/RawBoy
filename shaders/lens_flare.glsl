// Lens flares (see web/src/engine/develop/LensFlares.ts): the light a lens scatters when a lamp or the sun shines into
// it, laid over the finished, display-encoded picture after the film leaks (film_leak.glsl) and before the light effects.
// Assembled after light_leak.glsl, whose leakHash/leakNoise it reuses.
//
// Each flare is drawn from its light: a position in image pixels, a direction (where its ghosts, streak or rays go) and
// a size, in a frame of its own (d: 1 = the size, x along the direction). Analytic and in image pixels, so it is the same
// in the preview, at 100% and in an export's tiles, and follows crop, rotation and lens corrections. Exposed in per
// channel like the film leaks (1 - (1 - c) e^-L), so strong light burns to white and the photo stays under weak light.
// Every uniform is "off" at 0, so programs that don't bind them render as before.
#define MAX_FLARES 4
uniform int uLfCount;
uniform vec4 uLfAt[MAX_FLARES];   // light.xy (image px), 1/size (1/image px), type
uniform vec4 uLfForm[MAX_FLARES]; // cos, sin of the direction, seed 0..1, softness 0..1
uniform vec4 uLfTint[MAX_FLARES]; // the chosen colour (rgb), how far the flare's own colours go to it 0..1
uniform vec4 uLfLook[MAX_FLARES]; // light (exposure, 1 = as designed), unused, unused, unused

const int LF_STAR = 0;
const int LF_GHOSTS = 1;
const int LF_HOOP = 2;
const int LF_VEIL = 3;
const int LF_STREAK = 4;
const int LF_RAINBOW = 5;
const int LF_APERTURE = 6;
const int LF_ORBS = 7;
const int LF_BALL = 8;
const int LF_CRESCENTS = 9;
const int LF_DOTS = 10;
const int LF_RAYS = 11;
const float LF_PI = 3.14159265;

float lfHash(float n, float seed) {
    return leakHash(vec2(n * 1.37 + 0.5, seed * 289.0 + 3.7));
}
// Smooth noise round a circle: a in radians, n bumps per turn.
float lfAround(float a, float n, float seed) {
    float x = (a / (2.0 * LF_PI) + 0.5) * n;
    float i = floor(x);
    return mix(lfHash(mod(i, n), seed), lfHash(mod(i + 1.0, n), seed), smoothstep(0.0, 1.0, x - i));
}
// Spectrum: 0 red .. 0.75 blue.
vec3 lfHue(float t) {
    return clamp(vec3(1.5 - abs(4.0 * t - 1.0), 1.5 - abs(4.0 * t - 2.0), 1.5 - abs(4.0 * t - 3.0)), 0.0, 1.0);
}
// Distance from the middle of a regular n-gon, 1 on its sides when its inradius is 1.
float lfBlades(vec2 p, float n, float turn) {
    float s = 2.0 * LF_PI / n;
    return length(p) * cos(mod(atan(p.y, p.x + 1e-7) + turn, s) - 0.5 * s);
}

// The light flare i throws on image pixel p, per channel, >= 0.
vec3 lfLight(int i, vec2 p) {
    vec4 at = uLfAt[i];
    vec4 form = uLfForm[i];
    int type = int(at.w + 0.5);
    float seed = form.z;
    float soft = form.w;
    vec2 q = (p - at.xy) * at.z;
    vec2 d = vec2(form.x * q.x + form.y * q.y, -form.y * q.x + form.x * q.y);
    float r = length(d);
    // Beyond this nothing of any flare is left (a streak and a veil reach furthest).
    if (r > 6.0) return vec3(0.0);
    float a = atan(d.y, d.x + 1e-7); // 0 = along the direction
    vec3 warm = vec3(1.0, 0.72, 0.38);
    float core = 0.9 * exp(-r * r / 0.0012) + 0.10 * exp(-r / 0.07); // the light itself, blown out
    float edge = mix(0.02, 0.3, soft);                              // how soft a disc's rim is
    vec3 L = vec3(0.0);
    if (type == LF_STAR) {
        // Sun star: rays off the closed aperture's blades.
        float n = 5.0 + floor(5.0 * lfHash(1.0, seed));
        float k = 0.0;
        for (int j = 0; j < 9; ++j) {
            if (float(j) >= n) break;
            float b = float(j) * LF_PI / n;
            float x = abs(dot(d, vec2(-sin(b), cos(b))));
            float y = abs(dot(d, vec2(cos(b), sin(b))));
            k += exp(-x / ((0.0012 + 0.004 * exp(-y / 0.1)) * mix(0.6, 4.0, soft))) * exp(-y / (0.13 + 0.05 * lfHash(float(j) + 5.0, seed)));
        }
        L = vec3(1.0, 0.93, 0.82) * (k * 3.0 + core * 5.0);
    } else if (type == LF_GHOSTS) {
        // A chain of iris-shaped ghosts through the frame's middle.
        L = warm * core * 3.0;
        float blades = 5.0 + floor(4.0 * lfHash(2.0, seed));
        for (int j = 0; j < 9; ++j) {
            float f = float(j);
            float c = 0.16 + f * 0.12 + 0.05 * lfHash(f + 31.0, seed);
            float z = 0.018 + 0.07 * lfHash(f + 3.0, seed);
            float g = lfBlades(d - vec2(c, 0.0), blades, 0.3 + seed * 6.0) / z;
            L += lfHue(lfHash(f + 11.0, seed) * 0.75) * vec3(1.0, 0.9, 0.9) * (1.0 - smoothstep(1.0 - edge * 2.0, 1.0, g))
               * (0.35 + 0.55 * smoothstep(0.5, 1.0, g)) * (0.35 + 0.5 * lfHash(f + 19.0, seed));
        }
    } else if (type == LF_HOOP) {
        // Hoop: a thin rainbow ring thrown away from the light, broken in places.
        vec2 c = d - vec2(0.43, 0.0);
        float g = length(c);
        float w = mix(0.005, 0.03, soft);
        for (int ch = 0; ch < 3; ++ch) L[ch] = 1.1 * exp(-pow((g - 0.33 - 0.008 * float(ch)) / w, 2.0));
        L *= 0.45 + 0.6 * lfAround(atan(c.y, c.x + 1e-7), 16.0, seed);
        L += warm * core * 3.0;
    } else if (type == LF_VEIL) {
        // Veiling glare: warm haze that lifts the blacks around the light.
        L = vec3(1.0, 0.82, 0.62) * (1.6 * exp(-r / mix(0.22, 0.5, soft)) + 0.22 * exp(-r / 1.2)) + core * 3.0;
    } else if (type == LF_STREAK) {
        // An anamorphic streak, at any angle.
        float w = mix(0.003, 0.018, soft);
        L = vec3(0.25, 0.55, 1.0) * (3.2 * exp(-abs(d.y) / w) * exp(-abs(d.x) / 0.45) + 0.5 * exp(-abs(d.y) / (w * 5.0)) * exp(-abs(d.x) / 0.3))
          + vec3(0.8, 0.9, 1.0) * core * 4.0;
    } else if (type == LF_RAINBOW) {
        // Rainbow arc: a piece of a spectrum ring round the light.
        float t = (r - 0.42) / mix(0.06, 0.18, soft);
        L = lfHue(clamp(t, 0.0, 1.0) * 0.75) * smoothstep(0.0, 0.12, t) * (1.0 - smoothstep(0.85, 1.0, t)) * 1.1
          * (1.0 - smoothstep(0.2, 1.5, abs(a)));
        L += warm * core * 3.0;
    } else if (type == LF_APERTURE) {
        // One large ghost of the iris, green and magenta from the coating.
        float g = lfBlades(d - vec2(0.54, 0.0), 5.0 + floor(4.0 * lfHash(2.0, seed)), seed * 6.0) / 0.26;
        L = vec3(0.55, 1.0, 0.75) * (1.0 - smoothstep(1.0 - edge * 1.5, 1.0, g)) * (0.75 + 0.9 * smoothstep(0.6, 1.0, g))
          + vec3(1.0, 0.45, 0.8) * exp(-pow((g - 0.98) / mix(0.02, 0.12, soft), 2.0)) * 0.9;
        L += warm * core * 3.0;
    } else if (type == LF_ORBS) {
        // Dust and drops on the front lens, lit from the side: discs of light around it.
        for (int j = 0; j < 40; ++j) {
            float f = float(j);
            float ang = 2.0 * LF_PI * lfHash(f, seed);
            float dist = 0.75 * sqrt(lfHash(f + 50.0, seed));
            float z = 0.015 + 0.055 * lfHash(f + 90.0, seed);
            vec2 c = d - dist * vec2(cos(ang), sin(ang));
            float g = length(c) / z;
            if (g > 1.0) continue;
            L += mix(warm, vec3(0.7, 0.9, 1.0), lfHash(f + 130.0, seed)) * (1.0 - smoothstep(1.0 - edge * 2.0, 1.0, g))
               * (0.4 + 0.6 * smoothstep(0.6, 0.95, g)) * 1.7 * exp(-dist / 0.4) * (0.3 + lfHash(f + 170.0, seed));
        }
        L += warm * core * 3.0;
    } else if (type == LF_BALL) {
        // Sun ball: a blown-out disc bleeding orange, then red.
        float s2 = mix(0.007, 0.02, soft);
        L = vec3(1.0, 0.62, 0.25) * (9.0 * exp(-r * r / s2) + 1.6 * exp(-r / 0.16)) + vec3(1.0, 0.25, 0.1) * 0.6 * exp(-r / 0.4);
    } else if (type == LF_CRESCENTS) {
        // Crescents: ghosts cut off by the lens barrel, growing along the chain.
        for (int j = 0; j < 4; ++j) {
            float f = float(j);
            float z = 0.09 + 0.05 * f + 0.03 * lfHash(f + 7.0, seed);
            vec2 c = d - vec2(0.52 + f * 0.16, 0.0);
            float m = length(c) / z;
            float n = length(c + vec2(z * 0.35, 0.0)) / z;
            L += mix(vec3(0.3, 0.8, 1.0), vec3(1.0, 0.5, 0.25), fract(f / 3.0 * 0.99 + seed)) * (1.0 - smoothstep(1.0 - edge, 1.0, m)) * smoothstep(0.75, 1.15, n) * 1.2;
        }
        L += warm * core * 3.0;
    } else if (type == LF_DOTS) {
        // Sensor dots: light bouncing between the sensor and the lens, a grid of red and green points.
        vec2 c = fract(d / 0.045 + 0.5) - 0.5;
        vec2 e = fract(d / 0.045) - 0.5;
        float k = mix(1.4, 0.6, soft);
        L = vec3(1.0, 0.12, 0.18) * exp(-dot(c, c) * k / 0.012) * 2.0 * exp(-r / 0.22) + vec3(0.2, 1.0, 0.3) * exp(-dot(e, e) * k / 0.006) * 0.6 * exp(-r / 0.15);
        L += warm * core * 4.0;
    } else {
        // Light rays fanning out from the light along the direction.
        float n = lfAround(a, 56.0, seed);
        float ray = 0.3 + 1.6 * n * n * lfAround(a, 145.0, seed + 0.37);
        float fan = mix(0.12, 1.0, 1.0 - smoothstep(0.3, 1.35, abs(a)));
        L = vec3(1.0, 0.8, 0.5) * mix(ray, 0.65, soft * 0.7) * fan * 1.9 * exp(-r / 0.5) + warm * core * 4.0;
    }
    float most = max(L.r, max(L.g, L.b));
    L = mix(L, uLfTint[i].rgb * most, uLfTint[i].a);
    // Rows of nothing at the far end instead of a faint cut-off.
    return max(L, 0.0) * uLfLook[i].x * (1.0 - smoothstep(4.0, 6.0, r));
}

// All flares exposed into display colour c at image pixel p.
vec3 lfExpose(vec3 c, vec2 p) {
    for (int i = 0; i < MAX_FLARES; ++i) {
        if (i >= uLfCount) break;
        vec3 L = lfLight(i, p);
        c = 1.0 - (1.0 - c) * exp(-L * 1.6 - max(L.r, max(L.g, L.b)) * 0.05);
    }
    return c;
}

vec3 applyFlares(vec3 c, vec2 p, vec2 fullPx) {
    vec3 before = c;
    float footprint = max(max(fwidth(fullPx.x), fwidth(fullPx.y)), 1.0);
    c = lfExpose(c, p);
    vec3 diff = c - before;
    float changed = max(diff.r, max(diff.g, diff.b));
    if (changed > 0.0) {
        // A wide glow over a dark, smooth picture would band in 8 bits: a level of dither, then the develop's grain back.
        c += (leakHash(floor(fullPx) + 0.5) - 0.5) / 255.0 * clamp(changed * 40.0, 0.0, 1.0);
        if (uGrain > 0.0) {
            c += grainNoise(fullPx, (c.r + c.g + c.b) * (1.0 / 3.0)) * (uGrain * 0.03 * min(1.0, uGrainSize / footprint) * clamp(changed * 3.0, 0.0, 1.0));
        }
    }
    return clamp(c, 0.0, 1.0);
}
