package app.rawboy.camera

/**
 * What the camera lets go of while nobody uses it: no touch, no key and the phone lying still (the viewfinder's tilt
 * moves under [MOTION_DEGREES]). The screen used to stay on with the full viewfinder running for as long as the camera
 * was open, on a table or in a pocket after a lock screen launch. Pure, so it is tested on the JVM.
 *
 * Stages, each including the ones before: [Stage.RING_IDLE] after [RING_IDLE_MS] (the ZSL ring stops copying frames),
 * [Stage.DIM] after [DIM_MS] (screen at a quarter brightness), [Stage.SLEEP] after [SLEEP_MS] (the camera's stream
 * stops, the viewfinder keeps its last frame and the screen may turn off at the system's timeout). Any touch, key or
 * movement goes back to [Stage.ACTIVE] at once. Never while busy: recording, a capture in flight, the self-timer or a
 * long exposure.
 */
object IdlePolicy {
    enum class Stage { ACTIVE, RING_IDLE, DIM, SLEEP }

    const val RING_IDLE_MS = 10_000L
    const val DIM_MS = 60_000L
    const val SLEEP_MS = 90_000L

    /** Tilt change (degrees) that counts as the phone being moved. */
    const val MOTION_DEGREES = 3

    fun stage(idleMs: Long, busy: Boolean): Stage = when {
        busy -> Stage.ACTIVE
        idleMs >= SLEEP_MS -> Stage.SLEEP
        idleMs >= DIM_MS -> Stage.DIM
        idleMs >= RING_IDLE_MS -> Stage.RING_IDLE
        else -> Stage.ACTIVE
    }

    /** Whether the tilt moved from [anchor] to [degrees] (0..359, wrapping) by at least [MOTION_DEGREES]. */
    fun moved(anchor: Int, degrees: Int): Boolean {
        val d = Math.floorMod(degrees - anchor, 360)
        return minOf(d, 360 - d) >= MOTION_DEGREES
    }
}
