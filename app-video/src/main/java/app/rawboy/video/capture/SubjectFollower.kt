package app.rawboy.video.capture

import app.rawboy.track.PatternTracker
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/**
 * Follows a subject in the viewfinder's small grey copies ([onLuma]) from the spot it was [start]ed at until [stop], or
 * until it is lost for good. Places are fractions of the picture as recorded, phone upright (y down).
 *
 * [start] and [stop] can be called from any thread. The [Listener] is called on [executor]'s, never after [stop].
 */
class SubjectFollower(
    private val listener: Listener,
    private val executor: Executor,
    private val clock: () -> Long,
    private val log: (String) -> Unit,
) {
    enum class End {
        /** The spot has too little detail to be found again. */
        TOO_PLAIN,
        LOST,
    }

    interface Listener {
        /** The subject is at ([x], [y]) in the newest copy. */
        fun onSeen(x: Float, y: Float)

        /** Focus and metering belong at ([x], [y]) now: a few times a second, only while the subject is seen. */
        fun onFocus(x: Float, y: Float)

        /** Following ended by itself. */
        fun onEnded(why: End)
    }

    /** Where the subject is, or was last seen while the picture is searched for it ([hidden]). */
    data class Spot(val x: Float, val y: Float, val hidden: Boolean)

    private val _spot = MutableStateFlow<Spot?>(null)

    /** Null while nothing is followed. */
    val spot = _spot.asStateFlow()

    private val _following = MutableStateFlow(false)

    /** From [start] on; the viewfinder makes its copies only then. */
    val following = _following.asStateFlow()

    /** Used under its own lock, as everything below. */
    private val tracker = PatternTracker()
    private val busy = AtomicBoolean(false)
    private var begin: Spot? = null
    private var lastCopy = 0L
    private var lastFocus = 0L
    private var focused: Spot? = null

    fun start(x: Float, y: Float) = synchronized(tracker) {
        tracker.stop()
        val at = Spot(x, y, hidden = false)
        begin = at
        _spot.value = at
        _following.value = true
    }

    fun stop() = synchronized(tracker) {
        tracker.stop()
        begin = null
        focused = null
        _spot.value = null
        _following.value = false
    }

    /** A grey copy of the newest viewfinder frame (GL thread); dropped while the last one is still being searched. */
    fun onLuma(width: Int, height: Int, luma: ByteArray) {
        if (!busy.compareAndSet(false, true)) return
        executor.execute {
            try {
                synchronized(tracker) { track(width, height, luma) }
            } finally {
                busy.set(false)
            }
        }
    }

    private fun track(width: Int, height: Int, luma: ByteArray) {
        val shown = _spot.value ?: return
        val now = clock()
        // Copies stopped for a while: that time isn't the subject out of sight.
        if (now - lastCopy > PAUSE_MS) tracker.rebase(now)
        lastCopy = now
        begin?.let { at ->
            begin = null
            val started = tracker.start(width, height, luma, at.x, at.y, now)
            log("start at ${place(at.x, at.y)}: ${if (started) "following" else "too plain"}")
            if (started) focus(at, now) else end(End.TOO_PLAIN)
            return
        }
        val r = tracker.update(width, height, luma, now) ?: return
        if (r.lost || r.found == shown.hidden) {
            val what = if (r.lost) "lost" else if (r.found) "found again" else "hidden"
            log("$what at ${place(r.x, r.y)}, score %.2f, patch x%.1f".format(Locale.ROOT, r.score, r.scale))
        }
        if (r.lost) {
            end(End.LOST)
            return
        }
        val at = Spot(r.x, r.y, hidden = !r.found)
        _spot.value = at
        if (!r.found) return
        listener.onSeen(r.x, r.y)
        // Each move is a new camera request: a few a second keep the focus box on the subject.
        val last = focused
        val moved = last == null || abs(at.x - last.x) >= MIN_FOCUS_MOVE || abs(at.y - last.y) >= MIN_FOCUS_MOVE
        if (moved && now - lastFocus >= FOCUS_INTERVAL_MS) focus(at, now)
    }

    private fun focus(at: Spot, now: Long) {
        focused = at
        lastFocus = now
        listener.onFocus(at.x, at.y)
    }

    private fun end(why: End) {
        stop()
        listener.onEnded(why)
    }

    private fun place(x: Float, y: Float) = "%.2f, %.2f".format(Locale.ROOT, x, y)

    companion object {
        private const val PAUSE_MS = 1000L
        /** Less than this isn't worth a request while a take is being recorded (fraction of the picture). */
        private const val MIN_FOCUS_MOVE = 0.01f
        private const val FOCUS_INTERVAL_MS = 200L
    }
}
