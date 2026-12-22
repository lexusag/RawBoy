package app.rawboy.camera.gimbal

import kotlin.math.abs
import kotlin.math.round
import kotlin.math.sign
import kotlin.math.sqrt

/** What the gimbal's zoom slider does. */
enum class GimbalSlider {
    /** A push steps the zoom, a hold changes the exposure. */
    BOTH,
    ZOOM,
    EXPOSURE,
}

/**
 * Exposure moved by the gimbal's slider without a visible step: the speed itself rises and falls gradually, slow at first
 * while the slider is held, and running out softly when it is let go. In EV and seconds; one thread.
 *
 * [value]: where it starts; [range]: how far from 0 it may go; [step]: what it comes to rest on (thirds in photo mode),
 * 0 = anywhere.
 */
class ExposureGlide(value: Float, private val range: Float, private val step: Float) {
    var value = value
        private set
    private var speed = 0f
    private var held = 0
    private var heldFor = 0f
    private var target = value

    /** At rest: nothing left to do. */
    val done get() = held == 0 && speed == 0f && value == target

    /** The slider is held up (1) or down (-1), or let go (0). */
    fun hold(direction: Int) {
        if (held != 0 && direction == 0) target = rest(value + speed * abs(speed) / (2f * EASE))
        held = direction
        heldFor = 0f
    }

    /** A push of the slider: a third of a stop from where it is heading. */
    fun push(direction: Int) {
        target = rest(target + direction * PUSH)
    }

    fun advance(dt: Float): Float {
        val wanted = if (held != 0) {
            heldFor += dt
            val pace = SLOW + (FAST - SLOW) * (heldFor / RAMP).coerceAtMost(1f)
            // Eases into the end of the range as well.
            val left = range - held * value
            held * minOf(pace, stopping(left))
        } else {
            val left = target - value
            sign(left) * minOf(FAST, stopping(abs(left)))
        }
        speed += (wanted - speed).coerceIn(-SPEED_CHANGE * dt, SPEED_CHANGE * dt)
        value = (value + speed * dt).coerceIn(-range, range)
        if (held == 0 && abs(target - value) < CLOSE && abs(speed) < CLOSE_SPEED) {
            value = target
            speed = 0f
        }
        return value
    }

    /** The speed from which [EASE] stops within [left]; close by, slower still, so that it lands softly. */
    private fun stopping(left: Float): Float = if (left <= 0f) 0f else minOf(sqrt(2f * EASE * left), LAND * left)

    private fun rest(ev: Float): Float {
        val stop = if (step > 0f) round(ev / step) * step else ev
        return stop.coerceIn(-range, range)
    }

    companion object {
        private const val PUSH = 1f / 3f
        /** EV a second at the start of a hold and after [RAMP] seconds. */
        private const val SLOW = 0.35f
        private const val FAST = 1.2f
        private const val RAMP = 1.5f
        /** How fast the speed itself may change, and the gentler braking aimed for (EV/s²). */
        private const val SPEED_CHANGE = 4f
        private const val EASE = 1.5f
        private const val LAND = 5f
        private const val CLOSE = 0.004f
        private const val CLOSE_SPEED = 0.05f
    }
}
