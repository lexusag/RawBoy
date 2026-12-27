package app.rawboy.rawvideo

import kotlin.math.max

/**
 * The live RAW recorder's decisions that need no Android: when the warm-up is over ([WarmUp]), which encoders to try
 * in what order ([encoderOrder]) and how sound is cut to the file's start ([audioSkipFrames], [audioPtsUs]). Tested
 * on the JVM (`RecorderRulesTest`).
 */
object RecorderRules {
    /** Frames in a row that must arrive on time, with no drop and at most one frame waiting, before the file starts. */
    const val WARM_SMOOTH_FRAMES = 6

    /** At least this many warm-up frames, so the encoder has run a little. */
    const val WARM_MIN_FRAMES = 8

    /**
     * The file starts after this long even if the warm-up never settles. Was 2 s: on the Pixel 9 Pro graded takes
     * always ran into it, so a 3 s take saved nothing.
     */
    const val WARM_MAX_NS = 750_000_000L

    /**
     * The warm-up: frames go through the queue, the GPU and the encoder, but their output is thrown away until the
     * pipeline keeps pace (shader compiling, pool allocation, the encoder spinning up used to skip frames in the
     * first second). Feed it each frame in order; [frame] answers true once, for the frame the file should start at.
     */
    class WarmUp(private val framePeriodNs: Long) {
        private var frames = 0
        private var smooth = 0
        private var prevTs = 0L
        private var prevDrops = 0
        private var startNs = Long.MIN_VALUE
        var done = false
            private set

        /** Frames seen so far. */
        val count: Int get() = frames

        /** Whether the warm-up gave up waiting ([WARM_MAX_NS]) rather than settling. */
        var timedOut = false
            private set

        /**
         * One warm-up frame: its sensor timestamp, the dropped-frame count so far, how many frames wait in the queue,
         * and the monotonic time now. True when the next frame should open the file.
         */
        fun frame(sensorTsNs: Long, droppedSoFar: Int, queued: Int, nowNs: Long): Boolean {
            if (done) return false
            if (startNs == Long.MIN_VALUE) startNs = nowNs
            frames++
            val onTime = prevTs != 0L && sensorTsNs - prevTs < framePeriodNs * 3 / 2 && droppedSoFar == prevDrops && queued <= 1
            smooth = if (onTime) smooth + 1 else 0
            prevTs = sensorTsNs
            prevDrops = droppedSoFar
            timedOut = nowNs - startNs > WARM_MAX_NS
            done = (smooth >= WARM_SMOOTH_FRAMES && frames >= WARM_MIN_FRAMES) || timedOut
            return done
        }
    }

    /**
     * The [DetailLadder] level a take starts at for a thermal status ([android.os.PowerManager]): a hot phone (SEVERE) needs
     * several times longer for a frame at full detail, so the warm-up ran out of time before it was keeping up and the
     * file began with drops.
     */
    fun startLevel(thermalStatus: Int, graded: Boolean): Int = when {
        thermalStatus >= THERMAL_SEVERE -> if (graded) 2 else 1
        else -> 0
    }

    /**
     * The [DetailLadder] level at which video from the camera's own (ISP) stream starts to be developed: a look at 4K takes
     * the GPU more than a frame's time, so it starts with 1080p's pixels and gets more once there turns out to be time.
     */
    fun ispStartLevel(width: Int, height: Int): Int =
        if (width.toLong() * height > FULL_HD_PIXELS * 3 / 2) DEVELOP_SCALES.indexOfFirst { it <= 0.5f } else 0

    private const val FULL_HD_PIXELS = 1920L * 1080

    private const val THERMAL_SEVERE = 3

