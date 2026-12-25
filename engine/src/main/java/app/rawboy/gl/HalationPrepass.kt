package app.rawboy.gl

import android.opengl.GLES30
import kotlin.math.exp
import kotlin.math.max

/**
 * Film halation for the live renderers (viewfinder, RAW video), gathered once per frame on the ~512 px boosted copy
 * instead of per output pixel.
 *
 * `filmOptics` (shaders/film_form.glsl) sums a 9 x 9 window of the copy for every output pixel: ~10 ms of a 1440 x
 * 1920 video frame on the Pixel 9 Pro's Mali-G715, which made graded RAW video drop frames. Here the very same sum
 * is evaluated on a grid of twice the copy's resolution, and the develop shader reads it with one bilinear tap
 * (`uHaloPre`). The glow is ~1.6 copy texels (sigma) wide, so between grid points it is nearly linear: against the
 * per-pixel sum, a small light's glow differs by 0.3% of its peak (RMS), 3% at most (simulated for sigmas 1-2.5).
 * A cubic B-spline on a copy-sized grid was tried first: it blurs on top, 2-3% RMS and 15-30% at the peak.
 *
 * Only usable while bloom is off: bloom reads the boosted copy itself from the same texture unit.
 */
internal class HalationPrepass {
    private val program = GlUtil.createProgram(VERTEX, FRAGMENT)
    private val uSource = GLES30.glGetUniformLocation(program, "uSource")
    private val uTexel = GLES30.glGetUniformLocation(program, "uTexel")
    private val uTaps = GLES30.glGetUniformLocation(program, "uTaps")
    private val uCount = GLES30.glGetUniformLocation(program, "uCount")
    private val knee = GlUtil.createProgram(VERTEX, KNEE_FRAGMENT)
    private val uKneeSource = GLES30.glGetUniformLocation(knee, "uSource")
    private val uKneeExposure = GLES30.glGetUniformLocation(knee, "uExposure")
    /** The copy's highlights alone ([KNEE_FRAGMENT]), at its size. */
    private var kneeTexture = 0
    private var kneeFramebuffer = 0
    private var framebuffer = 0
    private var width = 0
    private var height = 0

    /** The gathered halation at twice the copy's size; 0 before the first [draw]. */
    var texture = 0
        private set

