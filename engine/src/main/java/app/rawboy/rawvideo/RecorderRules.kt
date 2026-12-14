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
