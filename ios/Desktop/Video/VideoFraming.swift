import Foundation

/** What the frame shows around a picture of another shape. */
enum VideoFill: String, Codable, CaseIterable, Sendable {
    case crop, blur, colour

    var label: String {
        switch self {
        case .crop: "Fill the frame (crops)"
        case .blur: "Whole picture over a blurred copy"
        case .colour: "Whole picture over a colour"
        }
    }
}

/** Where a clip's picture lands: [source] of it (fractions of the picture) drawn into [frame] (fractions of the frame). */
struct VideoPlacement: Equatable, Sendable {
    var source: VideoRect
    var frame: VideoRect

    /**
     * [crop] of a [sourceWidth] × [sourceHeight] picture in an [outWidth] × [outHeight] frame. Filling the frame crops the
     * picture; the other fills show all of it, and zooming in grows it until it fills the frame and is cropped as well.
     */
    static func of(_ crop: VideoCrop, fill: VideoFill, sourceWidth: Double, sourceHeight: Double, outWidth: Double,
                   outHeight: Double) -> VideoPlacement {
        guard fill != .crop, sourceWidth > 0, sourceHeight > 0, outWidth > 0, outHeight > 0 else {
            let r = crop.sampleRect(sourceWidth: sourceWidth, sourceHeight: sourceHeight, outWidth: outWidth, outHeight: outHeight)
            return VideoPlacement(source: VideoRect(x: r.x, y: r.y, w: r.width, h: r.height), frame: .full)
        }
        let scale = min(outWidth / sourceWidth, outHeight / sourceHeight) * max(1, crop.zoom)
        let w = sourceWidth * scale / outWidth, h = sourceHeight * scale / outHeight
        let shownW = min(1, 1 / w), shownH = min(1, 1 / h)
        let x = min(max(crop.centerX - shownW / 2, 0), 1 - shownW), y = min(max(crop.centerY - shownH / 2, 0), 1 - shownH)
        let fw = min(1, w), fh = min(1, h)
        return VideoPlacement(source: VideoRect(x: x, y: y, w: shownW, h: shownH),
                              frame: VideoRect(x: (1 - fw) / 2, y: (1 - fh) / 2, w: fw, h: fh))
    }
}

// MARK: Following

/** A box around something at one source time, in fractions of the displayed picture, and how sure the tracker was. */
struct VideoTrackPoint: Codable, Equatable, Sendable {
    var t: Double
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var sure: Double = 1

    /** Short numbers: a track is hundreds of these in the project file. */
    var rounded: VideoTrackPoint {
        func r(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        return VideoTrackPoint(t: r(t), x: r(x), y: r(y), w: r(w), h: r(h), sure: (sure * 100).rounded() / 100)
    }
}

/** Something followed through a clip. [x] and [y] of its points are centres. Times are the file's own. */
struct VideoTrack: Codable, Equatable, Sendable {
    var points: [VideoTrackPoint]

    /** Under this the tracker may have lost it. */
    static let unsure = 0.5

    var isEmpty: Bool { points.isEmpty }

    /** The box at source time [t]: between points linearly, held at the ends. */
    func at(_ t: Double) -> VideoTrackPoint? {
        guard let first = points.first, let last = points.last else { return nil }
        if t <= first.t { return first }
        if t >= last.t { return last }
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let k = b.t > a.t ? (t - a.t) / (b.t - a.t) : 0
        func mix(_ p: Double, _ q: Double) -> Double { p + (q - p) * k }
        return VideoTrackPoint(t: t, x: mix(a.x, b.x), y: mix(a.y, b.y), w: mix(a.w, b.w), h: mix(a.h, b.h), sure: min(a.sure, b.sure))
    }

    /** The path with its jitter taken out: a Gaussian over [seconds] of the centres, so the frame glides. */
    func smoothed(seconds: Double) -> VideoTrack {
        guard points.count > 2, seconds > 0 else { return self }
        var out = points
        var lo = 0
        for i in points.indices {
            let t = points[i].t
            while points[lo].t < t - 3 * seconds { lo += 1 }
            var sum = 0.0, x = 0.0, y = 0.0, k = lo
            while k < points.count, points[k].t <= t + 3 * seconds {
                let d = (points[k].t - t) / seconds
                let w = exp(-0.5 * d * d)
                sum += w
                x += w * points[k].x
                y += w * points[k].y
                k += 1
            }
            out[i].x = x / sum
            out[i].y = y / sum
        }
        return VideoTrack(points: out)
    }

