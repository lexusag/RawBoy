
// Film image formation for every app (Auto, Pro, Camera, web): a negative -> print model with RawBoy's
// own grain, halation and scatter. Assembled after develop.glsl; its entry points are filmOptics() and applyFilm().
//
// Written from the physics, not from spektrafilm's code:
// - Formation: spektrafilm's baked 2-LUT bundles (luts/spektrafilm, CC BY-SA 4.0): Apple Log (BT.2020) in ->
//   normalised film CMY density -> sRGB print. Apple Log as published in Apple's "Apple Log Profile" white paper.
// - Grain: Selwyn's law (sigma_D * sqrt(area) is constant), scaled from the stock's RMS granularity (datasheet sigma
//   of density through a 48 um aperture) to the pixel's area on a 36 mm frame; per-layer density dependence from
//   binomial grain occupancy, sigma^2 ~ D (1 - D / Dsat) (the Boolean model, Newson et al. 2017).
// - Halation: light reflected at the back of the base returns at up to the critical angle, a disc of radius
//   ~2 t tan(theta_c) around its source (t = base thickness); reaches the red-sensitive layer (nearest the base) most.
// - Scatter: a short per-layer blur of light inside the emulsion.
// Sizes are micrometres on a 36 mm frame, so preview and export match at any resolution.

uniform highp sampler3D uFilmLut;   // Apple Log -> normalised CMY density
uniform highp sampler3D uPrintLut;  // normalised CMY density -> sRGB
uniform float uFilmLutSize;
uniform float uPrintLutSize;
uniform vec3 uFilmDMin;             // density wire: D = code * (max - min) + min
uniform vec3 uFilmDMax;
uniform float uFilmUmPerPx;         // micrometres of film per full-resolution pixel; 0 = no film
uniform float uFilmGrain;           // 0 = off, 1 = the stock's granularity
uniform float uRenderScale;         // output pixels per full-resolution pixel: 1.5 in a film scan export, else 1 (0 = unset)
uniform vec3 uFormGrainRms;         // per layer (C, M, Y): RMS granularity at net density 1, 48 um aperture
uniform vec3 uFormHalation;         // per channel: fraction of light returned by the base (x amount); 0 = off
uniform float uFormHaloUm;          // halation disc radius
uniform vec3 uFormScatter;          // per channel: scattered fraction (x amount); 0 = off
uniform float uFormScatterUm;       // scatter distance
uniform float uHaloPre;             // 1 = uBloomHalo already holds the halation, gathered at its texel centres (HalationPrepass)

// Apple Log (Apple Log Profile white paper, 2023).
vec3 appleLogEncode(vec3 x) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
    vec3 lo = C * (x - R0) * (x - R0);
    vec3 hi = G * log2(max(x, RT) + B) + BETA;
    return mix(mix(vec3(0.0), lo, step(vec3(R0), x)), hi, step(vec3(RT), x));
}

vec3 sampleNodes(highp sampler3D lut, float size, vec3 c) {
    return texture(lut, clamp(c, 0.0, 1.0) * ((size - 1.0) / size) + 0.5 / size).rgb;
}

// Halation and scatter on scene-linear light, before the lens gains (the film sees light after the lens).
vec3 filmOptics(vec3 x, vec2 uvG, vec2 imagePx) {
    if (uFilmUmPerPx <= 0.0) return x;
    // Scatter: four diagonal taps at the scatter distance (bilinear, so ~a small disc), as a difference to the
    // centre so denoise and the other effects already in x are kept.
    float rTex = uFormScatterUm / uFilmUmPerPx * uPixelScale;
    if (rTex > 0.25 && dot(uFormScatter, uFormScatter) > 0.0) {
        vec2 o = rTex * uTexel * 0.7071;
        vec3 centre = texture(uImage, uvG).rgb;
        vec3 ring = 0.25 * (texture(uImage, uvG + o).rgb + texture(uImage, uvG - o).rgb
                + texture(uImage, uvG + vec2(o.x, -o.y)).rgb + texture(uImage, uvG + vec2(-o.x, o.y)).rgb);
        x += uFormScatter * (ring - centre);
    }
    // Halation: the disc, as a Gaussian of half its radius, from a ~512 px copy (no copy: texel 1, skip). The
    // highlight-boosted bloom copy when there is one: light sources sit far above the sensor clip, and only they
    // halate visibly. Like bloom, only the highlights at the current exposure (bloomKnee) send light back: they give
    // up uFormHalation of it, and it returns spread around them, so midtones stay clean and an underexposed raw
    // pushed with Exposure halates like one shot brighter.
    bool boosted = uBloomHaloTexel.x < 1.0;
    vec2 texel = boosted ? uBloomHaloTexel : uBaseTexel;
    if (boosted && uHaloPre > 0.5 && dot(uFormHalation, uFormHalation) > 0.0) {
        // The live renderers (viewfinder, RAW video) evaluate the sum below once per frame on a grid of twice the
        // copy's resolution (gl/HalationPrepass.kt): one bilinear tap here instead of the 9 x 9 read per pixel.
        vec3 halo = texture(uBloomHalo, imagePx / uImageSize).rgb;
        vec3 lit = scatterLight(x);
        x += uFormHalation * (halo - bloomKnee(lit, uExposure) * lit);
    } else if (uHaloPre < 0.5 && texel.x < 1.0 && dot(uFormHalation, uFormHalation) > 0.0) {
        float copyPerPx = 1.0 / (texel.x * uImageSize.x);
        float sigma = 0.5 * uFormHaloUm / uFilmUmPerPx * copyPerPx; // copy pixels, ~1.6 for any image
        // The disc is only a few copy texels wide, so it is summed over the copy's texels themselves, each weighed
        // by a smooth function of its exact distance from this pixel: interpolated taps (bilinear, even B-spline
        // ones spaced over a texel apart) drew the coarse texels as a checkered square around small lights. The
        // window falls smoothly to zero at its rim, so texels enter and leave the sum without steps. 1/6 adds what
        // the bilinear taps used to blur.
        float s2 = sigma * sigma + 1.0 / 6.0;
        float rim2 = min(6.25 * s2, 12.25); // 2.5 sigma, at most the 3.5 texels the 9 x 9 read reaches all round
        vec2 st = imagePx / uImageSize / texel - 0.5; // in texels, centres on whole numbers
        vec2 t0 = floor(st + 0.5); // the nearest texel
        vec3 halo = vec3(0.0);
        float wsum = 0.0;
        for (int j = -4; j <= 4; ++j) {
            for (int i = -4; i <= 4; ++i) {
                vec2 d = t0 + vec2(i, j) - st;
                float r2 = dot(d, d);
                float rim = max(1.0 - r2 / rim2, 0.0);
                if (rim <= 0.0) continue;
                float w = exp(-0.5 * r2 / s2) * rim * rim;
                vec2 at = (t0 + vec2(i, j) + 0.5) * texel;
                vec3 c = boosted ? texture(uBloomHalo, at).rgb : texture(uBase, at).rgb;
                halo += w * bloomKnee(c, uExposure) * c;
                wsum += w;
            }
        }
        vec3 lit = scatterLight(x); // a display source's white sky is no lamp (develop.glsl)
        x += uFormHalation * (halo / wsum - bloomKnee(lit, uExposure) * lit);
    }
    return x;
}

