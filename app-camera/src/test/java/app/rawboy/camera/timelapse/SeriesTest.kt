package app.rawboy.camera.timelapse

import app.rawboy.develop.DevelopParams
import kotlin.math.log2
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the series editor and its exports keep and tell. */
class SeriesTest {
    /** The phone's middle grey is the scene's middle grey, and a lighter picture always means more light. */
    @Test
    fun lightBehindAPicture() {
        assertEquals(log2(0.18), SeriesLight.scene(0.5), 0.75)
        val steps = (0..50).map { SeriesLight.scene(it / 50.0) }
        assertTrue(steps.zipWithNext().all { (a, b) -> b >= a })
        fun grey(v: Int) = IntArray(64 * 48) { 0xff000000.toInt() or (v * 0x010101) }
        assertEquals(SeriesLight.scene(120 / 255.0), SeriesLight.of(grey(120), 64, 48)!!, 1e-3)
        // A lamp in a corner is no change of the light.
        val lamp = grey(120).also { p -> for (y in 0 until 8) for (x in 0 until 16) p[y * 64 + x] = -1 }
        assertEquals(SeriesLight.of(grey(120), 64, 48)!!, SeriesLight.of(lamp, 64, 48)!!, 1e-3)
        assertNull(SeriesLight.of(IntArray(64), 8, 8))
    }

    @Test
    fun stateComesBack() {
        val state = SeriesState(DevelopParams(exposure = 0.5f, contrast = 12f), "portra400")
        assertEquals(state, SeriesState.decode(state.encode(), DevelopParams()))
        assertNull(SeriesState.decode(SeriesState(DevelopParams()).encode(), DevelopParams()).look)
    }

    /** A file made with the same edits is only offered again; any change makes a new one. */
    @Test
    fun editsOfAFile() {
        val series = TimelapseManifest.Series(5, 100, IntervalFormat.entries.first())
        val made = SeriesExports.edits(series, "{}", 100)
        assertEquals(made, SeriesExports.edits(series.copy(), "{}", 100))
        for (other in listOf(
            SeriesExports.edits(series, "{\"look\":\"a\"}", 100), SeriesExports.edits(series, "{}", 101),
            SeriesExports.edits(series.copy(fps = series.fps + 1), "{}", 100), SeriesExports.edits(series.copy(trimStart = 0.1), "{}", 100),
        )) assertNotEquals(made, other)
    }

    @Test
    fun fileNames() {
        assertTrue(SeriesExports.shareName(0, SeriesExportKind.FINAL).matches(Regex("RawBoy timelapse \\d{4}-\\d\\d-\\d\\d \\d{4} 4K\\.mp4")))
        assertTrue(SeriesExports.shareName(0, SeriesExportKind.GIF).endsWith(".gif"))
    }

    @Test
    fun framesInUkrainian() {
        assertEquals("1 frame", IntervalText.frames(1, "en"))
        assertEquals("2 frames", IntervalText.frames(2, "en"))
        val uk = listOf(1, 2, 5, 11, 12, 21, 24, 111).map { IntervalText.frames(it, "uk") }
        assertEquals(listOf("1 кадр", "2 кадри", "5 кадрів", "11 кадрів", "12 кадрів", "21 кадр", "24 кадри", "111 кадрів"), uk)
    }
}
