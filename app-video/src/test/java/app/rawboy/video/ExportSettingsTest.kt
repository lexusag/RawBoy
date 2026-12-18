package app.rawboy.video

import app.rawboy.stab.Stabilizer
import app.rawboy.video.playback.ExportBitrate
import app.rawboy.video.playback.ExportResolution
import app.rawboy.video.playback.ExportSettings
import app.rawboy.video.playback.GradedMp4Exporter
import app.rawboy.video.playback.StabilizedMp4Exporter
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ExportSettingsTest {
    @Test
    fun bitrateRisesWithEachStepAndWithSize() {
        for (r in ExportResolution.entries) {
            val steps = ExportBitrate.entries.map { ExportSettings.bitrateMbps(r, it) }
            assertEquals(steps.sorted(), steps)
            assertEquals(steps.size, steps.toSet().size)
        }
        assertTrue(ExportSettings.bitrateMbps(ExportResolution.UHD, ExportBitrate.LOW) > ExportSettings.bitrateMbps(ExportResolution.HD, ExportBitrate.HIGH))
        assertEquals(24_000_000, ExportSettings().bitrateBps) // the old fixed export
    }

    @Test
    fun intermediateIsTwiceTheFinalBitrateUpToTwoHundred() {
        assertEquals(48_000_000, ExportSettings.intermediateBitrateBps(24_000_000))
        assertEquals(200_000_000, ExportSettings.intermediateBitrateBps(150_000_000))
        assertEquals(250_000_000, ExportSettings.intermediateBitrateBps(250_000_000))
    }

    @Test
    fun fourKNeedsRoughlyFourKPixels() {
        assertTrue(ExportSettings.fits(ExportResolution.UHD, 3840))
        assertTrue(ExportSettings.fits(ExportResolution.UHD, 0))
        assertFalse(ExportSettings.fits(ExportResolution.UHD, 1920))
        assertTrue(ExportSettings.fits(ExportResolution.HD, 1920))
        assertTrue(ExportSettings.fits(ExportResolution.HD, 1280))
    }

    @Test
    fun exportSizeFollowsTheChoiceAndNeverUpscales() {
        assertEquals(3840 to 2160, GradedMp4Exporter.computeExportSize(3840, 2160, ExportResolution.UHD.maxLongEdge))
        assertEquals(1920 to 1080, GradedMp4Exporter.computeExportSize(3840, 2160, ExportResolution.HD.maxLongEdge))
        assertEquals(2160 to 3840, GradedMp4Exporter.computeExportSize(2160, 3840, ExportResolution.UHD.maxLongEdge))
        assertEquals(1920 to 1080, GradedMp4Exporter.computeExportSize(1920, 1080, ExportResolution.UHD.maxLongEdge))
    }

    private val header = """
        {"format":"rawboy-motion","recording":{"width":2160,"height":3840,"turns":1,"flat":false,"fps":24,"bitrate":0,"horizonLock":false},
         "lens":{"label":"W","facing":"back","sensorOrientation":90,"activeArray":[0,0,3840,2160]}}
    """.trimIndent()

    @Test
    fun patchedHeaderDescribesTheExportedVideo() {
        val patched = StabilizedMp4Exporter.patchHeader(header, 1920, 1080, 24, 24_000_000, turns = 3)
        val rec = JSONObject(patched).getJSONObject("recording")
        assertEquals(1920, rec.getInt("width"))
        assertEquals(1080, rec.getInt("height"))
        assertEquals(3, rec.getInt("turns"))
        assertEquals(24_000_000, rec.getInt("bitrate"))
        assertEquals("W", JSONObject(patched).getJSONObject("lens").getString("label"))

        val input = Stabilizer.inputOf(patched)
        assertEquals(1920, input.width)
        assertEquals(1080, input.height)
        assertEquals(3, input.turns)
        // 16:9 stays 16:9 (the stabilizer's 0.7 crop), only 4:3 recordings are cut to 16:9.
        assertEquals(1920, input.outWidth)
        assertEquals(1080, input.outHeight)
        assertEquals(3840, input.activeWidth)
        assertEquals(90, input.sensorOrientation)
    }

    @Test
    fun openGate4kCropsTo16x9InStabilizer() {
        val (w, h) = GradedMp4Exporter.computeExportSize(3072, 4080, ExportResolution.UHD.maxLongEdge)
        assertEquals(2888, w)
        assertEquals(3840, h)
        val patched = StabilizedMp4Exporter.patchHeader(header, w, h, 24, 100_000_000, turns = 0)
        assertTrue(JSONObject(patched).getJSONObject("recording").getBoolean("fullFrame"))
        val input = Stabilizer.inputOf(patched)
        assertEquals(2160, input.outWidth)
        assertEquals(3840, input.outHeight)
    }

    @Test
    fun resolveGainHonorsOverrideAndHeaderLabel() {
        val override = floatArrayOf(1.1f, 1.2f)
        val gOverride = StabilizedMp4Exporter.resolveGain(header, fallbackLensLabel = "?", override = override)
        assertEquals(1.1f, gOverride[0], 1e-6f)
        assertEquals(1.2f, gOverride[1], 1e-6f)

        // Default resolution on JVM (non-Tensor) returns [1, 1] without throwing even when fallback is "?".
        val gHeader = StabilizedMp4Exporter.resolveGain(header, fallbackLensLabel = "?")
        assertEquals(1f, gHeader[0], 1e-6f)
        assertEquals(1f, gHeader[1], 1e-6f)
    }
}
