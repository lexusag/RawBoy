package app.rawboy.camera.edit

import app.rawboy.camera.CameraSettings
import app.rawboy.export.ExportFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The Export sheet's choice. The first two are iOS `ExportQueueTests`' cases. */
class ExportChoiceTest {
    @Test
    fun aChoiceIsKnownByWhatItMakes() {
        val jpeg = ExportChoice()
        assertNotEquals(jpeg.signature, jpeg.copy(quality = 70).signature)
        assertEquals(
            "PNG has no quality",
            ExportChoice(ExportChoice.Format.PNG, quality = 70).signature,
            ExportChoice(ExportChoice.Format.PNG, quality = 90).signature,
        )
        assertNotEquals(jpeg.signature, jpeg.copy(location = true).signature)
        assertNotEquals(jpeg.signature, jpeg.copy(side = ExportChoice.Side.SMALL).signature)
        val s = jpeg.copy(quality = 80, side = ExportChoice.Side.LARGE).settings(CameraSettings())
        assertEquals(ExportFormat.JPEG, s.format)
        assertEquals(80, s.jpegQuality)
        assertEquals(3000, s.maxLongSide)
        assertFalse("the place is left out unless it is asked for", s.keepLocation)
    }

    @Test
    fun anUntouchedFileIsUsedAsItIs() {
        val best = ExportChoice(quality = 90)
        assertTrue(best.suits("JPG"))
        assertTrue(best.suits("jpeg"))
        assertFalse(best.suits("heic"))
        assertFalse(best.suits("dng"))
        assertFalse("asked for a smaller file", best.copy(quality = 80).suits("jpg"))
        assertFalse(best.copy(side = ExportChoice.Side.SMALL).suits("jpg"))
        assertTrue(best.copy(format = ExportChoice.Format.HEIC).suits("heif"))
        assertTrue(ExportChoice.isWhole(4080))
        assertFalse("saved with Smaller photos", ExportChoice.isWhole(3000))
        assertFalse(ExportChoice.isWhole(null))
    }

    @Test
    fun onlySizesThatShrinkThePhotoAreOffered() {
        assertEquals(ExportChoice.Side.entries.toList(), ExportChoice.Side.offered(4080, 3072))
        assertEquals(listOf(ExportChoice.Side.FULL, ExportChoice.Side.SMALL), ExportChoice.Side.offered(1536, 2048))
        assertEquals(1536 to 2048, ExportChoice.Side.MEDIUM.size(3072, 4096))
        assertEquals("never larger", 800 to 600, ExportChoice.Side.SMALL.size(800, 600))
    }

    @Test
    fun rawAndHeicAreOfferedWhereTheyWork() {
        assertFalse(ExportChoice.Format.RAW in ExportChoice.Format.offered(raw = false, heic = true))
        assertFalse(ExportChoice.Format.HEIC in ExportChoice.Format.offered(raw = true, heic = false))
        assertEquals(ExportChoice.Format.entries.toList(), ExportChoice.Format.offered(raw = true, heic = true))
    }

    @Test
    fun theSidecarHoldsTheEditsEscaped() {
        val text = DevelopSidecar.text("{\"name\":\"a<b & 'c'@d\"}")
        assertTrue(text, "rawboy:Develop=\"{&quot;name&quot;:&quot;a&lt;b &amp; &apos;c&apos;@d&quot;}\"" in text)
        assertTrue(text.startsWith("<?xpacket begin="))
        assertEquals("IMG_1.xmp", DevelopSidecar.name("IMG_1.dng"))
    }
}
