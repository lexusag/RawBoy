package app.rawboy.video

import app.rawboy.video.capture.SubjectFollower
import app.rawboy.track.SubjectTracker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

class SubjectFollowerTest {
    private val seen = ArrayList<Pair<Float, Float>>()
    private val focused = ArrayList<Pair<Float, Float>>()
    private val ended = ArrayList<SubjectFollower.End>()
    private var now = 10_000L
    private val follower = SubjectFollower(
        listener = object : SubjectFollower.Listener {
            override fun onSeen(sight: SubjectTracker.Sight) { seen += sight.x to sight.y }
            override fun onFocus(x: Float, y: Float) { focused += x to y }
            override fun onEnded(why: SubjectFollower.End) { ended += why }
        },
        executor = { it.run() },
        clock = { now },
        log = {},
    )

    private val background = Random(1).let { r -> ByteArray(W * H) { (90 + r.nextInt(12)).toByte() } }
    private val subject = Random(2).let { r -> ByteArray(SIDE * SIDE) { (30 + r.nextInt(200)).toByte() } }

    /** A 24 fps frame with the subject's middle at ([x], [y]) px, or without it. */
    private fun frame(x: Int?, y: Int = H / 2) {
        now += 42
        val f = background.copyOf()
        if (x != null) {
            for (j in 0 until SIDE) for (i in 0 until SIDE) {
                f[(y - SIDE / 2 + j) * W + x - SIDE / 2 + i] = subject[j * SIDE + i]
            }
        }
        follower.onLuma(W, H, f)
    }

    @Test
    fun followsAMovingSubjectAndRefocusesNowAndThen() {
        follower.start(90f / W, 0.5f)
        assertTrue(follower.following.value)
        for (x in 90..138 step 2) frame(x)
        assertEquals(138f / W, seen.last().first, 0.02f)
        assertEquals(138f / W, follower.spot.value!!.x, 0.02f)
        // The first copy starts it; then at most five moves a second.
        assertEquals(90f / W, focused.first().first, 1e-4f)
        assertTrue("${focused.size}", focused.size in 3..6)
        assertTrue(ended.isEmpty())
    }

    @Test
    fun aSubjectStandingStillIsFocusedOnce() {
        follower.start(0.5f, 0.5f)
        repeat(48) { frame(W / 2) }
        assertEquals(1, focused.size)
        assertEquals("the gimbal is told from the first copy on", 48, seen.size)
    }

    @Test
    fun aHiddenSubjectIsHeldThenLost() {
        follower.start(0.5f, 0.5f)
        repeat(12) { frame(W / 2) }
        val before = seen.size
        frame(null)
        frame(null)
        assertTrue(follower.spot.value!!.hidden)
        assertEquals("the gimbal isn't told about a guess", before, seen.size)
        repeat(24 * 20) { frame(null) }
        assertEquals(listOf(SubjectFollower.End.LOST), ended)
        assertFalse(follower.following.value)
        assertNull(follower.spot.value)
    }

    @Test
    fun aPlainSpotEndsAtOnce() {
        follower.start(0.5f, 0.5f)
        now += 42
        follower.onLuma(W, H, ByteArray(W * H) { 90 })
        assertEquals(listOf(SubjectFollower.End.TOO_PLAIN), ended)
        assertTrue(focused.isEmpty())
        assertFalse(follower.following.value)
    }

    @Test
    fun nothingComesAfterStop() {
        follower.start(0.5f, 0.5f)
        repeat(5) { frame(W / 2) }
        follower.stop()
        val before = seen.size
        repeat(5) { frame(W / 2) }
        assertEquals(before, seen.size)
        assertNull(follower.spot.value)
        assertTrue(ended.isEmpty())
    }

    companion object {
        private const val W = 180
        private const val H = 320
        private const val SIDE = 40
    }
}
