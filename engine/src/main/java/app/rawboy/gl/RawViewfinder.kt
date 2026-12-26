package app.rawboy.gl

import android.opengl.GLES30
import android.os.SharedMemory
import app.rawboy.raw.BurstNative
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.atomic.AtomicReference

/**
 * The raw viewfinder (prototype, `PreviewProfile.rawViewfinder`): the camera streams RAW_SENSOR frames next to the
 * preview, and the viewfinder's pass 1 builds its linear Rec.2020 image from them instead of from the ISP's preview.
 * Preview and shot then come from the same sensor data through the same colour maths, so no preview colour matrix,
 * tone-curve inverse or per-lens preview gain calibration is needed.
 *
 * One frame: a copy of the sensor data (16-bit, one plane) and the levels it is decoded with, as `decoder_libraw.cpp`
 * decodes a DNG: (raw − black) / (white − black) − extra black, times the lens shading gain, times the white balance
 * multipliers normalised to the largest (LibRaw's pre_mul), camera RGB → Rec.2020 with the raw decoder's matrix.
 * Demosaicing is a 2×2 bin (one RGB pixel per CFA block, the greens averaged): half the sensor's resolution, about the
 * screen's, so it costs nothing a full demosaic would.
 */
class RawPreviewFrame internal constructor(
    /** The sensor data, native byte order, [rowStride] bytes per row; owned by [RawPreviewFrames]' pool. */
    internal val data: ByteBuffer,
) {
    var width = 0
        internal set
    var height = 0
        internal set
    /** Bytes per row of [data] (whole 16-bit samples). */
    var rowStride = 0
        internal set
    /** Camera2's SENSOR_INFO_COLOR_FILTER_ARRANGEMENT: 0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR. */
    var cfa = 0
        internal set
    /** Black per 2×2 position, row-major, in DN. */
    val black = FloatArray(4)
    var white = 1023f
        internal set
    /** White balance multipliers (R, G, B), normalised so the largest is 1. */
    val wb = FloatArray(3)
    /** White-balanced camera RGB → Rec.2020, GL column-major. */
    val color = FloatArray(9)
    var extraBlack = 0f
        internal set
    /** Lens shading gains (R, G averaged, B, 1) on a [shadingCols] × [shadingRows] grid over the sensor; empty = none. */
    var shading = FloatArray(0)
        internal set
    var shadingCols = 0
        internal set
    var shadingRows = 0
        internal set
    var timestampNs = 0L
        internal set
    /** Camera2 CONTROL_POST_RAW_SENSITIVITY_BOOST (100 = 1.0x), carried with the frame for live HW Log encoding. */
    var postRawBoost = 100
        internal set
    /** The samples stay in the ZSL ring ([RawRingShare]) or with [lender]; [data] is empty and the upload pins them. */
    var shared = false
        internal set
    /** With [shared]: the recorder's queue whose frame [lent] holds the samples ([RawPreviewFrames.offerLent]); null = the ring. */
    internal var lender: RawPreviewFrames? = null
    internal var lent: RawPreviewFrame? = null
    /** With [shared]: the recorder's upload that is drawn, no upload of the viewfinder's own ([RawPreviewFrames.offerUploaded]). */
    internal var uploaded: RawUploads.Uploaded? = null
    /** The viewfinder is to show this frame of a recorder's queue once it is on the GPU ([RawPreviewFrames.offerUploaded]). */
    internal var show = false
    /** Uploads reading [data] for another pool's viewfinder now; guarded by the owning [RawPreviewFrames]. */
    internal var pins = 0
    /** Session generation stamped when offered, so the renderer never draws an old lens's frame with a new lens's zoom. */
    var generation = 0
        internal set
}

/**
 * The ZSL ring's native handle as the raw viewfinder sees it ([RawPreviewFrames.offerShared]): a frame pushed into
 * the ring is uploaded from there, so it isn't copied a second time for the viewfinder (25 MB a frame at 30 fps on
 * the Pixel 9 Pro). The camera thread [set]s the handle (0 before it destroys the ring); [pin] runs under the same
 * lock, so it never reaches a destroyed ring, and a pinned ring's destruction waits for [unpin].
 */
class RawRingShare {
    private var handle = 0L

    @Synchronized
    fun set(ring: Long) {
        handle = ring
    }

    /** Pins the frame tagged [timestampNs] (else the newest): the ring handle to [unpin] and the samples, or null. */
    @Synchronized
    internal fun pin(timestampNs: Long, pinnedTs: LongArray): Pair<Long, ByteBuffer>? {
        val h = handle
        if (h == 0L) return null
        val data = BurstNative.ringPin(h, timestampNs, pinnedTs) ?: return null
        return h to data.order(ByteOrder.nativeOrder())
    }

    internal fun unpin(ring: Long) = BurstNative.ringUnpin(ring)
}

