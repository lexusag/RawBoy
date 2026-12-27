package app.rawboy.camera.edit

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONException
import org.json.JSONObject

/** Edits saved under a name, to go on any photo. */
internal data class EditPreset(val id: String = UUID.randomUUID().toString(), val name: String, val date: Long = System.currentTimeMillis(), val edits: CopiedEdits) {
    fun toJson(): JSONObject = JSONObject().put("format", FORMAT).put("version", 1).put("id", id).put("name", name).put("date", date).put("edits", edits.toJson())

    companion object {
        private const val FORMAT = "rawboy-camera-preset"

        fun parse(text: String): EditPreset? = try {
            JSONObject(text).takeIf { it.optString("format") == FORMAT }?.let { o ->
                CopiedEdits.parse(o.optJSONObject("edits"))?.let { EditPreset(o.getString("id"), o.getString("name"), o.optLong("date"), it) }
            }
        } catch (_: JSONException) {
            null
        }

        /** "Preset 3": the first number no preset has yet. [word] is "Preset %s" in the app's language. */
        fun freeName(taken: List<EditPreset>, word: (Int) -> String): String {
            val names = taken.map { it.name }.toSet()
            return (1..taken.size + 1).map(word).first { it !in names }
        }
    }
}

/**
 * The presets on disk: a small JSON each and a little picture of the photo it was saved from. Pictures are made once, when a preset
 * is saved: showing the open photo with every preset would develop it over and over.
 */
internal class EditPresetStore(private val dir: File) {
    private val _presets = MutableStateFlow(
        dir.listFiles().orEmpty().filter { it.name.endsWith(".json") }
            .mapNotNull { f -> runCatching { f.readText() }.getOrNull()?.let(EditPreset::parse) }
            .sortedWith(compareByDescending<EditPreset> { it.date }.thenByDescending { it.id }),
    )

    /** The newest first. */
    val presets = _presets.asStateFlow()

    /** A new preset, or a changed one in its place; false when it can't be written. */
    @Synchronized
    fun save(preset: EditPreset, picture: ByteArray? = null): Boolean {
        val tmp = file(preset.id, "tmp")
        try {
            dir.mkdirs()
            tmp.writeText(preset.toJson().toString())
            if (!tmp.renameTo(file(preset.id, "json"))) throw IOException("rename failed")
            picture?.let { picture(preset).writeBytes(it) }
        } catch (e: IOException) {
            Log.w("RawBoyCamera", "could not save a preset", e)
            tmp.delete()
            return false
        }
        val now = _presets.value
        _presets.value = if (now.any { it.id == preset.id }) now.map { if (it.id == preset.id) preset else it } else listOf(preset) + now
        return true
    }

    @Synchronized
    fun remove(preset: EditPreset) {
        file(preset.id, "json").delete()
        picture(preset).delete()
        _presets.value = _presets.value.filter { it.id != preset.id }
    }

    fun picture(preset: EditPreset): File = file(preset.id, "jpg")

    /** Ids are ours (a UUID), but a file from elsewhere mustn't lead out of the folder. */
    private fun file(id: String, ending: String) = File(dir, id.filter { it.isLetterOrDigit() || it == '-' } + "." + ending)

    companion object {
        @Volatile
        private var instance: EditPresetStore? = null

        fun get(context: Context): EditPresetStore = instance ?: synchronized(this) {
            instance ?: EditPresetStore(File(context.applicationContext.filesDir, "edit-presets")).also { instance = it }
        }
    }
}
