package app.rawboy.camera.platform

import app.rawboy.camera.platform.oem.nothing.nothingPhone1Layer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/** The Nothing Phone (1)'s model layer: the even preview curve and its own calibration, on the A063 only. */
class NothingPhone1LayerTest {
    // As the 2026-12-21 device report read it.
    private val phone = PhoneDescription(
        PlatformDetector.chipOf("QTI", "qcom"), "QTI", "SM7325", "qcom", "Spacewar", "Nothing", "Nothing", "A063", "Spacewar", 35,
    )
    private val profile = PlatformRegistry.resolve(phone)

    @Test
    fun appliesToTheA063Only() {
        assertEquals(listOf("neutral", "qualcomm", "nothing-phone-1"), profile.layers)
        assertEquals(listOf("neutral", "qualcomm"), PlatformRegistry.resolve(phone.copy(model = "A142")).layers)
        assertEquals(listOf("neutral", "qualcomm"), PlatformRegistry.resolve(phone.copy(manufacturer = "Other", brand = "Other")).layers)
        assertEquals(emptyList<String>(), profile.problems())
    }

    @Test
    fun changesOnlyTheCurveAndTheCalibrationSlot() {
        val below = PlatformRegistry.resolve(phone.copy(model = "other"))
        assertEquals(
            below.copy(preview = below.preview.copy(curveAtEvenPoints = true), calibrationSlot = "nothing-phone-1"),
            nothingPhone1Layer.patch.applyTo(below),
        )
    }

    @Test
    fun developsAtNormalPriority() {
        assertFalse(profile.still.lowPriorityDevelop)
    }
}
