import Foundation

/**
 * Follows the patch under the camera's focus point from one greyscale frame to the next (one byte per pixel, row 0 =
 * top, upright as the viewfinder shows it; about 320 px on the long side). Zero-mean normalised cross-correlation of a
 * template, searched near where the patch should be, at its last size and a little smaller and larger, so a subject
 * the camera walks up to (or away from) keeps being found as it grows. The region around the predicted spot is
 * resampled to the template's scale, searched at half resolution, then refined.
 *
 * The template slowly takes on the patch's new look while the match is good, so a turning subject keeps being found,
 * but a match must still resemble the patch as first tapped (anchorScore), or the learning would let it drift onto
 * whatever replaced the subject. Among similar matches (a striped door, tiles) the one nearest where the patch was
 * expected wins (prior). A patch expected past the frame's edge counts as not found: what is left inside matches
 * poorly anyway, and a search kept inside the frame would settle on the next thing there.
 *
 * Positions are fractions of the frame (x right, y down). update holds the last position while the match is poor
 * (a brief occlusion). Once it has been poor for lostAfter it searches the whole frame a few times a second (then
 * about once a second) for searchFor longer, against the patch as first tapped and a few later views of it that look unlike each other, and
 * takes the patch up again only for a match that is strong, has no rival elsewhere and still holds in the next
 * frame (following the wrong thing is worse than giving up). Then, or when the frame's size changed, it is lost.
 *
 * A match with a second peak nearly as strong (a repeating pattern, a straight edge) is still followed, but nothing
 * is learned from it.
 *
 * Not thread-safe: one caller at a time. Port of PatternTracker.kt; the search after a loss, the stored views and
 * the ambiguity test are iOS only so far.
 */
public final class PatternTracker {
    /**
     * One frame's answer: where the patch is, how well it matched (-1...1), its size against the tap's (scale),
     * whether it was found in this frame (else its last position is held), whether it is lost for good, whether the
     * whole frame is being searched for it, and whether something else nearby matched about as well.
     */
    public struct Result: Equatable {
        public let x: Float
        public let y: Float
        public let score: Float
        public let lost: Bool
        public let scale: Float
        public let found: Bool
        public var searching = false
        public var ambiguous = false
    }

