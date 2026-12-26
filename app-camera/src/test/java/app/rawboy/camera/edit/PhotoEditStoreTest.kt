package app.rawboy.camera.edit

import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.gallery.GalleryMediaKind
import app.rawboy.camera.gallery.GalleryRawEntry
import app.rawboy.develop.DevelopParams
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** The files a photo's edit is kept in. */
class PhotoEditStoreTest {
    @get:Rule val folder = TemporaryFolder()

    private val dir by lazy { File(folder.root, "photo-edits") }
    private val shot = DevelopParams(exposure = 0.4f, film = "portra400", temperature = 4812.5f)
    private val edit = EditState(shot.copy(exposure = 1.1f, straighten = 1.5f), "film:gold200@80.0")
    private val key = "IMG_1.dng"

    @Test
    fun anEditIsReadAgainByAnotherStart() {
        PhotoEditStore(dir).putEdit(key, edit, shot)
        val again = PhotoEditStore(dir)
        assertEquals(setOf(key), again.edited.value.keys)
        assertEquals(edit, again.edit(key, DevelopParams()))
        assertNull(again.edit("IMG_2.dng", DevelopParams()))
        assertEquals("no leftovers", listOf("$key.edit.json"), dir.list()!!.toList())
    }

    @Test
    fun theShotAgainIsNoEdit() {
        val s = PhotoEditStore(dir)
        s.putRecipe(key, CaptureRecipe(CaptureRecipe.Pick.of(CameraSettings())))
        s.putEdit(key, edit, shot)
        s.putPreview(key, byteArrayOf(1, 2, 3))
        assertNotNull(s.previewFile(key))
        s.putEdit(key, EditState(shot), shot)
        assertFalse(s.hasEdit(key))
        assertNull(s.previewFile(key))
        assertTrue(s.edited.value.isEmpty())
        assertNotNull("how it was shot stays", s.recipe(key))
        s.forget(key)
        assertEquals("nothing is left", 0, dir.walk().count { it.isFile })
    }

    @Test
    fun aNewEditForgetsThePreviewOfTheOldOne() {
        val s = PhotoEditStore(dir)
        s.putPreview(key, byteArrayOf(1))
        assertNull("no preview without an edit", s.previewFile(key))
        s.putEdit(key, edit, shot)
        val first = s.edited.value.getValue(key)
        s.putPreview(key, byteArrayOf(1))
        assertTrue(s.edited.value.getValue(key) > first)
        s.putEdit(key, edit.copy(params = edit.params.copy(contrast = 5f)), shot)
        assertNull(s.previewFile(key))
    }

    @Test
    fun aKeptEditComesBackWithItsPreview() {
        val s = PhotoEditStore(dir)
        s.putEdit(key, edit, shot)
        s.putPreview(key, byteArrayOf(7))
        val kept = s.kept(key)
        val none = s.kept("other.dng")
        s.putEdit(key, edit.copy(params = edit.params.copy(contrast = 5f)), shot)
        s.restore(key, kept)
        assertEquals(edit, s.edit(key, DevelopParams()))
        assertEquals(7, s.previewFile(key)!!.readBytes().single().toInt())
        s.putEdit("other.dng", edit, shot)
        s.restore("other.dng", none)
        assertFalse("undone to no edit at all", s.hasEdit("other.dng"))
    }

    @Test
    fun aRenamedPhotoKeepsItsEdit() {
        val s = PhotoEditStore(dir)
        s.putEdit(key, edit, shot)
        s.putPreview(key, byteArrayOf(7))
        s.rename(key, "IMG_9.dng")
        assertFalse(s.hasEdit(key))
        assertEquals(edit, s.edit("IMG_9.dng", DevelopParams()))
        assertNotNull(s.previewFile("IMG_9.dng"))
    }

    @Test
    fun aBrokenFileIsNoEdit() {
        dir.mkdirs()
        File(dir, "$key.edit.json").writeText("{\"state\":")
        val s = PhotoEditStore(dir)
        assertNull(s.edit(key, DevelopParams()))
    }

    @Test
    fun aPairIsEditedAsItsRaw() {
        fun entry(name: String, raw: Boolean) = GalleryRawEntry(name, name, 0, raw, false, name.substringAfterLast('.'))
        val jpeg = entry("IMG_1-camera.jpg", false)
        val dng = entry(key, true)
        assertEquals(key, PhotoEditStore.key(GalleryItemGroup(jpeg, dng, GalleryMediaKind.RAW_PLUS_PHOTO, 0)))
        assertEquals("IMG_1-camera.jpg", PhotoEditStore.key(GalleryItemGroup(jpeg, null, GalleryMediaKind.PHOTO, 0)))
    }
}
