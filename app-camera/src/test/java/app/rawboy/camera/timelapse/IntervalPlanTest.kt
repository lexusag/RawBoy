package app.rawboy.camera.timelapse

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import kotlin.math.abs
import kotlin.math.log2

/** The timelapse's arithmetic: frames, room, the frames' timing and the exposure that follows the light (iOS `IntervalPlanTests`). */
class IntervalPlanTest {
    @Test
    fun paceLearnsFromExportsOfItsOwnSort() {
        val store = HashMap<String, Float>()
        val pace = SeriesPace(store::get, store::set)
        val first = pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FINAL)
        val other = pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FAST)
        pace.learn(IntervalFormat.RAW, SeriesExportKind.FINAL, SeriesPace.ENOUGH - 1, 1000.0)
        assertEquals("too short to say anything", first, pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FINAL), 0.0)
        pace.learn(IntervalFormat.RAW, SeriesExportKind.FINAL, 3600, 360.0)
        assertEquals(0.1, pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FINAL), 1e-6)
        assertEquals(181.0, pace.seconds(IntervalFormat.RAW, SeriesExportKind.FINAL, 1800).toDouble(), 1.0)
        pace.learn(IntervalFormat.RAW, SeriesExportKind.FINAL, 60, 12.0)
        assertEquals("a short one counts for little", 0.11, pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FINAL), 1e-6)
        assertEquals(other, pace.perFrame(IntervalFormat.RAW, SeriesExportKind.FAST), 0.0)
    }

    @Test
    fun frameCountFollowsTheFormat() {
        val s = IntervalSettings(interval = 1, total = 3600)
        assertEquals(3600, s.frameCount(IntervalFormat.JPEG))
        assertEquals("RAW isn't promised at 1 s", 1800, s.frameCount(IntervalFormat.RAW))
        assertEquals("an hour of an endless one", 3600, s.copy(total = 0).frameCount(IntervalFormat.JPEG))
    }

    @Test
    fun forecast() {
        val s = IntervalSettings()
        assertEquals(3600, s.frames)
        assertEquals("2:00", IntervalForecast.clock(IntervalForecast.clipSeconds(3600)))
        assertEquals("0:32", IntervalForecast.clock(IntervalForecast.clipSeconds(960)))
        assertEquals("1:05:00", IntervalForecast.clock(3900))
        assertFalse("smooth exposure is off until it is asked for", s.smooth)
        assertNull(s.copy(total = 0).frames)
        assertEquals(900, IntervalSettings(interval = 1, total = 1800, format = IntervalFormat.RAW).frames)
    }

    @Test
    fun room() {
        assertEquals(1000, IntervalForecast.framesThatFit(9_000_000_000, 8_000_000))
        assertEquals(0, IntervalForecast.framesThatFit(500_000_000, 8_000_000))
        val s = IntervalSettings(frameBytes = mapOf(IntervalFormat.RAW to 20_000_000L))
        assertEquals(72_000_000_000, s.bytes(IntervalFormat.RAW))
        assertEquals("what is missing counts the space left free in", 24_000_000_000, IntervalForecast.missing(35_000_000_000, 12_000_000_000))
        assertEquals(0, IntervalForecast.missing(35_000_000_000, 36_000_000_000))
    }

    @Test
    fun aDarkSeriesDoesNotShrinkTheEstimate() {
        assertEquals(IntervalFormat.JPEG.typicalBytes, IntervalSettings(frameBytes = mapOf(IntervalFormat.JPEG to 1_200_000L)).bytesPerFrame(IntervalFormat.JPEG))
        assertEquals(6_000_000, IntervalSettings(frameBytes = mapOf(IntervalFormat.JPEG to 6_000_000L)).bytesPerFrame(IntervalFormat.JPEG))
    }

    private fun log(light: List<Double?>) = light.withIndex().associate { (i, l) -> i to IntervalFrame(i, 0.0, 0.0, l) }

    /** The phone's odd frames go back to their neighbours; a sunset, a lamp and a raw series stay as they are. */
    @Test
    fun levelling() {
        val odd = MutableList(60) { -4.0 }
        for (i in listOf(0, 8, 18, 19, 59)) odd[i] += 0.2
        val c = SeriesLevel.corrections(log(odd))
        for (i in 0 until 60) assertEquals("$i", -4.0, odd[i] + (c[i] ?: 0.0), 1e-9)
        val sunset = SeriesLevel.corrections(log(List(100) { -2 - it * 0.05 }))
        sunset.values.forEach { assertEquals(0.0, it, 0.11) }
        assertEquals(0.0, sunset.getValue(50), 1e-9)
        SeriesLevel.corrections(log(List(100) { if (it < 50) -4.0 else -3.8 })).values.forEach { assertEquals(0.0, it, 1e-9) }
        assertNull(SeriesLevel.corrections(log(List(40) { if (it == 20) -2.0 else -4.0 }))[20])
        assertTrue(SeriesLevel.corrections(log(List(20) { null })).isEmpty())
    }

    @Test
    fun framesAndTheirLines() {
        assertEquals(listOf("00007.jpg", "00007.dng"), IntervalFormat.entries.map { IntervalFrame.fileName(7, it) })
        assertEquals(7, IntervalFrame.numberOf("00007.dng"))
        assertNull(IntervalFrame.numberOf("cover.jpg"))
        val f = IntervalFrame(3, 15.0, 0.01, -2.5, 900)
        assertEquals(f, IntervalFrame.parse(f.toJson().toString()))
        assertNull(IntervalFrame.parse("""{"n":1,"t":5,"ev":0}""")!!.light)
        assertNull(IntervalFrame.parse("""{"n":2,"t":1"""))
    }

    @Test
    fun storedSettingsSurviveUnknownValues() {
        val s = IntervalSettings.parse("""{"interval": 7, "total": 3600, "format": "tiff", "smooth": true}""")
        assertEquals(5, s.interval)
        assertEquals(3600, s.total)
        assertEquals(IntervalFormat.RAW, s.format)
        assertFalse("never remembered", s.smooth)
        val kept = IntervalSettings(10, 0, IntervalFormat.JPEG, frameBytes = mapOf(IntervalFormat.JPEG to 5L))
        assertEquals(kept, IntervalSettings.parse(kept.toJson().toString()))
        assertEquals(IntervalSettings(), IntervalSettings.parse("nonsense"))
    }

    @Test
    fun slotsDoNotDrift() {
        val clock = IntervalClock(5.0, 4)
        assertEquals(0, clock.next(-1, 0.0))
        // The frame took 1.2 s: the next is still due at 5 s, not at 6.2 s.
        assertEquals(1, clock.next(0, 1.2))
        assertEquals(5.0, clock.time(1), 0.0)
        // A capture that hung past slot 2 gives it up.
        assertEquals(3, clock.next(1, 12.5))
        assertNull(clock.next(3, 16.0))
        assertEquals(10_000, IntervalClock(5.0, null).next(9_999, 50_000.0))
    }

    /** A sunset of 8 EV over 2 hours: the picture's brightness never jumps and follows the light in the end. */
    @Test
    fun sunset() {
        val start = ExposureRamp.Exposure(1.0 / 500, 50.0)
        val ramp = ExposureRamp(start, 50.0..6400.0, 1.0 / 8000..1.0, 5.0)
        var last = 0.0
        var worst = 0.0
        var lag = 0.0
        for (i in 0 until 1440) {
            val light = -8 * i / 1440.0
            // A cloud's flicker on the metering.
            val flicker = if (i % 7 == 0) 0.2 else 0.0
            val e = ramp.advance(light + ramp.targetEv + flicker)
            worst = maxOf(worst, abs(ramp.targetEv - last))
            last = ramp.targetEv
            lag = maxOf(lag, abs(light + ramp.targetEv))
            assertEquals(ramp.targetEv, log2(e.gain / start.gain), 1e-6)
            assertTrue(e.seconds <= 0.5 + 1e-9)
        }
        assertTrue(worst <= ramp.maxStep + 1e-9)
        assertTrue("$lag", lag < 0.35)
        assertTrue(ramp.targetEv > 7.6)
    }

    @Test
    fun sunriseLowersIsoFirst() {
        val ramp = ExposureRamp(ExposureRamp.Exposure(0.4, 800.0), 50.0..6400.0, 1.0 / 8000..1.0, 10.0)
        repeat(20) { ramp.advance(2 + ramp.targetEv) }
        assertEquals("the offset at the start is the exposure that was asked for", 0.0, ramp.targetEv, 0.05)
        repeat(100) { ramp.advance(4 + ramp.targetEv) }
        assertEquals(-2.0, ramp.targetEv, 0.05)
        assertEquals(0.4, ramp.exposure.seconds, 1e-6)
        assertEquals(200.0, ramp.exposure.iso, 8.0)
    }

    /** Only what the phone missed is taken out of the frame, never the light the ramp added. */
    @Test
    fun correctionIsTheRestOnly() {
        val start = ExposureRamp.Exposure(0.01, 100.0)
        assertEquals(1 - log2(1.94), ExposureRamp.correctionEv(1.0, ExposureRamp.Exposure(0.02, 97.0), start), 1e-9)
        assertEquals(0.0, ExposureRamp.correctionEv(1.0, ExposureRamp.Exposure(0.02, 100.0), start), 1e-9)
    }

    private fun bad() = Result.failure<Int>(IOException("bad"))

    /** A frame that can't be read: the one before stands in, those before the first are owed to it. */
    @Test
    fun unreadableFramesAreStoodInFor() {
        val gaps = SeriesGaps<Int>(100)
        assertEquals(emptyList<Int>(), gaps.next(bad()))
        assertEquals(listOf(1, 1), gaps.next(Result.success(1)))
        assertEquals(listOf(1), gaps.next(bad()))
        assertEquals(listOf(3), gaps.next(Result.success(3)))
        assertEquals(2, gaps.missing)
        gaps.end()
    }

    /** Broken storage or a broken look is not a few bad frames. */
    @Test
    fun tooManyUnreadableFramesFailTheExport() {
        val inARow = SeriesGaps<Int>(1000)
        inARow.next(Result.success(0))
        repeat(5) { inARow.next(bad()) }
        assertThrows(IOException::class.java) { inARow.next(bad()) }
        val nothing = SeriesGaps<Int>(3)
        repeat(3) { nothing.next(bad()) }
        assertThrows(IOException::class.java) { nothing.end() }
    }

    @Test
    fun aGifIsThinnedAndCut() {
        assertEquals(listOf(0, 2, 5, 7), SeriesGif.pick((0 until 10).toList(), 30))
        assertEquals(SeriesGif.MAX_SECONDS * SeriesGif.FPS, SeriesGif.pick((0 until 3600).toList(), 30).size)
        assertEquals(listOf(4), SeriesGif.pick(listOf(4), 30))
    }

    @Test
    fun clipSizesAreEvenAndWithinTheLimit() {
        assertEquals(2880 to 2160, clipSize(4080, 3060, 2160, 3840))
        assertEquals(1080 to 1440, clipSize(3060, 4080, 1080, 1920))
        assertEquals(3840 to 1606, clipSize(4080, 1707, 2160, 3840))
        assertEquals("never made larger", 640 to 480, clipSize(641, 481, 1080, 1920))
    }
}
