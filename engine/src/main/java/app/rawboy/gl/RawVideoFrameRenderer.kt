package app.rawboy.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.view.Surface
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Offscreen OpenGL ES 3.0 renderer that develops individual [RawPreviewFrame]s through RawBoy's
 * full Film/AgX GPU shader pipeline directly into a [MediaCodec] encoder input [Surface].
 *
 * Uses the exact same pass-1 ([RawLinearizeProgram]), ~512 px base + highlight-boosted halation
 * copies, and pass-2 ([DevelopProgram]) math as [ViewfinderRenderer], so exported graded MP4 clips
 * match the live viewfinder and playback preview.
 *
 * Must be created, rendered on, and [close]d from a single dedicated export thread.
 */
class RawVideoFrameRenderer(
    surface: Surface,
    val outputWidth: Int,
    val outputHeight: Int,
    val tenBit: Boolean = false,
) : AutoCloseable {

    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var closed = false

    private val quad: FullscreenQuad
    private val rawLinearize: RawLinearizeProgram

    /** The graded path's programs ([renderFrame]): made on first use, since compiling the develop shader takes ~5 s. */
    private var graded: Graded? = null

    /** The Log path's one pass ([renderLogFrame]), made on first use. */
    private var appleLog: AppleLogPassProgram? = null

    private val linear = RenderTarget()
    private val small = RenderTarget()
    private val halo = RenderTarget()

    init {
        try {
            initEgl(surface)
            GLES30.glDisable(GLES30.GL_BLEND)
            quad = FullscreenQuad()
            rawLinearize = RawLinearizeProgram()
        } catch (t: Throwable) {
            releaseEgl()
            throw t
        }
    }

    /**
     * Uploads [frame], runs linearize -> base/halo copies -> develop into the encoder surface,
     * stamps [presentationTimeNs], and swaps the surface buffer to the hardware encoder.
     */
    fun renderFrame(
        frame: RawPreviewFrame,
        rotation: Int,
        params: ShaderParams,
        presentationTimeNs: Long,
        frameIndex: Int,
    ) {
        check(!closed) { "RawVideoFrameRenderer already closed" }
        val g = graded ?: Graded().also { graded = it }
        val develop = g.develop
        val copyProgram = g.copyProgram
        val boostProgram = g.boostProgram
        val lutTexture = g.lutTexture
        val filmTextures = g.filmTextures
        val shadingTexture = g.shadingTexture
        val maskTexture = g.maskTexture

        val swap = rotation % 180 != 0
        val fullW = if (swap) frame.height else frame.width
        val fullH = if (swap) frame.width else frame.height
        val fullRes = outputWidth > fullW / 2 || outputHeight > fullH / 2
        val linearW = if (fullRes) fullW else fullW / 2
        val linearH = if (fullRes) fullH else fullH / 2

        // Pass 1: 16-bit Bayer RAW -> upright scene-linear Rec.2020 (RGBA16F, mipmapped).
        // Uses full-res 5x5 Malvar-He-Cutler demosaic for 4K exports and fast 2x2 binning for 1080p.
        rawLinearize.upload(frame)
        linear.ensure(linearW, linearH, mipmapped = true)
        linear.bindForDrawing()
        if (fullRes) {
            rawLinearize.drawFullRes(quad = quad, frame = frame, rotation = rotation, scale = 1f)
        } else {
            rawLinearize.draw(
                quad = quad,
                frame = frame,
                rotation = rotation,
                mirror = false,
                zoom = 1f,
                cropX = 1f,
                cropY = 1f,
                scale = 1f,
            )
        }

        // Whole-image ~512 px base + highlight-boosted halation copy (matches ViewfinderRenderer)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, linear.texture)
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        val scale = BASE_MAX_DIMENSION.toFloat() / max(linearW, linearH)
        val sw = max(1, (linearW * scale).roundToInt())
        val sh = max(1, (linearH * scale).roundToInt())
        small.ensure(sw, sh, mipmapped = false)
        small.bindForDrawing()
        copyProgram.draw(quad, linear.texture)

        val needHalo = params.bloom > 0f || (params.film != null && params.filmAmount > 0f && params.halation > 0f)
        if (needHalo) {
            halo.ensure(sw, sh, mipmapped = false)
            halo.bindForDrawing()
            boostProgram.draw(quad, small.texture)
        }

        // Pass 2: Develop directly into the encoder window surface (cover-fit, y-flipped to top-down)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glViewport(0, 0, outputWidth, outputHeight)

        lutTexture.bind(params.lut)
        filmTextures.bind(params.film)
        shadingTexture.bind(params.lens.info.shading)
        bindUnit(ImageTexture.BASE_UNIT, small.texture)
        bindUnit(ImageTexture.BLOOM_HALO_UNIT, if (needHalo && halo.texture != 0) halo.texture else small.texture)
        bindUnit(ImageTexture.BLOOM_TAIL_UNIT, small.texture)
        maskTexture.bind(params.skinMask)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, linear.texture)

        val outW = params.lens.outputWidth
        val outH = params.lens.outputHeight
        val cover = max(outputWidth.toFloat() / outW, outputHeight.toFloat() / outH)
        val geometry = SampleGeometry(
            textureWidth = linearW,
            textureHeight = linearH,
            input = PixelRect(0, 0, fullW, fullH),
            output = PixelRect(0, 0, outW, outH),
            imageWidth = fullW,
            imageHeight = fullH,
        )
        develop.bind(
            p = params,
            g = geometry,
            scaleX = outW * cover / outputWidth,
            scaleY = outH * cover / outputHeight,
            flipY = true,
        )
        develop.bindLiveCopies(params, sw, sh, sw, sh)
        develop.setGrainFrame((frameIndex % GRAIN_FRAME_PERIOD).toFloat())
        quad.draw()

        EGLExt.eglPresentationTimeANDROID(display, eglSurface, presentationTimeNs)
        if (!EGL14.eglSwapBuffers(display, eglSurface)) {
            error("eglSwapBuffers failed: 0x${EGL14.eglGetError().toString(16)}")
        }
    }

    /**
     * Direct RAW -> GPU demosaic -> Apple Log (Rec.2020) pass straight into a hardware 10-bit HEVC/AV1
     * encoder surface. Bypasses the ISP tone curve, sharpening, and temporal denoise while cutting
     * bandwidth 10x-20x compared to `.rbraw`.
     */
    fun renderLogFrame(
        frame: RawPreviewFrame,
        rotation: Int,
        exposureGain: Float,
        presentationTimeNs: Long,
        cropX: Float = 1f,
        cropY: Float = 1f,
    ) {
        check(!closed) { "RawVideoFrameRenderer already closed" }

        val swap = rotation % 180 != 0
        val fullW = if (swap) frame.height else frame.width
        val fullH = if (swap) frame.width else frame.height
        val croppedFullW = (fullW * cropX).roundToInt().coerceAtLeast(1)
        val croppedFullH = (fullH * cropY).roundToInt().coerceAtLeast(1)
        val fullRes = outputWidth > croppedFullW / 2 || outputHeight > croppedFullH / 2
        val linearW = if (fullRes) fullW else fullW / 2
        val linearH = if (fullRes) fullH else fullH / 2

        rawLinearize.upload(frame)
        linear.ensure(linearW, linearH, mipmapped = false)
        linear.bindForDrawing()
        if (fullRes) {
            rawLinearize.drawFullRes(quad = quad, frame = frame, rotation = rotation, scale = exposureGain)
        } else {
            rawLinearize.draw(
                quad = quad,
                frame = frame,
                rotation = rotation,
                mirror = false,
                zoom = 1f,
                cropX = 1f,
                cropY = 1f,
                scale = exposureGain,
            )
        }

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glViewport(0, 0, outputWidth, outputHeight)
        val appleLogProgram = appleLog ?: AppleLogPassProgram().also { appleLog = it }
        appleLogProgram.draw(quad, linear.texture, cropX = cropX, cropY = cropY)

        EGLExt.eglPresentationTimeANDROID(display, eglSurface, presentationTimeNs)
        if (!EGL14.eglSwapBuffers(display, eglSurface)) {
            error("eglSwapBuffers failed: 0x${EGL14.eglGetError().toString(16)}")
        }
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching {
            if (display != EGL14.EGL_NO_DISPLAY && context != EGL14.EGL_NO_CONTEXT && eglSurface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglMakeCurrent(display, eglSurface, eglSurface, context)
                linear.release()
                small.release()
                halo.release()
                graded?.release()
                graded = null
                appleLog?.release()
                appleLog = null
                quad.release()
            }
        }
        releaseEgl()
    }

    private fun initEgl(surface: Surface) {
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        check(display != EGL14.EGL_NO_DISPLAY) { "eglGetDisplay failed" }
        val version = IntArray(2)
        check(EGL14.eglInitialize(display, version, 0, version, 1)) { "eglInitialize failed" }

        val config = (if (tenBit) chooseConfig(display, EncoderConfig.recordableRgba1010102Attribs()) else null)
            ?: chooseConfig(display, EncoderConfig.recordableRgba8888Attribs())
            ?: chooseConfig(display, FALLBACK_RGBA8888_ATTRIBS)
            ?: error("No compatible GLES3 EGLConfig for encoder surface")

        context = EGL14.eglCreateContext(
            display,
            config,
            EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE),
            0,
        )
        check(context != EGL14.EGL_NO_CONTEXT) {
            "eglCreateContext failed: 0x${EGL14.eglGetError().toString(16)}"
        }

        eglSurface = EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        check(eglSurface != EGL14.EGL_NO_SURFACE) {
            "eglCreateWindowSurface failed: 0x${EGL14.eglGetError().toString(16)}"
        }

        check(EGL14.eglMakeCurrent(display, eglSurface, eglSurface, context)) {
            "eglMakeCurrent failed: 0x${EGL14.eglGetError().toString(16)}"
        }
    }

    private fun chooseConfig(display: EGLDisplay, attribs: IntArray): EGLConfig? {
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attribs, 0, configs, 0, 1, count, 0) || count[0] < 1) {
            return null
        }
        return configs[0]
    }

    private fun releaseEgl() {
        if (display != EGL14.EGL_NO_DISPLAY) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
            if (eglSurface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglDestroySurface(display, eglSurface)
                eglSurface = EGL14.EGL_NO_SURFACE
            }
            if (context != EGL14.EGL_NO_CONTEXT) {
                EGL14.eglDestroyContext(display, context)
                context = EGL14.EGL_NO_CONTEXT
            }
            EGL14.eglTerminate(display)
            display = EGL14.EGL_NO_DISPLAY
        }
    }

    private fun bindUnit(unit: Int, texture: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    private class RenderTarget {
        var texture = 0
        private var framebuffer = 0
        private var width = 0
        private var height = 0
        private var mipmapped = false

        fun ensure(w: Int, h: Int, mipmapped: Boolean) {
            if (texture != 0 && w == width && h == height && mipmapped == this.mipmapped) return
            if (texture == 0) {
                texture = GlUtil.createTexture(GLES30.GL_LINEAR)
                val ids = IntArray(1)
                GLES30.glGenFramebuffers(1, ids, 0)
                framebuffer = ids[0]
            }
            width = w
            height = h
            this.mipmapped = mipmapped
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            val levels = if (mipmapped) 32 - Integer.numberOfLeadingZeros(max(w, h)) else 1
            var lw = w
            var lh = h
            for (level in 0 until levels) {
                GLES30.glTexImage2D(
                    GLES30.GL_TEXTURE_2D, level, GLES30.GL_RGBA16F, lw, lh, 0,
                    GLES30.GL_RGBA, GLES30.GL_HALF_FLOAT, null,
                )
                lw = max(1, lw / 2)
                lh = max(1, lh / 2)
            }
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAX_LEVEL, levels - 1)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
            GLES30.glFramebufferTexture2D(
                GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0,
            )
            val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
            check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) {
                "RawVideoFrameRenderer FBO incomplete: 0x${status.toString(16)}"
            }
        }

        fun bindForDrawing() {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
            GLES30.glViewport(0, 0, width, height)
        }

        fun release() {
            if (framebuffer != 0) {
                GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
                framebuffer = 0
            }
            if (texture != 0) {
                GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
                texture = 0
            }
        }
    }

    private class Graded {
        val develop = DevelopProgram(forExport = false)
        val copyProgram = SimplePassProgram(COPY_FRAGMENT, trilinear = true)
        val boostProgram = SimplePassProgram(BOOST_FRAGMENT, trilinear = false)
        val lutTexture = LutTexture()
        val filmTextures = FilmTextures()
        val shadingTexture = ShadingTexture()
        val maskTexture = MaskTexture()

        fun release() {
            develop.release()
            copyProgram.release()
            boostProgram.release()
            lutTexture.release()
            filmTextures.release()
            shadingTexture.release()
            maskTexture.release()
        }
    }

    private class SimplePassProgram(fragment: String, private val trilinear: Boolean) {
        private val id = GlUtil.createProgram(VERTEX, fragment)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")

        fun draw(quad: FullscreenQuad, texture: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            if (trilinear) {
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR_MIPMAP_LINEAR)
            }
            GLES30.glUniform1i(uSource, 0)
            quad.draw()
            if (trilinear) {
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            }
        }

        fun release() = GLES30.glDeleteProgram(id)
    }

    private class AppleLogPassProgram {
        private val id = GlUtil.createProgram(VERTEX, APPLE_LOG_FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uCrop = GLES30.glGetUniformLocation(id, "uCrop")

        fun draw(quad: FullscreenQuad, texture: Int, cropX: Float, cropY: Float) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform2f(uCrop, cropX, cropY)
            quad.draw()
        }

        fun release() = GLES30.glDeleteProgram(id)
    }

    private companion object {
        const val BASE_MAX_DIMENSION = 512
        const val GRAIN_FRAME_PERIOD = 100_000
        const val EGL_OPENGL_ES3_BIT = 0x40

        val FALLBACK_RGBA8888_ATTRIBS = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_WINDOW_BIT,
            EGL14.EGL_NONE,
        )

        const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUp;
