package app.rawboy.track

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Follows the patch under the camera's focus point from one greyscale frame to the next (one byte per pixel, row 0 =
 * top, upright as the viewfinder shows it; about 320 px on the long side). Zero-mean normalised cross-correlation of a
 * template, searched near where the patch should be, at its last size and a little smaller and larger, so a subject
 * the camera walks up to (or away from) keeps being found as it grows. The region around the predicted spot is
 * resampled to the template's scale, searched at half resolution, then refined, to between pixels.
 *
 * The template slowly takes on the patch's new look while the match is good, so a turning subject keeps being found,
 * but a match must still resemble the patch as first tapped ([ANCHOR_SCORE]), or the learning would let it drift onto
 * whatever replaced the subject. Among similar matches (a striped door, tiles) the one nearest where the patch was
 * expected wins ([PRIOR]). A patch expected past the frame's edge counts as not found: what is left inside matches
 * poorly anyway, and a search kept inside the frame would settle on the next thing there.
 *
 * Positions are fractions of the frame (x right, y down). [update] holds the last position while the match is poor
 * (a brief occlusion). Once it has been poor for [lostAfterMs] it searches the whole frame a few times a second (then
 * about once a second) for [searchForMs] longer, against the patch as first tapped and a few later views of it that look
 * unlike each other, and takes the patch up again only for a match that is strong, has no rival elsewhere and still
 * holds in the next frame (following the wrong thing is worse than giving up). Then it is lost. Frames may change their
 * size on the way ([resize]).
 *
 * A match with a second peak nearly as strong (a repeating pattern, a straight edge) is still followed, but nothing is
 * learned from it.
 *
 * Not thread-safe: one caller at a time. Port of iOS's PatternTracker.swift (its object hooks — `learns`, `refuses`,
 * `likeness`, `reframe`, `texturedSpots` — serve the iPhone's detectors and digital-zoom copies and are not ported).
 */
