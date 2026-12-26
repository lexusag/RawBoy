package app.rawboy.camera.edit

import app.rawboy.develop.CurvePoint
import app.rawboy.develop.LevelsSetting
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The ruler and the fingers of Levels and Curve (iOS `ToneTests`, the part of `ToneDial.swift`). */
class ToneDialTest {
    private val bend = listOf(CurvePoint(0f, 0f), CurvePoint(0.25f, 0.15f), CurvePoint(0.7f, 0.8f), CurvePoint(1f, 1f))

    @Test
    fun levelsKeepTheirOrder() {
        var l = ToneDial.WHITE.set(100.4f, LevelsSetting())
        assertEquals(100f, l.white, 0f)
        l = ToneDial.BLACK.set(300f, l)
        assertEquals(98f, l.black, 0f)
        l = ToneDial.MID.set(1.234f, l)
        assertEquals(1.23f, l.mid, 1e-6f)
        l = ToneDial.OUT_BLACK.set(12.4f, l, stepped = false)
        assertEquals(12.4f, l.outBlack, 0f)
    }

    @Test
    fun theTicksFollowTheFinger() {
        for (d in ToneDial.entries) {
            val r = if (d == ToneDial.MID) LevelsSetting.MID_RANGE else 0f..255f
            val v = if (d == ToneDial.MID) 1.12f else 13f
            val ticks = d.ticks(v, 150f, r)
            assertTrue(d.name, ticks.size > 6)
            assertTrue(d.name, ticks.count { it.label != null } > 2)
            val to = d.dragged(v, 20f, r)
            assertTrue(to > v)
            val label = ticks.first { it.label != null && it.x > 0 }
            assertEquals(d.name, label.x - 20, d.ticks(to, 150f, r).first { it.label == label.label }.x, 0.1f)
        }
        assertEquals(0f, ToneDial.BLACK.dragged(5f, -500f, 0f..200f), 0f)
        assertFalse(ToneDial.BLACK.ticks(0f, 150f, 0f..200f).any { it.x < 0 })
        assertEquals(3, ToneDial.BLACK.text(7f, turning = true).length)
        assertEquals("1.00", ToneDial.MID.text(1f))
    }

    @Test
    fun pointsMoveBetweenTheirNeighbours() {
        val r = ToneDial.INPUT.range(bend, 1)
        assertTrue(r.start > 4)
        assertTrue(r.endInclusive < 175)
        val moved = ToneDial.INPUT.set(255f, bend, 1)
        assertTrue(moved[1].x < moved[2].x)
        assertEquals(204f, ToneDial.OUTPUT.value(ToneDial.OUTPUT.set(204f, bend, 2)[2]), 0f)
    }

    @Test
    fun labHasItsOwnNumbers() {
        val points = listOf(CurvePoint(0f, 0f), CurvePoint(0.5f, 0.5f), CurvePoint(0.6f, 0.65f), CurvePoint(1f, 1f))
        val s = CurveUnit.SIGNED
        assertEquals(20f, ToneDial.INPUT.value(points[2], s), 0f)
        assertEquals(30f, ToneDial.OUTPUT.value(points[2], s), 0f)
        assertEquals(65f, ToneDial.OUTPUT.value(points[2], CurveUnit.PERCENT), 0f)
        assertEquals(-100f..100f, ToneDial.OUTPUT.range(points, 2, s))
        assertEquals("grey is grey's place", 0f..0f, ToneDial.INPUT.range(points, 1, s))
        assertEquals(points, ToneDial.INPUT.set(40f, points, 1, unit = s))
        assertEquals(CurvePoint(0.5f, 0.47f), ToneDial.OUTPUT.set(-6f, points, 1, unit = s)[1])
        assertEquals("\u22126", ToneDial.OUTPUT.text(-6f, false, s))
        assertEquals("+18", ToneDial.OUTPUT.text(18f, false, s))
        assertEquals("0", ToneDial.OUTPUT.text(0f, false, s))
        assertEquals("+10", CurveScale(ToneDial.OUTPUT, s).ticks(18f, 100f, -100f..100f).firstNotNullOf { it.label })
    }

    @Test
    fun theLabGraphIsEnlargedAroundGrey() {
        val w = CurveWindow.NEAR
        assertEquals(0.3f, w.at(0f), 1e-4f)
        assertEquals(0.7f, w.at(1f), 1e-4f)
        assertEquals(0.2f, w.seen(w.at(0.2f)), 1e-4f)
        assertFalse(w.shows(0.2f))
        assertEquals(0.7f, w.kept(0.9f), 1e-4f)
        val bins = w.bins(IntArray(641) { it })
        assertEquals(192, bins.first())
        assertEquals(448, bins.last())
        assertEquals(0.37f, CurveWindow.WHOLE.at(0.37f), 0f)
    }

    @Test
    fun aFingerFindsTheHandles() {
        val w = 344f
        val h = 172f
        assertEquals(ToneTouch.Grab.Point(1), ToneTouch.curve(bend, 0.26f, 0.17f, w, h))
        assertEquals(ToneTouch.Grab.Line, ToneTouch.curve(bend, 0.45f, 0.46f, w, h))
        assertNull(ToneTouch.curve(bend, 0.2f, 0.8f, w, h))
        val l = LevelsSetting(black = 13f, white = 237f, outBlack = 5f)
        assertEquals(ToneDial.BLACK, ToneTouch.levels(l, 0.06f, 0.1f, w))
        assertEquals(ToneDial.MID, ToneTouch.levels(l, 0.5f, 0.1f, w))
        assertEquals(ToneDial.OUT_BLACK, ToneTouch.levels(l, 0.02f, 0.9f, w))
        assertNull(ToneTouch.levels(l, 0.5f, 0.9f, w))
        assertNull("the middle of the graph is the photo's", ToneTouch.levels(l, 0.05f, 0.5f, w))
    }
}