// Unit Gaussian per channel at a full-resolution pixel (Box-Muller on the shared pcg hash).
vec3 gaussPx(ivec2 p) {
    uint fs = uint(uGrainFrame) * 0x9e3779b1u; // 0 for photos; the video frame counter moves the grain
    vec3 u1 = max(unitHash(p, 0x6b43u + fs), 1e-7);
    vec3 u2 = unitHash(p, 0x1f35u + fs);
    return sqrt(-2.0 * log(u1)) * cos(6.2831853 * u2);
}

// Grain in film density. Dye clouds are a little larger than a grain: a pixel and half its four neighbours.
vec3 formGrain(vec3 d, vec2 fullPx) {
    // A film scan export renders finer than the photo's pixels: one grain sample per output pixel, on the finer pitch.
    float k = max(uRenderScale, 1.0);
    ivec2 p = ivec2(floor(fullPx * k));
    // Where one output pixel covers several film pixels (fit view, video), show their average.
    float footprint = max(max(fwidth(fullPx.x), fwidth(fullPx.y)), 1.0);
    vec3 n;
    if (footprint * k >= 2.0) {
        // Output pixels 2+ film pixels apart barely share a dye cloud, so the cloud sum below is just a Gaussian per
        // pixel: one sample at its standard deviation gives the same grain for a fifth of the hashing (RAW video, fit
        // view). sqrt(2) * 0.57735: the sum below has variance 2, scaled to std 0.8165.
        n = gaussPx(p) * 0.81650;
    } else {
        n = gaussPx(p) + 0.5 * (gaussPx(p + ivec2(1, 0)) + gaussPx(p - ivec2(1, 0))
                + gaussPx(p + ivec2(0, 1)) + gaussPx(p - ivec2(0, 1)));
        // 1 / sqrt(3), not 1 / sqrt(1 + 4 * 0.25): std 0.8165. formation.json's grain RMS was fitted with it.
        n *= 0.57735;
    }
    // Selwyn: sigma at this pixel's area, from sigma through the 48 um aperture (area pi 24^2 um^2).
    float area = uFilmUmPerPx * uFilmUmPerPx / (k * k);
    vec3 sigma = uFormGrainRms * sqrt(1809.56 / area);
    // Density dependence, normalised to 1 at net density 1 (where granularity is quoted).
    vec3 dSat = max(uFilmDMax, 1.2);
    vec3 dn = max(d, 0.0) + 0.05;
    vec3 occ = dn * max(1.0 - dn / dSat, 0.0) / (1.0 - 1.0 / dSat);
    return n * sigma * sqrt(occ) * (uFilmGrain / footprint);
}

// Scene light (white balanced, exposed: 0.18 = middle grey) -> negative -> print, display-encoded sRGB.
vec3 applyFilm(vec3 c, vec2 fullPx, float contrast) {
    // Contrast as a slope in log exposure around middle grey, like the tone mappers'.
    float y = max(dot(c, LUMA_REC2020), 1e-8);
    c *= pow(y / 0.18, contrast - 1.0);
    vec3 span = uFilmDMax - uFilmDMin;
    vec3 d = sampleNodes(uFilmLut, uFilmLutSize, appleLogEncode(c)) * span + uFilmDMin;
    if (uFilmGrain > 0.0) d += formGrain(d, fullPx);
    return sampleNodes(uPrintLut, uPrintLutSize, (d - uFilmDMin) / span);
}
