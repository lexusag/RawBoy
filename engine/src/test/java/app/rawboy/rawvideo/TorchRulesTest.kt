package app.rawboy.rawvideo

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TorchRulesTest {
    @Test
    fun staysOnWhenCoolAndCharged() {
        assertNull(TorchRules.mustBeOff(thermalStatus = 0, batteryPct = 80, charging = false))
        assertNull(TorchRules.mustBeOff(thermalStatus = 2, batteryPct = 11, charging = false))
    }

    @Test
    fun goesOutWhenHot() {
        assertEquals(TorchRules.Off.HOT, TorchRules.mustBeOff(thermalStatus = 3, batteryPct = 80, charging = true))
        assertEquals(TorchRules.Off.HOT, TorchRules.mustBeOff(thermalStatus = 4, batteryPct = 80, charging = false))
    }

    @Test
    fun goesOutOnLowBatteryOnlyUnplugged() {
        assertEquals(TorchRules.Off.LOW_BATTERY, TorchRules.mustBeOff(thermalStatus = 0, batteryPct = 10, charging = false))
        assertNull(TorchRules.mustBeOff(thermalStatus = 0, batteryPct = 10, charging = true))
    }

    @Test
    fun unknownReadingsKeepItOn() {
        assertNull(TorchRules.mustBeOff(thermalStatus = -1, batteryPct = -1, charging = false))
    }

    @Test
    fun torchFromTheLogicalCameraOrTheLens() {
        assertTrue(TorchRules.hasTorch(cameraFlash = true, lensFlash = false))
        assertTrue(TorchRules.hasTorch(cameraFlash = null, lensFlash = true))
        assertFalse(TorchRules.hasTorch(cameraFlash = false, lensFlash = null))
    }
}
