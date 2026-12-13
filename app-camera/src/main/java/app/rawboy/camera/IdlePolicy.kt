package app.rawboy.camera

/**
 * What the camera lets go of while nobody uses it: no touch, no key and the phone lying still (the viewfinder's tilt
 * moves under [MOTION_DEGREES]). The screen used to stay on with the full viewfinder running for as long as the camera
 * was open, on a table or in a pocket after a lock screen launch. Pure, so it is tested on the JVM; the rules follow
 * iOS's `capture/IdlePolicy.swift`, with Android's own stages.
 *
 * Stages, each including the ones before: [Stage.RING_IDLE] after [RING_IDLE_MS] (the ZSL ring stops copying frames),
 * [Stage.DIM] after [DIM_MS] (screen at a quarter brightness), [Stage.SLEEP] after [SLEEP_MS] (the camera's stream
 * stops, the viewfinder keeps its last frame and the screen may turn off at the system's timeout). Half those times on
 * a phone that is getting warm or in Battery Saver ([Inputs.hurried]).
 */
object IdlePolicy {
    enum class Stage { ACTIVE, RING_IDLE, DIM, SLEEP }

    const val RING_IDLE_MS = 10_000L
    const val DIM_MS = 60_000L
    const val SLEEP_MS = 90_000L

    /** Tilt change (degrees) that counts as the phone being moved. */
    const val MOTION_DEGREES = 3

    /** The stages' times; halved when [hurried]. */
    fun steps(hurried: Boolean): LongArray =
        if (hurried) longArrayOf(RING_IDLE_MS / 2, DIM_MS / 2, SLEEP_MS / 2) else longArrayOf(RING_IDLE_MS, DIM_MS, SLEEP_MS)

    /** The stage [idleMs] after the last use, with nothing busy and no stage held. */
    fun stage(idleMs: Long, hurried: Boolean = false): Stage {
        val passed = steps(hurried).count { idleMs >= it }
        return Stage.entries[passed]
    }

    data class Inputs(
        /** Recording, a capture in flight, the self-timer, a long exposure: the clock starts over. */
        val busy: Boolean = false,
        /** The Tripod switch: no stages at all. */
        val tripod: Boolean = false,
        val charging: Boolean = false,
        /** The "Stay awake on the charger" setting. */
        val noSavingOnCharger: Boolean = true,
        /** `PowerManager.currentThermalStatus` at SEVERE or above (iOS's `serious`). */
        val warm: Boolean = false,
        /** Battery Saver. */
        val powerSave: Boolean = false,
    ) {
        val hurried: Boolean get() = warm || powerSave
        val chargerExempt: Boolean get() = charging && noSavingOnCharger
    }

    /** Whether the tilt moved from [anchor] to [degrees] (0..359, wrapping) by at least [MOTION_DEGREES]. */
    fun moved(anchor: Int, degrees: Int): Boolean {
        val d = Math.floorMod(degrees - anchor, 360)
        return minOf(d, 360 - d) >= MOTION_DEGREES
    }
}

/**
 * The idle rules over time ([IdlePolicy]), fed with the clock, what is going on and what the person did. Any touch,
 * key, movement or charger plug/unplug ([activity]) goes back to [IdlePolicy.Stage.ACTIVE] at once.
 *
 * - A stage once reached holds until [activity] or something busy: cooling down or leaving Battery Saver doesn't wake
 *   the camera.
 * - On the charger (with the setting on) there are no stages, unless the phone gets warm while nobody is using it: then
 *   the caller shows the heat warning and the stages count from that moment, one after another. The warning is asked
 *   for once while it stays warm on the charger: a touch starts the wait over without a new one.
 */
class IdleClock(now: Long) {
    var stage = IdlePolicy.Stage.ACTIVE
        private set
    private var since = now
    /** The charger's exemption was lifted by heat: stays so until [activity]. */
    private var heating = false
    /** The heat warning was asked for in this warm spell on the charger: [activity] keeps it. */
    private var warnedHeat = false

    data class Result(val stage: IdlePolicy.Stage, val warnHeat: Boolean)

    fun activity(now: Long) {
        since = now
        heating = false
        stage = IdlePolicy.Stage.ACTIVE
    }

    /** The stage at [now] (ms, a monotonic clock). `warnHeat`: the heat has just overruled the charger, first time this warm spell. */
    fun evaluate(now: Long, inputs: IdlePolicy.Inputs): Result {
        if (!inputs.warm || !inputs.chargerExempt) warnedHeat = false
        if (inputs.busy || inputs.tripod) {
            activity(now)
            return Result(stage, false)
        }
        val steps = IdlePolicy.steps(inputs.hurried)
        if (!inputs.chargerExempt) {
            heating = false
        } else if (!heating) {
            stage = IdlePolicy.Stage.ACTIVE
            if (!inputs.warm || now - since < steps[0]) return Result(stage, false)
            heating = true
            since = now
            val warn = !warnedHeat
            warnedHeat = true
            return Result(stage, warn)
        }
        val reached = IdlePolicy.stage(now - since, inputs.hurried)
        if (reached > stage) stage = reached
        return Result(stage, false)
    }
}
