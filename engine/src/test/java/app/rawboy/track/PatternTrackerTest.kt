package app.rawboy.track

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.random.Random

/**
 * The camera's subject tracker on synthetic frames (the cases of iOS's PatternTrackerTests, without the ones for its
 * object hooks): following, the search after a loss, the stored views and the ambiguity test.
 */
class PatternTrackerTest {
    private val w = 320
    private val h = 240

    /** A textured 3x3-smoothed noise image, as a busy background or subject. */
    private fun texture(seed: Int, tw: Int, th: Int): IntArray {
        val r = Random(seed)
        val raw = IntArray(tw * th) { r.nextInt(256) }
        return IntArray(tw * th) { i ->
            val x = i % tw
            val y = i / tw
            var s = 0
            var n = 0
            for (dy in -1..1) for (dx in -1..1) {
                val xx = x + dx
                val yy = y + dy
                if (xx in 0 until tw && yy in 0 until th) {
                    s += raw[yy * tw + xx]
                    n++
                }
            }
            s / n
        }
    }

    /** [img] box-blurred [radius] px each way (a box of that radius, repeated twice: soft shading). */
    private fun smooth(img: IntArray, radius: Int): IntArray {
        var cur = img
        repeat(2) {
            cur = IntArray(w * h) { i ->
                val x = i % w
                val y = i / w
                var s = 0
                var n = 0
                for (dy in -radius..radius) for (dx in -radius..radius) {
                    val xx = x + dx
                    val yy = y + dy
                    if (xx in 0 until w && yy in 0 until h) {
                        s += cur[yy * w + xx]
                        n++
                    }
                }
                s / n
            }
        }
        // Stretched back to a normal contrast.
        val lo = cur.min()
        val hi = cur.max()
        return IntArray(w * h) { (cur[it] - lo) * 255 / max(1, hi - lo) }
    }

    private val background = texture(1, w, h)
    private val subject = texture(2, 40, 40)

    /** The background with the subject's top left at ([sx], [sy]); [gain] scales the whole frame (exposure). */
    private fun frame(sx: Int, sy: Int, gain: Float = 1f, covered: Boolean = false): ByteArray {
        val out = ByteArray(w * h)
        for (y in 0 until h) for (x in 0 until w) {
            val inside = x - sx in 0 until 40 && y - sy in 0 until 40
            val v = when {
                inside && covered -> 128
                inside -> subject[(y - sy) * 40 + x - sx]
                else -> background[y * w + x]
            }
            out[y * w + x] = (v * gain).toInt().coerceIn(0, 255).toByte()
        }
        return out
    }

    @Test
    fun followsAMovingSubject() {
        val t = PatternTracker()
        var sx = 60
        val sy = 100
        assertTrue(t.start(w, h, frame(sx, sy), (sx + 20f) / w, (sy + 20f) / h, 0))
        for (i in 1..25) {
            sx += 7
            val r = assertNotNullResult(t.update(w, h, frame(sx, sy + i), i * 66L))
            assertFalse(r.lost)
            assertEquals((sx + 20f) / w, r.x, 2f / w)
            assertEquals((sy + i + 20f) / h, r.y, 2f / h)
        }
    }

    @Test
    fun keepsFollowingThroughAnExposureChange() {
        val t = PatternTracker()
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        val r = assertNotNullResult(t.update(w, h, frame(104, 82, gain = 0.6f), 66))
        assertFalse(r.lost)
        assertEquals(124f / w, r.x, 2f / w)
        assertEquals(102f / h, r.y, 2f / h)
    }

    @Test
    fun aPlainPatchIsNotFollowed() {
        val flat = ByteArray(w * h) { 90 }
        val t = PatternTracker()
        assertFalse(t.start(w, h, flat, 0.5f, 0.5f, 0))
        assertFalse(t.active)
    }

    @Test
    fun holdsThroughABriefOcclusionThenLoses() {
        // Without the search after a loss.
        val t = PatternTracker(searchForMs = 0)
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        val held = assertNotNullResult(t.update(w, h, frame(100, 80, covered = true), 100))
        assertFalse(held.lost)
        assertEquals(120f / w, held.x, 1f / w)
        // Back in view within the grace time: found again.
        val back = assertNotNullResult(t.update(w, h, frame(103, 80), 300))
        assertFalse(back.lost)
        assertTrue(back.score > PatternTracker.MIN_SCORE)
        // Covered for longer than LOST_AFTER_MS: lost, and nothing is followed any more.
        assertFalse(assertNotNullResult(t.update(w, h, frame(103, 80, covered = true), 400)).lost)
        assertTrue(assertNotNullResult(t.update(w, h, frame(103, 80, covered = true), 800)).lost)
        assertFalse(t.active)
    }

