package app.rawboy.session

import app.rawboy.raw.BlackFix
import org.json.JSONArray
import org.json.JSONObject

/**
 * What a photo's develop depends on besides its [app.rawboy.develop.DevelopParams]: how the raw's black was taken off, and how
 * the grain was scaled. RawBoy Camera sets these by phone and by its settings at the shutter, so a shot opened again without
 * them comes out with other shadows and another grain. [DEFAULT] is what Pro and Auto work with.
 */
data class RenderContext(
    /** `RawImage.open`'s extraBlack. */
    val extraBlack: Float = 0f,
    val black: BlackFix = BlackFix.LIBRAW,
    /** `ShaderParams.from`'s grain factors. */
    val grainSize: Float = 1f,
    val grainStrength: Float = 1f,
) {
    fun toJson(): JSONObject = JSONObject()
        .put("extraBlack", num(extraBlack))
        .put("blackExact", black.exact)
        .put("blackPedestal", num(black.pedestal))
        .put("blackOffset", JSONArray(black.offset.map { num(it) }))
        .put("clipPlateau", black.clipPlateau)
        .put("grainSize", num(grainSize))
        .put("grainStrength", num(grainStrength))

    companion object {
        val DEFAULT = RenderContext()

        /** [o] from [toJson]; what is missing or makes no sense has its default. */
        fun parse(o: JSONObject?): RenderContext {
            if (o == null) return DEFAULT
            fun f(key: String, or: Float) = o.optDouble(key).toFloat().takeIf { it.isFinite() } ?: or
            val offset = o.optJSONArray("blackOffset")
            val pedestal = f("blackPedestal", 0f)
            return RenderContext(
                extraBlack = f("extraBlack", 0f),
                black = BlackFix(
                    exact = o.optBoolean("blackExact"),
                    pedestal = if (pedestal >= 0f || pedestal == BlackFix.AUTO_PEDESTAL) pedestal else 0f,
                    offset = FloatArray(3) { offset?.optDouble(it)?.toFloat()?.takeIf { v -> v.isFinite() } ?: 0f },
                    clipPlateau = o.optBoolean("clipPlateau"),
                ),
                grainSize = f("grainSize", 1f).coerceAtLeast(0f),
                grainStrength = f("grainStrength", 1f).coerceAtLeast(0f),
            )
        }

        /** Floats via their shortest decimal, so 0.1 is written as 0.1 and read back the same. */
        private fun num(f: Float): Double = f.toString().toDouble()
    }
}