    /** About 7% of a 320 px frame: larger than the AF box, so the patch holds some texture around it. */
    public static let templateSize = 24
    /** A fast pan moves the subject ~30 px a frame at 15 fps on a 320 px frame; the last move is added on top. */
    public static let searchReach = 24
    /** Correlation the patch must reach to count as found; above updateScore the template learns from it. */
    public static let minScore: Float = 0.6
    public static let updateScore: Float = 0.85
    /** Share of the new look a good match blends into the template. */
    static let learn: Float = 0.15
    /** Share of the last move expected again in the next frame. */
    static let velocityKeep: Float = 0.5
    /** How long the patch may stay unfound (a hand passing in front) before the whole frame is searched, ms. */
    public static let lostAfterMs: Int64 = 400
    /**
     * How long the whole frame is then searched before the patch counts as lost, ms: a hand held in front of a person
     * for several seconds (2.5 s gave up while it was still there).
     */
    public static let searchForMs: Int64 = 9600
    /**
     * Time between whole-frame searches, ms: each costs tens of times a tracked frame. The first `quickSearches` come
     * at this pace (a brief hand in front is over soon), the rest every `slowSearchEveryMs`: a phone searching for
     * seconds at the quick pace only warms up.
     */
    static let searchEveryMs: Int64 = 200
    static let slowSearchEveryMs: Int64 = 800
    /** Whole-frame searches at the quick pace: each of searchScales twice. */
    static let quickSearches = 6
    /**
     * Correlation with a stored view that takes the patch up again. Well above minScore: a thing sharing three fifths
     * of the subject's texture already reaches about 0.83.
     */
    public static let relockScore: Float = 0.88
    /** A whole-frame match is refused when another place comes this close to it. */
    private static let relockMargin: Float = 0.08
    /** Sizes searched after a loss, against the last one, one per search: the subject may come back nearer or farther. */
    private static let searchScales: [Float] = [1, 1 / 1.25, 1.25]
    /** The finest the whole frame is resampled for a search (frame px per template px): bounds its cost. */
    private static let searchMinScale: Float = 0.75
    /**
     * A patch that shrank (the subject went away) is searched for finer than that, or it is never matched again, but
     * no finer than this: a search costs as the square of it.
     */
    private static let searchFloorScale: Float = 0.5
    /** Coarse places per stored view that are looked at closely. */
    private static let spotsPerView = 3
    /**
     * A second peak of the half-resolution search this close to the best makes a match ambiguous (nothing is learned),
     * counted beyond peakRadius half-resolution px of the best.
     */
    private static let ambiguousMargin: Float = 0.1
    private static let peakRadius = 5
    /** Views kept beside the first one; a new one must correlate below viewDistinct with all and come viewEveryMs later. */
    private static let maxViews = 3
    private static let viewDistinct: Float = 0.85
    private static let viewEveryMs: Int64 = 500
    /**
     * Lowest correlation with the patch as first tapped: below it the learned template has wandered onto something
     * else (the subject left, the next thing in the frame looked alike after a few blended frames).
     */
    public static let anchorScore: Float = 0.45
    /** Score taken off a match at the edge of the search reach (less nearer the expected spot): repeated patterns. */
    static let prior: Float = 0.2
    /** Sizes tried each frame against the last one: walking up to a subject grows it a few % a frame. */
    private static let scaleSteps: [Float] = [1, 1 / 1.08, 1.08]
    /** Score a size change must win by, so noise doesn't make the size wander. */
    private static let scalePenalty: Float = 0.02
    private static let minScale: Float = 0.4
    /** How far (px) the expected patch may reach past the frame's edge before it counts as leaving it. */
    private static let edge: Float = 2
    private static let refine = 2
    /** Grey levels (0...255) of spread a patch needs to be followed at all. */
    static let minStd: Float = 4

    private let size: Int
    private let reach: Int
    private let lostAfter: Int64
    private let searchFor: Int64
    private var width = 0
    private var height = 0
    /** Zero-mean template, and the same as first tapped. */
    private var template: [Float]?
    private var anchor: [Float]?
    /** Later views of the patch, unlike the anchor and each other; oldest first. */
    private var views: [[Float]] = []
    private var lastView: Int64 = 0
    /** After a loss: whether the whole frame is searched, when it last was, how often, and a match to be confirmed. */
    private var searching = false
    private var lastSearch: Int64 = 0
    private var searches = 0
    private var pending: Match?
    /** Patch centre (frame px), its last move, and its side in frame px per template px. */
    private var cx: Float = 0
    private var cy: Float = 0
    private var vx: Float = 0
    private var vy: Float = 0
    public private(set) var scale: Float = 1
    private var lastGood: Int64 = 0
    /** The search region (template px, size + 2 reach square) and its half-resolution copy, reused between frames. */
    private var region: [Float]
    private var regionHalf: [Float]
    /** The whole frame at a search's scale and its half-resolution copy, kept while the size stays the same. */
    private var whole: [Float] = []
    private var wholeHalf: [Float] = []
    private var wholeSize = (0, 0)
    /** The half-resolution correlations of the last local search. */
    private var peaks: [Float]

    /** A place found by a search: centre (frame px), scale, correlation and the template that matched. */
    private struct Match {
        let x: Float
        let y: Float
        let scale: Float
        let score: Float
        let view: [Float]
    }

    public init(size: Int = PatternTracker.templateSize, reach: Int = PatternTracker.searchReach,
                lostAfterMs: Int64 = PatternTracker.lostAfterMs, searchForMs: Int64 = PatternTracker.searchForMs) {
        self.size = size
        self.reach = reach
        self.lostAfter = lostAfterMs
        self.searchFor = searchForMs
        peaks = [Float](repeating: 0, count: (reach + 1) * (reach + 1))
        region = [Float](repeating: 0, count: (size + 2 * reach) * (size + 2 * reach))
        regionHalf = [Float](repeating: 0, count: (size / 2 + reach) * (size / 2 + reach))
    }

