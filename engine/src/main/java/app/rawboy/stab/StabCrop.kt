package app.rawboy.stab

import app.rawboy.motion.MotionData

/**
 * How much of the picture a stabilized video keeps. 4:3 recordings shown as 16:9 have their margin above and below
 * and keep [CROP_16_9] of the width; a video kept at its own aspect (RawBoy Video's 16:9 takes) gets the widest crop
 * whose smoothed path stays inside it, from [CROP_MAX] down to [CROP].
 */
object StabCrop {
    /** The tightest crop when the output has the source's aspect: the share of each side kept for a shaky clip. */
    const val CROP = 0.7

    /** The widest crop a same-aspect clip gets, when its smoothed path never needs more margin than that. */
    const val CROP_MAX = 0.9

    /** Horizontal crop for 4:3 -> 16:9 output (keeps 88% horizontal detail and ~34% vertical stabilization margin). */
    const val CROP_16_9 = 0.88

    /** Step between the crops tried, widest first. */
    private const val CROP_STEP = 0.04

    /** Share of frames that may touch the crop's edge (and follow the camera there) at a wider crop. */
    private const val EASED_OK = 0.002

    /** The crops to try for [input], widest first. */
    fun cropsFor(input: StabInput): List<Double> =
        if (input.outWidth != input.width || input.outHeight != input.height) {
            listOf(CROP_16_9)
        } else {
            val steps = ((CROP_MAX - CROP) / CROP_STEP + 1e-9).toInt()
            ((0..steps).map { Math.round((CROP_MAX - it * CROP_STEP) * 1000) / 1000.0 } + CROP).distinct()
        }

    /**
     * The plan with the widest crop that keeps the clip as smooth as the tightest would: the first of [cropsFor] whose
     * smoothed path stays inside it (at most [EASED_OK] of the frames touch the edge), else the tightest. A tripod or
     * a gentle walk keeps 90% of the picture instead of 70%. Null when no plan can be made ([StabPlan.make]).
     */
    fun plan(input: StabInput, data: MotionData, gain: FloatArray = floatArrayOf(1f, 1f)): StabPlan? {
        val crops = cropsFor(input)
        for ((i, crop) in crops.withIndex()) {
            val plan = StabPlan.make(input, data, crop, gain) ?: return null
            if (i == crops.lastIndex || plan.eased <= EASED_OK) return plan
        }
        return null
    }
}
