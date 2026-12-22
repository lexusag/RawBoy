package app.rawboy.camera.gimbal

import app.rawboy.camera.gimbal.GimbalFollow.Directions
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs

class GimbalFollowTest {
    /**
     * A gimbal and a subject: commands turn the camera 100 ms later, the picture (30 a second) reaches the follower
     * 70 ms after it was taken. [panSign], [tiltSign]: which way this gimbal turns.
     */
    private inner class Scene(
        val follow: GimbalFollow, val panSign: Float = 1f, val tiltSign: Float = 1f, val front: Boolean = false,
        val stick: (Float) -> Float = { 0f }, val subject: (Float) -> Pair<Float, Float>,
    ) {
        var yaw = 0f
        var pitch = 0f
        val offCentre = ArrayList<Pair<Float, Float>>()
        val commands = ArrayList<Float>()

        fun run(seconds: Float, seenUntil: Float = seconds, from: Long = 10) {
            val step = 0.01f
            val start = from * 1_000_000_000L
            val asked = ArrayDeque<Triple<Float, Float, Float>>()
            val frames = ArrayDeque<Triple<Float, Float, Float>>()
            var speed = 0f to 0f
            for (i in 0 until (seconds / step).toInt()) {
                val t = i * step
                val now = start + (t * 1e9).toLong()
                while (asked.isNotEmpty() && asked.first().first <= t) asked.removeFirst().let { speed = it.second to it.third }
                yaw += speed.first * panSign * step
                pitch += speed.second * tiltSign * step
                val (sx, sy) = subject(t)
                // The selfie camera looks the other way: the viewer's right is its left, its tilt is upside down.
                val view = if (front) -1f else 1f
                val right = sx - view * yaw
                val up = sy - view * pitch
                offCentre += right to up
                if (i % 3 == 0 && t < seenUntil) frames.addLast(Triple(t, right, up))
                while (frames.isNotEmpty() && frames.first().first + 0.07f <= t) {
                    val (at, r, u) = frames.removeFirst()
                    if (abs(r) < 33f && abs(u) < 26f) follow.see(ViewAngles(r, u, 33f, 26f), start + (at * 1e9).toLong(), front, 0)
                }
                if (i % 4 == 0) {
                    val (y, p) = follow.speed(now, stick(t))
                    commands += y
                    asked.addLast(Triple(t + 0.1f, y, p))
                }
            }
        }

        fun worstAfter(seconds: Float) = offCentre.drop((seconds * 100).toInt()).maxOf { maxOf(abs(it.first), abs(it.second)) }
    }

    private val known = Directions(panKnown = true, tiltKnown = true)

    @Test
    fun aStillSubjectNearTheMiddleDoesNotStirTheGimbal() {
        val s = Scene(GimbalFollow(known)) { t -> 5f + 0.5f * kotlin.math.sin(t * 5) to -4f }
        s.run(5f)
        assertTrue(s.commands.all { abs(it) < 1.5f })
        assertTrue(abs(s.yaw) < 1f)
    }

    @Test
    fun aWalkingSubjectIsHeld() {
        val s = Scene(GimbalFollow(known)) { t -> 15f * t to 0f }
        s.run(8f)
        assertTrue("off by ${s.worstAfter(2f)}", s.worstAfter(2f) < 5f)
        // Settled: no swinging to and fro.
        val end = s.offCentre.takeLast(200).map { it.first }
        assertTrue("swings ${end.max() - end.min()}", end.max() - end.min() < 1f)
    }

    @Test
    fun aSubjectThatStopsIsNotOvershot() {
        val s = Scene(GimbalFollow(known)) { t -> (if (t < 3f) 30f * t else 90f) to 0f }
        s.run(6f)
        assertTrue("off by ${s.worstAfter(0f)}", s.worstAfter(0f) < 14f)
        assertTrue("off by ${s.worstAfter(4.5f)}", s.worstAfter(4.5f) < 3f)
    }

    @Test
    fun anEdgeSubjectIsBroughtInAndDirectionsAreLearned() {
        val follow = GimbalFollow()
        val s = Scene(follow) { 32f to 25f }
        s.run(6f)
        assertTrue(s.offCentre.last().first < 33f * GimbalFollow.EDGE + 2f)
        assertTrue(s.offCentre.last().second < 26f * GimbalFollow.EDGE + 2f)
        Scene(follow) { t -> 10f * t to 6f * t }.run(6f, from = 20)
        assertEquals(known, follow.directions)
    }

