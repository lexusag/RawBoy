package app.rawboy.camera.edit

import app.rawboy.develop.FaceRetouch
import app.rawboy.develop.FaceValue
import app.rawboy.develop.FaceValues
import app.rawboy.develop.HealSpot
import app.rawboy.develop.HealSpots
import kotlin.math.hypot
import kotlin.math.roundToInt

/** The parts of the Retouch tab. */
internal enum class RetouchSection(
    /** English; the screen translates it. */
    val title: String,
) {
    SKIN("Skin"), EYES("Eyes & teeth"), HEAL("Heal");

    val dials: List<RetouchDial> get() = RetouchDial.entries.filter { it.section == this }
}

/** The values of the Retouch tab, all 0..100: a face's, and those of a healed spot. Pure, as [EditDial]. Port of iOS `RetouchDial.swift`. */
internal enum class RetouchDial(
    /** English; the screen translates it. */
    val title: String,
    val section: RetouchSection,
    /** null: a spot's. */
    val face: FaceValue?,
    /** A new spot's, and what ↺ goes back to; a face starts without retouch. */
    val home: Float = 0f,
    /** What becomes lighter or stronger reads as added. */
    private val adds: Boolean = false,
) : RulerScale {
    AMOUNT("Amount", RetouchSection.SKIN, FaceValue.AMOUNT),
    BLEMISHES("Blemishes", RetouchSection.SKIN, FaceValue.BLEMISHES),
    SKIN_EVEN("Skin even", RetouchSection.SKIN, FaceValue.SKIN_EVEN),
    REDNESS("Redness", RetouchSection.SKIN, FaceValue.REDNESS),
    UNDER_EYES("Under-eyes", RetouchSection.SKIN, FaceValue.UNDER_EYES),
    LINES("Lines", RetouchSection.SKIN, FaceValue.LINES),
    SHINE("Shine", RetouchSection.SKIN, FaceValue.SHINE),
    WHITES("Eye whites", RetouchSection.EYES, FaceValue.WHITES, adds = true),
    IRIS_LIGHT("Iris light", RetouchSection.EYES, FaceValue.IRIS_LIGHT, adds = true),
    IRIS_COLOR("Iris color", RetouchSection.EYES, FaceValue.IRIS_COLOR, adds = true),
    SHARPNESS("Sharpness", RetouchSection.EYES, FaceValue.SHARPNESS),
    TEETH("Teeth", RetouchSection.EYES, FaceValue.TEETH, adds = true),
    SIZE("Size", RetouchSection.HEAL, null, home = 70f),
    FEATHER("Feather", RetouchSection.HEAL, null, home = 50f),
    OPACITY("Opacity", RetouchSection.HEAL, null, home = 100f);

    override val nudge: Float get() = 5f

    fun snapped(v: Float): Float = v.roundToInt().toFloat().coerceIn(RANGE)

    override fun text(v: Float, turning: Boolean): String = (if (adds && snapped(v) > 0) "+" else "") + snapped(v).toInt()

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float =
        (start + travel / EditDial.MAJOR_SPACING * MAJOR).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> =
        EditDial.evenTicks(v, reach, range, MAJOR) { (it * MAJOR.toInt()).toString() }

    // ---- A spot's ----

    fun value(s: HealSpot): Float = when (this) {
        SIZE -> snapped(HealSpots.sizeValue(s.radius))
        FEATHER -> s.feather
        else -> s.opacity
    }

    /** [width], [height]: the photo's sides as fractions of its long one. */
    fun set(v: Float, s: HealSpot, width: Float = 1f, height: Float = 1f): HealSpot = when (this) {
        SIZE -> s.copy(radius = HealSpots.sizeRadius(v)).let { it.copy(source = clear(it, width, height)) }
        FEATHER -> s.copy(feather = v)
        OPACITY -> s.copy(opacity = v)
        else -> s
    }

    /** A source the growing spot would reach steps back, or the spot would be filled with itself. */
    private fun clear(s: HealSpot, width: Float, height: Float): List<Float>? {
        val from = s.source?.takeIf { it.size == 2 } ?: return s.source
        val away = hypot((from[0] - s.x) * width, (from[1] - s.y) * height)
        val clear = 2.2f * s.radius
        if (away <= 0 || away >= clear) return from
        val k = clear / away
        return listOf(from[0] to s.x, from[1] to s.y).map { (f, c) ->
            val far = c + (f - c) * k
            // Out of the photo: the other side of the spot.
            (if (far in 0f..1f) far else c - (f - c) * k).coerceIn(0f, 1f)
        }
    }

    companion object {
        val RANGE = 0f..100f
        private const val MAJOR = 20f
    }
}

/** What Auto gives: enough to see, not enough to notice. */
internal fun naturalRetouch(s: RetouchSection): Map<FaceValue, Float> = when (s) {
    RetouchSection.SKIN -> mapOf(FaceValue.AMOUNT to 50f)
    RetouchSection.EYES -> mapOf(
        FaceValue.WHITES to 30f, FaceValue.IRIS_LIGHT to 25f, FaceValue.IRIS_COLOR to 15f, FaceValue.SHARPNESS to 40f, FaceValue.TEETH to 30f,
    )
    RetouchSection.HEAL -> emptyMap()
}

/** The number under a value's name: of [face], or of all [faces]; null when they differ. */
internal fun FaceRetouch.shown(v: FaceValue, face: Int?, faces: List<Int>): Float? {
    if (face != null) return this[face][v]
    val values = faces.map { this[it][v] }.toSet()
    return if (values.size > 1) null else values.firstOrNull() ?: all[v]
}

/**
 * The values Copy takes: the selected face's; without one those of all, and when faces differ, of the largest. Nobody is recognised
 * in another photo, so there is one set for whoever is in it.
 */
internal fun FaceRetouch.copied(face: Int?): FaceValues {
    if (face != null) return this[face]
    if (own.isEmpty()) return all
    return roster.faces.maxByOrNull { it.place.box.area }?.let { this[it.id] } ?: all
}
