package app.rawboy.video

import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.ui.FrameGuide
import app.rawboy.video.ui.VideoUiHelpers
import org.junit.Assert.assertEquals
import org.junit.Test

class VideoUiHelpersTest {

    @Test
    fun unrotateTapPoint_matchesTurnProgramInverse() {
        val (x0, y0) = VideoUiHelpers.unrotateTapPoint(0.25f, 0.75f, displayTurns = 0)
        assertEquals(0.25f, x0, 1e-5f)
        assertEquals(0.75f, y0, 1e-5f)

        // Turn 1 (90° CW): screen top-right (1, 0) corresponds to upright top-left (0, 0).
        val (x1, y1) = VideoUiHelpers.unrotateTapPoint(1f, 0f, displayTurns = 1)
        assertEquals(0f, x1, 1e-5f)
        assertEquals(0f, y1, 1e-5f)

        // Turn 2 (180°): screen bottom-right (1, 1) corresponds to upright top-left (0, 0).
        val (x2, y2) = VideoUiHelpers.unrotateTapPoint(1f, 1f, displayTurns = 2)
        assertEquals(0f, x2, 1e-5f)
        assertEquals(0f, y2, 1e-5f)

        // Turn 3 (90° CCW, normal landscape ROTATION_90): screen bottom-left (0, 1) -> upright top-left (0, 0).
        val (x3, y3) = VideoUiHelpers.unrotateTapPoint(0f, 1f, displayTurns = 3)
        assertEquals(0f, x3, 1e-5f)
        assertEquals(0f, y3, 1e-5f)

        // Center stays centered for every rotation.
        for (turns in -2..5) {
            val (cx, cy) = VideoUiHelpers.unrotateTapPoint(0.5f, 0.5f, turns)
            assertEquals(0.5f, cx, 1e-5f)
            assertEquals(0.5f, cy, 1e-5f)
        }
    }

    @Test
    fun formatTimecode_handles24And30Fps() {
        assertEquals("00:00:00", VideoUiHelpers.formatTimecode(0, 24))
        assertEquals("00:00:23", VideoUiHelpers.formatTimecode(23, 24))
        assertEquals("00:01:00", VideoUiHelpers.formatTimecode(24, 24))
        assertEquals("01:02:05", VideoUiHelpers.formatTimecode((62 * 24) + 5, 24))
        assertEquals("00:01:15", VideoUiHelpers.formatTimecode(45, 30))
        assertEquals("00:00:00", VideoUiHelpers.formatTimecode(-5, 24))
    }

    @Test
    fun formatSummary_includesOptionalBadges() {
        assertEquals(
            "4K · 24p · L10",
            VideoUiHelpers.formatSummary(
                crop = RbrawFormat.CropPreset.UHD_4K_16_9,
                frameRate = RbrawFormat.FrameRate.FPS_24,
                lossless = true,
                recordToSsd = false,
                motionData = false,
            ),
        )
        assertEquals(
            "4:3 · 30p · P10 · SSD · GYRO",
            VideoUiHelpers.formatSummary(
                crop = RbrawFormat.CropPreset.OPEN_GATE,
                frameRate = RbrawFormat.FrameRate.FPS_30,
                lossless = false,
                recordToSsd = true,
                motionData = true,
            ),
        )
    }

    @Test
    fun formatSummary_handlesNewCodecsAndHwLog() {
        assertEquals(
            "3K · 24p · C8 · SSD",
            VideoUiHelpers.formatSummary(
                crop = RbrawFormat.CropPreset.CROP_3K_16_9,
                frameRate = RbrawFormat.FrameRate.FPS_24,
                codec = RbrawFormat.RecordingCodec.COMPAND8,
                recordToSsd = true,
                motionData = false,
            ),
        )
        assertEquals(
            "4K · 24p · HEVC",
            VideoUiHelpers.formatSummary(
                crop = RbrawFormat.CropPreset.UHD_4K_16_9,
                frameRate = RbrawFormat.FrameRate.FPS_24,
                codec = RbrawFormat.RecordingCodec.LOG_HEVC,
                recordToSsd = true,
                motionData = true,
            ),
        )
    }

    @Test
    fun frameGuide_cyclesThroughAllModes() {
        assertEquals(FrameGuide.THIRDS, FrameGuide.OFF.next())
        assertEquals(FrameGuide.SCOPE_239, FrameGuide.THIRDS.next())
        assertEquals(FrameGuide.OFF, FrameGuide.SCOPE_239.next())
    }
}
