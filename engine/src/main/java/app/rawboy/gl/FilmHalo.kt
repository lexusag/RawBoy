package app.rawboy.gl

import android.opengl.GLES30
import android.util.Log
import app.rawboy.retouch.PortraitRetouch.floatToHalf
import app.rawboy.retouch.PortraitRetouch.halfToFloat
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.stream.IntStream
import kotlin.math.ceil
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/**
 * Halation as its own effect ([app.rawboy.develop.DevelopParams.filmHalo], shaders/film_halo.glsl; port of Swift's FilmHalo.swift),
 * worked out for the whole photo ahead of the develop shader, so that the preview, the 100% view and every tile of an export read
 * the same light.
 *
 * From the optics of a film: light that the emulsion scatters into the base is reflected at its back (Fresnel) and returns at
 * r = 2 t tan(angle). Up to the critical angle most of it leaves the film; beyond it all of it comes back. For a base of 125 um and an
 * index of 1.48 the halo is therefore weak close to the light, strongest about 0.24 mm from it on a 36 mm frame, and fades out by
 * 0.9 mm. Three tenths of the light are kept close by (sigma 80 um), which softens the hard ring around a point of light. [SPREAD]
 * is that kernel fitted with three Gaussians, which are quick to blur with.
 *
 * Needs float render targets (GL_EXT_color_buffer_float); without them the effect is off.
 */
internal class FilmHalo(private val quad: FullscreenQuad) {
    private val supported: Boolean = GLES30.glGetString(GLES30.GL_EXTENSIONS).orEmpty().contains("GL_EXT_color_buffer_float")
        .also { if (!it) Log.w("RawBoy", "halation effect off: no GL_EXT_color_buffer_float") }

    private var across = 0
    private var down = 0
    private var source = 0
    private val spread = IntArray(3)
    private var map = 0
    private val framebuffers = IntArray(2)
    private var width = 0
    private var height = 0
    private var uploaded: PreviewImage? = null

    /** The exposure [map] was made for. */
    private var exposure = Float.NaN
    private var lastExtreme = false

    /** The blurred halation map (`uHaloMap`), 0 before the first draw. */
    val texture: Int get() = map

    /** Brings `uHaloMap` up to date for [p] and binds it to [UNIT]; false: nothing to draw. Leaves [framebuffer] bound, the viewport as it was and unit 0 active. */
    fun bind(p: ShaderParams, framebuffer: Int): Boolean {
        val from = p.haloSource
        if (!supported || from == null || p.filmHalo[0] <= 0f) return false
        if (from !== uploaded || p.exposure != exposure || p.extremeHalation != lastExtreme) {
            render(from, p.exposure, p.extremeHalation, framebuffer)
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, map)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        return true
    }

    /**
     * Live renderers (viewfinder): gathers halation directly from the GPU unboosted copy [sourceTexture]
     * ([sourceWidth] x [sourceHeight]) at [gain], lifting highlights near [liveClip] as [source] does,
     * with no CPU readback. Leaves its framebuffer bound and unit 0 active.
     */
    fun drawLive(sourceTexture: Int, sourceWidth: Int, sourceHeight: Int, gain: Float, extreme: Boolean, liveClip: Float): Boolean {
        if (!supported || sourceTexture == 0 || sourceWidth <= 0 || sourceHeight <= 0) return false
        val (tw, th) = targetSize(sourceWidth, sourceHeight, extreme, live = true)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        ensureProgramsAndTargets(tw, th)
        blur(sourceTexture, gain, extreme, liveClip)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        exposure = Float.NaN
        return true
    }

    private fun render(from: PreviewImage, gain: Float, extreme: Boolean, framebuffer: Int) {
        val viewport = IntArray(4).also { GLES30.glGetIntegerv(GLES30.GL_VIEWPORT, it, 0) }
        val unit = IntArray(1).also { GLES30.glGetIntegerv(GLES30.GL_ACTIVE_TEXTURE, it, 0) }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        prepare(from, extreme)
        blur(source, gain, extreme, liveClip = 0f)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glViewport(viewport[0], viewport[1], viewport[2], viewport[3])
        GLES30.glActiveTexture(unit[0])
        exposure = gain
        lastExtreme = extreme
    }

