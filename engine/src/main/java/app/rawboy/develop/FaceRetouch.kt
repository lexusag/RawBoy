package app.rawboy.develop

import app.rawboy.retouch.PortraitWeights
import org.json.JSONObject

/** One retouch value of a face, 0..100; [key] is its name in the files. */
enum class FaceValue(val key: String) {
    /** The natural mix of all the skin's values but shine; the others come on top of it. */
    AMOUNT("amount"),
    BLEMISHES("blemishes"),
    SKIN_EVEN("skinEven"),
    REDNESS("redness"),
    UNDER_EYES("underEyes"),
    LINES("lines"),
    SHINE("shine"),

    /** Eyes and teeth: none of them is in the amount. */
    WHITES("whites"),
    IRIS_LIGHT("irisLight"),
    IRIS_COLOR("irisColor"),
    SHARPNESS("sharpness"),
    TEETH("teeth"),
}

/** How one face is retouched; all zero changes nothing. */
data class FaceValues(private val values: List<Float> = List(FaceValue.entries.size) { 0f }) {
    operator fun get(v: FaceValue): Float = values[v.ordinal]

    fun with(v: FaceValue, to: Float) = FaceValues(values.toMutableList().also { it[v.ordinal] = to.coerceIn(0f, 100f) })

    val isActive: Boolean get() = values.any { it > 0f }

    /** The skin's part. A slider adds to what the amount gives, so moving one never changes the others. */
    val skin: PortraitWeights
        get() = PortraitWeights.of(
            DevelopParams(
                portraitRetouch = this[FaceValue.AMOUNT], retouchBlemishes = this[FaceValue.BLEMISHES], retouchSkinEven = this[FaceValue.SKIN_EVEN],
                retouchRedness = this[FaceValue.REDNESS], retouchUnderEye = this[FaceValue.UNDER_EYES], retouchLines = this[FaceValue.LINES],
                retouchShine = this[FaceValue.SHINE],
            ),
        )

    fun toJson() = JSONObject().also { o -> for (v in FaceValue.entries) if (this[v] != 0f) o.put(v.key, Masks.num(this[v])) }

    companion object {
        val NONE = FaceValues()

        fun parse(v: Any?): FaceValues {
            val o = v as? JSONObject ?: return NONE
            var out = NONE
            for (k in FaceValue.entries) (o.opt(k.key) as? Number)?.toFloat()?.takeIf(Float::isFinite)?.let { out = out.with(k, it) }
            return out
        }
    }
}

/**
 * The retouch of a photo's faces (RawBoy Camera's photo editor; port of Swift's FaceRetouch.swift, the JSON is identical): one set of
 * values for [all] of them, and sets of their [own] for some, by the [roster]'s numbers. Rendered through a RetouchMap made from the
 * faces found in the photo ([app.rawboy.retouch.FaceWork]); not in presets.
 */
data class FaceRetouch(
    /** The faces as they were found when a value was last set. */
    val roster: FaceRoster = FaceRoster(),
    /** For every face without values of its own. */
    val all: FaceValues = FaceValues.NONE,
    val own: Map<Int, FaceValues> = emptyMap(),
) {
    operator fun get(face: Int): FaceValues = own[face] ?: all

    val isActive: Boolean get() = all.isActive || own.values.any { it.isActive }

    /** Sets [value] of [face], or with null of every face; [roster] is the photo's faces now. */
    fun set(value: FaceValue, v: Float, face: Int?, roster: FaceRoster): FaceRetouch = changed(face, roster) { it.with(value, v) }

    private fun changed(face: Int?, now: FaceRoster, edit: (FaceValues) -> FaceValues): FaceRetouch {
        val all = if (face == null) edit(all) else all
        val own = if (face == null) own.mapValues { edit(it.value) } else own + (face to edit(this[face]))
        // Without a value there is nothing to keep: the photo counts as not edited.
        return FaceRetouch(now, all, own.filterValues { it != all }).takeIf { it.isActive } ?: NONE
    }

    internal fun toJson(): JSONObject = if (!isActive) JSONObject() else JSONObject()
        .put("all", all.toJson())
        .put("own", JSONObject().also { o -> for ((id, v) in own) o.put(id.toString(), v.toJson()) })
        .put("roster", roster.toJson())

    companion object {
        val NONE = FaceRetouch()

        /** [values] for every face, whichever they are: edits pasted on another photo, where nobody is recognised. */
        fun of(values: FaceValues, roster: FaceRoster = FaceRoster()): FaceRetouch = if (values.isActive) FaceRetouch(roster, values) else NONE

        internal fun parse(v: Any?): FaceRetouch {
            val o = v as? JSONObject ?: return NONE
            val roster = FaceRoster.parse(o.opt("roster"))
            val own = HashMap<Int, FaceValues>()
            o.optJSONObject("own")?.let { values ->
                for (k in values.keys()) k.toIntOrNull()?.takeIf { roster[it] != null }?.let { own[it] = FaceValues.parse(values.opt(k)) }
            }
            return FaceRetouch(roster, FaceValues.parse(o.opt("all")), own).takeIf { it.isActive } ?: NONE
        }
    }
}
