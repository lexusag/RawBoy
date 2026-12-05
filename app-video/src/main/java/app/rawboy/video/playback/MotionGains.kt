package app.rawboy.video.playback

import android.os.Build

/**
 * The stabilizer's picture-per-gyro scale (sideways, up and down) of a lens, by the labels [RawVideoCameraController]
 * gives lenses (UW, W, T, ...). RawBoy Camera fits these per phone in its platform profiles; the Pixel 9 Pro's
 * (Google Tensor) are copied from there. Not yet fitted to this app's raw frames, and 1.0 on other phones.
 */
object MotionGains {
    private val tensor = mapOf(
        "UW" to floatArrayOf(1.0f, 1.31f),
        "W" to floatArrayOf(0.98f, 1.20f),
        "T" to floatArrayOf(1.04f, 1.09f),
        "T2" to floatArrayOf(1.04f, 1.01f),
        "T3" to floatArrayOf(1.04f, 1.01f),
    )

    fun forLens(label: String): FloatArray {
        val isTensor = Build.VERSION.SDK_INT >= 31 && Build.SOC_MANUFACTURER.equals("Google", ignoreCase = true)
        return (if (isTensor) tensor[label] else null)?.copyOf() ?: floatArrayOf(1f, 1f)
    }
}