    /** The person's correction: the box moved by [dx], [dy] at source time [t], fading out [reach] seconds either side. */
    mutating func nudge(at t: Double, dx: Double, dy: Double, reach: Double = 1) {
        for i in points.indices {
            let d = abs(points[i].t - t) / max(0.05, reach)
            guard d < 1 else { continue }
            let w = 1 - d * d * (3 - 2 * d)
            points[i].x = min(1, max(0, points[i].x + dx * w))
            points[i].y = min(1, max(0, points[i].y + dy * w))
            // What the person has set by hand is certain.
            if d < 0.35 { points[i].sure = 1 }
        }
    }

    /** The same path in the picture turned by [turns] clockwise quarter turns. */
    func turned(_ turns: Int) -> VideoTrack {
        var out = self
        for _ in 0..<(((turns % 4) + 4) % 4) {
            out.points = out.points.map { VideoTrackPoint(t: $0.t, x: 1 - $0.y, y: $0.x, w: $0.h, h: $0.w, sure: $0.sure) }
        }
        return out
    }

    var mirrored: VideoTrack {
        VideoTrack(points: points.map { VideoTrackPoint(t: $0.t, x: 1 - $0.x, y: $0.y, w: $0.w, h: $0.h, sure: $0.sure) })
    }

    /** Source spans between [from] and [to] where the tracker was unsure or has no point at all, joined when close. */
    func unsureSpans(from: Double, to: Double) -> [(from: Double, to: Double)] {
        guard to > from else { return [] }
        guard let first = points.first, let last = points.last else { return [(from, to)] }
        var spans: [(from: Double, to: Double)] = []
        func add(_ a: Double, _ b: Double) {
            let a = max(a, from), b = min(b, to)
            guard b > a else { return }
            if let l = spans.last, a - l.to < 0.3 { spans[spans.count - 1].to = max(l.to, b) } else { spans.append((a, b)) }
        }
        if first.t > from + 0.15 { add(from, first.t) }
        for (a, b) in zip(points, points.dropFirst()) where a.sure < Self.unsure || b.sure < Self.unsure || b.t - a.t > 0.6 { add(a.t, b.t) }
        if last.t < to - 0.15 { add(last.t, to) }
        return spans
    }
}

// MARK: Covers

enum VideoCoverKind: String, Codable, CaseIterable, Sendable {
    case blur, leak, flare

    var label: String {
        switch self {
        case .blur: "Blur"
        case .leak: "Light leak"
        case .flare: "Lens flare"
        }
    }

    var number: Int { self == .blur ? 0 : self == .leak ? 1 : 2 }
}

/**
 * Hides a tracked part of a clip. Whatever the look, the picture under it is averaged away first over a good part of the
 * cover's own size, so a light never lets the original through. [size] scales the tracked box.
 */
struct VideoCover: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: VideoCoverKind = .blur
    var track: VideoTrack
    var size: Double = 1.4
    var seed = 1

    init(kind: VideoCoverKind, track: VideoTrack) {
        self.kind = kind
        self.track = track
    }

    private enum CodingKeys: String, CodingKey { case id, kind, track, size, seed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        kind = c.value(.kind, .blur)
        track = c.value(.track, VideoTrack(points: []))
        size = c.value(.size, 1.4)
        seed = c.value(.seed, 1)
    }
}

/** A stretch of the timeline where a cover may have come off what it hides: to be looked at before publishing. */
struct VideoCoverDoubt: Equatable, Identifiable, Sendable {
    var clip: UUID
    var cover: UUID
    var start: Double
    var end: Double
    var id: String { "\(clip)-\(cover)-\(start)" }
}

