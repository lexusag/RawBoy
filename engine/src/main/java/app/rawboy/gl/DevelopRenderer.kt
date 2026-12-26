package app.rawboy.gl

import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.os.SystemClock
import app.rawboy.develop.ClipLevels
import java.util.concurrent.atomic.AtomicBoolean
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.roundToInt

/**
 * Renders the developed image into a GLSurfaceView: either the whole downscaled
 * preview (aspect-fit) or, when zoomed, a window into a full-resolution tile (1:1 at 100%, any scale with a pinch).
 */
class DevelopRenderer : GLSurfaceView.Renderer {
    private val lock = Any()
    private var image: PreviewImage? = null
    private var imageDirty = false
    private var detail: DetailTile? = null
    private var detailDirty = false

    @Volatile
    var params: ShaderParams? = null

    /** Frame around the photo in the fit and 100% views: width in pixels and its grey level (display-encoded). */
    @Volatile
    var frameWidth: Int = 0

    @Volatile
    var frameGrey: Float = FrameColor.GREY.level

    /** Extra empty space around the frame in the fit view, pixels (room for the mask tool's handles). */
    @Volatile
    var margin: Int = 0

    /** Paints clipped highlights red and crushed shadows blue (Pro's histogram, `clipWarning` in develop.glsl). */
    @Volatile
    var clipWarning: Boolean = false

    /**
     * The zoomed view's centre (full-resolution pixels) and scale (view pixels per full-resolution pixel, 1 = 100%),
     * set together so a frame never mixes them; null for fit-to-view.
     */
    @Volatile
    var zoom: Pair<Pair<Float, Float>, Float>? = null

    /** Called on the GL thread after each frame that drew the photo (not just the clear colour). */
    @Volatile
    var onPhotoDrawn: (() -> Unit)? = null

    /**
     * Called on the GL thread when an interactive frame was rendered at reduced resolution so the host can
     * schedule a single full-resolution settle redraw after [LiveRenderBudget.SETTLE_MS].
     */
    @Volatile
    var onNeedSettle: (() -> Unit)? = null

    /** Called on a background thread: something the last frame was drawn without is ready ([ImprintPass]). */
    @Volatile
    var onNeedFrame: (() -> Unit)? = null

    private val settlePending = AtomicBoolean(false)
    private val liveBudget = LiveRenderBudget()

    /** Marks the next rendered frame as a full-resolution settle draw. */
    fun requestSettle() {
        settlePending.set(true)
    }

    /** Clears any pending settle flag when a new interactive edit arrives before settle runs. */
    fun cancelSettle() {
        settlePending.set(false)
    }

    /** Draw with the photo editor's version of the shader from the first frame on, not only once it is needed: no wait when a slider first moves. */
    @Volatile
    var editor: Boolean = false

    /** From where on [clipWarning] marks a pixel in the photo editor. */
    @Volatile
    var clipLevels: ClipLevels = ClipLevels.FILE

    private var program: DevelopProgram? = null
    private var plainProgram: DevelopProgram? = null
    private var editorProgram: DevelopProgram? = null
    private var toneTexture: ToneTexture? = null
    private var filmHalo: FilmHalo? = null
    private var imprint: ImprintPass? = null

    /** Where the photo is on screen, and which part of it that is ([ImprintPass.draw]). */
    private var photoRect = FloatArray(4)
    private var photoPart = FloatArray(4)
    private var quad: FullscreenQuad? = null
    private var lutTexture: LutTexture? = null
    private var shadingTexture: ShadingTexture? = null
    private var baseTexture: ImageTexture? = null
    private var bloomHaloTexture: ImageTexture? = null
    private var bloomTailTexture: ImageTexture? = null
    private var flareTexture: ImageTexture? = null
    private var maskTexture: MaskTexture? = null
    private var depthTexture: DepthTexture? = null
    private var brushTexture: BrushTexture? = null
    private var filmTextures: FilmTextures? = null
    private var bokehTexture: BokehTexture? = null
    private var fxTexture: FxTexture? = null
    private var previewTexture = 0
    private var detailTexture = 0
    private var uploadedDetail: DetailTile? = null
    private var denoiser: WaveletDenoise? = null
    private var gpuTimer: GpuTimer? = null
    /**
     * Scale and streaming state of the last [TIMED_HISTORY] timed frames, by frame tag: GPU results come back frames
     * later, and must be judged at the scale that frame was drawn at, not the current one.
     */
    private val timedScale = FloatArray(TIMED_HISTORY)
    private val timedStreaming = BooleanArray(TIMED_HISTORY)
    private var timedFrames = 0L