class PatternTracker(
    /** Template side, px (of the frame, at the size the patch was tapped). */
    private val size: Int = TEMPLATE_SIZE,
    /** How far the patch may move between frames, template px (on top of its last move). */
    private val reach: Int = SEARCH_REACH,
    private val lostAfterMs: Long = LOST_AFTER_MS,
    private val searchForMs: Long = SEARCH_FOR_MS,
) {
    /**
     * One frame's answer: where the patch is, how well it matched (-1..1), its size against the tap's ([scale]),
     * whether it was [found] in this frame (else its last position is held), whether it is lost for good, whether the
     * whole frame is being [searching] for it, and whether something else nearby matched about as well ([ambiguous]):
     * beside it ([looseX]), above or below it ([looseY]). Along an upright edge every place looks the same, so there the
     * answer's y says nothing, but its x does.
     */
    data class Result(
        val x: Float,
        val y: Float,
        val score: Float,
        val lost: Boolean,
        val scale: Float = 1f,
        val found: Boolean = !lost,
        val searching: Boolean = false,
        val looseX: Boolean = false,
        val looseY: Boolean = false,
    ) {
        val ambiguous get() = looseX || looseY
    }

    private var width = 0
    private var height = 0
    /** Zero-mean template, and the same as first tapped. */
    private var template: FloatArray? = null
    private var anchor: FloatArray? = null
    /** Later views of the patch, unlike the anchor and each other; oldest first. */
    private val views = ArrayList<FloatArray>()
    private var lastView = 0L
    /** After a loss: whether the whole frame is searched, when it last was, how often, and a match to be confirmed. */
    private var searching = false
    private var lastSearch = 0L
    private var searches = 0
    private var pending: Found? = null
    /** Patch centre (frame px), its last move, and its side in frame px per template px. */
    private var cx = 0f
    private var cy = 0f
    private var vx = 0f
    private var vy = 0f
    var scale = 1f
        private set
    private var lastGood = 0L
    /** The search region (template px, [size] + 2 [reach] square) and its half-resolution copy, reused between frames. */
    private val region = FloatArray((size + 2 * reach) * (size + 2 * reach))
    private val regionHalf = FloatArray((size / 2 + reach) * (size / 2 + reach))
    /** The whole frame at a search's scale and its half-resolution copy, kept while the size stays the same. */
    private var whole = FloatArray(0)
    private var wholeHalf = FloatArray(0)
    private var wholeW = 0
    private var wholeH = 0
    /** The half-resolution correlations of the last local search. */
    private val peaks = FloatArray((reach + 1) * (reach + 1))

    val active get() = template != null

    /**
     * False while the whole frame mustn't be searched after a loss (the phone is hot): the patch is only held, and a
     * search already found is still confirmed.
     */
    @Volatile
    var searchesFrame = true

    /**
     * Starts following the patch around ([x], [y]) of this frame at [now] (ms, any monotonic clock). Returns false, and
     * follows nothing, when the patch has too little detail to be found again (a plain wall, the sky). [scale]: frame
     * px per template px, above 1 to take a patch sized to a larger object.
     */
    fun start(width: Int, height: Int, grey: ByteArray, x: Float, y: Float, now: Long, scale: Float = 1f): Boolean {
        stop()
        if (width < size * 2 || height < size * 2 || grey.size < width * height) return false
        val patchScale = scale.coerceIn(MIN_SCALE, maxScale(width, height))
        val s = size * patchScale
        val px = (x * width).coerceIn(s / 2f, width - s / 2f)
        val py = (y * height).coerceIn(s / 2f, height - s / 2f)
        val f = FloatArray(size * size)
        sample(grey, width, height, px, py, patchScale, size, size, f)
        if (std(f) < MIN_STD) return false
        this.width = width
        this.height = height
        template = zeroMean(f)
        anchor = template!!.copyOf()
        cx = px
        cy = py
        vx = 0f
        vy = 0f
        this.scale = patchScale
        lastGood = now
        lastView = now
        return true
    }

    /** Finds the patch in the next frame; null when nothing is being followed. */
    fun update(width: Int, height: Int, grey: ByteArray, now: Long): Result? {
        if (template == null) return null
        if (width != this.width || height != this.height) resize(width, height)
        if (width < size * 2 || height < size * 2 || grey.size < width * height) {
            stop()
            return Result(cx / max(1, this.width), cy / max(1, this.height), 0f, lost = true, scale, found = false)
        }
        var score = 0f
        var found = false
        var looseX = false
        var looseY = false
        if (searching) {
            val m = searchAgain(grey, width, height, now)
            if (m != null) {
                score = m.score
                found = true
            }
        } else {
            val f = follow(grey, width, height, now)
            score = f.score
            found = f.found
            looseX = f.looseX
            looseY = f.looseY
        }
        val unseen = now - lastGood
        val lost = unseen > lostAfterMs + searchForMs
        searching = !lost && unseen > lostAfterMs
        val result = Result(cx / width, cy / height, score, lost, scale, found, searching, looseX, looseY)
        if (lost) stop()
        return result
    }

    /**
     * The frames have another size from now on: the viewfinder shows a recording's own picture instead of its own, or a
     * session with another format. Both are cut from the middle of the same picture and are as long on their longer side,
     * so the patch is as far from the middle as it was.
     */
    private fun resize(width: Int, height: Int) {
        val k = max(width, height).toFloat() / max(1, max(this.width, this.height))
        cx = (width / 2f + (cx - this.width / 2f) * k).coerceIn(0f, width.toFloat())
        cy = (height / 2f + (cy - this.height / 2f) * k).coerceIn(0f, height.toFloat())
        vx *= k
        vy *= k
        scale *= k
        pending = null
        this.width = width
        this.height = height
    }

    /**
     * Frames stopped coming for a while (the viewfinder paused: Settings, the gallery, the screen off): the clocks
     * start again at [now], so the time without frames doesn't count as the patch being out of sight.
     */
    fun rebase(now: Long) {
        if (template == null) return
        lastGood = now
        lastView = now
        lastSearch = 0L
        searches = 0
        searching = false
        pending = null
        vx = 0f
        vy = 0f
    }

    fun stop() {
        template = null
        anchor = null
        views.clear()
        searching = false
        lastSearch = 0L
        searches = 0
        pending = null
    }

    /** For tests: the stored views. */
    internal val viewCount get() = views.size

    private class Followed(val score: Float, val found: Boolean, val looseX: Boolean = false, val looseY: Boolean = false)
    private class Candidate(val x: Float, val y: Float, val scale: Float, val score: Float, val rank: Float, val looseX: Boolean, val looseY: Boolean)
    private class Match(val x: Float, val y: Float, val score: Float, val looseX: Boolean, val looseY: Boolean)
    /** A place found by a search: centre (frame px), scale, correlation and the template that matched. */
    private class Found(val x: Float, val y: Float, val scale: Float, val score: Float, val view: FloatArray)

    /** The patch looked for where it should be by now, and learned from a good, unambiguous match. */
    private fun follow(grey: ByteArray, width: Int, height: Int, now: Long): Followed {
        val t = template ?: return Followed(0f, false)
        // Where the patch's centre should be now.
        val px = cx + vx
        val py = cy + vy
        val half = size * scale / 2f
        val inside = px - half >= -EDGE && py - half >= -EDGE && px + half <= width + EDGE && py + half <= height + EDGE
        if (!inside) return Followed(0f, false)
        var best: Candidate? = null
        for (k in SCALE_STEPS) {
            val s = (scale * k).coerceIn(MIN_SCALE, maxScale(width, height))
            val m = search(grey, width, height, t, px, py, s)
            val rank = m.score - if (k == 1f) 0f else SCALE_PENALTY
            if (best == null || rank > best.rank) best = Candidate(m.x, m.y, s, m.score, rank, m.looseX, m.looseY)
        }
        val fd = best ?: return Followed(0f, false)
        // Still the tapped subject, not something the template has learned its way onto?
        val patch = FloatArray(size * size)
        sample(grey, width, height, fd.x, fd.y, fd.scale, size, size, patch)
        val known = likeness(patch)
        val score = if (known < ANCHOR_SCORE) min(fd.score, known) else fd.score
        if (score < MIN_SCORE) {
            // Not found where it should be: look around where it was. Expected past the edge, it keeps going out.
            vx = 0f
            vy = 0f
            return Followed(score, false, fd.looseX, fd.looseY)
        }
        vx = (fd.x - cx) * VELOCITY_KEEP
        vy = (fd.y - cy) * VELOCITY_KEEP
        cx = fd.x
        cy = fd.y
        scale = fd.scale
        lastGood = now
        if (score >= UPDATE_SCORE && !fd.looseX && !fd.looseY) {
            val view = zeroMean(patch)
            keep(view, patch, now)
            blend(t, view)
        }
        return Followed(score, true, fd.looseX, fd.looseY)
    }

    /** The patch's best correlation with what is known to be the subject: the tap's view and the later ones. */
    private fun likeness(patch: FloatArray): Float {
        var best = anchor?.let { ncc(patch, it) } ?: 0f
        for (v in views) best = max(best, ncc(patch, v))
        return best
    }

    /**
     * Stores a good match as a view if it looks unlike all stored ones, but still somewhat like the tap's: views never
     * build on each other, which would let them walk onto something else.
     */
    private fun keep(view: FloatArray, patch: FloatArray, now: Long) {
        val a = anchor ?: return
        if (now - lastView < VIEW_EVERY_MS || ncc(patch, a) < ANCHOR_SCORE || likeness(patch) >= VIEW_DISTINCT) return
        views.add(view)
        if (views.size > MAX_VIEWS) views.removeAt(0)
        lastView = now
    }

    /**
     * One frame while the patch is lost: a match found by the last search is taken up if it is still there, else, every
     * [SEARCH_EVERY_MS], the whole frame is searched at one of [SEARCH_SCALES]. Returns the match taken up.
     */
    private fun searchAgain(grey: ByteArray, width: Int, height: Int, now: Long): Found? {
        val p = pending
        if (p != null) {
            pending = null
            var best: Found? = null
            val patch = FloatArray(size * size)
            for (k in SCALE_STEPS) {
                val s = (p.scale * k).coerceIn(MIN_SCALE, maxScale(width, height))
                val m = search(grey, width, height, p.view, p.x, p.y, s)
                sample(grey, width, height, m.x, m.y, s, size, size, patch)
                val score = likeness(patch)
                if (best == null || score > best.score) best = Found(m.x, m.y, s, score, p.view)
            }
            if (best != null && best.score >= RELOCK_SCORE) {
                cx = best.x
                cy = best.y
                scale = best.scale
                vx = 0f
                vy = 0f
                template = best.view.copyOf()
                lastGood = now
                // A later loss starts at the quick pace again.
                searches = 0
                return best
            }
        }
        val every = if (searches < QUICK_SEARCHES) SEARCH_EVERY_MS else SLOW_SEARCH_EVERY_MS
        if (!searchesFrame || now - lastSearch < every) return null
        lastSearch = now
        val k = SEARCH_SCALES[searches % SEARCH_SCALES.size]
        searches++
        val finest = min(SEARCH_MIN_SCALE, max(SEARCH_FLOOR_SCALE, scale * 0.8f))
        pending = searchFrame(grey, width, height, (scale * k).coerceIn(finest, max(finest, maxScale(width, height))))
        return null
    }

    /**
     * The whole frame seen at [s] frame px per template px, correlated with every stored view: the best few places at
     * half resolution, then refined. The best one, if strong enough and alone.
     */
    private fun searchFrame(img: ByteArray, w: Int, h: Int, s: Float): Found? {
        val a = anchor ?: return null
        val nw = (w / s).toInt()
        val nh = (h / s).toInt()
        if (nw < size || nh < size) return null
        // By both sides: another shape of the same area would keep a half copy of the wrong size.
        if (wholeW != nw || wholeH != nh) {
            wholeW = nw
            wholeH = nh
            whole = FloatArray(nw * nh)
            wholeHalf = FloatArray((nw / 2) * (nh / 2))
        }
        sample(img, w, h, w / 2f, h / 2f, s, nw, nh, whole)
        val hw = nw / 2
        halve(whole, nw, nh, wholeHalf)
        val stored = listOf(a) + views
        val m = size / 2
        val cols = hw - m + 1
        val rows = nh / 2 - m + 1
        val scores = FloatArray(cols * rows)
        val th = FloatArray(m * m)
        // Template top left corners in [whole].
        val spots = ArrayList<IntArray>()
        for (t in stored) {
            halve(t, size, size, th)
            val norm = norm(th)
            for (y in 0 until rows) for (x in 0 until cols) scores[y * cols + x] = nccAt(wholeHalf, hw, x, y, th, norm)
            repeat(SPOTS_PER_VIEW) {
                var at = -1
                var top = 0f
                for (i in scores.indices) {
                    if (scores[i] > top) {
                        top = scores[i]
                        at = i
                    }
                }
                if (at < 0) return@repeat
                val x = at % cols
                val y = at / cols
                spots.add(intArrayOf(2 * x, 2 * y))
                for (j in max(0, y - m / 2)..min(rows - 1, y + m / 2)) {
                    for (i in max(0, x - m / 2)..min(cols - 1, x + m / 2)) scores[j * cols + i] = -1f
                }
            }
        }
        val norms = stored.map { norm(it) }
        // Each spot refined at full resolution: x, y, score, view.
        val close = spots.map { spot ->
            var bx = spot[0]
            var by = spot[1]
            var bs = -2f
            var bv = 0
            for (y in max(0, spot[1] - REFINE)..min(nh - size, spot[1] + REFINE)) {
                for (x in max(0, spot[0] - REFINE)..min(nw - size, spot[0] + REFINE)) {
                    for ((v, t) in stored.withIndex()) {
                        val score = nccAt(whole, nw, x, y, t, norms[v])
                        if (score > bs) {
                            bx = x
                            by = y
                            bs = score
                            bv = v
                        }
                    }
                }
            }
            Refined(bx, by, bs, bv)
        }
        val best = close.maxByOrNull { it.score } ?: return null
        if (best.score < RELOCK_SCORE) return null
        val rival = close.any { o ->
            (abs(o.x - best.x) >= m || abs(o.y - best.y) >= m) && o.score >= best.score - RELOCK_MARGIN
        }
        if (rival) return null
        // Buffer px to frame px: [whole] is centred on the frame.
        return Found(
            w / 2f + (best.x + m - nw / 2f) * s,
            h / 2f + (best.y + m - nh / 2f) * s,
            s, best.score, stored[best.view],
        )
    }

    private class Refined(val x: Int, val y: Int, val score: Float, val view: Int)

    /** Largest patch scale: the patch may grow to 60% of the frame's short side. */
    private fun maxScale(width: Int, height: Int) = max(1f, min(width, height) * 0.6f / size)

    /**
     * The best match of template [t] around ([ex], [ey]) (frame px) with the frame seen at [s] frame px per template px:
     * the region within [reach] template px resampled, searched at half resolution (2x2 averages: a fine texture one
     * pixel off doesn't correlate at all), then refined to the pixel and between pixels. Ranked by correlation less
     * [PRIOR] at the edge of the reach; returns the match's centre (frame px), its plain score and whether another peak
     * rivals it.
     */
    private fun search(img: ByteArray, w: Int, h: Int, t: FloatArray, ex: Float, ey: Float, s: Float): Match {
        val rs = size + 2 * reach
        sample(img, w, h, ex, ey, s, rs, rs, region)
        val prior = PRIOR / (reach * reach)
        // Half resolution: the whole reach.
        val hr = rs / 2
        halve(region, rs, rs, regionHalf)
        val th = FloatArray((size / 2) * (size / 2))
        halve(t, size, size, th)
        val thNorm = norm(th)
        var hx = reach / 2
        var hy = reach / 2
        var hRank = -10f
        for (y in 0..reach) {
            for (x in 0..reach) {
                val dx = 2f * x - reach
                val dy = 2f * y - reach
                val raw = nccAt(regionHalf, hr, x, y, th, thNorm)
                peaks[y * (reach + 1) + x] = raw
                val rank = raw - prior * (dx * dx + dy * dy)
                if (rank > hRank) {
                    hRank = rank
                    hx = x
                    hy = y
                }
            }
        }
        // As strong a peak elsewhere: beside, above or below.
        val rival = peaks[hy * (reach + 1) + hx] - AMBIGUOUS_MARGIN
        var looseX = false
        var looseY = false
        for (y in 0..reach) {
            for (x in 0..reach) {
                if (peaks[y * (reach + 1) + x] < rival) continue
                if (abs(x - hx) > PEAK_RADIUS) looseX = true
                if (abs(y - hy) > PEAK_RADIUS) looseY = true
            }
        }
        // Full resolution: a pixel or two around it.
        val tNorm = norm(t)
        var bestX = 2 * hx
        var bestY = 2 * hy
        var bestScore = -2f
        var bestRank = -10f
        for (y in max(0, 2 * hy - REFINE)..min(2 * reach, 2 * hy + REFINE)) {
            for (x in max(0, 2 * hx - REFINE)..min(2 * reach, 2 * hx + REFINE)) {
                val score = nccAt(region, rs, x, y, t, tNorm)
                val dx = (x - reach).toFloat()
                val dy = (y - reach).toFloat()
                val rank = score - prior * (dx * dx + dy * dy)
                if (rank > bestRank) {
                    bestRank = rank
                    bestScore = score
                    bestX = x
                    bestY = y
                }
            }
        }
        // Between pixels: a parabola through the best score and its neighbours, along each axis. Without it the place
        // steps by whole template pixels and the ring around the subject shakes.
        var subX = 0f
        var subY = 0f
        if (bestX > 0 && bestX < 2 * reach) {
            subX = peak(nccAt(region, rs, bestX - 1, bestY, t, tNorm), bestScore, nccAt(region, rs, bestX + 1, bestY, t, tNorm))
        }
        if (bestY > 0 && bestY < 2 * reach) {
            subY = peak(nccAt(region, rs, bestX, bestY - 1, t, tNorm), bestScore, nccAt(region, rs, bestX, bestY + 1, t, tNorm))
        }
        return Match(ex + (bestX - reach + subX) * s, ey + (bestY - reach + subY) * s, bestScore, looseX, looseY)
    }

    companion object {
        /** About 7% of a 320 px frame: larger than the AF box, so the patch holds some texture around it. */
        const val TEMPLATE_SIZE = 24
        /** A fast pan moves the subject ~30 px a frame at 15 fps on a 320 px frame; the last move is added on top. */
        const val SEARCH_REACH = 24
        /** Correlation the patch must reach to count as found; above [UPDATE_SCORE] the template learns from it. */
        const val MIN_SCORE = 0.6f
        const val UPDATE_SCORE = 0.85f
        /** Share of the new look a good match blends into the template. */
        const val LEARN = 0.15f
        /** Share of the last move expected again in the next frame. */
        const val VELOCITY_KEEP = 0.5f
        /** How long the patch may stay unfound (a hand passing in front) before the whole frame is searched. */
        const val LOST_AFTER_MS = 400L
        /**
         * How long the whole frame is then searched before the patch counts as lost, ms: a hand held in front of a person
         * for several seconds.
         */
        const val SEARCH_FOR_MS = 9600L
        /**
         * Time between whole-frame searches, ms: each costs tens of times a tracked frame. The first [QUICK_SEARCHES]
         * come at this pace (a brief hand in front is over soon), the rest every [SLOW_SEARCH_EVERY_MS]: a phone
         * searching for seconds at the quick pace only warms up.
         */
        const val SEARCH_EVERY_MS = 200L
        const val SLOW_SEARCH_EVERY_MS = 800L
        /** Whole-frame searches at the quick pace: each of [SEARCH_SCALES] twice. */
        private const val QUICK_SEARCHES = 6
        /**
         * Correlation with a stored view that takes the patch up again. Well above [MIN_SCORE]: a thing sharing three
         * fifths of the subject's texture already reaches about 0.83.
         */
        const val RELOCK_SCORE = 0.88f
        /** A whole-frame match is refused when another place comes this close to it. */
        private const val RELOCK_MARGIN = 0.08f
        /** Sizes searched after a loss, against the last one, one per search: the subject may come back nearer or farther. */
        private val SEARCH_SCALES = floatArrayOf(1f, 1f / 1.25f, 1.25f)
        /** The finest the whole frame is resampled for a search (frame px per template px): bounds its cost. */
        private const val SEARCH_MIN_SCALE = 0.75f
        /**
         * A patch that shrank (the subject went away) is searched for finer than that, or it is never matched again, but
         * no finer than this: a search costs as the square of it.
         */
        private const val SEARCH_FLOOR_SCALE = 0.5f
        /** Coarse places per stored view that are looked at closely. */
        private const val SPOTS_PER_VIEW = 3
        /**
         * A second peak of the half-resolution search this close to the best makes a match ambiguous (nothing is
         * learned), counted beyond [PEAK_RADIUS] half-resolution px of the best.
         */
        private const val AMBIGUOUS_MARGIN = 0.1f
        private const val PEAK_RADIUS = 5
        /** Views kept beside the first one; a new one must correlate below [VIEW_DISTINCT] with all and come [VIEW_EVERY_MS] later. */
        private const val MAX_VIEWS = 3
        private const val VIEW_DISTINCT = 0.85f
        private const val VIEW_EVERY_MS = 500L
        /**
         * Lowest correlation with the patch as first tapped: below it the learned template has wandered onto something
         * else (the subject left, the next thing in the frame looked alike after a few blended frames).
         */
        const val ANCHOR_SCORE = 0.45f
        /** Score taken off a match at the edge of the search reach (less nearer the expected spot): repeated patterns. */
        const val PRIOR = 0.2f
        /** Sizes tried each frame against the last one: walking up to a subject grows it a few % a frame. */
        private val SCALE_STEPS = floatArrayOf(1f, 1f / 1.08f, 1.08f)
        /** Score a size change must win by, so noise doesn't make the size wander. */
        private const val SCALE_PENALTY = 0.02f
        private const val MIN_SCALE = 0.4f
        /** How far (px) the expected patch may reach past the frame's edge before it counts as leaving it. */
        private const val EDGE = 2f
        private const val REFINE = 2
        /** Grey levels (0..255) of spread a patch needs to be followed at all. */
        const val MIN_STD = 4f

        /** Where the top of a parabola through (-1, [l]), (0, [c]), (1, [r]) is, within half a step; 0 when [c] is no peak. */
        internal fun peak(l: Float, c: Float, r: Float): Float {
            val curve = l - 2 * c + r
            if (curve >= -1e-6f) return 0f
            return (0.5f * (l - r) / curve).coerceIn(-0.5f, 0.5f)
        }

        /**
         * [nw] x [nh] samples of the frame, [s] frame px apart, centred on ([cx], [cy]): bilinear, positions outside the
         * frame clamped to its edge.
         */
        private fun sample(img: ByteArray, w: Int, h: Int, cx: Float, cy: Float, s: Float, nw: Int, nh: Int, out: FloatArray) {
            val x0 = cx - (nw / 2f - 0.5f) * s - 0.5f
            val y0 = cy - (nh / 2f - 0.5f) * s - 0.5f
            for (j in 0 until nh) {
                val fy = (y0 + j * s).coerceIn(0f, h - 1f)
                val iy = min(floor(fy).toInt(), h - 2)
                val ty = fy - iy
                for (i in 0 until nw) {
                    val fx = (x0 + i * s).coerceIn(0f, w - 1f)
                    val ix = min(floor(fx).toInt(), w - 2)
                    val tx = fx - ix
                    val p = iy * w + ix
                    val top = (img[p].toInt() and 0xFF) * (1 - tx) + (img[p + 1].toInt() and 0xFF) * tx
                    val bottom = (img[p + w].toInt() and 0xFF) * (1 - tx) + (img[p + w + 1].toInt() and 0xFF) * tx
                    out[j * nw + i] = top * (1 - ty) + bottom * ty
                }
            }
        }

        /** Correlation of zero-mean template [t] (norm [tNorm]) with the patch of [img] (row length [n]) at ([x], [y]). */
        private fun nccAt(img: FloatArray, n: Int, x: Int, y: Int, t: FloatArray, tNorm: Float): Float {
            val s = sqrt(t.size.toDouble()).toInt()
            var sum = 0f
            var sum2 = 0f
            var cross = 0f
            var k = 0
            for (j in 0 until s) {
                var i = (y + j) * n + x
                for (c in 0 until s) {
                    val v = img[i]
                    sum += v
                    sum2 += v * v
                    cross += v * t[k]
                    i++
                    k++
                }
            }
            // The template has zero mean, so the patch's mean drops out of the cross term.
            val variance = sum2 - sum * sum / t.size
            return if (variance <= 1e-3f || tNorm <= 0f) 0f else cross / (sqrt(variance) * tNorm)
        }

        private fun norm(t: FloatArray): Float = sqrt(t.sumOf { (it * it).toDouble() }).toFloat()

        private fun ncc(patch: FloatArray, t: FloatArray): Float =
            nccAt(patch, sqrt(patch.size.toDouble()).toInt(), 0, 0, t, norm(t))

        /** 2x2 averages of the [w] x [h] [img] into [out] ([w] / 2 x [h] / 2). */
        private fun halve(img: FloatArray, w: Int, h: Int, out: FloatArray) {
            val m = w / 2
            for (y in 0 until h / 2) {
                val r0 = 2 * y * w
                val r1 = r0 + w
                for (x in 0 until m) {
                    out[y * m + x] = (img[r0 + 2 * x] + img[r0 + 2 * x + 1] + img[r1 + 2 * x] + img[r1 + 2 * x + 1]) * 0.25f
                }
            }
        }

        private fun zeroMean(p: FloatArray): FloatArray {
            val mean = p.average().toFloat()
            return FloatArray(p.size) { p[it] - mean }
        }

        private fun std(p: FloatArray): Float {
            val mean = p.average()
            return sqrt(p.sumOf { (it - mean) * (it - mean) } / p.size).toFloat()
        }

        private fun blend(into: FloatArray, from: FloatArray) {
            for (i in into.indices) into[i] = into[i] * (1f - LEARN) + from[i] * LEARN
        }
    }
}
