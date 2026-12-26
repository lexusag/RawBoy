package app.rawboy.camera.edit

import app.rawboy.develop.Finish
import kotlin.math.abs

/** The values of Tone, the last of the effects ([Finish]), and how the ruler turns them. All start at 0. Pure, as [EditDial]. Port of iOS `FinishDial.swift`. */
enum class FinishDial(
    /** English; the screen translates it. */
    val title: String,
) : RulerScale {
    EXPOSURE("Exposure"),
    CONTRAST("Contrast"),
    WARMTH("Warmth"),
    SATURATION("Saturation");

    val range: ClosedFloatingPointRange<Float> get() = if (this == EXPOSURE) Finish.EXPOSURE_RANGE else -100f..100f
    private val step: Float get() = if (this == EXPOSURE) 0.05f else 1f
    override val nudge: Float get() = if (this == EXPOSURE) 0.1f else 5f

    /** Half a stop between two numbers: the step is a light one. */
    private val major: Float get() = if (this == EXPOSURE) 0.5f else 20f

    /** Whose numbers look the same. */
    private val like: EditDial get() = if (this == EXPOSURE) EditDial.EXPOSURE else EditDial.CONTRAST

    fun value(f: Finish): Float = when (this) {
        EXPOSURE -> f.exposure
        CONTRAST -> f.contrast
        WARMTH -> f.warmth
        SATURATION -> f.saturation
    }

    /** [stepped] false keeps what lies between two steps ([EditDial.set]). Turning a value switches the step on. */
    fun set(v: Float, f: Finish, stepped: Boolean = true): Finish {
        val to = (if (stepped) snapped(v) else v).coerceIn(range)
        return when (this) {
            EXPOSURE -> f.copy(exposure = to, on = true)
            CONTRAST -> f.copy(contrast = to, on = true)
            WARMTH -> f.copy(warmth = to, on = true)
            SATURATION -> f.copy(saturation = to, on = true)
        }
    }

    fun snapped(v: Float): Float {
        val s = Math.round(v / step) * step
        return if (abs(s) < step / 2) 0f else Math.round(s * 100f) / 100f
    }

    override fun text(v: Float, turning: Boolean): String = like.text(v, turning)

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float =
        (start + travel / EditDial.MAJOR_SPACING * major).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> =
        EditDial.evenTicks(v, reach, range, major) { text(it * major) }
}
