package app.rawboy.rawvideo

import app.rawboy.rawvideo.RecorderRules.EncoderChoice
import app.rawboy.rawvideo.RecorderRules.MIME_AV1
import app.rawboy.rawvideo.RecorderRules.MIME_AVC
import app.rawboy.rawvideo.RecorderRules.MIME_HEVC
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RecorderRulesTest {
    private val period30 = 33_333_333L

    @Test
    fun warmUpEndsAfterSixSmoothFramesAndAtLeastEight() {
        val w = RecorderRules.WarmUp(period30)
        var ts = 1_000_000_000L
        var now = 0L
        var doneAt = -1
        for (i in 0 until 20) {
            if (w.frame(ts, droppedSoFar = 0, queued = 0, nowNs = now)) {
                doneAt = i
                break
            }
            ts += period30
            now += period30
        }
        // Frame 0 has no previous frame, so frames 1..7 are the smooth run; frame 7 is the eighth.
        assertEquals(7, doneAt)
        assertTrue(w.done)
        assertFalse(w.timedOut)
        assertFalse(w.frame(ts, 0, 0, now)) // answers once
    }

    @Test
    fun dropsAndBacklogRestartTheSmoothRun() {
        val w = RecorderRules.WarmUp(period30)
        var ts = 0L
        var drops = 0
        val answers = (0 until 30).map { i ->
            ts += period30
            if (i == 5) drops++ // a frame was dropped before frame 5
            val queued = if (i == 9) 2 else 0 // a backlog at frame 9
            w.frame(ts, drops, queued, i * period30)
        }
        // Smooth again from frame 10: six frames later (10..15) it's done.
        assertEquals(15, answers.indexOf(true))
    }

    @Test
    fun lateFramesRestartTheRun() {
        val w = RecorderRules.WarmUp(period30)
        var ts = 0L
        val answers = (0 until 30).map { i ->
            ts += if (i == 6) period30 * 2 else period30 // a 2-frame gap before frame 6
            w.frame(ts, 0, 0, i * period30)
        }
        assertEquals(12, answers.indexOf(true))
    }

    @Test
    fun warmUpGivesUpAfterThreeQuartersOfASecond() {
        val w = RecorderRules.WarmUp(period30)
        assertFalse(w.frame(0L, 0, 3, 0L))
        assertFalse(w.frame(period30, 0, 3, 500_000_000L))
        assertTrue(w.frame(2 * period30, 0, 3, 750_000_001L))
        assertTrue(w.timedOut)
    }

    @Test
    fun encoderOrderPrefersTenBitThenEightThenH264() {
        val all = setOf(MIME_HEVC, MIME_AVC)
        assertEquals(
            listOf(EncoderChoice(MIME_HEVC, true), EncoderChoice(MIME_HEVC, false), EncoderChoice(MIME_AVC, false)),
            RecorderRules.encoderOrder(MIME_HEVC, wantTenBit = true, hasTenBit = true, available = all, avcFallback = true),
        )
        assertEquals(
            listOf(EncoderChoice(MIME_HEVC, false), EncoderChoice(MIME_AVC, false)),
            RecorderRules.encoderOrder(MIME_HEVC, wantTenBit = true, hasTenBit = false, available = all, avcFallback = true),
        )
        assertEquals(
            listOf(EncoderChoice(MIME_AVC, false)),
            RecorderRules.encoderOrder(MIME_HEVC, wantTenBit = true, hasTenBit = true, available = setOf(MIME_AVC), avcFallback = true),
        )
        // RawBoy Video's AV1 takes: no H.264.
        assertEquals(
            listOf(EncoderChoice(MIME_AV1, true), EncoderChoice(MIME_AV1, false)),
            RecorderRules.encoderOrder(MIME_AV1, wantTenBit = true, hasTenBit = true, available = setOf(MIME_AV1, MIME_AVC), avcFallback = false),
        )
        assertEquals(emptyList<EncoderChoice>(), RecorderRules.encoderOrder(MIME_AV1, true, true, emptySet(), avcFallback = false))
    }

    @Test
    fun soundBeforeTheFileStartIsCut() {
        assertEquals(0L, RecorderRules.audioSkipFrames(0L, 48_000))
        assertEquals(0L, RecorderRules.audioSkipFrames(5_000_000L, 48_000))
        assertEquals(4_800L, RecorderRules.audioSkipFrames(-100_000_000L, 48_000))
        assertEquals(1L, RecorderRules.audioSkipFrames(-1L, 48_000)) // rounded up: never a sample early
    }

    @Test
    fun audioTimesFollowTheOffsetAndNeverGoBack() {
        // Frame 0 was 250 ms before the file's start: frame 12 000 is at 0.
        assertEquals(0L, RecorderRules.audioPtsUs(-250_000_000L, 12_000L, 48_000, -1L))
        assertEquals(500_000L, RecorderRules.audioPtsUs(-250_000_000L, 36_000L, 48_000, -1L))
        assertEquals(1_001L, RecorderRules.audioPtsUs(0L, 0L, 48_000, 1_000L))
    }

    @Test
    fun videoTimesStartAtZeroAndStepAtLeastOneMillisecond() {
        assertEquals(0L, RecorderRules.videoPtsNs(5_000L, 5_000L, -1L))
        assertEquals(period30, RecorderRules.videoPtsNs(5_000L + period30, 5_000L, 0L))
        // A repeated timestamp still moves on by 1 ms.
        assertEquals(period30 + 1_000_000L, RecorderRules.videoPtsNs(5_000L + period30, 5_000L, period30))
    }
}