    public var active: Bool { template != nil }

    /**
     * False while something else says the subject is out of sight (a detector lost it behind a hand): a match is still
     * followed, but neither the template nor the stored views learn from it, so they never take on the occluder.
     */
    public var learns = true

    /**
     * False while the whole frame needn't (a detector already sees the subject) or mustn't (the phone is hot) be searched
     * after a loss: the patch is only held, and a search already found is still confirmed.
     */
    public var searchesFrame = true

    /**
     * Refuses a match by what the picture doesn't say (its distance): at (x, y) (fractions of the frame), `relock` when
     * the patch would be taken up again after a loss. A refused match counts as not found: nothing moves or is learned.
     */
    public var refuses: ((Float, Float, Bool) -> Bool)?

    /** For tests: the stored views, and whether the template is still the tap's. */
    var viewCount: Int { views.count }
    var templateIsAnchor: Bool { template != nil && template == anchor }

    /**
     * Starts following the patch around (x, y) of this frame at `now` (ms, any monotonic clock). Returns false, and
     * follows nothing, when the patch has too little detail to be found again (a plain wall, the sky). `scale`: frame
     * px per template px, above 1 to take a patch sized to a larger object (iOS only).
     */
    @discardableResult
    public func start(width: Int, height: Int, grey: [UInt8], x: Float, y: Float, now: Int64, scale: Float = 1) -> Bool {
        stop()
        guard width >= size * 2, height >= size * 2, grey.count >= width * height else { return false }
        let patchScale = min(max(scale, Self.minScale), maxScale(width, height))
        let s = Float(size) * patchScale
        let px = min(max(x * Float(width), s / 2), Float(width) - s / 2)
        let py = min(max(y * Float(height), s / 2), Float(height) - s / 2)
        var f = [Float](repeating: 0, count: size * size)
        Self.sample(grey, width, height, px, py, patchScale, size, &f)
        guard Self.std(f) >= Self.minStd else { return false }
        self.width = width
        self.height = height
        template = Self.zeroMean(f)
        anchor = template
        cx = px
        cy = py
        vx = 0
        vy = 0
        self.scale = patchScale
        lastGood = now
        lastView = now
        return true
    }

    /**
     * Where on an object a patch can be followed when its middle is plain (a black screen): the `candidates` (shares of
     * the frame, its outline) whose patch at `scale` has detail, those with detail in two directions first (a corner: a
     * patch on a straight edge slides along it), no two on the same patch. Each is the centre `start` takes (kept inside
     * the frame). Empty: nothing there to follow.
     */
    public static func texturedSpots(width: Int, height: Int, grey: [UInt8], candidates: [CGPoint], scale: Float,
                                     limit: Int = 4) -> [CGPoint] {
        let n = templateSize
        guard width >= n * 2, height >= n * 2, grey.count >= width * height else { return [] }
        let patchScale = min(max(scale, minScale), maxScale(width, height, n))
        let side = Float(n) * patchScale
        var f = [Float](repeating: 0, count: n * n)
        var found: [(x: Float, y: Float, corner: Float)] = []
        for c in candidates {
            let x = min(max(Float(c.x) * Float(width), side / 2), Float(width) - side / 2)
            let y = min(max(Float(c.y) * Float(height), side / 2), Float(height) - side / 2)
            sample(grey, width, height, x, y, patchScale, n, &f)
            if std(f) >= minStd { found.append((x, y, cornerness(f, n))) }
        }
        var spots: [(x: Float, y: Float)] = []
        for c in found.sorted(by: { $0.corner > $1.corner }) where spots.count < limit {
            if spots.allSatisfy({ abs($0.x - c.x) >= side / 2 || abs($0.y - c.y) >= side / 2 }) {
                spots.append((c.x, c.y))
            }
        }
        return spots.map { CGPoint(x: Double($0.x) / Double(width), y: Double($0.y) / Double(height)) }
    }

