package app.rawboy.retouch

import app.rawboy.develop.FaceBox
import app.rawboy.develop.FacePlace
import app.rawboy.gl.PixelRect
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The cut, shares and outlines Camera's face masks are made of, and what Eyes & teeth do in them. Ports iOS `FaceMasksTests` and `EyeRetouchTests`. */
class FacePartsTest {
    private fun box(x: Double, y: Double = 0.4, side: Double = 0.1) = FaceBox(x, y, side, side)

    private fun pixels(w: Int, h: Int, colour: (Int, Int) -> FloatArray): FacePixels {
        val rgb = FloatArray(w * h * 3)
        for (y in 0 until h) for (x in 0 until w) colour(x, y).copyInto(rgb, (y * w + x) * 3)
        return FacePixels(w, h, rgb)
    }

    // ---- The cut ----

    @Test
    fun theCutStaysInsideAndSquare() {
        for (b in listOf(box(0.0, 0.0), box(0.9, 0.9), box(0.2, 0.1, 0.8), box(0.3, 0.3, 0.02))) {
            val r = FaceCrop.square(FacePlace(b), 2000, 1000)
            assertEquals(r.width, r.height)
            assertTrue("$r", r.x >= 0 && r.y >= 0 && r.x + r.width <= 2000 && r.y + r.height <= 1000)
            // A face off the centre is still in its cut.
            assertTrue(b.midX * 2000 in r.x.toDouble()..(r.x + r.width).toDouble())
        }
    }

    @Test
    fun theCutKeepsPlaceAndBrightness() {
        // Red grows to the right, green downwards.
        val image = pixels(60, 40) { x, y -> floatArrayOf(x / 64f, y / 64f, 0.5f) }.image(120, 80)
        for (side in listOf(10, 20, 50)) {
            val c = FaceCrop.cut(image, PixelRect(20, 10, 20, 20), side, side).rgb
            val half = side / 2
            fun mid(k: Int) = (c[((half - 1) * side + half - 1) * 3 + k] + c[(half * side + half) * 3 + k]) / 2
            assertEquals(29.5f / 64, mid(0), 0.004f)
            assertEquals(19.5f / 64, mid(1), 0.004f)
            for (i in 2 until c.size step 3) assertEquals(0.5f, c[i], 0.002f)
        }
    }

    @Test
    fun turns() {
        // 1 2 / 3 4 a quarter clockwise is 3 1 / 4 2.
        assertArrayEquals(floatArrayOf(3f, 1f, 4f, 2f), FaceCrop.turned(floatArrayOf(1f, 2f, 3f, 4f), 2, 1), 0f)
        val v = FloatArray(27) { it.toFloat() }
        for (n in 0 until 4) {
            assertArrayEquals(v, FaceCrop.turned(FaceCrop.turned(v, 3, n, 3), 3, (4 - n) % 4, 3), 0f)
            // The mark in the top left cell goes where the point in it goes.
            val map = FaceCrop.turned(floatArrayOf(1f, 0f, 0f, 0f), 2, n)
            val p = FaceCrop.turnedPoints(floatArrayOf(0.25f, 0.25f), n)
            assertEquals(1f, map[(if (p[1] > 0.5f) 2 else 0) + (if (p[0] > 0.5f) 1 else 0)])
            // And the top of the head goes where `up` points.
            val top = FaceCrop.turnedPoints(floatArrayOf(0.5f, 0f), n)
            val up = FacePlace(box(0.0), n)
            assertEquals(up.upX, (top[0] - 0.5) * 2, 1e-6)
            assertEquals(up.upY, (top[1] - 0.5) * 2, 1e-6)
        }
    }

    // ---- Whose skin ----

