import Foundation

/** A part of a face that keeps its detail, as an ellipse in the face's own measure (see [VideoFacePose]). */
struct VideoFacePart: Equatable, Sendable {
    var x: Double
    var y: Double
    var rx: Double
    var ry: Double
}

/**
 * Where a face lies in a frame as it is stored (before any turn), in fractions of the frame's long side: its middle, the way
 * from there to its side, and the way to its chin. In the face's own measure those two are 1 long, so that eyes and mouth
 * stay put while the head moves and tilts.
 */
struct VideoFacePose: Codable, Equatable, Sendable {
    /** Middle, side, chin (x and y each), then an ellipse for each eye with its brow and one for the mouth. */
    private(set) var v: [Double]

    typealias Point = SIMD2<Double>

    var middle: Point { Point(v[0], v[1]) }
    var side: Point { Point(v[2], v[3]) }
    var chin: Point { Point(v[4], v[5]) }
    var halfWidth: Double { Self.length(side) }
    /** Both eyes and the mouth. */
    var parts: [VideoFacePart] { stride(from: 6, to: 18, by: 4).map { VideoFacePart(x: v[$0], y: v[$0 + 1], rx: v[$0 + 2], ry: v[$0 + 3]) } }

    /** Plain numbers in a file; anything else than a whole pose is refused there. */
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        v = try c.decode([Double].self)
        guard v.count == 18 else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Not a face") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(v)
    }

    private init(_ v: [Double]) { self.v = v }

    /** A face of [halfWidth] and [halfHeight] around [middle], upright, eyes and mouth where most have them. */
    init(middle: Point, halfWidth: Double, halfHeight: Double) {
        self.init([middle.x, middle.y, halfWidth, 0, 0, halfHeight,
                   -0.42, -0.25, 0.3, 0.2, 0.42, -0.25, 0.3, 0.2, 0, 0.5, 0.42, 0.16])
    }

    /**
     * From the points found on a face, y down: its outline from temple to temple round the chin, each eye, each brow, and the
     * lips. The outline stops at the temples; the forehead is taken to be three quarters as high as eyes to chin.
     */
    init?(outline: [Point], eyes: [[Point]], brows: [[Point]], lips: [Point]) {
        guard outline.count >= 5, eyes.count == 2, eyes.allSatisfy({ !$0.isEmpty }), !lips.isEmpty else { return nil }
        let centres = eyes.map(Self.mean), between = (centres[0] + centres[1]) / 2
        let down = Self.mean(lips) - between, long = Self.length(down)
        guard long > 1e-6 else { return nil }
        let d = down / long
        // Across the face, square to that; from the first eye to the second.
        var r = Point(-d.y, d.x)
        if Self.dot(r, centres[1] - centres[0]) < 0 { r = -r }
        let across = outline.map { Self.dot($0 - between, r) }, along = outline.map { Self.dot($0 - between, d) }
        guard let left = across.min(), let right = across.max(), let bottom = along.max(), right - left > 1e-6, bottom > 0.5 * long else { return nil }
        let half = (right - left) / 2, high = bottom * 0.875
        let middle = between + r * ((left + right) / 2) + d * (bottom - high)
        /** The ellipse around [points], [wider] than their box. */
        func part(_ points: [Point], _ wider: Double) -> [Double] {
            let x = points.map { Self.dot($0 - middle, r) / half }, y = points.map { Self.dot($0 - middle, d) / high }
            let (x0, x1, y0, y1) = (x.min() ?? 0, x.max() ?? 0, y.min() ?? 0, y.max() ?? 0)
            return [(x0 + x1) / 2, (y0 + y1) / 2, max(0.08, (x1 - x0) / 2 * wider), max(0.05, (y1 - y0) / 2 * wider)]
        }
        var all = [middle.x, middle.y, r.x * half, r.y * half, d.x * high, d.y * high]
        for (k, eye) in eyes.enumerated() {
            // The brow nearest to this eye.
            let brow = brows.filter { !$0.isEmpty }.min { Self.length(Self.mean($0) - centres[k]) < Self.length(Self.mean($1) - centres[k]) } ?? []
            all += part(eye + brow, 1.3)
        }
        self.init(all + part(lips, 1.25))
    }

    /** Found in the upright picture ([width] × [height], long side 1), this is it in the frame as stored, which needs [turns] to be upright. */
    func stored(turns: Int, width: Double, height: Double) -> VideoFacePose {
        var out = v, w = width, h = height
        for _ in 0..<(((turns % 4) + 4) % 4) {
            (out[0], out[1]) = (out[1], w - out[0])
            for k in [2, 4] { (out[k], out[k + 1]) = (out[k + 1], -out[k]) }
            (w, h) = (h, w)
        }
        return VideoFacePose(out)
    }

    func mixed(with o: VideoFacePose, _ k: Double) -> VideoFacePose { VideoFacePose(zip(v, o.v).map { $0 + ($1 - $0) * k }) }

    var rounded: VideoFacePose { VideoFacePose(v.map { ($0 * 100_000).rounded() / 100_000 }) }

    /** Whether [o], a moment later, can be the same face: about as large and not far off. */
    func isLike(_ o: VideoFacePose) -> Bool {
        let a = halfWidth, b = o.halfWidth
        return min(a, b) > 0.6 * max(a, b) && Self.length(middle - o.middle) < max(a, b)
    }

    static func length(_ p: Point) -> Double { dot(p, p).squareRoot() }
    private static func dot(_ a: Point, _ b: Point) -> Double { a.x * b.x + a.y * b.y }
    private static func mean(_ p: [Point]) -> Point { p.reduce(Point.zero, +) / Double(max(1, p.count)) }
}

