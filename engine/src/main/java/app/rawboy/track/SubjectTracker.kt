package app.rawboy.track

import java.util.Locale
import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Finds people and animals in a small grey copy of the viewfinder ([SubjectFinder]; a stand-in in tests). */
interface FigureFinder {
    /**
     * All of them; a person's [Figure.aim] is where the head should be, judging by the figure. [around]: only those near it,
     * looked for larger: small figures are found there that are missed in the whole picture.
     */
    fun figures(frame: LumaFrame, around: Box? = null): List<Figure>

    /** The head of the person [figure], seen from any side; null when it can't be told. */
    fun head(frame: LumaFrame, figure: Figure): Box?
}

/** A grey copy, upright as the viewfinder shows it with the phone upright. [degrees]: the phone's clockwise turn, in quarter turns. */
class LumaFrame(val width: Int, val height: Int, val luma: ByteArray, val degrees: Int)

/**
 * Follows a subject through the viewfinder's grey copies. [PatternTracker] finds the tapped spot in every one; a few times
 * a second a [FigureFinder] looks for people and animals, and when the spot is on one of them, the spot moves to the
 * person's face, or to the head when no face shows, and back there whenever the picture lost it (a turned head) or it slid
 * off. Anything else is followed by its pattern alone.
 *
 * Without a [finder] (or while it can't load) only the pattern is followed. Not thread-safe: the owner calls everything
 * under one lock; the finder works on [looks] and its answer is taken with the next copy.
 */