    @Test
    fun skinBelongsToOneFace() {
        val a = FacePlace(FaceBox(100.0, 100.0, 100.0, 100.0))
        val b = FacePlace(FaceBox(190.0, 110.0, 100.0, 100.0))
        assertEquals(1f, FaceParts.share(150.0, 150.0, a, listOf(b)))
        assertEquals(0f, FaceParts.share(150.0, 150.0, b, listOf(a)))
        for (x in 150..240 step 3) {
            assertEquals(1f, FaceParts.share(x.toDouble(), 150.0, a, listOf(b)) + FaceParts.share(x.toDouble(), 150.0, b, listOf(a)), 1e-4f)
        }
        assertEquals(0f, FaceParts.share(150.0, 400.0, a, emptyList()))
    }

    // ---- Outlines ----

    private val whole = PixelRect(0, 0, 200, 200)
    private val skin = floatArrayOf(0.4f, 0.25f, 0.18f)
    private val cheeks = MaskPatch(whole, 4, 4, FloatArray(16) { 1f })

    /** A face of 100 px around (100, 100) in a 200 px picture: only the points the masks use are where they belong. */
    private fun mesh(eye: Float, mouth: Float): FloatArray {
        val m = FloatArray(478 * 2) { 100f }
        fun put(i: Int, x: Float, y: Float) {
            m[i * 2] = x
            m[i * 2 + 1] = y
        }
        fun ring(indices: IntArray, cx: Float, cy: Float, rx: Float, ry: Float) = indices.forEachIndexed { k, i ->
            val t = PI - 2 * PI * k / indices.size // from the left corner, below first
            put(i, cx + rx * cos(t).toFloat(), cy + ry * sin(t).toFloat())
        }
        ring(FaceParts.RIGHT_EYE, 75f, 85f, 12f, eye)
        ring(FaceParts.LEFT_EYE, 125f, 85f, 12f, eye)
        ring(FaceParts.INNER_LIPS, 100f, 130f, 20f, mouth)
        // The other way round: found by place, not by number.
        for ((iris, x) in FaceParts.IRISES.zip(listOf(125f, 75f))) {
            put(iris[0], x, 85f)
            listOf(5f to 0f, 0f to 5f, -5f to 0f, 0f to -5f).forEachIndexed { k, d -> put(iris[k + 1], x + d.first, 85 + d.second) }
        }
        return m
    }

    /** Skin all over, white in the eyes and behind the lips. */
    private val picture = pixels(200, 200) { _, y -> if (y in 75..95 || y in 120..140) floatArrayOf(0.6f, 0.6f, 0.55f) else skin }.image(400, 400)

    private fun at(p: MaskPatch, x: Double, y: Double): Float {
        val i = ((x - p.rect.x) / p.rect.width * p.width).toInt()
        val j = ((y - p.rect.y) / p.rect.height * p.height).toInt()
        return if (x < p.rect.x || y < p.rect.y || i >= p.width || j >= p.height) 0f else p.data[j * p.width + i]
    }

    @Test
    fun eyesAndTeeth() {
        val m = mesh(6f, 6f)
        val eyes = FaceParts.eyes(m, picture, cheeks, skin)
        assertEquals(2, eyes.size)
        for ((eye, x) in eyes.zip(listOf(75.0, 125.0))) {
            assertTrue(at(eye.iris, x, 85.0) > 0.98f)
            assertEquals(0f, at(eye.whites, x, 85.0))
            assertTrue(at(eye.whites, x - 8, 85.0) > 0.78f)
            assertTrue(at(eye.whites, x + 8, 85.0) > 0.78f)
            assertEquals("outside the lids", 0f, at(eye.whites, x + 8, 91.0))
            assertEquals(0f, at(eye.iris, x + 8, 85.0))
        }
        val teeth = FaceParts.teeth(m, picture, skin)!!
        assertTrue(at(teeth, 100.0, 130.0) > 0.78f)
        assertEquals(0f, at(teeth, 100.0, 138.0))
    }

    @Test
    fun closedEyesAndMouthHaveNoMask() {
        val m = mesh(1f, 0.8f)
        assertTrue(FaceParts.eyes(m, picture, cheeks, skin).isEmpty())
        assertNull(FaceParts.teeth(m, picture, skin))
        assertTrue(FaceParts.eyes(FloatArray(0), picture, cheeks, skin).isEmpty())
    }