    /** The [cw] x [ch] middle of a frame. */
    private fun middle(f: ByteArray, cw: Int, ch: Int): ByteArray {
        val x0 = (w - cw) / 2
        val y0 = (h - ch) / 2
        return ByteArray(cw * ch) { f[(it / cw + y0) * w + it % cw + x0] }
    }

    /** A recording starts: the copies come from its own picture, 16:9 of the same width, and go back when it ends. */
    @Test
    fun aSubjectIsKeptWhenTheFramesChangeShape() {
        val t = PatternTracker()
        val ch = 180
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        val cut = assertNotNullResult(t.update(w, ch, middle(frame(104, 82), w, ch), 66))
        assertTrue(cut.found)
        assertEquals(124f / w, cut.x, 2f / w)
        assertEquals((102f - 30) / ch, cut.y, 2f / ch)
        val back = assertNotNullResult(t.update(w, h, frame(108, 84), 132))
        assertTrue(back.found)
        assertEquals(128f / w, back.x, 2f / w)
        assertEquals(104f / h, back.y, 2f / h)
    }

    /** Copies of half the size: the subject is half as large in them. */
    @Test
    fun aSubjectIsKeptWhenTheFramesChangeSize() {
        val soft = frame(100, 80)
        val half = ByteArray(w * h / 4) { i ->
            val x = i % (w / 2) * 2
            val y = i / (w / 2) * 2
            var s = 0
            for (dy in 0..1) for (dx in 0..1) s += soft[(y + dy) * w + x + dx].toInt() and 0xFF
            (s / 4).toByte()
        }
        val t = PatternTracker()
        assertTrue(t.start(w, h, soft, 120f / w, 100f / h, 0, scale = 1.5f))
        val r = assertNotNullResult(t.update(w / 2, h / 2, half, 66))
        assertTrue(r.found)
        assertEquals(0.75f, r.scale, 0.1f)
        assertEquals(120f / w, r.x, 2f / w)
        assertEquals(100f / h, r.y, 2f / h)
    }

    /** What the new shape cuts off is held at its edge and lost in the end, never taken for something else. */
    @Test
    fun aSubjectCutOffByTheNewShapeIsLost() {
        val t = PatternTracker(searchForMs = 0)
        assertTrue(t.start(w, h, frame(100, 0), 120f / w, 20f / h, 0))
        val held = assertNotNullResult(t.update(w, 160, middle(frame(100, 0), w, 160), 66))
        assertFalse(held.found)
        assertEquals(0f, held.y, 1e-6f)
        assertTrue(assertNotNullResult(t.update(w, 160, middle(frame(100, 0), w, 160), 600)).lost)
    }

    @Test
    fun aSubjectLeavingTheFrameIsLostNotSwapped() {
        // A smooth room (soft shading, like walls and floor in a real frame) the subject leaves by the left edge; once
        // it's gone, something a bit like it (half its texture) sits where it was last seen.
        val soft = smooth(texture(4, w, h), 6)
        val other = texture(5, 40, 40)
        fun room(sx: Int, sy: Int) = ByteArray(w * h) { i ->
            val x = i % w
            val y = i / w
            val v = when {
                x - sx in 0 until 40 && y - sy in 0 until 40 -> subject[(y - sy) * 40 + x - sx]
                sx <= -40 && x - 2 in 0 until 40 && y - sy in 0 until 40 -> {
                    val k = (y - sy) * 40 + x - 2
                    (subject[k] * 3 + other[k] * 2) / 5
                }
                else -> soft[i]
            }
            v.toByte()
        }
        val t = PatternTracker()
        var sx = 40
        val sy = 100
        assertTrue(t.start(w, h, room(sx, sy), (sx + 20f) / w, (sy + 20f) / h, 0))
        var lost = false
        // Long enough for the search after the loss too: it must not take the look-alike.
        for (i in 1..170) {
            sx -= 6
            val r = assertNotNullResult(t.update(w, h, room(sx, sy), i * 66L))
            if (r.lost) {
                lost = true
                break
            }
            // Followed while in view, then held near the edge: never on the background or the look-alike.
            assertTrue("frame $i: x ${r.x * w}", r.x * w <= max(sx + 20f, 12f) + 3f)
            assertEquals((sy + 20f) / h, r.y, 3f / h)
            assertTrue("frame $i: following the look-alike", sx > -40 || r.score < PatternTracker.MIN_SCORE)
        }
        assertTrue(lost)
    }