    // Lazily allocated offscreen RGBA8 target used only on slow GPUs during continuous slider/gesture edits.
    private var liveFbo = 0
    private var liveRb = 0
    private var liveW = 0
    private var liveH = 0
    private var targetFbo = 0
    private var targetWidth = 1
    private var targetHeight = 1

    /** Upload counters: the denoise pre-pass caches by them. */
    private var previewVersion = 0
    private var detailVersion = 0
    private var denoisedInput = false
    private var viewWidth = 1
    private var viewHeight = 1

    fun setImage(newImage: PreviewImage?) = synchronized(lock) {
        image = newImage
        imageDirty = true
    }

    fun setDetail(tile: DetailTile?) = synchronized(lock) {
        detail = tile
        detailDirty = true
    }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        // A new context means all GL objects are gone: rebuild and re-upload.
        plainProgram = null
        editorProgram = null
        program = programFor(editor)
        quad = FullscreenQuad()
        toneTexture = ToneTexture()
        filmHalo = FilmHalo(quad!!)
        imprint = ImprintPass(quad!!) { onNeedFrame?.invoke() }
        lutTexture = LutTexture()
        shadingTexture = ShadingTexture()
        baseTexture = ImageTexture(ImageTexture.BASE_UNIT)
        bloomHaloTexture = ImageTexture(ImageTexture.BLOOM_HALO_UNIT)
        bloomTailTexture = ImageTexture(ImageTexture.BLOOM_TAIL_UNIT)
        flareTexture = ImageTexture(ImageTexture.FLARE_UNIT)
        maskTexture = MaskTexture()
        depthTexture = DepthTexture()
        brushTexture = BrushTexture()
        filmTextures = FilmTextures()
        bokehTexture = BokehTexture(quad!!)
        fxTexture = FxTexture()
        previewTexture = GlUtil.createTexture(GLES30.GL_LINEAR)
        detailTexture = GlUtil.createTexture(GLES30.GL_NEAREST) // 1:1, keep pixels crisp
        uploadedDetail = null
        denoiser = WaveletDenoise(quad!!, GLES30.GL_LINEAR)
        liveFbo = 0
        liveRb = 0
        liveW = 0
        liveH = 0
        timedFrames = 0L
        gpuTimer = GpuTimer(arrayOf("draw"), "RawBoyDevelop", ::onDrawTimed).apply { logEnabled = false }
        previewVersion++
        detailVersion++
        synchronized(lock) {
            imageDirty = true
            detailDirty = true
        }
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        viewWidth = width.coerceAtLeast(1)
        viewHeight = height.coerceAtLeast(1)
        GLES30.glViewport(0, 0, viewWidth, viewHeight)
    }

    override fun onDrawFrame(gl: GL10?) {
        val img: PreviewImage?
        val tile: DetailTile?
        val uploadImage: Boolean
        val uploadDetail: Boolean
        synchronized(lock) {
            img = image
            tile = detail
            uploadImage = imageDirty
            uploadDetail = detailDirty
            imageDirty = false
            detailDirty = false
        }
        var hadUpload = false
        if (uploadImage && img != null) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, previewTexture)
            GlUtil.uploadHalfRgb(img.width, img.height, img.pixels)
            previewVersion++
            hadUpload = true
        }
        if (uploadDetail) {
            uploadedDetail = tile?.also {
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, detailTexture)
                GlUtil.uploadHalfRgb(it.rect.width, it.rect.height, it.pixels)
                detailVersion++
                hadUpload = true
            }
        }

        val p = params
        if (p == null || img == null) {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, viewWidth, viewHeight)
            GLES30.glClearColor(0.07f, 0.07f, 0.07f, 1f)
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
            return
        }

        program = programFor(editor || p.editor)
        val settle = settlePending.getAndSet(false)
        val scale = if (hadUpload) 1f else liveBudget.scaleForFrame(SystemClock.uptimeMillis(), viewWidth, viewHeight, settle)
        val wasStreaming = liveBudget.streaming

        val timer = gpuTimer
        val timed = timer != null && timer.available && !hadUpload
        val cpuStartNs = if (!timed && !hadUpload) System.nanoTime() else 0L
        if (timed) {
            timedFrames++
            val slot = (timedFrames % TIMED_HISTORY).toInt()
            timedScale[slot] = scale
            timedStreaming[slot] = wasStreaming
            timer.frameTag = timedFrames
            timer.begin(0)
        }

        lutTexture!!.bind(p.lut)
        shadingTexture!!.bind(p.lens.info.shading)
        baseTexture!!.bind(p.base)
        bloomHaloTexture!!.bind(p.bloomHalo)
        bloomTailTexture!!.bind(p.bloomTail)
        flareTexture!!.bind(p.flareSource)
        maskTexture!!.bind(p.skinMask, p.retouchMap)
        depthTexture!!.bind(p.depthMap, p.base, p.depthEdge)
        brushTexture!!.bind(p.layers.brush)
        filmTextures!!.bind(p.film)
        bokehTexture!!.bind(p) // after the brush atlas and depth map: its mask pass reads them
        fxTexture!!.bind(p.fx.data)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)

        if (scale < 0.999f) {
            val w = (viewWidth * scale).roundToInt().coerceAtLeast(1)
            val h = (viewHeight * scale).roundToInt().coerceAtLeast(1)
            ensureLiveTarget(w, h)
            targetFbo = liveFbo
            targetWidth = w
            targetHeight = h
        } else {
            targetFbo = 0
            targetWidth = viewWidth
            targetHeight = viewHeight
        }
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, targetFbo)
        GLES30.glViewport(0, 0, targetWidth, targetHeight)
        GLES30.glClearColor(0.07f, 0.07f, 0.07f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)

        val z = zoom
        if (z != null) {
            drawZoomed(p, img, uploadedDetail, z.first, z.second)
        } else {
            drawFit(p, img)
        }
        program!!.setClipWarning(clipWarning)
        program!!.setDenoisePre(denoisedInput)
        if (program === editorProgram) bindEditor(p)
        quad!!.draw()
        imprint!!.draw(p, photoRect, photoPart, viewWidth, viewHeight)

        if (targetFbo != 0) {
            GLES30.glBindFramebuffer(GLES30.GL_READ_FRAMEBUFFER, targetFbo)
            GLES30.glBindFramebuffer(GLES30.GL_DRAW_FRAMEBUFFER, 0)
            GLES30.glBlitFramebuffer(
                0, 0, targetWidth, targetHeight,
                0, 0, viewWidth, viewHeight,
                GLES30.GL_COLOR_BUFFER_BIT, GLES30.GL_LINEAR,
            )
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, viewWidth, viewHeight)
            onNeedSettle?.invoke()
        }

        if (timed) {
            timer.endFrame()
        } else if (!hadUpload && cpuStartNs != 0L) {
            val cpuMs = (System.nanoTime() - cpuStartNs) / 1e6
            liveBudget.recordFrameMs(cpuMs, viewWidth, viewHeight, scale, wasStreaming, hadUpload = false)
        }
        onPhotoDrawn?.invoke()
    }

    private fun programFor(editor: Boolean): DevelopProgram =
        if (editor) {
            editorProgram ?: DevelopProgram(forExport = false, Shaders.fragment(forExport = false, editor = true)).also { editorProgram = it }
        } else {
            plainProgram ?: DevelopProgram(forExport = false).also { plainProgram = it }
        }

    /** The editor's textures share units with the denoise passes, so they go on right before the draw. */
    private fun bindEditor(p: ShaderParams) {
        val halo = filmHalo!!.bind(p, targetFbo)
        toneTexture!!.bind(p)
        program!!.use()
        if (halo) program!!.setFilmHalo(p)
        program!!.setClipLevels(clipLevels)
    }

    /** A timed frame's GPU time came back (GL thread): judged at the scale that frame was drawn at. */
    private fun onDrawTimed(totalMs: Double, @Suppress("UNUSED_PARAMETER") stageMs: DoubleArray) {
        val tag = gpuTimer?.completedTag ?: return
        // Too old to know how it was drawn (shouldn't happen: the timer keeps at most 4 frames in flight).
        if (timedFrames - tag >= TIMED_HISTORY) return
        val slot = (tag % TIMED_HISTORY).toInt()
        liveBudget.recordFrameMs(
            frameMs = totalMs,
            viewWidth = viewWidth,
            viewHeight = viewHeight,
            drawnScale = timedScale[slot],
            wasStreaming = timedStreaming[slot],
            hadUpload = false,
        )
    }

    private fun ensureLiveTarget(w: Int, h: Int) {
        if (liveFbo != 0 && liveW == w && liveH == h) return
        if (liveFbo == 0) {
            val ids = IntArray(1)
            GLES30.glGenFramebuffers(1, ids, 0)
            liveFbo = ids[0]
            GLES30.glGenRenderbuffers(1, ids, 0)
            liveRb = ids[0]
        }
        GLES30.glBindRenderbuffer(GLES30.GL_RENDERBUFFER, liveRb)
        GLES30.glRenderbufferStorage(GLES30.GL_RENDERBUFFER, GLES30.GL_RGBA8, w, h)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, liveFbo)
        GLES30.glFramebufferRenderbuffer(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_RENDERBUFFER, liveRb)
        liveW = w
        liveH = h
    }

    private fun drawFit(p: ShaderParams, img: PreviewImage) {
        val outW = p.lens.outputWidth
        val outH = p.lens.outputHeight
        val frame = frameWidth
        val r = ZoomMath.fitRect(viewWidth, viewHeight, outW, outH, frame + margin)
        val texture = denoised(p, previewTexture, "p$previewVersion", img.width, img.height, img.width.toFloat() / img.fullWidth)

        clearFrame(r[0], r[1], r[2], r[3])

        val sx = r[2] / viewWidth
        val sy = r[3] / viewHeight
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        val input = PixelRect(0, 0, img.fullWidth, img.fullHeight)
        val output = PixelRect(0, 0, outW, outH)
        val geometry = SampleGeometry(img.width, img.height, input, output, img.fullWidth, img.fullHeight)
        program!!.bind(p, geometry, sx, sy, flipY = true)
        photoRect = floatArrayOf(r[0], r[1], r[2], r[3])
        photoPart = floatArrayOf(0f, 0f, outW.toFloat(), outH.toFloat())
    }

    private fun drawZoomed(p: ShaderParams, img: PreviewImage, tile: DetailTile?, center: Pair<Float, Float>, scale: Float) {
        // Output = what's on screen; input = the loaded full-resolution tile. If the lens moves pixels outside the
        // tile while a new one loads, edges smear briefly. Between fit and 100% (pinch) the preview may be enough,
        // and it stands in while a tile for a new region or scale loads.
        val outW = p.lens.outputWidth
        val outH = p.lens.outputHeight
        val viewF = ZoomMath.viewRectF(center.first, center.second, viewWidth, viewHeight, outW, outH, scale, frameWidth)
        val view = ZoomMath.viewRect(center.first, center.second, viewWidth, viewHeight, outW, outH, scale, frameWidth)
        // The frame stays while zoomed: the photo shows inside it, like in the fit view.
        val w = viewF[2] * scale
        val h = viewF[3] * scale
        clearFrame((viewWidth - w) / 2f, (viewHeight - h) / 2f, w, h)
        val useTile = tile != null && !ZoomMath.previewSuffices(scale, img.width, img.fullWidth) &&
            (scale == 1f || tile.rect.contains(p.lens.sourceBounds(view, 0)))
        val geometry = if (useTile) {
            val t = tile!!.rect
            val texture = denoised(p, detailTexture, "d$detailVersion", t.width, t.height, 1f)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            if (texture == detailTexture) {
                // Pixels stay crisp from 100% up; below it, smooth. (The denoise output, shared with the fit view, stays linear.)
                val filter = if (scale >= 1f) GLES30.GL_NEAREST else GLES30.GL_LINEAR
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, filter)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, filter)
            }
            SampleGeometry(t.width, t.height, t, view, img.fullWidth, img.fullHeight, outputF = viewF)
        } else {
            val texture = denoised(p, previewTexture, "p$previewVersion", img.width, img.height, img.width.toFloat() / img.fullWidth)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            val input = PixelRect(0, 0, img.fullWidth, img.fullHeight)
            SampleGeometry(img.width, img.height, input, view, img.fullWidth, img.fullHeight, outputF = viewF)
        }
        program!!.bind(p, geometry, scaleX = w / viewWidth, scaleY = h / viewHeight, flipY = true)
        photoRect = floatArrayOf((viewWidth - w) / 2f, (viewHeight - h) / 2f, w, h)
        photoPart = viewF
    }

    /**
     * Frame: a band of neutral grey / white / black around the photo at ([left], [top], [width], [height]) (view
     * pixels, top-left origin), for judging exposure.
     */
    private fun clearFrame(left: Float, top: Float, width: Float, height: Float) {
        val frame = frameWidth
        if (frame <= 0) return
        val sx = targetWidth.toFloat() / viewWidth
        val sy = targetHeight.toFloat() / viewHeight
        val g = frameGrey
        GLES30.glEnable(GLES30.GL_SCISSOR_TEST)
        GLES30.glScissor(
            ((left - frame) * sx).toInt(), ((viewHeight - (top + height + frame)) * sy).toInt(), // GL origin is bottom-left
            ((width + 2 * frame) * sx).roundToInt(), ((height + 2 * frame) * sy).roundToInt(),
        )
        GLES30.glClearColor(g, g, g, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        GLES30.glDisable(GLES30.GL_SCISSOR_TEST)
    }

    /** [texture], or its copy through the wavelet denoise pre-pass when denoise is on (see WaveletDenoise). */
    private fun denoised(p: ShaderParams, texture: Int, key: String, w: Int, h: Int, pixelScale: Float): Int {
        val d = denoiser!!
        denoisedInput = d.active(p.denoise, p.colorDenoise)
        if (!denoisedInput) return texture
        val out = d.apply(texture, key, w, h, pixelScale, p.denoise, p.colorDenoise)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, targetFbo)
        GLES30.glViewport(0, 0, targetWidth, targetHeight)
        return out
    }

    private companion object {
        /** Timed frames remembered for late GPU results (the timer keeps at most 4 in flight). */
        const val TIMED_HISTORY = 8
    }
}

/** Frame colours around the photo, cycled by tapping outside it. Levels are display-encoded (sRGB). */
enum class FrameColor(val level: Float) {
    /** Perceptual middle grey (~18% reflectance). */
    GREY(0.46f),
    WHITE(1f),
    BLACK(0f),
    ;

    fun next(): FrameColor = entries[(ordinal + 1) % entries.size]
}
