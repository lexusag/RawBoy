package app.rawboy.lens

import app.rawboy.auto.analysis.MeterArea
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ZoomPolicyTest {
    private val pixel9ProGoodLight = listOf(
        ZoomPolicy.Lens(id = "UW", factor = 0.5f, fNumber = 1.7f, sensorAreaMm2 = 24f, maxPixels = 48_000_000, supportsHiResCrop = true),
        ZoomPolicy.Lens(id = "W", factor = 1.0f, fNumber = 1.68f, sensorAreaMm2 = 72f, maxPixels = 50_000_000, supportsHiResCrop = true),
        ZoomPolicy.Lens(id = "T", factor = 5.0f, fNumber = 2.8f, sensorAreaMm2 = 24f, maxPixels = 48_000_000, supportsHiResCrop = true),
    )

    private val pixel9ProLowLight = pixel9ProGoodLight.map { it.copy(supportsHiResCrop = false) }

    @Test
    fun staysOnWideFrom1xToTeleAndUsesHiResCropInGoodLight() {
        val at1 = ZoomPolicy.decide(1.0f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("W", at1.lensId)
        assertEquals(1.0f, at1.digitalZoom, 1e-4f)
        assertFalse(at1.useHiRes)

        val at2 = ZoomPolicy.decide(2.0f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("W", at2.lensId)
        assertEquals(2.0f, at2.digitalZoom, 1e-4f)
        assertTrue(at2.useHiRes)

        val at4 = ZoomPolicy.decide(4.0f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("W", at4.lensId)
        assertEquals(4.0f, at4.digitalZoom, 1e-4f)
        assertTrue(at4.useHiRes)

        val at5 = ZoomPolicy.decide(5.0f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("T", at5.lensId)
        assertEquals(1.0f, at5.digitalZoom, 1e-4f)
        assertFalse(at5.useHiRes)

        val at8 = ZoomPolicy.decide(8.0f, pixel9ProGoodLight, currentLensId = "T", lowLight = false)
        assertEquals("T", at8.lensId)
        assertEquals(1.6f, at8.digitalZoom, 1e-4f)
        assertTrue(at8.useHiRes)
    }

    @Test
    fun lowLightSticksToLowerApertureWideAndDisablesHiResForBurst() {
        val auto = ZoomPolicy.decide(5.0f, pixel9ProLowLight, currentLensId = "W", lowLight = true)
        assertEquals("W", auto.lensId)
        assertEquals(5.0f, auto.digitalZoom, 1e-4f)
        assertFalse(auto.useHiRes)

        val explicit = ZoomPolicy.decide(5.0f, pixel9ProLowLight, currentLensId = "W", lowLight = true, explicitLensId = "T")
        assertEquals("T", explicit.lensId)
        assertEquals(1.0f, explicit.digitalZoom, 1e-4f)
        assertFalse(explicit.useHiRes)
    }

    @Test
    fun ultraWideSwitchesToWideAt1xWithDownwardHysteresis() {
        val at07 = ZoomPolicy.decide(0.7f, pixel9ProGoodLight, currentLensId = "UW", lowLight = false)
        assertEquals("UW", at07.lensId)
        assertEquals(1.4f, at07.digitalZoom, 1e-4f)

        val upTo1 = ZoomPolicy.decide(1.0f, pixel9ProGoodLight, currentLensId = "UW", lowLight = false)
        assertEquals("W", upTo1.lensId)

        val slightDown = ZoomPolicy.decide(0.96f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("W", slightDown.lensId)

        val clearDown = ZoomPolicy.decide(0.90f, pixel9ProGoodLight, currentLensId = "W", lowLight = false)
        assertEquals("UW", clearDown.lensId)
    }

    @Test
    fun presetsInclude2xSensorCropOnHighResWide() {
        val presets = ZoomPolicy.presets(pixel9ProGoodLight)
        assertEquals(listOf("0.5", "1", "2", "5"), presets.map { it.label })
        assertTrue(presets[2].isSensorCrop)
        assertEquals("W", presets[2].lensId)
    }

    @Test
    fun cropAndMeterZoomMath() {
        val c = ZoomPolicy.cropEdges(2.0f)
        assertEquals(0.25f, c.left, 1e-5f)
        assertEquals(0.25f, c.top, 1e-5f)
        assertEquals(0.75f, c.right, 1e-5f)
        assertEquals(0.75f, c.bottom, 1e-5f)

        val m = MeterArea.Centre(0.5f).zoomed(2.0f)
        assertEquals(MeterArea.Centre(0.25f), m)

        val spot = MeterArea.Spot(0.0f, 1.0f, 0.16f).zoomed(2.0f) as MeterArea.Spot
        assertEquals(0.25f, spot.x, 1e-5f)
        assertEquals(0.75f, spot.y, 1e-5f)
        assertEquals(0.08f, spot.size, 1e-5f)
    }

    @Test
    fun nominalPresetSnapsPixelTeleAndCropTo5xAnd10x() {
        val pixelRawFactors = listOf(
            ZoomPolicy.Lens(id = "UW", factor = 0.52f, fNumber = 1.7f, maxPixels = 48_000_000),
            ZoomPolicy.Lens(id = "W", factor = 1.0f, fNumber = 1.68f, maxPixels = 50_000_000, supportsHiResCrop = true),
            ZoomPolicy.Lens(id = "T", factor = 2.0f, fNumber = 1.68f, maxPixels = 12_500_000),
            ZoomPolicy.Lens(id = "T2", factor = 4.52f, fNumber = 2.8f, maxPixels = 48_000_000, supportsHiResCrop = true),
            ZoomPolicy.Lens(id = "T3", factor = 9.04f, fNumber = 2.8f, maxPixels = 12_000_000),
        )
        val presets = ZoomPolicy.presets(pixelRawFactors)
        assertEquals(listOf("0.5", "1", "2", "5", "10"), presets.map { it.label })
        assertEquals(listOf(0.5f, 1f, 2f, 5f, 10f), presets.map { it.factor })

        // Tapping "5" targets T2 at 5.0x (~1.106x digital crop on the 4.52x optical tele).
        val tap5 = ZoomPolicy.decide(presets[3].factor, pixelRawFactors, currentLensId = "W", lowLight = false, explicitLensId = presets[3].lensId)
        assertEquals("T2", tap5.lensId)
        assertEquals(5.0f, tap5.displayZoom, 1e-4f)
        assertEquals(5.0f / 4.52f, tap5.digitalZoom, 1e-4f)

        // Continuous pinch still switches cleanly at the lens's real optical factor (4.52x), avoiding FOV jumps.
        val pinch = ZoomPolicy.decide(4.6f, pixelRawFactors, currentLensId = "T", lowLight = false)
        assertEquals("T2", pinch.lensId)
        assertEquals(4.6f / 4.52f, pinch.digitalZoom, 1e-4f)
    }
}
