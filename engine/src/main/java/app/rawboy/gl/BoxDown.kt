package app.rawboy.gl

import android.opengl.GLES30
import kotlin.math.ceil
import kotlin.math.max

/**
 * A whole picture averaged straight down to a small copy, for the live renderers ([ViewfinderRenderer] and
 * [RawVideoFrameRenderer]): the ~512 px base every frame needs. Building the picture's whole mipmap chain for this one copy
 * took 5 ms of GPU a 2040 x 1536 frame on the Pixel 9 Pro; nothing else reads the mipmaps.
 */
internal class BoxDownProgram {
    private val id = GlUtil.createProgram(VERTEX, FRAGMENT)
    private val uSource = GLES30.glGetUniformLocation(id, "uSource")
    private val uTaps = GLES30.glGetUniformLocation(id, "uTaps")
    private val uSpan = GLES30.glGetUniformLocation(id, "uSpan")

    /** Draws [texture] ([w] x [h], linear filtering) over the whole bound target of [outW] x [outH]. */
    fun draw(quad: FullscreenQuad, texture: Int, w: Int, h: Int, outW: Int, outH: Int) {
        GLES30.glUseProgram(id)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glUniform1i(uSource, 0)
        GLES30.glUniform1i(uTaps, taps(w, h, outW, outH))
        GLES30.glUniform2f(uSpan, 1f / outW, 1f / outH)
        quad.draw()
    }

    fun release() = GLES30.glDeleteProgram(id)

    companion object {
        private const val MAX_TAPS = 8

        /**
         * Bilinear taps across and down for one output pixel: each averages 2 x 2 pixels, so half as many taps as there
         * are pixels cover them all.
         */
        fun taps(w: Int, h: Int, outW: Int, outH: Int): Int =
            ceil(max(w.toFloat() / outW, h.toFloat() / outH) / 2f - 0.05f).toInt().coerceIn(1, MAX_TAPS)

        private const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUp;
void main() {
    vUp = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""
        private const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform int uTaps;  // across and down
uniform vec2 uSpan; // one output pixel, in texture coordinates
in vec2 vUp;
out vec4 fragColor;
void main() {
    vec3 sum = vec3(0.0);
    float n = float(uTaps);
    for (int j = 0; j < uTaps; ++j) {
        for (int i = 0; i < uTaps; ++i) {
            sum += texture(uSource, vUp + ((vec2(i, j) + 0.5) / n - 0.5) * uSpan).rgb;
        }
    }
    fragColor = vec4(sum / (n * n), 1.0);
}
"""
    }
}

/**
 * Tells a tile-based GPU that the bound framebuffer's old picture isn't needed, before a pass that draws all of it:
 * otherwise it loads the last frame's pixels from memory into every tile first (25 MB for a 2040 x 1536 half-float target).
 */
internal fun discardOldPicture() = GLES30.glInvalidateFramebuffer(GLES30.GL_FRAMEBUFFER, 1, COLOR_ATTACHMENT, 0)

private val COLOR_ATTACHMENT = intArrayOf(GLES30.GL_COLOR_ATTACHMENT0)
