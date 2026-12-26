package app.rawboy.gl

import android.graphics.SurfaceTexture
import android.opengl.EGL14
import android.opengl.EGLContext
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.opengl.GLSurfaceView
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.os.SystemClock
import android.util.Log
import app.rawboy.rawvideo.RecorderRules
import app.rawboy.session.PhotoSession
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt

/**
 * A live camera preview developed by the same shader as a raw: each camera frame is turned
 * back into scene-linear Rec.2020 (pass 1, into a half-float texture, upright), then developed
 * with [params] (pass 2) and drawn aspect-fit.
 *
 * The camera's ISP is asked for a known tone curve (sRGB or a plain gamma, see [Frame.gamma])
 * so the linearisation is exact up to a gain; [Frame.scale] brings the result to raw units
 * (1.0 = sensor clip). The whole-image effects (high-pass contrast, bloom) sample small copies
 * made on the GPU from every frame; every [baseIntervalMs] the 512 px one is also read back for
 * analysis, see [onBase]. While [onLuma] is set, a larger greyscale copy is read back too (QR codes), and while
 * [onTrackLuma] is, a small one every frame (the subject tracker).
 */
class ViewfinderRenderer(
    /** The camera's output texture; called on the GL thread whenever the GL context is (re)created. */
    private val onSurfaceTexture: (SurfaceTexture) -> Unit,
    /** Asks the view for a frame (GLSurfaceView.requestRender). */
    private val requestRender: () -> Unit,
    /**
     * A ~512 px linear RGBA float copy of the current frame (row 0 = top), on the GL thread;
     * hand it off quickly. The array is not reused. [frameNs]: the camera frame's timestamp (SurfaceTexture's, or the
     * raw frame's when [Frame.raw] — the capture result's SENSOR_TIMESTAMP on Camera2), so the copy can be matched with
     * its own metadata. [blended]: the copy has [heldFrame] blended in (the double exposure's preview), so it isn't
     * the scene alone.
     */
    private val onBase: (width: Int, height: Int, rgba: FloatArray, frameNs: Long, blended: Boolean) -> Unit,
    /** Runs a lightweight action on the GL thread without triggering a draw/swap (GLSurfaceView.queueEvent). */
    private val queueGlEvent: ((() -> Unit) -> Unit)? = null,
) : GLSurfaceView.Renderer {

    /** How camera buffers map to the upright image. */
    data class Frame(
        val bufferWidth: Int,
        val bufferHeight: Int,
        /** Clockwise rotation that makes a buffer upright (the sensor orientation for a back camera). */
        val rotation: Int,
        /** Full-resolution (raw) size of the upright image, which sizes grain and denoise like the final. */
        val fullWidth: Int,
        val fullHeight: Int,
        /** Tone curve the ISP applied: <= 0 means the sRGB curve, otherwise a plain power. */
        val gamma: Float = 0f,
        /**
         * With the sRGB curve ([gamma] <= 0): the linear input up to which the ISP drew it as a straight line from
         * black, its first point when the curve was sent at evenly spaced points (1/63). Codes below that point's are
         * decoded along the same line; the plain inverse sRGB read them up to 35% dark. 0 = the exact sRGB curve.
         */
        val linearToe: Float = 0f,
        /** Gain from linearised preview values to raw units (1.0 = sensor clip). */
        val scale: Float = 1f,
        /** Show a mirror image (front camera), like a selfie preview. */
        val mirror: Boolean = false,
        /**
         * Linear preview RGB -> Rec.2020, GL column-major, matching the raw decoder's colours (the ISP's own
         * colour matrix is more saturated); null = plain sRGB primaries (or identity Rec.2020 when [hlg10]).
         */
        val color: FloatArray? = null,
        /**
         * Prototype: pass 1 builds the frame from the raw stream ([rawFrames]) instead of the ISP's preview; [bufferWidth]
         * x [bufferHeight] are then the binned raw's (half the sensor, cropped to the preview's aspect) and [rotation]
         * the sensor orientation. [gamma], [linearToe] and [color] are unused; [scale] is the still's gain over the
         * preview raw.
         */
        val raw: Boolean = false,
        /** With [raw]: share of the sensor's width / height shown (the preview's aspect), as `Info.previewCropX/Y`. */
        val rawCropX: Float = 1f,
        val rawCropY: Float = 1f,
        /**
         * With [raw]: each frame is also multiplied by its own post-raw boost ([RawPreviewFrame.postRawBoost], 1-8), as
         * a RAW video recording develops it (`LiveRawVideoRecorder.Config.gainOf`), so the viewfinder shows the file.
         */
        val rawBoost: Boolean = false,
        /** True when Camera2 streams 10-bit HLG10 BT.2020 video frames (decoded via inverse HLG OETF). */
        val hlg10: Boolean = false,
        /**
         * The frames are Apple Log on Rec.2020 primaries (a recorded log video played into the SurfaceTexture, e.g.
         * RawBoy Video's Log HEVC/AV1 clips): decoded with the inverse Apple Log curve, BT.2020 Y'CbCr. Wins over [hlg10].
         */
        val appleLog: Boolean = false,
        /** Monotonic session generation: a new lens's [zoom] and [Frame] only take effect once its first frame arrives. */
        val generation: Int = 0,
    ) {
        val uprightWidth get() = if (rotation % 180 == 0) bufferWidth else bufferHeight
        val uprightHeight get() = if (rotation % 180 == 0) bufferHeight else bufferWidth
    }

    @Volatile
    var frame: Frame? = null

    @Volatile
    var params: ShaderParams? = null

    /**
     * A magnified inset over the viewfinder (the camera's focus loupe): the image around ([x], [y]) drawn [zoom] times
     * larger in a square [size] of the view's width, centred at ([centerX], [centerY]). All in fractions of the view
     * (upright, y down); the square is kept inside the view.
     */
    data class Loupe(val x: Float, val y: Float, val centerX: Float, val centerY: Float, val size: Float, val zoom: Float)

    @Volatile
    var loupe: Loupe? = null

    /**
     * A double exposure's first shot, held while the second is framed: [image] is the viewfinder's 512 px linear copy at
     * its shutter (RGB half floats, row 0 = top, the units of pass 1). Each frame it is blended into pass 1's linear frame
     * as the merge lays the two raws ([HeldBlend]: Mix, Lighten, Screen, or Darken), before the copies and the
     * develop, so the viewfinder's tone, film look and auto exposure see the merged picture as the photo's develop will.
     * [uvMap] places it: the held point under live point (u, v) is `(m[0] + u * m[2] + v * m[4], m[1] + u * m[3] + v * m[5])`
     * (fractions, y down); outside 0..1 the live frame stays as it is. [imageId] changes only with [image] (a new texture).
     */
    class HeldFrame(
        val image: PreviewImage,
        val imageId: Int,
        val blend: HeldBlend,
        val uvMap: FloatArray,
    )

    /** The double exposure's held first shot, blended into every frame while set; null costs nothing. */
    @Volatile
    var heldFrame: HeldFrame? = null

    /**
     * Digital zoom, 1 = the whole frame: pass 1 samples the centre 1/[zoom] of the camera frame, so the whole viewfinder
     * (develop, analysis, tracker) sees the zoomed picture. A GPU crop, so it is smooth and works at any lens.
     */
    @Volatile
    var zoom: Float = 1f

    /**
     * Clockwise quarter turns from the upright image to the window. 0 while the window is in the phone's natural
     * orientation (portrait), as before. With the screen turned sideways the window turns but the camera image should
     * stay put on the glass, so pass 2 (and the loupe) is drawn as in portrait into [screen] and turned onto the window
     * ([TurnProgram]). Tap points and the loupe stay in the upright portrait coordinates either way.
     */
    @Volatile
    var turns: Int = 0

    /**
     * Video: while set, every frame's develop is drawn a second time into this encoder surface ([VideoSink]), and the
     * grain moves with the frame counter (it is position-only for photos, a frozen pattern in a video).
     */
    @Volatile
    var videoSink: VideoSink? = null
        set(value) {
            value?.requestRender = requestRender
            field = value
            syncRawPaused()
        }

    /**
     * While true (e.g. Settings is open), stops rendering viewfinder frames when no video recording is active:
     * incoming camera buffers are still drained on the GL thread so Camera2's queue never stalls, and GPU passes /
     * readbacks are skipped. Resuming requests a fresh draw at once.
     */
    @Volatile
    var paused: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            syncRawPaused()
            if (!value) requestRender()
        }

    /** True when viewfinder rendering is suppressed (paused and not actively recording video). */
    val isRenderingPaused: Boolean get() = paused && videoSink == null

    /**
     * At most this many camera frames a second are developed onto the screen (0 = every frame), e.g. 24 while the phone
     * is hot. The frames in between are only latched, so Camera2's queue never stalls. Ignored while a video sink is
     * set: every recorded frame is drawn.
     */
    @Volatile
    var maxScreenFps: Int = 0

    /** One pacer per frame source (the SurfaceTexture's and the raw viewfinder's), so they don't share one budget. */
    private val texturePacer = FramePacer()
    private val rawPacer = FramePacer()

    /** Whether a camera frame arriving now from [pacer]'s source is drawn under [maxScreenFps]. */
    private fun admitFrame(pacer: FramePacer): Boolean {
        if (videoSink != null) return true
        synchronized(pacer) {
            pacer.fps = maxScreenFps
            return pacer.admit(System.nanoTime() / 1e6)
        }
    }

    private val drainQueued = AtomicBoolean(false)

    private fun syncRawPaused() {
        rawFrames?.paused = isRenderingPaused
    }

    /** Grain moves with the frame counter on the screen too (video mode, so the viewfinder grain looks as the file's). */
    /** Generations already logged by the raw handoff (once each). */
    private var staleLogged = Int.MIN_VALUE
    private var handoffLogged = Int.MIN_VALUE

    @Volatile
    var animateGrain: Boolean = false

    @Volatile
    var baseIntervalMs: Long = 300

    /**
     * While true (active video recording), skips the ~512 px RGBA32F PBO readback ([startBase]) so recording pays zero
     * readback/FloatArray GC overhead and avoids AutoTone pumping / redundant redraws.
     */
    @Volatile
    var pauseAnalysis: Boolean = false

    /**
     * While set: every [lumaIntervalMs], a greyscale copy of the frame at most [LUMA_MAX_DIMENSION] px on the long side
     * (one byte per pixel, row 0 = top, width a multiple of 4), on the GL thread; hand it off quickly. The array is not
     * reused. Null makes none, so it costs nothing while QR codes aren't looked for.
     */
    @Volatile
    var onLuma: ((width: Int, height: Int, luma: ByteArray) -> Unit)? = null

    @Volatile
    var lumaIntervalMs: Long = 300

    /**
     * While set: a small greyscale copy (at most [TRACK_MAX_DIMENSION] px, otherwise as [onLuma]'s) for following the
     * subject under the focus point, as often as the readbacks keep up (every frame or two). Null makes none.
     */
    @Volatile
    var onTrackLuma: ((width: Int, height: Int, luma: ByteArray) -> Unit)? = null

    /**
     * Raw frames for [Frame.raw] (prototype): the camera thread offers, pass 1 takes the newest. Set before the camera
     * starts streaming them.
     */
    var rawFrames: RawPreviewFrames? = null
        set(value) {
            field?.onFrame = null
            field?.admit = null
            field?.paused = false
            // Asked before a frame is copied: a frame a capped viewfinder won't draw costs no 25 MB copy either.
            value?.admit = { !isRenderingPaused && admitFrame(rawPacer) }
            value?.onFrame = ::requestFrame
            field = value
            syncRawPaused()
        }
    /** When true, the instant frame-0 passthrough preview renders in monochrome (e.g. Street/Easy B&W mode) until full develop params arrive. */
    @Volatile
    var fastMono: Boolean = false

    /** Called once after [onSurfaceCreated] links the initial shaders: (elapsedMs, cacheHits, cacheMisses). */
    @Volatile
    var onSurfaceReady: ((Long, Int, Int) -> Unit)? = null

    /** Called when a frame is drawn to the screen (`developed = false` for instant frame-0 passthrough, `true` for full develop). */
    @Volatile
    var onFirstFrame: ((Boolean) -> Unit)? = null

    /** Current adaptive viewfinder quality level ([ViewfinderQuality]); photos and videos are unaffected. */
    @Volatile
    var quality: ViewfinderQuality.Level = ViewfinderQuality.Level.FULL
        private set

    /**
     * Screen resolution cap (0.5..1.0) that leaves the GPU to the recorder during RAW video recording (where the encoder runs on
     * its own thread and is unaffected by the viewfinder's resolution).
     */
    @Volatile
    var screenScaleCap: Float = 1f

    /**
     * Pauses the GPU quality governor while the GPU is shared with off-screen work (a shot developing or video
     * recording) so those slower frames don't trigger a false step-down; holds briefly after release for the queue to
     * drain.
     */
    @Volatile
    var holdQuality: Boolean = false
        set(value) {
            val prev = field
            field = value
            if (prev && !value) holdUntilMs = SystemClock.uptimeMillis() + HOLD_SETTLE_MS
        }

    @Volatile
    private var holdUntilMs: Long = 0L

    /** Called on the GL thread whenever [quality] steps up or down (e.g. so the camera drops/restores colour denoise). */
    @Volatile
    var onQualityChange: ((ViewfinderQuality.Level) -> Unit)? = null

    private val qualityGovernor = ViewfinderQuality()

    private var rawLinearize: RawLinearizeProgram? = null
    /** The raw frame on the GPU now, kept (out of the pool) until a newer one replaces it: its levels draw it. */
    private var rawShown: RawPreviewFrame? = null
    /** Active frame and digital zoom committed for the currently displayed lens generation (GL thread). */
    private var activeFrame: Frame? = null
    private var activeZoom: Float = 1f
    private var pendingGeneration: Int = -1
    private var pendingStartStTimestamp: Long = Long.MIN_VALUE
    private var rawUploadNs = 0L
    private var rawUploads = 0

    /** This view's GL context, for a RAW take's recorder to share with ([RawPreviewFrames.share]). */
    private var viewContext: EGLContext? = null
    /** The take's picture on the screen ([PictureRing]), its ring and the generation it belongs to (GL thread). */
    private var shownPicture: SharedPicture? = null
    private var shownRing: PictureRing? = null
    private var shownGeneration = 0
    private var rawStatsAt = 0L

    private var surfaceTexture: SurfaceTexture? = null
    private var cameraTexture = 0
    private val texMatrix = FloatArray(16)

    private var linearize: LinearizeProgram? = null
    private var fastPreview: FastPreviewProgram? = null
    private var copy: BoxDownProgram? = null
    private var boost: PassProgram? = null
    private var halationPrepass: HalationPrepass? = null
    /** This frame's develop reads [halationPrepass]'s texture on the bloom-halo unit (set by the copies). */
    private var haloPre = false
    private var boxDown: PassProgram? = null
    private var tailScatter: PassProgram? = null
    private var lumaProgram: LumaProgram? = null
    private var develop = LivePrograms { requestRender() }
    private var heldBlend: HeldBlendProgram? = null
    /** [heldFrame]'s texture and the [HeldFrame.imageId] it holds (GL thread); 0 = none. */
    private var heldTexture = 0
    private var heldTextureId = Int.MIN_VALUE
    /** This frame's pass 1 has [heldFrame] blended in (for the base readback). */
    private var heldBlended = false
    private var quad: FullscreenQuad? = null
    private var lutTexture: LutTexture? = null
    private var filmTextures: FilmTextures? = null
    private var shadingTexture: ShadingTexture? = null
    private var maskTexture: MaskTexture? = null

    private val linear = Target()
    private val small = Target()
    /**
     * The base copy again, in 32-bit floats, only for the readback: read from the half-float [small] as GL_FLOAT, the
     * driver converts on the CPU, which makes glReadPixels wait for the GPU to finish everything queued (a stall of
     * the GL thread every [baseIntervalMs] that dropped camera frames from videos). Null = no float render targets.
     */
    private var baseRead: Target? = null
    private val halo = Target()
    private val tailRaw = Target()
    private val tail = Target()
    private val lumaTarget = Target(bytes = true)
    private val luma = LumaRead()
    private val trackTarget = Target(bytes = true)
    private val track = LumaRead()
    private val screen = Target(bytes = true)
    private val videoTurned = Target(bytes = true)
    private val videoTurned10 = Target(tenBit = true)
    private var encoder: EncoderSurface? = null
    private var encoderFor: VideoSink? = null
    private var lastEncodedNs = Long.MIN_VALUE
    private var frameIndex = 0
    private var turn: TurnProgram? = null
    private var flatVideo: FlatProgram? = null
    private var lastBase = 0L
    private var lastLuma = 0L
    private var viewWidth = 1
    private var viewHeight = 1
    private var reportedPassthrough = false
    private var reportedDeveloped = false

    private fun ensureBoost(): PassProgram = boost ?: PassProgram(PassProgram.BOOST).also { boost = it }
    private fun ensureBoxDown(): PassProgram = boxDown ?: PassProgram(PassProgram.BOX_DOWN).also { boxDown = it }
    private fun ensureTailScatter(): PassProgram = tailScatter ?: PassProgram(PassProgram.TAIL_SCATTER).also { tailScatter = it }
    private fun ensureRawLinearize(): RawLinearizeProgram = rawLinearize ?: RawLinearizeProgram().also { rawLinearize = it }
    private fun ensureLumaProgram(): LumaProgram = lumaProgram ?: LumaProgram().also { lumaProgram = it }
    private fun ensureTurn(): TurnProgram = turn ?: TurnProgram().also { turn = it }
    private fun ensureFlatVideo(): FlatProgram = flatVideo ?: FlatProgram().also { flatVideo = it }

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        val startedMs = SystemClock.uptimeMillis()
        GlProgramCache.resetStats()
        reportedPassthrough = false
        reportedDeveloped = false
        // A new context: every GL object (and the camera's texture) is gone.
        linear.reset()
        small.reset()
        baseRead = null
        halo.reset()
        tailRaw.reset()
        tail.reset()
        lumaTarget.reset()
        luma.reset()
        trackTarget.reset()
        track.reset()
        screen.reset()
        videoTurned.reset()
        videoTurned10.reset()
        gpuTimer = null // its queries went with the old context
        // Drop lazily compiled programs bound to the previous EGL context.
        boost = null
        halationPrepass = null
        boxDown = null
        tailScatter = null
        rawLinearize = null
        activeFrame = null
        pendingGeneration = -1
        pendingStartStTimestamp = Long.MIN_VALUE
        lumaProgram = null
        turn = null
        flatVideo = null
        develop = LivePrograms { requestRender() }
        heldBlend = null
        heldTexture = 0
        heldTextureId = Int.MIN_VALUE
        // The context is new: the old EGL surface (and the program state it shared) is gone with it.
        // Only an encoder context of its own outlives it (and is let go here); a surface in the old context went with it.
        encoder?.takeIf { it.ownContext }?.discard()
        encoder = null
        encoderFor = null
        pending = null
        pixelBuffer = 0
        pixelBufferSize = 0
        // What a running take shares goes with the old context; its next one joins this one.
        shownPicture = null
        shownRing = null
        rawFrames?.share?.detach()
        viewContext = EGL14.eglGetCurrentContext()
        // The camera texture goes first: handing the SurfaceTexture over starts the camera (lens discovery, open, session)
        // while the minimal shaders below link, instead of after them.
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        cameraTexture = ids[0]
        GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraTexture)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        surfaceTexture?.release()
        drainQueued.set(false)
        val st = SurfaceTexture(cameraTexture)
        // Not on the main thread (the default): while the UI was busy on a hot phone, the next camera frame replaced this one
        // before it was drawn, and a video lost it.
        st.setOnFrameAvailableListener({ onCameraFrameAvailable() }, frameHandler)
        surfaceTexture = st
        syncRawPaused()
        GLES30.glDisable(GLES30.GL_BLEND)
        onSurfaceTexture(st)
        val yuv = GLES30.glGetString(GLES30.GL_EXTENSIONS)?.contains("GL_EXT_YUV_target") == true
        Log.d("RawBoyViewfinder", "camera frames: " + if (yuv) "YUV, converted here" else "RGB from the driver")
        // Only link the lightweight frame-0 programs eagerly; heavy DevelopProgram and optional features
        // (RawLinearize, Luma, Turn, Flat) link lazily on first use (and load from GlProgramCache when warm).
        quad = FullscreenQuad()
        linearize = LinearizeProgram(yuv)
        fastPreview = FastPreviewProgram()
        rawShown?.let { rawFrames?.recycle(it) }
        rawShown = null
        copy = BoxDownProgram()
        lutTexture = LutTexture()
        filmTextures = FilmTextures()
        shadingTexture = ShadingTexture()
        maskTexture = MaskTexture()
        baseRead = Target(float32 = true).takeIf {
            GLES30.glGetString(GLES30.GL_EXTENSIONS).orEmpty().contains("GL_EXT_color_buffer_float")
        }
        val (hits, misses) = GlProgramCache.stats()
        onSurfaceReady?.invoke(SystemClock.uptimeMillis() - startedMs, hits, misses)
    }

    private fun onCameraFrameAvailable() {
        // Phones that stream the ISP's preview next to the raw (PreviewProfile.rawVideoStream): the raw frame is what is
        // drawn, and it asks for its own draw. Drawing for the preview's too developed every picture twice.
        if (isRenderingPaused || (drawingRaw && frame?.raw == true) || !admitFrame(texturePacer)) {
            val queue = queueGlEvent ?: return
            if (drainQueued.compareAndSet(false, true)) {
                queue {
                    drainQueued.set(false)
                    // Consume the queued buffer on the GL thread so Camera2's BufferQueue never stalls,
                    // without running onDrawFrame or eglSwapBuffers.
                    if (EGL14.eglGetCurrentContext() != EGL14.EGL_NO_CONTEXT) {
                        surfaceTexture?.updateTexImage()
                    }
                }
            }
            return
        }
        requestFrame()
    }

    /** The picture shown comes from [rawFrames] (set on the GL thread). */
    @Volatile
    private var drawingRaw = false

    /** When a camera frame last asked for a draw (uptime ms). */
    @Volatile
    private var frameAskedAt = 0L

    /** A change waits for the next camera frame's draw ([requestUpdate]). */
    private val updateWaiting = AtomicBoolean(false)

    private val drawUpdate = Runnable { if (updateWaiting.getAndSet(false)) requestRender() }

    private fun requestFrame() {
        frameAskedAt = SystemClock.uptimeMillis()
        requestRender()
    }

    /**
     * Asks for a draw after [frame] or [params] changed. While camera frames arrive, the next one shows the change (within
     * a frame): the live develop hands over new params three times a second and new white balance about as often, and a
     * draw for each developed the same camera frame again, a tenth to a fifth more work for the GPU. With no frame soon
     * (paused, a player standing still, the camera gone) it is drawn after [UPDATE_WAIT_MS] at most.
     */
    fun requestUpdate() {
        if (SystemClock.uptimeMillis() - frameAskedAt > FRAMES_FLOW_MS) {
            requestRender()
        } else if (updateWaiting.compareAndSet(false, true)) {
            frameHandler.postDelayed(drawUpdate, UPDATE_WAIT_MS)
        }
    }

    override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
        viewWidth = width.coerceAtLeast(1)
        viewHeight = height.coerceAtLeast(1)
    }

    override fun onDrawFrame(gl: GL10?) {
        val st = surfaceTexture ?: return
        if (updateWaiting.getAndSet(false)) frameHandler.removeCallbacks(drawUpdate) // drawn now
        val sink = videoSink
        if (paused && (sink == null || sink.closing)) {
            if (encoder != null || sink != null) {
                encoder?.release()
                encoder = null
                encoderFor?.released = true
                encoderFor = null
                sink?.released = true
            }
            st.updateTexImage()
            bindWindow()
            return
        }
        drops.begin()
        st.updateTexImage()
        st.getTransformMatrix(texMatrix)
        drops.mark(DropLog.LATCH)

        val targetF = frame ?: return bindWindow()
        val targetZoom = zoom.coerceAtLeast(1f)
        // Atomic lens-switch handoff: when [targetF.generation] advances (new lens or session), keep drawing the
        // previous lens's frame at its own [activeZoom] until the new lens's first frame actually arrives, so the
        // old lens is never drawn at the new lens's digital zoom (no FOV snap-back/snap-in).
        var preUploadedRaw = false
        val prevActive = activeFrame
        if (targetF.raw && handoffLogged != targetF.generation) {
            handoffLogged = targetF.generation
            Log.d(
                "RawBoyViewfinder",
                "raw frame ${targetF.bufferWidth}x${targetF.bufferHeight} generation ${targetF.generation}, active " +
                    "${prevActive?.generation} raw ${prevActive?.raw}, source ${rawFrames != null}",
            )
        }
        if (prevActive == null || prevActive.generation == targetF.generation) {
            activeFrame = targetF
            activeZoom = targetZoom
            pendingGeneration = -1
        } else if (targetF.raw) {
            val source = rawFrames
            val next = source?.take()
            if (next != null) {
                if (next.generation == targetF.generation) {
                    val program = ensureRawLinearize()
                    val started = System.nanoTime()
                    val uploaded = if (next.shared) uploadShared(program, source, next) else {
                        program.upload(next)
                        true
                    }
                    if (uploaded) {
                        rawUploadNs += System.nanoTime() - started
                        rawUploads++
                        rawShown?.let { giveBack(source, it) }
                        rawShown = next
                        activeFrame = targetF
                        activeZoom = targetZoom
                        pendingGeneration = -1
                        lastBase = 0L // analyse the new lens immediately on its first frame
                        preUploadedRaw = true
                    } else {
                        source.recycle(next)
                    }
                } else {
                    // Stale frame from the previous generation still in flight: discard.
                    if (staleLogged != targetF.generation) {
                        staleLogged = targetF.generation
                        Log.d("RawBoyViewfinder", "raw handoff: frame of generation ${next.generation}, waiting for ${targetF.generation}")
                    }
                    source.recycle(next)
                }
            }
        } else {
            if (pendingGeneration != targetF.generation) {
                pendingGeneration = targetF.generation
                pendingStartStTimestamp = st.timestamp
            } else if (st.timestamp != pendingStartStTimestamp) {
                activeFrame = targetF
                activeZoom = targetZoom
                pendingGeneration = -1
                lastBase = 0L
            }
        }
        val f = activeFrame ?: return bindWindow()
        drawingRaw = f.raw
        val drawnZoom = activeZoom
        val p = params?.let(develop::drawable)
        val recording = sink != null && !sink.closing
        val k = ((turns % 4) + 4) % 4
        val activeSink = sink?.takeIf { !it.closing && !it.flat && loupe == null }
        val activeVideoTarget = if (activeSink?.tenBit == true) videoTurned10 else videoTurned

        // While recording: non-camera requestRender() calls (e.g. UI/param updates) arrive with the same SurfaceTexture
        // timestamp as the frame just encoded. Re-blit the already-developed target instead of re-running Pass 1,
        // copies and the heavy develop shader for a frame that will never be encoded again.
        if (activeSink != null && p != null && !f.raw && st.timestamp == lastEncodedNs && lastEncodedNs != Long.MIN_VALUE && activeVideoTarget.texture != 0) {
            val viewW = if (k % 2 == 1) this.viewHeight else this.viewWidth
            val viewH = if (k % 2 == 1) this.viewWidth else this.viewHeight
            val vk = ((activeSink.turns % 4) + 4) % 4
            val pw = if (vk % 2 == 1) activeSink.height else activeSink.width
            val ph = if (vk % 2 == 1) activeSink.width else activeSink.height
            val sr = ZoomMath.fitRect(viewW, viewH, pw, ph, 0)
            bindWindow()
            ensureTurn().draw(quad!!, activeVideoTarget.texture, k, sr[2] / viewW, sr[3] / viewH, minified = videoMinified)
            return
        }

        // A RAW take's own developed picture, only turned onto the screen: no upload and develop of the same frame again.
        val source = rawFrames
        if (source != null) {
            val share = source.share
            share.context = viewContext
            share.offerToShow(
                f.raw && f.rawBoost && p != null && sink == null && pauseAnalysis && loupe == null && heldFrame == null &&
                    drawnZoom == 1f && onLuma == null,
            )
            if (share.wanted) share.pictures?.let { ring -> ring.newest()?.let { takePicture(it, ring, f.generation) } }
            val shown = shownPicture
            if (shown != null) {
                val stale = !f.raw || shownGeneration != f.generation
                // The take over, or the viewfinder on its own again (the loupe): the picture stays until a newer raw frame is here.
                val newer = !share.showsPictures && source.waitingNs > shown.timestampNs
                if (stale) givePictureBack() else if (!newer) return showPicture(shown, f, k)
            }
        }

        // GPU time per stage: logs every 5 s while recording, and feeds the adaptive quality governor in live preview.
        val timer = if (p != null || recording) {
            (gpuTimer ?: GpuTimer(GPU_STAGES, "RawBoyViewfinder", ::onGpuFrameComplete).also { gpuTimer = it })
                .also { it.logEnabled = recording }
        } else {
            null
        }
        timer?.begin(GPU_LINEAR)

        // Pass 1: camera frame -> upright linear Rec.2020 in raw units.
        val w = f.uprightWidth
        val h = f.uprightHeight
        val needCopies = p != null || !pauseAnalysis || onLuma != null || onTrackLuma != null
        linear.ensure(w, h)
        linear.bindForDrawing()
        val frameNs = if (f.raw) {
            // The newest raw frame instead of the ISP's preview (nothing drawn until the first arrives).
            // With rawViewfinderAlone the SurfaceTexture receives no frames, so its timestamp never advances.
            drawRaw(f, drawnZoom, skipTake = preUploadedRaw) ?: run {
                timer?.end()
                shownPicture?.let { return showPicture(it, f, k) }
                bindWindow()
                return
            }
        } else {
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, cameraTexture)
            linearize!!.draw(quad!!, texMatrix, f, dataSpaceOf(st), drawnZoom)
            st.timestamp
        }
        shownPicture?.let { shown ->
            // The newer frame couldn't be had after all (its copy was filled again): the one drawn now is from before the take.
            if (frameNs < shown.timestampNs) {
                timer?.end()
                return showPicture(shown, f, k)
            }
            givePictureBack()
        }
        drops.frame(frameNs, videoSink != null)
        blendHeld()

        // The whole-image copies, from this frame: built from a readback instead, they lagged the image by
        // a few hundred ms and bright lights left a trailing glow when the camera moved.
        // Skip the copies entirely in fast ungraded monitor mode (p == null with analysis/luma off).
        val now = SystemClock.uptimeMillis()
        val scale = BASE_MAX_DIMENSION.toFloat() / max(w, h)
        val sw = max(1, (w * scale).roundToInt())
        val sh = max(1, (h * scale).roundToInt())
        val tailScale = PhotoSession.BLOOM_TAIL_MAX_DIMENSION.toFloat() / max(sw, sh)
        val tw = max(1, (sw * tailScale).toInt())
        val th = max(1, (sh * tailScale).toInt())
        val needTail = p != null && p.bloom > 0f
        val needHalo = needTail || (p != null && p.film != null && p.filmAmount > 0f && p.halation > 0f)
        haloPre = false
        if (needCopies) {
            makeCopies(w, h, sw, sh, tw, th, needHalo = needHalo, needTail = needTail)
            // Halation gathered once on the copy instead of per screen/encoder pixel (HalationPrepass).
            if (p != null && needHalo && HalationPrepass.applies(p)) {
                val pre = halationPrepass ?: HalationPrepass().also { halationPrepass = it }
                pre.draw(quad!!, halo.texture, sw, sh, f.fullWidth, f.fullHeight, p)
                haloPre = true
            }
        }
        timer?.end()
        drops.mark(DropLog.COPIES)

        // Every so often the 512 px copy is read back for the auto develop. The readback is asynchronous
        // (pixel buffer + fence), collected on a later frame, so the GL thread never waits for the GPU:
        // a blocking glReadPixels here dropped a viewfinder frame three times a second.
        // Paused while recording video ([pauseAnalysis]): avoids RGBA32F readback + FloatArray GC churn and AutoTone pumping.
        collectBase()
        if (!pauseAnalysis && pending == null && now - lastBase >= baseIntervalMs) {
            lastBase = now
            startBase(sw, sh, frameNs)
        }
        // QR codes need more pixels than the base has: a greyscale copy, read back the same way.
        val lumaListener = onLuma
        luma.collect()?.let { (lw, lh, bytes) -> lumaListener?.invoke(lw, lh, bytes) }
        if (lumaListener != null && !luma.busy && now - lastLuma >= lumaIntervalMs) {
            lastLuma = now
            startLuma(w, h, lumaTarget, luma, LUMA_MAX_DIMENSION)
        }
        // The subject tracker: a smaller copy, every frame its last readback has finished.
        val trackListener = onTrackLuma
        track.collect()?.let { (tw, th, bytes) -> trackListener?.invoke(tw, th, bytes) }
        if (trackListener != null && !track.busy) startLuma(w, h, trackTarget, track, TRACK_MAX_DIMENSION)
        drops.mark(DropLog.READBACKS)

        // Pass 2: develop to the screen, aspect-fit. Before the first analysis arrives (params == null), draw the
        // linearized frame directly with a fast Rec.2020 -> sRGB tone roll-off so the viewfinder is live on frame 0.
        if (p == null) {
            val viewW = if (k % 2 == 1) this.viewHeight else this.viewWidth
            val viewH = if (k % 2 == 1) this.viewWidth else this.viewHeight
            val r = ZoomMath.fitRect(viewW, viewH, f.fullWidth, f.fullHeight, 0)
            bindWindow()
            fastPreview!!.draw(quad!!, linear.texture, k, r[2] / viewW, r[3] / viewH, fastMono)
            if (!reportedPassthrough) {
                reportedPassthrough = true
                onFirstFrame?.invoke(false)
            }
            timer?.endFrame()
            drops.end()
            return
        }
        val dev = develop.of(p)
        // Turned: drawn upright at the window's size turned back, then turned onto the window.
        val viewWidth = if (k % 2 == 1) this.viewHeight else this.viewWidth
        val viewHeight = if (k % 2 == 1) this.viewWidth else this.viewHeight
        val outW = p.lens.outputWidth
        val outH = p.lens.outputHeight
        val r = ZoomMath.fitRect(viewWidth, viewHeight, outW, outH, 0)
        val input = PixelRect(0, 0, f.fullWidth, f.fullHeight)
        val output = PixelRect(0, 0, outW, outH)
        val geometry = SampleGeometry(w, h, input, output, f.fullWidth, f.fullHeight)
        frameIndex = (frameIndex + 1) % GRAIN_FRAME_PERIOD
        val grainFrame = if (videoSink != null || animateGrain) frameIndex.toFloat() else 0f

        // Recording a non-flat video without the loupe: run the heavy develop pass once at the exact encoder crop
        // (pw x ph, no 4:3 off-frame over-shading), submit to the encoder first, then blit to screen.
        if (activeSink != null) {
            val vk = ((activeSink.turns % 4) + 4) % 4
            // Too slow for the full size (4K, a hot phone): developed smaller and scaled up, softer but without dropped frames.
            val ladder = videoLadder?.takeIf { videoLadderFor === activeSink } ?: RecorderRules.DetailLadder(
                1_000_000_000L / activeSink.fps.coerceAtLeast(1), VIDEO_QUEUE, start = RecorderRules.ispStartLevel(activeSink.width, activeSink.height),
            ).also { videoLadder = it; videoLadderFor = activeSink }
            val scale = RecorderRules.DEVELOP_SCALES[ladder.level]
            val pw = ((if (vk % 2 == 1) activeSink.height else activeSink.width) * scale).roundToInt()
            val ph = ((if (vk % 2 == 1) activeSink.width else activeSink.height) * scale).roundToInt()
            val cover = max(pw.toFloat() / outW, ph.toFloat() / outH)
            // 4K on the smaller screen: more samples a pixel, so fine grain/detail doesn't shimmer; not when thermally throttled.
            val minified = (pw > viewWidth * 1.5f || ph > viewHeight * 1.5f) && activeSink.screenStride <= 1
            activeVideoTarget.ensure(pw, ph)
            videoMinified = minified
            activeVideoTarget.bindForDrawing()
            bindDevelopTextures(p)
            dev.bind(p, geometry, outW * cover / pw, outH * cover / ph, flipY = true)
            dev.bindLiveCopies(p, sw, sh, tw, th * BloomTail.BANDS)
            dev.setHaloPre(haloPre)
            dev.setGrainFrame(grainFrame)
            timer?.begin(GPU_DEVELOP)
            quad!!.draw()
            timer?.end()
            drops.mark(DropLog.DEVELOP)

            // Submit the encoder frame immediately before screen blit / VSync swap.
            timer?.begin(GPU_ENCODER)
            drawVideoFromTexture(activeSink, activeVideoTarget.texture, vk, 1f, 1f, frameNs)
            timer?.end()
            drops.mark(DropLog.VIDEO)

            val sr = ZoomMath.fitRect(viewWidth, viewHeight, pw, ph, 0)
            bindWindow()
            timer?.begin(GPU_SCREEN)
            ensureTurn().draw(quad!!, activeVideoTarget.texture, k, sr[2] / viewWidth, sr[3] / viewHeight, minified = minified)
            timer?.end()
            timer?.endFrame()
            drops.end()
            val tookMs = SystemClock.uptimeMillis() - now
            stats.frame(tookMs)
            // The wait for the encoder's surface is in this time, so it follows the GPU's. The first frames set things up.
            if (activeSink.framesSent > LADDER_SKIP) {
                val before = ladder.level
                ladder.frame(tookMs * 1_000_000L, 0, System.nanoTime())
                if (ladder.level != before) Log.i("RawBoyViewfinder", "video detail level $before -> ${ladder.level}")
            }
            return
        }

        val renderScale = if (recording) 1f else minOf(quality.renderScale, screenScaleCap.coerceIn(0.5f, 1f))
        val useOffscreen = k != 0 || renderScale < 1f
        val targetW = if (renderScale < 1f) (viewWidth * renderScale).roundToInt().coerceAtLeast(1) else viewWidth
        val targetH = if (renderScale < 1f) (viewHeight * renderScale).roundToInt().coerceAtLeast(1) else viewHeight
        val tr = if (renderScale < 1f) ZoomMath.fitRect(targetW, targetH, outW, outH, 0) else r
        if (useOffscreen) {
            screen.ensure(targetW, targetH)
            screen.bindForDrawing()
            GLES30.glClearColor(0f, 0f, 0f, 1f)
            GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
        } else {
            bindWindow()
        }
        bindDevelopTextures(p)
        dev.bind(p, geometry, tr[2] / targetW, tr[3] / targetH, flipY = true)
        dev.bindLiveCopies(p, sw, sh, tw, th * BloomTail.BANDS)
        dev.setHaloPre(haloPre)
        dev.setGrainFrame(grainFrame)
        timer?.begin(GPU_DEVELOP)
        quad!!.draw()
        loupe?.let { l ->
            // The same develop again, into a square viewport, sampling only the region around the point.
            val side = (l.size * targetW).roundToInt().coerceIn(1, min(targetW, targetH))
            val x0 = (l.centerX * targetW - side / 2f).roundToInt().coerceIn(0, targetW - side)
            val y0 = (l.centerY * targetH - side / 2f).roundToInt().coerceIn(0, targetH - side)
            val uw = min(1f, side / (l.zoom * tr[2]))
            val uh = min(1f, side / (l.zoom * tr[3]))
            val uv = floatArrayOf((l.x - uw / 2f).coerceIn(0f, 1f - uw), (l.y - uh / 2f).coerceIn(0f, 1f - uh), uw, uh)
            GLES30.glViewport(x0, targetH - y0 - side, side, side) // GL's origin is the bottom left
            dev.bind(p, geometry, 1f, 1f, flipY = true, uvRect = uv)
            dev.bindLiveCopies(p, sw, sh, tw, th * BloomTail.BANDS)
            dev.setHaloPre(haloPre)
            quad!!.draw()
            GLES30.glViewport(0, 0, targetW, targetH)
        }
        timer?.end()
        if (useOffscreen) {
            bindWindow()
            timer?.begin(GPU_SCREEN)
            ensureTurn().draw(quad!!, screen.texture, k)
            timer?.end()
        }
        if (!reportedDeveloped) {
            reportedDeveloped = true
            onFirstFrame?.invoke(true)
        }
        drops.mark(DropLog.DEVELOP)
        if (sink != null || encoder != null) {
            timer?.begin(GPU_ENCODER)
            drawVideo(p, f, w, h, sw, sh, tw, th, frameNs, grainFrame)
            timer?.end()
        }
        timer?.endFrame()
        drops.mark(DropLog.VIDEO)
        drops.end()
        stats.frame(SystemClock.uptimeMillis() - now)
    }

    /**
     * The window, cleared to black, for the pass that draws it (GL thread). Only right before that pass (or before giving
     * up on the frame): cleared at the start of the frame and drawn after the other targets, a tile-based GPU stores the
     * black window and loads it again.
     */
    private fun bindWindow() {
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        GLES30.glViewport(0, 0, viewWidth, viewHeight)
        GLES30.glClearColor(0f, 0f, 0f, 1f)
        GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
    }

    /** [picture] of [ring] replaces the one on the screen (GL thread). */
    private fun takePicture(picture: SharedPicture, ring: PictureRing, generation: Int) {
        givePictureBack()
        GLES30.glWaitSync(picture.ready, 0, GLES30.GL_TIMEOUT_IGNORED) // on the GPU, not here
        shownPicture = picture
        shownRing = ring
        shownGeneration = generation
        // Raw frames that are the recorder's uploads would keep two of its textures from it for the whole take.
        val source = rawFrames ?: return
        source.dropUploaded()
        rawShown?.takeIf { it.uploaded != null }?.let {
            giveBack(source, it)
            rawShown = null
        }
    }

    /** The picture on the screen is the recorder's again, or, its take over, deleted (GL thread). */
    private fun givePictureBack() {
        val picture = shownPicture ?: return
        shownPicture = null
        picture.read = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        GLES30.glFlush()
        if (shownRing?.giveBack(picture) == true) {
            GLES30.glDeleteTextures(2, intArrayOf(picture.texture, picture.base), 0)
            for (sync in longArrayOf(picture.ready, picture.read)) if (sync != 0L) GLES30.glDeleteSync(sync)
        }
        shownRing = null
    }

    /**
     * Draws the take's developed [picture] onto the window, turned from the file's way up to the window's, and keeps the
     * subject tracker fed from its linear copy.
     */
    private fun showPicture(picture: SharedPicture, f: Frame, k: Int) {
        val started = SystemClock.uptimeMillis()
        val trackListener = onTrackLuma
        track.collect()?.let { (tw, th, bytes) -> trackListener?.invoke(tw, th, bytes) }
        if (trackListener != null && !track.busy) {
            // The part of the copy the picture shows, as the viewfinder holds it. Its first row is the top, so its turns go
            // the other way round.
            val upright = ViewfinderShare.turns(f.rotation, picture.rotation, 0, f.mirror)
            val w = (picture.baseWidth * picture.cropX).roundToInt().coerceAtLeast(1)
            val h = (picture.baseHeight * picture.cropY).roundToInt().coerceAtLeast(1)
            val sw = if (upright % 2 == 1) h else w
            val sh = if (upright % 2 == 1) w else h
            small.ensure(sw, sh)
            small.bindForDrawing()
            ensureTurn().draw(
                quad!!, picture.base, (4 - upright) % 4, 1f / picture.cropX, 1f / picture.cropY, mirror = f.mirror,
            )
            startLuma(sw, sh, trackTarget, track, TRACK_MAX_DIMENSION, small.texture)
        }
        val turns = ViewfinderShare.turns(f.rotation, picture.rotation, k, f.mirror)
        val viewW = if (turns % 2 == 1) viewHeight else viewWidth
        val viewH = if (turns % 2 == 1) viewWidth else viewHeight
        val r = ZoomMath.fitRect(viewW, viewH, picture.width, picture.height, 0)
        bindWindow()
        ensureTurn().draw(
            quad!!, picture.texture, turns, r[2] / viewW, r[3] / viewH,
            minified = picture.width > r[2] * 1.5f, mirror = f.mirror,
        )
        drops.end()
        stats.frame(SystemClock.uptimeMillis() - started)
    }

    /** How large a developed video's frames are drawn, and the recording that is for (GL thread). */
    private var videoLadder: RecorderRules.DetailLadder? = null
    private var videoLadderFor: VideoSink? = null
    /** The developed video is well over the screen's size ([TurnProgram] averages it down). */
    private var videoMinified = false

    /** Feeds completed GPU frame timings into [qualityGovernor] (GL thread). */
    private fun onGpuFrameComplete(totalMs: Double, stageMs: DoubleArray) {
        val nowMs = SystemClock.uptimeMillis()
        if (holdQuality || nowMs < holdUntilMs || videoSink != null) {
            qualityGovernor.skip()
            return
        }
        val developMs = stageMs[GPU_DEVELOP]
        if (developMs <= 0.0) return
        if (qualityGovernor.frame(gpuMs = totalMs, scalableMs = developMs, now = nowMs / 1000.0)) {
            val next = qualityGovernor.level
            quality = next
            Log.i(
                "RawBoyViewfinder",
                "viewfinder quality $next (GPU %.1f ms/frame, develop %.1f)".format(
                    qualityGovernor.meanGpuMs, qualityGovernor.meanScalableMs,
                ),
            )
            onQualityChange?.invoke(next)
        }
    }

    /**
     * Pass 1 from the raw stream into the bound [linear] target: uploads the newest frame if one came, then draws the
     * one on the GPU. Returns the drawn frame's sensor timestamp, or null while none has arrived yet. Logs the upload
     * time every 5 s (`RawBoyViewfinder`).
     */
    private fun drawRaw(f: Frame, drawnZoom: Float, skipTake: Boolean = false): Long? {
        val program = ensureRawLinearize()
        val source = rawFrames
        if (!skipTake) {
            source?.take()?.let { next ->
                if (next.generation < f.generation) {
                    source.recycle(next)
                } else {
                    val started = System.nanoTime()
                    val uploaded = if (next.shared) uploadShared(program, source, next) else {
                        program.upload(next)
                        true
                    }
                    if (uploaded) {
                        rawUploadNs += System.nanoTime() - started
                        rawUploads++
                        rawShown?.let { giveBack(source, it) }
                        rawShown = next
                    } else {
                        source.recycle(next)
                    }
                }
            }
        }
        val shown = rawShown ?: return null
        if (!program.ready) return null
        val boost = if (f.rawBoost) (shown.postRawBoost / 100f).coerceIn(1f, 8f) else 1f
        program.draw(quad!!, shown, f.rotation, f.mirror, drawnZoom, f.rawCropX, f.rawCropY, f.scale * boost)
        val now = SystemClock.uptimeMillis()
        if (now - rawStatsAt >= 5000L) {
            if (rawUploads > 0 && source != null) {
                Log.d(
                    "RawBoyViewfinder",
                    "raw viewfinder: ${shown.width}x${shown.height}, upload ${rawUploadNs / rawUploads / 1000} µs avg over " +
                        "$rawUploads frames, copied ${source.copied}, shared ${source.shared}, dropped ${source.dropped}",
                )
            }
            rawStatsAt = now
            rawUploadNs = 0L
            rawUploads = 0
        }
        return shown.timestampNs
    }

    /** The raw frame on show is replaced: a recorder's texture may be written again once the GPU has read it. */
    private fun giveBack(source: RawPreviewFrames, frame: RawPreviewFrame) {
        frame.uploaded?.fenceShown()
        source.recycle(frame)
    }

    /**
     * Uploads a frame whose samples stayed in the ZSL ring or a recorder's queue ([RawPreviewFrame.shared]): pinned for
     * the upload only, so that one copy is the viewfinder's too. False when they have let it go (drained by a shot,
     * cleared, a new lens, filled again): the last frame stays on screen.
     */
    private fun uploadShared(program: RawLinearizeProgram, source: RawPreviewFrames, frame: RawPreviewFrame): Boolean {
        frame.uploaded?.let {
            // A recorder's texture, on the GPU already.
            GLES30.glWaitSync(it.shownReady, 0, GLES30.GL_TIMEOUT_IGNORED)
            program.use(it.upload.id, frame)
            return true
        }
        frame.lender?.let { lender ->
            val lent = lender.pin(frame) ?: return false
            try {
                program.upload(frame, lent.data.duplicate(), lent.rowStride) // the recorder reads it at the same time
            } finally {
                lender.unpin(lent)
            }
            // On the GPU now; kept, it would hold on to the recorder's memory after the take.
            frame.lender = null
            frame.lent = null
            return true
        }
        val pinnedTs = LongArray(1)
        val (ring, data) = source.ring.pin(frame.timestampNs, pinnedTs) ?: return false
        try {
            program.upload(frame, data, frame.width * 2)
        } finally {
            source.ring.unpin(ring)
        }
        frame.timestampNs = pinnedTs[0]
        return true
    }

    private fun bindDevelopTextures(p: ShaderParams) {
        lutTexture!!.bind(p.lut)
        filmTextures!!.bind(p.film)
        shadingTexture!!.bind(p.lens.info.shading)
        bindUnit(ImageTexture.BASE_UNIT, small.texture)
        val haloTexture = if (haloPre) halationPrepass!!.texture else halo.texture
        bindUnit(ImageTexture.BLOOM_HALO_UNIT, if (haloTexture != 0) haloTexture else small.texture)
        bindUnit(ImageTexture.BLOOM_TAIL_UNIT, if (tail.texture != 0) tail.texture else small.texture)
        maskTexture!!.bind(p.skinMask)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, linear.texture)
    }

    private fun ensureEncoder(sink: VideoSink): EncoderSurface? {
        var enc = encoder
        if (enc == null || encoderFor !== sink) {
            enc?.release()
            enc = EncoderSurface(sink)
            if (!enc.create()) {
                sink.failed = true
                sink.closing = true
                return null
            }
            encoder = enc
            encoderFor = sink
            lastEncodedNs = Long.MIN_VALUE
        }
        return enc
    }

    /** Sends an already-developed upright texture to the video encoder, cropped/scaled to cover and turned by [k]. */
    private fun drawVideoFromTexture(
        sink: VideoSink, texture: Int, k: Int, scaleX: Float, scaleY: Float, frameNs: Long,
    ) {
        val had = encoderFor === sink
        val enc = ensureEncoder(sink) ?: return
        // Making the encoder's surface takes up to 90 ms: the frames missed meanwhile would be a gap after the file's first
        // one, so the file starts with the next frame instead.
        if (!had) return
        if (frameNs <= lastEncodedNs) return
        val pts = sink.presentationNs(frameNs)
        if (pts < 0) return
        lastEncodedNs = frameNs
        if (enc.ownContext) {
            val fence = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
            GLES30.glFlush()
            if (!enc.makeCurrent()) {
                GLES30.glDeleteSync(fence)
                sink.failed = true
                sink.closing = true
                return
            }
            GLES30.glWaitSync(fence, 0, GLES30.GL_TIMEOUT_IGNORED)
            GLES30.glDeleteSync(fence)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, sink.width, sink.height)
            ensureTurn().draw(enc.quad!!, texture, k, scaleX, scaleY)
        } else {
            if (!enc.makeCurrent()) {
                sink.failed = true
                sink.closing = true
                return
            }
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, sink.width, sink.height)
            ensureTurn().draw(quad!!, texture, k, scaleX, scaleY)
        }
        enc.swapAndRestore(pts)
        if (sink.framesSent == 0) sink.firstSentAtMs = SystemClock.uptimeMillis()
        sink.framesSent++
    }

    /**
     * The same develop again, into the video encoder's surface, filling it (the 4:3 picture cropped to 16:9) and turned
     * like the window. Draws each camera frame once: a redraw for a slider change keeps the frame's timestamp.
     */
    private fun drawVideo(
        p: ShaderParams, f: Frame, w: Int, h: Int, sw: Int, sh: Int, tw: Int, th: Int, frameNs: Long, grainFrame: Float,
    ) {
        val sink = videoSink
        if (sink == null || sink.closing) {
            // Stopped: the EGL surface goes now, on this thread, and only then may the encoder end its input.
            encoder?.release()
            encoder = null
            encoderFor?.released = true
            encoderFor = null
            sink?.released = true
            return
        }
        val had = encoderFor === sink
        val enc = ensureEncoder(sink) ?: return
        // Making the encoder's surface takes up to 90 ms: the frames missed meanwhile would be a gap after the file's first
        // one, so the file starts with the next frame instead.
        if (!had) return
        if (frameNs <= lastEncodedNs) return
        val pts = sink.presentationNs(frameNs)
        if (pts < 0) return
        lastEncodedNs = frameNs
        // In the viewfinder's context, the encoder's surface is current while drawing; in its own context, the
        // picture is drawn here into [videoTurned] and copied over after (see finishVideo).
        if (!enc.ownContext && !enc.makeCurrent()) {
            sink.failed = true
            sink.closing = true
            return
        }
        val k = ((sink.turns % 4) + 4) % 4
        // The picture is drawn upright at the encoder's size turned back, then turned onto the encoder's surface.
        val pw = if (k % 2 == 1) sink.height else sink.width
        val ph = if (k % 2 == 1) sink.width else sink.height
        val target = if (sink.tenBit) videoTurned10 else videoTurned
        if (k != 0 || enc.ownContext) {
            target.ensure(pw, ph)
            target.bindForDrawing()
        } else {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, pw, ph)
        }
        val outW = p.lens.outputWidth
        val outH = p.lens.outputHeight
        // Cover, not fit: scaled until both sides fill the encoder, the overflow clipped.
        val cover = max(pw.toFloat() / outW, ph.toFloat() / outH)
        if (sink.flat) {
            // No look: the linear frame, exposed as the viewfinder's auto develop would, Apple Log encoded.
            ensureFlatVideo().draw(quad!!, linear.texture, pw / (outW * cover), ph / (outH * cover), p.exposure / BASE_EXPOSURE_GAIN * 2f.pow(sink.raiseEv))
            finishVideo(sink, enc, target.texture, k, pts)
            return
        }
        val dev = develop.of(p)
        bindDevelopTextures(p)
        val geometry = SampleGeometry(
            w, h, PixelRect(0, 0, f.fullWidth, f.fullHeight), PixelRect(0, 0, outW, outH), f.fullWidth, f.fullHeight,
        )
        dev.bind(p, geometry, outW * cover / pw, outH * cover / ph, flipY = true)
        dev.bindLiveCopies(p, sw, sh, tw, th * BloomTail.BANDS)
        dev.setHaloPre(haloPre)
        dev.setGrainFrame(grainFrame)
        quad!!.draw()
        finishVideo(sink, enc, target.texture, k, pts)
    }

    /** Turns the drawn picture onto the encoder's surface (in the encoder's own context if it has one) and sends it. */
    private fun finishVideo(sink: VideoSink, enc: EncoderSurface, texture: Int, k: Int, pts: Long) {
        if (enc.ownContext) {
            // The other context reads the texture only after this one's commands are done.
            val fence = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
            GLES30.glFlush()
            if (!enc.makeCurrent()) {
                GLES30.glDeleteSync(fence)
                sink.failed = true
                sink.closing = true
                return
            }
            GLES30.glWaitSync(fence, 0, GLES30.GL_TIMEOUT_IGNORED)
            GLES30.glDeleteSync(fence)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, sink.width, sink.height)
            ensureTurn().draw(enc.quad!!, texture, k)
        } else if (k != 0) {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            GLES30.glViewport(0, 0, sink.width, sink.height)
            ensureTurn().draw(quad!!, texture, k)
        }
        enc.swapAndRestore(pts)
        if (sink.framesSent == 0) sink.firstSentAtMs = SystemClock.uptimeMillis()
        sink.framesSent++
    }

    /** A readback in flight: its pixel buffer, fence and size. */
    private class PendingRead(
        val buffer: Int, val fence: Long, val width: Int, val height: Int, val started: Long, val frameNs: Long, val blended: Boolean,
    )

    private var pending: PendingRead? = null
    private var pixelBuffer = 0
    private var pixelBufferSize = 0

    /**
     * The copies a decoded raw gets from PhotoSession (base, bloomSourcesOf), from the linear frame: [small] the
     * ~512 px base (box-averaged, [BoxDownProgram]), [halo] the same highlight-boosted (only when bloom or film halation is
     * active), and [tail] box-filtered to ~64 px and scattered by [BloomTail]'s kernel (only when bloom is active).
     */
    /**
     * Blends [heldFrame] (if any) into pass 1's linear frame with the GPU's blending: Mix (mean), Lighten (max),
     * Screen (`a + (1 - a) * b`), or Darken (min), matching [HeldBlend] used by the raw merge. One draw of a 512 px
     * texture; nothing at all while unset, and its texture goes as soon as it is.
     */
    private fun blendHeld() {
        val held = heldFrame
        heldBlended = false
        if (held == null) {
            if (heldTexture != 0) {
                GLES30.glDeleteTextures(1, intArrayOf(heldTexture), 0)
                heldTexture = 0
                heldTextureId = Int.MIN_VALUE
            }
            return
        }
        if (heldTexture == 0) heldTexture = GlUtil.createTexture(GLES30.GL_LINEAR)
        if (heldTextureId != held.imageId) {
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, heldTexture)
            // A view of its own: the copy's buffer is shared with the live analysis, whose position it mustn't move.
            GlUtil.uploadHalfRgb(held.image.width, held.image.height, held.image.pixels.duplicate())
            heldTextureId = held.imageId
        }
        val program = heldBlend ?: HeldBlendProgram().also { heldBlend = it }
        linear.bindKeeping()
        GLES30.glEnable(GLES30.GL_BLEND)
        // The alpha keeps the frame's own; min/max ignore the factors.
        when (held.blend) {
            HeldBlend.MIX -> {
                GLES30.glBlendEquation(GLES30.GL_FUNC_ADD)
                GLES30.glBlendColor(0f, 0f, 0f, 0.5f)
                GLES30.glBlendFuncSeparate(GLES30.GL_CONSTANT_ALPHA, GLES30.GL_ONE_MINUS_CONSTANT_ALPHA, GLES30.GL_ZERO, GLES30.GL_ONE)
            }
            HeldBlend.LIGHTEN -> {
                GLES30.glBlendEquationSeparate(GLES30.GL_MAX, GLES30.GL_FUNC_ADD)
                GLES30.glBlendFuncSeparate(GLES30.GL_ONE, GLES30.GL_ONE, GLES30.GL_ZERO, GLES30.GL_ONE)
            }
            HeldBlend.SCREEN -> {
                // 1 - (1 - a)(1 - b) = a + (1 - a) * b; HeldBlendProgram clamps source `a` to 0..1.
                GLES30.glBlendEquation(GLES30.GL_FUNC_ADD)
                GLES30.glBlendFuncSeparate(GLES30.GL_ONE, GLES30.GL_ONE_MINUS_SRC_COLOR, GLES30.GL_ZERO, GLES30.GL_ONE)
            }
            HeldBlend.DARKEN -> {
                GLES30.glBlendEquationSeparate(GLES30.GL_MIN, GLES30.GL_FUNC_ADD)
                GLES30.glBlendFuncSeparate(GLES30.GL_ONE, GLES30.GL_ONE, GLES30.GL_ZERO, GLES30.GL_ONE)
            }
        }
        program.draw(quad!!, heldTexture, held.uvMap, clampToUnit = held.blend == HeldBlend.SCREEN)
        GLES30.glBlendEquation(GLES30.GL_FUNC_ADD)
        GLES30.glDisable(GLES30.GL_BLEND)
        heldBlended = true
    }

    private fun makeCopies(w: Int, h: Int, sw: Int, sh: Int, tw: Int, th: Int, needHalo: Boolean, needTail: Boolean) {
        small.ensure(sw, sh)
        small.bindForDrawing()
        copy!!.draw(quad!!, linear.texture, w, h, sw, sh)
        if (!needHalo && !needTail) return
        halo.ensure(sw, sh)
        halo.bindForDrawing()
        ensureBoost().draw(quad!!, small.texture, sw, sh)
        if (!needTail) return
        tailRaw.ensure(tw, th)
        tailRaw.bindForDrawing()
        ensureBoxDown().draw(quad!!, halo.texture, sw, sh)
        tail.ensure(tw, th * BloomTail.BANDS)
        tail.bindForDrawing()
        ensureTailScatter().draw(quad!!, tailRaw.texture, tw, th)
    }

    /** The current buffer's data space (android.hardware.DataSpace), or 0 = unknown before Android 13. */
    private fun dataSpaceOf(st: SurfaceTexture): Int =
        if (android.os.Build.VERSION.SDK_INT >= 33) st.dataSpace else 0

    private fun bindUnit(unit: Int, texture: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    /** Starts reading back the ~512 px base copy ([makeCopies] drew it this frame). */
    private fun startBase(sw: Int, sh: Int, frameNs: Long) {
        forgetOldErrors("the live analysis's copy")
        val f32 = baseRead
        if (f32 != null) {
            // [small], texel for texel, in a format glReadPixels(GL_FLOAT) copies without converting.
            f32.ensure(sw, sh)
            f32.bindForDrawing()
            copy!!.draw(quad!!, small.texture, sw, sh, sw, sh)
        } else {
            small.bindKeeping()
        }
        val bytes = sw * sh * 16
        if (pixelBuffer == 0) {
            val ids = IntArray(1)
            GLES30.glGenBuffers(1, ids, 0)
            pixelBuffer = ids[0]
            pixelBufferSize = 0
        }
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, pixelBuffer)
        if (pixelBufferSize < bytes) {
            GLES30.glBufferData(GLES30.GL_PIXEL_PACK_BUFFER, bytes, null, GLES30.GL_STREAM_READ)
            pixelBufferSize = bytes
        }
        GLES30.glReadPixels(0, 0, sw, sh, GLES30.GL_RGBA, GLES30.GL_FLOAT, 0) // into the buffer, no wait
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        val fence = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        GLES30.glFlush()
        if (GLES30.glGetError() != GLES30.GL_NO_ERROR) {
            GLES30.glDeleteSync(fence)
            return
        }
        pending = PendingRead(pixelBuffer, fence, sw, sh, SystemClock.uptimeMillis(), frameNs, heldBlended)
    }

    /** When a GL error from before a readback was last logged (uptime ms). */
    private var oldErrorLoggedAt = 0L

    /**
     * A readback is given up when GL reports an error, which stays reported until somebody asks. One left behind by an
     * earlier pass must not cost [what] every time: the subject tracker, and the gimbal that turns after it, would stand
     * still without a word, and the live exposure too.
     */
    private fun forgetOldErrors(what: String) {
        var first = GLES30.GL_NO_ERROR
        // Bounded: a lost context reports errors for ever.
        for (i in 0 until 8) {
            val error = GLES30.glGetError()
            if (error == GLES30.GL_NO_ERROR) break
            if (first == GLES30.GL_NO_ERROR) first = error
        }
        val now = SystemClock.uptimeMillis()
        if (first != GLES30.GL_NO_ERROR && now - oldErrorLoggedAt >= 5000L) {
            oldErrorLoggedAt = now
            Log.w("RawBoyViewfinder", "GL error 0x${first.toString(16)} from before $what")
        }
    }

    /**
     * Draws a greyscale copy of the [w] x [h] linear frame ([texture]), at most [maxDimension] px on the
     * long side, into [target] and starts [read]ing it back.
     */
    private fun startLuma(w: Int, h: Int, target: Target, read: LumaRead, maxDimension: Int, texture: Int = linear.texture) {
        forgetOldErrors("a grey copy")
        val scale = min(1f, maxDimension.toFloat() / max(w, h))
        val lw = max(4, (w * scale).roundToInt() / 4 * 4)
        val lh = max(1, (h * scale).roundToInt())
        target.ensure(lw / 4, lh)
        target.bindForDrawing()
        ensureLumaProgram().draw(quad!!, texture, w, h, lw, lh)
        read.start(lw, lh)
    }

    /**
     * A greyscale readback in flight ([onLuma]'s or [onTrackLuma]'s), as the base's (pixel buffer + fence, collected
     * on a later frame): its target holds 4 grey pixels per RGBA8 texel, so the bytes come back in pixel order.
     */
    private class LumaRead {
        private var buffer = 0
        private var size = 0
        private var fence = 0L
        private var width = 0
        private var height = 0
        val busy get() = fence != 0L

        fun reset() {
            buffer = 0
            size = 0
            fence = 0L
        }

        /** Reads the bound [width] x [height] grey target (a quarter as wide in texels) into the buffer, no wait. */
        fun start(width: Int, height: Int) {
            val bytes = width * height
            if (buffer == 0) {
                val ids = IntArray(1)
                GLES30.glGenBuffers(1, ids, 0)
                buffer = ids[0]
                size = 0
            }
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, buffer)
            if (size < bytes) {
                GLES30.glBufferData(GLES30.GL_PIXEL_PACK_BUFFER, bytes, null, GLES30.GL_STREAM_READ)
                size = bytes
            }
            GLES30.glReadPixels(0, 0, width / 4, height, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, 0)
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
            val f = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
            GLES30.glFlush()
            if (GLES30.glGetError() != GLES30.GL_NO_ERROR) {
                GLES30.glDeleteSync(f)
                return
            }
            fence = f
            this.width = width
            this.height = height
        }

        /** The finished copy (width, height, pixels), or null while none is ready. */
        fun collect(): Triple<Int, Int, ByteArray>? {
            if (fence == 0L) return null
            val status = GLES30.glClientWaitSync(fence, 0, 0)
            if (status == GLES30.GL_TIMEOUT_EXPIRED) return null
            GLES30.glDeleteSync(fence)
            fence = 0L
            if (status == GLES30.GL_WAIT_FAILED) return null
            val n = width * height
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, buffer)
            val mapped = GLES30.glMapBufferRange(GLES30.GL_PIXEL_PACK_BUFFER, 0, n, GLES30.GL_MAP_READ_BIT) as? ByteBuffer
            val out = mapped?.let { ByteArray(n).also { bytes -> it.get(bytes) } }
            GLES30.glUnmapBuffer(GLES30.GL_PIXEL_PACK_BUFFER)
            GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
            return out?.let { Triple(width, height, it) }
        }
    }

    /** Hands over the readback once the GPU has finished it; returns at once otherwise. */
    private fun collectBase() {
        val read = pending ?: return
        val status = GLES30.glClientWaitSync(read.fence, 0, 0)
        if (status == GLES30.GL_TIMEOUT_EXPIRED) return
        GLES30.glDeleteSync(read.fence)
        pending = null
        if (status == GLES30.GL_WAIT_FAILED) return
        val n = read.width * read.height * 4
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, read.buffer)
        val mapped = GLES30.glMapBufferRange(GLES30.GL_PIXEL_PACK_BUFFER, 0, n * 4, GLES30.GL_MAP_READ_BIT) as? ByteBuffer
        val rgba = mapped?.let {
            FloatArray(n).also { out -> it.order(ByteOrder.nativeOrder()).asFloatBuffer().get(out) }
        }
        GLES30.glUnmapBuffer(GLES30.GL_PIXEL_PACK_BUFFER)
        GLES30.glBindBuffer(GLES30.GL_PIXEL_PACK_BUFFER, 0)
        stats.readback(SystemClock.uptimeMillis() - read.started)
        if (rgba != null) onBase(read.width, read.height, rgba, read.frameNs, read.blended)
    }

    private val stats = FrameStats()

    /** GPU time per stage while recording ([GpuTimer]); made in the current context, dropped with it. */
    private var gpuTimer: GpuTimer? = null
    private val drops = DropLog()

    /**
     * While recording: finds camera frames that never reached the GL thread (the SurfaceTexture keeps only the newest,
     * so a late draw loses the one before) and logs what the GL thread spent its time on around each (tag RawBoyVideo):
     * the time since the last draw ended (the screen's swap, waiting for the GLSurfaceView), latching the frame, pass 1
     * and the copies, the readbacks, the develop (screen), the video draw and the encoder's swap. Plus a summary every
     * 5 s. Costs a few clock reads a frame.
     */
    private class DropLog {
        private val marks = LongArray(STEPS)
        private val previous = LongArray(STEPS + 1)
        private var start = 0L
        private var lastEnd = 0L
        private var idle = 0L
        private var lastFrameNs = 0L
        private var period = 0L
        private var recording = false
        private var logged = 0
        private var frames = 0
        private var dropped = 0
        private var worst = LongArray(STEPS + 1)
        private var since = 0L

        fun begin() {
            start = System.nanoTime()
            idle = if (lastEnd != 0L) start - lastEnd else 0L
            marks.fill(0L)
        }

        fun mark(step: Int) {
            marks[step] = System.nanoTime()
        }

        /** The latched frame: counts the camera frames between it and the last one. */
        fun frame(frameNs: Long, recording: Boolean) {
            if (recording != this.recording) {
                this.recording = recording
                lastFrameNs = 0L
                period = 0L
                logged = 0
                frames = 0
                dropped = 0
                worst.fill(0L)
                since = start
                if (recording) Log.d(TAG, "recording: watching for dropped frames")
            }
            if (!recording || frameNs == lastFrameNs) return
            val gap = if (lastFrameNs != 0L) frameNs - lastFrameNs else 0L
            lastFrameNs = frameNs
            if (gap <= 0L) return
            // The frame period: the shortest gap seen (the camera runs at a fixed rate while recording).
            period = if (period == 0L) gap else min(period, gap)
            frames++
            val missing = ((gap + period / 2) / period - 1).toInt()
            if (missing <= 0) return
            dropped += missing
            if (logged++ < MAX_LINES) {
                Log.d(
                    TAG,
                    "dropped %d frame(s) before %d (gap %.1f ms). Last draw: %s. This one: idle %.1f ms".format(
                        missing, frameNs / 1_000_000, gap / 1e6, describe(previous), idle / 1e6,
                    ),
                )
            }
        }

        fun end() {
            val end = System.nanoTime()
            previous[0] = idle
            var t = start
            for (i in 0 until STEPS) {
                val m = if (marks[i] != 0L) marks[i] else t
                previous[i + 1] = m - t
                t = m
            }
            lastEnd = end
            if (!recording) return
            for (i in 0..STEPS) worst[i] = max(worst[i], previous[i])
            if (end - since >= 5_000_000_000L) {
                val summary = "%d frames, %d dropped; worst %s".format(frames, dropped, describe(worst))
                Log.d(TAG, summary)
                VideoDropStats.last = summary
                frames = 0
                dropped = 0
                worst.fill(0L)
                since = end
            }
        }

        private fun describe(t: LongArray): String =
            NAMES.indices.joinToString(", ") { "%s %.1f".format(NAMES[it], t[it] / 1e6) } + " ms"

        companion object {
            const val TAG = "RawBoyVideo"
            const val LATCH = 0
            const val COPIES = 1
            const val READBACKS = 2
            const val DEVELOP = 3
            const val VIDEO = 4
            const val STEPS = 5
            const val MAX_LINES = 40
            val NAMES = arrayOf("idle", "latch", "copies", "readbacks", "develop", "video")
        }
    }

    /** Logs frame rate and GL-thread time every few seconds (tag RawBoyViewfinder), for tuning on the phone. */
    private class FrameStats {
        private var frames = 0
        private var cpuMs = 0L
        private var worstMs = 0L
        private var readbacks = 0
        private var readbackMs = 0L
        private var since = SystemClock.uptimeMillis()

        fun frame(ms: Long) {
            frames++
            cpuMs += ms
            worstMs = max(worstMs, ms)
            val now = SystemClock.uptimeMillis()
            if (now - since >= 5000) {
                Log.d(
                    "RawBoyViewfinder",
                    "%.1f fps, GL thread %.1f ms/frame (worst %d), readback latency %.0f ms".format(
                        frames * 1000f / (now - since), cpuMs.toFloat() / frames, worstMs,
                        if (readbacks > 0) readbackMs.toFloat() / readbacks else 0f,
                    ),
                )
                frames = 0
                cpuMs = 0
                worstMs = 0
                readbacks = 0
                readbackMs = 0
                since = now
            }
        }

        fun readback(ms: Long) {
            readbacks++
            readbackMs += ms
        }
    }

    /**
     * Stops delivering frames; call when the camera closes (after the GL view has paused). Gives the raw frame on show
     * back to its pool: a [RawPreviewFrames] pool is shared by every view made on it, and a frame kept by a view that
     * has gone is lost to the pool for good (RawBoy Video's player, a pool of 2, went black on the third take opened).
     */
    fun release() {
        surfaceTexture?.setOnFrameAvailableListener(null)
        rawFrames?.onFrame = null
        rawFrames?.admit = null
        rawFrames?.paused = false
        rawFrames?.share?.detach()
        rawShown?.let { rawFrames?.recycle(it) }
        rawShown = null
    }

    /** A half-float colour target (RGBA8 with [bytes], RGB10_A2 with [tenBit]); row 0 = top of the image. */
    private class Target(
        private val bytes: Boolean = false,
        private val float32: Boolean = false,
        private val tenBit: Boolean = false,
    ) {
        var texture = 0
        private var framebuffer = 0
        private var width = 0
        private var height = 0

        fun reset() {
            texture = 0
            framebuffer = 0
            width = 0
            height = 0
        }

        fun ensure(w: Int, h: Int) {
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
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0,
                when {
                    tenBit -> GLES30.GL_RGB10_A2
                    bytes -> GLES30.GL_RGBA8
                    float32 -> GLES30.GL_RGBA32F
                    else -> GLES30.GL_RGBA16F
                },
                w, h, 0, GLES30.GL_RGBA,
                when {
                    tenBit -> GLES30.GL_UNSIGNED_INT_2_10_10_10_REV
                    bytes -> GLES30.GL_UNSIGNED_BYTE
                    float32 -> GLES30.GL_FLOAT
                    else -> GLES30.GL_HALF_FLOAT
                },
                null,
            )
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
            GLES30.glFramebufferTexture2D(
                GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0, GLES30.GL_TEXTURE_2D, texture, 0,
            )
            val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
            check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) { "Viewfinder framebuffer incomplete: 0x${status.toString(16)}" }
        }

        /** For a pass that draws the whole target: its old picture isn't kept. */
        fun bindForDrawing() {
            bindKeeping()
            discardOldPicture()
        }

        /** For drawing over the picture in it, or reading it. */
        fun bindKeeping() {
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
            GLES30.glViewport(0, 0, width, height)
        }
    }

    /** Camera frame (external OES texture) -> upright scene-linear Rec.2020. */
    private class LinearizeProgram(private val yuv: Boolean) {
        private val id = GlUtil.createProgram(VERTEX, if (yuv) YUV_FRAGMENT else FRAGMENT)
        private val uCamera = GLES30.glGetUniformLocation(id, "uCamera")
        private val uTexMatrix = GLES30.glGetUniformLocation(id, "uTexMatrix")
        private val uRotation = GLES30.glGetUniformLocation(id, "uRotation")
        private val uGamma = GLES30.glGetUniformLocation(id, "uGamma")
        private val uLinearToe = GLES30.glGetUniformLocation(id, "uLinearToe")
        private val uHlg = GLES30.glGetUniformLocation(id, "uHlg")
        private val uAppleLog = GLES30.glGetUniformLocation(id, "uAppleLog")
        private val uScale = GLES30.glGetUniformLocation(id, "uScale")
        private val uMirror = GLES30.glGetUniformLocation(id, "uMirror")
        private val uZoom = GLES30.glGetUniformLocation(id, "uZoom")
        private val uColor = GLES30.glGetUniformLocation(id, "uColor")
        private val uYuvToRgb = GLES30.glGetUniformLocation(id, "uYuvToRgb")
        private val uYuvOffset = GLES30.glGetUniformLocation(id, "uYuvOffset")
        private var yuvDataSpace = -1
        private var yuvHlg = false
        private var yuvWide = false
        private var cachedYuvMatrix: FloatArray? = null
        private var cachedYuvOffset: FloatArray? = null

        fun draw(quad: FullscreenQuad, texMatrix: FloatArray, f: Frame, dataSpace: Int, zoom: Float) {
            GLES30.glUseProgram(id)
            GLES30.glUniform1i(uCamera, 0)
            GLES30.glUniformMatrix4fv(uTexMatrix, 1, false, texMatrix, 0)
            // Camera2 usually rotates preview buffers to the display's natural orientation itself, through
            // the SurfaceTexture transform (Pixel phones do; the emulator doesn't). Rotate only when it hasn't:
            // a matrix that turns by 90 degrees has its scale on the off-diagonal (column-major [1], [4]).
            val matrixRotates = abs(texMatrix[1]) > abs(texMatrix[0])
            val turns = if (matrixRotates) 0 else ((f.rotation / 90) % 4 + 4) % 4
            GLES30.glUniform1i(uRotation, turns)
            // SurfaceTexture's matrix normally flips t only (determinant < 0); for a front camera Camera2 usually
            // adds the selfie mirror itself (determinant > 0). Mirror here only when it hasn't.
            val determinant = texMatrix[0] * texMatrix[5] - texMatrix[1] * texMatrix[4]
            GLES30.glUniform1f(uMirror, if (f.mirror && determinant < 0f) 1f else 0f)
            GLES30.glUniform1f(uZoom, zoom)
            GLES30.glUniform1f(uGamma, f.gamma)
            GLES30.glUniform1f(uLinearToe, f.linearToe)
            GLES30.glUniform1f(uHlg, if (f.hlg10 && !f.appleLog) 1f else 0f)
            GLES30.glUniform1f(uAppleLog, if (f.appleLog) 1f else 0f)
            GLES30.glUniform1f(uScale, f.scale)
            val color = f.color ?: if (f.hlg10 || f.appleLog) REC2020_IDENTITY else SRGB_TO_REC2020
            GLES30.glUniformMatrix3fv(uColor, 1, false, color, 0)
            if (yuv) {
                if (dataSpace != yuvDataSpace || f.hlg10 != yuvHlg || f.appleLog != yuvWide || cachedYuvMatrix == null) {
                    yuvDataSpace = dataSpace
                    yuvHlg = f.hlg10
                    yuvWide = f.appleLog
                    val (matrix, offset) = yuvToRgb(dataSpace, f.hlg10 && !f.appleLog, bt2020Source = f.appleLog)
                    cachedYuvMatrix = matrix
                    cachedYuvOffset = offset
                    Log.d("RawBoyViewfinder", "camera data space 0x${dataSpace.toString(16)} hlg10=${f.hlg10}")
                }
                GLES30.glUniformMatrix3fv(uYuvToRgb, 1, false, cachedYuvMatrix!!, 0)
                GLES30.glUniform3fv(uYuvOffset, 1, cachedYuvOffset!!, 0)
            }
            quad.draw()
        }

        /**
         * Y'CbCr -> R'G'B' for a camera buffer: BT.601 (JFIF) for SDR, BT.2020 limited-range for 10-bit HLG10
         * (unless the data space explicitly declares full range). The data space's standard can't be trusted for SDR:
         * the Pixel 9 Pro labels its SDR preview sRGB (0x8810000), so the driver decoded with BT.709, but the ISP
         * encodes BT.601; fitted against the raw, BT.601 leaves no cross-channel error.
         * Returns a GL column-major matrix and the offset to subtract first.
         */
        private fun yuvToRgb(dataSpace: Int, hlg10: Boolean, bt2020Source: Boolean = false): Pair<FloatArray, FloatArray> {
            val standard = (dataSpace shr 16) and 0x3f
            val range = (dataSpace shr 27) and 0x7
            val bt2020 = hlg10 || bt2020Source || standard == 6 || standard == 7
            val (kr, kb) = if (bt2020) 0.2627f to 0.0593f else 0.299f to 0.114f
            val kg = 1f - kr - kb
            // HLG10 P010 streams are ITU-R BT.2100 limited range (64..940 / 64..960) unless explicitly RANGE_FULL (1).
            val limited = if (hlg10) range != 1 else range == 2
            val sy = when {
                !limited -> 1f
                hlg10 -> 1023f / 876f
                else -> 255f / 219f
            }
            val sc = when {
                !limited -> 1f
                hlg10 -> 1023f / 896f
                else -> 255f / 224f
            }
            // Columns: Y, Cb, Cr.
            val matrix = floatArrayOf(
                sy, sy, sy,
                0f, -2f * kb * (1f - kb) / kg * sc, 2f * (1f - kb) * sc,
                2f * (1f - kr) * sc, -2f * kr * (1f - kr) / kg * sc, 0f,
            )
            val yOff = if (!limited) 0f else if (hlg10) 64f / 1023f else 16f / 255f
            val cOff = if (hlg10 || bt2020Source) 512f / 1023f else 128f / 255f
            val offset = floatArrayOf(yOff, cOff, cOff)
            return matrix to offset
        }

        companion object {
            /** [FRAGMENT] sampling the camera's Y'CbCr (GL_EXT_YUV_target) and converting it with [yuvToRgb]. */
            val YUV_FRAGMENT = FRAGMENT
                .replace(
                    "#extension GL_OES_EGL_image_external_essl3 : require",
                    "#extension GL_EXT_YUV_target : require",
                )
                .replace(
                    "uniform samplerExternalOES uCamera;",
                    "uniform __samplerExternal2DY2YEXT uCamera;\nuniform mat3 uYuvToRgb;\nuniform vec3 uYuvOffset;",
                )
                .replace(
                    "clamp(texture(uCamera, st).rgb, 0.0, 1.0)",
                    "clamp(uYuvToRgb * (texture(uCamera, st).rgb - uYuvOffset), 0.0, 1.0)",
                )
                .also { check(it.contains("uYuvToRgb *")) }

            /** Plain sRGB -> Rec.2020 primaries, GL column-major. */
            val SRGB_TO_REC2020 = floatArrayOf(
                0.6274040f, 0.0690970f, 0.0163916f,
                0.3292820f, 0.9195400f, 0.0880132f,
                0.0433136f, 0.0113612f, 0.8955950f,
            )

            /** Identity 3x3 matrix for streams already in Rec.2020 primaries (HLG10). */
            val REC2020_IDENTITY = floatArrayOf(
                1f, 0f, 0f,
                0f, 1f, 0f,
                0f, 0f, 1f,
            )

            // Output row 0 (window y = 0) is the top of the upright image, as for decoded raws.
            const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUp; // upright image coordinates, y = 0 at the top
void main() {
    vUp = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""
            const val FRAGMENT = """#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
uniform samplerExternalOES uCamera;
uniform mat4 uTexMatrix;
uniform int uRotation; // clockwise quarter turns from buffer to upright
uniform float uGamma;  // <= 0: sRGB curve
uniform float uLinearToe; // > 0: the sRGB curve is a straight line from black up to this input (Frame.linearToe)
uniform float uHlg;    // > 0.5: 10-bit ITU-R BT.2100 HLG inverse OETF
uniform float uAppleLog; // > 0.5: inverse Apple Log (Apple Log Profile white paper; as film_form.glsl encodes it)
uniform float uScale;
uniform float uMirror; // 1: show a mirror image
uniform float uZoom;   // digital zoom: the centre 1/uZoom of the frame
uniform mat3 uColor;   // linear preview RGB -> Rec.2020
in vec2 vUp;
out vec4 fragColor;

vec3 hlgDecode(vec3 e) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    vec3 x = clamp(e, 0.0, 1.0);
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
    vec2 zoomed = 0.5 + (vUp - 0.5) / uZoom;
    float u = mix(zoomed.x, 1.0 - zoomed.x, uMirror);
    float v = zoomed.y;
    // Buffer position (y = 0 at the buffer's top) that lands at (u, v) after rotating clockwise.
    vec2 b;
    if (uRotation == 1) b = vec2(v, 1.0 - u);
    else if (uRotation == 2) b = vec2(1.0 - u, 1.0 - v);
    else if (uRotation == 3) b = vec2(1.0 - v, u);
    else b = vec2(u, v);
    // SurfaceTexture coordinates have t = 0 at the bottom.
    vec2 st = (uTexMatrix * vec4(b.x, 1.0 - b.y, 0.0, 1.0)).xy;
    vec3 c = clamp(texture(uCamera, st).rgb, 0.0, 1.0);
    vec3 lin;
    if (uAppleLog > 0.5) {
        lin = max(appleLogDecode(c), 0.0);
    } else if (uHlg > 0.5) {
        lin = hlgDecode(c);
    } else {
        lin = uGamma > 0.0
            ? pow(c, vec3(uGamma))
            : mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(0.04045, c));
        if (uGamma <= 0.0 && uLinearToe > 0.0) {
            float toeCode = 1.055 * pow(uLinearToe, 1.0 / 2.4) - 0.055;
            lin = mix(c * (uLinearToe / toeCode), lin, step(toeCode, c));
        }
    }
    fragColor = vec4(uColor * lin * uScale, 1.0);
}
"""
        }
    }

    /** Draws one of [BOOST], [BOX_DOWN], [TAIL_SCATTER] over the whole target (row 0 = top) from one source texture. */
    private class PassProgram(fragment: String) {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, fragment)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uSourceTexel = GLES30.glGetUniformLocation(id, "uSourceTexel")

        fun draw(quad: FullscreenQuad, texture: Int, sourceWidth: Int, sourceHeight: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform2f(uSourceTexel, 1f / sourceWidth, 1f / sourceHeight)
            quad.draw()
        }

        companion object {
            /** Same-size copy with the shader's bloomBoost (and the native downsample's). */
            const val BOOST = """#version 300 es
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
            /** 8x box downscale. */
            const val BOX_DOWN = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform vec2 uSourceTexel;
in vec2 vUp;
out vec4 fragColor;
void main() {
    // 8x box: 4x4 bilinear taps, each the mean of 2x2 source texels.
    vec3 s = vec3(0.0);
    for (int j = 0; j < 4; ++j) {
        for (int i = 0; i < 4; ++i) {
            s += texture(uSource, vUp + vec2(float(2 * i - 3), float(2 * j - 3)) * uSourceTexel).rgb;
        }
    }
    fragColor = vec4(s * 0.0625, 1.0);
}
"""
            /**
             * BloomTail's kernel and bands (keep the two in step): the target is the source's size x 6 bands high,
             * band k kneed at exposure 2^k; edges clamped by the sampler.
             */
            const val TAIL_SCATTER = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform vec2 uSourceTexel;
in vec2 vUp;
out vec4 fragColor;
void main() {
    float band = floor(vUp.y * 6.0);
    vec2 uv = vec2(vUp.x, vUp.y * 6.0 - band);
    float gain = exp2(band);
    vec3 s = vec3(0.0);
    float ws = 0.0;
    for (int j = -6; j <= 6; ++j) {
        for (int i = -6; i <= 6; ++i) {
            float r2 = float(i * i + j * j);
            float rim = 1.0 - r2 / 49.0;
            if (rim <= 0.0) continue;
            float w = pow(1.0 + sqrt(r2) / 0.6, -2.2) * rim * rim;
            vec3 c = texture(uSource, uv + vec2(i, j) * uSourceTexel).rgb;
            s += w * smoothstep(0.36, 1.44, max(c.r, max(c.g, c.b)) * gain) * c; // develop.glsl's bloomKnee
            ws += w;
        }
    }
    fragColor = vec4(s / ws, 1.0);
}
"""
        }
    }

    /**
     * The flat video picture: the linear Rec.2020 frame times the exposure, cropped to the part [uSpan] shows,
     * Apple Log encoded (Apple's published curve, the same the film LUTs take in). Output has the picture's top at high y,
     * as the develop pass draws it.
     */
    private class FlatProgram {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uSpan = GLES30.glGetUniformLocation(id, "uSpan")
        private val uGain = GLES30.glGetUniformLocation(id, "uGain")

        fun draw(quad: FullscreenQuad, texture: Int, spanX: Float, spanY: Float, gain: Float) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform2f(uSpan, spanX, spanY)
            GLES30.glUniform1f(uGain, gain)
            quad.draw()
        }

        companion object {
            const val FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform vec2 uSpan;
uniform float uGain;
in vec2 vUp;
out vec4 fragColor;
vec3 appleLog(vec3 r) {
    const float R0 = -0.05641088, RT = 0.01, C = 47.28711236, B = 0.00964052, G = 0.08550479, D = 0.69336945;
    vec3 lg = G * log2(max(r, RT) + B) + D;
    vec3 sq = C * (r - R0) * (r - R0);
    return mix(vec3(0.0), mix(sq, lg, step(vec3(RT), r)), step(vec3(R0), r));
}
void main() {
    // vUp.y is high at the picture's top; the texture's row 0 is the top.
    vec2 uv = vec2(0.5 + (vUp.x - 0.5) * uSpan.x, 0.5 - (vUp.y - 0.5) * uSpan.y);
    vec3 lin = texture(uSource, uv).rgb * uGain;
    fragColor = vec4(clamp(appleLog(lin), 0.0, 1.0), 1.0);
}
"""
        }
    }

    /**
     * Copies the upright pass-2 picture onto the window turned clockwise by `turns` quarter turns. Window and texture
     * coordinates both have y up here (the develop drew with flipY, so the picture's top is the texture's top).
     */
    /** [heldFrame]'s texture laid over the linear frame through its uv map; the blend state does the mixing. */
    private class HeldBlendProgram {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uOrigin = GLES30.glGetUniformLocation(id, "uOrigin")
        private val uAlongX = GLES30.glGetUniformLocation(id, "uAlongX")
        private val uAlongY = GLES30.glGetUniformLocation(id, "uAlongY")
        private val uClamp = GLES30.glGetUniformLocation(id, "uClamp")

        fun draw(quad: FullscreenQuad, texture: Int, m: FloatArray, clampToUnit: Boolean) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform2f(uOrigin, m[0], m[1])
            GLES30.glUniform2f(uAlongX, m[2], m[3])
            GLES30.glUniform2f(uAlongY, m[4], m[5])
            GLES30.glUniform1i(uClamp, if (clampToUnit) 1 else 0)
            quad.draw()
        }

        companion object {
            const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform vec2 uOrigin;
uniform vec2 uAlongX;
uniform vec2 uAlongY;
uniform int uClamp;
in vec2 vUp;
out vec4 fragColor;
void main() {
    vec2 p = uOrigin + vUp.x * uAlongX + vUp.y * uAlongY;
    // Outside the held frame (the phone was turned between the shots): the live frame stays.
    if (p.x < 0.0 || p.x > 1.0 || p.y < 0.0 || p.y > 1.0) discard;
    vec3 rgb = max(texture(uSource, p).rgb, 0.0);
    if (uClamp != 0) rgb = min(rgb, 1.0);
    fragColor = vec4(rgb, 1.0);
}
"""
        }
    }

    private class TurnProgram {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uTurns = GLES30.glGetUniformLocation(id, "uTurns")
        private val uScale = GLES30.glGetUniformLocation(id, "uScale")
        private val uMinified = GLES30.glGetUniformLocation(id, "uMinified")
        private val uMirror = GLES30.glGetUniformLocation(id, "uMirror")

        fun draw(
            quad: FullscreenQuad, texture: Int, turns: Int, scaleX: Float = 1f, scaleY: Float = 1f, minified: Boolean = false,
            mirror: Boolean = false,
        ) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform1i(uTurns, turns)
            GLES30.glUniform2f(uScale, scaleX, scaleY)
            GLES30.glUniform1i(uMinified, if (minified) 1 else 0)
            GLES30.glUniform1i(uMirror, if (mirror) 1 else 0)
            quad.draw()
        }

        companion object {
            const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform int uTurns;
uniform vec2 uScale;
uniform int uMirror;   // 1: the turned picture is mirrored left to right
uniform int uMinified; // 1: the texture is 1.5 to 4 times the window's size
in vec2 vUp;
out vec4 fragColor;
void main() {
    // The picture point shown at window point vUp after turning the picture clockwise.
    vec2 at = uMirror == 1 ? vec2(1.0 - vUp.x, vUp.y) : vUp;
    vec2 p;
    if (uTurns == 1) p = vec2(1.0 - at.y, at.x);
    else if (uTurns == 2) p = 1.0 - at;
    else if (uTurns == 3) p = vec2(at.y, 1.0 - at.x);
    else p = at;
    vec2 uv = 0.5 + (p - 0.5) / uScale;
    vec2 across = dFdx(uv) * 0.25;
    vec2 down = dFdy(uv) * 0.25;
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
        fragColor = vec4(0.0, 0.0, 0.0, 1.0);
    } else if (uMinified == 1) {
        // Four bilinear taps, each the mean of 2 x 2 texels, spread over the window's pixel: no mipmaps needed.
        vec3 sum = texture(uSource, uv - across - down).rgb + texture(uSource, uv + across - down).rgb
            + texture(uSource, uv - across + down).rgb + texture(uSource, uv + across + down).rgb;
        fragColor = vec4(sum * 0.25, 1.0);
    } else {
        fragColor = vec4(texture(uSource, uv).rgb, 1.0);
    }
}
"""
        }
    }

    /**
     * The linear frame -> grey for reading QR codes, 4 pixels per RGBA8 texel (a quarter of the bytes an RGBA readback
     * would move), each averaged over its share of the frame.
     */
    private class LumaProgram {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uWidth = GLES30.glGetUniformLocation(id, "uWidth")
        private val uSpan = GLES30.glGetUniformLocation(id, "uSpan")
        private val uTaps = GLES30.glGetUniformLocation(id, "uTaps")

        fun draw(quad: FullscreenQuad, texture: Int, w: Int, h: Int, width: Int, height: Int) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform1f(uWidth, width.toFloat())
            GLES30.glUniform2f(uSpan, 1f / width, 1f / height)
            // Two across at least: one tap between 1 and 2 pixels apart would skip some of them.
            GLES30.glUniform1i(uTaps, BoxDownProgram.taps(w, h, width, height).coerceAtLeast(2))
            quad.draw()
        }

        companion object {
            // y / (y + 0.06): raw units put a normal scene's key (~0.06) at mid grey; QR reading thresholds locally,
            // so any rising curve that keeps shadows and highlights apart will do.
            const val FRAGMENT = """#version 300 es
precision highp float;
uniform sampler2D uSource;
uniform float uWidth; // grey pixels across: 4 per texel
uniform vec2 uSpan;   // one grey pixel, in texture coordinates
uniform int uTaps;    // bilinear taps across and down one grey pixel
in vec2 vUp;
out vec4 fragColor;
float grey(float px) {
    vec2 at = vec2((px + 0.5) / uWidth, vUp.y);
    vec3 c = vec3(0.0);
    float n = float(uTaps);
    for (int j = 0; j < uTaps; ++j) {
        for (int i = 0; i < uTaps; ++i) c += texture(uSource, at + ((vec2(i, j) + 0.5) / n - 0.5) * uSpan).rgb;
    }
    c = max(c / (n * n), 0.0);
    float y = dot(c, vec3(0.2627, 0.6780, 0.0593)); // Rec.2020 luminance
    return y / (y + 0.06);
}
void main() {
    float x = floor(gl_FragCoord.x) * 4.0;
    fragColor = vec4(grey(x), grey(x + 1.0), grey(x + 2.0), grey(x + 3.0));
}
"""
        }
    }

    /**
     * Lightweight frame-0 preview: draws [linear.texture] (upright linear Rec.2020, row 0 = top) directly onto the
     * window with aspect-fit, display turn, soft highlight roll-off, and sRGB gamma. Compiles in ~2 ms and lets the
     * viewfinder show live camera frames immediately while [DevelopProgram] and the first scene analysis warm up.
     */
    private class FastPreviewProgram {
        private val id = GlUtil.createProgram(LinearizeProgram.VERTEX, FRAGMENT)
        private val uSource = GLES30.glGetUniformLocation(id, "uSource")
        private val uTurns = GLES30.glGetUniformLocation(id, "uTurns")
        private val uScale = GLES30.glGetUniformLocation(id, "uScale")
        private val uMono = GLES30.glGetUniformLocation(id, "uMono")

        fun draw(quad: FullscreenQuad, texture: Int, turns: Int, scaleX: Float, scaleY: Float, mono: Boolean) {
            GLES30.glUseProgram(id)
            GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
            GLES30.glUniform1i(uSource, 0)
            GLES30.glUniform1i(uTurns, turns)
            GLES30.glUniform2f(uScale, scaleX, scaleY)
            GLES30.glUniform1f(uMono, if (mono) 1f else 0f)
            quad.draw()
        }

        companion object {
            const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
uniform sampler2D uSource;
uniform int uTurns;
uniform vec2 uScale;
uniform float uMono;
in vec2 vUp;
out vec4 fragColor;
void main() {
    vec2 p;
    if (uTurns == 1) p = vec2(1.0 - vUp.y, vUp.x);
    else if (uTurns == 2) p = 1.0 - vUp;
    else if (uTurns == 3) p = vec2(vUp.y, 1.0 - vUp.x);
    else p = vUp;
    vec2 uv = vec2(0.5 + (p.x - 0.5) / uScale.x, 0.5 - (p.y - 0.5) / uScale.y);
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
        fragColor = vec4(0.0, 0.0, 0.0, 1.0);
        return;
    }
    vec3 r2020 = max(texture(uSource, uv).rgb, 0.0) * 1.6245;
    vec3 srgb;
    if (uMono > 0.5) {
        float y = dot(r2020, vec3(0.2627, 0.6780, 0.0593));
        srgb = vec3(y);
    } else {
        srgb = max(vec3(
            1.6605 * r2020.r - 0.5876 * r2020.g - 0.0728 * r2020.b,
            -0.1246 * r2020.r + 1.1329 * r2020.g - 0.0083 * r2020.b,
            -0.0182 * r2020.r - 0.1006 * r2020.g + 1.1187 * r2020.b
        ), 0.0);
    }
    vec3 mapped = srgb / (1.0 + srgb);
    fragColor = vec4(pow(clamp(mapped, 0.0, 1.0), vec3(1.0 / 2.2)), 1.0);
}
"""
        }
    }

    companion object {
        /** Hears of the camera's frames, for every viewfinder; lives as long as the app. */
        private val frameHandler by lazy {
            Handler(HandlerThread("RawBoy-frames", Process.THREAD_PRIORITY_DISPLAY).apply { start() }.looper)
        }

        const val BASE_MAX_DIMENSION = 512

        /** Camera frames count as arriving while the last asked for a draw no longer ago than this (12 fps, hot: 83 ms). */
        private const val FRAMES_FLOW_MS = 100L

        /** The longest a change waits for a camera frame to be drawn with ([requestUpdate]). */
        private const val UPDATE_WAIT_MS = 100L

        /** Grace period after [holdQuality] releases so in-flight GPU work drains before timing resumes. */
        private const val HOLD_SETTLE_MS = 1_500L

        /** The frame counter wraps here (it goes into the shader as a float seed). */
        private const val GRAIN_FRAME_PERIOD = 100_000

        /** [GpuTimer] stages while recording. */
        /** The camera keeps only its newest frame for the viewfinder: no queue for [RecorderRules.DetailLadder] to watch. */
        private const val VIDEO_QUEUE = 8
        private const val LADDER_SKIP = 5
        private val GPU_STAGES = arrayOf("linear+copies", "develop", "screen", "encoder")
        private const val GPU_LINEAR = 0
        private const val GPU_DEVELOP = 1
        private const val GPU_SCREEN = 2
        private const val GPU_ENCODER = 3

        /** 2^ShaderParams.BASE_EXPOSURE_EV: the lift AgX gets, which the film pipeline's input does not include. */
        private const val BASE_EXPOSURE_GAIN = 1.6245f

        /** Long side of [onLuma]'s copies: a QR code a twentieth of the frame wide still gets ~2 px per module. */
        const val LUMA_MAX_DIMENSION = 1280

        /** Long side of [onTrackLuma]'s copies: enough for PatternTracker's 24 px template, ~0.2 ms a search. */
        const val TRACK_MAX_DIMENSION = 320
    }
}
