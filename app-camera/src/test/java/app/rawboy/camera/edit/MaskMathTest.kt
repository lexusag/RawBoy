package app.rawboy.camera.edit

import app.rawboy.develop.BrushStroke
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.HealSpot
import app.rawboy.develop.HealSpots
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Masks
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.min
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The editor's masks under the fingers, and copied to photos that are framed another way (iOS `MaskMathTests`). */
class MaskMathTest {
    private val math = MaskMath(4000.0, 3000.0)

    private fun radial(angle: Float = 0f) =
        MaskLayer("r", "r", shape = MaskShape.Radial(0.5f, 0.5f, 0.2f, 0.1f, angle, 40f))

    private fun near(a: Vec, b: Vec, within: Double = 1.0, note: String = "") = assertTrue("$a $b $note", (a - b).length < within)

    private fun lens(w: Int = 400, h: Int = 300, change: (DevelopParams) -> DevelopParams = { it }) =
        LensTransform(LensInfo.none(w, h), change(DevelopParams()))

    private fun place(lens: LensTransform, w: Int, h: Int, center: Pair<Float, Float>? = null, scale: Float = 1f) =
        MaskPlace.of(lens, w, h, center, scale)!!

    @Test
    fun anEdgeMovesAloneWhateverTheAngle() {
        for (angle in listOf(0f, 35f, 90f, -120f)) {
            val l = radial(angle)
            val e = math.ellipse(l)!!
            listOf(1.0 to 0.0, 0.0 to 1.0, -1.0 to 0.0, 0.0 to -1.0).forEachIndexed { i, (u, v) ->
                val out = Vec(u, v).turned(e.angle) * 100.0
                val after = math.ellipse(math.dragged(l, MaskGrip.Side(i), e.at(u, v), e.at(u, v) + out))!!
                near(after.at(u, v), e.at(u, v) + out, note = "side $i at $angle")
                near(after.at(-u, -v), e.at(-u, -v), note = "across $i at $angle")
                near(after.at(v, u) - after.centre, e.at(v, u) - e.centre, note = "the other radius")
            }
        }
    }

    @Test
    fun masksNeverTurnInsideOut() {
        val l = radial()
        val e = math.ellipse(l)!!
        val after = math.ellipse(math.dragged(l, MaskGrip.Side(0), e.at(1.0, 0.0), e.at(-9.0, 0.0)))!!
        assertTrue(after.rx > 0)
        near(after.at(-1.0, 0.0), e.at(-1.0, 0.0), 2.0)
        val g = MaskLayer("g", "g", shape = MaskShape.Linear(0.5f, 0.6f, 0.5f, 0.4f, 0f))
        val was = math.line(g)!!
        val moved = math.line(math.dragged(g, MaskGrip.Start, was.start, was.start + Vec(0.0, -2500.0)))!!
        // An end goes where the finger does, past the other too, which stays. On top of it there is still a gradient.
        near(moved.end, was.end)
        near(moved.start, was.start + Vec(0.0, -2500.0))
        val short = math.line(math.dragged(g, MaskGrip.Start, was.start, was.end))!!
        assertTrue((short.start - short.end).length > 1)
    }

    @Test
    fun twoFingersCarryTheMaskAndItsPaint() {
        val l = radial().copy(strokes = listOf(BrushStroke("s", erase = true, auto = false, radius = 0.05f, hardness = 50f, flow = 100f, points = listOf(0.5f, 0.5f, 0.6f, 0.5f))))
        val m = MaskMove(Vec(2000.0, 1500.0), Vec(100.0, 50.0), 1.5, PI / 2)
        val out = math.moved(l, m, strokes = true)
        val e = math.ellipse(out)!!
        near(e.centre, Vec(2100.0, 1550.0))
        assertEquals(1200.0, e.rx, 1.0)
        assertEquals(PI / 2, e.angle, 1e-4)
        assertEquals(0.075f, out.strokes[0].radius, 1e-5f)
        assertNotEquals("s", out.strokes[0].id)
        // 400 px to the right became 600 px down.
        near(Vec(out.strokes[0].points[2] * 4000.0, out.strokes[0].points[3] * 3000.0), Vec(2100.0, 2150.0))
        assertEquals(l.strokes, math.moved(l, m).strokes)
    }

