package app.rawboy.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.view.Surface
import java.nio.ByteBuffer

/**
 * Runs the develop shader on full-resolution tiles in a private EGL context.
 * Must be created, used and closed on the same thread.
 *
 * Output is read back as RGBA 16-bit values from an RGBA16UI target, as uint16 or uint32 ([bytesPerSample]).
 */
internal class OffscreenDeveloper(
    /** Source image size (display orientation); [setImageSize] changes it when the developer is reused. */
    private var imageWidth: Int,
    private var imageHeight: Int,
    /** Ask the GPU to schedule this context behind others (the camera's viewfinder), where supported. */
    lowPriority: Boolean = false,
    /** Pictures can also be drawn into a video encoder's surface ([attach]). */
    recordable: Boolean = false,
) : AutoCloseable {
    private val display: EGLDisplay = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
    private val config: EGLConfig
    private val context: EGLContext
    private val surface: EGLSurface

    /** The encoder's surface, and what draws a finished picture into it. */
    private var window: EGLSurface = EGL14.EGL_NO_SURFACE
    private var presentProgram = 0
    private val program: DevelopProgram

    /** The photo editor's version of the shader, made by the first picture that needs it. */
    private var editorProgram: DevelopProgram? = null
    private val toneTexture = ToneTexture()
    private val filmHalo: FilmHalo
    private val quad: FullscreenQuad
    private val lutTexture: LutTexture
    private val filmTextures: FilmTextures
    private val shadingTexture: ShadingTexture
    private val baseTexture: ImageTexture
    private val bloomHaloTexture: ImageTexture
    private val bloomTailTexture: ImageTexture
    private val flareTexture: ImageTexture
    private val maskTexture: MaskTexture
    private val depthTexture: DepthTexture
    private val brushTexture: BrushTexture
    private val bokehTexture: BokehTexture
    private val fxTexture: FxTexture
    private val inputTexture: Int
    private val outputTexture: Int
    private val framebuffer: Int
    private val denoiser: WaveletDenoise
    private val scanner: ScanUpscaler
    private var uploads = 0
    private var denoisedInput = false
    private var inputWidth = 0
    private var inputHeight = 0
    private var outputWidth = 0
    private var outputHeight = 0

    init {
        val version = IntArray(2)
        check(EGL14.eglInitialize(display, version, 0, version, 1)) { "eglInitialize failed" }
        val configAttribs = intArrayOf(
            EGL14.EGL_RENDERABLE_TYPE, EGLExt.EGL_OPENGL_ES3_BIT_KHR,
            EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT or if (recordable) EGL14.EGL_WINDOW_BIT else 0,
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8,
            *(if (recordable) intArrayOf(EGL14.EGL_ALPHA_SIZE, 8, EGL_RECORDABLE_ANDROID, 1) else intArrayOf()),
            EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        check(EGL14.eglChooseConfig(display, configAttribs, 0, configs, 0, 1, count, 0) && count[0] > 0) {
            "No GLES3 pbuffer config"
        }
        config = configs[0]!!
        val extensions = EGL14.eglQueryString(display, EGL14.EGL_EXTENSIONS).orEmpty()
        val priority = if (lowPriority && "EGL_IMG_context_priority" in extensions) {
            intArrayOf(EGL_CONTEXT_PRIORITY_LEVEL_IMG, EGL_CONTEXT_PRIORITY_LOW_IMG)
        } else {
            intArrayOf()
        }
        context = EGL14.eglCreateContext(
            display, config, EGL14.EGL_NO_CONTEXT,
            intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, *priority, EGL14.EGL_NONE), 0,
        )
        check(context != EGL14.EGL_NO_CONTEXT) { "eglCreateContext failed" }
        surface = EGL14.eglCreatePbufferSurface(
            display, config, intArrayOf(EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE), 0,
        )
        check(EGL14.eglMakeCurrent(display, surface, surface, context)) { "eglMakeCurrent failed" }

        program = DevelopProgram(forExport = true)
        quad = FullscreenQuad()
        filmHalo = FilmHalo(quad)
        lutTexture = LutTexture()
        filmTextures = FilmTextures()
        shadingTexture = ShadingTexture()
        baseTexture = ImageTexture(ImageTexture.BASE_UNIT)
        bloomHaloTexture = ImageTexture(ImageTexture.BLOOM_HALO_UNIT)
        bloomTailTexture = ImageTexture(ImageTexture.BLOOM_TAIL_UNIT)
        flareTexture = ImageTexture(ImageTexture.FLARE_UNIT)
        maskTexture = MaskTexture()
        depthTexture = DepthTexture()
        brushTexture = BrushTexture()
        bokehTexture = BokehTexture(quad)
        fxTexture = FxTexture()
        inputTexture = GlUtil.createTexture(GLES30.GL_NEAREST)
        outputTexture = GlUtil.createTexture(GLES30.GL_NEAREST)
        val ids = IntArray(1)
        GLES30.glGenFramebuffers(1, ids, 0)
        framebuffer = ids[0]
        denoiser = WaveletDenoise(quad, GLES30.GL_NEAREST)
        scanner = ScanUpscaler(quad)
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glDisable(GLES30.GL_DITHER)
    }

    /**
     * Read back 16-bit samples (8 bytes per pixel) when the driver offers that for the RGBA16UI target (Pixel 9
     * Pro does: half the readback time); else 32-bit, the format GLES always allows. Known after the first draw.
     */
    private var shortSamples: Boolean? = null

    /** Bytes per sample of [render]/[renderPreview] output: 2 or 4. Valid after the first render. */
    val bytesPerSample: Int get() = if (shortSamples == true) 2 else 4

    private fun readsShorts(): Boolean {
        val f = IntArray(2)
        GLES30.glGetIntegerv(GLES30.GL_IMPLEMENTATION_COLOR_READ_FORMAT, f, 0)
        GLES30.glGetIntegerv(GLES30.GL_IMPLEMENTATION_COLOR_READ_TYPE, f, 1)
        return f[0] == GLES30.GL_RGBA_INTEGER && f[1] == GLES30.GL_UNSIGNED_SHORT
    }

    /** Smallest grain cell for [render] (see SampleGeometry.minGrainPx). */
    var minGrainPx = 1f

    fun setImageSize(width: Int, height: Int) {
        imageWidth = width
        imageHeight = height
    }

    private fun uploadInput(width: Int, height: Int, pixels: ByteBuffer) {
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, inputTexture)
        if (width == inputWidth && height == inputHeight) {
            GlUtil.uploadHalfRgbSub(width, height, pixels)
        } else {
            GlUtil.uploadHalfRgb(width, height, pixels)
            inputWidth = width
            inputHeight = height
        }
    }

    /**
     * Develops the full-resolution region [out] and reads it back.
     *
     * [input] holds RGB half floats for [inRect], which must contain every source
     * pixel [out] needs (lens geometry + denoise neighbourhood), so tiles match
     * seamlessly. [output] receives out.width*out.height*4 values in 0..65535, [bytesPerSample] bytes each.
     *
     * [scale] > 1 (film scan export): [out] is in output pixels, [scale] times the photo's; the input is first upscaled
     * by [scale] ([ScanUpscaler]) and [inRect] must have even edges, so the upscaled grid is whole pixels that line up
     * with the output's (an integer number of output pixels from the photo's origin).
     */
    fun render(params: ShaderParams, input: ByteBuffer, inRect: PixelRect, out: PixelRect, output: ByteBuffer, scale: Float = 1f) {
        bindInputs(params)
        uploadInput(inRect.width, inRect.height, input)
        var texture = denoised(params, inRect.width, inRect.height, 1f)
        var texW = inRect.width
        var texH = inRect.height
        if (scale > 1f) {
            if (scanner.supported) {
                texW = Math.round(inRect.width * scale)
                texH = Math.round(inRect.height * scale)
                texture = scanner.apply(texture, inRect.width, inRect.height, texW, texH, params.denoise)
            } // else: no float targets, the develop shader samples the source as it is at the finer pitch
        }
        val geometry = SampleGeometry(texW, texH, inRect, out, imageWidth, imageHeight, minGrainPx, scale)
        draw(params, geometry, out.width, out.height, output, texture)
    }

    /**
     * Develops the whole photo from its downscaled [preview] into a [width] x [height]
     * image (thumbnails), the way the on-screen fit view does: spatial effects are
     * scaled by the preview's footprint. [output] receives width*height*4 values in 0..65535, [bytesPerSample] bytes each.
     */
    fun renderPreview(params: ShaderParams, preview: PreviewImage, width: Int, height: Int, output: ByteBuffer) =
        drawPreview(params, preview, width, height, output)

    /** [renderPreview] without reading the picture back: it stays on the GPU for [present]. */
    fun developPreview(params: ShaderParams, preview: PreviewImage, width: Int, height: Int) = drawPreview(params, preview, width, height, null)

    /** Pictures go into [target] from now on, a video encoder's input ([present]). */
    fun attach(target: Surface) {
        window = EGL14.eglCreateWindowSurface(display, config, target, intArrayOf(EGL14.EGL_NONE), 0)
        check(window != EGL14.EGL_NO_SURFACE) { "No surface on the video encoder: 0x${EGL14.eglGetError().toString(16)}" }
        presentProgram = GlUtil.createProgram(ShaderSources.DENOISE_VERT, PRESENT_FRAG)
    }

    /** Sends the last picture drawn to the attached surface, as the frame shown at [ptsNs]. */
    fun present(ptsNs: Long) {
        check(EGL14.eglMakeCurrent(display, window, window, context)) { "eglMakeCurrent failed on the encoder" }
        try {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, outputWidth, outputHeight)
            GLES30.glUseProgram(presentProgram)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, outputTexture)
            GLES30.glUniform1i(GLES30.glGetUniformLocation(presentProgram, "uPicture"), 0)
            GLES30.glUniform1i(GLES30.glGetUniformLocation(presentProgram, "uHeight"), outputHeight)
            quad.draw()
            val error = GLES30.glGetError()
            check(error == GLES30.GL_NO_ERROR) { "GL error 0x${error.toString(16)} on the encoder's surface" }
            EGLExt.eglPresentationTimeANDROID(display, window, ptsNs)
            check(EGL14.eglSwapBuffers(display, window)) { "The video encoder took no picture" }
        } finally {
            EGL14.eglMakeCurrent(display, surface, surface, context)
        }
    }

    private fun drawPreview(params: ShaderParams, preview: PreviewImage, width: Int, height: Int, output: ByteBuffer?) {
        bindInputs(params)
        uploadInput(preview.width, preview.height, preview.pixels)
        val input = PixelRect(0, 0, preview.fullWidth, preview.fullHeight)
        val out = PixelRect(0, 0, params.lens.outputWidth, params.lens.outputHeight)
        val geometry = SampleGeometry(preview.width, preview.height, input, out, preview.fullWidth, preview.fullHeight)
        draw(params, geometry, width, height, output, denoised(params, preview.width, preview.height, preview.width.toFloat() / preview.fullWidth))
    }

    private fun bindInputs(params: ShaderParams) {
        lutTexture.bind(params.lut)
        filmTextures.bind(params.film)
        shadingTexture.bind(params.lens.info.shading)
        baseTexture.bind(params.base)
        bloomHaloTexture.bind(params.bloomHalo)
        bloomTailTexture.bind(params.bloomTail)
        flareTexture.bind(params.flareSource)
        maskTexture.bind(params.skinMask, params.retouchMap)
        depthTexture.bind(params.depthMap, params.base, params.depthEdge)
        brushTexture.bind(params.layers.brush)
        bokehTexture.bind(params) // after the brush atlas and depth map: its mask pass reads them
        fxTexture.bind(params.fx.data)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    /** The input texture, or its copy through the wavelet denoise pre-pass when denoise is on (see WaveletDenoise). */
    private fun denoised(p: ShaderParams, w: Int, h: Int, pixelScale: Float): Int {
        uploads++ // every render uploads new pixels
        denoisedInput = denoiser.active(p.denoise, p.colorDenoise)
        if (!denoisedInput) return inputTexture
        return denoiser.apply(inputTexture, uploads, w, h, pixelScale, p.denoise, p.colorDenoise)
    }

    /** Draws [input] on unit 0 into a [width] x [height] target and reads it back into [output], if there is one. */
    private fun draw(params: ShaderParams, geometry: SampleGeometry, width: Int, height: Int, output: ByteBuffer?, input: Int) {
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        if (width != outputWidth || height != outputHeight) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, outputTexture)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16UI, width, height, 0,
                GLES30.GL_RGBA_INTEGER, GLES30.GL_UNSIGNED_SHORT, null,
            )
            GLES30.glFramebufferTexture2D(
                GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, outputTexture, 0,
            )
            val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
            check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) { "Framebuffer incomplete: 0x${status.toString(16)}" }
            outputWidth = width
            outputHeight = height
        }

        GLES30.glViewport(0, 0, width, height)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, input)
        val program = if (params.editor) {
            editorProgram ?: DevelopProgram(forExport = true, Shaders.fragment(forExport = true, editor = true)).also { editorProgram = it }
        } else {
            program
        }
        program.bind(params, geometry, 1f, 1f, flipY = false) // framebuffer row 0 = output row 0
        program.setDenoisePre(denoisedInput)
        if (params.editor) {
            // Their units are the denoise passes' too, so they go on right before the draw.
            val halo = filmHalo.bind(params, framebuffer)
            toneTexture.bind(params)
            program.use()
            if (halo) program.setFilmHalo(params)
        }
        quad.draw()

        if (output != null) {
            if (shortSamples == null) shortSamples = readsShorts()
            output.position(0)
            GLES30.glReadPixels(
                0, 0, width, height, GLES30.GL_RGBA_INTEGER,
                if (shortSamples == true) GLES30.GL_UNSIGNED_SHORT else GLES30.GL_UNSIGNED_INT, output,
            )
        }
        val error = GLES30.glGetError()
        check(error == GLES30.GL_NO_ERROR) { "GL error 0x${error.toString(16)} during export" }
    }

    override fun close() {
        GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
        GLES30.glDeleteTextures(2, intArrayOf(inputTexture, outputTexture), 0)
        denoiser.release()
        scanner.release()
        quad.release()
        lutTexture.release()
        filmTextures.release()
        shadingTexture.release()
        baseTexture.release()
        bloomHaloTexture.release()
        bloomTailTexture.release()
        flareTexture.release()
        maskTexture.release()
        depthTexture.release()
        brushTexture.release()
        bokehTexture.release()
        fxTexture.release()
        program.release()
        if (presentProgram != 0) GLES30.glDeleteProgram(presentProgram)
        editorProgram?.release()
        toneTexture.release()
        filmHalo.release()
        EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        EGL14.eglDestroySurface(display, surface)
        if (window != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(display, window)
        EGL14.eglDestroyContext(display, context)
        EGL14.eglReleaseThread()
        // No eglTerminate: the display is shared with the on-screen GLSurfaceView.
    }

    private companion object {
        // EGL_IMG_context_priority
        const val EGL_CONTEXT_PRIORITY_LEVEL_IMG = 0x3100
        const val EGL_CONTEXT_PRIORITY_LOW_IMG = 0x3103

        // EGL_ANDROID_recordable
        const val EGL_RECORDABLE_ANDROID = 0x3142

        /** The 16-bit picture on an 8-bit surface: its row 0 is the top one, and a little noise keeps skies from banding. */
        const val PRESENT_FRAG = """#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;
uniform usampler2D uPicture;
uniform int uHeight;
out vec4 fragColor;
float noise(vec2 p) {
    vec3 q = fract(vec3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
void main() {
    ivec2 at = ivec2(gl_FragCoord.xy);
    vec3 c = vec3(texelFetch(uPicture, ivec2(at.x, uHeight - 1 - at.y), 0).rgb) / 65535.0;
    float d = noise(gl_FragCoord.xy) + noise(gl_FragCoord.xy + 71.7) - 1.0;
    fragColor = vec4(c + d * 0.5 / 255.0, 1.0);
}
"""
    }
}
