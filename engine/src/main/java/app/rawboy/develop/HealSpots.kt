package app.rawboy.develop

import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.roundToInt

/** How a healing/retouch stroke repairs pixels inside its mask (mirrors web's HealMode & Swift's HealMode). */
enum class HealMode(val key: String, val label: String, val nativeCode: Float) {
    /** Seamless Poisson cloning in log-RGB: preserves donor texture and local shading while matching boundary tone. */
    HEAL("heal", "Heal", 0f),
    /** Direct feathered linear-RGB copy from source: edge-safe near eyelids, jawlines, collars, horizons. */
    CLONE("clone", "Clone", 1f),
    /** High-pass donor texture + harmonic smooth tone fill: best for isolated blemishes on uniform skin. */
    SPOT("spot", "Spot", 2f),
    /**
     * Flattens a raised bump's highlight and shadow (side light), keeping its colour and finest grain; no donor, since
     * bumps come in patches where the skin next to one is as bumpy. What the web's Find bumps adds.
     */
    RELIEF("relief", "Bump", 3f),
    ;

    companion object {
        fun fromKey(key: String?): HealMode? = entries.firstOrNull { it.key == key }
    }
}

/**
 * Healing / clone brush (Pro): strokes painted over dust, blemishes, stray hairs and unwanted objects.
 * Port of web's HealSpots.ts and Swift's HealSpots.swift; the edits JSON is identical. A tap is a disk, a drag a
 * continuous polyline capsule solved as a single unified domain in full-resolution linear Rec.2020 pixels
 * (`engine/src/main/cpp/blemish.cpp`).
 *
 * Spots belong to one photo's content: they reset for each new photo and presets don't keep them (edits files do).
 */
data class HealSpot(
    val id: String = Masks.newId(),
    val x: Float,
    val y: Float,
    val radius: Float,
    /** Explicit source anchor [sx, sy] in image fractions, or null for smart auto-source. */
    val source: List<Float>? = null,
    val feather: Float = HealSpots.DEFAULT_FEATHER,
    val opacity: Float = HealSpots.DEFAULT_OPACITY,
    val mode: HealMode = HealSpots.DEFAULT_MODE,
    /** Flat x, y pairs extending the stroke past (x, y). */
    val path: List<Float> = emptyList(),
)

object HealSpots {
    /** Maximum retouch strokes per photo (incremental healing keeps large counts fast). */
    const val MAX_SPOTS = 512
    /** Points per stroke (a longer drag stops adding). */
    const val MAX_POINTS = 1500
    /** The brush radius range, fractions of the image's long side (the engine floors a disk at 2 px). */
    const val RADIUS_MIN = 0.0004f
    const val RADIUS_MAX = 0.05f
    /** A new brush's radius, until the user picks another. */
    const val DEFAULT_RADIUS = 0.004f
    const val DEFAULT_FEATHER = 75f
    const val DEFAULT_OPACITY = 100f
    val DEFAULT_MODE = HealMode.HEAL

    /** Brush size slider 0..100 <-> radius, exponential so small spots are easy to set. */
    fun sizeValue(r: Float): Float =
        (100.0 * ln(r.coerceIn(RADIUS_MIN, RADIUS_MAX).toDouble() / RADIUS_MIN) / ln(RADIUS_MAX.toDouble() / RADIUS_MIN)).toFloat()

    fun sizeRadius(v: Float): Float =
        (RADIUS_MIN * (RADIUS_MAX.toDouble() / RADIUS_MIN).pow(v.coerceIn(0f, 100f) / 100.0)).toFloat()

    // Edits JSON (shared with web's Edits.ts & Swift's HealSpots.swift: `healSpots`, ids not stored).

    fun toJson(spots: List<HealSpot>): JSONArray = JSONArray(
        spots.map { s ->
            JSONObject().apply {
                put("x", num(s.x))
                put("y", num(s.y))
                put("radius", num(s.radius))
                put("source", s.source?.takeIf { it.size >= 2 }?.let { JSONArray(listOf(num(it[0]), num(it[1]))) } ?: JSONObject.NULL)
                put("feather", num(s.feather))
                put("opacity", num(s.opacity))
                put("mode", s.mode.key)
                put("path", JSONArray(s.path.map { num(it) }))
            }
        },
    )

