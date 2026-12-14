package app.rawboy.gl

import android.opengl.GLES30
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
    private val uExposure = GLES30.glGetUniformLocation(program, "uExposure")
    private val uS2 = GLES30.glGetUniformLocation(program, "uS2")
    private val uLast = GLES30.glGetUniformLocation(program, "uLast")
    private val uRim2 = GLES30.glGetUniformLocation(program, "uRim2")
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
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glViewport(0, 0, width, height)
        GLES30.glUseProgram(program)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, boosted)
        GLES30.glUniform1i(uSource, 0)
        GLES30.glUniform1f(uExposure, p.exposure)
        GLES30.glUniform1f(uS2, s2)
        GLES30.glUniform2i(uLast, copyWidth - 1, copyHeight - 1)
        GLES30.glUniform1f(uRim2, rim2)
        quad.draw()
    }

    private fun ensure(w: Int, h: Int) {
        if (texture != 0 && w == width && h == height) return
        if (texture == 0) {
            texture = GlUtil.createTexture(GLES30.GL_LINEAR)
            val ids = IntArray(1)
            GLES30.glGenFramebuffers(1, ids, 0)
            framebuffer = ids[0]
        }
        width = w
        height = h
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, w, h, 0, GLES30.GL_RGBA, GLES30.GL_HALF_FLOAT, null)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0)
    }

    fun release() {
        GLES30.glDeleteProgram(program)
        if (framebuffer != 0) GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
        if (texture != 0) GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
        framebuffer = 0
        texture = 0
    }

    companion object {
        /** Grid points per copy texel, per axis. */
        private const val SCALE = 2

        /** Whether [p] halates through this pass: film halation on, bloom off (bloom needs the boosted copy itself). */
        fun applies(p: ShaderParams): Boolean = p.film != null && p.filmAmount > 0f && p.halation > 0f && p.bloom <= 0f

        private const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
void main() {
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""

        // filmOptics' sum (film_form.glsl; bloomKnee from develop.glsl) at this grid point: keep them in step.
        private const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform float uExposure;
uniform float uS2;
uniform float uRim2;
uniform ivec2 uLast;
out vec4 fragColor;
void main() {
    vec2 st = gl_FragCoord.xy * 0.5 - 0.5; // in copy texels, centres on whole numbers (SCALE 2)
    vec2 t0 = floor(st + 0.5);
    vec3 halo = vec3(0.0);
    float wsum = 0.0;
    for (int j = -4; j <= 4; ++j) {
        for (int i = -4; i <= 4; ++i) {
            vec2 d = t0 + vec2(i, j) - st;
            float r2 = dot(d, d);
            float rim = max(1.0 - r2 / uRim2, 0.0);
            if (rim <= 0.0) continue;
            float w = exp(-0.5 * r2 / uS2) * rim * rim;
            vec3 c = texelFetch(uSource, clamp(ivec2(t0) + ivec2(i, j), ivec2(0), uLast), 0).rgb;
            halo += w * smoothstep(0.36, 1.44, max(c.r, max(c.g, c.b)) * uExposure) * c;
            wsum += w;
        }
    }
    fragColor = vec4(halo / wsum, 1.0);
}
"""
    }
}
