package app.rawboy.camera.platform

import app.rawboy.camera.platform.oem.google.pixel2Layer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/** The Pixel 2's model layer: the even preview curve and its own calibration, on the Pixel 2 and 2 XL only. */
class Pixel2LayerTest {
    // As the 2026-12-02 device report read it (Android 11: no SoC fields).
    private val pixel2 = PhoneDescription(
        PlatformDetector.chipOf("", "walleye"), "", "", "walleye", "walleye", "Google", "google", "Pixel 2", "walleye", 30,
    )
    private val profile = PlatformRegistry.resolve(pixel2)

    @Test
    fun appliesToThePixel2Only() {
        assertEquals(listOf("neutral", "qualcomm", "pixel-2"), profile.layers)
        assertEquals("pixel-2", PlatformRegistry.resolve(pixel2.copy(hardware = "taimen", device = "taimen", model = "Pixel 2 XL")).layers.last())
        // Other Snapdragon Pixels: the Qualcomm layer only, until one is measured.
        assertEquals(listOf("neutral", "qualcomm"), PlatformRegistry.resolve(pixel2.copy(chip = PlatformDetector.chipOf("", "blueline"), device = "blueline")).layers)
        // Tensor Pixels never get it.
        assertEquals(listOf("neutral", "tensor"), PlatformRegistry.resolve(pixel2.copy(chip = ChipVendor.TENSOR, device = "caiman")).layers)
        assertEquals(emptyList<String>(), profile.problems())
    }

    @Test
    fun changesOnlyTheCurveAndTheCalibrationSlot() {
        val below = PlatformRegistry.resolve(pixel2.copy(device = "other"))
        assertEquals(
            below.copy(preview = below.preview.copy(curveAtEvenPoints = true), calibrationSlot = "pixel-2"),
            pixel2Layer.patch.applyTo(below),
        )
    }

    @Test
    fun developsAtNormalPriority() {
        assertFalse(profile.still.lowPriorityDevelop)
    }
}
