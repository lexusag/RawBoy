package app.rawboy.camera

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class UnsavedShotsTest {
    @Test
    fun temporaryCaptureFilesMapToTheirGalleryNames() {
        assertEquals("IMG_20261213_055200.dng", UnsavedShots.leftoverName("IMG_20261213_055200-7.dng"))
        assertEquals("IMG_20261213_055200.jpg", UnsavedShots.leftoverName("IMG_20261213_055200-12.jpg"))
    }

    @Test
    fun otherCacheFilesAreLeftAlone() {
        assertNull(UnsavedShots.leftoverName("IMG_20261213_055200.dng"))
        assertNull(UnsavedShots.leftoverName("IMG_20261213_055200-7.heic"))
        assertNull(UnsavedShots.leftoverName("reports"))
        assertNull(UnsavedShots.leftoverName("VID_20261213_055200-7.dng"))
    }

    @Test
    fun namesInUseGetACounter() {
        val taken = setOf("IMG_1.dng", "IMG_1-2.dng")
        assertEquals("IMG_2.dng", UnsavedShots.uniqueName("IMG_2.dng") { it in taken })
        assertEquals("IMG_1-3.dng", UnsavedShots.uniqueName("IMG_1.dng") { it in taken })
    }
}