    @Test
    fun theWholePhotoStaysWhole() {
        val l = math.new(LayerKind.WHOLE, "w", Vec(1.0, 1.0), 100.0, Vec(0.0, 1.0))
        assertEquals(LayerKind.WHOLE, LayerKind.of(l))
        assertEquals(l.shape, math.moved(l, MaskMove(shift = Vec(500.0, 0.0), scale = 0.2)).shape)
        assertNull(math.place(l))
        assertEquals(listOf(MaskDial.STRENGTH), MaskDial.of(l, brushing = false))
    }

    @Test
    fun screenAndImageAgree() {
        val lens = lens { it.copy(cropLeft = 0.1f, cropTop = 0.2f, cropRight = 0.8f, cropBottom = 0.9f, straighten = 6f, rotation = 1) }
        for ((center, scale) in listOf(null to 1f, (100f to 140f) to 1.7f)) {
            val place = place(lens, 900, 1200, center, scale)
            val m = place.middle
            for (s in listOf(m, m + Vec(-60.0, 80.0), m + Vec(90.0, -40.0))) near(place.screen(place.image(s)), s, 0.5)
            // Sky has its full effect at the top of the screen, ground at the bottom, whichever way the image lies.
            val sky = place.math.line(place.new(LayerWay.SKY, "s"))!!
            val ground = place.math.line(place.new(LayerWay.GROUND, "g"))!!
            assertTrue(place.screen(sky.start).y < place.screen(sky.end).y - 30)
            assertTrue(place.screen(sky.end).y < m.y + 10)
            assertTrue(place.screen(ground.start).y > place.screen(ground.end).y + 30)
            assertTrue(place.screen(ground.end).y > m.y - 10)
            // A spot is in the middle and stands upright.
            val e = place.math.ellipse(place.new(LayerWay.SPOT, "x"))!!
            near(place.screen(e.centre), m, 1.0)
            val side = place.screen(e.at(1.0, 0.0)) - place.screen(e.centre)
            assertTrue(abs(side.y) < abs(side.x) * 0.05)
        }
    }

    @Test
    fun theIconFollowsThePhoto() {
        fun at(change: (DevelopParams) -> DevelopParams = { it }) = place(lens(change = change), 900, 900)
        val sky = at().new(LayerWay.SKY, "s")
        assertEquals(true, at().worksAbove(sky))
        assertEquals("upside down it works on the lower side", false, at { it.copy(rotation = 2) }.worksAbove(sky))
        for (turn in 0..3) {
            val turned = at { it.copy(rotation = turn) }
            assertEquals(true, turned.worksAbove(turned.new(LayerWay.SKY, "s")))
            assertEquals(false, turned.worksAbove(turned.new(LayerWay.GROUND, "g")))
        }
        assertEquals(false, at().worksAbove(sky.copy(invert = true)))
    }

    @Test
    fun fingersFindTheHandles() {
        val place = place(lens(), 1200, 900)
        for (way in listOf(LayerWay.SPOT, LayerWay.SKY)) {
            val l = place.new(way, "x")
            for (h in place.handles(l, 3.0)) assertEquals(h.grip, place.grip(l, h.at + Vec(20.0, -20.0), 3.0))
            assertNull("beside the handles the finger has the photo", place.grip(l, Vec(5.0, 5.0), 3.0))
        }
        assertNull(place.grip(place.new(LayerWay.WHOLE, "x"), place.middle, 3.0))
        // Something small stays in sight between the handles, and they are apart.
        val spot = place.new(LayerWay.SPOT, "x")
        val e = place.math.ellipse(spot)!!
        val face = place.math.moved(spot, MaskMove(pivot = e.centre, scale = 60 / place.scale / min(e.rx, e.ry)))
        val at = place.handles(face, 3.0).map { it.at }
        for ((i, a) in at.withIndex()) {
            assertTrue((a - place.middle).length > 60 + 13 * 3)
            for (b in at.drop(i + 1)) assertTrue((a - b).length > 26 * 3)
        }
    }