/** A face to be drawn retouched: where it is, and how much of the retouch it gets (it comes and goes softly). */
struct VideoFaceDraw: Equatable, Sendable {
    var pose: VideoFacePose
    var weight: Double
}

/** The faces in a file, as far as it was looked through. */
struct VideoFaces: Codable, Equatable, Sendable {
    /** Faces retouched at once, the largest first. */
    static let most = 4
    /** Times a second a file is looked at; in between the faces move evenly. */
    static let rate = 15.0
    /** A face not found for this long is gone; one missed for less was only turned or covered. */
    static let gap = 0.5
    /** Seconds a face takes to come in and go. */
    static let fade = 0.2

    struct Track: Equatable, Sendable {
        var times: [Double]
        var poses: [VideoFacePose]
        /** It came in or left while the file was being looked at, so it was not there before or after. */
        var comes = false
        var goes = false
    }

    /** The stretches looked through, in order. */
    private(set) var spans: [[Double]] = []
    private(set) var times: [Double] = []
    private(set) var found: [[VideoFacePose]] = []
    private(set) var tracks: [Track] = []

    private enum CodingKeys: String, CodingKey { case spans, times, found }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        spans = try c.decode([[Double]].self, forKey: .spans)
        times = try c.decode([Double].self, forKey: .times)
        found = try c.decode([[VideoFacePose]].self, forKey: .found)
        guard times.count == found.count, spans.allSatisfy({ $0.count == 2 }) else {
            throw DecodingError.dataCorruptedError(forKey: .times, in: c, debugDescription: "Not as many faces as times")
        }
        tracks = Self.follow(times, found, spans)
    }

    /** Takes in what was [seen] between [from] and [to], in the order of time. */
    mutating func add(from: Double, to: Double, _ seen: [(t: Double, faces: [VideoFacePose])]) {
        let all = (zip(times, found).filter { $0.0 < from || $0.0 > to }.map { (t: $0.0, faces: $0.1) } + seen).sorted { $0.t < $1.t }
        times = all.map(\.t)
        found = all.map(\.faces)
        var joined: [[Double]] = []
        for s in (spans + [[from, to]]).sorted(by: { $0[0] < $1[0] }) {
            if let last = joined.last, s[0] <= last[1] + 0.01 { joined[joined.count - 1][1] = max(last[1], s[1]) } else { joined.append(s) }
        }
        spans = joined
        tracks = Self.follow(times, found, spans)
    }

    /** What of [from]…[to] hasn't been looked through yet. */
    func missing(from: Double, to: Double) -> [(from: Double, to: Double)] {
        var at = from
        var out: [(from: Double, to: Double)] = []
        for s in spans where s[1] > at && s[0] < to {
            if s[0] > at + 0.02 { out.append((at, s[0])) }
            at = max(at, s[1])
        }
        if to > at + 0.02 { out.append((at, to)) }
        return out
    }

    /** Whether there is a face between [from] and [to]. */
    func any(from: Double, to: Double) -> Bool { tracks.contains { $0.times[0] <= to && $0.times[$0.times.count - 1] >= from } }

    /** The faces at [t], the largest first. */
    func at(_ t: Double) -> [VideoFaceDraw] {
        Array(tracks.compactMap { $0.at(t) }.sorted { $0.pose.halfWidth > $1.pose.halfWidth }.prefix(Self.most))
    }

    /** Which of the faces found one after another are the same. */
    private static func follow(_ times: [Double], _ found: [[VideoFacePose]], _ spans: [[Double]]) -> [Track] {
        var open: [Track] = [], done: [Track] = []
        for (t, faces) in zip(times, found) {
            done += open.filter { t - $0.times[$0.times.count - 1] > gap }
            open.removeAll { t - $0.times[$0.times.count - 1] > gap }
            // The nearest pairs first, each face and each track once.
            var pairs: [(track: Int, face: Int, far: Double)] = []
            for (i, o) in open.enumerated() {
                for (k, f) in faces.enumerated() {
                    guard let last = o.poses.last, last.isLike(f) else { continue }
                    pairs.append((i, k, VideoFacePose.length(last.middle - f.middle)))
                }
            }
            var usedTracks = Set<Int>(), usedFaces = Set<Int>()
            for p in pairs.sorted(by: { $0.far < $1.far }) where !usedTracks.contains(p.track) && !usedFaces.contains(p.face) {
                usedTracks.insert(p.track)
                usedFaces.insert(p.face)
                open[p.track].times.append(t)
                open[p.track].poses.append(faces[p.face])
            }
            for (k, f) in faces.enumerated() where !usedFaces.contains(k) { open.append(Track(times: [t], poses: [f])) }
        }
        return (done + open).compactMap { track in
            var track = track
            let first = track.times[0], last = track.times[track.times.count - 1], near = 2.5 / rate
            guard let span = spans.first(where: { first >= $0[0] - 0.01 && first <= $0[1] + 0.01 }) else { return nil }
            track.comes = first - span[0] > near
            track.goes = span[1] - last > near
            // Seen for a moment only: more likely something that looks like a face.
            if track.times.count < 3, track.comes, track.goes { return nil }
            track.steady()
            return track
        }
    }
}

