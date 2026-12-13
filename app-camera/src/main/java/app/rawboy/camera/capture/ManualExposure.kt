package app.rawboy.camera.capture

import kotlin.math.roundToLong

/**
 * ISO and shutter speed set by hand (photo mode; port of iOS `ManualExposure.swift`): both are held once either is set,
 * the other at the value it had.
 *
 * The develop holds the exposure it had when the hand took over ([developEv]) and never meters again, so a frame made
 * darker or brighter by hand stays so, in the viewfinder and in the photo. It reaches the develop the way AE LOCK's
 * does: as the held exposure of the live develop and of the shot ([app.rawboy.camera.ShotDevelop.autoBase]).
 */
data class ManualExposure private constructor(
    val exposureNs: Long,
    val iso: Int,
    /** AE's metered exposure when the hand took over (s x ISO): what the raw's EV is counted from. */
    val meteredGain: Double,
    /** The develop's exposure (EV) from then on. */
    val developEv: Float,
    /** The current camera's ISO and time ranges (another lens: [moved]). */
    val isoRange: IntRange,
    val exposureRangeNs: LongRange,
    /** What the user set: kept while a camera with a narrower range holds the nearest it can. */
    val wantedIso: Int,
    val wantedExposureNs: Long,
) {
    /** The ISO scale moved: the shutter stays where it is. */
    fun withIso(value: Int): ManualExposure {
        val v = value.coerceIn(isoRange)
        return copy(iso = v, wantedIso = v)
    }

    /** The shutter scale moved: the ISO stays where it is. */
    fun withShutter(ns: Long): ManualExposure {
        val v = ns.coerceIn(exposureRangeNs)
        return copy(exposureNs = v, wantedExposureNs = v)
    }

    /**
     * The same hand on another camera: the wanted ISO and time, each at the nearest that camera takes. The develop's
     * held exposure stays, so the same values give the same development. null where the ranges say nothing.
     */
    fun moved(isoRange: IntRange, exposureRangeNs: LongRange): ManualExposure? {
        if (isoRange.last <= 0 || exposureRangeNs.last <= 0L) return null
        return copy(
            isoRange = isoRange,
            exposureRangeNs = exposureRangeNs,
            iso = wantedIso.coerceIn(isoRange),
            exposureNs = wantedExposureNs.coerceIn(exposureRangeNs),
        )
    }

    /** This camera can't take what was set: it holds the nearest it can. */
    val isClamped: Boolean get() = iso != wantedIso || exposureNs != wantedExposureNs

    /** EV the raw gets over the metered exposure at these values. */
    val capturedEv: Float get() = ExposureProgram.capturedEv(exposureNs, iso, meteredGain)

    /** The values as one exposure (the still's and, through [preview], the viewfinder's). */
    val exposure: ExposureProgram.Exposure get() = ExposureProgram.Exposure(exposureNs, iso)

    companion object {
        /** The scales' third stops; every third one (from the first) is a full stop. */
        val ISO_STOPS = intArrayOf(
            25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250,
            1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10_000, 12_800, 16_000, 20_000, 25_600,
        )

        /** The stops as cameras name them: the time is 1 / divisor s. */
        private val SHUTTER_DIVISORS = doubleArrayOf(
            8000.0, 6400.0, 5000.0, 4000.0, 3200.0, 2500.0, 2000.0, 1600.0, 1250.0, 1000.0, 800.0, 640.0, 500.0,
            400.0, 320.0, 250.0, 200.0, 160.0, 125.0, 100.0, 80.0, 60.0, 50.0, 40.0, 30.0, 25.0, 20.0, 15.0, 13.0, 10.0, 8.0,
            6.0, 5.0, 4.0, 10.0 / 3, 2.5, 2.0, 5.0 / 3, 1.25, 1.0, 1.0 / 1.3, 0.625, 0.5,
        )
        val SHUTTER_STOPS_NS: LongArray = LongArray(SHUTTER_DIVISORS.size) { (1e9 / SHUTTER_DIVISORS[it]).roundToLong() }

        /** Index of 1 s in [SHUTTER_STOPS_NS]. */
        const val ONE_SECOND_STOP = 39

        /** Index of ISO 100 in [ISO_STOPS]. */
        const val ISO_100_STOP = 6

        /**
         * Takes over without changing the picture. [shown]: the ISO and time the readout shows (the next photo's, with
         * the Exposure setting in them). [meteredGain]: AE's own exposure (s x ISO). [autoEv]: the auto develop's
         * exposure for a frame at AE's exposure; [exposureEv]: the Exposure setting it showed on top, which ends here.
         * null before the camera has said what it meters.
         */
        fun takeOver(
            shown: ExposureProgram.Exposure,
            meteredGain: Double,
            autoEv: Float,
            exposureEv: Float,
            isoRange: IntRange,
            exposureRangeNs: LongRange,
        ): ManualExposure? {
            if (shown.exposureNs <= 0L || shown.iso <= 0 || meteredGain <= 0.0 || !meteredGain.isFinite() ||
                isoRange.last <= 0 || exposureRangeNs.last <= 0L
            ) return null
            val ns = shown.exposureNs.coerceIn(exposureRangeNs)
            val iso = shown.iso.coerceIn(isoRange)
            return ManualExposure(
                exposureNs = ns,
                iso = iso,
                meteredGain = meteredGain,
                developEv = autoEv + exposureEv - ExposureProgram.capturedEv(ns, iso, meteredGain),
                isoRange = isoRange,
                exposureRangeNs = exposureRangeNs,
                wantedIso = iso,
                wantedExposureNs = ns,
            )
        }

        /** The stops within [lo]..[hi] (and the nearest one beyond each end, which the setters clamp), as indices. */
        fun isoIndices(lo: Int, hi: Int): IntRange = indices(ISO_STOPS.size, { ISO_STOPS[it].toDouble() }, lo.toDouble(), hi.toDouble())

        fun shutterIndices(lo: Long, hi: Long): IntRange =
            indices(SHUTTER_STOPS_NS.size, { SHUTTER_STOPS_NS[it].toDouble() }, lo.toDouble(), hi.toDouble())

        private fun indices(count: Int, at: (Int) -> Double, lo: Double, hi: Double): IntRange {
            val low = (count - 1 downTo 0).firstOrNull { at(it) <= lo } ?: 0
            val high = (0 until count).firstOrNull { at(it) >= hi } ?: (count - 1)
            return low..maxOf(low, high)
        }

        /** The stop of [values] nearest [value] on a log scale. */
        fun nearestStop(value: Double, values: (Int) -> Double, count: Int): Int {
            if (value <= 0.0) return 0
            var best = 0
            var bestDistance = Double.MAX_VALUE
            for (i in 0 until count) {
                val d = kotlin.math.abs(kotlin.math.ln(values(i) / value))
                if (d < bestDistance) {
                    best = i
                    bestDistance = d
                }
            }
            return best
        }

        fun nearestIsoStop(iso: Int): Int = nearestStop(iso.toDouble(), { ISO_STOPS[it].toDouble() }, ISO_STOPS.size)

        fun nearestShutterStop(ns: Long): Int = nearestStop(ns.toDouble(), { SHUTTER_STOPS_NS[it].toDouble() }, SHUTTER_STOPS_NS.size)

        /**
         * What the viewfinder streams for [manual]: its time up to [maxPreviewNs] (so the picture keeps moving at a long
         * shutter speed), the ISO raised to make up the light up to [isoMax], within [isoMin]. The rest is digital: the
         * viewfinder multiplies the frames by [previewShortfall].
         */
        fun preview(manual: ExposureProgram.Exposure, isoMin: Int, isoMax: Int, maxPreviewNs: Long): ExposureProgram.Exposure {
            if (manual.exposureNs <= maxPreviewNs) return manual
            val iso = (manual.iso.toDouble() * manual.exposureNs / maxPreviewNs).roundToLong()
                .coerceIn(isoMin.toLong(), maxOf(isoMin, isoMax).toLong()).toInt()
            return ExposureProgram.Exposure(maxPreviewNs, maxOf(iso, manual.iso))
        }

        /** How much brighter [manual]'s raw is than a viewfinder frame at [preview] (>= 1). */
        fun previewShortfall(manual: ExposureProgram.Exposure, preview: ExposureProgram.Exposure): Float =
            if (preview.gain > 0.0) (manual.gain / preview.gain).toFloat().coerceAtLeast(1f) else 1f
    }
}
