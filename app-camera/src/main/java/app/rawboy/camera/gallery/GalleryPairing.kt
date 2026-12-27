package app.rawboy.camera.gallery

import app.rawboy.camera.StackedNames
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

/** Filter tabs in the internal gallery grid. */
enum class GalleryFilter {
    ALL,
    PHOTOS,
    RAW,
    VIDEO,

    /** Series of frames, a page of its own ([app.rawboy.camera.timelapse.TimelapseGrid]): they are no gallery items. */
    TIMELAPSES,

    /** Marked with Keep ([PhotoMarks]). */
    KEPT,

    /** Not in the phone's gallery ([PrivatePhotos]). */
    PRIVATE,
}

/** Whether a DNG's thumbnail stands upright ([GalleryPairing.dngTurn]). */
enum class DngTurn {
    NONE,
    TURN,
    UNKNOWN,
}

/** Media shape of a gallery entry after pairing RAW + JPEG/HEIC captures. */
enum class GalleryMediaKind {
    PHOTO,
    RAW,
    RAW_PLUS_PHOTO,
    VIDEO,
}

/** One raw MediaStore row before pairing. */
data class GalleryRawEntry(
    val id: String,
    val displayName: String,
    val dateAddedSeconds: Long,
    val isRaw: Boolean,
    val isVideo: Boolean,
    val extension: String,
    val durationSeconds: Double = 0.0,
)

/** One item shown in the gallery (a single photo/video/DNG, or a paired JPEG/HEIC + DNG shot). */
data class GalleryItemGroup(
    val primary: GalleryRawEntry,
    val raw: GalleryRawEntry?,
    val kind: GalleryMediaKind,
    val dateAddedSeconds: Long,
) {
    /** Stable key for Compose lists and selection sets. */
    val id: String get() = primary.id

    /** Every underlying entry ID belonging to this item (both JPEG and DNG when paired). */
    val allIds: List<String> get() = if (raw != null && raw.id != primary.id) listOf(primary.id, raw.id) else listOf(primary.id)
}

/**
 * Pairs RawBoy Camera's developed photos (JPEG/HEIC) with their matching DNGs by capture filename stem,
 * sorts newest-first, and derives short format badges. Pure JVM logic mirrored in iOS `GalleryPairing.swift`.
 */
object GalleryPairing {
    private val COUNTER_SUFFIX = Regex("-\\d{3}$")

    /**
     * Extracts the shared capture stem from a camera filename so `IMG_…-camera.jpg` and `IMG_….dng`
     * (including conflict counters like `IMG_…-camera-001.jpg` and `IMG_…-001.dng`) map to the same key, as do the
     * stacked names of [StackedNames].
     */
    fun stem(displayName: String, jpegSuffix: String = "camera"): String {
        val file = displayName.substringAfterLast('/').substringAfterLast('\\')
        // Stacked pairs (`IMG_….RAW-01.COVER.jpg` + `IMG_….RAW-02.ORIGINAL.dng`) share everything before the tag.
        StackedNames.stemOf(file)?.let { return it.lowercase(Locale.ROOT) }
        val withoutExt = file.substringBeforeLast('.', missingDelimiterValue = file)
        val counterMatch = COUNTER_SUFFIX.find(withoutExt)
        val counter = counterMatch?.value.orEmpty()
        val beforeCounter = if (counterMatch != null) withoutExt.substring(0, counterMatch.range.first) else withoutExt
        val suffixToken = if (jpegSuffix.isNotEmpty()) "-$jpegSuffix" else ""
        val root = if (suffixToken.isNotEmpty() && beforeCounter.endsWith(suffixToken, ignoreCase = true)) {
            beforeCounter.dropLast(suffixToken.length)
        } else {
            beforeCounter
        }
        return (root + counter).lowercase(Locale.ROOT)
    }

    /** Pairs developed photos with matching DNGs and returns all items sorted newest-first. */
    fun pair(entries: List<GalleryRawEntry>, jpegSuffix: String = "camera"): List<GalleryItemGroup> {
        val result = ArrayList<GalleryItemGroup>(entries.size)
        val photosByStem = LinkedHashMap<String, MutableList<GalleryRawEntry>>()
        val rawsByStem = LinkedHashMap<String, MutableList<GalleryRawEntry>>()

        for (entry in entries) {
            when {
                entry.isVideo -> result.add(
                    GalleryItemGroup(
                        primary = entry,
                        raw = null,
                        kind = GalleryMediaKind.VIDEO,
                        dateAddedSeconds = entry.dateAddedSeconds,
                    )
                )
                entry.isRaw -> rawsByStem.getOrPut(stem(entry.displayName, jpegSuffix)) { ArrayList() }.add(entry)
                else -> photosByStem.getOrPut(stem(entry.displayName, jpegSuffix)) { ArrayList() }.add(entry)
            }
        }

        val allStems = LinkedHashSet<String>(photosByStem.size + rawsByStem.size).apply {
            addAll(photosByStem.keys)
            addAll(rawsByStem.keys)
        }

        for (key in allStems) {
            val photos = photosByStem[key].orEmpty()
            val raws = rawsByStem[key].orEmpty()
            val pairCount = minOf(photos.size, raws.size)
            for (i in 0 until pairCount) {
                val p = photos[i]
                val r = raws[i]
                result.add(
                    GalleryItemGroup(
                        primary = p,
                        raw = r,
                        kind = GalleryMediaKind.RAW_PLUS_PHOTO,
                        dateAddedSeconds = max(p.dateAddedSeconds, r.dateAddedSeconds),
                    )
                )
            }
            for (i in pairCount until photos.size) {
                val p = photos[i]
                result.add(
                    GalleryItemGroup(
                        primary = p,
                        raw = null,
                        kind = GalleryMediaKind.PHOTO,
                        dateAddedSeconds = p.dateAddedSeconds,
                    )
                )
            }
            for (i in pairCount until raws.size) {
                val r = raws[i]
                result.add(
                    GalleryItemGroup(
                        primary = r,
                        raw = r,
                        kind = GalleryMediaKind.RAW,
                        dateAddedSeconds = r.dateAddedSeconds,
                    )
                )
            }
        }

        result.sortWith(
            compareByDescending<GalleryItemGroup> { it.dateAddedSeconds }
                .thenByDescending { it.primary.displayName }
                .thenByDescending { it.primary.id }
        )
        return result
    }