    /**
     * Gathers the halation of [boosted] (the highlight-boosted copy, [copyWidth] x [copyHeight]) for [p]'s film
     * stock and exposure, on an [imageWidth] x [imageHeight] image. Leaves its framebuffer bound.
     */
    fun draw(quad: FullscreenQuad, boosted: Int, copyWidth: Int, copyHeight: Int, imageWidth: Int, imageHeight: Int, p: ShaderParams) {
        val film = p.film ?: return
        ensure(copyWidth * SCALE, copyHeight * SCALE)
        // As filmOptics: sigma in copy texels, + 1/6 for what bilinear taps used to blur.
        val umPerPx = FilmTextures.FRAME_WIDTH_UM / max(imageWidth, imageHeight)
        val sigma = 0.5f * film.stock.formation.haloRadiusUm / umPerPx * (copyWidth.toFloat() / imageWidth)
        val s2 = sigma * sigma + 1f / 6f
        val rim2 = minOf(6.25f * s2, 12.25f)
        val taps = taps(s2, rim2)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, kneeFramebuffer)
        discardOldPicture()
        GLES30.glViewport(0, 0, copyWidth, copyHeight)
        GLES30.glUseProgram(knee)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, boosted)
        GLES30.glUniform1i(uKneeSource, 0)
        GLES30.glUniform1f(uKneeExposure, p.exposure)
        quad.draw()

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        discardOldPicture()
        GLES30.glViewport(0, 0, width, height)
        GLES30.glUseProgram(program)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, kneeTexture)
        GLES30.glUniform1i(uSource, 0)
        GLES30.glUniform2f(uTexel, 1f / copyWidth, 1f / copyHeight)
        GLES30.glUniform3fv(uTaps, taps.size / 3, taps, 0)
        GLES30.glUniform1i(uCount, taps.size / 3)
        quad.draw()
    }

    private fun ensure(w: Int, h: Int) {
        if (texture != 0 && w == width && h == height) return
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        if (texture == 0) {
            texture = GlUtil.createTexture(GLES30.GL_LINEAR)
            kneeTexture = GlUtil.createTexture(GLES30.GL_LINEAR)
            val ids = IntArray(2)
            GLES30.glGenFramebuffers(2, ids, 0)
            framebuffer = ids[0]
            kneeFramebuffer = ids[1]
        }
        width = w
        height = h
        allocate(texture, framebuffer, w, h)
        allocate(kneeTexture, kneeFramebuffer, w / SCALE, h / SCALE)
    }

    private fun allocate(texture: Int, framebuffer: Int, w: Int, h: Int) {
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, w, h, 0, GLES30.GL_RGBA, GLES30.GL_HALF_FLOAT, null)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0)
        val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) { "HalationPrepass FBO incomplete: 0x${status.toString(16)}" }
    }

    fun release() {
        GLES30.glDeleteProgram(program)
        GLES30.glDeleteProgram(knee)
        if (texture != 0) {
            GLES30.glDeleteFramebuffers(2, intArrayOf(framebuffer, kneeFramebuffer), 0)
            GLES30.glDeleteTextures(2, intArrayOf(texture, kneeTexture), 0)
        }
        framebuffer = 0
        kneeFramebuffer = 0
        kneeTexture = 0
        texture = 0
    }

    companion object {
        /** Grid points per copy texel, per axis. */
        private const val SCALE = 2
        private const val MAX_TAPS = 28 // 7 rows of 4

        /** Whether [p] halates through this pass: film halation on, bloom off (bloom needs the boosted copy itself). */
        fun applies(p: ShaderParams): Boolean {
            val form = p.film?.stock?.formation ?: return false
            return p.filmAmount > 0f && p.halation > 0f && p.bloom <= 0f &&
                form.haloRadiusUm > 0f && form.halation.any { it > 0f }
        }

        private const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""

        // bloomKnee (develop.glsl) times the light, so that the gather below is a plain weighted sum.
        private const val KNEE_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform float uExposure;
out vec4 fragColor;
void main() {
    vec3 c = texelFetch(uSource, ivec2(gl_FragCoord.xy), 0).rgb;
    fragColor = vec4(c * smoothstep(0.36, 1.44, max(c.r, max(c.g, c.b)) * uExposure), 1.0);
}
"""

        // filmOptics' sum (film_form.glsl) at this grid point: keep them in step ([taps] has its weights).
        private const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform vec2 uTexel;
uniform vec3 uTaps[$MAX_TAPS]; // offset from the nearest texel's centre, weight
uniform int uCount;
out vec4 fragColor;
void main() {
    vec2 st = gl_FragCoord.xy * 0.5 - 0.5; // in copy texels, centres on whole numbers (SCALE 2)
    vec2 t0 = floor(st + 0.5);
    // A grid point lies a quarter texel from its nearest one, either way: the taps are those for +0.25, mirrored.
    vec2 side = sign(st - t0);
    vec3 halo = vec3(0.0);
    for (int i = 0; i < uCount; ++i) halo += uTaps[i].z * texture(uSource, (t0 + 0.5 + uTaps[i].xy * side) * uTexel).rgb;
    fragColor = vec4(halo, 1.0);
}
"""

        /**
         * filmOptics' weights for a point 0.25 texel right of and below the nearest texel, summing to 1, as (x, y, weight)
         * of bilinear taps: two texels side by side are read by one tap between them, which weighs them exactly.
         */
        internal fun taps(s2: Float, rim2: Float): FloatArray {
            fun weight(i: Int, j: Int): Float {
                val r2 = (i - 0.25f) * (i - 0.25f) + (j - 0.25f) * (j - 0.25f)
                val rim = max(1f - r2 / rim2, 0f)
                return exp(-0.5f * r2 / s2) * rim * rim
            }
            val out = ArrayList<Float>()
            var sum = 0f
            // The outer ring of filmOptics' -4..4 lies past the rim here.
            for (j in -3..3) for (i in -3..3 step 2) {
                val a = weight(i, j)
                val b = if (i < 3) weight(i + 1, j) else 0f
                if (a + b <= 0f) continue
                out += listOf(i + b / (a + b), j.toFloat(), a + b)
                sum += a + b
            }
            return FloatArray(out.size) { if (it % 3 == 2) out[it] / sum else out[it] }
        }
    }
}