extension VideoProject {
    /** Every stretch where a shown clip's cover has an unsure track, in timeline order. */
    var coverDoubts: [VideoCoverDoubt] {
        let starts = starts
        var out: [VideoCoverDoubt] = []
        for (i, c) in clips.enumerated() where !c.hidden {
            let to = c.hold != nil ? c.sourceIn + 0.001 : c.sourceOut
            for cover in c.covers {
                for s in cover.track.unsureSpans(from: c.sourceIn, to: to) {
                    out.append(VideoCoverDoubt(clip: c.id, cover: cover.id, start: starts[i] + c.offset(ofSource: s.from),
                                               end: starts[i] + (c.hold ?? c.offset(ofSource: s.to))))
                }
            }
        }
        return out.sorted { $0.start < $1.start }
    }
}

// MARK: Steadying

/**
 * Steadies a hand-held clip from the picture alone (the web Video page's `stab.ts`): how far each frame moved against the
 * one before, that path smoothed, and the difference taken out of the frame's place, held inside the margin a small zoom
 * leaves. Shifts only; it doesn't undo turning or rolling shutter.
 */
struct VideoStabiliser: Codable, Equatable, Sendable {
    static let zoom = 1.1
    static let analysisWidth = 192
    static let smoothSeconds = 0.5
    static var margin: Double { (1 - 1 / zoom) / 2 }

    /** Source times of the frames, and how far to shift the sampled rect in fractions of the picture. */
    var times: [Double]
    var x: [Double]
    var y: [Double]

    /** From the motion of each frame against the last ([shifts], in fractions of the picture; the first is ignored). */
    init(times: [Double], shifts: [(dx: Double, dy: Double)]) {
        self.times = times
        let n = min(times.count, shifts.count)
        guard n > 1 else {
            x = [Double](repeating: 0, count: times.count)
            y = x
            return
        }
        var px = [Double](repeating: 0, count: n), py = px
        for i in 1..<n {
            px[i] = px[i - 1] + shifts[i].dx
            py[i] = py[i - 1] + shifts[i].dy
        }
        let frame = max(1e-3, (times[n - 1] - times[0]) / Double(n - 1))
        let sigma = max(1, Self.smoothSeconds / frame)
        let sx = Self.smooth(px, sigma: sigma), sy = Self.smooth(py, sigma: sigma)
        let m = Self.margin
        // What is at P should be at S, so the sampled rect moves by P - S.
        x = (0..<n).map { max(-m, min(m, px[$0] - sx[$0])) }
        y = (0..<n).map { max(-m, min(m, py[$0] - sy[$0])) }
        self.times = Array(times.prefix(n))
    }

    /** The analysis is made on the file's upright frames; this is it for a clip turned and mirrored by the person. */
    func displayed(turns: Int, flip: Bool) -> VideoStabiliser {
        var out = self
        for _ in 0..<(((turns % 4) + 4) % 4) { (out.x, out.y) = (out.y.map { -$0 }, out.x) }
        if flip { out.x = out.x.map { -$0 } }
        return out
    }

