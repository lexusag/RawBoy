import Foundation

/**
 * One censor layer's painted coverage at the session preview's size (display orientation, row 0 = top), as two RGBA8
 * images the GPU reads (CensorPass's atlas). Port of web's CensorRaster.ts:
 * - `mask`: R paint (strokes' coverage), G erase (how much strokes took from the layer's shapes), B/A the strokes'
 *   direction as an axial vector (cos 2a, sin 2a) mapped to 0..255 (Paint and Smear follow the hand);
 * - `colour`: the strokes' colour (display sRGB) and its weight.
 *
 * A stroke is a centripetal Catmull-Rom spline through its points, cut into pieces at most a quarter radius long and
 * drawn as capsules (exact distance to each piece, the radius interpolated along it: pen pressure tapers smoothly).
 * Within a stroke coverage is the max of its capsules, so it never beads where the pointer slowed or the stroke crosses
 * itself; strokes combine in order (paint: a + b - ab; erase takes away). While a stroke grows only the spans that
 * changed are redrawn: the last span is provisional until the next point bends it.
 *
 * `sync` runs on the UI thread, `upload` and `read` on render threads; all lock the raster, as BrushRaster does.
 */
public final class CensorRaster: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public private(set) var version = 0

    /** Changes remembered for partial texture uploads. */
    private static let historySize = 16
    /** Spline pieces at most this fraction of the stroke's smallest radius long, so a curve never shows as facets. */
    private static let piece: Float = 0.25
    /** At most this many pieces per span (a huge jump between two samples). */
    private static let maxPieces: Float = 64
    /** Fewest raster pixels of soft edge, so even a hard brush has an anti-aliased rim. */
    private static let minSoft: Float = 1.5
    /** Radius factor floor for pen widths. */
    private static let minWidth: Float = 0.05

    /** Raster pixels, x1 and y1 exclusive. */
    private struct Box {
        var x0: Float, y0: Float, x1: Float, y1: Float

        func union(_ b: Box?) -> Box {
            guard let b else { return self }
            return Box(x0: min(x0, b.x0), y0: min(y0, b.y0), x1: max(x1, b.x1), y1: max(y1, b.y1))
        }
    }

    private struct Clip: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int

        func union(_ b: Clip?) -> Clip {
            guard let b else { return self }
            return Clip(x0: min(x0, b.x0), y0: min(y0, b.y0), x1: max(x1, b.x1), y1: max(y1, b.y1))
        }
    }

    private struct Point { var x: Float, y: Float, r: Float }

    /** A spline span's capsules: points (raster px) with their radii, and the box they touch (radius included). */
    private struct Span {
        var points: [Point]
        var box: Box
    }

    private let lock = NSRecursiveLock()
    private var mask: [UInt8]
    private var colour: [UInt8]
    private var history: [(version: Int, rect: PixelRect)] = []
    /** Strokes drawn so far (by id) and how many points of the last one. */
    private var drawn: [String] = []
    private var drawnPoints = 0
    /** The growing stroke's spans, its coverage and direction, and the layer as it was before it (inside `snapBox`). */
    private var spans: [Span] = []
    private var cov: [Float] = []
    private var dir: [UInt8] = []
    private var snapMask: [UInt8] = []
    private var snapColour: [UInt8] = []
    private var snapBox: Clip?
    private var dirty: Clip?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        mask = Self.emptyMask(width * height)
        colour = [UInt8](repeating: 0, count: width * height * 4)
    }

    private static func emptyMask(_ n: Int) -> [UInt8] {
        var m = [UInt8](repeating: 128, count: n * 4)
        for i in 0..<n {
            m[i * 4] = 0
            m[i * 4 + 1] = 0
        }
        return m
    }

    /** Brings the raster up to `strokes`: only the changed spans while the last stroke grows, a full redraw otherwise. */
    public func sync(_ strokes: [CensorStroke]) {
        lock.lock()
        defer { lock.unlock() }
        let grows = strokes.count >= drawn.count && drawn.indices.allSatisfy { strokes[$0].id == drawn[$0] }
            && (drawn.isEmpty || strokes[drawn.count - 1].points.count == drawnPoints
                || (strokes[drawn.count - 1].points.count > drawnPoints && !cov.isEmpty))
        if !grows {
            mask = Self.emptyMask(width * height)
            colour = [UInt8](repeating: 0, count: width * height * 4)
            drawn = []
            drawnPoints = 0
            spans = []
            snapBox = nil
            dirty = Clip(x0: 0, y0: 0, x1: width, y1: height)
        }
        for i in stride(from: max(0, drawn.count - 1), to: strokes.count, by: 1) {
            let s = strokes[i]
            let resuming = i == drawn.count - 1
            if resuming && s.points.count == drawnPoints { continue }
            if !resuming {
                // A new stroke: forget the last one's spans and snapshot.
                spans = []
                snapBox = nil
            }
            draw(s, from: resuming ? drawnPoints / 2 : 0)
            if i >= drawn.count { drawn.append(s.id) }
            drawnPoints = s.points.count
        }
        commit()
    }

    /** Frees the work buffers of the stroke drawn last (~14 bytes a pixel), once another layer is painted or nothing is. */
    public func rest() {
        lock.lock()
        defer { lock.unlock() }
        (cov, dir, snapMask, snapColour, spans, snapBox) = ([], [], [], [], [], nil)
    }

    /** What changed after `uploaded`: a rectangle (the whole raster after a redraw or too far back), or nil. */
    public func pendingRect(_ uploaded: Int) -> PixelRect? {
        lock.lock()
        defer { lock.unlock() }
        if uploaded == version { return nil }
        let since = history.filter { $0.version > uploaded }
        guard let first = since.first, first.version == uploaded + 1 else { return PixelRect(x: 0, y: 0, width: width, height: height) }
        var c = Clip(x0: first.rect.x, y0: first.rect.y, x1: first.rect.x + first.rect.width, y1: first.rect.y + first.rect.height)
        for (_, r) in since { c = c.union(Clip(x0: r.x, y0: r.y, x1: r.x + r.width, y1: r.y + r.height)) }
        return PixelRect(x: c.x0, y: c.y0, width: c.x1 - c.x0, height: c.y1 - c.y0)
    }

    /**
     * Hands the mask's and the colour's RGBA8 pixels and what changed since `uploaded` (`fresh`: nothing uploaded yet, send
     * everything) to `block`, under the raster's lock. Returns the version now on the GPU.
     */
    public func upload(_ uploaded: Int, fresh: Bool, _ block: (UnsafeRawPointer, UnsafeRawPointer, PixelRect) -> Void) -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard let r = fresh ? PixelRect(x: 0, y: 0, width: width, height: height) : pendingRect(uploaded) else { return version }
        mask.withUnsafeBytes { m in colour.withUnsafeBytes { c in block(m.baseAddress!, c.baseAddress!, r) } }
        return version
    }

    /** The mask's RGBA8 pixels, under the raster's lock (the CPU's copy of the coverage, `CensorScatter`). */
    public func read<T>(_ block: (UnsafeBufferPointer<UInt8>) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return mask.withUnsafeBufferPointer(block)
    }

    /** Mask and colour at pixel (`x`, `y`) (tests). */
    public func valueAt(_ x: Int, _ y: Int) -> (mask: [Int], colour: [Int]) {
        lock.lock()
        defer { lock.unlock() }
        let o = (y * width + x) * 4
        return (mask[o..<o + 4].map { Int($0) }, colour[o..<o + 4].map { Int($0) })
    }

    /** The stroke's points from point index `from` on (0 = a new stroke) are drawn: spans that changed are redone. */
    private func draw(_ s: CensorStroke, from: Int) {
        let n = s.points.count / 2
        if n == 0 { return }
        let base = max(0.75, min(s.radius, Censor.radiusMax) * Float(max(width, height)))
        func px(_ i: Int) -> Point {
            let k = min(n - 1, max(0, i))
            let w = s.widths.map { k < $0.count ? max(Self.minWidth, $0[k]) : 1 } ?? 1
            return Point(x: s.points[k * 2] * Float(width), y: s.points[k * 2 + 1] * Float(height), r: base * w)
        }
        // Spans: a single point is one dot; else span i joins points i and i + 1. Span i depends on points i - 1..i + 2,
        // so the spans from (from - 2) on change when points [from, n) arrive.
        let firstChanged = max(0, from - 2)
        var box: Box?
        for span in spans.dropFirst(firstChanged) { box = span.box.union(box) }
        spans = Array(spans.prefix(firstChanged))
        for i in firstChanged..<max(1, n - 1) {
            let span = n == 1 ? Self.dot(px(0)) : Self.spline(px(i - 1), px(i), px(i + 1), px(i + 2))
            spans.append(span)
            box = span.box.union(box)
        }
        guard let box else { return }
        let (w, h) = (Float(width), Float(height))
        let clip = Clip(x0: Int(box.x0.rounded(.down).clamped(0, w)), y0: Int(box.y0.rounded(.down).clamped(0, h)),
                        x1: Int(box.x1.rounded(.up).clamped(0, w)), y1: Int(box.y1.rounded(.up).clamped(0, h)))
        guard clip.x0 < clip.x1, clip.y0 < clip.y1 else { return }
        snapshot(clip)
        // The stroke's coverage inside the box, from every span that reaches it (earlier ones too: a turn back).
        for y in clip.y0..<clip.y1 {
            for i in y * width + clip.x0..<y * width + clip.x1 {
                cov[i] = 0
                dir[i * 2] = 128
                dir[i * 2 + 1] = 128
            }
        }
        let hardness = min(1, max(0, s.hardness / 100))
        for span in spans {
            let b = span.box
            if b.x1 <= Float(clip.x0) || b.x0 >= Float(clip.x1) || b.y1 <= Float(clip.y0) || b.y0 >= Float(clip.y1) { continue }
            capsules(span.points, hardness, clip)
        }
        composite(s, clip)
        dirty = clip.union(dirty)
    }

    /** Copies the layer's pixels in `box` not yet in the stroke's snapshot (always a whole rectangle, `snapBox`). */
    private func snapshot(_ box: Clip) {
        if cov.isEmpty {
            cov = [Float](repeating: 0, count: width * height)
            dir = [UInt8](repeating: 128, count: width * height * 2)
            snapMask = [UInt8](repeating: 0, count: width * height * 4)
            snapColour = snapMask
        }
        func copy(_ y: Int, _ x0: Int, _ x1: Int) {
            for i in stride(from: (y * width + x0) * 4, to: (y * width + x1) * 4, by: 1) {
                snapMask[i] = mask[i]
                snapColour[i] = colour[i]
            }
        }
        // Everything up to the snapshot's new edges, its corners too: the stroke may turn back into them.
        let all = box.union(snapBox)
        for y in all.y0..<all.y1 {
            if let old = snapBox, y >= old.y0, y < old.y1 {
                copy(y, all.x0, old.x0)
                copy(y, old.x1, all.x1)
            } else {
                copy(y, all.x0, all.x1)
            }
        }
        snapBox = all
    }

    /** A span's capsules into the stroke's coverage, within `clip`. */
    private func capsules(_ p: [Point], _ hardness: Float, _ clip: Clip) {
        for k in 0..<max(1, p.count - 1) {
            let a = p[k], b = p.count > 1 ? p[k + 1] : p[k]
            let reach = max(a.r, b.r)
            let x0 = max(clip.x0, Int((min(a.x, b.x) - reach).rounded(.down)))
            let y0 = max(clip.y0, Int((min(a.y, b.y) - reach).rounded(.down)))
            let x1 = min(clip.x1, Int((max(a.x, b.x) + reach).rounded(.up)))
            let y1 = min(clip.y1, Int((max(a.y, b.y) + reach).rounded(.up)))
            if x0 >= x1 || y0 >= y1 { continue }
            let dx = b.x - a.x, dy = b.y - a.y
            let len2 = dx * dx + dy * dy
            // Axial direction of the piece (cos 2a, sin 2a), 0 for a dot.
            let dirX = Self.byte(0.5 + (len2 > 0 ? (dx * dx - dy * dy) / len2 : 0) * 0.5)
            let dirY = Self.byte(0.5 + (len2 > 0 ? 2 * dx * dy / len2 : 0) * 0.5)
            for y in y0..<y1 {
                let py = Float(y) + 0.5 - a.y
                for x in x0..<x1 {
                    let qx = Float(x) + 0.5 - a.x
                    let t = len2 > 0 ? min(1, max(0, (qx * dx + py * dy) / len2)) : 0
                    let ex = qx - dx * t, ey = py - dy * t
                    let d = (ex * ex + ey * ey).squareRoot()
                    let r = a.r + (b.r - a.r) * t
                    if d >= r { continue }
                    let u = min(1, (r - d) / max(Self.minSoft, r * (1 - hardness * 0.95)))
                    let c = u * u * (3 - 2 * u)
                    let i = y * width + x
                    if c > cov[i] {
                        cov[i] = c
                        if len2 > 0 {
                            dir[i * 2] = dirX
                            dir[i * 2 + 1] = dirY
                        }
                    }
                }
            }
        }
    }

    /** 0..1 -> 0..255, halves up as JS's Math.round. */
    private static func byte(_ v: Float) -> UInt8 { UInt8(min(255, max(0, (v * 255 + 0.5).rounded(.down)))) }

    /** The layer inside `clip` = its snapshot with the stroke's coverage laid over it. */
    private func composite(_ s: CensorStroke, _ clip: Clip) {
        let col = s.erase ? nil : Censor.parseColour(s.colour)
        let mix = col == nil ? 0 : min(1, max(0, (s.colourMix ?? 100) / 100))
        for y in clip.y0..<clip.y1 {
            for i in y * width + clip.x0..<y * width + clip.x1 {
                let o = i * 4
                let c = cov[i]
                for k in 0..<4 {
                    mask[o + k] = snapMask[o + k]
                    colour[o + k] = snapColour[o + k]
                }
                if c <= 0 { continue }
                let paint = Float(snapMask[o]) / 255, erase = Float(snapMask[o + 1]) / 255
                let a = Float(snapColour[o + 3]) / 255
                if s.erase {
                    mask[o] = Self.byte(paint * (1 - c))
                    mask[o + 1] = Self.byte(1 - (1 - erase) * (1 - c))
                    colour[o + 3] = Self.byte(a * (1 - c))
                    continue
                }
                mask[o] = Self.byte(1 - (1 - paint) * (1 - c))
                mask[o + 1] = Self.byte(erase * (1 - c))
                // Direction: the stroke's over the layer's, by coverage (pixels where it was a dot keep the layer's).
                if dir[i * 2] != 128 || dir[i * 2 + 1] != 128 {
                    for k in 0..<2 {
                        let old = Float(snapMask[o + 2 + k]) / 255
                        mask[o + 2 + k] = Self.byte(old + (Float(dir[i * 2 + k]) / 255 - old) * c)
                    }
                }
                if let col {
                    // Colour laid over (premultiplied over), so strokes in different colours sit side by side like paint.
                    let w = c * mix
                    let na = w + a * (1 - w)
                    for k in 0..<3 {
                        let under = Float(snapColour[o + k]) / 255 * a * (1 - w)
                        colour[o + k] = Self.byte(na > 0 ? (col[k] * w + under) / na : 0)
                    }
                    colour[o + 3] = Self.byte(na)
                } else {
                    // An Auto stroke paints the area's own colours back over a picked colour.
                    colour[o + 3] = Self.byte(a * (1 - c))
                }
            }
        }
    }

    /** Records what changed as a new version. */
    private func commit() {
        guard let r = dirty else { return }
        dirty = nil
        version += 1
        // A full redraw can't be patched onto an older upload: forget the history so it uploads everything.
        if r == Clip(x0: 0, y0: 0, x1: width, y1: height) { history = [] }
        history.append((version, PixelRect(x: r.x0, y: r.y0, width: r.x1 - r.x0, height: r.y1 - r.y0)))
        if history.count > Self.historySize { history.removeFirst() }
    }

    /** One dot (a click). */
    private static func dot(_ p: Point) -> Span { Span(points: [p], box: around(p)) }

    private static func around(_ p: Point) -> Box {
        Box(x0: p.x - p.r - 1, y0: p.y - p.r - 1, x1: p.x + p.r + 1, y1: p.y + p.r + 1)
    }

    /**
     * The centripetal Catmull-Rom span from p1 to p2 (p0 and p3 its neighbours; equal to p1/p2 at the stroke's ends), as
     * points at most `piece` of the smallest radius apart. Radii are interpolated linearly along the span.
     */
    private static func spline(_ p0: Point, _ p1: Point, _ p2: Point, _ p3: Point) -> Span {
        let chord = hypot(p2.x - p1.x, p2.y - p1.y)
        let least = max(0.75, min(p1.r, p2.r))
        let pieces = Int(min(maxPieces, max(1, (chord * 1.2 / (least * piece)).rounded(.up))))
        // Knot spacing: sqrt of the distance (centripetal), never zero.
        func knot(_ a: Point, _ b: Point) -> Float { max(1e-3, hypot(b.x - a.x, b.y - a.y).squareRoot()) }
        let t1 = knot(p0, p1)
        let t2 = t1 + knot(p1, p2)
        let t3 = t2 + knot(p2, p3)
        func at(_ t: Float, _ v0: Float, _ v1: Float, _ v2: Float, _ v3: Float) -> Float {
            let a1 = (t1 - t) / t1 * v0 + t / t1 * v1
            let a2 = (t2 - t) / (t2 - t1) * v1 + (t - t1) / (t2 - t1) * v2
            let a3 = (t3 - t) / (t3 - t2) * v2 + (t - t2) / (t3 - t2) * v3
            let b1 = (t2 - t) / t2 * a1 + t / t2 * a2
            let b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
            return (t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2
        }
        var points: [Point] = []
        var box: Box?
        for k in 0...pieces {
            let f = Float(k) / Float(pieces)
            let t = t1 + (t2 - t1) * f
            let p = Point(x: at(t, p0.x, p1.x, p2.x, p3.x), y: at(t, p0.y, p1.y, p2.y, p3.y), r: p1.r + (p2.r - p1.r) * f)
            points.append(p)
            box = around(p).union(box)
        }
        return Span(points: points, box: box!)
    }
}
