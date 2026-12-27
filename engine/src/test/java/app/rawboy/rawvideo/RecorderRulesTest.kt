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
    fun soundIsReadToThePicturesEnd() {
        val end = 10_000_000_000L
        assertEquals(1_024, RecorderRules.audioKeepFrames(end - 250_000_000L, 1_024, 48_000, end))
        assertEquals(480, RecorderRules.audioKeepFrames(end - 10_000_000L, 1_024, 48_000, end)) // the last 10 ms
        assertEquals(0, RecorderRules.audioKeepFrames(end, 1_024, 48_000, end))
        assertEquals(0, RecorderRules.audioKeepFrames(end + 5_000_000L, 1_024, 48_000, end))
        assertEquals(0, RecorderRules.audioKeepFrames(end, 1_024, 48_000, 0L)) // no frame was taken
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

    /** Runs a take whose frames cost [cost] ms at each level, with a frame arriving every period; the levels it used. */
    private class Load(val cost: (level: Int, frame: Int) -> Double) {
        val ladder = RecorderRules.DetailLadder(33_333_333L, 8)
        val levels = ArrayList<Int>()
        var worstQueue = 0
        private var free = 0.0
        private val waiting = ArrayDeque<Double>()

        fun run(frames: Int, backlog: Int = 0): Load {
            var arrived = 0
            for (n in 0 until frames) {
                val arrival = (n - backlog).coerceAtLeast(0) * 33.333
                val start = maxOf(free, arrival)
                free = start + cost(ladder.level, n)
                while ((arrived + 1 - backlog).coerceAtLeast(0) * 33.333 <= free) arrived++
                val queued = (arrived - n).coerceAtLeast(0)
                worstQueue = maxOf(worstQueue, queued)
                ladder.frame(((free - start) * 1e6).toLong(), queued, (free * 1e6).toLong() + 1)
                levels += ladder.level
            }
            return this
        }
    }

    @Test
    fun aTakeWithTimeToSpareKeepsFullDetail() {
        assertEquals(setOf(0), Load { _, _ -> 25.0 }.run(3000).levels.toSet())
    }

    @Test
    fun aBacklogThatDrainsByItselfCostsNoDetail() {
        assertEquals(setOf(0), Load { _, _ -> 20.0 }.run(300, backlog = 5).levels.toSet())
    }

    @Test
    fun aSlowGpuLosesDetailBeforeTheQueueIsFull() {
        // Throttled a third of the way in: each level costs less, only the last two keep a fifth of the time free.
        val costs = doubleArrayOf(45.0, 34.0, 25.0, 18.0)
        val load = Load { level, n -> if (n < 100) 22.0 else costs[level] }.run(1000)
        assertEquals(2, load.levels.last())
        assertTrue("queue reached ${load.worstQueue}", load.worstQueue < 8)
    }

    @Test
    fun detailComesBackAndFailedReturnsGetRarer() {
        // Level 1 always looks easy, level 0 never holds.
        val load = Load { level, _ -> if (level == 0) 40.0 else 15.0 }.run(3600) // two minutes
        val returns = load.levels.zipWithNext().count { (a, b) -> a == 1 && b == 0 }
        assertTrue("$returns returns", returns in 2..5)
        assertEquals(0, Load { _, n -> if (n in 50..150) 40.0 else 15.0 }.run(2000).levels.last())
    }

    @Test
    fun theWarmUpFindsTheLevelTheTakeStartsAt() {
        val hot = RecorderRules.DetailLadder(33_333_333L, 8)
        // The first frames set everything up; then 60 ms a frame calls for well under half the pixels.
        for (ms in intArrayOf(150, 90, 80, 60, 60, 60, 60)) hot.warmUp(ms * 1_000_000L)
        assertEquals(2, hot.level)
        val cool = RecorderRules.DetailLadder(33_333_333L, 8)
        for (ms in intArrayOf(150, 90, 80, 22, 22, 22, 22, 22)) cool.warmUp(ms * 1_000_000L)
        assertEquals(0, cool.level)
    }

    @Test
    fun aTakeNeverGoesBackToTheFullDemosaic() {
        val ladder = RecorderRules.DetailLadder(33_333_333L, 8, start = 2, finestReturn = 1)
        val levels = (1..3000).map { ladder.frame(10_000_000L, 0, it * 33_333_333L) }
        assertEquals(1, levels.last())
        assertTrue(0 !in levels)
        // One that never had to leave it stays there.
        val cool = RecorderRules.DetailLadder(33_333_333L, 8, finestReturn = 1)
        assertEquals(setOf(0), (1..3000).map { cool.frame(10_000_000L, 0, it * 33_333_333L) }.toSet())
    }

    @Test
    fun a4kLookFromTheIspStartsWithFullHdPixels() {
        assertEquals(0, RecorderRules.ispStartLevel(1920, 1080))
        assertEquals(0, RecorderRules.ispStartLevel(1440, 1920))
        assertEquals(0.5f, RecorderRules.DEVELOP_SCALES[RecorderRules.ispStartLevel(3840, 2160)])
        assertEquals(0.5f, RecorderRules.DEVELOP_SCALES[RecorderRules.ispStartLevel(2160, 3840)])
    }

    @Test
    fun aHotPhoneStartsAtLessDetail() {
        assertEquals(0, RecorderRules.startLevel(2, graded = true))
        assertEquals(2, RecorderRules.startLevel(3, graded = true))
        assertEquals(1, RecorderRules.startLevel(4, graded = false))
        val ladder = RecorderRules.DetailLadder(33_333_333L, 8, start = 2)
        assertEquals(2, ladder.level)
        // Frames well inside their time during the warm-up keep that level.
        repeat(12) { ladder.warmUp(15_000_000L) }
        assertEquals(2, ladder.level)
    }
}
