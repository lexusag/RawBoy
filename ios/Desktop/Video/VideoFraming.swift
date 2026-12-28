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

/**
 * Where a clip's picture lands: [source] of it (fractions of the picture), turned by [turn] (radians, clockwise) round its
 * own middle, drawn into [frame] (fractions of the frame).
 */
struct VideoPlacement: Equatable, Sendable {
    var source: VideoRect
    var frame: VideoRect
    var turn = 0.0

    /** Where the place ([x], [y]) of a picture of width / height [aspect] shows, in fractions of the frame. */
    func shown(_ x: Double, _ y: Double, aspect: Double) -> (x: Double, y: Double) {
        let dx = (x - source.x - source.w / 2) * aspect, dy = y - source.y - source.h / 2, c = cos(turn), s = sin(turn)
        return (frame.x + ((c * dx + s * dy) / aspect / source.w + 0.5) * frame.w, frame.y + ((c * dy - s * dx) / source.h + 0.5) * frame.h)
    }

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

    /** Nothing is there at this time: a box without a size. */
    var isAbsent: Bool { w <= 0 || h <= 0 }

    static func absent(_ p: VideoTrackPoint, at t: Double) -> VideoTrackPoint { VideoTrackPoint(t: t, x: p.x, y: p.y, w: 0, h: 0) }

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

    /** The path with the jitter of its places, sizes and certainty taken out, each stretch where it is there by itself. */
    func steadied(seconds: Double) -> VideoTrack {
        guard points.count > 2, seconds > 0 else { return self }
        var out = points
        for i in points.indices where !points[i].isAbsent {
            var sum = 0.0, x = 0.0, y = 0.0, w = 0.0, h = 0.0, sure = 0.0
            func add(_ k: Int) -> Bool {
                let p = points[k], d = (p.t - points[i].t) / seconds
                guard abs(d) <= 3, !p.isAbsent else { return false }
                let g = exp(-0.5 * d * d)
                sum += g
                x += g * p.x
                y += g * p.y
                w += g * p.w
                h += g * p.h
                sure += g * p.sure
                return true
            }
            var k = i
            while k >= 0, add(k) { k -= 1 }
            k = i + 1
            while k < points.count, add(k) { k += 1 }
            out[i] = VideoTrackPoint(t: points[i].t, x: x / sum, y: y / sum, w: w / sum, h: h / sum, sure: sure / sum)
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
        for (a, b) in zip(points, points.dropFirst()) where !(a.isAbsent && b.isAbsent) {
            if a.sure < Self.unsure || b.sure < Self.unsure || b.t - a.t > 0.6 { add(a.t, b.t) }
        }
        if last.t < to - 0.15 { add(last.t, to) }
        return spans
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
