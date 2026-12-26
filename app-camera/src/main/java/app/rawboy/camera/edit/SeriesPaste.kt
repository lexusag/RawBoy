package app.rawboy.camera.edit

import android.content.Context
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Copied edits, or a preset, put on several photos from the gallery's grid: one photo after another, with an undo for all of them.
 * What was done before a stop stays. Main thread.
 */
internal class SeriesPaste(private val app: Context, private val scope: CoroutineScope, private val settings: () -> CameraSettings) {
    /** [failed]: could not be opened or saved; [full]: no room for the local edits; [stopped]: the user had enough. */
    data class Outcome(val done: Int, val failed: Int, val full: Int, val preset: Boolean)

    /** How many are done, and of how many; null while nothing runs. */
    var progress by mutableStateOf<Pair<Int, Int>?>(null)
        private set
    var outcome by mutableStateOf<Outcome?>(null)
        private set
    private var job: Job? = null
    private var before: Map<String, PhotoEditStore.Kept> = emptyMap()

    fun start(items: List<GalleryItemGroup>, edits: CopiedEdits, preset: Boolean) {
        val photos = items.filter { !it.primary.isVideo }
        if (progress != null || photos.isEmpty()) return
        val match = EditClipboard.match(app)
        val undo = LinkedHashMap<String, PhotoEditStore.Kept>()
        var failed = 0
        var full = 0
        outcome = null
        progress = 0 to photos.size
        job = scope.launch {
            try {
                for ((i, item) in photos.withIndex()) {
                    progress = i to photos.size
                    try {
                        OpenPhoto(app, scope, item, settings()).use { photo ->
                            val now = photo.open()
                            val result = photo.pasted(edits, now)
                            if (result.layersFull) {
                                full++
                                return@use
                            }
                            val change = if (match) photo.matched(edits, result.state.params) else null
                            val to = change?.let { result.state.copy(params = it.applied(result.state.params)) } ?: result.state
                            if (to == now) return@use
                            val old = withContext(Dispatchers.IO) { photo.store.kept(photo.key) }
                            if (!withContext(Dispatchers.IO) { photo.store.putEdit(photo.key, to, photo.bases.shot) }) {
                                failed++
                                return@use
                            }
                            undo[photo.key] = old
                            photo.keepPreview(to)
                        }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Throwable) {
                        Log.w("RawBoyCamera", "could not paste edits on ${item.primary.displayName}", e)
                        failed++
                    }
                }
            } finally {
                before = undo
                progress = null
                outcome = Outcome(undo.size, failed, full, preset)
            }
        }
    }

    fun stop() {
        job?.cancel()
    }

    /** Every photo as it was before the last run. */
    fun undo() {
        val store = PhotoEditStore.get(app)
        val old = before
        before = emptyMap()
        outcome = null
        scope.launch(Dispatchers.IO) { for ((key, kept) in old) store.restore(key, kept) }
    }

    fun close() {
        outcome = null
        before = emptyMap()
    }
}
