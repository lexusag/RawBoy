package app.rawboy.gl

/**
 * How much of the viewfinder's develop the phone's GPU can afford at the camera's 30 fps: a governor fed each drawn
 * frame's GPU time ([ViewfinderRenderer]). Older phones (mid-range / older Adreno and Mali GPUs) can run the full
 * develop late, so the viewfinder stutters; the phone measures itself and steps down smoothly.
 *
 * Levels, cheapest change first: [Level.FULL]; [Level.NO_COLOR_DENOISE] (the viewfinder drops the colour denoise, as
 * video already does: its coarse stages are the most taps per pixel); [Level.SCALE_75] and [Level.SCALE_50] (the
 * develop is drawn into a smaller offscreen target and bilinearly scaled onto the window). Photos and recorded videos
 * are never affected.
 *
 * Every [WINDOW] seconds the mean GPU time is checked: above [DOWN_SHARE] of the frame budget the level steps down; a
 * level steps back up only when the cost it would bring back ([upCost]) still fits in [UP_SHARE] of the budget, at
 * least [UP_DWELL] seconds after the last change. A step up that had to be undone within [REGRET_SECONDS] pins that
 * level as the floor for the session, so it never oscillates. Pure: time is passed in (tested in
 * ViewfinderQualityTest; port of ios/Engine/app/rawboy/metal/ViewfinderQuality.swift).
 *
 * Only the develop drawn to the screen grows with the level (`scalableMs`): the camera frame's linearisation and the
 * small copies cost the same at every level, so only the scalable part is multiplied by [upCost]. While a shot
 * develops, the same GPU runs the photo and every viewfinder frame waits for it: those frames say nothing about the
 * viewfinder, so the renderer calls [skip] for them.
 */
class ViewfinderQuality {
    enum class Level(
        /** Fraction of the view's native pixel size the develop is drawn at. */
        val renderScale: Float,
    ) {
        FULL(1f),
        NO_COLOR_DENOISE(1f),
        SCALE_75(0.75f),
        SCALE_50(0.5f),
        ;

        /** The viewfinder leaves out the colour denoise. */
        val dropsColorDenoise: Boolean get() = ordinal >= NO_COLOR_DENOISE.ordinal
    }

    var level: Level = Level.FULL
        private set

    /** The cheapest level this session may step back up to (raised after a step up had to be undone). */
    var floor: Level = Level.FULL
        private set

    /** The last window's mean GPU time per frame, ms (0 until the first window ends). */
    var meanGpuMs: Double = 0.0
        private set

    /** The last window's mean GPU time of the part that grows with the level, ms. */
    var meanScalableMs: Double = 0.0
        private set

    private var windowStart: Double? = null
    private var sum = 0.0
    private var scalableSum = 0.0
    private var frames = 0
    private var lastChange = Double.NEGATIVE_INFINITY
    private var lastUp = Double.NEGATIVE_INFINITY

    /**
     * Drops the window so far: its frames shared the GPU with something else (a shot's develop or video recording).
     * The next window starts with the next frame.
     */
    fun skip() {
        windowStart = null
        sum = 0.0
        scalableSum = 0.0
        frames = 0
    }

    /**
     * One drawn frame that took [gpuMs] on the GPU at time [now] (seconds), [scalableMs] of it in the part that grows
     * with the level (null = all of it). True when [level] changed.
     */
    fun frame(gpuMs: Double, scalableMs: Double? = null, now: Double): Boolean {
        if (!gpuMs.isFinite() || gpuMs < 0.0) return false
        val scalable = if (scalableMs != null && scalableMs.isFinite()) {
            scalableMs.coerceIn(0.0, gpuMs)
        } else {
            gpuMs
        }
        val start = windowStart ?: now.also { windowStart = it }
        sum += gpuMs
        scalableSum += scalable
        frames++
        if (now - start < WINDOW || frames <= 0) return false
        val mean = sum / frames
        val meanScalable = scalableSum / frames
        meanGpuMs = mean
        meanScalableMs = meanScalable
        windowStart = now
        sum = 0.0
        scalableSum = 0.0
        frames = 0
        if (mean > BUDGET_MS * DOWN_SHARE && level < Level.SCALE_50 && now - lastChange >= DOWN_DWELL) {
            val next = Level.entries[level.ordinal + 1]
            if (now - lastUp < REGRET_SECONDS && next > floor) floor = next
            level = next
            lastChange = now
            return true
        }
        val fixed = mean - meanScalable
        if (level > floor && now - lastChange >= UP_DWELL &&
            fixed + meanScalable * upCost(level) < BUDGET_MS * UP_SHARE
        ) {
            level = Level.entries[level.ordinal - 1]
            lastChange = now
            lastUp = now
            return true
        }
        return false
    }

    companion object {
        /** One frame at the camera's 30 fps, ms. */
        const val BUDGET_MS = 1000.0 / 30.0
        internal const val WINDOW = 2.0
        internal const val DOWN_SHARE = 0.8
        internal const val UP_SHARE = 0.55
        internal const val DOWN_DWELL = 2.0
        internal const val UP_DWELL = 10.0
        internal const val REGRET_SECONDS = 20.0

        /**
         * How much dearer one step up from [level] makes a frame: the colour denoise roughly doubles the develop
         * (a guess on the safe side), a larger target costs its pixel count.
         */
        internal fun upCost(level: Level): Double = when (level) {
            Level.FULL -> 1.0
            Level.NO_COLOR_DENOISE -> 2.0
            Level.SCALE_75 -> 1.0 / (0.75 * 0.75)
            Level.SCALE_50 -> (0.75 * 0.75) / (0.5 * 0.5)
        }
    }
}
