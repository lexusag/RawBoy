package app.rawboy.camera.gallery

import android.content.Context
import app.rawboy.camera.Edition
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** What the user thinks of a photo. */
enum class PhotoMark { KEEP, REJECT }

/**
 * Keep and Reject on the gallery's photos: a note in the app, never in the photos. Kept by the name of the shot, so that a pair
 * has one mark, and still has it when one of its files is gone. Port of iOS `PhotoMarks.swift`.
 */
data class PhotoMarks(private val marks: Map<String, PhotoMark> = emptyMap()) {
    operator fun get(item: GalleryItemGroup): PhotoMark? = marks[key(item)]

    fun with(mark: PhotoMark?, item: GalleryItemGroup): PhotoMarks =
        PhotoMarks(if (mark == null) marks - key(item) else marks + (key(item) to mark))

    fun of(mark: PhotoMark, items: List<GalleryItemGroup>): List<GalleryItemGroup> = items.filter { this[it] == mark }

    fun filter(items: List<GalleryItemGroup>, filter: GalleryFilter): List<GalleryItemGroup> =
        if (filter == GalleryFilter.KEPT) of(PhotoMark.KEEP, items) else GalleryPairing.filter(items, filter)

    companion object {
        fun key(item: GalleryItemGroup): String = GalleryPairing.stem(item.primary.displayName, Edition.JPEG_SUFFIX)
    }
}

/** Where the marks are kept. */
class PhotoMarksStore(context: Context) {
    private val prefs = context.getSharedPreferences("photo_marks", Context.MODE_PRIVATE)
    private val _marks = MutableStateFlow(
        PhotoMarks(prefs.all.mapNotNull { (k, v) -> PhotoMark.entries.firstOrNull { it.name == v }?.let { k to it } }.toMap()),
    )
    val marks = _marks.asStateFlow()

    /** Null takes the mark off. */
    fun set(mark: PhotoMark?, item: GalleryItemGroup) {
        _marks.value = _marks.value.with(mark, item)
        prefs.edit().run { if (mark == null) remove(PhotoMarks.key(item)) else putString(PhotoMarks.key(item), mark.name) }.apply()
    }
}
