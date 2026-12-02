package app.rawboy.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class WhiteEaseTest {
    @Test
    fun firstReadingIsTakenAtOnce() {
        assertEquals(4000f to 5f, CameraViewModel.easedWhite(null, 4000f to 5f, 300, 1.5f))
    }

    @Test
    fun movesPartWayAndTheSamePaceAtAnyUpdateRate() {
        val (k, _) = CameraViewModel.easedWhite(6500f to 0f, 3000f to 0f, 300, 1.5f)
        assertTrue(k < 6500f && k > 5800f)
        var a = 6500f to 0f
        repeat(10) { a = CameraViewModel.easedWhite(a, 3000f to 0f, 100, 1.5f) }
        val b = CameraViewModel.easedWhite(6500f to 0f, 3000f to 0f, 1000, 1.5f)
        assertEquals(b.first.toDouble(), a.first.toDouble(), 20.0)
    }
}
