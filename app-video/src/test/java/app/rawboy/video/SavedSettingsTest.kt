package app.rawboy.video

import app.rawboy.video.raw.RbrawFormat
import org.junit.Assert.assertEquals
import org.junit.Test

class SavedSettingsTest {
    @Test
    fun aNewInstallUsesTheFastPreviewWhileRecording() {
        val saved = SavedSettings.from { null }
        assertEquals(SavedSettings(), saved)
        assertEquals(MonitorMode.FAST_ON_REC, saved.monitorMode)
        assertEquals(MonitorMode.FAST_ON_REC, VideoUiState().monitorMode)
    }

    @Test
    fun savedChoicesComeBack() {
        val choices = SavedSettings(
            lens = SavedSettings.lensKey("0", "2"),
            crop = RbrawFormat.CropPreset.OPEN_GATE,
            codec = RbrawFormat.RecordingCodec.LOG_HEVC,
            hwBitrate = RbrawFormat.HwBitratePreset.INTRA,
            sensorBus = RbrawFormat.SensorBusFormat.RAW10,
            frameRate = RbrawFormat.FrameRate.FPS_30,
            motionData = true,
            cropBeforeGyro = RbrawFormat.CropPreset.SCOPE_239,
            monitorMode = MonitorMode.GRADED,
            look = "vision250d",
        )
        val stored = choices.toStrings()
        assertEquals(choices, SavedSettings.from(stored::get))
    }

    @Test
    fun unknownValuesFallBackToTheDefaults() {
        val saved = SavedSettings.from { "nonsense" }
        // Lens and look are ids: the view model ignores ones it doesn't have.
        assertEquals(SavedSettings(lens = "nonsense", look = "nonsense"), saved)
    }
}