    /** Gaussian smoothing of [path], the ends held. */
    static func smooth(_ path: [Double], sigma: Double) -> [Double] {
        let n = path.count
        guard n > 0 else { return [] }
        let radius = max(1, Int((sigma * 3).rounded(.up)))
        let weights = (-radius...radius).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }
        let total = weights.reduce(0, +)
        return (0..<n).map { i in
            var s = 0.0
            for k in -radius...radius { s += weights[k + radius] * path[min(n - 1, max(0, i + k))] }
            return s / total
        }
    }

    /** The shift at source time [t]: the nearest frame's, since between two frames there is no picture to steady. */
    func shift(at t: Double) -> (x: Double, y: Double) {
        guard !times.isEmpty, x.count == times.count, y.count == times.count else { return (0, 0) }
        var lo = 0, hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let i = abs(times[lo] - t) <= abs(times[hi] - t) ? lo : hi
        return (x[i], y[i])
    }

    /**
     * How far the picture moved from [a] to [b] ([w] x [h] grey, row by row), in pixels: the shift with the least mean
     * difference, found on half-size copies first and refined to a fraction of a pixel.
     */
    static func estimateShift(_ a: [UInt8], _ b: [UInt8], _ w: Int, _ h: Int) -> (dx: Double, dy: Double) {
        guard w >= 32, h >= 32, a.count >= w * h, b.count >= w * h else { return (0, 0) }
        let hw = w / 2, hh = h / 2
        func half(_ p: [UInt8]) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: hw * hh)
            for y in 0..<hh {
                for x in 0..<hw {
                    let i = 2 * y * w + 2 * x
                    out[y * hw + x] = UInt8((Int(p[i]) + Int(p[i + 1]) + Int(p[i + w]) + Int(p[i + w + 1]) + 2) / 4)
                }
            }
            return out
        }
        /** Mean absolute difference of [p] and [q] with q's content moved by (dx, dy), over their middles. */
        func cost(_ p: [UInt8], _ q: [UInt8], _ w: Int, _ h: Int, _ dx: Int, _ dy: Int, margin: Int, step: Int) -> Double {
            var sum = 0, n = 0
            p.withUnsafeBufferPointer { p in
                q.withUnsafeBufferPointer { q in
                    var y = margin
                    while y < h - margin {
                        var x = margin
                        while x < w - margin {
                            sum += abs(Int(p[y * w + x]) - Int(q[(y + dy) * w + x + dx]))
                            n += 1
                            x += step
                        }
                        y += step
                    }
                }
            }
            return n > 0 ? Double(sum) / Double(n) : .infinity
        }
        let ha = half(a), hb = half(b)
        let reach = min(12, min(hw, hh) / 4 - 1)
        var best = (c: Double.infinity, dx: 0, dy: 0)
        for dy in -reach...reach {
            for dx in -reach...reach {
                // A flat picture matches everywhere: staying put wins a tie.
                let c = cost(ha, hb, hw, hh, dx, dy, margin: reach, step: 2) + 0.002 * Double(abs(dx) + abs(dy))
                if c < best.c { best = (c, dx, dy) }
            }
        }
        let margin = 2 * reach + 3
        guard margin * 2 < min(w, h) else { return (Double(best.dx * 2), Double(best.dy * 2)) }
        var fine = (c: Double.infinity, dx: 0, dy: 0)
        for dy in (best.dy * 2 - 2)...(best.dy * 2 + 2) {
            for dx in (best.dx * 2 - 2)...(best.dx * 2 + 2) {
                let c = cost(a, b, w, h, dx, dy, margin: margin, step: 1) + 0.002 * Double(abs(dx) + abs(dy))
                if c < fine.c { fine = (c, dx, dy) }
            }
        }
        /** Where between the neighbours the least lies: the two sides of an absolute difference are straight lines. */
        func between(_ l: Double, _ m: Double, _ r: Double) -> Double {
            let slope = max(l, r) - m
            return slope > 1e-9 ? min(0.5, max(-0.5, (l - r) / (2 * slope))) : 0
        }
        func at(_ x: Int, _ y: Int) -> Double { cost(a, b, w, h, fine.dx + x, fine.dy + y, margin: margin, step: 1) }
        let m = at(0, 0)
        return (Double(fine.dx) + between(at(-1, 0), m, at(1, 0)), Double(fine.dy) + between(at(0, -1), m, at(0, 1)))
    }
}

/** The clip's sound with the voice cleaned (a file RawBoy made), mixed over the original by [amount]. */
struct VideoVoice: Codable, Equatable, Sendable {
    var path: String
    /** 0 = as recorded, 1 = the cleaned voice alone. */
    var amount: Double = 0.7
}

/** A stretch [from]..[to] of a file with just the frames a clip's speed shows, at their own times in the file. */
struct VideoSmoothCopy: Codable, Equatable, Sendable {
    var path: String
    var from: Double
    var to: Double
    var on = true
    /** What it was made for ([VideoClip.betweenRecipe]); nil in copies older than that. */
    var recipe: String?

    /** Whether the copy has all of the source span a clip plays. */
    func covers(_ a: Double, _ b: Double) -> Bool { on && from <= a + 1e-3 && b <= to + 1e-3 }
}