/**
 * Hands raw frames from the camera thread to the GL thread: [offer] copies a frame into a free buffer of a small pool
 * (a frame is dropped when all are in use, rather than blocking the camera thread), the renderer [take]s the newest
 * (or [poll]s in FIFO order when [fifo] is true) and gives it back with [recycle] once uploaded. The camera's own Image
 * is closed as soon as it is copied, so the raw reader never runs out of buffers for a still.
 */
class RawPreviewFrames(private val poolSize: Int = 3, private val fifo: Boolean = false) {
    private val free = ArrayBlockingQueue<RawPreviewFrame>(poolSize)
    private val ready = if (fifo) ArrayBlockingQueue<RawPreviewFrame>(poolSize) else null
    /** Frames whose samples stay in the ZSL ring ([offerShared]): levels only, no buffer. */
    private val sharedFree = ArrayBlockingQueue<RawPreviewFrame>(poolSize).apply {
        repeat(poolSize) { offer(RawPreviewFrame(EMPTY).apply { shared = true }) }
    }

    /** The ZSL ring, when it streams too: frames pushed there are uploaded from it ([offerShared]). */
    val ring = RawRingShare()

    /** What a RAW take's recorder and the viewfinder that shows these frames share on the GPU. */
    val share = ViewfinderShare()
    private val latest = AtomicReference<RawPreviewFrame?>(null)
    private var capacity = 0

    /** Called after each new frame (the renderer asks for a draw). */
    @Volatile
    var onFrame: (() -> Unit)? = null

    /**
     * Asked once per incoming frame, before it is copied: false = it wouldn't be drawn (a hot phone's viewfinder runs at
     * fewer frames than the camera), so it is passed over. Camera thread.
     */
    @Volatile
    var admit: (() -> Boolean)? = null

    /** While true, incoming frames are ignored without copying and any waiting frame is recycled. */
    @Volatile
    var paused: Boolean = false
        set(value) {
            field = value
            if (value) {
                share.wanted = false // until it draws again
                clear()
            }
        }

    @Volatile
    var copied = 0L
        private set
    @Volatile
    var dropped = 0L
        private set

    /** Monotonic session generation stamped onto every offered frame; bumped by [clear]. */
    @Volatile
    var generation = 0
        private set

    /** Number of frames currently queued (FIFO mode) or 0/1 (latest-frame mode). */
    val queuedCount: Int
        get() = ready?.size ?: if (latest.get() != null) 1 else 0

    /** The sensor timestamp of the frame [take] would give (latest-frame mode), 0 = none waits. */
    internal val waitingNs: Long get() = latest.get()?.timestampNs ?: 0L

    /**
     * Copies one frame. [plane] is the Image's plane 0 (16-bit samples, pixel stride 2); the rest as [RawPreviewFrame].
     * [colorRowMajor]: white-balanced camera RGB → linear sRGB (LibRaw's rgb_cam), row-major. Camera thread.
     * [show]: see [RawPreviewFrame.show]. Returns true if queued, false if paused, passed over ([admit]) or dropped because
     * the pool was full.
     */
    @Synchronized
    fun offer(
        plane: ByteBuffer,
        width: Int,
        height: Int,
        rowStride: Int,
        cfa: Int,
        black: FloatArray,
        white: Float,
        neutral: FloatArray,
        colorRowMajor: DoubleArray,
        extraBlack: Float,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
        timestampNs: Long,
        postRawBoost: Int = 100,
        show: Boolean = false,
    ): Boolean {
        if (paused || admit?.invoke() == false) return false
        val bytes = rowStride * height
        if (bytes != capacity) {
            // A new size (another lens): a new pool. Frames still out are dropped when they come back.
            free.clear()
            ready?.clear()
            capacity = bytes
            repeat(poolSize) { free.offer(RawPreviewFrame(sensorBuffer(bytes))) }
        }
        val frame = freeFrame() ?: run { dropped++; return false }
        val src = plane.duplicate()
        src.rewind()
        frame.show = show // before it is queued: its upload may be over before this thread runs again
        val dst = frame.data
        dst.clear()
        // The last row may be short of rowStride in the Image's buffer.
        if (src.remaining() > dst.remaining()) src.limit(src.position() + dst.remaining())
        dst.put(src)
        dst.rewind()
        frame.rowStride = rowStride
        describe(frame, width, height, cfa, black, white, neutral, colorRowMajor, extraBlack, shading, shadingCols, shadingRows, timestampNs)
        frame.postRawBoost = postRawBoost
        copied++
        lastFilled = frame
        val q = ready
        if (q != null) {
            if (!q.offer(frame)) {
                recycle(frame)
                dropped++
                return false
            }
        } else {
            latest.getAndSet(frame)?.let(::recycle)
        }
        onFrame?.invoke()
        return true
    }