    private fun blur(sourceTexture: Int, gain: Float, extreme: Boolean, liveClip: Float) {
        val spreadSpec = if (extreme) EXTREME_SPREAD else SPREAD
        val u = kernel(FilmTextures.FRAME_WIDTH_UM / max(width, height), spreadSpec)
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glViewport(0, 0, width, height)

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffers[0])
        GLES30.glUseProgram(across)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, sourceTexture)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(across, "uSource"), UNIT)
        GLES30.glUniform1f(GLES30.glGetUniformLocation(across, "uExposure"), gain)
        GLES30.glUniform2f(GLES30.glGetUniformLocation(across, "uOutTexel"), 1f / width, 1f / height)
        GLES30.glUniform4f(
            GLES30.glGetUniformLocation(across, "uMode"),
            if (extreme) EXTREME_CAP else 0f,
            liveClip,
            if (extreme) EXTREME_KNEE_LO else 0.36f,
            if (extreme) EXTREME_KNEE_HI else 1.44f,
        )
        setKernel(across, u)
        quad.draw()

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffers[1])
        GLES30.glUseProgram(down)
        // Two units of the develop shader's own are borrowed; its textures are put back below.
        val borrowed = intArrayOf(UNIT, ToneTexture.UNIT, 0)
        val was = IntArray(3)
        borrowed.forEachIndexed { i, b ->
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + b)
            GLES30.glGetIntegerv(GLES30.GL_TEXTURE_BINDING_2D, was, i)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, spread[i])
            GLES30.glUniform1i(GLES30.glGetUniformLocation(down, "uSpread$i"), b)
        }
        setKernel(down, u)
        GLES30.glUniform3f(GLES30.glGetUniformLocation(down, "uShares"), spreadSpec[0].share, spreadSpec[1].share, spreadSpec[2].share)
        quad.draw()
        borrowed.forEachIndexed { i, b ->
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + b)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, if (b == UNIT) 0 else was[i])
        }
    }

    private fun setKernel(program: Int, u: FloatArray) {
        GLES30.glUniform1i(GLES30.glGetUniformLocation(program, "uReach"), u.size / 3 - 1)
        GLES30.glUniform3fv(GLES30.glGetUniformLocation(program, "uTaps"), u.size / 3, u, 0)
    }

    private fun ensureProgramsAndTargets(tw: Int, th: Int) {
        if (across == 0) {
            across = GlUtil.createProgram(ShaderSources.DENOISE_VERT, ACROSS)
            down = GlUtil.createProgram(ShaderSources.DENOISE_VERT, DOWN)
            GLES30.glGenFramebuffers(2, framebuffers, 0)
            // GL_LINEAR: exact texel centres at 1:1, exact 2x2 box average when extreme halation blurs a source at half its size.
            source = GlUtil.createTexture(GLES30.GL_LINEAR)
            for (i in 0 until 3) spread[i] = GlUtil.createTexture(GLES30.GL_NEAREST)
            map = GlUtil.createTexture(GLES30.GL_NEAREST)
        }
        if (tw != width || th != height) {
            width = tw
            height = th
            for (t in spread + map) {
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, t)
                GLES30.glTexImage2D(
                    GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, width, height, 0, GLES30.GL_RGBA, GLES30.GL_HALF_FLOAT, null as java.nio.Buffer?,
                )
            }
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffers[0])
            val targets = IntArray(3) { GLES30.GL_COLOR_ATTACHMENT0 + it }
            for (i in 0 until 3) GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, targets[i], GLES30.GL_TEXTURE_2D, spread[i], 0)
            GLES30.glDrawBuffers(3, targets, 0)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffers[1])
            GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, targets[0], GLES30.GL_TEXTURE_2D, map, 0)
        }
    }

    private fun prepare(from: PreviewImage, extreme: Boolean) {
        val (tw, th) = targetSize(from.width, from.height, extreme)
        ensureProgramsAndTargets(tw, th)
        if (from !== uploaded) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, source)
            GlUtil.uploadHalfRgb(from.width, from.height, from.pixels)
            uploaded = from
        }
    }

    fun release() {
        if (across == 0) return
        GLES30.glDeleteProgram(across)
        GLES30.glDeleteProgram(down)
        GLES30.glDeleteFramebuffers(2, framebuffers, 0)
        GLES30.glDeleteTextures(5, intArrayOf(source, map, *spread), 0)
        across = 0
    }

    /** One Gaussian of the spread: sigma in micrometres on the film, and its share; the shares add up to 1. */
    class Gaussian(val um: Float, val share: Float)

    companion object {
        /** Develop shader's unit for the map (`uHaloMap`); the wavelet denoise uses it too, but only before the develop's draw. */
        const val UNIT = 11

        /** Long side of the copy the light is taken from. */
        const val SOURCE_MAX_DIMENSION = 1024

        /**
         * Long side of the blurred map for [EXTREME_SPREAD]: at 512 px (`70.3 um/texel`) the widest 720 um Gaussian's 3-sigma
         * tail (`2160 um`, ~6% of the frame) fits inside [MAX_TAPS] without clipping.
         */
        const val EXTREME_MAX_DIMENSION = 512

        /** The viewfinder's [EXTREME_SPREAD] map: half that, about an eighth of the work each frame; the glow is wide enough not to show it. */
        const val EXTREME_LIVE_MAX_DIMENSION = 256

        val SPREAD = listOf(Gaussian(80f, 0.556f), Gaussian(110f, -0.68f), Gaussian(230f, 1.124f))

        /**
         * Extreme halation spread (Android Camera FX): intense inner orange-peach core (160 um) transitioning smoothly into
         * a wide, saturated crimson-red outer aura (380 + 720 um, reaching ~2.1 mm / ~6% of the long side on a 36 mm frame).
         */
        val EXTREME_SPREAD = listOf(Gaussian(160f, 0.32f), Gaussian(380f, 0.34f), Gaussian(720f, 0.34f))

        /** Room for the weights of one side in the passes' `uTaps`, the middle included. */
        private const val MAX_TAPS = 32

        internal fun targetSize(sourceWidth: Int, sourceHeight: Int, extreme: Boolean, live: Boolean = false): Pair<Int, Int> {
            if (!extreme) return sourceWidth to sourceHeight
            val long = max(sourceWidth, sourceHeight)
            val most = if (live) EXTREME_LIVE_MAX_DIMENSION else EXTREME_MAX_DIMENSION
            if (long <= most) return sourceWidth to sourceHeight
            return max(1, sourceWidth * most / long) to max(1, sourceHeight * most / long)
        }

        /**
         * The share of the light each layer gets back at 100, red first (`uFilmHalo`). Black and white film has one layer, which gets
         * all of it. [value] 0..100 grows faster towards the end: at 65 it is about what a film with a normal backing shows, at 100
         * twice that, towards a film without one.
         */
        fun strength(value: Float, mono: Boolean): FloatArray {
            val t = (value / 100f).coerceIn(0f, 1f)
            val k = t * (0.34f + 0.66f * t)
            return if (mono) floatArrayOf(0.12f * k, 0.12f * k, 0.12f * k, 1f) else floatArrayOf(0.2f * k, 0.044f * k, 0.004f * k, 0f)
        }

        /** Post-exposure soft cap and highlight knee for Extreme halation (keeps night +2 EV and daylight 0 EV, and viewfinder vs RAW, matched). */
        const val EXTREME_CAP = 4.0f
        const val EXTREME_KNEE_LO = 0.75f
        const val EXTREME_KNEE_HI = 1.80f

        /**
         * Extreme halation returned-light shares (`uFilmHalo`): peach-orange core fading to a wide crimson halo
         * (white silver-halide glow in B&W), paired with [EXTREME_CAP] in [ACROSS].
         */
        fun extremeStrength(mono: Boolean): FloatArray =
            if (mono) floatArrayOf(0.34f, 0.34f, 0.34f, 1f) else floatArrayOf(0.56f, 0.095f, 0.008f, 0f)

        /**
         * Where the photo clips, in the linear units of the viewfinder's copy, for [drawLive]. [scale]: `Frame.scale`. A frame from
         * the raw ([raw]) is brought to the still's units by [scale], so the still clips at what is left of the frame's post-raw
         * [boost] (1..8) after that: the DNG carries it as BaselineExposure. [boosted] (RAW video): the boost is drawn in as well.
         * An ISP preview clips at its own white; Log and HLG frames carry their headroom already.
         */
        fun liveClip(raw: Boolean, boosted: Boolean, wide: Boolean, scale: Float, boost: Float): Float = when {
            raw && boosted -> max(scale * boost, 1e-3f)
            raw -> max(boost / max(scale, 1e-3f), 1f)
            wide -> 1f
            else -> max(scale, 1e-3f)
        }

        /** The weights of each tap from the middle outwards, one per Gaussian; each side's sum with the middle once is 1. */
        internal fun kernel(texelUm: Float, spread: List<Gaussian> = SPREAD): FloatArray {
            val reach = min(MAX_TAPS - 1, ceil(3f * spread.maxOf { it.um } / texelUm).toInt())
            val out = FloatArray((reach + 1) * 3)
            spread.forEachIndexed { k, g ->
                val w = FloatArray(reach + 1) { exp(-0.5f * (it * texelUm / g.um) * (it * texelUm / g.um)) }
                val sum = 2f * w.sum() - w[0]
                for (i in 0..reach) out[i * 3 + k] = w[i] / sum
            }
            return out
        }

        /**
         * The copy of [preview] that sends light back. A sensor clips light sources far below what they are, so each channel near
         * [clip] is taken for brighter, by itself: the red of a blue lamp isn't clipped, and must not be raised with its blue. A
         * large blown area (a sky, a window) is taken for little more than it is: it is bright, but no lamp. [display]: a JPEG or
         * HEIC, whose white is far up the tone curve and counts up to 2.5 (scatterLight in develop.glsl).
         */
        fun source(preview: PreviewImage, clip: Float, display: Boolean): PreviewImage {
            val from = max(preview.width, preview.height)
            val long = min(from, SOURCE_MAX_DIMENSION)
            val w = max(1, preview.width * long / from)
            val h = max(1, preview.height * long / from)
            val unit = if (display) 2.5f else if (clip > 0f) clip else 1f
            val extra = max(10.4f / unit, 2f) - 1f
            val plain = FloatArray(w * h * 3)
            val raised = FloatArray(w * h * 3)
            val first = FloatArray(w * h)
            val px = preview.pixels.duplicate().order(ByteOrder.nativeOrder()).apply { position(0) }.asShortBuffer()
            IntStream.range(0, h).parallel().forEach { y ->
                val y0 = y * preview.height / h
                val y1 = max(y0 + 1, (y + 1) * preview.height / h)
                val c = FloatArray(3)
                val sum = FloatArray(3)
                val more = FloatArray(3)
                for (x in 0 until w) {
                    val x0 = x * preview.width / w
                    val x1 = max(x0 + 1, (x + 1) * preview.width / w)
                    sum.fill(0f)
                    more.fill(0f)
                    var white = 0
                    for (sy in y0 until y1) {
                        for (sx in x0 until x1) {
                            val i = (sy * preview.width + sx) * 3
                            var top = 0f
                            for (k in 0 until 3) {
                                c[k] = max(halfToFloat(px.get(i + k)), 0f)
                                top = max(top, c[k])
                            }
                            val scale = if (display && top > unit) unit / top else 1f
                            for (k in 0 until 3) {
                                val v = c[k] * scale
                                val t = ((v / unit - 0.6f) / 0.4f).coerceIn(0f, 1.25f) / 1.25f
                                sum[k] += v
                                more[k] += v * t * t * extra
                            }
                            if (top > 0.97f * unit) white++
                        }
                    }
                    val n = 1f / ((y1 - y0) * (x1 - x0))
                    val o = y * w + x
                    for (k in 0 until 3) {
                        plain[o * 3 + k] = sum[k] * n
                        raised[o * 3 + k] = more[k] * n
                    }
                    first[o] = white * n
                }
            }
            // How much of the surroundings is blown out, over about 5% of the photo's long side.
            val reach = max(1, long * 18 / 1024)
            var blown = first
            repeat(2) { blown = boxed(boxed(blown, w, h, reach, across = true), w, h, reach, across = false) }
            val bytes = ByteBuffer.allocateDirect(w * h * 6).order(ByteOrder.nativeOrder())
            val out = bytes.asShortBuffer()
            for (i in 0 until w * h) {
                val t = ((blown[i] - 0.12f) / 0.38f).coerceIn(0f, 1f)
                val lamp = 1f - 0.85f * t * t * (3f - 2f * t)
                for (k in 0 until 3) out.put(i * 3 + k, floatToHalf(plain[i * 3 + k] + raised[i * 3 + k] * lamp))
            }
            return PreviewImage(w, h, bytes, preview.fullWidth, preview.fullHeight)
        }

        /** The mean of 2 [r] + 1 values along a row or a column, the edges repeated. */
        private fun boxed(a: FloatArray, w: Int, h: Int, r: Int, across: Boolean): FloatArray {
            val out = FloatArray(a.size)
            val lines = if (across) h else w
            val n = if (across) w else h
            val step = if (across) 1 else w
            val next = if (across) w else 1
            for (line in 0 until lines) {
                val o = line * next
                fun at(i: Int) = a[o + i.coerceIn(0, n - 1) * step]
                var sum = 0f
                for (i in -r..r) sum += at(i)
                for (i in 0 until n) {
                    out[o + i * step] = sum / (2 * r + 1)
                    sum += at(i + r + 1) - at(i - r)
                }
            }
            return out
        }

        /** The light of the copy above the knee, blurred across with the three Gaussians at once. */
        private const val ACROSS = """#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D uSource;
uniform float uExposure;
uniform vec2 uOutTexel;
uniform vec4 uMode; // x: post-exposure soft cap (>0 = Extreme), y: live clip (>0 = unboosted live source), z: knee lo, w: knee hi
uniform int uReach;
uniform vec3 uTaps[32];
layout(location = 0) out vec4 outA;
layout(location = 1) out vec4 outB;
layout(location = 2) out vec4 outC;
void main() {
    vec2 at = floor(gl_FragCoord.xy);
    float y = (at.y + 0.5) * uOutTexel.y;
    float cap = uMode.x;
    float liveClip = uMode.y;
    float kneeLo = uMode.z;
    float kneeHi = uMode.w;
    vec3 a = vec3(0.0), b = vec3(0.0), c = vec3(0.0);
    for (int i = -uReach; i <= uReach; ++i) {
        vec3 s = max(texture(uSource, vec2((at.x + float(i) + 0.5) * uOutTexel.x, y)).rgb, vec3(0.0));
        if (liveClip > 0.0) {
            float extra = max(10.4 / liveClip, 2.0) - 1.0;
            vec3 t = clamp((s / liveClip - 0.6) / 0.4, 0.0, 1.25) / 1.25;
            s += s * t * t * extra;
        }
        float e = max(s.r, max(s.g, s.b)) * uExposure;
        s *= smoothstep(kneeLo, kneeHi, e);
        if (cap > 0.0) {
            s *= cap / (cap + e);
        }
        vec3 w = uTaps[abs(i)];
        a += w.x * s;
        b += w.y * s;
        c += w.z * s;
    }
    outA = vec4(a, 1.0);
    outB = vec4(b, 1.0);
    outC = vec4(c, 1.0);
}
"""

        /** The same down, and the three added up by their shares. */
        private const val DOWN = """#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D uSpread0;
uniform highp sampler2D uSpread1;
uniform highp sampler2D uSpread2;
uniform int uReach;
uniform vec3 uTaps[32];
uniform vec3 uShares;
out vec4 fragColor;
void main() {
    ivec2 at = ivec2(gl_FragCoord.xy);
    int last = textureSize(uSpread0, 0).y - 1;
    vec3 sum = vec3(0.0);
    for (int i = -uReach; i <= uReach; ++i) {
        ivec2 p = ivec2(at.x, clamp(at.y + i, 0, last));
        vec3 w = uTaps[abs(i)] * uShares;
        sum += w.x * texelFetch(uSpread0, p, 0).rgb + w.y * texelFetch(uSpread1, p, 0).rgb + w.z * texelFetch(uSpread2, p, 0).rgb;
    }
    fragColor = vec4(max(sum, 0.0), 1.0);
}
"""
    }
}