    /** The smaller eigenvalue of an n x n patch's gradient structure tensor: high only with edges two ways. */
    private static func cornerness(_ f: [Float], _ n: Int) -> Float {
        var xx: Float = 0
        var yy: Float = 0
        var xy: Float = 0
        for y in 1..<(n - 1) {
            for x in 1..<(n - 1) {
                let gx = f[y * n + x + 1] - f[y * n + x - 1]
                let gy = f[(y + 1) * n + x] - f[(y - 1) * n + x]
                xx += gx * gx
                yy += gy * gy
                xy += gx * gy
            }
        }
        return (xx + yy) / 2 - ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
    }

    /** Finds the patch in the next frame; nil when nothing is being followed. */
    public func update(width: Int, height: Int, grey: [UInt8], now: Int64) -> Result? {
        guard template != nil else { return nil }
        guard width == self.width, height == self.height, grey.count >= width * height else {
            stop()
            return Result(x: cx / Float(max(1, self.width)), y: cy / Float(max(1, self.height)), score: 0, lost: true,
                          scale: scale, found: false)
        }
        var score: Float = 0
        var found = false
        var ambiguous = false
        if searching {
            if let m = searchAgain(grey, width, height, now) {
                score = m.score
                found = true
            }
        } else {
            (score, found, ambiguous) = follow(grey, width, height, now)
        }
        let unseen = now - lastGood
        let lost = unseen > lostAfter + searchFor
        searching = !lost && unseen > lostAfter
        let result = Result(x: cx / Float(width), y: cy / Float(height), score: score, lost: lost, scale: scale,
                            found: found, searching: searching, ambiguous: ambiguous)
        if lost { stop() }
        return result
    }

    /**
     * The frames from now on show the middle of the picture `factor` times as large as before (digital zoom moved what
     * is copied): the patch's place and size go with it, its template and views stay.
     */
    public func reframe(_ factor: Float) {
        guard template != nil, factor > 0, factor != 1 else { return }
        cx = Float(width) / 2 + (cx - Float(width) / 2) * factor
        cy = Float(height) / 2 + (cy - Float(height) / 2) * factor
        vx *= factor
        vy *= factor
        scale = min(max(scale * factor, Self.minScale), maxScale(width, height))
        pending = nil
    }

    /**
     * Frames stopped coming for a while (the viewfinder paused: Settings, the gallery, sleep): the clocks start again at
     * `now`, so the time without frames doesn't count as the patch being out of sight.
     */
    public func rebase(now: Int64) {
        guard template != nil else { return }
        lastGood = now
        lastView = now
        lastSearch = 0
        searches = 0
        searching = false
        pending = nil
        vx = 0
        vy = 0
    }

    public func stop() {
        template = nil
        anchor = nil
        views = []
        searching = false
        lastSearch = 0
        searches = 0
        pending = nil
    }

    /** The patch looked for where it should be by now, and learned from a good, unambiguous match. */
    private func follow(_ grey: [UInt8], _ width: Int, _ height: Int, _ now: Int64)
        -> (score: Float, found: Bool, ambiguous: Bool) {
        guard var t = template else { return (0, false, false) }
        // Where the patch's centre should be now.
        let px = cx + vx
        let py = cy + vy
        let half = Float(size) * scale / 2
        let inside = px - half >= -Self.edge && py - half >= -Self.edge && px + half <= Float(width) + Self.edge
            && py + half <= Float(height) + Self.edge
        guard inside else { return (0, false, false) }
        var best: (x: Float, y: Float, scale: Float, score: Float, rank: Float, ambiguous: Bool)?
        for k in Self.scaleSteps {
            let s = min(max(scale * k, Self.minScale), maxScale(width, height))
            let m = search(grey, width, height, t, px, py, s)
            let rank = m.score - (k == 1 ? 0 : Self.scalePenalty)
            if best == nil || rank > best!.rank { best = (m.x, m.y, s, m.score, rank, m.ambiguous) }
        }
        guard let fd = best else { return (0, false, false) }
        // Still the tapped subject, not something the template has learned its way onto?
        var patch = [Float](repeating: 0, count: size * size)
        Self.sample(grey, width, height, fd.x, fd.y, fd.scale, size, &patch)
        let known = likeness(patch)
        let score = known < Self.anchorScore ? min(fd.score, known) : fd.score
        let refused = score >= Self.minScore && refuses?(fd.x / Float(width), fd.y / Float(height), false) == true
        guard score >= Self.minScore, !refused else {
            // Not found where it should be: look around where it was. Expected past the edge, it keeps going out.
            vx = 0
            vy = 0
            return (score, false, fd.ambiguous)
        }
        vx = (fd.x - cx) * Self.velocityKeep
        vy = (fd.y - cy) * Self.velocityKeep
        cx = fd.x
        cy = fd.y
        scale = fd.scale
        lastGood = now
        if learns && score >= Self.updateScore && !fd.ambiguous {
            let view = Self.zeroMean(patch)
            keep(view, patch, now)
            Self.blend(&t, view)
            template = t
        }
        return (score, true, fd.ambiguous)
    }

