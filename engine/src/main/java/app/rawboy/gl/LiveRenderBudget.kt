package app.rawboy.gl

import kotlin.math.sqrt

/**
 * Adaptive live-render pixel budget for interactive editing in [DevelopRenderer] (Pro & Auto),
 * modelled after the web renderer's `LiveRender`.
 *
 * Fast GPUs that stay under [SLOW_MS] keep [pixelBudget] infinite and always render at 100% scale
 * (zero offscreen FBO allocation). Slower GPUs on older phones step down the offscreen draw scale
 * during continuous slider drags / pan / pinch gestures, then snap back to 100% once edits pause
 * for [SETTLE_MS].
 */
internal class LiveRenderBudget {
    private var lastDrawMs = Long.MIN_VALUE
    var streaming: Boolean = false
        private set

    /** Learned pixel budget for streaming frames; `POSITIVE_INFINITY` = full resolution. */
    var pixelBudget: Double = Double.POSITIVE_INFINITY
        private set

    /** Linear render scale (`MIN_SCALE..1f`) to use for this frame. */
    fun scaleForFrame(nowMs: Long, viewWidth: Int, viewHeight: Int, settle: Boolean): Float {
        if (settle) {
            streaming = false
            return 1f
        }
        val dt = if (lastDrawMs == Long.MIN_VALUE) Long.MAX_VALUE else nowMs - lastDrawMs
        lastDrawMs = nowMs
        streaming = dt in 0 until SETTLE_MS
        if (!streaming) return 1f
        val fullPixels = viewWidth.toDouble() * viewHeight.toDouble()
        if (pixelBudget >= fullPixels || fullPixels <= MIN_PIXELS) return 1f
        return sqrt(pixelBudget / fullPixels).toFloat().coerceIn(MIN_SCALE, 1f)
    }

    /** Updates [pixelBudget] from a completed frame's render duration ([frameMs]). */
    fun recordFrameMs(
        frameMs: Double,
        viewWidth: Int,
        viewHeight: Int,
        drawnScale: Float,
        wasStreaming: Boolean,
        hadUpload: Boolean,
    ) {
        if (hadUpload || frameMs <= 0.0) return
        val fullPixels = viewWidth.toDouble() * viewHeight.toDouble()
        if (fullPixels <= MIN_PIXELS) return
        val drawnPixels = fullPixels * drawnScale.toDouble() * drawnScale.toDouble()
        when {
            frameMs > SLOW_MS -> {
                pixelBudget = (minOf(pixelBudget, drawnPixels) * DOWN).coerceAtLeast(MIN_PIXELS)
            }
            wasStreaming && frameMs < FAST_MS && pixelBudget < fullPixels -> {
                val grown = pixelBudget * UP
                pixelBudget = if (grown >= fullPixels * 0.95) Double.POSITIVE_INFINITY else grown
            }
        }
    }

    companion object {
        /** Edits closer than this (ms) count as a stream; after this idle pause, draw full-res. */
        const val SETTLE_MS = 160L
        /** GPU/frame time (ms) above which interactive frames step down resolution. */
        const val SLOW_MS = 24.0
        /** GPU/frame time (ms) below which interactive frames gently step back up. */
        const val FAST_MS = 12.0
        /** Floor pixel count (~730x550) so live drags stay legible on any screen. */
        const val MIN_PIXELS = 400_000.0
        /** Minimum linear scale (0.5x = 25% of full fragment count). */
        const val MIN_SCALE = 0.5f
        /** Step down quickly when slow, recover gradually when fast. */
        const val DOWN = 0.6
        const val UP = 1.15
    }
}
