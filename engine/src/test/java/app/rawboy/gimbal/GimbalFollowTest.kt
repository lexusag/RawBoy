package app.rawboy.gimbal

import app.rawboy.gimbal.GimbalFollow.Directions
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
        val stick: (Float) -> Float = { 0f }, val changes: List<Float> = emptyList(), val stopsAt: Float = -1f, val lowest: Float = -1e9f, val feels: Boolean = false, val subject: (Float) -> Pair<Float, Float>,
    ) {
        var yaw = 0f
        var pitch = 0f
        val offCentre = ArrayList<Pair<Float, Float>>()
        val commands = ArrayList<Float>()
        val tilts = ArrayList<Float>()

        fun run(seconds: Float, seenUntil: Float = seconds, from: Long = 10) {
            val step = 0.01f
            val start = from * 1_000_000_000L
            val asked = ArrayDeque<Triple<Float, Float, Float>>()
            val frames = ArrayDeque<Triple<Float, Float, Float>>()
            var speed = 0f to 0f
            val due = ArrayDeque(changes)
            for (i in 0 until (seconds / step).toInt()) {
                val t = i * step
                val now = start + (t * 1e9).toLong()
                while (asked.isNotEmpty() && asked.first().first <= t) asked.removeFirst().let { speed = it.second to it.third }
                val before = yaw to pitch
                pitch = (pitch + speed.second * tiltSign * step).coerceAtLeast(lowest)
                yaw += speed.first * panSign * step
                if (feels) follow.felt((pitch - before.second) / step, (yaw - before.first) / step, 0f, now)
                val (sx, sy) = subject(t)
                // The selfie camera looks the other way: the viewer's right is its left, its tilt is upside down.
                val view = if (front) -1f else 1f
                val right = sx - view * yaw
                val up = sy - view * pitch
                offCentre += right to up
                if (i % 3 == 0 && t < seenUntil) frames.addLast(Triple(t, right, up))
                while (frames.isNotEmpty() && frames.first().first + 0.07f <= t) {
                    val (at, r, u) = frames.removeFirst()
                    if (abs(r) < 33f && abs(u) < 26f && (stopsAt < 0f || at !in stopsAt..stopsAt + 0.3f)) {
                        val changed = due.isNotEmpty() && at >= due.first()
                        if (changed) due.removeFirst()
                        follow.see(ViewAngles(r, u, 33f, 26f), start + (at * 1e9).toLong(), front, 0, changed)
                    }
                }
                if (stopsAt >= 0f && i == (stopsAt / step).toInt()) follow.stop()
                if (i % 4 == 0) {
                    val (y, p) = follow.speed(now, stick(t))
                    commands += y
                    tilts += p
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

    /** The largest change of the commanded speed in a tenth of a second. */
    private fun Scene.jerk() = commands.windowed(4) { it.max() - it.min() }.max()

    @Test
    fun anotherSubjectIsGlidedTo() {
        val s = Scene(GimbalFollow(known), changes = listOf(2f)) { t -> (if (t < 2f) 0f else 25f) to (if (t < 2f) 0f else 10f) }
        s.run(6f)
        assertTrue("jerk ${s.jerk()}", s.jerk() < 9f)
        assertTrue("fastest ${s.commands.max()}", s.commands.max() < 40f)
        // It comes to where the first one was, without being overshot.
        assertEquals(0f, s.offCentre.last().first, 2f)
        assertEquals(0f, s.offCentre.last().second, 2f)
        assertTrue(s.offCentre.minOf { it.first } > -2f)
    }

    @Test
    fun aChangeWhileWalkingAndAnotherOneDuringTheGlideStaySmooth() {
        val s = Scene(GimbalFollow(known), changes = listOf(3f, 3.5f)) { t ->
            (if (t < 3f) 12f * t else if (t < 3.5f) 12f * t - 20f else 12f * t - 8f) to 0f
        }
        s.run(8f)
        assertTrue("jerk ${s.jerk()}", s.jerk() < 14f)
        assertTrue("off by ${s.worstAfter(6.5f)}", s.worstAfter(6.5f) < 5f)
    }

    /** On the phone: the head found halfway through the glide, a little beside the tap, made the gimbal stop and start again. */
    @Test
    fun correctionsHalfwayDoNotInterruptTheGlide() {
        for (at in listOf(2.3f, 2.6f, 2.9f, 3.2f)) for (by in listOf(-3f, 1f, 3f)) {
            val s = Scene(GimbalFollow(known), changes = listOf(2f, at)) { t -> (if (t < 2f) 0f else if (t < at) 25f else 25f + by) to 0f }
            s.run(7f)
            val v = s.commands
            val top = v.indexOf(v.max())
            // One rise and one fall; a place it has just gone past takes a little way back.
            val rises = (0 until top).maxOf { i -> v.subList(0, i + 1).max() - v[i] }
            val falls = (top until v.size).maxOf { i -> v[i] - v.subList(top, i + 1).min().coerceAtLeast(0f) }
            assertTrue("$at $by: dips $rises $falls", rises < 3f && falls < 3f)
            assertTrue("$at $by: ${v.min()} to ${v.max()}", v.max() < 36f && v.min() > -8f)
            assertTrue("$at $by: jerk ${s.jerk()}", s.jerk() < 9f)
            assertEquals("$at $by", 0f, s.offCentre.last().first, 2f)
        }
    }

    @Test
    fun aDoubleTapOnAnotherSubjectBringsItToTheOldPlace() {
        val s = Scene(GimbalFollow(known), changes = listOf(2.31f), stopsAt = 2f) { t -> (if (t < 2f) -8f else 18f) to 0f }
        s.run(6f)
        assertEquals(-8f, s.offCentre.last().first, 2f)
        assertTrue("jerk ${s.jerk()}", s.jerk() < 9f)
    }

    @Test
    fun aSubjectBackFromOutOfSightIsGlidedTo() {
        val follow = GimbalFollow(known)
        val s = Scene(follow, stopsAt = -1f) { t -> (if (t < 2f) 0f else if (t < 4f) 90f else 24f) to 0f }
        s.run(8f)
        assertTrue("jerk ${s.jerk()}", s.jerk() < 9f)
        assertEquals(0f, s.offCentre.last().first, 2f)
    }

    /** On the phone: a spot on a text whose lines moved, taken for a subject starting and stopping at 20 degrees a second. */
    @Test
    fun aSpotThatHopsBetweenLinesIsNotChased() {
        val s = Scene(GimbalFollow(known)) { t -> 0f to (if ((t * 2.5f).toInt() % 2 == 0) 0f else 2f) }
        s.run(8f)
        assertTrue("up to ${s.tilts.maxOf { abs(it) }}", s.tilts.all { abs(it) < 5f })
    }

    /** On the phone: a spot on a screen's edge slid along it, the gimbal turned after it at up to 60 degrees a second. */
    @Test
    fun anAxisThePictureDoesNotTellStaysStill() {
        val follow = GimbalFollow(known)
        val turns = ArrayList<Pair<Float, Float>>()
        val start = 10_000_000_000L
        for (i in 0 until 150) {
            val at = start + i * 33_000_000L
            // Held for 3 s; then the picture tells its height again.
            val sure = i > 90
            val up = if (sure) 9f else 14f * kotlin.math.sin(i * 0.2f)
            follow.see(ViewAngles(0.1f * i, up, 33f, 26f, upSure = sure), at, false, 0)
            turns += follow.speed(at + 70_000_000L)
        }
        assertTrue(turns.take(90).all { it.second == 0f })
        assertTrue("the other one follows", turns[80].first > 1f)
        // No swing over to it.
        assertTrue("${turns.map { it.second }}", turns.map { it.second }.zipWithNext().all { (a, b) -> abs(a - b) < 5f })
        assertTrue(turns.drop(95).any { it.second > 1f })
    }

    @Test
    fun whateverSwingsIsSlowedDown() {
        val s = Scene(GimbalFollow(known)) { t -> 14f * kotlin.math.sin(t * 4.5f) to 0f }
        s.run(9f)
        val calm = s.commands.drop(100)
        assertTrue("up to ${calm.maxOf { abs(it) }}", calm.all { abs(it) <= 8.1f })
    }

    /** On the phone: at the end of its reach it was told to tilt on at 60 degrees a second for 23 s. */
    @Test
    fun atTheEndOfItsReachItStopsPushing() {
        // The subject goes 25 degrees below where the gimbal can point, then comes back up.
        val s = Scene(GimbalFollow(known), lowest = -10f, feels = true) { t -> 0f to (if (t < 8f) maxOf(-25f, -20f * t) else -25f + 10f * (t - 8f)) }
        s.run(14f)
        val stuck = s.tilts.subList(3 * 25, 8 * 25)
        assertTrue("$stuck", stuck.count { abs(it) > 1f } < 40)
        assertTrue(stuck.all { abs(it) < 45f })
        assertEquals("follows again on the way back", 0f, s.offCentre.last().second, 5f)
    }

    /** A subject that stays below its reach: it is tried again now and then, slowly, and less and less often. */
    @Test
    fun outOfReachItIsTriedSlowlyAndSeldom() {
        val s = Scene(GimbalFollow(known), lowest = -10f, feels = true) { t -> 0f to maxOf(-25f, -20f * t) }
        s.run(40f)
        val later = s.tilts.drop(4 * 25)
        assertTrue("up to ${later.maxOf { abs(it) }}", later.all { abs(it) <= 12.1f })
        assertTrue("${later.count { abs(it) > 1f }} commands", later.count { abs(it) > 1f } < 100)
    }

    @Test
    fun turningThePhoneTurnsWhatIsSure() {
        val a = ViewAngles.of(0.3f, 0.3f, 0.5f, 0.7f, 90, sureX = true, sureY = false)
        assertTrue(!a.rightSure && a.upSure)
        val b = ViewAngles.of(0.3f, 0.3f, 0.5f, 0.7f, 0, sureX = true, sureY = false)
        assertTrue(b.rightSure && !b.upSure)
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