    /**
     * How much the frame at (x, y) (fractions) looks like the subject: the best correlation of the patch there, at the
     * subject's last size, with the tap's view and the later ones. Nil when nothing is followed or the frame's size
     * changed.
     */
    public func likeness(width: Int, height: Int, grey: [UInt8], x: Float, y: Float) -> Float? {
        guard anchor != nil, width == self.width, height == self.height, grey.count >= width * height else { return nil }
        var patch = [Float](repeating: 0, count: size * size)
        Self.sample(grey, width, height, x * Float(width), y * Float(height), scale, size, &patch)
        return likeness(patch)
    }

    /** The patch's best correlation with what is known to be the subject: the tap's view and the later ones. */
    private func likeness(_ patch: [Float]) -> Float {
        var best = anchor.map { Self.ncc(patch, $0) } ?? 0
        for v in views { best = max(best, Self.ncc(patch, v)) }
        return best
    }

    /**
     * Stores a good match as a view if it looks unlike all stored ones, but still somewhat like the tap's: views
     * never build on each other, which would let them walk onto something else.
     */
    private func keep(_ view: [Float], _ patch: [Float], _ now: Int64) {
        guard now - lastView >= Self.viewEveryMs, let a = anchor, Self.ncc(patch, a) >= Self.anchorScore,
              likeness(patch) < Self.viewDistinct else { return }
        views.append(view)
        if views.count > Self.maxViews { views.removeFirst() }
        lastView = now
    }

    /**
     * One frame while the patch is lost: a match found by the last search is taken up if it is still there, else,
     * every searchEveryMs, the whole frame is searched at one of searchScales. Returns the match taken up.
     */
    private func searchAgain(_ grey: [UInt8], _ width: Int, _ height: Int, _ now: Int64) -> Match? {
        if let p = pending {
            pending = nil
            var best: Match?
            var patch = [Float](repeating: 0, count: size * size)
            for k in Self.scaleSteps {
                let s = min(max(p.scale * k, Self.minScale), maxScale(width, height))
                let m = search(grey, width, height, p.view, p.x, p.y, s)
                Self.sample(grey, width, height, m.x, m.y, s, size, &patch)
                let score = likeness(patch)
                if best == nil || score > best!.score { best = Match(x: m.x, y: m.y, scale: s, score: score, view: p.view) }
            }
            if let b = best, b.score >= Self.relockScore,
               refuses?(b.x / Float(width), b.y / Float(height), true) != true {
                cx = b.x
                cy = b.y
                scale = b.scale
                vx = 0
                vy = 0
                template = b.view
                lastGood = now
                // A later loss starts at the quick pace again.
                searches = 0
                return b
            }
        }
        let every = searches < Self.quickSearches ? Self.searchEveryMs : Self.slowSearchEveryMs
        guard searchesFrame, now - lastSearch >= every else { return nil }
        lastSearch = now
        let k = Self.searchScales[searches % Self.searchScales.count]
        searches += 1
        let finest = min(Self.searchMinScale, max(Self.searchFloorScale, scale * 0.8))
        pending = searchFrame(grey, width, height, min(max(scale * k, finest), maxScale(width, height)))
        return nil
    }