    /**
     * How much of the picture's detail a live take gives up when the GPU falls behind, so that no frame is lost: level 0
     * is full quality, each further one costs less ([DEVELOP_SCALES]; Log takes at 4K demosaic by the 2x2 bin from
     * level 1). It steps down as soon as frames start to wait, long before the queue is full, and back up only after
     * a calm stretch with time to spare; a step up that didn't hold makes the next one wait twice as long.
     */
    class DetailLadder(
        private val framePeriodNs: Long,
        private val queueCapacity: Int,
        private val levels: Int = DEVELOP_SCALES.size,
        start: Int = 0,
        /** The finest level a take may go back to. */
        private val finestReturn: Int = 0,
    ) {
        var level = start.coerceIn(0, levels - 1)
            private set
        private var average = 0.0
        private var frames = 0
        private var warmFrames = 0
        /** Fewest frames that waited since the last change. */
        private var lowest = Int.MAX_VALUE
        private var calmSinceNs = 0L
        private var raisedAtNs = Long.MIN_VALUE / 2
        private var holdNs = FIRST_HOLD_NS

        /**
         * A warm-up frame, whose output is thrown away: the level the take starts at comes from what its frames cost. The
         * first [WARM_SKIP] allocate textures and tell nothing.
         */
        fun warmUp(tookNs: Long): Int {
            if (++warmFrames <= WARM_SKIP) return level
            average = if (frames == 0) tookNs.toDouble() else average + (tookNs - average) / (frames + 1)
            if (++frames >= WARM_FRAMES && average > framePeriodNs * BUSY) stepDown()
            return level
        }

        /** After each frame: how long it took, how many wait now, the monotonic time. Returns the level for the next one. */
        fun frame(tookNs: Long, queued: Int, nowNs: Long): Int {
            average = if (frames == 0) tookNs.toDouble() else average + (tookNs - average) / minOf(frames + 1, AVERAGE_FRAMES)
            frames++
            if (calmSinceNs == 0L) calmSinceNs = nowNs
            // A few waiting frames are ordinary jitter; a queue that a step (or the start) is already emptying needs no other.
            lowest = minOf(lowest, queued)
            val behind = queued >= max(2, queueCapacity / 2) && queued > lowest
            val busy = frames >= AVERAGE_FRAMES && average > framePeriodNs * BUSY
            if (behind || busy) {
                calmSinceNs = nowNs
                // A few frames at each level show what it costs before the next step down.
                if (frames >= SETTLE_FRAMES && level < levels - 1) {
                    if (nowNs - raisedAtNs < FAILED_NS) holdNs = minOf(holdNs * 2, LAST_HOLD_NS)
                    stepDown()
                }
            } else if (average > framePeriodNs * SPARE) {
                calmSinceNs = nowNs
            } else if (level > finestReturn && nowNs - calmSinceNs > holdNs) {
                raisedAtNs = nowNs
                calmSinceNs = nowNs
                change(level - 1)
            }
            return level
        }

        /** To the level that should bring the average under [BUSY], at least one down: the cost follows the pixels drawn. */
        private fun stepDown() {
            if (level >= levels - 1) return
            val pixels = DEVELOP_SCALES[level] * DEVELOP_SCALES[level] * framePeriodNs * BUSY / average
            var to = level + 1
            while (to < levels - 1 && DEVELOP_SCALES[to] * DEVELOP_SCALES[to] > pixels) to++
            change(to)
        }

        private fun change(to: Int) {
            level = to
            frames = 0
            lowest = Int.MAX_VALUE
        }

        private companion object {
            /**
             * Share of the frame period: busier than this is falling behind; under [SPARE] a finer level may fit. Much of a
             * frame's time (upload, encoder) is the same at every level, so a step up costs little: with 0.55 and 10 s a take
             * whose first half second was slow stayed at the smallest size to its end.
             */
            const val BUSY = 0.8
            const val SPARE = 0.7
            const val SETTLE_FRAMES = 6
            const val WARM_SKIP = 3
            const val WARM_FRAMES = 4
            /** The load is judged over about this many frames, so a single slow one costs no detail. */
            const val AVERAGE_FRAMES = 15
            const val FIRST_HOLD_NS = 3_000_000_000L
            const val LAST_HOLD_NS = 160_000_000_000L
            const val FAILED_NS = 10_000_000_000L
        }
    }