    /** The same place of the frame, and a circle stays a circle, between any two ways of holding, cropping and turning. */
    @Test
    fun masksLandAtTheSamePlaceOfTheFrame() {
        val ways = listOf(
            lens(), lens(300, 400), lens(200, 150) { it.copy(rotation = 1) },
            lens { it.copy(cropLeft = 0.3f, cropTop = 0.1f, cropRight = 0.9f, cropBottom = 0.8f, straighten = -8f) },
        )
        for ((i, a) in ways.withIndex()) {
            // A circle a third across and a quarter down the frame.
            val at = a.source(a.outputWidth / 3.0, a.outputHeight / 4.0)
            val x = (at[0] / a.width).toFloat()
            val y = (at[1] / a.height).toFloat()
            val l = MaskLayer(
                "c", "c", shape = MaskShape.Radial(x, y, 0.05f, 0.05f, 0f, 0f),
                strokes = listOf(BrushStroke("s", erase = false, auto = false, radius = 0.02f, hardness = 50f, flow = 100f, points = listOf(x, y))),
            )
            for ((k, b) in ways.withIndex()) {
                val there = MaskFrame(a).carried(listOf(l), MaskFrame(b)).single()
                val s = there.shape as MaskShape.Radial
                val o = b.output(s.cx.toDouble() * b.width, s.cy.toDouble() * b.height)
                assertEquals("$i to $k", 1.0 / 3, o[0] / b.outputWidth, 0.01)
                assertEquals("$i to $k", 0.25, o[1] / b.outputHeight, 0.01)
                assertEquals(s.rx, s.ry, 0f)
                assertEquals(s.cx, there.strokes[0].points[0], 1e-3f)
                if (i == k) assertEquals(l, there)
            }
        }
    }

    /** A tilted oval pasted onto a mirrored photo leans the other way, as the picture under it does. */
    @Test
    fun aTiltMirrorsWithThePhoto() {
        val oval = MaskLayer("o", "o", shape = MaskShape.Radial(0.4f, 0.5f, 0.2f, 0.05f, 30f, 0f))
        fun tilt(change: (DevelopParams) -> DevelopParams): Double {
            val s = MaskFrame(lens()).carried(listOf(oval), MaskFrame(lens(change = change))).single().shape as MaskShape.Radial
            // An oval is the same turned half round.
            return (s.angle.toDouble() + 360) % 180
        }
        assertEquals(150.0, tilt { it.copy(flipHorizontal = true) }, 0.5)
        assertEquals(150.0, tilt { it.copy(flipVertical = true) }, 0.5)
        assertEquals("a half turn, the same oval", 30.0, tilt { it.copy(flipHorizontal = true, flipVertical = true) }, 0.5)
    }

    @Test
    fun oneCopiedLayerComesOnTop() {
        val one = CopiedLayers(listOf(radial()), null, added = true)
        val old = MaskLayer("old", "old", shape = MaskShape.Brush)
        val out = one.pasted(listOf(old), null)
        assertEquals(listOf("old", "r"), out.map { it.name })
        assertNotEquals("an id of its own", "r", out[1].id)
        val full = List(Masks.MAX_LAYERS) { old.copy(id = "$it") }
        assertEquals("no more room", full, one.pasted(full, null))
        assertEquals(listOf("r"), CopiedLayers(listOf(radial()), null).pasted(full, null).map { it.id })
    }

    @Test
    fun theSourceStepsBackFromAGrowingSpot() {
        var s = RetouchDial.SIZE.set(HealSpots.sizeValue(0.05f), HealSpot(x = 0.9f, y = 0.5f, radius = 0.01f, source = listOf(0.925f, 0.5f)))
        assertEquals("the other side, clear of the spot", 0.79f, s.source!![0], 1e-3f)
        val once = s.source!!
        for (r in listOf(0.03f, 0.05f, 0.02f, 0.05f)) s = RetouchDial.SIZE.set(HealSpots.sizeValue(r), s)
        assertEquals("up and down doesn't walk it away", once[0], s.source!![0], 1e-4f)
        val far = HealSpot(x = 0.2f, y = 0.5f, radius = 0.01f, source = listOf(0.8f, 0.5f))
        assertEquals(listOf(0.8f, 0.5f), RetouchDial.SIZE.set(HealSpots.sizeValue(0.02f), far).source)
    }
}