    /**
     * The whole frame seen at s frame px per template px, correlated with every stored view: the best few places at
     * half resolution, then refined. The best one, if strong enough and alone.
     */
    private func searchFrame(_ img: [UInt8], _ w: Int, _ h: Int, _ s: Float) -> Match? {
        guard let a = anchor else { return nil }
        let nw = Int(Float(w) / s)
        let nh = Int(Float(h) / s)
        guard nw >= size, nh >= size else { return nil }
        // By both sides: another shape of the same area would keep a half copy of the wrong size.
        if wholeSize != (nw, nh) {
            wholeSize = (nw, nh)
            whole = [Float](repeating: 0, count: nw * nh)
            wholeHalf = [Float](repeating: 0, count: (nw / 2) * (nh / 2))
        }
        Self.sample(img, w, h, Float(w) / 2, Float(h) / 2, s, nw, nh, &whole)
        let hw = nw / 2
        Self.halve(whole, nw, nh, &wholeHalf)
        let stored = [a] + views
        let m = size / 2
        let cols = hw - m + 1
        let rows = nh / 2 - m + 1
        var scores = [Float](repeating: 0, count: cols * rows)
        var th = [Float](repeating: 0, count: m * m)
        // Template top left corners in `whole`.
        var spots: [(x: Int, y: Int)] = []
        for t in stored {
            Self.halve(t, size, size, &th)
            let norm = sqrt(th.reduce(Float(0)) { $0 + $1 * $1 })
            for y in 0..<rows {
                for x in 0..<cols { scores[y * cols + x] = Self.nccAt(wholeHalf, hw, x, y, th, norm) }
            }
            for _ in 0..<Self.spotsPerView {
                var at = -1
                var top: Float = 0
                for i in scores.indices where scores[i] > top {
                    top = scores[i]
                    at = i
                }
                if at < 0 { break }
                let x = at % cols, y = at / cols
                spots.append((2 * x, 2 * y))
                for j in max(0, y - m / 2)...min(rows - 1, y + m / 2) {
                    for i in max(0, x - m / 2)...min(cols - 1, x + m / 2) { scores[j * cols + i] = -1 }
                }
            }
        }
        let norms = stored.map { t in sqrt(t.reduce(Float(0)) { $0 + $1 * $1 }) }
        let close = spots.map { spot -> (x: Int, y: Int, score: Float, view: Int) in
            var best = (x: spot.x, y: spot.y, score: Float(-2), view: 0)
            for y in max(0, spot.y - Self.refine)...min(nh - size, spot.y + Self.refine) {
                for x in max(0, spot.x - Self.refine)...min(nw - size, spot.x + Self.refine) {
                    for (v, t) in stored.enumerated() {
                        let score = Self.nccAt(whole, nw, x, y, t, norms[v])
                        if score > best.score { best = (x, y, score, v) }
                    }
                }
            }
            return best
        }
        guard let best = close.max(by: { $0.score < $1.score }), best.score >= Self.relockScore else { return nil }
        let rival = close.contains { o in
            (abs(o.x - best.x) >= m || abs(o.y - best.y) >= m) && o.score >= best.score - Self.relockMargin
        }
        if rival { return nil }
        // Buffer px to frame px: `whole` is centred on the frame.
        return Match(x: Float(w) / 2 + (Float(best.x + m) - Float(nw) / 2) * s,
                     y: Float(h) / 2 + (Float(best.y + m) - Float(nh) / 2) * s,
                     scale: s, score: best.score, view: stored[best.view])
    }

    /** Largest patch scale: the patch may grow to 60% of the frame's short side. */
    private func maxScale(_ width: Int, _ height: Int) -> Float { Self.maxScale(width, height, size) }

    private static func maxScale(_ width: Int, _ height: Int, _ size: Int) -> Float {
        max(1, Float(min(width, height)) * 0.6 / Float(size))
    }

