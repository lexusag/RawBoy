package app.rawboy.gl

/**
 * The develop shader without what a live picture doesn't use (viewfinder, video).
 *
 * The one shader has every slider in it and skips what is off as it runs. The skipping itself costs little, but the GPU
 * sets each pixel up for the largest effect in the program (registers, and with them how many pixels it works on at
 * once), whether that effect is on or not. So the live renderers draw with a version of the same source in which the
 * uniforms of everything that is off are constants: the driver's compiler then leaves that code out. The maths that is
 * left is the shader's own, so the picture is the same.
 *
 * One version per combination of the effects a live look can have ([of]); each is kept in [GlProgramCache] like any
 * other program. A picture that uses anything else (masks, leaks, lens corrections...) is drawn by the whole shader.
 */
internal data class LiveShader(
    val film: Film,
    val lut: Boolean,
    val bloom: Boolean,
    val grain: Boolean,
    val colorDenoise: Boolean,
    val liveChroma: Boolean,
    val clarity: Boolean,
    /** Halation gathered per pixel; false where [HalationPrepass] did it, or without any. */
    val haloSum: Boolean,
) {
    enum class Film {
        OFF,
        /** Blended with the tone mapper's picture (Strength below 100). */
        MIXED,
        /** The film alone: no tone mapper. */
        ONLY,
    }

    /** Uniform to GLSL value: what this version has as constants. */
    val constants: Map<String, String>
        get() = buildMap {
            putAll(NEVER_LIVE)
            when (film) {
                Film.OFF -> put("uFilmAmount", "0.0")
                Film.MIXED -> {}
                Film.ONLY -> put("uFilmAmount", "1.0")
            }
            if (!lut) put("uLutAmount", "0.0")
            if (!bloom) put("uBloom", "0.0")
            if (!grain) put("uGrain", "0.0")
            if (!colorDenoise) {
                put("uColorDenoise", "0.0")
                put("uColorDenoiseWide", "0.0")
            }
            if (!liveChroma) put("uLiveChroma", "vec2(0.0)")
            if (!clarity) put("uClarity", "0.0")
            if (!haloSum) put("uHaloPre", "1.0")
        }

    fun source(): String = withConstants(Shaders.fragment(forExport = false), constants)

    companion object {
        /** The version that draws [p], or null when only the whole shader can. [haloPre]: as [DevelopProgram.setHaloPre]. */
        fun of(p: ShaderParams, haloPre: Boolean): LiveShader? {
            if (needsWhole(p)) return null
            val film = when {
                p.film == null || p.filmAmount <= 0f -> Film.OFF
                p.filmAmount < 1f -> Film.MIXED
                else -> Film.ONLY
            }
            return LiveShader(
                film = film,
                lut = p.lut != null && p.lutAmount > 0f,
                bloom = p.bloom > 0f,
                // The tone mapper's grain; the film has its own.
                grain = film != Film.ONLY && p.grain > 0f,
                colorDenoise = p.colorDenoise > 0f,
                liveChroma = p.liveChroma > 0f,
                clarity = p.highpassContrast != 0f,
                haloSum = film != Film.OFF && p.halation > 0f && !haloPre,
            )
        }

        /** Whether [p] has anything on that [NEVER_LIVE] leaves out. */
        private fun needsWhole(p: ShaderParams): Boolean {
            val l = p.lens
            return p.toneMapper != 0 || p.displaySource > 0f || p.denoise > 0f || p.sharpening > 0f || p.localContrast != 0f ||
                p.skinRetouch > 0f || p.skinFix != 0f || p.checkView != 0 || p.anamorphic > 0f || p.curve != null ||
                p.layers.count > 0 || p.leaks.count > 0 || p.filmLeaks.count > 0 || p.fx.count > 0 ||
                p.bokehSource != null || p.depthBlurPx > 0f ||
                l.warp != null || l.vignette != null || l.undoShading || l.fisheyeT != 0.0 || l.clipFrame || l.fillOutside ||
                l.caScaleRed != 1.0 || l.caScaleBlue != 1.0
        }

        /** Effects no live picture has. */
        private val NEVER_LIVE = mapOf(
            "uToneMapper" to "0",
            "uDisplaySource" to "0.0",
            "uDenoise" to "0.0",
            "uDenoiseWide" to "0.0",
            "uDenoisePre" to "0.0",
            "uSharpen" to "0.0",
            "uLocalContrast" to "0.0",
            "uRetouch" to "0.0",
            "uSkinFix" to "0.0",
            "uAnamorphic" to "0.0",
            "uCurveOn" to "0.0",
            "uClipWarn" to "0.0",
            "uLayerCount" to "0",
            "uMaskView" to "0",
            "uLayerColor" to "vec4[MAX_LAYERS](vec4(0.0), vec4(0.0), vec4(0.0), vec4(0.0))",
            "uLayerRetouch" to "float[MAX_LAYERS](0.0, 0.0, 0.0, 0.0)",
            "uBokehScale" to "0.0",
            "uDepthBlur" to "vec4(0.0)",
            "uLeakCount" to "0",
            "uFlCount" to "0",
            "uFxCount" to "0",
            "uFisheyeT" to "0.0",
            "uClipFrame" to "0.0",
            "uFillOutside" to "0.0",
            "uWarpOn" to "0.0",
            "uWarpPlanes" to "1.0",
            "uCaShift" to "vec2(0.0)",
            "uVigOn" to "0.0",
            "uShadingUndo" to "0.0",
        )

        /** [source] with the declarations of [constants]' uniforms turned into constants. */
        fun withConstants(source: String, constants: Map<String, String>): String {
            val left = constants.toMutableMap()
            val out = DECLARATION.replace(source) { m ->
                val (type, name, array) = m.destructured
                left.remove(name)?.let { "const $type $name$array = $it;" } ?: m.value
            }
            check(left.isEmpty()) { "not in the shader: ${left.keys}" }
            return out
        }

        private val DECLARATION = Regex("""(?m)^uniform\s+(?:highp\s+)?(\w+)\s+(\w+)(\[[^]]*])?\s*;""")
    }
}

/** The develop programs of one live renderer: the smallest one for each picture, made when it is first asked for. */
internal class LivePrograms {
    private val programs = HashMap<LiveShader?, DevelopProgram>()

    fun of(p: ShaderParams, haloPre: Boolean): DevelopProgram {
        val shader = LiveShader.of(p, haloPre)
        return programs[shader] ?: make(shader).also { programs[shader] = it }
    }

    private fun make(shader: LiveShader?): DevelopProgram {
        val start = System.nanoTime()
        val program = DevelopProgram(forExport = false, fragment = shader?.source() ?: Shaders.fragment(forExport = false))
        android.util.Log.i("RawBoyShader", "${shader ?: "whole"}: ${(System.nanoTime() - start) / 1_000_000} ms")
        return program
    }

    fun release() {
        programs.values.forEach { it.release() }
        programs.clear()
    }
}