    @Test
    fun sunglassesHideTheEyes() {
        // No skin in the picture's second quarter from the top, where the eyes and the lenses are.
        val glasses = MaskPatch(whole, 4, 4, FloatArray(16) { if (it in 4 until 8) 0f else 1f })
        assertTrue(FaceParts.eyes(mesh(6f, 6f), picture, glasses, skin).isEmpty())
    }

    @Test
    fun noTeethInAnOpenDarkMouth() {
        val dark = pixels(200, 200) { _, _ -> floatArrayOf(0.01f, 0.01f, 0.01f) }.image(200, 200)
        assertNull(FaceParts.teeth(mesh(6f, 8f), dark, skin))
    }

    /** Dark hairs over the lower face are no skin; the same face shaved, or half in shadow, keeps all of it. */
    @Test
    fun aBeardIsNoSkin() {
        val side = 300
        val m = FloatArray(478 * 2) { 150f }
        for ((i, x, y) in listOf(
            Triple(234, 60, 140), Triple(454, 240, 140), Triple(10, 150, 50), Triple(152, 150, 270),
            Triple(9, 150, 110), Triple(33, 100, 125), Triple(263, 200, 125), Triple(2, 150, 180),
        )) {
            m[i * 2] = x.toFloat()
            m[i * 2 + 1] = y.toFloat()
        }
        val mask = FloatArray(side * side) { if (hypot(it % side - 150f, (it / side - 160) * 0.85f) < 92) 0.94f else 0f }
        fun cut(light: (Int, Int) -> Float): FacePixels {
            var seed = 7
            return pixels(side, side) { x, y ->
                seed = seed * 1_664_525 + 1_013_904_223
                val v = light(x, y) * (1 + 0.04f * ((seed ushr 16) / 65535f - 0.5f))
                floatArrayOf(0.3f * v, 0.2f * v, 0.15f * v)
            }
        }
        assertNull(FaceParts.beard(mask, cut { _, _ -> 1f }, m))
        assertNull("a shadow", FaceParts.beard(mask, cut { x, _ -> if (x < 150) 1f else 0.25f }, m))
        assertNull("a profile", FaceParts.beard(mask, cut { _, _ -> 1f }, FloatArray(0)))
        val hair = FaceParts.beard(mask, cut { x, y -> if (y > 200 && (x + y / 3) % 4 < 2) 0.2f else 1f }, m)!!
        assertTrue(hair[235 * side + 150] > 0.9f)
        assertEquals("the forehead", 0f, hair[90 * side + 150])
        assertEquals("a cheek", 0f, hair[150 * side + 110])
    }

    @Test
    fun aDarkStageDoesntBurnTheFaceOut() {
        val face = FaceBox(30.0, 30.0, 40.0, 40.0)
        fun cut(ground: Float) = pixels(100, 100) { x, y -> FloatArray(3) { if (x in 30 until 70 && y in 30 until 70) 0.4f else ground } }
        assertArrayEquals(cut(0.3f).rgb, FaceParts.balanced(cut(0.3f), face).rgb, 0f)
        val lifted = FaceParts.balanced(cut(0.001f), face)
        assertEquals(0.1f, lifted.light(0), 0.001f)
        assertEquals(0.4f, lifted.light(50 * 100 + 50), 0.001f)
    }

    // ---- For the engine's skin tools ----

    @Test
    fun theEnginesMaskIsOneFaceOverItsCut() {
        val points = FloatArray(956) { if (it % 2 == 0) 50f else 25f }
        points[0] = 75f
        points[1] = 75f
        val patch = MaskPatch(PixelRect(50, 25, 25, 50), 2, 2, floatArrayOf(1f, 0f, 0f, 1f))
        val m = FaceMasks(1, patch, emptyList(), null, points, floatArrayOf(1f, 1f, 1f), 5f, 300f).engineMask()
        assertTrue(m.hasSkin)
        assertArrayEquals(floatArrayOf(1f, 0f, 0f, 1f), m.toFloatArray(), 0f)
        assertArrayEquals(floatArrayOf(1f, 1f, 0f, 0f), m.meshes[0].copyOf(4), 1e-6f)
        assertEquals(1, m.faces.size)
    }

