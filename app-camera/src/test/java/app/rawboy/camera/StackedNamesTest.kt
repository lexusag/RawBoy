package app.rawboy.camera

import app.rawboy.export.MediaStoreOutput
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class StackedNamesTest {
    @Test
    fun namesThePairLikePixelCamera() {
        assertEquals("IMG_1.RAW-02.ORIGINAL.dng", MediaStoreOutput.fileName("IMG_1", "dng", 0, StackedNames.ORIGINAL_NAMING))
        assertEquals("IMG_1.RAW-01.COVER.jpg", MediaStoreOutput.fileName("IMG_1", "jpg", 0, StackedNames.COVER_NAMING))
        // Both in the JPEG's folder, not RAW/ (Environment's constants are stubs in JVM tests, so compare folders).
        assertEquals(Edition.FOLDER, StackedNames.ORIGINAL_NAMING.folder)
        assertEquals(StackedNames.ORIGINAL_NAMING.folder, StackedNames.COVER_NAMING.folder)
    }

    @Test
    fun aCounterGoesBeforeTheTag() {
        val dng = MediaStoreOutput.fileName("IMG_1", "dng", 2, StackedNames.ORIGINAL_NAMING)
        assertEquals("IMG_1-002.RAW-02.ORIGINAL.dng", dng)
        // The cover is named from the DNG's stem, so it carries the same counter.
        val stem = StackedNames.stemOf(dng)
        assertEquals("IMG_1-002", stem)
        assertEquals("IMG_1-002.RAW-01.COVER.heic", MediaStoreOutput.fileName(stem!!, "heic", 0, StackedNames.COVER_NAMING))
    }

    @Test
    fun otherNamesHaveNoStackedStem() {
        assertNull(StackedNames.stemOf("IMG_1.dng"))
        assertNull(StackedNames.stemOf("IMG_1-camera.jpg"))
        assertNull(StackedNames.stemOf(".RAW-01.COVER.jpg"))
        assertEquals("IMG_1", StackedNames.stemOf("IMG_1.raw-01.cover.JPG"))
    }

    @Test
    fun plainNamingIsUnchanged() {
        val naming = CameraViewModel.JPEG_NAMING
        assertEquals("IMG_1-camera.jpg", MediaStoreOutput.fileName("IMG_1", "jpg", 0, naming))
        assertEquals("IMG_1-camera-001.jpg", MediaStoreOutput.fileName("IMG_1", "jpg", 1, naming))
    }
}
