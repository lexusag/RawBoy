package app.rawboy.lens

import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Unified multi-lens zoom policy ("Zoom" mode): picks the physical lens, per-lens digital crop and whether to use
 * high-res (48/50 MP) sensor readout for a requested zoom factor normalized to the main wide lens (`W = 1.0x`).
 *
 * Bigger-sensor-first rules:
 * - Below 1.0x: use UW; switch to W as soon as zoom reaches 1.0x (never stretch UW past 1.0x).
 * - From 1.0x up to T's native optical factor: stay on W (largest sensor) and enable 48/50 MP sensor crop once
 *   `digitalZoom >= HI_RES_MIN_DIGITAL_ZOOM` where supported (in good light on Android so low light keeps burst merge).
 * - At/above T's native factor: switch to T in normal light; in low light, stick to the lower-aperture (brighter,
 *   larger) lens when T's aperture is meaningfully slower (`tele.fNumber >= wide.fNumber * LOW_LIGHT_APERTURE_RATIO`),
 *   unless the user explicitly tapped a lens preset.
 *
 * Pure Kotlin so every rule is unit-tested on the JVM (mirrors iOS `ZoomPolicy.swift`).
 */
object ZoomPolicy {
    /** Minimum per-lens digital zoom that engages automatic 48/50 MP full-sensor crop (e.g. 2x on 50 MP = 12.5 MP). */
    const val HI_RES_MIN_DIGITAL_ZOOM = 1.4f

    /** Pixel count threshold to consider a sensor high-resolution (48 MP / 50 MP) for 2x optical-quality crop. */
    const val HI_RES_MIN_PIXELS = 36_000_000

    /** Downward hysteresis factor when zooming out across a lens boundary (avoids thrashing right on the edge). */
    const val DOWN_HYSTERESIS = 0.94f

    /** Upward tolerance so tapping or pinching right onto a lens's native factor switches cleanly. */
    const val UP_TOLERANCE = 1.02f

    /** In low light, stay on the wider-aperture lens when the tele f-number is at least this multiple of wide's. */
    const val LOW_LIGHT_APERTURE_RATIO = 1.15f

    /** Hard lower bound on zoom factor. */
    const val MIN_FLOOR = 0.4f

    /** Default minimum upper bound on unified zoom. */
    const val BASE_MAX_ZOOM = 10f

    /** One physical camera lens on the current side. */
    data class Lens(
        /** Lens label ("UW", "W", "T", "T2"...). */
        val id: String,
        /** Optical zoom factor relative to W (`1.0`). */
        val factor: Float,
        /** Lens f-number (aperture), e.g. `1.68`, `2.8`; `0` if unknown. */
        val fNumber: Float = 0f,
        /** Physical sensor area in mm²; `0` if unknown. */
        val sensorAreaMm2: Float = 0f,
        /** Largest photo pixel count the sensor offers (e.g. `50_000_000`, `12_000_000`). */
        val maxPixels: Int = 12_000_000,
        /** True when full-res sensor crop is usable on this lens right now (e.g. `maxResSize != null && raw && !lowLight`). */
        val supportsHiResCrop: Boolean = false,
    )

    /** A zoom preset button shown in the lens/zoom pill bar. */
    data class Preset(
        /** Target unified zoom factor (relative to W = 1.0). */
        val factor: Float,
        /** Short display text without trailing "x" (e.g. "0.5", "1", "2", "5"). */
        val label: String,
        /** Physical lens this preset belongs to (used when tapped explicitly). */
        val lensId: String,
        /** True for a virtual in-sensor crop preset (e.g. 2x on a 48/50 MP W sensor). */
        val isSensorCrop: Boolean = false,
    )

    /** Resolved lens + crop + high-res state for a requested zoom. */
    data class Decision(
        val lensId: String,
        val displayZoom: Float,
        val digitalZoom: Float,
        val useHiRes: Boolean,
    )

    /** Normalized crop rect `(left, top, right, bottom)` in `0..1` coordinates. */
    data class CropEdges(val left: Float, val top: Float, val right: Float, val bottom: Float)

    /** Valid unified zoom range for [lenses]. */
    fun zoomRange(lenses: List<Lens>): ClosedFloatingPointRange<Float> {
        if (lenses.isEmpty()) return 1f..BASE_MAX_ZOOM
        val lo = max(MIN_FLOOR, lenses.minOf { it.factor })
        val hi = max(BASE_MAX_ZOOM, lenses.maxOf { it.factor } * 3f)
        return lo..hi
    }

