package app.rawboy.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLExt
import android.opengl.EGLSurface
import android.opengl.GLES30
import android.util.Log
import android.view.Surface
import app.rawboy.rawvideo.RawVideoFormat
import app.rawboy.rawvideo.RawVideoZoom
import app.rawboy.rawvideo.VideoDenoise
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
 * With [viewfinder] (a live take's) its context joins the viewfinder's share group where the phone allows it, and the take's
 * uploads and developed pictures are shown there too ([ViewfinderShare]).
 *
 * Must be created, rendered on, and [close]d from a single dedicated export thread.
 */
class RawVideoFrameRenderer(
    surface: Surface,
    val outputWidth: Int,
    val outputHeight: Int,
    val tenBit: Boolean = false,
    private val viewfinder: RawPreviewFrames? = null,
) : AutoCloseable {

    private var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
    private var context: EGLContext = EGL14.EGL_NO_CONTEXT
    private var eglSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var eglConfig: EGLConfig? = null
    private var closed = false

    /** The viewfinder's context whose share group this one is in: its textures are the viewfinder's too. Null = apart. */
    private var group: EGLContext? = null

    /** The developed pictures shown in the viewfinder ([ViewfinderShare.pictures]) and what they are drawn into. */
    private var pictures: PictureRing? = null
    private val pictureTargets = HashMap<SharedPicture, Pair<RenderTarget, RenderTarget>>()

    private val quad: FullscreenQuad
    private val rawLinearize: RawLinearizeProgram

    /** The graded path's programs ([renderFrame]): made on first use, since compiling the develop shader takes ~5 s. */
    private var graded: Graded? = null

    /** The Log path's one pass ([renderLogFrame]), made on first use. */
    private var appleLog: AppleLogPassProgram? = null

    /** Pass 1 for decoded video frames ([renderExternalFrame]), made on first use. */
    private var external: ExternalLinearizeProgram? = null

    private val linear = RenderTarget()
    private val settled = RawVideoZoom.Settled()

    /**
     * Share of the output's width and height the look is developed at (1 = all of it); below 1 the picture is enlarged
     * into the encoder. A live recorder lowers it when the GPU can't keep up: softer frames instead of lost ones.
     */
    var developScale = 1f

    /** The developed picture while [developScale] is below 1. */
    private val reduced = RenderTarget(if (tenBit) GLES30.GL_RGB10_A2 else GLES30.GL_RGBA8)

    /** CPU time (ns) the last frame spent handing the raw to the GPU and in the encoder's swap. */
    var uploadNs = 0L
        private set
    var swapNs = 0L
        private set

    /** The denoise's output, two in turn: each frame reads the last one's as its history. */
    private val denoised = arrayOf(RenderTarget(), RenderTarget())
    private var denoiseAt = 0
    private var denoiseLastFrame = Int.MIN_VALUE
    private var denoiseSize = 0L
    private var denoiseZoom = 1f
    private var denoiseProgram: VideoDenoiseProgram? = null
    private val small = RenderTarget()
    private val halo = RenderTarget()

    /** GPU time per stage of a graded frame, logged every 5 s (tag RawBoyVideo): where a 4K take loses its frames. */
    private var timer: GpuTimer? = null

    /** Cached identity LensTransform matching the uncropped rotated linear frame (fullW x fullH). */
    private var cachedIdentityLens: app.rawboy.lens.LensTransform? = null

    private fun identityLens(w: Int, h: Int): app.rawboy.lens.LensTransform {
        val existing = cachedIdentityLens
        if (existing != null && existing.outputWidth == w && existing.outputHeight == h) return existing
        return app.rawboy.lens.LensTransform(
            app.rawboy.lens.LensInfo.none(w, h),
            app.rawboy.develop.DevelopParams(),
        ).also { cachedIdentityLens = it }
    }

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
     * stamps [presentationTimeNs], and swaps the surface buffer to the hardware encoder. [zoom]: digital zoom, the
     * centre 1 / [zoom] of the frame ([RawVideoZoom]).
     */
    fun renderFrame(
        frame: RawPreviewFrame,
        rotation: Int,
        params: ShaderParams,
        presentationTimeNs: Long,
        frameIndex: Int,
        cropX: Float = 1f,
        cropY: Float = 1f,
        exposureGain: Float = 1f,
        denoise: VideoDenoise.Strength? = null,
        noiseProfile: FloatArray? = null,
        iso: Int = 0,
        binned: Boolean = false,
        uploaded: RawUploads.Uploaded? = null,
        zoom: Float = 1f,
    ) {
        check(!closed) { "RawVideoFrameRenderer already closed" }

        val swap = rotation % 180 != 0
        val fullW = if (swap) frame.height else frame.width
        val fullH = if (swap) frame.width else frame.height
        // The demosaic follows the part of the frame the file shows: a 16:9 cut of a 4:3 sensor for 1080p still bins.
        val croppedW = (fullW * cropX).roundToInt().coerceAtLeast(1)
        val croppedH = (fullH * cropY).roundToInt().coerceAtLeast(1)
        // [binned]: the 2x2 bin even for 4K (high ISO, Camera's experimental setting): no 5x5 demosaic to sharpen the
        // noise, and the 2x upscale softens it (about a third less per pixel), for ~1080p detail and a cheaper pass.
        val fullRes = !binned && RawVideoFormat.needsFullResDemosaic(outputWidth, outputHeight, croppedW, croppedH)
        val pass = RawVideoZoom.pass(fullW, fullH, zoom, fullRes, binned, settled.frame(zoom))
        val linearW = pass.width
        val linearH = pass.height

        // Pass 1: 16-bit Bayer RAW -> upright scene-linear Rec.2020 (RGBA16F, mipmapped).
        // Uses full-res 5x5 Malvar-He-Cutler demosaic for 4K exports and fast 2x2 binning for 1080p.
        val t = timer ?: GpuTimer(GPU_STAGES, "RawBoyVideo").also { timer = it }
        t.begin(GPU_LINEARIZE)
        load(frame, uploaded)
        linear.ensure(linearW, linearH, mipmapped = false)
        linear.bindForDrawing()
        rawLinearize.draw(
            quad = quad,
            frame = frame,
            rotation = rotation,
            mirror = false,
            zoom = zoom,
            cropX = 1f,
            cropY = 1f,
            scale = exposureGain,
            demosaic = pass.demosaic,
        )
        // Denoise (shaders/video_denoise.frag) in the linearize stage's time: thresholds from the frame's own noise.
        var source = linear
        if (denoise != null) {
            val (s, o) = VideoDenoise.profileOf(noiseProfile, iso).let { it[0] to it[1] }
            val rowMajor = FloatArray(9) { i -> frame.color[(i % 3) * 3 + i / 3] }
            val model = VideoDenoise.model(s, o, frame.wb, rowMajor, exposureGain, binned = !pass.demosaic)
            source = denoisePass(linearW, linearH, model, denoise, frameIndex, zoom)
        }
        t.end()
        developLinear(
            source, linearW, linearH, fullW, fullH, params, presentationTimeNs, frameIndex, cropX, cropY, t, rotation, frame.timestampNs,
        )
    }

    /**
     * Runs the denoise over [linear] with the last output as history (only when [frameIndex] follows the last frame
     * denoised, and size and zoom are the same) into the next of [denoised], which it returns.
     */
    private fun denoisePass(w: Int, h: Int, model: VideoDenoise.Model, strength: VideoDenoise.Strength, frameIndex: Int, zoom: Float): RenderTarget {
        val size = (w.toLong() shl 32) or h.toLong()
        val hasPrev = size == denoiseSize && frameIndex == denoiseLastFrame + 1 && zoom == denoiseZoom
        denoiseZoom = zoom
        denoiseSize = size
        denoiseLastFrame = frameIndex
        val out = denoised[denoiseAt]
        val prev = denoised[1 - denoiseAt]
        denoiseAt = 1 - denoiseAt
        out.ensure(w, h, mipmapped = false)
        val program = denoiseProgram ?: VideoDenoiseProgram().also { denoiseProgram = it }
        out.bindForDrawing()
        program.draw(quad, linear.texture, if (hasPrev) prev.texture else linear.texture, hasPrev, model, strength)
        return out
    }

    /** [frame]'s samples for the first pass: already on the GPU ([uploaded]), or uploaded now. */
    private fun load(frame: RawPreviewFrame, uploaded: RawUploads.Uploaded?) {
        if (uploaded != null) {
            rawLinearize.use(uploaded)
            uploadNs = uploads?.lastUploadNs ?: 0L
        } else {
            val start = System.nanoTime()
            rawLinearize.upload(frame)
            uploadNs = System.nanoTime() - start
        }
    }

    private var uploads: RawUploads? = null

    /**
     * From now on [queue]'s frames are uploaded on a thread of their own: take them from the result, not from the queue.
     * Null when the phone gives no second context; then [renderFrame] uploads them itself.
     */
    fun startUploads(queue: RawPreviewFrames, threadPriority: Int? = null): RawUploads? {
        check(!closed && uploads == null)
        uploads = runCatching {
            RawUploads(display, eglConfig!!, context, queue, threadPriority, viewfinder.takeIf { group != null }, group)
        }
            .onFailure { Log.w("RawBoyRawRec", "raw frames are uploaded on the encoding thread", it) }.getOrNull()
        return uploads
    }

    /**
     * Compiles the graded path's programs ahead of the first [renderFrame] (the develop shader takes seconds to compile
     * without a cached binary), so a live recorder can do it while it warms up instead of stalling its first frame.
     * [params]: the look the take starts with, whose develop shader is made.
     */
    fun prepareGraded(params: ShaderParams?) {
        check(!closed) { "RawVideoFrameRenderer already closed" }
        val g = graded ?: Graded().also { graded = it }
        params?.let { g.programs.of(it) }
        if (group != null && pictures == null) pictures = PictureRing(group).also { viewfinder?.share?.pictures = it }
    }

    /** What a live recorder draws now for [wanted]: see [LivePrograms.drawable]. */
    fun drawable(wanted: ShaderParams): ShaderParams = graded?.programs?.drawable(wanted) ?: wanted

    /**
     * Grades one frame of an already encoded video: [textureId] is a `GL_TEXTURE_EXTERNAL_OES` texture in this
     * renderer's context (a [android.graphics.SurfaceTexture] a video decoder renders into, latched with
     * `updateTexImage` and sampled through [texMatrix]), [transfer] how its pixels are encoded, [rotation] the clockwise
     * turn that makes the decoded frame upright. The frame is decoded to scene-linear Rec.2020 (Apple Log 0.18 = grey,
     * as the Log recorder wrote raw units), then goes through the same copies and develop as [renderFrame].
     */
    fun renderExternalFrame(
        textureId: Int,
        texMatrix: FloatArray,
        frameWidth: Int,
        frameHeight: Int,
        transfer: VideoTransfer,
        rotation: Int,
        params: ShaderParams,
        presentationTimeNs: Long,
        frameIndex: Int,
    ) {
        check(!closed) { "RawVideoFrameRenderer already closed" }
        val swap = rotation % 180 != 0
        val fullW = if (swap) frameHeight else frameWidth
        val fullH = if (swap) frameWidth else frameHeight
        linear.ensure(fullW, fullH, mipmapped = false)
        linear.bindForDrawing()
        val program = external ?: ExternalLinearizeProgram().also { external = it }
        program.draw(quad, textureId, texMatrix, transfer, rotation)
        developLinear(linear, fullW, fullH, fullW, fullH, params, presentationTimeNs, frameIndex)
    }

    /**
     * Copies from [linear] (upright scene-linear Rec.2020), then develops it into the encoder surface and swaps. Only
     * the centred [cropX] × [cropY] share of the picture is drawn, covering the encoder (a 16:9 file from a 4:3 frame).
     */
    private fun developLinear(
        source: RenderTarget,
        linearW: Int,
        linearH: Int,
        fullW: Int,
        fullH: Int,
        params: ShaderParams,
        presentationTimeNs: Long,
        frameIndex: Int,
        cropX: Float = 1f,
        cropY: Float = 1f,
        t: GpuTimer? = null,
        rotation: Int = 0,
        sensorNs: Long = 0L,
    ) {
        val g = graded ?: Graded().also { graded = it }
        val copyProgram = g.copyProgram
        val boostProgram = g.boostProgram
        val lutTexture = g.lutTexture
        val filmTextures = g.filmTextures
        val shadingTexture = g.shadingTexture
        val maskTexture = g.maskTexture

        // Whole-image ~512 px base + highlight-boosted halation copy (matches ViewfinderRenderer)
        t?.begin(GPU_COPIES)
        val scale = BASE_MAX_DIMENSION.toFloat() / max(linearW, linearH)
        val sw = max(1, (linearW * scale).roundToInt())
        val sh = max(1, (linearH * scale).roundToInt())
        val picture = viewfinder?.share?.takeIf { it.wanted }?.let { pictures?.take() }
        val targets = picture?.let(::targetsOf)
        val small = targets?.second ?: this.small
        small.ensure(sw, sh, mipmapped = false)
        small.bindForDrawing()
        copyProgram.draw(quad, source.texture, linearW, linearH, sw, sh)

        val needHalo = params.bloom > 0f || (params.film != null && params.filmAmount > 0f && params.halation > 0f)
        if (needHalo) {
            halo.ensure(sw, sh, mipmapped = false)
            halo.bindForDrawing()
            boostProgram.draw(quad, small.texture)
        }
        // Bloom and halation gathered once on the copy instead of per output pixel (BloomPrepass, HalationPrepass: ~10 ms a 1440 x 1920 frame less on the Pixel 9 Pro).
        if (params.bloom > 0f) g.bloomPrepass.draw(quad, halo.texture, sw, sh, params.exposure)
        val haloPre = needHalo && HalationPrepass.applies(params)
        if (haloPre) g.halationPrepass.draw(quad, halo.texture, sw, sh, fullW, fullH, params)

        t?.end()
        // Pass 2: Develop directly into the encoder window surface (cover-fit, y-flipped to top-down)
        val scaled = developScale < 1f
        val drawW = if (scaled) (outputWidth * developScale).roundToInt() and 1.inv() else outputWidth
        val drawH = if (scaled) (outputHeight * developScale).roundToInt() and 1.inv() else outputHeight
        // Shown in the viewfinder too: drawn into a texture at any size, then copied.
        val offscreen = targets?.first ?: reduced.takeIf { scaled }
        if (offscreen != null) {
            offscreen.ensure(drawW, drawH, mipmapped = false)
            offscreen.bindForDrawing()
        } else {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, outputWidth, outputHeight)
        }

        lutTexture.bind(params.lut)
        filmTextures.bind(params.film)
        shadingTexture.bind(params.lens.info.shading)
        bindUnit(ImageTexture.BASE_UNIT, small.texture)
        bindUnit(
            ImageTexture.BLOOM_HALO_UNIT,
            when {
                haloPre -> g.halationPrepass.texture
                needHalo && halo.texture != 0 -> halo.texture
                else -> small.texture
            },
        )
        bindUnit(ImageTexture.BLOOM_TAIL_UNIT, if (params.bloom > 0f) g.bloomPrepass.texture else small.texture)
        maskTexture.bind(params.skinMask)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, source.texture)

        val lens = if (params.lens.outputWidth == fullW && params.lens.outputHeight == fullH) {
            params.lens
        } else {
            identityLens(fullW, fullH)
        }
        val outW = lens.outputWidth
        val outH = lens.outputHeight
        val cx = cropX.coerceIn(0.05f, 1f)
        val cy = cropY.coerceIn(0.05f, 1f)
        val shownW = outW * cx
        val shownH = outH * cy
        val cover = max(outputWidth / shownW, outputHeight / shownH)
        val uvRect = floatArrayOf((1f - cx) / 2f, (1f - cy) / 2f, cx, cy)
        val geometry = SampleGeometry(
            textureWidth = linearW,
            textureHeight = linearH,
            input = PixelRect(0, 0, fullW, fullH),
            output = PixelRect(0, 0, outW, outH),
            imageWidth = fullW,
            imageHeight = fullH,
        )
        val develop = g.programs.of(params)
        develop.bind(
            p = params,
            g = geometry,
            scaleX = shownW * cover / outputWidth,
            scaleY = shownH * cover / outputHeight,
            flipY = true,
            uvRect = uvRect,
            lens = lens,
        )
        develop.bindLiveCopies(params, sw, sh)
        develop.setHaloPre(haloPre)
        develop.setGrainFrame((frameIndex % GRAIN_FRAME_PERIOD).toFloat())
        t?.begin(GPU_DEVELOP)
        quad.draw()
        offscreen?.enlargeToWindow(outputWidth, outputHeight)
        t?.end()
        t?.endFrame()
        if (picture != null) {
            picture.texture = targets!!.first.texture
            picture.base = small.texture
            picture.width = drawW
            picture.height = drawH
            picture.baseWidth = sw
            picture.baseHeight = sh
            picture.cropX = cx
            picture.cropY = cy
            picture.rotation = rotation
            picture.timestampNs = sensorNs
            picture.ready = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
            GLES30.glFlush()
            // Before the swap, which waits for the encoder.
            pictures?.publish(picture)
            viewfinder?.onFrame?.invoke()
        }
        present(presentationTimeNs)
    }

    /** [picture]'s targets (the developed picture, the linear copy), free to be drawn: nobody reads them any more. */
    private fun targetsOf(picture: SharedPicture): Pair<RenderTarget, RenderTarget> {
        if (picture.read != 0L) {
            GLES30.glWaitSync(picture.read, 0, GLES30.GL_TIMEOUT_IGNORED)
            GLES30.glDeleteSync(picture.read)
            picture.read = 0L
        }
        if (picture.ready != 0L) GLES30.glDeleteSync(picture.ready)
        picture.ready = 0L
        return pictureTargets.getOrPut(picture) {
            RenderTarget(if (tenBit) GLES30.GL_RGB10_A2 else GLES30.GL_RGBA8) to RenderTarget()
        }
    }

    /** The take ends: the picture on the screen stays, for the viewfinder to delete; the rest goes. */
    private fun closePictures() {
        val ring = pictures ?: return
        pictures = null
        viewfinder?.share?.let { if (it.pictures === ring) it.pictures = null }
        for (picture in ring.close()) {
            for (sync in longArrayOf(picture.ready, picture.read)) if (sync != 0L) GLES30.glDeleteSync(sync)
            pictureTargets.remove(picture)?.let { (developed, base) ->
                developed.release()
                base.release()
            }
        }
        for ((developed, base) in pictureTargets.values) {
            developed.releaseFramebuffer()
            base.releaseFramebuffer()
        }
        pictureTargets.clear()
    }

    /** Compiles the Log pass ahead of the first [renderLogFrame], so a recorder can do it before frames arrive. */
    fun prepareLog() {
        check(!closed) { "RawVideoFrameRenderer already closed" }
        if (appleLog == null) appleLog = AppleLogPassProgram()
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
        binned: Boolean = false,
        uploaded: RawUploads.Uploaded? = null,
        zoom: Float = 1f,
    ) {
        check(!closed) { "RawVideoFrameRenderer already closed" }

        val swap = rotation % 180 != 0
        val fullW = if (swap) frame.height else frame.width
        val fullH = if (swap) frame.width else frame.height
        val croppedFullW = (fullW * cropX).roundToInt().coerceAtLeast(1)
        val croppedFullH = (fullH * cropY).roundToInt().coerceAtLeast(1)
        val fullRes = !binned && RawVideoFormat.needsFullResDemosaic(outputWidth, outputHeight, croppedFullW, croppedFullH)
        val pass = RawVideoZoom.pass(fullW, fullH, zoom, fullRes, binned, settled.frame(zoom))
        val linearW = pass.width
        val linearH = pass.height

        load(frame, uploaded)
        linear.ensure(linearW, linearH, mipmapped = false)
        linear.bindForDrawing()
        rawLinearize.draw(
            quad = quad,
            frame = frame,
            rotation = rotation,
            mirror = false,
            zoom = zoom,
            cropX = 1f,
            cropY = 1f,
            scale = exposureGain,
            demosaic = pass.demosaic,
        )

        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glViewport(0, 0, outputWidth, outputHeight)
        val appleLogProgram = appleLog ?: AppleLogPassProgram().also { appleLog = it }
        appleLogProgram.draw(quad, linear.texture, cropX = cropX, cropY = cropY)

        present(presentationTimeNs)
    }

    private fun present(presentationTimeNs: Long) {
        EGLExt.eglPresentationTimeANDROID(display, eglSurface, presentationTimeNs)
        val start = System.nanoTime()
        if (!EGL14.eglSwapBuffers(display, eglSurface)) {
            error("eglSwapBuffers failed: 0x${EGL14.eglGetError().toString(16)}")
        }
        swapNs = System.nanoTime() - start
    }

    override fun close() {
        if (closed) return
        closed = true
        runCatching {
            if (display != EGL14.EGL_NO_DISPLAY && context != EGL14.EGL_NO_CONTEXT && eglSurface != EGL14.EGL_NO_SURFACE) {
                EGL14.eglMakeCurrent(display, eglSurface, eglSurface, context)
                uploads?.close()
                uploads = null
                closePictures()
                rawLinearize.release()
                timer?.release()
                timer = null
                linear.release()
                denoised.forEach { it.release() }
                denoiseProgram?.release()
                denoiseProgram = null
                small.release()
                halo.release()
                reduced.release()
                graded?.release()
                graded = null
                appleLog?.release()
                appleLog = null
                external?.release()
                external = null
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

        eglConfig = config
        eglSurface = EGL14.eglCreateWindowSurface(display, config, surface, intArrayOf(EGL14.EGL_NONE), 0)
        check(eglSurface != EGL14.EGL_NO_SURFACE) {
            "eglCreateWindowSurface failed: 0x${EGL14.eglGetError().toString(16)}"
        }

        // In the viewfinder's share group first; a phone that refuses that (or a view that has just gone) gets a context apart.
        val shown = viewfinder?.share?.context
        if (shown != null) {
            if (makeContext(config, shown)) group = shown
            Log.i("RawBoyRawRec", "the file and the viewfinder share their pictures: ${group != null}")
        }
        check(group != null || makeContext(config, EGL14.EGL_NO_CONTEXT)) {
            "no EGL context on the encoder's surface: 0x${EGL14.eglGetError().toString(16)}"
        }
    }

    /** Makes a context sharing with [group] current on [eglSurface]; false (and nothing left behind) when it can't. */
    private fun makeContext(config: EGLConfig, group: EGLContext): Boolean {
        val made = runCatching {
            EGL14.eglCreateContext(display, config, group, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0)
        }.getOrNull()
        if (made == null || made == EGL14.EGL_NO_CONTEXT) return false
        if (!EGL14.eglMakeCurrent(display, eglSurface, eglSurface, made)) {
            EGL14.eglDestroyContext(display, made)
            return false
        }
        context = made
        return true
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

    private class RenderTarget(private val format: Int = GLES30.GL_RGBA16F) {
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
                    GLES30.GL_TEXTURE_2D, level, format, lw, lh, 0, GLES30.GL_RGBA,
                    when (format) {
                        GLES30.GL_RGBA8 -> GLES30.GL_UNSIGNED_BYTE
                        GLES30.GL_RGB10_A2 -> GLES30.GL_UNSIGNED_INT_2_10_10_10_REV
                        else -> GLES30.GL_HALF_FLOAT
                    },
                    null,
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

        /** For a pass that draws the whole target: its old picture isn't kept. */
        fun bindForDrawing() {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
            discardOldPicture()
            GLES30.glViewport(0, 0, width, height)
        }

        /** Copies the picture, enlarged, onto the window surface. */
        fun enlargeToWindow(w: Int, h: Int) {
            GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, framebuffer)
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 0)
            GLES30.glBlitFramebuffer(0, 0, width, height, 0, 0, w, h, GLES30.GL_COLOR_BUFFER_BIT, GLES30.GL_LINEAR)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        }

        /** The texture stays, somebody else's to delete. */
        fun releaseFramebuffer() {
            if (framebuffer != 0) GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
            framebuffer = 0
        }

        fun release() {
            releaseFramebuffer()
            if (texture != 0) {
                GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
                texture = 0
            }
        }
    }

    private class Graded {
        val programs = LivePrograms()
        val copyProgram = BoxDownProgram()
        val boostProgram = SimplePassProgram(BOOST_FRAGMENT)
        // Compiled on the first take with film halation, or bloom.
        private val prepass = lazy { HalationPrepass() }
        val halationPrepass by prepass
        private val bloom = lazy { BloomPrepass() }
        val bloomPrepass by bloom
        val lutTexture = LutTexture()
        val filmTextures = FilmTextures()
        val shadingTexture = ShadingTexture()
        val maskTexture = MaskTexture()

        fun release() {
            programs.release()
            copyProgram.release()
            boostProgram.release()
            if (prepass.isInitialized()) halationPrepass.release()
            if (bloom.isInitialized()) bloomPrepass.release()
            lutTexture.release()
            filmTextures.release()
            shadingTexture.release()
            maskTexture.release()
        }
    }

    private class SimplePassProgram(fragment: String) {
        private val id = GlUtil.createProgram(VERTEX, fragment)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")

        fun draw(quad: FullscreenQuad, texture: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            quad.draw()
        }

        fun release() = GLES30.glDeleteProgram(id)
    }

    /** `shaders/video_denoise.frag`: this frame and the last output in, the denoised frame out. */
    private class VideoDenoiseProgram {
        private val id = GlUtil.createProgram(VERTEX, ShaderSources.VIDEO_DENOISE_FRAG)
        private val uCur = GLES30.glGetUniformLocation(id, "uCur")
        private val uPrev = GLES30.glGetUniformLocation(id, "uPrev")
        private val uHasPrev = GLES30.glGetUniformLocation(id, "uHasPrev")
        private val uNoiseA = GLES30.glGetUniformLocation(id, "uNoiseA")
        private val uNoiseB = GLES30.glGetUniformLocation(id, "uNoiseB")
        private val uTemporal = GLES30.glGetUniformLocation(id, "uTemporal")
        private val uSpatial = GLES30.glGetUniformLocation(id, "uSpatial")

        fun draw(
            quad: FullscreenQuad,
            current: Int,
            previous: Int,
            hasPrev: Boolean,
            model: VideoDenoise.Model,
            strength: VideoDenoise.Strength,
        ) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, current)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, previous)
            GLES30.glUniform1i(uCur, 0)
            GLES30.glUniform1i(uPrev, 1)
            GLES30.glUniform1f(uHasPrev, if (hasPrev) 1f else 0f)
            GLES30.glUniform3fv(uNoiseA, 1, model.a, 0)
            GLES30.glUniform3fv(uNoiseB, 1, model.b, 0)
            GLES30.glUniform1f(uTemporal, strength.temporal)
            GLES30.glUniform1f(uSpatial, strength.spatial)
            quad.draw()
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, 0)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        }

        fun release() = GLES30.glDeleteProgram(id)
    }

    /**
     * A decoded video frame (external OES texture, RGB as the driver converts it) -> upright scene-linear Rec.2020.
     * Same transfer maths and buffer turn as `ViewfinderRenderer`'s pass 1, so an export matches the player.
     */
    private class ExternalLinearizeProgram {
        private val id = GlUtil.createProgram(VERTEX, EXTERNAL_FRAGMENT)
        private val uFrame = GLES30.glGetUniformLocation(id, "uFrame")
        private val uTexMatrix = GLES30.glGetUniformLocation(id, "uTexMatrix")
        private val uRotation = GLES30.glGetUniformLocation(id, "uRotation")
        private val uTransfer = GLES30.glGetUniformLocation(id, "uTransfer")
        private val uScale = GLES30.glGetUniformLocation(id, "uScale")
        private val uColor = GLES30.glGetUniformLocation(id, "uColor")

        fun draw(quad: FullscreenQuad, texture: Int, texMatrix: FloatArray, transfer: VideoTransfer, rotation: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(android.opengl.GLES11Ext.GL_TEXTURE_EXTERNAL_OES, texture)
            GLES30.glUniform1i(uFrame, 0)
            GLES30.glUniformMatrix4fv(uTexMatrix, 1, false, texMatrix, 0)
            // A decoder's SurfaceTexture matrix only flips (and crops): the track's rotation is turned here,
            // unless the matrix already turns (its scale on the off-diagonal), as the viewfinder decides.
            val matrixRotates = kotlin.math.abs(texMatrix[1]) > kotlin.math.abs(texMatrix[0])
            GLES30.glUniform1i(uRotation, if (matrixRotates) 0 else ((rotation / 90) % 4 + 4) % 4)
            GLES30.glUniform1i(uTransfer, transfer.ordinal)
            GLES30.glUniform1f(uScale, transfer.linearScale)
            GLES30.glUniformMatrix3fv(uColor, 1, false, if (transfer.rec2020) IDENTITY3 else SRGB_TO_REC2020, 0)
            quad.draw()
            GLES30.glBindTexture(android.opengl.GLES11Ext.GL_TEXTURE_EXTERNAL_OES, 0)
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
        val GPU_STAGES = arrayOf("linearize", "copies", "develop")
        const val GPU_LINEARIZE = 0
        const val GPU_COPIES = 1
        const val GPU_DEVELOP = 2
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
        val IDENTITY3 = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)
        val SRGB_TO_REC2020 = floatArrayOf(
            0.6274040f, 0.0690970f, 0.0163916f,
            0.3292820f, 0.9195400f, 0.0880132f,
            0.0433136f, 0.0113612f, 0.8955950f,
        )

        // uTransfer follows VideoTransfer's order: 0 sRGB / Rec.709, 1 HLG, 2 Apple Log. Row 0 = top of the upright frame.
        const val EXTERNAL_FRAGMENT = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uFrame;
uniform mat4 uTexMatrix;
uniform int uRotation;
uniform int uTransfer;
uniform float uScale;
uniform mat3 uColor;
in vec2 vUp;
out vec4 fragColor;
vec3 hlgDecode(vec3 x) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    vec3 lo = (x * x) / 3.0;
    vec3 hi = (exp((x - c) / a) + b) / 12.0;
    return mix(lo, hi, step(vec3(0.5), x));
}
vec3 appleLogDecode(vec3 p) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, BETA = 0.69336945;
    float pt = C * (RT - R0) * (RT - R0);
    vec3 lo = sqrt(max(p, 0.0) / C) + R0;
    vec3 hi = exp2((p - BETA) / G) - B;
    return mix(lo, hi, step(vec3(pt), p));
}
void main() {
    float u = vUp.x;
    float v = vUp.y;
    vec2 b;
    if (uRotation == 1) b = vec2(v, 1.0 - u);
    else if (uRotation == 2) b = vec2(1.0 - u, 1.0 - v);
    else if (uRotation == 3) b = vec2(1.0 - v, u);
    else b = vec2(u, v);
    vec2 st = (uTexMatrix * vec4(b.x, 1.0 - b.y, 0.0, 1.0)).xy;
    vec3 c = clamp(texture(uFrame, st).rgb, 0.0, 1.0);
    vec3 lin;
    if (uTransfer == 2) lin = max(appleLogDecode(c), 0.0);
    else if (uTransfer == 1) lin = hlgDecode(c);
    else lin = mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
    fragColor = vec4(uColor * lin * uScale, 1.0);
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
