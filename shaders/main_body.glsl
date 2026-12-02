// Visual check aids encoded in negative uMaskView (preview only, zero extra uniforms/textures):
//   -1: skin mask overlay;  -2: tone/blotch check (high-contrast B&W);  -3: chroma/redness check;
//   -10..-110: Visualize Spots (dust & blemish high-pass relief, sensitivity = (-mode - 10) / 100).
vec3 retouchCheckView(vec3 c, vec2 uvG, vec2 srcG, int mode) {
    if (mode == -1) {
        float sm = texture(uSkinMask, srcG / uImageSize).r;
        return mix(c, vec3(1.0, 0.25, 0.35), 0.55 * sm);
    }
    if (mode == -2) {
        float y = dot(c, vec3(0.2126, 0.7152, 0.0722));
        float hc = clamp((y - 0.48) * 2.0 + 0.5, 0.0, 1.0);
        return vec3(hc);
    }
    if (mode == -3) {
        float y = dot(c, vec3(0.2126, 0.7152, 0.0722));
        return clamp(vec3(0.5) + (c - vec3(y)) * 3.8, 0.0, 1.0);
    }
    if (mode <= -10) {
        float sens = clamp(float(-mode - 10) / 100.0, 0.0, 1.0);
        float l0 = log2(max(dot(texture(uImage, uvG).rgb, LUMA_REC2020), 1e-5));
        float sum1 = 0.0;
        float sum2 = 0.0;
        vec2 t1 = uTexel * 1.5;
        vec2 t2 = uTexel * 4.0;
        for (int j = -1; j <= 1; ++j) {
            for (int i = -1; i <= 1; ++i) {
                vec2 o = vec2(float(i), float(j));
                sum1 += log2(max(dot(texture(uImage, uvG + o * t1).rgb, LUMA_REC2020), 1e-5));
                sum2 += log2(max(dot(texture(uImage, uvG + o * t2).rgb, LUMA_REC2020), 1e-5));
            }
        }
        float d1 = abs(l0 - sum1 / 9.0);
        float d2 = abs(l0 - sum2 / 9.0);
        float edge = max(d1, d2 * 0.85);
        float gain = mix(5.0, 48.0, sens * sens);
        float v = smoothstep(0.02, 0.65, edge * gain);
        return vec3(v);
    }
    return c;
}

void main() {
    vec2 outPx = uOutOrigin + vUv * uOutSpan;
    vec3 imgH = uOutToImage * vec3(outPx, 1.0); // projective with a perspective correction, else z = 1
    vec2 sQ = toSensor(lensPre(imgH.xy / imgH.z));
    bool perPlane = uWarpOn > 0.5 && uWarpPlanes > 2.5;
    vec2 sG = uWarpOn > 0.5 ? warpPlane(sQ, perPlane ? 1 : 0) : sQ;
    vec2 srcG = fromSensor(sG);
    vec2 uvG = (srcG - uInOrigin) / uInSpan;
    vec3 base = texture(uImage, uvG).rgb;
    vec3 x = base;
    if (uDenoise > 0.0 || uColorDenoise > 0.0) x = denoise(uvG, srcG, x, colorNoiseScale(sG));
    if (uFillOutside > 0.5) x = mix(fillColour(srcG), x, frameMask(srcG));
    if (perPlane || uCaShift != vec2(0.0)) {
        // Lateral chromatic aberration: shift R and B to their own warped positions (the profile's per-plane warp),
        // then by the manual Red/Cyan and Blue/Yellow scales.
        vec2 srcR = perPlane ? fromSensor(warpPlane(sQ, 0)) : srcG;
        vec2 srcB = perPlane ? fromSensor(warpPlane(sQ, 2)) : srcG;
        vec2 uvR = (caPlane(srcR, uCaShift.x) - uInOrigin) / uInSpan;
        vec2 uvB = (caPlane(srcB, uCaShift.y) - uInOrigin) / uInSpan;
        x.r += texture(uImage, uvR).r - base.r;
        x.b += texture(uImage, uvB).b - base.b;
    }
    // Local contrast and sharpening work on the image as decoded, before lens gains,
    // so the centre pixel and its neighbourhood are compared like for like.
    float lm[MAX_LAYERS];
    float clarity = uClarity;
    float skinFix = uSkinFix;
    for (int i = 0; i < MAX_LAYERS; ++i) {
        lm[i] = i < uLayerCount ? layerMask(i, srcG) : 0.0;
        clarity += lm[i] * uLayerColor[i].y;
        skinFix += lm[i] * uLayerRetouch[i];
    }
    // Portrait retouch: per-channel gains (log2) the CPU worked out on the preview (PortraitRetouch), packed in the
    // skin texture's g, b, a; the global slider and the mask layers' sliders add up (layers by their mask weight).
    if (skinFix != 0.0) x *= exp2(texture(uSkinMask, srcG / uImageSize).gba * min(skinFix, 2.5));
    if (uRetouch > 0.0) x = retouchSkin(uvG, srcG, x);
    float g = 1.0;
    if (uSharpen > 0.0) g *= sharpenGain(uvG);
    if (uLocalContrast != 0.0) g *= localContrastGain(uvG, uLocalContrast);
    clarity = clamp(clarity, -1.0, 1.0);
    if (clarity != 0.0) g *= clarityGain(lum(x), srcG, clarity);
    x *= g;
    if (uBokehScale > 0.0) {
        // Lens blur: the disc-blurred image (no sharpening or clarity) where the masks or depth map ask for it.
        float t = bokehFade(bokehRadius(lm, srcG, base) * uBokehScale);
        if (t > 0.0) {
            vec4 b = textureBSpline4(uBokeh, srcG / uImageSize, uBokehTexel);
            if (b.a > 1e-3) x = mix(x, b.rgb / b.a, t);
        }
    }
    if (uBloom > 0.0) x = bloom(x, uvG, srcG);
    if (uAnamorphic > 0.0) x = anamorphicFlare(x, srcG);
    if (uFilmAmount > 0.0) x = filmOptics(x, uvG, srcG);
    x *= lensGain(sG, srcG);
    vec3 c = develop(max(x, 0.0), outPx, lm);
    if (uMaskView > 0) c = mix(c, vec3(1.0, 0.0, 0.0), 0.5 * lm[uMaskView - 1]);
    else if (uMaskView < 0) c = retouchCheckView(c, uvG, srcG, uMaskView);