    @Test
    fun theSkinUnderTheFinger() {
        val n = 64
        val face = FloatArray(n * n) { i -> if (i / n in 20 until 40 && (i % n in 10 until 30 || i % n in 40 until 50)) 0.9f else 0f }
        assertEquals(FaceBox(10.0, 20.0, 20.0, 20.0), FaceWork.blob(face, n, 15, 25))
        assertNull(FaceWork.blob(face, n, 2, 2))
        assertNull("skin all over is no face", FaceWork.blob(FloatArray(n * n) { 1f }, n, 5, 5))
    }

    // ---- Eyes & teeth ----

    private val small = PixelRect(0, 0, 40, 40)
    private fun patch(on: (Int) -> Boolean) = MaskPatch(small, 40, 40, FloatArray(1600) { if (on(it % 40)) 1f else 0f })
    private fun plain(r: Float, g: Float, b: Float) = pixels(40, 40) { _, _ -> floatArrayOf(r, g, b) }.image(40, 40)
    private val eye = EyeMasks(patch { it < 10 }, patch { it >= 20 })

    @Test
    fun zeroIsNothing() {
        assertNull(EyeRetouch.gains(eye, plain(0.2f, 0.15f, 0.1f), floatArrayOf(1f, 1f, 1f), 0f, 0f, 0f, 0f))
        assertNull(EyeRetouch.teeth(eye.whites, plain(1f, 1f, 1f), floatArrayOf(1f, 1f, 1f), 0f))
    }

    @Test
    fun whitesPalerIrisLighterInTheirPlace() {
        val tone = floatArrayOf(0.3f, 0.2f, 0.15f)
        val g = EyeRetouch.gains(eye, plain(0.3f, 0.2f, 0.15f), tone, whites = 1f, light = 1f, colour = 0f, sharp = 0f)!!.data
        fun gain(x: Int) = g.copyOfRange(x * 3, x * 3 + 3)
        val white = gain(5)
        val iris = gain(30)
        assertTrue("less red", white[0] < white[1])
        assertTrue(white[2] > white[1])
        assertTrue(iris[1] > 0.4f)
        assertEquals("light alone keeps the colour", iris[0], iris[2], 0.01f)
        assertArrayEquals(FloatArray(3), gain(15), 0f)
        // Whites much lighter than the skin get no more light.
        val lit = EyeRetouch.gains(eye, plain(1.2f, 0.8f, 0.6f), tone, whites = 1f, light = 0f, colour = 0f, sharp = 0f)!!.data
        assertTrue(lit[5 * 3 + 1] < white[1])
    }

    // ---- The map ----

    /** Where two faces meet the stronger gain counts, not the sum; an eye lies on its face's gains. */
    @Test
    fun gainsOnTheMap() {
        val out = ByteBuffer.allocateDirect(8 * 8 * 4 * 2).order(ByteOrder.nativeOrder()).asShortBuffer()
        fun put(rect: PixelRect, v: Float, adds: Boolean) = FaceWork.put(out, 8, 8, rect, 2, 2, PixelRect(0, 0, 2, 2), adds) { _, _ -> v }
        fun at(x: Int, y: Int) = PortraitRetouch.halfToFloat(out.get((y * 8 + x) * 4 + 1))
        put(PixelRect(0, 0, 4, 4), 0.5f, false)
        put(PixelRect(2, 0, 4, 4), -0.75f, false)
        assertEquals(0.5f, at(1, 1), 0.001f)
        assertEquals(-0.75f, at(3, 1), 0.001f)
        assertEquals(0f, at(7, 7))
        put(PixelRect(2, 0, 4, 4), 0.1f, false)
        assertEquals("the weaker one changes nothing", -0.75f, at(3, 1), 0.001f)
        put(PixelRect(0, 0, 4, 4), -0.25f, true)
        assertEquals(0.25f, at(1, 1), 0.001f)
        assertTrue(abs(at(3, 1) + 1f) < 0.001f)
    }
}
