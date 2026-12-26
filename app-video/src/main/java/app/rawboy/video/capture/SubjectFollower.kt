package app.rawboy.video.capture

import app.rawboy.track.FigureFinder
import app.rawboy.track.LumaFrame
import app.rawboy.track.SubjectTracker
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/**
 * Follows a subject in the viewfinder's small grey copies ([onLuma]) from the spot it was [start]ed at until [stop], or
 * until it is lost for good: a person by the face or the head, an animal, or the thing at the spot ([SubjectTracker]).
 * Places are fractions of the picture as recorded, phone upright (y down).
 *
 * [start] and [stop] can be called from any thread. The [Listener] is called on [executor]'s, never after [stop].
 * [finder] works on [looks].
 */
class SubjectFollower(
    private val listener: Listener,
    private val executor: Executor,
    private val clock: () -> Long,
    private val log: (String) -> Unit,
    finder: FigureFinder? = null,
    looks: Executor = Executor { it.run() },
) {
    enum class End {
        /** The spot has too little detail to be found again. */
        TOO_PLAIN,
        LOST,
    }

    interface Listener {
        /**
         * The subject is at ([x], [y]), [ageMs] before the newest copy. [changed]: it is another one than before, or
         * another part of it.
         */
        fun onSeen(x: Float, y: Float, changed: Boolean, ageMs: Long)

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
    private val tracker = SubjectTracker(finder, looks, clock, log)
    private val busy = AtomicBoolean(false)
    private var lastFocus = 0L
    private var focused: Spot? = null

    /** Fewer looks for people and animals, and no search of the whole picture: the phone is hot. */
    var saving: Boolean by tracker::saving

    /** [any]: no place was pointed at: the main person or animal in the picture, else what is at ([x], [y]). */
    fun start(x: Float, y: Float, any: Boolean = false) = synchronized(tracker) {
        tracker.start(x, y, any = any)
        focused = null
        _spot.value = Spot(x, y, hidden = false)
        _following.value = true
    }

    fun stop() = synchronized(tracker) {
        tracker.stop()
        focused = null
        _spot.value = null
        _following.value = false
    }

    /**
     * A grey copy of the newest viewfinder frame (GL thread), taken with the phone turned [degrees] clockwise; dropped
     * while the last one is still being searched.
     */
    fun onLuma(width: Int, height: Int, luma: ByteArray, degrees: Int = 0) {
        if (!busy.compareAndSet(false, true)) return
        executor.execute {
            try {
                synchronized(tracker) { track(LumaFrame(width, height, luma, degrees)) }
            } finally {
                busy.set(false)
            }
        }
    }

    private fun track(frame: LumaFrame) {
        val shown = _spot.value ?: return
        val now = clock()
        val s = tracker.frame(frame) ?: return
        when (s.end) {
            SubjectTracker.End.TOO_PLAIN -> return end(End.TOO_PLAIN)
            SubjectTracker.End.LOST -> return end(End.LOST)
            null -> Unit
        }
        if (s.seen == shown.hidden) log("${if (s.seen) "found again" else "hidden"} at ${place(s.x, s.y)}")
        val at = Spot(s.markX, s.markY, hidden = !s.seen)
        _spot.value = at
        if (!s.seen) return
        listener.onSeen(s.x, s.y, s.changed, s.ageMs)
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
        /** Less than this isn't worth a request while a take is being recorded (fraction of the picture). */
        private const val MIN_FOCUS_MOVE = 0.01f
        private const val FOCUS_INTERVAL_MS = 200L
    }
}