    @Test
    fun aRepeatingPatternIsFollowedWithoutSkipping() {
        // A striped door: the same 16 px tile over and over (plus a little noise), panning 5 px a frame.
        val r = Random(3)
        val tile = IntArray(16 * 16) { r.nextInt(256) }
        fun striped(offset: Int, seed: Int): ByteArray {
            val noise = Random(seed)
            return ByteArray(w * h) { i ->
                val x = i % w + offset
                val y = i / w
                (tile[(y % 16) * 16 + Math.floorMod(x, 16)] * 0.8f + 25 + noise.nextInt(12)).toInt().coerceIn(0, 255).toByte()
            }
        }
        val t = PatternTracker()
        assertTrue(t.start(w, h, striped(0, 0), 0.5f, 0.5f, 0))
        for (i in 1..20) {
            val res = assertNotNullResult(t.update(w, h, striped(i * 5, i), i * 66L))
            assertFalse(res.lost)
            assertEquals((w / 2f - i * 5) / w, res.x, 2f / w)
        }
    }

    @Test
    fun aSubjectGrowingAsTheCameraApproachesIsFollowed() {
        // Walking up to the subject: it grows 6% a frame, from 40 to ~180 px, its centre drifting a little.
        fun approach(z: Float, cx: Float, cy: Float) = ByteArray(w * h) { i ->
            val x = i % w
            val y = i / w
            val u = floor((x + 0.5f - cx) / z + 20f).toInt()
            val v = floor((y + 0.5f - cy) / z + 20f).toInt()
            val g = if (u in 0 until 40 && v in 0 until 40) subject[v * 40 + u] else background[i]
            g.toByte()
        }
        val t = PatternTracker()
        assertTrue(t.start(w, h, approach(1f, 150f, 120f), 150f / w, 120f / h, 0))
        var z = 1f
        for (i in 1..26) {
            z *= 1.06f
            val cx = 150f + i
            val cy = 120f - i * 0.5f
            val r = assertNotNullResult(t.update(w, h, approach(z, cx, cy), i * 66L))
            assertFalse("frame $i lost (size ${"%.2f".format(z)})", r.lost)
            assertEquals(cx / w, r.x, 3f / w)
            assertEquals(cy / h, r.y, 3f / h)
        }
    }

    /** A move of half a pixel is measured between pixels, not rounded to one. */
    @Test
    fun aHalfPixelMoveIsMeasuredBetweenPixels() {
        val t = PatternTracker()
        val a = frame(100, 80)
        val b = frame(101, 80)
        val half = ByteArray(w * h) { (((a[it].toInt() and 0xFF) + (b[it].toInt() and 0xFF)) / 2).toByte() }
        assertTrue(t.start(w, h, a, 120f / w, 100f / h, 0))
        val r = assertNotNullResult(t.update(w, h, half, 66))
        assertEquals(120.5f, r.x * w, 0.25f)
        assertEquals(100f, r.y * h, 0.25f)
    }

    @Test
    fun theParabolasTopStaysWithinHalfAStep() {
        assertEquals(0f, PatternTracker.peak(0.5f, 0.9f, 0.5f), 0f)
        assertEquals(1f / 6, PatternTracker.peak(0.5f, 0.9f, 0.7f), 1e-6f)
        assertEquals(0f, PatternTracker.peak(0.9f, 0.5f, 0.9f), 0f)
        assertEquals(0.5f, PatternTracker.peak(0.1f, 0.9f, 0.95f), 0f)
    }

    /** A patch sized to a larger object is followed at that size. */
    @Test
    fun followsAPatchStartedAtALargerScale() {
        val t = PatternTracker()
        assertTrue(t.start(w, h, frame(100, 100), 120f / w, 120f / h, 0, scale = 1.6f))
        val r = assertNotNullResult(t.update(w, h, frame(106, 103), 66))
        assertTrue(r.found)
        assertEquals(1.6f, r.scale, 0.2f)
        assertEquals(126f, r.x * w, 3f)
        assertEquals(123f, r.y * h, 3f)
    }

    /** A tracker on the subject at (100, 80) that has been covered until it searches (at 500 ms). */
    private fun searchingTracker(): PatternTracker {
        val t = PatternTracker()
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        val r = assertNotNullResult(t.update(w, h, frame(100, 80, covered = true), 500))
        assertTrue(r.searching)
        assertFalse(r.lost)
        assertFalse(r.found)
        return t
    }

