package app.rawboy.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLExt
import android.opengl.GLES30
import android.util.Log
import java.util.concurrent.Executors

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
    /** [grain] drawn once and kept ([GrainField]). */
    val grainHeld: Boolean = false,
    /** Wide halation effect ([FilmHalo], shaders/film_halo.glsl), gathered on the live copy. */
    val filmHalo: Boolean = false,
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
            put("uBloomPre", "1.0") // every live renderer gathers it ahead
            put("uGrainHeld", if (grainHeld) "1.0" else "0.0")
        }

    fun source(): String = withConstants(Shaders.fragment(forExport = false, filmHalo = filmHalo), constants)

    companion object {
        /** The version that draws [p], or null when only the whole shader can. [holdsGrain]: for a renderer that draws a still grain once. */
        fun of(p: ShaderParams, holdsGrain: Boolean = false): LiveShader? {
            if (needsWhole(p)) return null
            val film = when {
                p.film == null || p.filmAmount <= 0f -> Film.OFF
                p.filmAmount < 1f -> Film.MIXED
                else -> Film.ONLY
            }
            // The tone mapper's grain; the film has its own.
            val grain = film != Film.ONLY && p.grain > 0f
            return LiveShader(
                film = film,
                lut = p.lut != null && p.lutAmount > 0f,
                bloom = p.bloom > 0f,
                grain = grain,
                colorDenoise = p.colorDenoise > 0f,
                liveChroma = p.liveChroma > 0f,
                clarity = p.highpassContrast != 0f,
                haloSum = film != Film.OFF && p.halation > 0f && !HalationPrepass.applies(p),
                grainHeld = grain && holdsGrain && p.stillGrain,
                filmHalo = p.filmHalo[0] > 0f,
            )
        }

        /** Whether [p] has anything on that [NEVER_LIVE] leaves out. */
        private fun needsWhole(p: ShaderParams): Boolean {
            val l = p.lens
            return p.toneMapper != 0 || p.displaySource > 0f || p.denoise > 0f || p.sharpening > 0f || p.localContrast != 0f ||
                p.skinRetouch > 0f || p.skinFix != 0f || p.checkView != 0 || p.anamorphic > 0f || p.curve != null ||
                p.layers.count > 0 || p.leaks.count > 0 || p.filmLeaks.count > 0 || p.fx.count > 0 ||
                p.bokehSource != null || p.depthBlurPx > 0f || p.editor ||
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

/**
 * The develop programs of one live renderer (its GL thread): the smallest one for each picture.
 *
 * Making one takes from a fraction of a second to seconds, once per app version and driver ([GlProgramCache]). The first
 * is made at once, for there is nothing to draw without it. After that a picture that needs a new one waits for it: the
 * look on the screen stays ([drawable]) while [ShaderMaker] makes it on another thread, so the picture never stops.
 */
internal class LivePrograms(
    /** The renderer draws a still picture's grain once ([GrainField]) and binds it where [LiveShader.grainHeld] says so. */
    private val holdsGrain: Boolean = false,
    /** A program that a picture waits for is there (any thread): draw again. */
    private val onReady: () -> Unit = {},
) {
    /** A [LiveShader], or the whole one, which has the wide halation only for a picture with it. */
    private data class Key(val shader: LiveShader?, val halo: Boolean)

    private val programs = HashMap<Key, DevelopProgram>()
    private val making = HashMap<Key, ShaderMaker.Order>()
    private var drawn: ShaderParams? = null

    /** What to draw now: [wanted], or the last picture's params while the program for [wanted] is being made. */
    fun drawable(wanted: ShaderParams): ShaderParams {
        val last = drawn
        // Another picture size (a lens change): the last params don't fit it, so that one is made at once.
        val fits = last != null && last.lens.outputWidth == wanted.lens.outputWidth && last.lens.outputHeight == wanted.lens.outputHeight
        if (last == null || !fits || last === wanted || isReady(keyOf(wanted))) {
            drawn = wanted
            return wanted
        }
        return last
    }

    private fun keyOf(p: ShaderParams): Key {
        val shader = LiveShader.of(p, holdsGrain)
        return Key(shader, shader == null && p.filmHalo[0] > 0f)
    }

    private fun isReady(key: Key): Boolean {
        if (key in programs) return true
        val order = making[key] ?: run {
            // Made in an earlier run: loading it takes a few milliseconds.
            val source = sourceOf(key)
            if (!GlUtil.canCache() || GlUtil.isCached(Shaders.VERTEX, source)) return true
            ShaderMaker.make(Shaders.VERTEX, source, onReady).also { making[key] = it }
        }
        return order.done
    }

    /** The program for [p] (from [drawable]); made here if there is none yet. */
    fun of(p: ShaderParams): DevelopProgram {
        val key = keyOf(p)
        making.remove(key)
        return programs.getOrPut(key) { DevelopProgram(forExport = false, fragment = sourceOf(key)) }
    }

    private fun sourceOf(key: Key) = key.shader?.source() ?: Shaders.fragment(forExport = false, filmHalo = key.halo)

    /** The program for [p] reads its grain from a [GrainField]. */
    fun holdsGrain(p: ShaderParams): Boolean = LiveShader.of(p, holdsGrain)?.grainHeld == true

    fun release() {
        programs.values.forEach { it.release() }
        programs.clear()
        making.clear()
        drawn = null
    }
}

/**
 * Makes programs for [GlProgramCache] on a thread and in a context of its own, which the renderers then load from there.
 * A program made in one context can't be used in another outside its share group, but its stored binary can.
 */
internal object ShaderMaker {
    /** [done] once the program is in the cache, or can't be made here (then whoever needs it makes it). */
    class Order {
        @Volatile
        var done = false
            internal set
    }

    private val thread = Executors.newSingleThreadExecutor { r -> Thread(r, "RawBoy-shaders").apply { isDaemon = true } }

    fun make(vertex: String, fragment: String, onDone: () -> Unit): Order {
        val order = Order()
        thread.execute {
            val start = System.nanoTime()
            val made = runCatching {
                inOwnContext {
                    GLES30.glDeleteProgram(GlUtil.createProgram(vertex, fragment))
                }
            }.onFailure { Log.w(TAG, "a live shader is made on the drawing thread", it) }
            if (made.isSuccess) Log.i(TAG, "live shader made in ${(System.nanoTime() - start) / 1_000_000} ms")
            // The cache writes its files one after the other on a thread of its own: this one's is there when that gets here.
            GlProgramCache.writer.execute {
                order.done = true
                onDone()
            }
        }
        return order
    }

    private fun inOwnContext(block: () -> Unit) {
        val display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        check(EGL14.eglInitialize(display, version, 0, version, 1)) { "eglInitialize failed" }
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        val attributes = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT, EGL14.EGL_NONE,
        )
        check(EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0) && count[0] > 0) { "no pbuffer config" }
        val context = EGL14.eglCreateContext(
            display, configs[0], EGL14.EGL_NO_CONTEXT, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0,
        )
        check(context != EGL14.EGL_NO_CONTEXT) { "eglCreateContext failed" }
        val surface = EGL14.eglCreatePbufferSurface(
            display, configs[0], intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0,
        )
        try {
            check(EGL14.eglMakeCurrent(display, surface, surface, context)) { "eglMakeCurrent failed" }
            block()
        } finally {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (surface != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, surface)
            EGL14.eglDestroyContext(display, context)
        }
    }

    private const val TAG = "RawBoyGl"
}
