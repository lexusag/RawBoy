package app.rawboy.gl

import android.opengl.EGLContext

/**
 * What a RAW take's recorder and the viewfinder share on the GPU, so that a frame isn't uploaded and developed twice (they
 * draw on one GPU, and the recorder's time per frame is mostly waiting for it).
 *
 * The recorder makes its GL context in the viewfinder's share group ([context]). Then
 * - every raw frame is uploaded once: the viewfinder draws from the recorder's texture ([RawPreviewFrames.offerUploaded]);
 * - a developed take's picture is developed once: the recorder draws it into a texture of its [PictureRing], copies it to
 *   the encoder, and the viewfinder only turns it onto the screen ([ViewfinderRenderer]).
 *
 * The recorder never waits for the viewfinder: without a free picture it develops straight into the encoder as before.
 * Without a share group (the phone refuses one, the view was made again during the take) both work apart, as before.
 */
class ViewfinderShare internal constructor() {
    /** The viewfinder's GL context, null while there is none. Set on its GL thread. */
    @Volatile
    internal var context: EGLContext? = null

    /**
     * The viewfinder can show the file's picture now: it has nothing to add that the file hasn't (a loupe, a held double
     * exposure). Digital zoom is in the file's picture. Set at every draw ([offerToShow]).
     */
    @Volatile
    var wanted = false
        internal set

    /** The pictures of the take that runs, null when it shares none. */
    @Volatile
    internal var pictures: PictureRing? = null

    /** What the viewfinder says at every draw: [able] to show the take's pictures, if there are any in its share group. */
    internal fun offerToShow(able: Boolean) {
        wanted = able && context != null && pictures?.group === context
    }

    /** The viewfinder is fed with the take's pictures: raw frames for it would only be drawn over. */
    val showsPictures: Boolean get() = wanted && pictures?.started == true

    /** The viewfinder's context has gone; textures shared with it are the recorder's alone now. */
    internal fun detach() {
        context = null
        wanted = false
    }

    companion object {
        /**
         * Clockwise quarter turns from the file's picture to the window, applied before the mirror: the file is turned
         * [fileRotation] degrees from the sensor, the upright viewfinder [viewRotation]; the window shows that turned
         * [windowTurns] more. A mirror image turns the other way round.
         */
        fun turns(viewRotation: Int, fileRotation: Int, windowTurns: Int, mirror: Boolean): Int {
            val toUpright = (viewRotation - fileRotation) / 90
            return Math.floorMod(toUpright + if (mirror) -windowTurns else windowTurns, 4)
        }
    }
}

/**
 * The few textures a take's developed pictures go round in: one being drawn by the recorder, one waiting, one on the screen.
 * Only the bookkeeping (no GL calls), safe from both threads. Sync objects travel with a picture: [SharedPicture.ready] is
 * the recorder's to delete, [SharedPicture.read] too. [group]: the viewfinder's context the textures are shared with.
 */
internal class PictureRing(val group: Any?, size: Int = 3) {
    private val free = ArrayDeque(List(size) { SharedPicture() })
    private var waiting: SharedPicture? = null
    private var closed = false

    /** The first picture has been published. */
    @Volatile
    var started = false
        private set

    /** A picture to draw into, or null when the viewfinder holds on to the others (don't wait: draw without). Recorder. */
    @Synchronized
    fun take(): SharedPicture? = if (closed) null else free.removeFirstOrNull()

    /** [picture] is drawn: it is the newest now, and one still waiting is used again. Recorder. */
    @Synchronized
    fun publish(picture: SharedPicture) {
        waiting?.let(free::addLast)
        waiting = picture
        started = true
    }

    /** The newest picture not shown yet, now the viewfinder's until [giveBack]. Viewfinder. */
    @Synchronized
    fun newest(): SharedPicture? = waiting.also { waiting = null }

    /** The viewfinder has done with [picture]. True: the take has ended, and its textures are the viewfinder's to delete. */
    @Synchronized
    fun giveBack(picture: SharedPicture): Boolean {
        if (!closed) free.addLast(picture)
        return closed
    }

    /** The take ends: the pictures the viewfinder doesn't hold, for the recorder to delete. */
    @Synchronized
    fun close(): List<SharedPicture> {
        closed = true
        started = false
        val left = free + listOfNotNull(waiting)
        free.clear()
        waiting = null
        return left
    }
}

/** One developed picture of a take, as it went into the file, and the small linear copy it was developed with. */
internal class SharedPicture {
    /** The developed picture (display-encoded, first row at the bottom, as a window's), the file's size or below. */
    var texture = 0
    var width = 0
    var height = 0

    /** The ~512 px linear copy of the whole sensor frame (first row at the top), for the subject tracker. */
    var base = 0
    var baseWidth = 0
    var baseHeight = 0

    /** Share of [base]'s width and height the picture shows (centred). */
    var cropX = 1f
    var cropY = 1f

    /** Clockwise degrees from the sensor to the picture. */
    var rotation = 0
    var timestampNs = 0L

    /** Passed once the picture is drawn (made by the recorder), 0 = never. */
    var ready = 0L

    /** Passed once the viewfinder has finished reading it, 0 = it never did. */
    var read = 0L
}
