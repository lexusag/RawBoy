package app.rawboy.camera.edit

import android.content.Context
import android.util.Log
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import java.io.File
import java.io.IOException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONException
import org.json.JSONObject

/**
 * The gallery's edits, in the app's own files (`files/photo-edits/`): the photos themselves are never written to. Three files a
 * photo at most, named after it (after its DNG for a RAW + JPEG pair): `<name>.shot.json`, how it was shot ([CaptureRecipe]);
 * `<name>.edit.json`, its edit; `previews/<name>.jpg`, the edited photo at screen size, which the gallery shows. An edit that is the
 * shot again is removed. Counterpart of iOS `PhotoEditStore.swift`. Any thread; every write is whole or not at all.
 */
internal class PhotoEditStore(private val dir: File) {
    /** In a folder of their own, which the phone's backup leaves out. */
    private val previews = File(dir, "previews")

    /** The edited photos by [key], with a number that changes with each edit and preview (for thumbnails to load again). */
    private val _edited = MutableStateFlow<Map<String, Long>>(emptyMap())
    val edited = _edited.asStateFlow()

    private var stamp = 0L

    init {
        reload()
    }

    /** Reads which photos have an edit. */
    @Synchronized
    fun reload() {
        _edited.value = dir.list().orEmpty().filter { it.endsWith(EDIT) }.associate { it.removeSuffix(EDIT) to ++stamp }
    }

    private fun touch(key: String, on: Boolean) {
        _edited.value = if (on) _edited.value + (key to ++stamp) else _edited.value - key
    }

    fun recipe(key: String): CaptureRecipe? = CaptureRecipe.parse(read(File(dir, key + SHOT)))

    @Synchronized
    fun putRecipe(key: String, recipe: CaptureRecipe): Boolean = write(File(dir, key + SHOT), recipe.toJson().toString().toByteArray())

    /** The edit of a photo with the file's own [defaults]; null without one. */
    fun edit(key: String, defaults: DevelopParams): EditState? {
        val o = json(key) ?: return null
        return EditState(Edits.decodeFull(o.optJSONObject("state") ?: return null, defaults) ?: return null, o.optString("look").ifEmpty { null })
    }

    fun hasEdit(key: String): Boolean = File(dir, key + EDIT).isFile

    /** Keeps [state], or nothing when it is [shot] again. The preview is of the edit before and is forgotten. */
    @Synchronized
    fun putEdit(key: String, state: EditState, shot: DevelopParams): Boolean {
        if (state == EditState(shot)) {
            removeEdit(key)
            return true
        }
        if (!write(File(dir, key + EDIT), text(state).toByteArray())) return false
        preview(key).delete()
        touch(key, true)
        return true
    }

    /** An edit with its picture, to be put back by an undo. */
    class Kept(internal val edit: String?, internal val preview: ByteArray?)

    fun kept(key: String): Kept = Kept(read(File(dir, key + EDIT)), previewFile(key)?.let { runCatching { it.readBytes() }.getOrNull() })

    @Synchronized
    fun restore(key: String, kept: Kept) {
        if (kept.edit == null) {
            removeEdit(key)
            return
        }
        if (!write(File(dir, key + EDIT), kept.edit.toByteArray())) return
        preview(key).delete()
        kept.preview?.let { write(preview(key), it) }
        touch(key, true)
    }

    @Synchronized
    fun removeEdit(key: String) {
        File(dir, key + EDIT).delete()
        preview(key).delete()
        touch(key, false)
    }

    /** The edit as it is kept: the same text is the same edit. */
    fun editText(key: String): String? = read(File(dir, key + EDIT))

    private fun preview(key: String) = File(previews, key + PREVIEW)

    /** The edited photo at screen size, once it is made. */
    fun previewFile(key: String): File? = preview(key).takeIf { it.isFile && hasEdit(key) }

    @Synchronized
    fun putPreview(key: String, jpeg: ByteArray) {
        if (hasEdit(key) && write(preview(key), jpeg)) touch(key, true)
    }

    /** The photo has another name now. */
    @Synchronized
    fun rename(from: String, to: String) {
        if (from == to) return
        File(dir, from + SHOT).takeIf { it.isFile }?.renameTo(File(dir, to + SHOT))
        if (!hasEdit(from)) return
        previewFile(from)?.renameTo(preview(to))
        if (File(dir, from + EDIT).renameTo(File(dir, to + EDIT))) {
            touch(from, false)
            touch(to, true)
        }
    }

    /** The photo is deleted: everything about it goes too. */
    @Synchronized
    fun forget(key: String) {
        removeEdit(key)
        File(dir, key + SHOT).delete()
    }

    private fun json(key: String): JSONObject? = try {
        read(File(dir, key + EDIT))?.let { JSONObject(it) }
    } catch (_: JSONException) {
        null
    }

    private fun read(f: File): String? = try {
        if (f.isFile) f.readText() else null
    } catch (_: IOException) {
        null
    }

    private fun write(f: File, bytes: ByteArray): Boolean {
        val tmp = File(f.parentFile, f.name + ".tmp")
        return try {
            f.parentFile?.mkdirs()
            tmp.outputStream().use {
                it.write(bytes)
                it.fd.sync()
            }
            tmp.renameTo(f).also { if (!it) tmp.delete() }
        } catch (e: IOException) {
            Log.w(TAG, "could not write ${f.name}", e)
            tmp.delete()
            false
        }
    }

    companion object {
        private const val TAG = "RawBoyCamera"
        private const val SHOT = ".shot.json"
        private const val EDIT = ".edit.json"
        private const val PREVIEW = ".jpg"

        /** What a gallery item's record and edit are kept under: a pair is edited as its RAW. */
        fun key(item: GalleryItemGroup): String = key((item.raw ?: item.primary).displayName)

        /** What an edit's file holds. */
        fun text(state: EditState): String =
            JSONObject().put("state", Edits.encodeFull(state.params)).apply { state.look?.let { put("look", it) } }.toString()

        fun key(displayName: String): String = displayName.substringAfterLast('/')

        @Volatile
        private var instance: PhotoEditStore? = null

        /** The app's one store. The first call lists a folder. */
        fun get(context: Context): PhotoEditStore = instance ?: synchronized(this) {
            instance ?: PhotoEditStore(File(context.applicationContext.filesDir, "photo-edits")).also { instance = it }
        }
    }
}
