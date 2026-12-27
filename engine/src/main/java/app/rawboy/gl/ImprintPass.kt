package app.rawboy.gl

import android.opengl.GLES30
import android.util.Log
import app.rawboy.export.ImprintOverlay
import java.util.concurrent.Executors
import kotlin.math.max

/**
 * The film frame or date stamp over the photo in the preview ([ImprintOverlay]), at any zoom. GL thread; an overlay is made on a
 * thread of its own, and [onReady] asks for the frame that has it. Port of Swift's `ImprintPass.swift`.
 */
internal class ImprintPass(private val quad: FullscreenQuad, private val onReady: () -> Unit) {
    private var program = 0
    private val textures = IntArray(2)

    /** Whose pixels the textures have; null: none. */
    private var shown: ImprintOverlay? = null

    /** The overlay made last, by its thread. */
    @Volatile
    private var made: ImprintOverlay? = null

    /** The key that is being made, or was tried last: one that fails isn't tried again and again. */
    @Volatile
    private var asked: ImprintOverlay.Key? = null

    /**
     * Lays [p]'s imprint over the photo in the framebuffer that is bound. [rect]: the part of the photo on screen, in pixels of the
     * [viewWidth] x [viewHeight] view; [part]: the same in pixels of the picture (each x, y, width, height).
     */
    fun draw(p: ShaderParams, rect: FloatArray, part: FloatArray, viewWidth: Int, viewHeight: Int) {
        val key = p.imprintKey
        if (key == null) {
            asked = null
            made = null
            return
        }
        if (asked != key) {
            asked = key
            maker.execute {
                try {
                    // Turned on past it already: only the newest is worth the work.
                    if (asked == key) {
                        made = ImprintOverlay(key)
                        onReady()
                    }
                } catch (e: Throwable) {
                    Log.w("RawBoy", "imprint overlay failed", e)
                }
            }
        }
        // Of an older text or colour the last one stands in while the new one is made; of another shape it wouldn't fit.
        val overlay = made?.takeIf { it.key.width == key.width && it.key.height == key.height } ?: return
        if (overlay.partWidth == 0 || part[2] <= 0f || part[3] <= 0f) return
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        if (overlay !== shown) upload(overlay)

        val sx = rect[2] / part[2] * key.width / overlay.width
        val sy = rect[3] / part[3] * key.height / overlay.height
        val left = rect[0] - part[0] * rect[2] / part[2] + overlay.x * sx
        val top = rect[1] - part[1] * rect[3] / part[3] + overlay.y * sy
        GLES30.glUseProgram(program)
        GLES30.glUniform1i(GLES30.glGetUniformLocation(program, "uLayer"), 0)
        GLES30.glUniform4f(
            GLES30.glGetUniformLocation(program, "uPlace"), left / viewWidth * 2f - 1f, 1f - top / viewHeight * 2f,
            overlay.partWidth * sx / viewWidth * 2f, overlay.partHeight * sy / viewHeight * 2f,
        )
        GLES30.glEnable(GLES30.GL_BLEND)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, textures[0])
        GLES30.glBlendFuncSeparate(GLES30.GL_ZERO, GLES30.GL_SRC_COLOR, GLES30.GL_ZERO, GLES30.GL_ONE)
        quad.draw()
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, textures[1])
        GLES30.glBlendFuncSeparate(GLES30.GL_ONE, GLES30.GL_ONE, GLES30.GL_ZERO, GLES30.GL_ONE)
        quad.draw()
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glBlendFunc(GLES30.GL_ONE, GLES30.GL_ZERO)
    }

    private fun upload(overlay: ImprintOverlay) {
        if (program == 0) {
            program = GlUtil.createProgram(VERTEX, FRAGMENT)
            for (i in 0..1) {
                textures[i] = GlUtil.createTexture(GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
            }
        }
        // Rows of three bytes a pixel aren't padded to four.
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
        for ((i, pixels) in listOf(overlay.mul, overlay.add).withIndex()) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, textures[i])
            pixels.position(0)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGB8, max(overlay.partWidth, 1), max(overlay.partHeight, 1), 0, GLES30.GL_RGB,
                GLES30.GL_UNSIGNED_BYTE, pixels,
            )
            GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        }
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
        shown = overlay
    }

    internal companion object {
        /** One for the app: frames are made one after another. */
        private val maker = Executors.newSingleThreadExecutor { r -> Thread(r, "RawBoy-imprint").apply { isDaemon = true } }

        /** `uPlace`: the layer's left and top edge, its width and its height in clip space; its first row is the top one. */
        const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
uniform vec4 uPlace;
out vec2 vUv;
void main() {
    vUv = vec2(aPos.x * 0.5 + 0.5, 0.5 - aPos.y * 0.5);
    gl_Position = vec4(uPlace.x + vUv.x * uPlace.z, uPlace.y - vUv.y * uPlace.w, 0.0, 1.0);
}
"""
        const val FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uLayer;
in vec2 vUv;
out vec4 color;
void main() { color = vec4(texture(uLayer, vUv).rgb, 1.0); }
"""
    }
}
