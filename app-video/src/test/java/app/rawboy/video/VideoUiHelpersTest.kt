package app.rawboy.video

import app.rawboy.video.raw.RbrawFormat
import app.rawboy.video.ui.AudioBadge
import app.rawboy.video.ui.FitRect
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
    fun rotateToDisplay_undoesUnrotateTapPoint() {
        for (turns in -2..5) {
            val (x, y) = VideoUiHelpers.unrotateTapPoint(0.2f, 0.7f, turns)
            val (sx, sy) = VideoUiHelpers.rotateToDisplay(x, y, turns)
            assertEquals(0.2f, sx, 1e-5f)
            assertEquals(0.7f, sy, 1e-5f)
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
            "4K · 24p · HEVC · GYRO",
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

    @Test
    fun fittedRect_letterboxesAndPillarboxes() {
        // 16:9 landscape picture in a tall portrait pane: full width, bars above and below.
        val tall = VideoUiHelpers.fittedRect(1080f, 1920f, 3840, 2160, displayTurns = 0)
        assertEquals(0f, tall.left, 1e-3f)
        assertEquals(1080f, tall.width, 1e-3f)
        assertEquals(607.5f, tall.height, 1e-3f)
        assertEquals((1920f - 607.5f) / 2f, tall.top, 1e-3f)

        // Portrait (upright 2160x3840) picture in a wide pane: full height, bars left and right.
        val wide = VideoUiHelpers.fittedRect(2000f, 1000f, 2160, 3840, displayTurns = 0)
        assertEquals(1000f, wide.height, 1e-3f)
        assertEquals(562.5f, wide.width, 1e-3f)
        assertEquals((2000f - 562.5f) / 2f, wide.left, 1e-3f)
        assertEquals(0f, wide.top, 1e-3f)
    }

    @Test
    fun fittedRect_oddTurnsSwapThePicturesAspect() {
        // A portrait-upright picture turned a quarter onto a landscape screen fills it like a landscape picture.
        val r = VideoUiHelpers.fittedRect(1920f, 1080f, 2160, 3840, displayTurns = 1)
        assertEquals(0f, r.left, 1e-3f)
        assertEquals(0f, r.top, 1e-3f)
        assertEquals(1920f, r.width, 1e-3f)
        assertEquals(1080f, r.height, 1e-3f)
        val r3 = VideoUiHelpers.fittedRect(1920f, 1080f, 2160, 3840, displayTurns = -1)
        assertEquals(r, r3)
    }

    @Test
    fun fittedRect_unknownPictureFillsThePane() {
        val r = VideoUiHelpers.fittedRect(400f, 300f, 0, 0, displayTurns = 0)
        assertEquals(FitRect(0f, 0f, 400f, 300f), r)
    }

    @Test
    fun normalizeInRect_clampsTapsOnBars() {
        val rect = FitRect(0f, 100f, 400f, 200f)
        assertEquals(0.5f to 0.5f, VideoUiHelpers.normalizeInRect(200f, 200f, rect))
        // A tap on the top bar meters the picture's top edge.
        assertEquals(0.25f to 0f, VideoUiHelpers.normalizeInRect(100f, 20f, rect))
        assertEquals(1f to 1f, VideoUiHelpers.normalizeInRect(500f, 390f, rect))
    }

    @Test
    fun audioBadge_saysWhatIsRecorded() {
        assertEquals(AudioBadge("WAV MIC", metered = true), VideoUiHelpers.audioBadge(false, "MIC", micAllowed = true))
        assertEquals(AudioBadge("AAC", metered = false), VideoUiHelpers.audioBadge(true, "AAC", micAllowed = true))
        assertEquals(AudioBadge("MIC OFF", metered = false), VideoUiHelpers.audioBadge(true, "OFF", micAllowed = true))
        assertEquals(AudioBadge("MIC OFF", metered = false), VideoUiHelpers.audioBadge(false, "OFF", micAllowed = true))
        assertEquals(AudioBadge("MIC OFF", metered = false), VideoUiHelpers.audioBadge(false, "", micAllowed = true))
        assertEquals(AudioBadge("MIC OFF", metered = false), VideoUiHelpers.audioBadge(false, "MIC", micAllowed = false))
    }

    @Test
    fun compactShutterLabel_dropsTheTimeFromAngles() {
        assertEquals("EXP", VideoUiHelpers.compactShutterLabel(RbrawFormat.ShutterPreset.AUTO, 24))
        assertEquals("180°", VideoUiHelpers.compactShutterLabel(RbrawFormat.ShutterPreset.ANGLE_180, 24))
        assertEquals("90°", VideoUiHelpers.compactShutterLabel(RbrawFormat.ShutterPreset.ANGLE_90, 30))
        assertEquals("1/250", VideoUiHelpers.compactShutterLabel(RbrawFormat.ShutterPreset.S_1_250, 24))
    }
}
