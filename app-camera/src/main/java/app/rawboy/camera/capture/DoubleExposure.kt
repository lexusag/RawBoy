package app.rawboy.camera.capture

import app.rawboy.gl.HeldBlend
import kotlin.math.min

/**
 * How the double exposure lays its two shots over each other ([CameraController.captureDoubleFirst], then the second shot's
 * `captureDng(doubleExposure = …)`). Both raws are blended in linear light through the shared [HeldBlend] implementation
 * also used by the live viewfinder preview (`ViewfinderRenderer.HeldFrame`), never aligned: the two pictures are meant
 * to be different. Mirrors iOS `ios/Camera/capture/DoubleExposure.swift`.
 */
enum class DoubleExposureBlend(
    /** Shared linear-light blend mode used by both the final raw merge and the live viewfinder preview. */
    val heldBlend: HeldBlend,
    /** The blend's short name on the chip, capsule and menu (English; the UI translates it). */
    val label: String,
    /** One-line explanation shown under the blend's name in the mode picker menu (English; the UI translates it). */
    val subtitle: String,
) {
    /**
     * The mean of the two raws: each shot gives half the light, as two exposures at -1 EV on one frame of film. Bright
     * parts of either picture show through the other.
     */
    MIX(heldBlend = HeldBlend.MIX, label = "Mix", subtitle = "Blends both shots evenly"),

    /**
     * The brighter of the two at every photosite: a dark silhouette against a bright sky fills with the second picture,
     * and the sky stays as it was.
     */
    LIGHTEN(heldBlend = HeldBlend.LIGHTEN, label = "Lighten", subtitle = "Keeps the brighter pixel"),

    /**
     * Soft linear-light brightening without clipping: `1 - (1 - a)(1 - b)` (white = 1). Good for lights and silhouettes
     * without blowing out highlights.
     */
    SCREEN(heldBlend = HeldBlend.SCREEN, label = "Screen", subtitle = "Brightens softly, no blown highlights"),

    /**
     * The darker of the two at every photosite: `min(a, b)`. Good for bright backgrounds such as sky.
     */
    DARKEN(heldBlend = HeldBlend.DARKEN, label = "Darken", subtitle = "Keeps the darker pixel"),
    ;

    /** Next blend in order: Mix → Lighten → Screen → Darken → Mix. */
    fun next(): DoubleExposureBlend = entries[(ordinal + 1) % entries.size]

    /**
     * Frames the result is worth for noise (as a burst merge's effective frames) when both shots are single frames:
     * the mean of two halves the noise's variance, and Screen is close to their sum below the highlights (`a + b - ab`),
     * which gains the same. Lighten and Darken keep one shot's sample at each point.
     */
    val effectiveFrames: Float get() = effectiveFrames(1f, 1f)

    /**
     * Frames the blended result is worth for noise when the first shot has [first] effective frames and the second
     * has [second] (e.g. merged RAW stacks). Mix and Screen average variance `(1/a + 1/b) / 4`; Lighten and Darken
     * keep one shot's sample per pixel, so we take `min(a, b)`.
     */
    fun effectiveFrames(first: Float, second: Float): Float {
        val a = first.coerceAtLeast(1f)
        val b = second.coerceAtLeast(1f)
        return if (this == MIX || this == SCREEN) 4f * a * b / (a + b) else min(a, b)
    }

    /** For the DNG's description and the log. */
    val logName: String get() = name.lowercase()

    companion object {
        /** A stored name back to the blend; [MIX] for none or an unknown one. */
        fun of(name: String?): DoubleExposureBlend = entries.firstOrNull { it.name == name } ?: MIX
    }
}


/**
 * Where the double exposure's held first shot sits in the live viewfinder while the second is framed, so the blend the
 * viewfinder draws ([app.rawboy.gl.ViewfinderRenderer.HeldFrame]) lines up as the saved merge will: both shots turned level
 * by the phone's rotation at each, the second's picture centred over the first's and scaled to cover it ([CfaFit.fit]),
 * mirrored back where the viewfinder shows a mirror image the photo doesn't keep. Mirrored in iOS `DoubleExposure.swift`
 * (`DoubleExposurePreview`); keep the two in step.
 */
object DoubleExposurePreview {
    /**
     * One shot as the viewfinder sees it: its upright (portrait) picture's size, the phone's rotation (degrees clockwise
     * from portrait), and whether the viewfinder showed a mirror image the photo doesn't keep (the selfie camera, saved true).
     */
    data class View(val width: Int, val height: Int, val deviceDegrees: Int, val flip: Boolean)

    /** [d] degrees as clockwise quarter turns, 0-3. */
    private fun quarters(d: Int): Int = (((d + 45) / 90) % 4 + 4) % 4

    /** A point (fractions, y down) of a picture turned clockwise by [k] quarter turns (as `MeterArea.Spot.turned`). */
    private fun turn(k: Int, x: Float, y: Float): Pair<Float, Float> = when (k) {
        1 -> (1f - y) to x
        2 -> (1f - x) to (1f - y)
        3 -> y to (1f - x)
        else -> x to y
    }

    /**
     * The held frame's point (fractions, y down) under each point of the live viewfinder, as an affine map: the held point
     * of live point (u, v) is `(m[0] + u * m[2] + v * m[4], m[1] + u * m[3] + v * m[5])`. Points outside 0..1 are parts
     * of the live picture the merge crops off (the phone was turned between the shots).
     */
    fun uvMap(first: View, now: View): FloatArray {
        val k1 = quarters(first.deviceDegrees)
        val k2 = quarters(now.deviceDegrees)
        // Level (photo) sizes of both shots, and the second's scale over the first's (it covers it).
        val w1 = (if (k1 % 2 == 1) first.height else first.width).toFloat()
        val h1 = (if (k1 % 2 == 1) first.width else first.height).toFloat()
        val w2 = (if (k2 % 2 == 1) now.height else now.width).toFloat()
        val h2 = (if (k2 % 2 == 1) now.width else now.height).toFloat()
        val scale = min(w2 / w1, h2 / h1)
        fun map(u: Float, v: Float): Pair<Float, Float> {
            val (p2x, p2y) = turn(k2, if (now.flip) 1f - u else u, v)
            // The second's level point -> the first's level point (pixels about the centres, then fractions).
            val p1x = ((p2x - 0.5f) * w2 / scale) / w1 + 0.5f
            val p1y = ((p2y - 0.5f) * h2 / scale) / h1 + 0.5f
            val (fx, fy) = turn((4 - k1) % 4, p1x, p1y)
            return (if (first.flip) 1f - fx else fx) to fy
        }
        val (ox, oy) = map(0f, 0f)
        val (ax, ay) = map(1f, 0f)
        val (bx, by) = map(0f, 1f)
        return floatArrayOf(ox, oy, ax - ox, ay - oy, bx - ox, by - oy)
    }

    /** The held point of live point ([u], [v]) under [m] ([uvMap]). */
    fun apply(m: FloatArray, u: Float, v: Float): Pair<Float, Float> =
        (m[0] + u * m[2] + v * m[4]) to (m[1] + u * m[3] + v * m[5])
}