class SubjectTracker(
    private val finder: FigureFinder?,
    private val looks: Executor,
    private val clock: () -> Long,
    private val log: (String) -> Unit = {},
) {
    enum class End {
        /** The spot has too little detail to be found again, and nobody is there. */
        TOO_PLAIN,
        LOST,
    }

    /**
     * One copy's answer. ([x], [y]): the subject, or where it was last while not [seen]. ([markX], [markY]): where to show
     * it: it slides over to another place instead of jumping. [changed]: another subject, or another part of it, than in
     * the copy before: whoever turns after it has to glide there. [ageMs]: how long before this copy it was seen there.
     * [sureX], [sureY]: whether the picture tells its place that way: along an edge it slides, and a gimbal turning after it
     * would push it on.
     */
    data class Sight(
        val x: Float,
        val y: Float,
        val markX: Float,
        val markY: Float,
        val seen: Boolean,
        val searching: Boolean = false,
        val changed: Boolean = false,
        val end: End? = null,
        val ageMs: Long = 0,
        val sureX: Boolean = true,
        val sureY: Boolean = true,
    )

    /** What was asked for by [start], for the first copy after it. */
    private class Begin(val x: Float, val y: Float, val face: Box?, val any: Boolean, val exact: Boolean)

    /** A look of the finder: which start it belongs to, its copy, where the patch was in it. */
    private class Look(
        val run: Int, val frame: LumaFrame, val at: Long, val patch: Pair<Float, Float>?, val begin: Begin?,
        val target: Figure?, val unseenMs: Long,
    )
    /** [tookMs]: how long the finder worked on it. */
    private class Answer(val look: Look, val figure: Figure?, val tookMs: Long)

    private var tracker = PatternTracker()
    private var spare = PatternTracker()
    /** Bumped by every start and stop: answers of before are dropped. */
    private var run = 0
    private var begin: Begin? = null
    private var active = false
    /** The first look is still out: whether the spot is on somebody isn't known yet. */
    private var choosing = false
    /** The person or animal followed, moved along with the patch; null for anything else. */
    private var target: Figure? = null
    private var patch: Pair<Float, Float>? = null
    /** The patch was put on another place, but hasn't been seen there yet. */
    private var moved = false
    private var last = 0f to 0f
    private var lastCopy = 0L
    private var lastSeen = 0L
    private var lastLook = 0L
    private var looking = false
    /** Looks still to come at a tapped thing: a figure missed in one copy is often found in the next. */
    private var tries = 0
    /** Where the last look had the head, from the patch, when that was somewhere else ([stays]). */
    private var doubted: Pair<Float, Float>? = null
    /** What the last look cost. */
    private var lookMs = 0L
    private val answer = AtomicReference<Answer?>()
    /** Where the mark was shown last; null before a start's first copy: a new subject's mark begins where it was tapped. */
    private var shown: Pair<Float, Float>? = null
    /** The mark's distance from the subject, taken back over [MARK_GLIDE_MS] from [markFrom]. */
    private var markOff = 0f to 0f
    private var markFrom = 0L

    /** A hot phone: no searching of the whole picture, and fewer looks. */
    @Volatile
    var saving = false
        set(value) {
            field = value
            tracker.searchesFrame = !value
            spare.searchesFrame = !value
        }

    /** Whether the subject is a person or an animal. */
    val onFigure get() = target != null

    /**
     * Follows what is at ([x], [y]): the person or animal there, else the thing itself. [face]: a face the camera already
     * sees there. [any]: no place was pointed at: the main person or animal in the picture, else what is at ([x], [y]).
     * [exact]: that very spot, whoever it is on.
     */
    fun start(x: Float, y: Float, face: Box? = null, any: Boolean = false, exact: Boolean = false) {
        stop()
        begin = Begin(x, y, face, any, exact)
        last = (face?.x ?: x) to (face?.y ?: y)
        active = true
    }

    fun stop() {
        run++
        begin = null
        active = false
        choosing = false
        tries = 0
        moved = false
        target = null
        patch = null
        doubted = null
        answer.set(null)
        shown = null
        markOff = 0f to 0f
        tracker.stop()
    }

    /** The newest copy; [faces]: those the camera's own detector sees now, if any. Null while nothing is followed. */
    fun frame(frame: LumaFrame, faces: List<Box> = emptyList()): Sight? {
        if (!active) return null
        val now = clock()
        // Copies stopped for a while (Settings, the screen off): that time isn't the subject out of sight.
        if (now - lastCopy > PAUSE_MS) {
            tracker.rebase(now)
            lastSeen = now
        }
        lastCopy = now
        begin?.let { return first(it, frame, now) }

        // Told with the first sighting there.
        var changed = moved
        moved = false
        var ageMs = 0L
        var fromLook = false
        answer.getAndSet(null)?.let { a ->
            if (a.look.run == run) {
                looking = false
                lookMs = a.tookMs
                val was = choosing
                choosing = false
                val f = a.figure
                if (f != null) {
                    if (target == null) log("a ${f.kind.name.lowercase(Locale.ROOT)}, head at ${place(f.aim.x, f.aim.y)}")
                    target = f
                    if (belongs(a, f)) {
                        if (!f.guessed) doubted = null
                        patch?.let { carry(a, it) }
                    } else if (stays(a, f, faces)) {
                        // Followed on where it is: the figure's middle of the head is there as far as anybody knows.
                        patch?.let { (x, y) -> target = f.copy(aim = f.aim.moved(x - f.aim.x, y - f.aim.y)) }
                    } else {
                        doubted = null
                        val from = patch
                        val placed = seat(a, f.aim, frame, now)
                        if (placed && from != null) log("from ${place(from.first, from.second)} to the head at ${place(f.aim.x, f.aim.y)}")
                        if (placed || patch == null) changed = true
                        if (!placed) {
                            last = f.aim.x to f.aim.y
                            ageMs = now - a.look.at
                            fromLook = true
                        }
                    }
                    lastSeen = max(lastSeen, a.look.at)
                } else if (was && !tracker.active) {
                    return over(End.TOO_PLAIN)
                }
            }
        }

        val before = patch
        val r = tracker.update(frame.width, frame.height, frame.luma, now)
        patch = null
        if (r != null && r.found) {
            patch = r.x to r.y
            fromLook = false
            target = target?.let { t ->
                if (changed) t.moved(r.x - t.aim.x, r.y - t.aim.y)
                else if (before != null) t.moved(r.x - before.first, r.y - before.second)
                else t
            }
            last = r.x to r.y
            lastSeen = now
        } else if (!fromLook) {
            moved = changed
            changed = false
            faceAgain(faces, now - lastSeen)?.let { face ->
                if (seat(frame, face, now)) {
                    target = target?.let { it.moved(face.x - it.aim.x, face.y - it.aim.y) }
                    changed = true
                    moved = false
                    patch = face.x to face.y
                    last = face.x to face.y
                    lastSeen = now
                }
            }
        }
        val unseen = now - lastSeen
        val gone = if (tracker.active) r?.lost == true else !choosing && unseen > GIVE_UP_MS
        if (gone && !(target != null && unseen <= GIVE_UP_MS)) return over(End.LOST)
        look(frame, now)
        val seen = patch != null || fromLook
        return sight(now, seen, searching = !seen && unseen > PatternTracker.LOST_AFTER_MS, changed, ageMs = if (fromLook) ageMs else 0L)
            // On a figure the looks put a slid patch right.
            .copy(sureX = target != null || r?.looseX != true, sureY = target != null || r?.looseY != true)
    }

    /** The first copy: the spot is followed at once, while the finder looks who is there. */
    private fun first(b: Begin, frame: LumaFrame, now: Long): Sight {
        begin = null
        lastSeen = now
        val at = b.face ?: Box.around(b.x, b.y, 0f, 0f)
        val scale = b.face?.let { patchScale(it, frame, FACE_SHARE) } ?: 1f
        val started = tracker.start(frame.width, frame.height, frame.luma, at.x, at.y, now, scale)
        log("start at ${place(at.x, at.y)}, face ${b.face != null}: ${if (started) "following" else "too plain"}")
        if (started) patch = at.x to at.y
        last = at.x to at.y
        if (b.face != null) {
            target = Figure(Figure.Kind.PERSON, b.face, b.face)
        }
        choosing = finder != null && b.face == null && !b.exact
        if (!started && !choosing && target == null) return over(End.TOO_PLAIN)
        tries = if (choosing) TRIES else 0
        lastLook = 0L
        looking = false
        look(frame, now, b)
        return sight(now, seen = started, changed = true)
    }

    /** Asks the finder about this copy when it is time: soon after a start, then a few times a second while on a figure. */
    private fun look(frame: LumaFrame, now: Long, first: Begin? = null) {
        val finder = finder ?: return
        if (target == null && !choosing && (tries == 0 || patch == null)) return
        if (looking || now - lastLook < lookEvery()) return
        looking = true
        lastLook = now
        if (tries > 0) tries--
        val ask = Look(run, frame, now, patch, first?.takeIf { it.face == null }, target, now - lastSeen)
        looks.execute {
            val from = clock()
            val figure = runCatching { choose(finder, ask) }.onFailure { log("a look failed: $it") }.getOrNull()
            answer.set(Answer(ask, figure, clock() - from))
        }
    }

    /** While the pattern holds the subject, the looks only check on it: they may keep a third of a core busy, no more. */
    private fun lookEvery(): Long = when {
        saving -> SAVING_LOOK_MS
        patch != null -> (lookMs * LOOK_REST).coerceIn(LOOK_MS, SAVING_LOOK_MS)
        else -> LOOK_MS
    }

    /** On the finder's thread: the figure meant, with its head. */
    private fun choose(finder: FigureFinder, ask: Look): Figure? {
        val b = ask.begin
        val t = ask.target
        val figure = when {
            t != null -> SubjectPick.again(t, ask.patch, ask.unseenMs, finder.figures(ask.frame, t.box.takeIf { ask.patch != null }))
            b?.any == true -> SubjectPick.main(finder.figures(ask.frame))
            else -> {
                val (x, y) = b?.let { it.x to it.y } ?: ask.patch ?: return null
                SubjectPick.at(x, y, finder.figures(ask.frame))
                    ?: SubjectPick.at(x, y, finder.figures(ask.frame, Box.around(x, y, 0f, 0f)))
            }
        } ?: return null
        if (figure.kind != Figure.Kind.PERSON) return figure
        return finder.head(ask.frame, figure)?.let { figure.copy(aim = it) } ?: figure.copy(guessed = true)
    }

    /** Whether the patch was on [f]'s head in that look's copy already, and about as large. */
    private fun belongs(a: Answer, f: Figure): Boolean {
        val p = a.look.patch ?: return false
        if (patch == null || !tracker.active) return false
        val off = if (f.kind == Figure.Kind.PERSON) ON_HEAD else ON_ANIMAL
        val w = f.aim.width
        val h = f.aim.height
        if (abs(p.first - f.aim.x) > off * w || abs(p.second - f.aim.y) > off * h) return false
        val like = tracker.scale / patchScale(f.aim, a.look.frame, share(f))
        return like in 0.5f..2f
    }

    /**
     * Whether the patch stays although this look has [f]'s head somewhere else: the pose now and then puts a head on a
     * chest or a knee, and the ring and the gimbal went there and back. So a patch that was on the head and is still seen
     * moves only when the next look says the same place, and never off a face the camera sees there, nor to a guess.
     */
    private fun stays(a: Answer, f: Figure, faces: List<Box>): Boolean {
        val then = a.look.patch ?: return false
        val here = patch ?: return false
        if (!tracker.active || f.kind != Figure.Kind.PERSON) return false
        if (faces.any { it.holds(here.first, here.second) }) {
            doubted = null
            return true
        }
        // Nobody was followed before this look: the tap was on the body, the head is news.
        if (a.look.target == null) return false
        if (f.guessed) return true
        val off = f.aim.x - then.first to f.aim.y - then.second
        val before = doubted
        doubted = off
        return before == null || abs(off.first - before.first) > ON_HEAD * f.aim.width || abs(off.second - before.second) > ON_HEAD * f.aim.height
    }

    /** The figure as it was in the look's copy, moved as far as the patch has gone since. */
    private fun carry(a: Answer, now: Pair<Float, Float>) {
        val then = a.look.patch ?: return
        target = target?.moved(now.first - then.first, now.second - then.second)
    }

    /** Puts the patch on [aim], found in an earlier copy: here when it is known how far things have moved, else there. */
    private fun seat(a: Answer, aim: Box, frame: LumaFrame, now: Long): Boolean {
        val then = a.look.patch
        val here = patch
        if (then != null && here != null) {
            carry(a, here)
            return seat(frame, aim.moved(here.first - then.first, here.second - then.second), now)
        }
        return seat(a.look.frame, aim, now)
    }

    /** False when [aim] is too plain; the patch then stays as it was. */
    private fun seat(frame: LumaFrame, aim: Box, now: Long): Boolean {
        val share = target?.let { share(it) } ?: FACE_SHARE
        if (!spare.start(frame.width, frame.height, frame.luma, aim.x, aim.y, now, patchScale(aim, frame, share))) return false
        val old = tracker
        tracker = spare
        spare = old
        old.stop()
        return true
    }

    /**
     * A face the camera sees while the patch is lost ([unseenMs] so far): the one where the head was, else, after a while,
     * the only one. A turned head no longer looks as it did, but it is still that face.
     */
    private fun faceAgain(faces: List<Box>, unseenMs: Long): Box? {
        if (target?.kind != Figure.Kind.PERSON) return null
        return faces.minByOrNull { hypot(it.x - last.first, it.y - last.second) }
            ?.takeIf { abs(it.x - last.first) < it.width && abs(it.y - last.second) < it.height }
            ?: faces.singleOrNull()?.takeIf { finder == null || unseenMs > ONLY_FACE_MS }
    }

    private fun share(f: Figure) = if (f.kind == Figure.Kind.PERSON) FACE_SHARE else ANIMAL_SHARE

    private fun patchScale(aim: Box, frame: LumaFrame, share: Float) =
        (min(aim.width * frame.width, aim.height * frame.height) * share / PatternTracker.TEMPLATE_SIZE).coerceIn(MIN_PATCH, MAX_PATCH)

    private fun sight(now: Long, seen: Boolean, searching: Boolean = false, changed: Boolean = false, ageMs: Long = 0L): Sight {
        val (x, y) = last
        shown?.takeIf { changed }?.let {
            markOff = it.first - x to it.second - y
            markFrom = now
        }
        val t = ((now - markFrom).toFloat() / MARK_GLIDE_MS).coerceIn(0f, 1f)
        val left = 1f - t * t * (3f - 2f * t)
        val mark = x + markOff.first * left to y + markOff.second * left
        shown = mark
        return Sight(x, y, mark.first, mark.second, seen, searching, changed, ageMs = ageMs)
    }

    private fun over(why: End): Sight {
        val (x, y) = last
        log("${if (why == End.LOST) "lost" else "too plain"} at ${place(x, y)}")
        stop()
        return Sight(x, y, x, y, seen = false, end = why)
    }

    private fun place(x: Float, y: Float) = "%.2f, %.2f".format(Locale.ROOT, x, y)

    companion object {
        private const val PAUSE_MS = 1_000L
        /** Between the finder's looks. */
        const val LOOK_MS = 250L
        /** On a hot phone, and at most on one where a look takes long: [LOOK_REST] times as long as it takes. */
        const val SAVING_LOOK_MS = 700L
        private const val LOOK_REST = 3
        /** Looks for a figure at a tap before it is taken for a thing. */
        const val TRIES = 3
        private const val GIVE_UP_MS = PatternTracker.LOST_AFTER_MS + PatternTracker.SEARCH_FOR_MS
        const val MARK_GLIDE_MS = 350L
        private const val ONLY_FACE_MS = 1_500L
        /** How far off the middle of the head (share of its size) the patch may sit before it is put back. */
        private const val ON_HEAD = 0.45f
        private const val ON_ANIMAL = 0.35f
        /** The patch's side for a head or an animal of a size. */
        private const val FACE_SHARE = 1f
        private const val ANIMAL_SHARE = 0.6f
        private const val MIN_PATCH = 0.6f
        private const val MAX_PATCH = 4f
    }
}