    @Test
    fun reversedAxesAreFoundOut() {
        for ((pan, tilt) in listOf(-1f to 1f, 1f to -1f, -1f to -1f)) {
            val follow = GimbalFollow()
            val s = Scene(follow, panSign = pan, tiltSign = tilt) { t -> 8f * minOf(t, 6f) to -6f * minOf(t, 6f) }
            s.run(12f)
            assertEquals(Directions(pan < 0, tilt < 0, true, true), follow.directions)
            assertTrue("off by ${s.worstAfter(10f)}", s.worstAfter(10f) < 4f)
        }
    }

    /** On the phone the pan flipped six times in 20 s: someone walking faster than the first slow turns. */
    @Test
    fun aWalkingSubjectDoesNotConfuseTheDirections() {
        for (sign in listOf(1f, -1f)) for (speed in listOf(-20f, -10f, 10f, 20f)) {
            val follow = GimbalFollow()
            val s = Scene(follow, panSign = sign) { t -> -speed / 2 + speed * t + 0.4f * kotlin.math.sin(t * 9) to 0f }
            s.run(6f)
            assertEquals("$sign $speed", Directions(sign < 0, false, true, true), follow.directions)
            assertTrue("$sign $speed: off by ${s.worstAfter(4f)}", s.worstAfter(4f) < 33f * GimbalFollow.EDGE + 4f)
        }
    }

    @Test
    fun aFastSubjectDoesNotUnlearnTheDirections() {
        val follow = GimbalFollow(known)
        Scene(follow) { t -> 45f * t to 0f }.run(3f)
        assertEquals(known, follow.directions)
    }

    @Test
    fun theSelfieCameraIsTurnedTheOtherWay() {
        val s = Scene(GimbalFollow(known), front = true) { t -> 15f * t to 5f * t }
        s.run(5f)
        assertTrue("off by ${s.worstAfter(2f)}", s.worstAfter(2f) < 5f)
        assertTrue(s.yaw < 0f && s.pitch < 0f)
    }

    @Test
    fun aLostSubjectStopsTheGimbal() {
        val s = Scene(GimbalFollow(known)) { t -> 20f * t to 0f }
        s.run(5f, seenUntil = 3f)
        assertEquals(0f, s.commands.last(), 0f)
        assertTrue(s.commands[70] > 10f)
    }

    @Test
    fun theStickMovesTheSubjectInThePicture() {
        val s = Scene(GimbalFollow(known), stick = { if (it in 1f..2f) 1f else 0f }) { 0f to 0f }
        s.run(4f)
        // Stick right pans right, so the subject goes left.
        assertTrue("at ${s.offCentre.last().first}", s.offCentre.last().first in -17f..-10f)
    }

    @Test
    fun anglesFollowHowThePhoneIsHeld() {
        val upright = ViewAngles.of(1f, 0.5f, 0.5f, 0.7f, 0)
        assertEquals(26.57f, upright.right, 0.01f)
        assertEquals(0f, upright.up, 0.01f)
        // Turned clockwise, the phone's top points right and its right side down.
        val clockwise = ViewAngles.of(1f, 0f, 0.5f, 0.7f, 90)
        assertEquals(34.99f, clockwise.right, 0.01f)
        assertEquals(-26.57f, clockwise.up, 0.01f)
        assertEquals(34.99f, clockwise.halfWidth, 0.01f)
        val anticlockwise = ViewAngles.of(1f, 0f, 0.5f, 0.7f, 270)
        assertEquals(-34.99f, anticlockwise.right, 0.01f)
        assertEquals(26.57f, anticlockwise.up, 0.01f)
        assertFalse(ViewAngles.of(1f, 0f, 0.5f, 0.7f, 180).right > 0f)
    }

    @Test
    fun zoomNarrowsTheView() {
        val (w, h) = ViewAngles.tangents(3000, 4000, 5000f, 24f, 1f)
        assertEquals(43.27f / 2 / 24 * 0.6f, w, 1e-4f)
        assertEquals(43.27f / 2 / 24 * 0.8f, h, 1e-4f)
        assertEquals(w / 2, ViewAngles.tangents(3000, 4000, 5000f, 24f, 2f).first, 1e-4f)
    }
}
