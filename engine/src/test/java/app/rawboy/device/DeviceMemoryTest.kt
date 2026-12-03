package app.rawboy.device

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DeviceMemoryTest {
    private val gib = 1L shl 30

    @After fun reset() = DeviceMemory.setForTest(lowRam = false)

    @Test fun fourGigabytePhoneIsLow() = assertTrue(DeviceMemory.isLowRam(3_600L shl 20, false))

    @Test fun sixGigabytePhoneIsNot() {
        assertFalse(DeviceMemory.isLowRam((5.3 * gib).toLong(), false))
        assertFalse(DeviceMemory.isLowRam(8 * gib, false))
    }

    @Test fun lowRamFlagWins() = assertTrue(DeviceMemory.isLowRam(8 * gib, true))

    @Test fun unknownTotalIsNotLow() = assertFalse(DeviceMemory.isLowRam(0, false))

    @Test fun showAllOverridesLowRam() {
        DeviceMemory.setForTest(lowRam = true)
        assertFalse(DeviceMemory.heavyFeatures)
        DeviceMemory.setForTest(lowRam = true, showAll = true)
        assertTrue(DeviceMemory.heavyFeatures)
        assertEquals(true, DeviceMemory.isLowRamPhone)
    }
}