void main() {
    vUp = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""
        const val COPY_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
in vec2 vUp;
out vec4 fragColor;
void main() {
    fragColor = vec4(texture(uSource, vUp).rgb, 1.0);
}
"""
        const val BOOST_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
in vec2 vUp;
out vec4 fragColor;
void main() {
    vec3 c = max(texture(uSource, vUp).rgb, 0.0);
    float t = clamp((max(c.r, max(c.g, c.b)) - 0.6) / 0.4, 0.0, 1.25);
    fragColor = vec4(c * (1.0 + 6.0 * t * t), 1.0);
}
"""
        // Apple Log (Apple Log Profile white paper, 2023) on scene-linear Rec.2020, y-flipped for encoder Surface.
        const val APPLE_LOG_FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform vec2 uCrop;
in vec2 vUp;
out vec4 fragColor;
vec3 appleLogEncode(vec3 x) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
    vec3 lo = C * (x - R0) * (x - R0);
    vec3 hi = G * log2(max(x, RT) + B) + BETA;
    return mix(mix(vec3(0.0), lo, step(vec3(R0), x)), hi, step(vec3(RT), x));
}
void main() {
    vec2 uv = (vec2(vUp.x, 1.0 - vUp.y) - 0.5) * uCrop + 0.5;
    vec3 lin = max(texture(uSource, uv).rgb, 0.0);
    fragColor = vec4(clamp(appleLogEncode(lin), 0.0, 1.0), 1.0);
}
"""
    }
}