extension VideoFaces.Track {
    /** Takes the points' trembling out. */
    fileprivate mutating func steady() {
        let p = poses
        guard p.count > 2 else { return }
        for i in 1..<(p.count - 1) where times[i + 1] - times[i - 1] < 4 / VideoFaces.rate {
            poses[i] = p[i].mixed(with: p[i - 1].mixed(with: p[i + 1], 0.5), 0.5)
        }
    }

    /** The face at [t]; nil when it isn't there. */
    func at(_ t: Double) -> VideoFaceDraw? {
        let first = times[0], last = times[times.count - 1]
        var weight = 1.0
        if comes { weight = min(weight, (t - first) / VideoFaces.fade) }
        if goes { weight = min(weight, (last - t) / VideoFaces.fade) }
        // The ends of what was looked through fall between two looks.
        guard weight > 0, t > first - 0.25, t < last + 0.25 else { return nil }
        var lo = 0, hi = times.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if times[mid] <= t { lo = mid } else { hi = mid }
        }
        let k = times[hi] > times[lo] ? min(max((t - times[lo]) / (times[hi] - times[lo]), 0), 1) : 0
        return VideoFaceDraw(pose: poses[lo].mixed(with: poses[hi], k), weight: weight)
    }
}

extension VideoClip {
    /** The part of the file to look for faces in, a little more than the clip shows so that a trim needs no other look. */
    func faceSpan(length: Double) -> (from: Double, to: Double) {
        let end = hold == nil ? sourceOut : sourceIn
        return (max(0, sourceIn - 2), length > 0 ? min(length, end + 2) : end + 2)
    }

    var isRetouched: Bool { retouch > 0 && !isPhoto && !hidden }
}

extension VideoProject {
    /** Every clip whose skin is to be retouched, the pictures above among them. */
    var retouched: [VideoClip] { (clips + overlays.filter { $0.light == nil }.map(\.clip)).filter(\.isRetouched) }
}