    /** Share of the file's width and height the look is developed at, by [DetailLadder] level. */
    val DEVELOP_SCALES = floatArrayOf(1f, 0.8f, 0.65f, 0.5f, 0.4f)

    /** A video encoder to try: its MIME type and whether 10-bit. */
    data class EncoderChoice(val mime: String, val tenBit: Boolean)

    const val MIME_HEVC = "video/hevc"
    const val MIME_AVC = "video/avc"
    const val MIME_AV1 = "video/av01"

    /**
     * The encoders to try, best first, for a [preferred] codec ([MIME_HEVC] or [MIME_AV1]): 10-bit when [wantTenBit]
     * and the phone's encoder offers it ([hasTenBit]), then 8-bit of the same codec, then 8-bit H.264 when [avcFallback]
     * (RawBoy Camera; RawBoy Video's Log takes stay HEVC/AV1). Codecs the phone lacks ([available]) are left out.
     */
    fun encoderOrder(
        preferred: String,
        wantTenBit: Boolean,
        hasTenBit: Boolean,
        available: Set<String>,
        avcFallback: Boolean,
    ): List<EncoderChoice> = buildList {
        if (preferred in available) {
            if (wantTenBit && hasTenBit) add(EncoderChoice(preferred, tenBit = true))
            add(EncoderChoice(preferred, tenBit = false))
        }
        if (avcFallback && preferred != MIME_AVC && MIME_AVC in available) add(EncoderChoice(MIME_AVC, tenBit = false))
    }

    /** Sample frames of a chunk to drop because they come before the file's first frame ([chunkPtsNs] < 0). */
    fun audioSkipFrames(chunkPtsNs: Long, sampleRate: Int): Long =
        if (chunkPtsNs >= 0L) 0L else ((-chunkPtsNs) * sampleRate + 999_999_999L) / 1_000_000_000L

    /**
     * How many of a chunk's [frames] sample frames belong to a take whose picture ends at [endNs]: the chunk begins at
     * [chunkNs], both on one clock. Fewer than all of them = the sound is complete.
     *
     * A microphone hands its sound over late (`CAMCORDER` on the Pixel 9 Pro about 0.25 s), so a stopped recorder reads on
     * until this says so: stopping at once lost the end of every take.
     */
    fun audioKeepFrames(chunkNs: Long, frames: Int, sampleRate: Int, endNs: Long): Int =
        ((endNs - chunkNs).coerceAtLeast(0L) * sampleRate / 1_000_000_000L).coerceAtMost(frames.toLong()).toInt()

    /** The longest a stopped recorder waits for that sound (a microphone may have gone silent for good). */
    const val AUDIO_TAIL_MAX_NS = 1_000_000_000L

    /**
     * Presentation time (µs) of sample frame [frame] when frame 0 sits [fileOffsetNs] from the file's start, kept
     * after [lastPtsUs] so the track never goes back.
     */
    fun audioPtsUs(fileOffsetNs: Long, frame: Long, sampleRate: Int, lastPtsUs: Long): Long =
        max((fileOffsetNs + frame * 1_000_000_000L / sampleRate) / 1000L, lastPtsUs + 1L)

    /**
     * The encoder's presentation time for a frame [sensorTsNs], counted from the warm-up's first frame [zeroTsNs] and
     * at least 1 ms after the last ([lastPtsNs], -1 before the first).
     */
    fun videoPtsNs(sensorTsNs: Long, zeroTsNs: Long, lastPtsNs: Long): Long {
        val rel = max(0L, sensorTsNs - zeroTsNs)
        return if (lastPtsNs < 0L) 0L else max(rel, lastPtsNs + 1_000_000L)
    }
}