    /**
     * Picks the physical lens, per-lens digital crop and high-res mode for [targetZoom].
     * - [currentLensId]: currently active lens (used for downward hysteresis across boundaries).
     * - [lowLight]: when true, prefers the lower-aperture (brighter) lens over a slower telephoto lens.
     * - [explicitLensId]: non-null when the user explicitly tapped a preset/lens pill (always honours that lens).
     */
    fun decide(
        targetZoom: Float,
        lenses: List<Lens>,
        currentLensId: String?,
        lowLight: Boolean,
        explicitLensId: String? = null,
    ): Decision {
        if (lenses.isEmpty()) {
            val z = max(1f, targetZoom)
            return Decision("W", z, z, false)
        }
        val sorted = lenses.sortedBy { it.factor }
        val range = zoomRange(sorted)
        val clamped = targetZoom.coerceIn(range.start, range.endInclusive)

        if (explicitLensId != null) {
            val lens = sorted.firstOrNull { it.id == explicitLensId }
            if (lens != null) {
                val z = max(clamped, lens.factor)
                val digital = max(1f, z / max(lens.factor, 0.01f))
                val hiRes = lens.supportsHiResCrop && digital >= HI_RES_MIN_DIGITAL_ZOOM
                return Decision(lens.id, z, digital, hiRes)
            }
        }

        val wide = sorted.firstOrNull { it.id == "W" }
            ?: sorted.minBy { abs(it.factor - 1f) }
        val current = currentLensId?.let { id -> sorted.firstOrNull { it.id == id } }

        val chosen = if (clamped < wide.factor) {
            val switchDown = if (current?.id == wide.id) wide.factor * DOWN_HYSTERESIS else wide.factor * 0.98f
            when {
                clamped < switchDown -> sorted.lastOrNull { it.factor <= clamped * UP_TOLERANCE && it.factor < wide.factor }
                    ?: sorted.first().takeIf { it.factor < wide.factor }
                    ?: wide
                else -> wide
            }
        } else {
            val teleCandidates = sorted.filter { it.factor > wide.factor * 1.05f }
            val eligibleTele = teleCandidates.lastOrNull { tele ->
                val threshold = if (current?.id == tele.id) tele.factor * DOWN_HYSTERESIS else tele.factor / UP_TOLERANCE
                clamped >= threshold
            }
            when {
                eligibleTele != null && !(lowLight && prefersWiderAperture(wide, eligibleTele)) -> eligibleTele
                else -> wide
            }
        }

        val digital = max(1f, clamped / max(chosen.factor, 0.01f))
        val hiRes = chosen.supportsHiResCrop && digital >= HI_RES_MIN_DIGITAL_ZOOM
        return Decision(chosen.id, clamped, digital, hiRes)
    }

    /**
     * True when [wide] has a meaningfully wider (smaller f-number) aperture than [tele], so in low light sticking to
     * [wide] collects more light and produces less noise than switching to the darker [tele] lens.
     */
    fun prefersWiderAperture(wide: Lens, tele: Lens): Boolean =
        wide.fNumber > 0f && tele.fNumber > 0f && tele.fNumber >= wide.fNumber * LOW_LIGHT_APERTURE_RATIO

    /** Standard nominal optical zoom stops shown on preset pills. */
    private val NOMINAL_PRESET_STOPS = floatArrayOf(2f, 3f, 3.5f, 5f, 10f)

    /**
     * Snaps a lens's optical [factor] to a nearby standard preset stop (e.g. `4.52` → `5`, `9.03` → `10`) when it
     * sits within 11% below (or 3% above) that nominal stop. Continuous pinching still switches at the lens's real
     * optical [factor] so there is zero FOV jump, while preset pills show the expected nominal stops (`0.5`, `1`, `2`, `5`, `10`).
     */
    fun nominalPresetFactor(factor: Float): Float {
        if (factor <= 0.65f) return if (abs(factor - 0.5f) <= 0.08f) 0.5f else factor
        if (abs(factor - 1f) <= 0.08f) return 1f
        for (stop in NOMINAL_PRESET_STOPS) {
            if (factor in (stop * 0.89f)..(stop * 1.03f)) return stop
        }
        return factor
    }

    /**
     * Preset pills for Zoom mode: one per physical lens (snapped to nominal optical stops where close), plus a virtual
     * 2x sensor-crop preset on W whenever W has a 48/50 MP sensor and no physical lens already sits near 2x.
     */
    fun presets(lenses: List<Lens>): List<Preset> {
        val sorted = lenses.sortedBy { it.factor }
        val out = sorted.map {
            val pf = nominalPresetFactor(it.factor)
            Preset(pf, formatFactor(pf), it.id, isSensorCrop = false)
        }.toMutableList()
        val wide = sorted.firstOrNull { it.id == "W" }
        if (wide != null && wide.maxPixels >= HI_RES_MIN_PIXELS && sorted.none { abs(it.factor - 2f) < 0.35f }) {
            val twoX = Preset(2f, "2", wide.id, isSensorCrop = true)
            val idx = out.indexOfFirst { it.factor > 2f }.let { if (it < 0) out.size else it }
            out.add(idx, twoX)
        }
        return out
    }

    /** Index of the active preset pill for the current [displayZoom] (the highest preset <= displayZoom + tolerance). */
    fun activePresetIndex(displayZoom: Float, presets: List<Preset>): Int {
        if (presets.isEmpty()) return 0
        var best = 0
        for (i in presets.indices) {
            if (displayZoom + 0.05f >= presets[i].factor) best = i
        }
        return best
    }

    /** Formats a zoom factor cleanly: "0.5", "1", "1.7", "2", "5", "10". */
    fun formatFactor(z: Float): String {
        if (z >= 9.95f) return z.roundToInt().toString()
        val rounded = (z * 10f).roundToInt() / 10f
        if (abs(rounded - rounded.roundToInt()) < 0.05f) return rounded.roundToInt().toString()
        return String.format(Locale.US, "%.1f", rounded)
    }

    /** Maps a normalised coordinate [v] in the zoomed viewfinder back into the unzoomed sensor frame. */
    fun unzoom(v: Float, digitalZoom: Float): Float {
        val z = max(1f, digitalZoom)
        return 0.5f + (v - 0.5f) / z
    }

    /** Centre crop edges `(left, top, right, bottom)` in normalised `0..1` coordinates for [digitalZoom]. */
    fun cropEdges(digitalZoom: Float): CropEdges {
        if (digitalZoom <= 1.001f) return CropEdges(0f, 0f, 1f, 1f)
        val half = 0.5f / digitalZoom
        return CropEdges(0.5f - half, 0.5f - half, 0.5f + half, 0.5f + half)
    }
}