    /** Spots from untrusted JSON: invalid ones are dropped, at most [MAX_SPOTS] kept, values brought into range. */
    fun parse(v: Any?): List<HealSpot> {
        val a = v as? JSONArray ?: return emptyList()
        val out = ArrayList<HealSpot>(minOf(a.length(), MAX_SPOTS))
        for (i in 0 until a.length()) {
            val o = a.opt(i) as? JSONObject ?: continue
            val x = fin(o.opt("x")) ?: continue
            val y = fin(o.opt("y")) ?: continue
            val r = fin(o.opt("radius")) ?: continue
            val srcArr = o.optJSONArray("source")
            val source = if (srcArr != null && srcArr.length() >= 2) {
                val sx = fin(srcArr.opt(0))
                val sy = fin(srcArr.opt(1))
                if (sx != null && sy != null) listOf(sx.coerceIn(0f, 1f), sy.coerceIn(0f, 1f)) else null
            } else {
                null
            }
            val pathArr = o.optJSONArray("path")
            val path = if (pathArr != null) {
                val count = (minOf(pathArr.length(), MAX_POINTS * 2) / 2) * 2
                List(count) { idx -> (fin(pathArr.opt(idx)) ?: 0f).coerceIn(0f, 1f) }
            } else {
                emptyList()
            }
            val mode = HealMode.fromKey(o.opt("mode") as? String) ?: DEFAULT_MODE
            out.add(
                HealSpot(
                    x = x.coerceIn(0f, 1f),
                    y = y.coerceIn(0f, 1f),
                    radius = r.coerceIn(RADIUS_MIN, RADIUS_MAX),
                    source = source,
                    feather = fin(o.opt("feather"))?.coerceIn(0f, 100f) ?: DEFAULT_FEATHER,
                    opacity = fin(o.opt("opacity"))?.coerceIn(0f, 100f) ?: DEFAULT_OPACITY,
                    mode = mode,
                    path = path,
                ),
            )
            if (out.size >= MAX_SPOTS) break
        }
        return out
    }

    /**
     * Packs unified polyline strokes for `rawboy::syncHealing` / `rawboy::unpackPolyStrokes`:
     *   per stroke: `[pointCount, radiusPx, hasSource(1/0), srcX, srcY, feather01, opacity01, modeCode, x0, y0, ...]`
     */
    fun packStrokes(spots: List<HealSpot>, width: Int, height: Int): FloatArray {
        val w = width.toFloat()
        val h = height.toFloat()
        val long = max(w, h)
        val total = spots.sumOf { 10 + (it.path.size / 2) * 2 }
        val out = FloatArray(total)
        var k = 0
        for (s in spots) {
            val extraPts = s.path.size / 2
            val src = s.source?.takeIf { it.size >= 2 }
            out[k++] = (1 + extraPts).toFloat()
            out[k++] = max(2f, s.radius * long)
            out[k++] = if (src != null) 1f else 0f
            out[k++] = if (src != null) src[0] * w else 0f
            out[k++] = if (src != null) src[1] * h else 0f
            out[k++] = s.feather.coerceIn(0f, 100f) / 100f
            out[k++] = s.opacity.coerceIn(0f, 100f) / 100f
            out[k++] = s.mode.nativeCode
            out[k++] = s.x * w
            out[k++] = s.y * h
            var i = 0
            while (i + 1 < extraPts * 2) {
                out[k++] = s.path[i] * w
                out[k++] = s.path[i + 1] * h
                i += 2
            }
        }
        return out
    }

    /** A key that changes whenever the healing the spots ask for does (ids don't count). */
    fun key(spots: List<HealSpot>): String {
        fun f(v: Float, digits: Int) = String.format(Locale.ROOT, "%.${digits}f", v.toDouble())
        return spots.joinToString(";") { s ->
            val src = s.source?.takeIf { it.size >= 2 }?.let { "${f(it[0], 5)},${f(it[1], 5)}" } ?: "-"
            val path = if (s.path.isEmpty()) "" else ",${s.path.size}:${s.path.joinToString(" ") { f(it, 4) }}"
            "${s.mode.key.first()}:${f(s.x, 5)},${f(s.y, 5)},${f(s.radius, 5)},$src,${s.feather.roundToInt()},${s.opacity.roundToInt()}$path"
        }
    }

    private fun fin(v: Any?): Float? = (v as? Number)?.toFloat()?.takeIf { it.isFinite() }

    private fun num(f: Float): Double = f.toString().toDouble()
}