    @Test
    fun aSubjectComingBackElsewhereIsTakenUpAgain() {
        val t = searchingTracker()
        var now = 500L
        var back: PatternTracker.Result? = null
        for (i in 1..10) {
            if (back != null) break
            now += 66
            val r = assertNotNullResult(t.update(w, h, frame(230, 160), now))
            assertFalse(r.lost)
            if (r.found) back = r
        }
        val r = assertNotNullResult(back)
        assertFalse(r.searching)
        assertEquals(250f / w, r.x, 2f / w)
        assertEquals(180f / h, r.y, 2f / h)
        // And followed from there.
        val next = assertNotNullResult(t.update(w, h, frame(235, 160), now + 66))
        assertTrue(next.found)
        assertEquals(255f / w, next.x, 2f / w)
    }

    /** A hand held in front for seconds: the subject is still taken up when it shows again. */
    @Test
    fun aSubjectCoveredForSecondsIsFoundAgain() {
        val t = searchingTracker()
        var now = 500L
        while (now < 7000) {
            now += 66
            val r = assertNotNullResult(t.update(w, h, frame(100, 80, covered = true), now))
            assertFalse("lost at $now ms", r.lost)
            assertTrue(r.searching)
        }
        // Searched about once a second by now (SLOW_SEARCH_EVERY_MS), each search at the next of its sizes.
        var back: PatternTracker.Result? = null
        for (i in 1..40) {
            if (back != null) break
            now += 66
            val r = assertNotNullResult(t.update(w, h, frame(102, 81), now))
            assertFalse(r.lost)
            if (r.found) back = r
        }
        assertEquals(122f / w, assertNotNullResult(back).x, 2f / w)
    }

    /** A long search slows down: after the quick ones, at most one whole-frame search per SLOW_SEARCH_EVERY_MS. */
    @Test
    fun aLongSearchSlowsDown() {
        val t = searchingTracker()
        var now = 500L
        while (now < 3000) {
            now += 66
            t.update(w, h, frame(100, 80, covered = true), now)
        }
        var found: Long? = null
        val shown = now
        for (i in 1..50) {
            if (found != null) break
            now += 66
            if (assertNotNullResult(t.update(w, h, frame(230, 160), now)).found) found = now
        }
        val after = checkNotNull(found) - shown
        assertTrue("found after $after ms", after > 2 * PatternTracker.SEARCH_EVERY_MS + 66)
        assertTrue("found after $after ms", after <= 3 * PatternTracker.SLOW_SEARCH_EVERY_MS + 132)
    }

    /** A subject found again and then lost once more is searched for at the quick pace again. */
    @Test
    fun aSecondLossSearchesQuicklyAgain() {
        val t = searchingTracker()
        var now = 500L
        while (now < 3000) {
            now += 66
            t.update(w, h, frame(100, 80, covered = true), now)
        }
        var back = false
        for (i in 1..50) {
            if (back) break
            now += 66
            back = assertNotNullResult(t.update(w, h, frame(230, 160), now)).found
        }
        assertTrue(back)
        // Covered again until it searches, then shown elsewhere.
        now += 500
        assertTrue(assertNotNullResult(t.update(w, h, frame(230, 160, covered = true), now)).searching)
        val shown = now
        var found: Long? = null
        for (i in 1..30) {
            if (found != null) break
            now += 66
            if (assertNotNullResult(t.update(w, h, frame(100, 80), now)).found) found = now
        }
        assertTrue(checkNotNull(found) - shown <= 3 * PatternTracker.SEARCH_EVERY_MS + 132)
    }

    /** While the frame mustn't be searched (the phone is hot), nothing is taken up. */
    @Test
    fun noSearchWhileSearchingIsHeld() {
        val t = searchingTracker()
        t.searchesFrame = false
        var now = 500L
        repeat(15) {
            now += 66
            assertFalse(assertNotNullResult(t.update(w, h, frame(230, 160), now)).found)
        }
        t.searchesFrame = true
        var back: PatternTracker.Result? = null
        for (i in 1..10) {
            if (back != null) break
            now += 66
            val r = assertNotNullResult(t.update(w, h, frame(230, 160), now))
            if (r.found) back = r
        }
        assertEquals(250f / w, assertNotNullResult(back).x, 2f / w)
    }

