package app.rawboy.camera.platform

import app.rawboy.camera.platform.oem.samsung.smF966Layer
import org.junit.Assert.assertEquals
import org.junit.Test

/** The Galaxy Z Fold7's model layer: the even preview curve, no extra look, its own calibration, on that phone only. */
class SmF966LayerTest {
    private val fold7 = PhoneDescription(ChipVendor.QUALCOMM, "QTI", "SM8750", "qcom", "sun", "samsung", "samsung", "SM-F966B", "q7q", 37)
    private val profile = PlatformRegistry.resolve(fold7)

    @Test
    fun appliesToTheFold7FamilyOnly() {
        assertEquals(listOf("neutral", "qualcomm", "samsung", "sm-f966"), profile.layers)
        assertEquals("neutral+qualcomm+samsung+sm-f966", profile.layers.joinToString("+"))
        assertEquals("sm-f966", PlatformRegistry.resolve(fold7.copy(model = "SM-F966U")).layers.last())
        assertEquals(listOf("neutral", "qualcomm", "samsung"), PlatformRegistry.resolve(fold7.copy(model = "SM-S931B")).layers)
        assertEquals(listOf("neutral", "qualcomm"), PlatformRegistry.resolve(fold7.copy(manufacturer = "Other")).layers)
        assertEquals(emptyList<String>(), profile.problems())
    }

    @Test
    fun changesOnlyTheCurveTheLookAndTheCalibrationSlot() {
        val below = PlatformRegistry.resolve(fold7.copy(model = "SM-S931B"))
        val p = smF966Layer.patch.applyTo(below)
        assertEquals(
            below.copy(
                preview = below.preview.copy(curveAtEvenPoints = true),
                still = below.still.copy(lookContrast = 0f, lookSaturation = 0f),
                calibrationSlot = "sm-f966",
            ),
            p,
        )
    }

    @Test
    fun otherSamsungsKeepTheirLookAndCalibration() {
        val s25 = PlatformRegistry.resolve(fold7.copy(model = "SM-S931B"))
        assertEquals(25f, s25.still.lookContrast)
        assertEquals(false, s25.preview.curveAtEvenPoints)
        assertEquals("", s25.calibrationSlot)
    }
}