    /**
     * As [offer] for a frame the camera thread has just pushed into the ZSL ring ([ring]): no copy, the renderer pins
     * and uploads the ring's frame tagged [timestampNs]. Camera thread.
     */
    @Synchronized
    fun offerShared(
        width: Int,
        height: Int,
        cfa: Int,
        black: FloatArray,
        white: Float,
        neutral: FloatArray,
        colorRowMajor: DoubleArray,
        extraBlack: Float,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
        timestampNs: Long,
    ) {
        if (paused || admit?.invoke() == false) return
        val frame = sharedFree.poll() ?: run { dropped++; return }
        frame.rowStride = width * 2
        describe(frame, width, height, cfa, black, white, neutral, colorRowMajor, extraBlack, shading, shadingCols, shadingRows, timestampNs)
        shared++
        latest.getAndSet(frame)?.let(::recycle)
        onFrame?.invoke()
    }

    /** The frame [offer] filled last: what [offerLent] shows of this pool. Camera thread. */
    private var lastFilled: RawPreviewFrame? = null

    /**
     * As [offer] for the frame the camera thread has just put into a recorder's queue ([lender], its last [offer]
     * returned true): no copy of its own, the renderer uploads the queue's. It holds nothing back from the recorder: the
     * frame goes through the queue as ever, and once it has been filled again the viewfinder passes it over. Camera thread.
     */
    fun offerLent(lender: RawPreviewFrames) {
        val from = lender.lastFilled ?: return
        synchronized(this) {
            if (paused || admit?.invoke() == false) return
            val frame = sharedFree.poll() ?: run { dropped++; return }
            frame.lender = lender
            frame.lent = from
            showDescribedAs(frame, from)
        }
    }

    /** The frame [offer] filled last is shown in the viewfinder once the recorder has uploaded it. Camera thread. */
    internal val showsLast: Boolean get() = lastFilled?.show == true

    /**
     * As [offerLent] for a frame the recorder has just uploaded ([uploaded], in the viewfinder's share group): the
     * viewfinder draws from its texture. False when it isn't shown (paused, passed over). The recorder's upload thread.
     */
    @Synchronized
    internal fun offerUploaded(uploaded: RawUploads.Uploaded): Boolean {
        if (paused || admit?.invoke() == false) return false
        val frame = sharedFree.poll() ?: run { dropped++; return false }
        frame.uploaded = uploaded
        uploaded.hold()
        showDescribedAs(frame, uploaded.frame)
        return true
    }

    /** Forgets a waiting frame that is only a recorder's upload: the recorder ends, and its textures with it. */
    @Synchronized
    internal fun dropUploaded() {
        val frame = latest.get() ?: return
        if (frame.uploaded != null && latest.compareAndSet(frame, null)) recycle(frame)
    }

    /** Shows [frame], whose samples are elsewhere, with [from]'s levels. */
    private fun showDescribedAs(frame: RawPreviewFrame, from: RawPreviewFrame) {
        frame.width = from.width
        frame.height = from.height
        frame.rowStride = from.rowStride
        frame.cfa = from.cfa
        from.black.copyInto(frame.black)
        frame.white = from.white
        from.wb.copyInto(frame.wb)
        from.color.copyInto(frame.color)
        frame.extraBlack = from.extraBlack
        frame.shading = from.shading
        frame.shadingCols = from.shadingCols
        frame.shadingRows = from.shadingRows
        frame.timestampNs = from.timestampNs
        frame.postRawBoost = from.postRawBoost
        frame.generation = generation
        shared++
        latest.getAndSet(frame)?.let(::recycle)
        onFrame?.invoke()
    }

    /** The frame of this pool that [shown] was lent from, held until [unpin]; null once it holds another picture. */
    @Synchronized
    internal fun pin(shown: RawPreviewFrame): RawPreviewFrame? {
        val frame = shown.lent?.takeIf { it.timestampNs == shown.timestampNs } ?: return null
        frame.pins++
        return frame
    }

    @Synchronized
    internal fun unpin(frame: RawPreviewFrame) {
        frame.pins--
        (this as Object).notifyAll()
    }

    /**
     * A free frame nobody reads. The one lent out is passed over; if it is the only one, its upload (~10 ms) is waited
     * for rather than losing a frame of the recording.
     */
    private fun freeFrame(): RawPreviewFrame? {
        val until = System.nanoTime() + PIN_WAIT_MS * 1_000_000L
        while (true) {
            repeat(free.size) {
                val frame = free.poll() ?: return null
                if (frame.pins == 0) return frame
                free.offer(frame)
            }
            if (free.isEmpty()) return null
            val left = (until - System.nanoTime()) / 1_000_000L
            if (left <= 0L) return null
            (this as Object).wait(left)
        }
    }

    @Volatile
    var shared = 0L
        private set