    /** Filters paired items by [filter]; the marks are [PhotoMarks.filter]'s. */
    fun filter(items: List<GalleryItemGroup>, filter: GalleryFilter): List<GalleryItemGroup> = when (filter) {
        GalleryFilter.ALL, GalleryFilter.KEPT -> items
        GalleryFilter.PHOTOS -> items.filter { it.kind == GalleryMediaKind.PHOTO || it.kind == GalleryMediaKind.RAW_PLUS_PHOTO }
        GalleryFilter.RAW -> items.filter { it.kind == GalleryMediaKind.RAW || it.kind == GalleryMediaKind.RAW_PLUS_PHOTO }
        GalleryFilter.VIDEO -> items.filter { it.kind == GalleryMediaKind.VIDEO }
        GalleryFilter.TIMELAPSES -> emptyList()
        GalleryFilter.PRIVATE -> items.filter { it.primary.id.startsWith("file:") }
    }

    /** Short uppercase format badge for an item. */
    fun badge(item: GalleryItemGroup): String {
        val ext = item.primary.extension.lowercase(Locale.ROOT)
        val isHeic = ext == "heic" || ext == "heif"
        return when (item.kind) {
            GalleryMediaKind.VIDEO -> "VIDEO"
            GalleryMediaKind.RAW -> "RAW"
            GalleryMediaKind.RAW_PLUS_PHOTO -> if (isHeic) "RAW+HEIC" else "RAW+JPG"
            GalleryMediaKind.PHOTO -> when {
                isHeic -> "HEIC"
                ext == "png" -> "PNG"
                ext == "tif" || ext == "tiff" -> "TIFF"
                else -> "JPG"
            }
        }
    }

    /**
     * What has to be done to a thumbnail of [width] x [height] that the phone made of a DNG with the EXIF [orientation]. A sensor is wider
     * than high, so a quarter turn that is still missing shows in the shape; half turns and mirrors don't.
     */
    fun dngTurn(orientation: Int, width: Int, height: Int): DngTurn = when (orientation) {
        in 5..8 -> if (width > height) DngTurn.TURN else DngTurn.NONE
        in 2..4 -> DngTurn.UNKNOWN
        else -> DngTurn.NONE
    }

    /** Formats a video duration in seconds as `m:ss` (or `h:mm:ss`). */
    fun formatDuration(seconds: Double): String {
        val total = max(0, seconds.roundToInt())
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) String.format(Locale.ROOT, "%d:%02d:%02d", h, m, s)
        else String.format(Locale.ROOT, "%d:%02d", m, s)
    }
}

/** Result of a vertical swipe in the single-photo / video gallery pager (at 1× zoom). */
enum class GalleryVerticalSwipe {
    NONE,
    DOWN,
    UP,
}

/** Pure gesture math for standard gallery swipes (swipe down → All Photos grid, swipe up → EXIF info). */
object GalleryGestures {
    /**
     * Classifies a completed drag vector ([dx], [dy]) with release vertical velocity [velocityY]
     * (all in dp/pt or consistent units; positive Y is downward).
     */
    fun classifyVerticalSwipe(
        dx: Float,
        dy: Float,
        velocityY: Float = 0f,
        downThreshold: Float = 90f,
        upThreshold: Float = 70f,
        velocityThreshold: Float = 650f,
        minSlope: Float = 1.25f,
    ): GalleryVerticalSwipe {
        val absDy = kotlin.math.abs(dy)
        val absDx = kotlin.math.abs(dx)
        if (absDy < absDx * minSlope) return GalleryVerticalSwipe.NONE
        if (dy >= downThreshold || (dy > 24f && velocityY >= velocityThreshold)) {
            return GalleryVerticalSwipe.DOWN
        }
        if (dy <= -upThreshold || (dy < -24f && velocityY <= -velocityThreshold)) {
            return GalleryVerticalSwipe.UP
        }
        return GalleryVerticalSwipe.NONE
    }

    /** Subtle shrink while interactively dragging a photo downward toward the grid. */
    fun dragDownScale(dragY: Float): Float =
        if (dragY <= 0f) 1f else 1f - (dragY / 1400f).coerceIn(0f, 0.18f)

    /** Backdrop opacity while interactively dragging a photo downward toward the grid. */
    fun dragDownBackdropAlpha(dragY: Float): Float =
        if (dragY <= 0f) 1f else 1f - (dragY / 420f).coerceIn(0f, 0.55f)
}