    /**
     * The best match of template t around (ex, ey) (frame px) with the frame seen at s frame px per template px: the
     * region within `reach` template px resampled, searched at half resolution (2x2 averages: a fine texture one pixel
     * off doesn't correlate at all), then refined to the pixel. Ranked by correlation less `prior` at the edge of the
     * reach; returns the match's centre (frame px), its plain score and whether another peak rivals it.
     */
    private func search(_ img: [UInt8], _ w: Int, _ h: Int, _ t: [Float], _ ex: Float, _ ey: Float,
                        _ s: Float) -> (x: Float, y: Float, score: Float, ambiguous: Bool) {
        let rs = size + 2 * reach
        Self.sample(img, w, h, ex, ey, s, rs, &region)
        let prior = Self.prior / Float(reach * reach)
        // Half resolution: the whole reach.
        let hr = rs / 2
        Self.halve(region, rs, rs, &regionHalf)
        var th = [Float](repeating: 0, count: (size / 2) * (size / 2))
        Self.halve(t, size, size, &th)
        let thNorm = sqrt(th.reduce(Float(0)) { $0 + $1 * $1 })
        var hx = reach / 2
        var hy = reach / 2
        var hRank: Float = -10
        for y in 0...reach {
            for x in 0...reach {
                let dx = 2 * Float(x) - Float(reach)
                let dy = 2 * Float(y) - Float(reach)
                let raw = Self.nccAt(regionHalf, hr, x, y, th, thNorm)
                peaks[y * (reach + 1) + x] = raw
                let rank = raw - prior * (dx * dx + dy * dy)
                if rank > hRank {
                    hRank = rank
                    hx = x
                    hy = y
                }
            }
        }
        // The strongest peak elsewhere.
        var second: Float = -2
        for y in 0...reach {
            for x in 0...reach where abs(x - hx) > Self.peakRadius || abs(y - hy) > Self.peakRadius {
                second = max(second, peaks[y * (reach + 1) + x])
            }
        }
        let ambiguous = second >= peaks[hy * (reach + 1) + hx] - Self.ambiguousMargin
        // Full resolution: a pixel or two around it.
        let tNorm = sqrt(t.reduce(Float(0)) { $0 + $1 * $1 })
        var bestX = 2 * hx
        var bestY = 2 * hy
        var bestScore: Float = -2
        var bestRank: Float = -10
        for y in max(0, 2 * hy - Self.refine)...min(2 * reach, 2 * hy + Self.refine) {
            for x in max(0, 2 * hx - Self.refine)...min(2 * reach, 2 * hx + Self.refine) {
                let score = Self.nccAt(region, rs, x, y, t, tNorm)
                let dx = Float(x - reach)
                let dy = Float(y - reach)
                let rank = score - prior * (dx * dx + dy * dy)
                if rank > bestRank {
                    bestRank = rank
                    bestScore = score
                    bestX = x
                    bestY = y
                }
            }
        }
        // Between pixels: a parabola through the best score and its neighbours, along each axis. Without it the place
        // steps by whole template pixels and the frame around the subject shakes.
        var subX: Float = 0
        var subY: Float = 0
        if bestX > 0 && bestX < 2 * reach {
            subX = Self.peak(Self.nccAt(region, rs, bestX - 1, bestY, t, tNorm), bestScore,
                             Self.nccAt(region, rs, bestX + 1, bestY, t, tNorm))
        }
        if bestY > 0 && bestY < 2 * reach {
            subY = Self.peak(Self.nccAt(region, rs, bestX, bestY - 1, t, tNorm), bestScore,
                             Self.nccAt(region, rs, bestX, bestY + 1, t, tNorm))
        }
        return (ex + (Float(bestX - reach) + subX) * s, ey + (Float(bestY - reach) + subY) * s, bestScore, ambiguous)
    }

    /** Where the top of a parabola through (-1, l), (0, c), (1, r) is, within half a step; 0 when c is no peak. */
    static func peak(_ l: Float, _ c: Float, _ r: Float) -> Float {
        let curve = l - 2 * c + r
        guard curve < -1e-6 else { return 0 }
        return min(max(0.5 * (l - r) / curve, -0.5), 0.5)
    }

