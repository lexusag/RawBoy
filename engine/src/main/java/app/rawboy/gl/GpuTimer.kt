package app.rawboy.gl

import android.opengl.GLES30
import android.os.SystemClock
import android.util.Log

/**
 * GPU time per stage of a frame, from `GL_EXT_disjoint_timer_query` (time-elapsed queries), logged every
 * [LOG_INTERVAL_MS] as average and worst milliseconds per stage. The renderer's own stage times are CPU submission
 * times; this is how long the GPU worked on each. Results are read [FRAMES] frames later, so nothing waits for the
 * GPU. Without the extension it does nothing (logged once). Made and used on one GL thread, in one context.
 *
 * Added for the 4K video spike (docs/video-4k30.md); the viewfinder uses it while recording.
 */
internal class GpuTimer(private val stages: Array<String>, private val tag: String) {
    private val available = GLES30.glGetString(GLES30.GL_EXTENSIONS)?.contains("GL_EXT_disjoint_timer_query") == true
    private val ids = IntArray(FRAMES * stages.size)
    private val inFlight = BooleanArray(ids.size)
    private val sums = LongArray(stages.size)
    private val worst = LongArray(stages.size)
    private val counts = IntArray(stages.size)
    private var frame = 0
    private var active = -1
    private var disjoint = 0
    private var lastLog = SystemClock.uptimeMillis()
    private val one = IntArray(1)

    init {
        if (available) GLES30.glGenQueries(ids.size, ids, 0) else Log.i(tag, "GPU timing: no GL_EXT_disjoint_timer_query")
        if (!available) GpuStats.last = "GPU timing: no GL_EXT_disjoint_timer_query"
    }

    /** Starts timing [stage] of this frame; skipped while that slot's result from [FRAMES] frames ago isn't in yet. */
    fun begin(stage: Int) {
        if (!available) return
        end() // one left open by a frame that returned early
        val i = frame * stages.size + stage
        if (inFlight[i]) collect(i)
        if (inFlight[i]) return
        GLES30.glBeginQuery(GL_TIME_ELAPSED_EXT, ids[i])
        active = i
    }

    fun end() {
        if (active < 0) return
        GLES30.glEndQuery(GL_TIME_ELAPSED_EXT)
        inFlight[active] = true
        active = -1
    }

    /** Ends the frame: reads every finished result, logs now and then. */
    fun endFrame() {
        if (!available) return
        end()
        for (i in ids.indices) if (inFlight[i]) collect(i)
        frame = (frame + 1) % FRAMES
        val now = SystemClock.uptimeMillis()
        if (now - lastLog < LOG_INTERVAL_MS) return
        lastLog = now
        val total = (0 until stages.size).sumOf { s -> if (counts[s] > 0) sums[s] / counts[s] else 0L }
        val parts = stages.indices.joinToString(", ") { s ->
            if (counts[s] == 0) "${stages[s]} -" else "${stages[s]} %.2f (worst %.2f)".format(sums[s] / counts[s] / 1e6, worst[s] / 1e6)
        }
        val line = "GPU ms/frame: $parts; sum of averages %.2f${if (disjoint > 0) ", $disjoint disjoint" else ""}".format(total / 1e6)
        Log.d(tag, line)
        GpuStats.last = line
        sums.fill(0)
        worst.fill(0)
        counts.fill(0)
        disjoint = 0
    }

    fun release() {
        if (available) GLES30.glDeleteQueries(ids.size, ids, 0)
    }

    private fun collect(i: Int) {
        GLES30.glGetQueryObjectuiv(ids[i], GLES30.GL_QUERY_RESULT_AVAILABLE, one, 0)
        if (one[0] == 0) return
        GLES30.glGetQueryObjectuiv(ids[i], GLES30.GL_QUERY_RESULT, one, 0)
        inFlight[i] = false
        // Unsigned 32-bit nanoseconds (a frame is far under 4 s).
        val ns = one[0].toLong() and 0xFFFF_FFFFL
        GLES30.glGetIntegerv(GL_GPU_DISJOINT_EXT, one, 0)
        // Ignore results across a disjoint event (frequency change, context switch): they are meaningless.
        if (one[0] != 0) {
            disjoint++
            return
        }
        val stage = i % stages.size
        sums[stage] += ns
        counts[stage]++
        if (ns > worst[stage]) worst[stage] = ns
    }

    companion object {
        private const val FRAMES = 4
        private const val LOG_INTERVAL_MS = 5000L
        private const val GL_TIME_ELAPSED_EXT = 0x88BF
        private const val GL_GPU_DISJOINT_EXT = 0x8FBB
    }
}

/** The last [GpuTimer] line (or why there is none), for the camera's recording vitals; null before any. */
object GpuStats {
    @Volatile
    var last: String? = null
}
