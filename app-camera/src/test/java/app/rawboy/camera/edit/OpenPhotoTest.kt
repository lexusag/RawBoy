package app.rawboy.camera.edit

import org.junit.Assert.assertEquals
import org.junit.Test

class OpenPhotoTest {
    @Test
    fun aCopyIsNamedAfterItsShot() {
        assertEquals("IMG_20261226_101112.dng", OpenPhoto.copyName("IMG_20261226_101112.dng"))
        assertEquals("IMG_20261226_101112-camera.jpg", OpenPhoto.copyName("IMG_20261226_101112-camera.jpg"))
    }

    @Test
    fun aCopyOfACopyDoesNotCollectEndings() {
        assertEquals("IMG_1.jpg", OpenPhoto.copyName("IMG_1-edit.jpg"))
        assertEquals("IMG_1.jpg", OpenPhoto.copyName("IMG_1-edit-002.jpg"))
    }

    @Test
    fun aStackedPairsTagIsLeftOut() {
        assertEquals("IMG_1.dng", OpenPhoto.copyName("IMG_1.RAW-02.ORIGINAL.dng"))
    }
}