    private fun describe(
        frame: RawPreviewFrame,
        width: Int,
        height: Int,
        cfa: Int,
        black: FloatArray,
        white: Float,
        neutral: FloatArray,
        colorRowMajor: DoubleArray,
        extraBlack: Float,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
        timestampNs: Long,
    ) {
        frame.width = width
        frame.height = height
        frame.cfa = cfa
        black.copyInto(frame.black, endIndex = 4)
        frame.white = white
        val mul = FloatArray(3) { 1f / neutral[it] }
        val maxMul = mul.max()
        for (c in 0 until 3) frame.wb[c] = mul[c] / maxMul
        // sRGB → Rec.2020 × camera → sRGB, column-major.
        val s = SRGB_TO_REC2020_ROW_MAJOR
        for (row in 0 until 3) for (col in 0 until 3) {
            var sum = 0.0
            for (k in 0 until 3) sum += s[row * 3 + k] * colorRowMajor[k * 3 + col]
            frame.color[col * 3 + row] = sum.toFloat()
        }
        frame.extraBlack = extraBlack
        frame.shading = shading ?: FloatArray(0)
        frame.shadingCols = if (shading != null) shadingCols else 0
        frame.shadingRows = if (shading != null) shadingRows else 0
        frame.timestampNs = timestampNs
        frame.generation = generation
    }

    /** The newest frame not yet taken (or oldest in FIFO mode), or null. GL thread; give it back with [recycle]. */
    fun take(): RawPreviewFrame? = ready?.poll() ?: latest.getAndSet(null)

    /** Blocks up to [timeoutMs] for the next FIFO frame (or returns [take] in latest-frame mode). */
    fun poll(timeoutMs: Long): RawPreviewFrame? =
        ready?.poll(timeoutMs, java.util.concurrent.TimeUnit.MILLISECONDS) ?: latest.getAndSet(null)

    /** Returns a frame to the pool (dropped if the pool has moved on to another size). */
    @Synchronized
    fun recycle(frame: RawPreviewFrame) {
        if (frame.shared) {
            // Not kept: a lent frame would hold on to the recorder's memory after the take.
            frame.lender = null
            frame.lent = null
            frame.uploaded?.letGo()
            frame.uploaded = null
            sharedFree.offer(frame)
        } else if (frame.data.capacity() == capacity) free.offer(frame)
    }

    /** Forgets any waiting frames and bumps [generation], e.g. when the lens changes. */
    @Synchronized
    fun clear(newGeneration: Int = generation + 1) {
        generation = newGeneration
        latest.getAndSet(null)?.let(::recycle)
        ready?.let { q ->
            while (true) {
                val f = q.poll() ?: break
                recycle(f)
            }
        }
    }

    private companion object {
        /** An upload takes ~10 ms, up to twice that on a hot phone; a frame lasts 33. */
        const val PIN_WAIT_MS = 20L

        val EMPTY: ByteBuffer = ByteBuffer.allocateDirect(0)

        /**
         * A sensor-size buffer outside the Java heap: `allocateDirect` counts against it on ART, and a RAW take's queue
         * (4 × 25 MB on the Pixel 9 Pro) next to the viewfinder's pool (3 × 25 MB) ran Camera's 256 MB heap out of
         * memory and ended the take. Shared memory is mapped into the process instead; the mapping is unmapped when the
         * buffer is collected. `allocateDirect` only if the system refuses it.
         */
        internal fun sensorBuffer(bytes: Int): ByteBuffer {
            val mapped = runCatching {
                SharedMemory.create("rawboy-raw", bytes).use { it.mapReadWrite() }
            }.getOrNull()
            return (mapped ?: ByteBuffer.allocateDirect(bytes)).order(ByteOrder.nativeOrder())
        }

        /** Linear sRGB → Rec.2020 primaries, row-major (the viewfinder's SRGB_TO_REC2020, transposed). */
        val SRGB_TO_REC2020_ROW_MAJOR = doubleArrayOf(
            0.6274040, 0.3292820, 0.0433136,
            0.0690970, 0.9195400, 0.0113612,
            0.0163916, 0.0880132, 0.8955950,
        )
    }
}

/**
 * Pass 1 from a raw frame: the sensor data as an R16UI texture, binned 2×2 and decoded as [RawPreviewFrame] describes,
 * rotated upright (and mirrored, zoomed) exactly as [ViewfinderRenderer]'s preview pass does, into its linear target.
 */
internal class RawLinearizeProgram {
    private val id = GlUtil.createProgram(VERTEX, FRAGMENT)
    private val uRaw = GLES30.glGetUniformLocation(id, "uRaw")
    private val uShading = GLES30.glGetUniformLocation(id, "uShadingMap")
    private val uHasShading = GLES30.glGetUniformLocation(id, "uHasShading")
    private val uRotation = GLES30.glGetUniformLocation(id, "uRotation")
    private val uMirror = GLES30.glGetUniformLocation(id, "uMirror")
    private val uZoom = GLES30.glGetUniformLocation(id, "uZoom")
    private val uCrop = GLES30.glGetUniformLocation(id, "uCrop")
    private val uBlocks = GLES30.glGetUniformLocation(id, "uBlocks")
    private val uColourAt = GLES30.glGetUniformLocation(id, "uColourAt")
    private val uBlack = GLES30.glGetUniformLocation(id, "uBlack")
    private val uRange = GLES30.glGetUniformLocation(id, "uRange")
    private val uExtraBlack = GLES30.glGetUniformLocation(id, "uExtraBlack")
    private val uWb = GLES30.glGetUniformLocation(id, "uWb")
    private val uColor = GLES30.glGetUniformLocation(id, "uColor")
    private val uScale = GLES30.glGetUniformLocation(id, "uScale")

