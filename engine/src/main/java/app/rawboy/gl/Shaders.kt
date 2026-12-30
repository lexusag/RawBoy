package app.rawboy.gl

import app.rawboy.develop.Masks
import app.rawboy.develop.ToneTable

/**
 * The develop pipeline, shared by the on-screen preview and the full-resolution export.
 *
 * Input: linear Rec.2020 scene light (1.0 = sensor clip), as-shot white balance.
 * Order: lens geometry (auto scale, manual + embedded distortion) -> denoise (spatial, linear)
 *        -> skin retouch (mask-guided, edge-aware) -> sharpening + local contrast + high-pass contrast (log-luminance ratios) -> bloom (scattered light)
 *        -> lens gains (vignetting) -> WB re-balance -> exposure -> shadows/highlights (log-luminance gain)
 *        -> purity-limited saturation -> tone mapper: AgX, filmic or sigmoid (log encode, grain, contrast, curve) -> whites/blacks
 *        -> soft gamut compression -> Rec.709 / sRGB encoding -> optional 3D LUT (display-referred, like the film LUTs expect)
 *        -> point curves (Pro's Curves: RGB, then per channel) -> light leaks (Pro, shaders/light_leak.glsl)
 *        -> light effects (Pro, shaders/light_fx.glsl) -> B&W grey of it all (uMonoFx, Camera's B&W mode).
 * RawBoy Camera's photo editor draws with a version of its own ([fragment]'s `editor`), the one Metal builds have (ios/shaders/gen.sh):
 *        the Halation effect (film_halo.glsl) before the lens gains, levels and curves (tone.glsl) after the LUT and the point curves,
 *        and Finish (finish.glsl) last. The apps without it keep the shader they have, and its cost.
 * Film looks: scatter + halation before the lens gains, and the film, grain and print in place of the tone mapper,
 *        blended with the AgX render by Strength: shaders/film_form.glsl (RawBoy's own formation) in every app.
 *
 * AgX constants follow Blender 4 / Filament / three.js (Rec.2020 inset/outset).
 */
internal object Shaders {

    const val VERTEX = ShaderSources.DEVELOP_VERT

    // The GLSL lives in <repo>/shaders (shared with the web build); ShaderSources is generated
    // from it at build time (engine/build.gradle.kts, generateShaderSources).
    private const val DEVELOP = ShaderSources.DEVELOP
    private const val MAIN_BODY = ShaderSources.MAIN_BODY
    private const val FILM_FORM = ShaderSources.FILM_FORM
    private const val LENS_BLUR = ShaderSources.LENS_BLUR
    private const val LIGHT_LEAK = ShaderSources.LIGHT_LEAK
    private const val FILM_LEAK = ShaderSources.FILM_LEAK
    private const val LIGHT_FX = ShaderSources.LIGHT_FX

    /** Rows of [ToneTexture] before Finish's: the photo's own tone, then each mask layer's. */
    const val FINISH_ROW = ToneTable.ROWS * (1 + Masks.MAX_LAYERS)

    /**
     * What the editor's version has besides. wide_color.glsl gives the colour sums the others use; uWide itself stays 0 here (sRGB).
     * Metal reads its tables from textures without a sampler, which GLSL ES 3.00 doesn't have, and Finish's rows lie below the tone's
     * in the same texture: every unit but two is taken.
     */
    private val EDITOR: String by lazy {
        val tables = Regex("""layout\(binding = \d+\) uniform highp texture2D (\w+);""")
        val sources = ShaderSources.WIDE_COLOR + ShaderSources.TONE + "#define uFinishTable uToneTable\n#define FINISH_ROW $FINISH_ROW\n" +
            ShaderSources.FINISH.replace(tables, "") + ShaderSources.CLIP_LOOK
        sources.replace(tables, "uniform highp sampler2D $1;")
    }
    private val HALO: String by lazy {
        ShaderSources.FILM_HALO.replace(Regex("""layout\(binding = \d+\) uniform highp texture2D (\w+);"""), "uniform highp sampler2D $1;")
    }

    private fun header(out: String, editor: Boolean = false, filmHalo: Boolean = false): String = buildString {
        // highp int: fragment shaders default ints to mediump (16-bit on some GPUs),
        // which breaks the 32-bit grain hash.
        append("#version 300 es\nprecision highp float;\nprecision highp int;\nprecision highp sampler2D;\nprecision highp sampler3D;\n")
        append(out)
        if (editor) append("#define RB_WIDE 1\n")
        else if (filmHalo) append("#define RB_FILM_HALO 1\n")
        append(DEVELOP)
        if (editor) append(EDITOR)
        append(FILM_FORM)
        if (editor || filmHalo) append(HALO)
        append(LENS_BLUR)
    }

    /** develop.glsl with its own [main] in place of main_body.glsl (the lens blur's mask pass, BokehTexture). */
    fun fragmentWithMain(main: String): String = header("out vec4 fragColor;\n") + main

    /**
     * [editor]: with the stages of RawBoy Camera's photo editor ([ShaderParams.editor]).
     * [filmHalo]: includes `film_halo.glsl` alone (for live viewfinder extreme halation without the rest of the editor).
     */
    fun fragment(forExport: Boolean, editor: Boolean = false, filmHalo: Boolean = false): String = buildString {
        append(header(if (forExport) "out uvec4 fragColor;\n" else "out vec4 fragColor;\n", editor, filmHalo))
        append(LIGHT_LEAK)
        append(FILM_LEAK)
        append(LIGHT_FX)
        append(MAIN_BODY)
        append("    if (uLutAmount > 0.0) c = clamp(applyLut(c), 0.0, 1.0);\n")
        append("    if (uCurveOn > 0.0) c = applyCurves(c);\n")
        if (editor) {
            append("    if (dot(uToneParts, vec4(1.0)) > 0.0) c = applyTone(c, uToneParts, 0);\n")
            append("    if (uLayerCount > 0) c = applyLayerTones(c, lm);\n")
        }
        append("    if (uLeakCount > 0) c = applyLeaks(c, srcG, outPx);\n")
        append("    if (uFlCount > 0) c = applyFilmLeaks(c, srcG, outPx);\n")
        append("    if (uFxCount > 0) c = applyLightFx(c, srcG, outPx);\n")
        append("    if (uMonoFx > 0.0) c = monoFx(c);\n")
        if (editor) append("    if (dot(abs(uFinishParts), vec4(1.0)) > 0.0) c = applyFinish(c);\n")
        if (forExport) {
            // 16-bit unsigned integer target: exact, core in GLES 3.0, no float-buffer extension needed.
            append("    if (uClipFrame > 0.5) c *= frameMask(srcG);\n")
            append("    fragColor = uvec4(uvec3(c * 65535.0 + 0.5), 65535u);\n")
        } else {
            append("    float fm = uClipFrame > 0.5 ? frameMask(srcG) : 1.0;\n")
            if (editor) {
                // Past the last layer it is the same mask in blue, for what is red itself.
                append("    if (uMaskView > 0) c = mix(c, uMaskView > MAX_LAYERS ? vec3(0.16, 0.42, 1.0) : vec3(1.0, 0.0, 0.0), ")
                append("0.5 * lm[(max(uMaskView, 1) - 1) % MAX_LAYERS]);\n")
            }
            append("    if (uClipWarn > 0.0 && fm >= 1.0) c = ${if (editor) "lookClipWarning" else "clipWarning"}(c);\n")
            append("    fragColor = vec4(c * fm, 1.0);\n")
        }
        append("}\n")
    }
}