    /** A patch that shrank (the subject went away) is still searched for at its own size. */
    @Test
    fun aShrunkPatchIsFoundAgain() {
        val t = PatternTracker()
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0, scale = 0.5f))
        t.update(w, h, frame(100, 80, covered = true), 500)
        var now = 500L
        var back: PatternTracker.Result? = null
        for (i in 1..30) {
            if (back != null) break
            now += 66
            val r = assertNotNullResult(t.update(w, h, frame(230, 160), now))
            if (r.found) back = r
        }
        assertEquals(250f / w, assertNotNullResult(back).x, 3f / w)
    }

    /** Frames that stopped for a minute (a paused viewfinder) don't count as the subject being gone. */
    @Test
    fun afterAPauseThePatchIsStillFollowed() {
        val t = PatternTracker()
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        t.rebase(60_000)
        val r = assertNotNullResult(t.update(w, h, frame(102, 81), 60_066))
        assertFalse(r.lost)
        assertTrue(r.found)
    }

    @Test
    fun theSearchGivesUp() {
        val t = searchingTracker()
        var now = 500L
        while (t.active && now < 15000) {
            now += 66
            assertFalse(assertNotNullResult(t.update(w, h, frame(100, 80, covered = true), now)).found)
        }
        assertFalse(t.active)
        assertTrue(now > PatternTracker.LOST_AFTER_MS + PatternTracker.SEARCH_FOR_MS)
        assertTrue(now < PatternTracker.LOST_AFTER_MS + PatternTracker.SEARCH_FOR_MS + 100)
    }

    @Test
    fun twoAlikeSubjectsAreNotChosenBetween() {
        val t = searchingTracker()
        val two = frame(30, 40)
        for (y in 0 until 40) for (x in 0 until 40) two[(160 + y) * w + 230 + x] = subject[y * 40 + x].toByte()
        var now = 500L
        while (t.active && now < 15000) {
            now += 66
            assertFalse(assertNotNullResult(t.update(w, h, two, now)).found)
        }
        assertFalse(t.active)
    }

    @Test
    fun aRepeatingPatternIsAmbiguous() {
        val tile = texture(3, 16, 16)
        val striped = ByteArray(w * h) { tile[(it / w % 16) * 16 + it % w % 16].toByte() }
        val t = PatternTracker()
        assertTrue(t.start(w, h, striped, 0.5f, 0.5f, 0))
        assertTrue(assertNotNullResult(t.update(w, h, striped, 66)).ambiguous)
        assertTrue(t.start(w, h, frame(100, 80), 120f / w, 100f / h, 0))
        assertFalse(assertNotNullResult(t.update(w, h, frame(100, 80), 66)).ambiguous)
    }

    @Test
    fun aLaterViewOfATurningSubjectFindsItAgain() {
        // The subject's look slowly becomes half another's (it turns), then it is covered and comes back elsewhere:
        // the tap's view alone correlates about 0.7 with that.
        val other = texture(6, 40, 40)
        fun turned(k: Float, sx: Int, sy: Int): ByteArray {
            val out = frame(sx, sy)
            for (y in 0 until 40) for (x in 0 until 40) {
                val v = subject[y * 40 + x] * (1 - k) + other[y * 40 + x] * k
                out[(sy + y) * w + sx + x] = v.toInt().toByte()
            }
            return out
        }
        val t = PatternTracker()
        assertTrue(t.start(w, h, turned(0f, 100, 80), 120f / w, 100f / h, 0))
        var now = 0L
        for (i in 1..30) {
            now += 66
            val k = min(i / 40f, 0.5f)
            assertTrue(assertNotNullResult(t.update(w, h, turned(k, 100, 80), now)).found)
        }
        assertTrue(t.viewCount > 0)
        now += 500
        assertTrue(assertNotNullResult(t.update(w, h, frame(100, 80, covered = true), now)).searching)
        var back: PatternTracker.Result? = null
        for (i in 1..10) {
            if (back != null) break
            now += 200
            val r = assertNotNullResult(t.update(w, h, turned(0.5f, 220, 150), now))
            if (r.found) back = r
        }
        assertEquals(240f / w, assertNotNullResult(back).x, 2f / w)
    }

    @Test
    fun timingsOfATrackedFrameAndASearch() {
        val t = PatternTracker()
        val seen = frame(100, 80)
        assertTrue(t.start(w, h, seen, 120f / w, 100f / h, 0))
        var began = System.nanoTime()
        for (i in 1..50) t.update(w, h, seen, i.toLong())
        println("PatternTracker tracked frame: ${(System.nanoTime() - began) / 50 / 1e6} ms")
        val gone = frame(100, 80, covered = true)
        t.update(w, h, gone, 500)
        began = System.nanoTime()
        for (i in 1..10) t.update(w, h, gone, 500 + i * 200L)
        println("PatternTracker whole-frame search: ${(System.nanoTime() - began) / 10 / 1e6} ms")
    }

    private fun assertNotNullResult(r: PatternTracker.Result?): PatternTracker.Result {
        assertNotNull(r)
        return r!!
    }
}
