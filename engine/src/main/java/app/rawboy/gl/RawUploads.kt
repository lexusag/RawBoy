package app.rawboy.gl

import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.GLES30
import android.os.Process
import android.util.Log
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Takes a live recorder's raw frames from its queue and uploads them to textures on a thread and GL context of its own, so
 * the next frame is uploaded while the GPU still develops the last. On one thread the two took turns: ~9 ms of upload
 * and ~20 ms of GPU a frame on the Pixel 9 Pro, 30 of the 33 ms there are at 30 fps.
 *
 * Made by [RawVideoFrameRenderer.startUploads], whose thread [poll]s the uploaded frames in order, draws them and gives
 * them back with [release]. With a [viewfinder] in the same share group its frames ([RawPreviewFrame.show]) are drawn from
 * these textures too.
 */
class RawUploads internal constructor(
    private val display: EGLDisplay,
    config: EGLConfig,
    share: EGLContext,
    private val queue: RawPreviewFrames,
    threadPriority: Int?,
    private val viewfinder: RawPreviewFrames? = null,
    /** The viewfinder's context this one shares with: a view made again since is outside the group. */
    private val group: EGLContext? = null,
) {
    /** One uploaded frame: its levels and shading in [frame], its samples in [texture] once [ready] has passed. */
    class Uploaded internal constructor(private val onFree: (Uploaded) -> Unit) {
        lateinit var frame: RawPreviewFrame
            internal set
        internal val upload = RawTexture()
        internal var ready = 0L
        /** Passed once the GPU has finished reading [upload], so it can be written again; 0 = never drawn. */
        internal var read = 0L
        /** As [ready] and [read], for the viewfinder; the upload thread deletes both. */
        internal var shownReady = 0L
        internal var shownRead = 0L
        private var holders = 0

        /** The recorder or the viewfinder reads it from now on, until it has [letGo]. */
        @Synchronized
        internal fun hold() {
            holders++
        }

        internal fun letGo() {
            val last = synchronized(this) { --holders == 0 }
            if (last) onFree(this)
        }

        /** The viewfinder draws from it no more; on its GL thread, before [letGo]. */
        internal fun fenceShown() {
            shownRead = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
            GLES30.glFlush()
        }
    }

    /** With a viewfinder one more: it keeps the frame on the screen while the recorder goes on. */
    private val slots = if (viewfinder != null) SLOTS + 1 else SLOTS
    private val free = ArrayBlockingQueue<Uploaded>(slots).apply { repeat(slots) { add(Uploaded(::onFree)) } }
    private val done = ArrayBlockingQueue<Uploaded>(slots)

    /** A texture nobody reads any more: used again, or once the take is over ([close]) for its last reader to delete. */
    private fun onFree(u: Uploaded) {
        synchronized(free) {
            if (!closed) {
                free.put(u)
                return
            }
        }
        // Only from the viewfinder's GL thread, which fenced it: in any other context the texture's number may be another's.
        // A viewfinder that has gone took its context along, and the group goes with the last one.
        if (u.shownRead == 0L) return
        for (sync in longArrayOf(u.ready, u.read, u.shownReady, u.shownRead)) if (sync != 0L) GLES30.glDeleteSync(sync)
        u.upload.release()
    }

    private var closed = false
    private val context: EGLContext

    @Volatile
    private var stopping = false

    @Volatile
    private var error: Throwable? = null

    /** Time the last upload took (ns). */
    @Volatile
    var lastUploadNs = 0L
        private set

    /** [frames]' viewfinder draws from these textures: a frame for it only has to be marked ([RawPreviewFrame.show]). */
    fun shows(frames: RawPreviewFrames): Boolean = frames === viewfinder && !stopping && error == null && frames.share.context === group

    /** Uploaded frames that wait to be drawn. */
    val waiting: Int get() = done.size

    private val thread: Thread

    init {
        context = EGL14.eglCreateContext(
            display, config, share, intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, 3, EGL14.EGL_NONE), 0,
        )
        check(context != EGL14.EGL_NO_CONTEXT) { "no shared context: 0x${EGL14.eglGetError().toString(16)}" }
        val current = CountDownLatch(1)
        thread = Thread({
            threadPriority?.let { runCatching { Process.setThreadPriority(it) } }
            val ok = EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, context)
            if (!ok) error = IllegalStateException("no surfaceless context: 0x${EGL14.eglGetError().toString(16)}")
            current.countDown()
            if (ok) run()
        }, "RawBoy-upload").apply { start() }
        current.await(2, TimeUnit.SECONDS)
        error?.let {
            EGL14.eglDestroyContext(display, context)
            throw it
        }
    }

    private fun run() {
        var filling: Uploaded? = null
        try {
            while (!stopping) {
                val slot = free.poll(WAIT_MS, TimeUnit.MILLISECONDS) ?: continue
                filling = slot
                var frame: RawPreviewFrame? = null
                while (!stopping && frame == null) frame = queue.poll(WAIT_MS)
                if (frame == null) break
                for (read in longArrayOf(slot.read, slot.shownRead)) if (read != 0L) {
                    GLES30.glWaitSync(read, 0, GLES30.GL_TIMEOUT_IGNORED)
                    GLES30.glDeleteSync(read)
                }
                slot.read = 0L
                slot.shownRead = 0L
                if (slot.shownReady != 0L) GLES30.glDeleteSync(slot.shownReady)
                slot.shownReady = 0L
                val start = System.nanoTime()
                slot.frame = frame
                slot.upload.upload(frame.width, frame.height, frame.data, frame.rowStride)
                slot.ready = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
                val shown = viewfinder?.takeIf { frame.show && shows(it) && !it.share.showsPictures }
                if (shown != null) slot.shownReady = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
                GLES30.glFlush()
                lastUploadNs = System.nanoTime() - start
                slot.hold()
                shown?.offerUploaded(slot) // before the recorder can let go of the frame, whose levels it copies
                done.put(slot)
                filling = null
            }
        } catch (t: Throwable) {
            Log.e("RawBoyRawRec", "raw upload failed", t)
            error = t
        } finally {
            // For [close] to delete: in a share group with the viewfinder a texture outlives this context.
            filling?.let(free::offer)
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
        }
    }

    /** The oldest uploaded frame, waiting up to [timeoutMs] for one; give it back with [release]. */
    fun poll(timeoutMs: Long): Uploaded? {
        error?.let { throw it }
        val u = done.poll(timeoutMs, TimeUnit.MILLISECONDS) ?: return null
        GLES30.glWaitSync(u.ready, 0, GLES30.GL_TIMEOUT_IGNORED)
        GLES30.glDeleteSync(u.ready)
        u.ready = 0L
        return u
    }

    /** The frame has been drawn (or skipped): its buffer goes back to the queue, its texture is used again. */
    fun release(u: Uploaded) {
        u.read = GLES30.glFenceSync(GLES30.GL_SYNC_GPU_COMMANDS_COMPLETE, 0)
        GLES30.glFlush()
        queue.recycle(u.frame)
        u.letGo()
    }

    /** Ends the thread and frees the textures; on the renderer's thread, its context current. */
    internal fun close() {
        stopping = true
        thread.join(2_000L)
        viewfinder?.dropUploaded()
        for (slot in done.toList()) {
            queue.recycle(slot.frame)
            slot.letGo()
        }
        // The one on the screen stays, for the viewfinder to delete once it shows something else.
        val left = synchronized(free) {
            closed = true
            free.toList()
        }
        for (slot in left) {
            for (sync in longArrayOf(slot.ready, slot.read, slot.shownReady, slot.shownRead)) if (sync != 0L) GLES30.glDeleteSync(sync)
            slot.upload.release()
        }
        EGL14.eglDestroyContext(display, context)
    }

    private companion object {
        /** One being drawn, one waiting, one being uploaded. */
        const val SLOTS = 3
        const val WAIT_MS = 30L
    }
}

/** A raw frame's samples as an R16UI texture. */
internal class RawTexture {
    var id = 0
        private set
    private var width = 0
    private var height = 0

    /** Writes [data] ([rowStride] bytes a row) into the texture, made again for another size. */
    fun upload(w: Int, h: Int, data: java.nio.ByteBuffer, rowStride: Int) {
        if (id == 0 || width != w || height != h) {
            release()
            val ids = IntArray(1)
            GLES30.glGenTextures(1, ids, 0)
            id = ids[0]
            GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
            GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, 1, GLES30.GL_R16UI, w, h)
            // Integer textures can't be filtered; texelFetch only.
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_NEAREST)
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_NEAREST)
            width = w
            height = h
        }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 2)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ROW_LENGTH, rowStride / 2)
        data.rewind()
        GLES30.glTexSubImage2D(
            GLES30.GL_TEXTURE_2D, 0, 0, 0, w, h, GLES30.GL_RED_INTEGER, GLES30.GL_UNSIGNED_SHORT, data,
        )
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ROW_LENGTH, 0)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
    }

    fun release() {
        if (id != 0) GLES30.glDeleteTextures(1, intArrayOf(id), 0)
        id = 0
    }
}