    private static func sample(_ img: [UInt8], _ w: Int, _ h: Int, _ cx: Float, _ cy: Float, _ s: Float, _ n: Int,
                               _ out: inout [Float]) {
        sample(img, w, h, cx, cy, s, n, n, &out)
    }

    /**
     * nw x nh samples of the frame, s frame px apart, centred on (cx, cy): bilinear, positions outside the frame clamped
     * to its edge.
     */
    private static func sample(_ img: [UInt8], _ w: Int, _ h: Int, _ cx: Float, _ cy: Float, _ s: Float, _ nw: Int,
                               _ nh: Int, _ out: inout [Float]) {
        let x0 = cx - (Float(nw) / 2 - 0.5) * s - 0.5
        let y0 = cy - (Float(nh) / 2 - 0.5) * s - 0.5
        img.withUnsafeBufferPointer { px in
            for j in 0..<nh {
                let fy = min(max(y0 + Float(j) * s, 0), Float(h - 1))
                let iy = min(Int(fy), h - 2)
                let ty = fy - Float(iy)
                for i in 0..<nw {
                    let fx = min(max(x0 + Float(i) * s, 0), Float(w - 1))
                    let ix = min(Int(fx), w - 2)
                    let tx = fx - Float(ix)
                    let p = iy * w + ix
                    let top = Float(px[p]) * (1 - tx) + Float(px[p + 1]) * tx
                    let bottom = Float(px[p + w]) * (1 - tx) + Float(px[p + w + 1]) * tx
                    out[j * nw + i] = top * (1 - ty) + bottom * ty
                }
            }
        }
    }

    /** Correlation of zero-mean template t (norm tNorm) with the patch of img (row length n) at (x, y). */
    private static func nccAt(_ img: [Float], _ n: Int, _ x: Int, _ y: Int, _ t: [Float], _ tNorm: Float) -> Float {
        let s = Int(Double(t.count).squareRoot())
        var sum: Float = 0
        var sum2: Float = 0
        var cross: Float = 0
        img.withUnsafeBufferPointer { ip in
            t.withUnsafeBufferPointer { tp in
                var k = 0
                for j in 0..<s {
                    var i = (y + j) * n + x
                    for _ in 0..<s {
                        let v = ip[i]
                        sum += v
                        sum2 += v * v
                        cross += v * tp[k]
                        i += 1
                        k += 1
                    }
                }
            }
        }
        // The template has zero mean, so the patch's mean drops out of the cross term.
        let variance = sum2 - sum * sum / Float(t.count)
        return variance <= 1e-3 || tNorm <= 0 ? 0 : cross / (sqrt(variance) * tNorm)
    }

    private static func ncc(_ patch: [Float], _ t: [Float]) -> Float {
        let tNorm = sqrt(t.reduce(Float(0)) { $0 + $1 * $1 })
        return nccAt(patch, Int(Double(patch.count).squareRoot()), 0, 0, t, tNorm)
    }

    /** 2x2 averages of the w x h img into out (w / 2 x h / 2). */
    private static func halve(_ img: [Float], _ w: Int, _ h: Int, _ out: inout [Float]) {
        let m = w / 2
        for y in 0..<h / 2 {
            let r0 = 2 * y * w
            let r1 = r0 + w
            for x in 0..<m {
                out[y * m + x] = (img[r0 + 2 * x] + img[r0 + 2 * x + 1] + img[r1 + 2 * x] + img[r1 + 2 * x + 1]) * 0.25
            }
        }
    }

    private static func zeroMean(_ p: [Float]) -> [Float] {
        let mean = p.reduce(0, +) / Float(p.count)
        return p.map { $0 - mean }
    }

    private static func std(_ p: [Float]) -> Float {
        let mean = p.reduce(0, +) / Float(p.count)
        return sqrt(p.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(p.count))
    }

    private static func blend(_ into: inout [Float], _ from: [Float]) {
        for i in into.indices { into[i] = into[i] * (1 - learn) + from[i] * learn }
    }
}
