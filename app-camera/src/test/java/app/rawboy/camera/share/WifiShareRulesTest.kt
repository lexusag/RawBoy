package app.rawboy.camera.share

import org.junit.Assert.assertEquals
import org.junit.Test

class WifiShareRulesTest {
    @Test
    fun titlesDropTheExtensionAndKeepDuplicatesApart() {
        assertEquals(
            listOf("IMG_1", "IMG_1 (2)", "VID_2", "item"),
            WifiShareRules.titles(listOf("IMG_1.jpg", "IMG_1.dng", "VID_2.mp4", " .jpg")),
        )
        assertEquals(
            listOf("IMG", "IMG (2)", "IMG (2) (2)"),
            WifiShareRules.titles(listOf("IMG.jpg", "IMG.jpg", "IMG (2).jpg")),
        )
    }

    @Test
    fun fileNamesAreUniqueAndSafe() {
        val used = HashSet<String>()
        assertEquals("a_b.dng", WifiShareRules.uniqueName("a/b.dng", used))
        assertEquals("a_b-2.dng", WifiShareRules.uniqueName("a/b.dng", used))
        assertEquals("file", WifiShareRules.uniqueName("", used))
    }
}
