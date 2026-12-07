package app.rawboy.camera

import androidx.exifinterface.media.ExifInterface
import app.rawboy.camera.capture.exifOrientationOf
import org.junit.Test
import org.junit.Assert.assertEquals

class ExifOrientationTest {
    @Test
    fun selfieIsTheTrueImageUnlessMirrored() {
        // Pixel front camera: sensor 270, phone held upright.
        assertEquals(ExifInterface.ORIENTATION_ROTATE_270, exifOrientationOf(270, true, 0, false))
        assertEquals(ExifInterface.ORIENTATION_TRANSVERSE, exifOrientationOf(270, true, 0, true))
    }

    @Test
    fun mirroredAndTrueSelfiesDifferOnlyByTheMirror() {
        for (device in listOf(0, 90, 180, 270)) {
            val sensor = 270
            val t = exifOrientationOf(sensor, true, device, false)
            val m = exifOrientationOf(sensor, true, device, true)
            // EXIF 2,4,5,7 are the mirrored ones.
            assert(t !in listOf(2, 4, 5, 7)) { "true image $t at $device" }
            assert(m in listOf(2, 4, 5, 7)) { "mirrored $m at $device" }
        }
    }

    @Test
    fun backCameraIgnoresTheSetting() {
        assertEquals(exifOrientationOf(90, false, 0, false), exifOrientationOf(90, false, 0, true))
        assertEquals(ExifInterface.ORIENTATION_ROTATE_90, exifOrientationOf(90, false, 0, false))
    }
}
