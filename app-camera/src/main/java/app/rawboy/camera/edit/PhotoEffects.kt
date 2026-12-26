package app.rawboy.camera.edit

import app.rawboy.camera.CameraSettings
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FilmLeak
import app.rawboy.develop.FilmLeaks
import app.rawboy.develop.Imprint
import app.rawboy.develop.ImprintFacts
import app.rawboy.develop.crop
import app.rawboy.export.DateStamp
import app.rawboy.export.FilmFrameStyle
import app.rawboy.export.Pentax645Field
import app.rawboy.export.Pentax645Frame
import app.rawboy.export.Pentax645Info
import app.rawboy.export.PhotoFrame

/** What Effects has in its row (iOS `PhotoEffect`). */
enum class PhotoEffect(
    /** English; the screen translates it. */
    val title: String,
    /** What it is called in a finished JPEG. */
    val baked: Set<BakedEffect>,
) {
    GRAIN("Grain", setOf(BakedEffect.GRAIN)),
    BLOOM("Bloom", setOf(BakedEffect.BLOOM)),
    HALATION("Halation", setOf(BakedEffect.HALATION)),
    FRAME("Frame", setOf(BakedEffect.FRAME, BakedEffect.DATE)),
    LEAK("Light leak", setOf(BakedEffect.LEAK)),
    TONE("Tone", emptySet());

    /** The dial that turns it on a photo with [base]'s film; the others have none, or more than one. */
    fun dial(base: DevelopParams): EditDial? = when (this) {
        GRAIN -> EditDial.grain(base)
        BLOOM -> EditDial.BLOOM
        HALATION -> EditDial.HALATION
        FRAME, LEAK, TONE -> null
    }

    companion object {
        /** Where an effect the photo was shot without starts: enough to see. A film's grain is that of its stock. */
        fun start(d: EditDial): Float = when (d) {
            EditDial.FILM_GRAIN -> 100f
            EditDial.BLOOM -> 30f
            else -> 25f
        }
    }
}

/**
 * A new frame or stamp of [kind] in the way the camera is set up now, saying what is known of the shot. null for
 * [PhotoFrame.NONE], and for a date stamp on a photo nobody knows the date of. An automatic colour still has to be picked
 * ([Imprint.settled]).
 */
internal fun CameraSettings.imprint(kind: PhotoFrame, f: ImprintFacts): Imprint? {
    fun <T> has(field: Pentax645Field, v: T?): T? = v.takeIf { field in pentax645Fields }
    return when (kind) {
        PhotoFrame.NONE -> null
        PhotoFrame.DATE_STAMP -> f.day?.let { Imprint(Imprint.Content.Date(DateStamp.format(it, dateStampFormat), dateStampStyle)) }
        PhotoFrame.PENTAX_645, PhotoFrame.CONTAX_645 -> Imprint(
            Imprint.Content.Frame(
                Pentax645Info(
                    frameNumber = has(Pentax645Field.FRAME_NUMBER, f.frameNumber),
                    mode = has(Pentax645Field.MODE, f.mode),
                    exposureTime = has(Pentax645Field.SHUTTER, f.exposureTime),
                    fNumber = has(Pentax645Field.APERTURE, f.fNumber),
                    compensationEv = has(Pentax645Field.EXPOSURE_COMP, f.compensationEv),
                    spotMetered = has(Pentax645Field.METERING, f.spotMetered),
                    focalLengthMm = has(Pentax645Field.FOCAL_LENGTH, f.focalLength),
                    iso = has(Pentax645Field.ISO, f.iso),
                    date = has(Pentax645Field.DATE, f.day?.let { Pentax645Frame.formatDate(it, dateStampFormat) }),
                    time = has(Pentax645Field.TIME, f.day?.let { Pentax645Frame.formatTime(it, timeStampFormat) }),
                    flipped = pentax645Flip,
                    fieldOrder = pentax645Order.map { it.key },
                    color = frameColor,
                    autoColor = frameColorAuto,
                    matchColor = frameColorMatch,
                    style = if (kind == PhotoFrame.CONTAX_645) FilmFrameStyle.CONTAX_645 else FilmFrameStyle.PENTAX_645,
                ),
            ),
        )
    }
}

/** What the shot is called in a frame. */
internal val CameraSettings.imprintMode: String
    get() = when {
        monoMode -> "BW"
        filmMode -> "FILM"
        else -> "LOOK"
    }

// ---- The light leak of the photo editor: the shot's own, or a random one ----

/** Of a leak that is added in the editor. */
internal const val NEW_LEAK_STRENGTH = 60f

/** There is one, on or off. */
internal val DevelopParams.hasLeak: Boolean get() = filmLeaks.isNotEmpty()
internal val DevelopParams.leakOn: Boolean get() = filmLeaks.any { it.enabled }

/** 0..100; the shot's own leak has 100. */
internal val DevelopParams.leakStrength: Float get() = filmLeaks.firstOrNull()?.strength ?: 0f

/** Turning it switches it on; without a leak nothing happens ([anotherLeak]). */
internal fun DevelopParams.withLeakStrength(v: Float): DevelopParams =
    copy(filmLeaks = filmLeaks.map { it.copy(strength = v.coerceIn(0f, 100f), enabled = true) })

/** Off keeps the leak and its strength. */
internal fun DevelopParams.withLeak(on: Boolean): DevelopParams = copy(filmLeaks = filmLeaks.map { it.copy(enabled = on) })

/**
 * Another random leak in place of the one there is, as strong as that; the first one for a photo without. [width] x [height]: the
 * whole photo as it was decoded. It is laid into the photo's crop.
 */
internal fun DevelopParams.anotherLeak(width: Int, height: Int, shortSideSprockets: Boolean, seed: Double = FilmLeaks.newSeed()): DevelopParams {
    val leak = shotLeak(seed, width, height, crop, shortSideSprockets)
    // An id of its own, so that the same edit read back is the same one (Edits.decodeFull).
    return copy(filmLeaks = listOf(leak.copy(id = "leak-0", strength = if (hasLeak) leakStrength else NEW_LEAK_STRENGTH)))
}

/**
 * The camera's random leak for a photo [width] x [height] with [crop]: drawn for the picture's own shape and laid into the crop, so
 * that one from an edge is at its edge.
 */
private fun shotLeak(seed: Double, width: Int, height: Int, crop: CropRect, shortSideSprockets: Boolean): FilmLeak {
    val aspect = width.toFloat() / height.coerceAtLeast(1) * (crop.right - crop.left) / (crop.bottom - crop.top).coerceAtLeast(1e-3f)
    return FilmLeaks.fitToCrop(
        FilmLeaks.randomForCamera(aspect, seed, shortSideSprockets), crop.left, crop.top, crop.right, crop.bottom,
    )
}