    private val own = RawTexture()
    /** The samples drawn: [own]'s, or the uploaded frame's in [use]. */
    private var rawTexture = 0
    private var shadingTexture = 0
    private var shadingCols = 0
    private var shadingRows = 0
    private var shadingUploaded: FloatArray? = null
    private val levels = FloatArray(4)

    /**
     * Uploads [frame]'s sensor data ([data], [rowStride] bytes a row: the frame's own, or the ZSL ring's pinned frame)
     * and shading map. GL thread.
     */
    fun upload(frame: RawPreviewFrame, data: ByteBuffer = frame.data, rowStride: Int = frame.rowStride) {
        own.upload(frame.width, frame.height, data, rowStride)
        rawTexture = own.id
        uploadShading(frame)
    }

    /** Draws from [uploaded]'s texture ([RawUploads]) instead of one filled by [upload]. GL thread. */
    fun use(uploaded: RawUploads.Uploaded) = use(uploaded.upload.id, uploaded.frame)

    /** As the other, for a viewfinder with a description of its own of that frame. */
    fun use(texture: Int, frame: RawPreviewFrame) {
        rawTexture = texture
        uploadShading(frame)
    }

    private fun uploadShading(frame: RawPreviewFrame) {
        if (frame.shadingCols > 0 && !frame.shading.contentEquals(shadingUploaded)) {
            if (shadingTexture == 0 || shadingCols != frame.shadingCols || shadingRows != frame.shadingRows) {
                if (shadingTexture != 0) GLES30.glDeleteTextures(1, intArrayOf(shadingTexture), 0)
                val ids = IntArray(1)
                GLES30.glGenTextures(1, ids, 0)
                shadingTexture = ids[0]
                GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, shadingTexture)
                GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_RGBA16F, frame.shadingCols, frame.shadingRows)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
                GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
                shadingCols = frame.shadingCols
                shadingRows = frame.shadingRows
            }
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, shadingTexture)
            GLES30.glTexSubImage2D(
                GLES30.GL_TEXTURE_2D, 0, 0, 0, shadingCols, shadingRows, GLES30.GL_RGBA, GLES30.GL_FLOAT,
                FloatBuffer.wrap(frame.shading),
            )
            shadingUploaded = frame.shading.copyOf()
        }
    }

    /** True once a frame has been uploaded. */
    val ready get() = rawTexture != 0

    /** Deletes the programs and textures of its own (a recorder's context shares them with the viewfinder's, which lives on). */
    fun release() {
        GLES30.glDeleteProgram(id)
        if (fullResProgram != 0) GLES30.glDeleteProgram(fullResProgram)
        fullResProgram = 0
        if (shadingTexture != 0) GLES30.glDeleteTextures(1, intArrayOf(shadingTexture), 0)
        shadingTexture = 0
        own.release()
        rawTexture = 0
    }

    /**
     * Draws the last uploaded frame (its levels in [frame]) into the bound target. [cropX]/[cropY]: share of the
     * sensor's width/height shown (the preview's aspect, as the ISP's preview would show it); [scale]: gain to the
     * shot's raw units.
     */
    fun draw(
        quad: FullscreenQuad, frame: RawPreviewFrame, rotation: Int, mirror: Boolean, zoom: Float,
        cropX: Float, cropY: Float, scale: Float,
    ) {
        // When zoomed past 1.15×, demosaic the full sensor crop with 5×5 Malvar-He-Cutler instead of upscaling 2×2
        // binned blocks, preserving full sensor sharpness up to 2× (and cleaner interpolation beyond).
        if (zoom > FULL_RES_ZOOM_THRESHOLD) {
            drawFullRes(quad, frame, rotation, scale, mirror = mirror, zoom = zoom, cropX = cropX, cropY = cropY)
            return
        }
        GLES30.glUseProgram(id)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, rawTexture)
        GLES30.glUniform1i(uRaw, 0)
        val shaded = shadingTexture != 0 && frame.shadingCols > 0
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, if (shaded) shadingTexture else 0)
        GLES30.glUniform1i(uShading, 1)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glUniform1f(uHasShading, if (shaded) 1f else 0f)
        GLES30.glUniform1i(uRotation, ((rotation / 90) % 4 + 4) % 4)
        GLES30.glUniform1f(uMirror, if (mirror) 1f else 0f)
        GLES30.glUniform1f(uZoom, zoom)
        GLES30.glUniform2f(uCrop, cropX, cropY)
        GLES30.glUniform2i(uBlocks, frame.width / 2, frame.height / 2)
        val colours = colourOf(frame.cfa)
        GLES30.glUniform4i(uColourAt, colours[0], colours[1], colours[2], colours[3])
        GLES30.glUniform4fv(uBlack, 1, frame.black, 0)
        for (i in 0 until 4) levels[i] = 1f / (frame.white - frame.black[i]).coerceAtLeast(1f)
        GLES30.glUniform4fv(uRange, 1, levels, 0)
        GLES30.glUniform1f(uExtraBlack, frame.extraBlack)
        GLES30.glUniform3fv(uWb, 1, frame.wb, 0)
        GLES30.glUniformMatrix3fv(uColor, 1, false, frame.color, 0)
        GLES30.glUniform1f(uScale, scale)
        quad.draw()
    }

    private var fullResProgram = 0
    private var frRaw = -1
    private var frShading = -1
    private var frHasShading = -1
    private var frRotation = -1
    private var frMirror = -1
    private var frZoom = -1
    private var frCrop = -1
    private var frRawSize = -1
    private var frColourAt = -1
    private var frBlack = -1
    private var frRange = -1
    private var frExtraBlack = -1
    private var frWb = -1
    private var frColor = -1
    private var frScale = -1

    /**
     * Draws the last uploaded frame at full sensor resolution using a 5×5 Malvar-He-Cutler gradient-corrected
     * Bayer demosaic (instead of 2×2 binning) for true 4K export sharpness and crisp zoomed viewfinder preview.
     */
    fun drawFullRes(
        quad: FullscreenQuad,
        frame: RawPreviewFrame,
        rotation: Int,
        scale: Float = 1f,
        mirror: Boolean = false,
        zoom: Float = 1f,
        cropX: Float = 1f,
        cropY: Float = 1f,
    ) {
        if (fullResProgram == 0) {
            fullResProgram = GlUtil.createProgram(VERTEX, FULL_RES_FRAGMENT)
            frRaw = GLES30.glGetUniformLocation(fullResProgram, "uRaw")
            frShading = GLES30.glGetUniformLocation(fullResProgram, "uShadingMap")
            frHasShading = GLES30.glGetUniformLocation(fullResProgram, "uHasShading")
            frRotation = GLES30.glGetUniformLocation(fullResProgram, "uRotation")
            frMirror = GLES30.glGetUniformLocation(fullResProgram, "uMirror")
            frZoom = GLES30.glGetUniformLocation(fullResProgram, "uZoom")
            frCrop = GLES30.glGetUniformLocation(fullResProgram, "uCrop")
            frRawSize = GLES30.glGetUniformLocation(fullResProgram, "uRawSize")
            frColourAt = GLES30.glGetUniformLocation(fullResProgram, "uColourAt")
            frBlack = GLES30.glGetUniformLocation(fullResProgram, "uBlack")
            frRange = GLES30.glGetUniformLocation(fullResProgram, "uRange")
            frExtraBlack = GLES30.glGetUniformLocation(fullResProgram, "uExtraBlack")
            frWb = GLES30.glGetUniformLocation(fullResProgram, "uWb")
            frColor = GLES30.glGetUniformLocation(fullResProgram, "uColor")
            frScale = GLES30.glGetUniformLocation(fullResProgram, "uScale")
        }
        GLES30.glUseProgram(fullResProgram)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, rawTexture)
        GLES30.glUniform1i(frRaw, 0)
        val shaded = shadingTexture != 0 && frame.shadingCols > 0
        GLES30.glActiveTexture(GLES30.GL_TEXTURE1)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, if (shaded) shadingTexture else 0)
        GLES30.glUniform1i(frShading, 1)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
        GLES30.glUniform1f(frHasShading, if (shaded) 1f else 0f)
        GLES30.glUniform1i(frRotation, ((rotation / 90) % 4 + 4) % 4)
        GLES30.glUniform1f(frMirror, if (mirror) 1f else 0f)
        GLES30.glUniform1f(frZoom, zoom)
        GLES30.glUniform2f(frCrop, cropX, cropY)
        GLES30.glUniform2i(frRawSize, frame.width, frame.height)
        val colours = colourOf(frame.cfa)
        GLES30.glUniform4i(frColourAt, colours[0], colours[1], colours[2], colours[3])
        GLES30.glUniform4fv(frBlack, 1, frame.black, 0)
        for (i in 0 until 4) levels[i] = 1f / (frame.white - frame.black[i]).coerceAtLeast(1f)
        GLES30.glUniform4fv(frRange, 1, levels, 0)
        GLES30.glUniform1f(frExtraBlack, frame.extraBlack)
        GLES30.glUniform3fv(frWb, 1, frame.wb, 0)
        GLES30.glUniformMatrix3fv(frColor, 1, false, frame.color, 0)
        GLES30.glUniform1f(frScale, scale)
        quad.draw()
    }

    companion object {
        /** Digital zoom above which [draw] switches from 2×2 binning to full-sensor 5×5 Malvar-He-Cutler demosaic. */
        private const val FULL_RES_ZOOM_THRESHOLD = 1.15f

        /** Colour (0 R, 1 G, 2 B) at each 2×2 position, row-major, as `RawMeter`. */
        fun colourOf(cfa: Int): IntArray = when (cfa) {
            1 -> intArrayOf(1, 0, 2, 1) // GRBG
            2 -> intArrayOf(1, 2, 0, 1) // GBRG
            3 -> intArrayOf(2, 1, 1, 0) // BGGR
            else -> intArrayOf(0, 1, 1, 2) // RGGB
        }

        private const val VERTEX = """#version 300 es
layout(location = 0) in vec2 aPos;
out vec2 vUp; // upright image coordinates, y = 0 at the top
void main() {
    vUp = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
"""

        /**
         * GLSL port of the decoders' `blendClipped` (`cpp/color_math.h`, keep in step): blown highlights blend to
         * neutral only within 10% of a channel's clip and only where every channel has substantial light. The old
         * stand-in blended any pixel with one channel near clip to its brightest channel, so a red sunrise or a red
         * light (red at clip, green and blue far below) came out a flat white-pink band.
         */
        private const val BLEND_CLIPPED = """
// c: white-balanced camera RGB; clip: each channel's value at the sensor's clip (after shading and white balance).
vec3 blendClipped(vec3 c, vec3 clip) {
    clip = max(clip, vec3(1e-6));
    float rMax = max(max(c.r / clip.r, c.g / clip.g), c.b / clip.b);
    float lowest = min(min(clip.r, clip.g), clip.b);
    float rMin = min(min(c.r, c.g), c.b) / lowest;
    float u = clamp((rMax - 0.9) / 0.1, 0.0, 1.0) * clamp((rMin - 0.5) / 0.3, 0.0, 1.0);
    float t = u * u * (3.0 - 2.0 * u);
    if (!(t > 0.0)) return c;
    vec3 k = min(c, vec3(lowest));
    // Lightness and two opponent axes (dcraw's trans matrix for three colours): keep the lightness and hue, take
    // the chroma of the copy clipped at the lowest clip.
    float a0 = 1.7320508 * (c.r - c.g), b0 = 2.0 * c.b - c.r - c.g;
    float a1 = 1.7320508 * (k.r - k.g), b1 = 2.0 * k.b - k.r - k.g;
    float s0 = a0 * a0 + b0 * b0;
    float ratio = s0 > 0.0 ? sqrt((a1 * a1 + b1 * b1) / s0) : 1.0;
    float l = (c.r + c.g + c.b) / 3.0, a = a0 * ratio / 3.0, bb = b0 * ratio / 3.0;
    vec3 blended = vec3(l + 0.8660254 * a - 0.5 * bb, l - 0.8660254 * a - 0.5 * bb, l + bb);
    return mix(c, blended, t);
}
"""

        private const val FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;
uniform usampler2D uRaw;
uniform sampler2D uShadingMap; // (R, G, B, 1) gains over the whole sensor
uniform float uHasShading;
uniform int uRotation;   // clockwise quarter turns from sensor to upright
uniform float uMirror;   // 1: show a mirror image
uniform float uZoom;     // digital zoom: the centre 1/uZoom of the frame
uniform vec2 uCrop;      // share of the sensor's width / height shown (centred)
uniform ivec2 uBlocks;   // 2x2 CFA blocks across / down
uniform ivec4 uColourAt; // colour (0 R, 1 G, 2 B) at each 2x2 position, row-major
uniform vec4 uBlack;     // per 2x2 position, DN
uniform vec4 uRange;     // 1 / (white - black) per position
uniform float uExtraBlack;
uniform vec3 uWb;        // white balance multipliers, largest 1
uniform mat3 uColor;     // white-balanced camera RGB -> Rec.2020
uniform float uScale;
in vec2 vUp;
out vec4 fragColor;
""" + BLEND_CLIPPED + """
void main() {
    vec2 zoomed = 0.5 + (vUp - 0.5) / uZoom;
    float u = mix(zoomed.x, 1.0 - zoomed.x, uMirror);
    float v = zoomed.y;
    // Sensor position (y = 0 at the sensor's top row) that lands at (u, v) after rotating clockwise.
    vec2 b;
    if (uRotation == 1) b = vec2(v, 1.0 - u);
    else if (uRotation == 2) b = vec2(1.0 - u, 1.0 - v);
    else if (uRotation == 3) b = vec2(1.0 - v, u);
    else b = vec2(u, v);
    b = 0.5 + (b - 0.5) * uCrop;
    ivec2 block = clamp(ivec2(b * vec2(uBlocks)), ivec2(0), uBlocks - 1);
    ivec2 p = block * 2;
    vec4 raw = vec4(
        float(texelFetch(uRaw, p, 0).r),
        float(texelFetch(uRaw, p + ivec2(1, 0), 0).r),
        float(texelFetch(uRaw, p + ivec2(0, 1), 0).r),
        float(texelFetch(uRaw, p + ivec2(1, 1), 0).r));
    vec4 n = (raw - uBlack) * uRange - uExtraBlack;
    vec3 cam = vec3(0.0);
    vec3 count = vec3(0.0);
    for (int i = 0; i < 4; i++) {
        int c = uColourAt[i];
        cam[c] += n[i];
        count[c] += 1.0;
    }
    cam /= max(count, vec3(1.0));
    // Each channel clips at 1 here; shading and white balance move the clip with the channel.
    vec3 gain = uWb;
    if (uHasShading > 0.5) {
        vec2 grid = vec2(textureSize(uShadingMap, 0));
        vec2 st = (b * (grid - 1.0) + 0.5) / grid;
        gain *= texture(uShadingMap, st).rgb;
    }
    cam = blendClipped(max(cam, vec3(0.0)) * gain, gain);
    fragColor = vec4(uColor * max(cam, vec3(0.0)) * uScale, 1.0);
}
"""

        /** Full-resolution 5x5 Malvar-He-Cutler gradient-corrected linear Bayer demosaic. */
        private const val FULL_RES_FRAGMENT = """#version 300 es
precision highp float;
precision highp int;
precision highp usampler2D;
uniform usampler2D uRaw;
uniform sampler2D uShadingMap;
uniform float uHasShading;
uniform int uRotation;
uniform float uMirror;
uniform float uZoom;
uniform vec2 uCrop;
uniform ivec2 uRawSize;
uniform ivec4 uColourAt;
uniform vec4 uBlack;
uniform vec4 uRange;
uniform float uExtraBlack;
uniform vec3 uWb;
uniform mat3 uColor;
uniform float uScale;
in vec2 vUp;
out vec4 fragColor;
""" + BLEND_CLIPPED + """
float sampleNorm(ivec2 pos) {
    ivec2 p = clamp(pos, ivec2(0), uRawSize - 1);
    int q = (p.y & 1) * 2 + (p.x & 1);
    return (float(texelFetch(uRaw, p, 0).r) - uBlack[q]) * uRange[q] - uExtraBlack;
}

void main() {
    vec2 zoomed = 0.5 + (vUp - 0.5) / uZoom;
    float u = mix(zoomed.x, 1.0 - zoomed.x, uMirror);
    float v = zoomed.y;
    vec2 b;
    if (uRotation == 1) b = vec2(v, 1.0 - u);
    else if (uRotation == 2) b = vec2(1.0 - u, 1.0 - v);
    else if (uRotation == 3) b = vec2(1.0 - v, u);
    else b = vec2(u, v);
    b = 0.5 + (b - 0.5) * uCrop;

    ivec2 p = clamp(ivec2(b * vec2(uRawSize)), ivec2(0), uRawSize - 1);
    int q = (p.y & 1) * 2 + (p.x & 1);
    int c = uColourAt[q];

    float C  = sampleNorm(p);
    float N  = sampleNorm(p + ivec2(0, -1));
    float S  = sampleNorm(p + ivec2(0,  1));
    float W  = sampleNorm(p + ivec2(-1, 0));
    float E  = sampleNorm(p + ivec2( 1, 0));
    float NW = sampleNorm(p + ivec2(-1, -1));
    float NE = sampleNorm(p + ivec2( 1, -1));
    float SW = sampleNorm(p + ivec2(-1,  1));
    float SE = sampleNorm(p + ivec2( 1,  1));
    float N2 = sampleNorm(p + ivec2(0, -2));
    float S2 = sampleNorm(p + ivec2(0,  2));
    float W2 = sampleNorm(p + ivec2(-2, 0));
    float E2 = sampleNorm(p + ivec2( 2, 0));

    vec3 cam;
    if (c == 0 || c == 2) {
        float g   = (4.0 * C + 2.0 * (N + S + E + W) - (N2 + S2 + E2 + W2)) * 0.125;
        float opp = (6.0 * C + 2.0 * (NW + NE + SW + SE) - 1.5 * (N2 + S2 + E2 + W2)) * 0.125;
        cam = (c == 0) ? vec3(C, g, opp) : vec3(opp, g, C);
    } else {
        int hCol = uColourAt[(p.y & 1) * 2 + ((p.x + 1) & 1)];
        float horiz = (5.0 * C + 4.0 * (E + W) - (NW + NE + SW + SE + E2 + W2) + 0.5 * (N2 + S2)) * 0.125;
        float vert  = (5.0 * C + 4.0 * (N + S) - (NW + NE + SW + SE + N2 + S2) + 0.5 * (E2 + W2)) * 0.125;
        cam = (hCol == 0) ? vec3(horiz, C, vert) : vec3(vert, C, horiz);
    }

    vec3 gain = uWb;
    if (uHasShading > 0.5) {
        vec2 grid = vec2(textureSize(uShadingMap, 0));
        vec2 st = (b * (grid - 1.0) + 0.5) / grid;
        gain *= texture(uShadingMap, st).rgb;
    }
    cam = blendClipped(max(cam, vec3(0.0)) * gain, gain);
    fragColor = vec4(uColor * max(cam, vec3(0.0)) * uScale, 1.0);
}
"""
    }
}
