package app.rawboy.gl

/**
 * Lets through at most [fps] frames a second out of a faster stream, evenly (pure, JVM-tested): a 30 fps camera capped
 * at 24 drops every fifth frame, where a plain "at least 1/24 s since the last" rule would drop every other one (15
 * fps). Not thread safe: one caller ([ViewfinderRenderer]'s frame listener).
 */
class FramePacer {
    /** The cap; 0 or less lets every frame through. */
    var fps: Int = 0
        set(value) {
            if (field != value) dueMs = Double.NaN
            field = value
        }

    private var dueMs = Double.NaN

    /** Whether the frame arriving at [nowMs] (monotonic) is drawn. */
    fun admit(nowMs: Double): Boolean {
        if (fps <= 0) return true
        val interval = 1000.0 / fps
        val due = dueMs
        // A small tolerance: a camera frame's arrival jitters by a millisecond or two around its slot.
        if (!due.isNaN() && nowMs < due - TOLERANCE_MS) return false
        // After a pause (no frames for a while) the slots restart from now instead of letting a burst through.
        dueMs = if (due.isNaN() || nowMs > due + interval) nowMs + interval else due + interval
        return true
    }

    private companion object {
        const val TOLERANCE_MS = 2.0
    }
}
