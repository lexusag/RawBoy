package app.rawboy.video

import app.rawboy.video.capture.SsdRules
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SsdRulesTest {
    private val crop4k = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.UHD_4K_16_9)
    private val openGate = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.OPEN_GATE)

    @Test
    fun fourKLosslessFitsAnUnmeasuredUsb3Drive() {
        val need = RbrawFormat.estimatedMBps(crop4k, 24, RawVideoNative.PIXEL_LOSSLESS10)
        assertTrue(SsdRules.keepsUp(need, null))
        assertNull(SsdRules.tooFastWarning(need, null))
    }

    @Test
    fun packedAndOpenGateOutrunTheUsbPort() {
        val packed = RbrawFormat.estimatedMBps(crop4k, 24, RawVideoNative.PIXEL_PACKED10)
        val gate = RbrawFormat.estimatedMBps(openGate, 24, RawVideoNative.PIXEL_LOSSLESS10)
        assertFalse(SsdRules.keepsUp(packed, null))
        assertFalse(SsdRules.keepsUp(gate, 180.0))
        assertNotNull(SsdRules.tooFastWarning(packed, null))
        // A fast measured drive (USB 3.2 Gen 2 port) takes P10.
        assertTrue(SsdRules.keepsUp(packed, 400.0))
    }

    @Test
    fun slowDrivesOnlyAllow2k() {
        val crop2k = RbrawFormat.computeCrop(4080, 3072, RbrawFormat.CropPreset.CROP_2K_2X)
        assertTrue(SsdRules.keepsUp(RbrawFormat.estimatedMBps(crop2k, 24, RawVideoNative.PIXEL_LOSSLESS10), 55.0))
        assertFalse(SsdRules.keepsUp(RbrawFormat.estimatedMBps(crop4k, 24, RawVideoNative.PIXEL_LOSSLESS10), 55.0))
    }

    @Test
    fun fileSystems() {
        assertTrue(SsdRules.isFat32(0x4d44L))
        assertFalse(SsdRules.isFat32(SsdRules.EXFAT_SUPER_MAGIC))
        assertEquals("exFAT", SsdRules.fileSystemName(0x2011BAB0L))
        assertEquals("FAT32", SsdRules.fileSystemName(0x4d44L))
        assertEquals("0x1234", SsdRules.fileSystemName(0x1234L))
    }

    @Test
    fun takeNamesAreUnique() {
        assertEquals("VID_1", SsdRules.uniqueName("VID_1", setOf("VID_2")))
        assertEquals("VID_1_2", SsdRules.uniqueName("VID_1", setOf("VID_1", "VID_1_1")))
    }
}
