import Foundation

// Where faces and private parts are in a picture, and how what is seen frame by frame becomes the path of a cover.

/** What RawBoy finds by itself to be covered. */
enum VideoBodyPart: String, Codable, CaseIterable, Sendable {
    case face, chest, groin

    var label: String {
        switch self {
        case .face: "Face"
        case .chest: "Chest"
        case .groin: "Groin"
        }
    }
}

/** What to look for in a whole clip. */
enum VideoBodySearch: String, Codable, CaseIterable, Sendable {
    case faces, intimate, both, chests, groins

    var parts: Set<VideoBodyPart> {
        switch self {
        case .faces: [.face]
        case .intimate: [.chest, .groin]
        case .both: [.face, .chest, .groin]
        case .chests: [.chest]
        case .groins: [.groin]
        }
    }

    var label: String {
        switch self {
        case .faces: "Faces"
        case .intimate: "Private Parts"
        case .both: "Faces and Private Parts"
        case .chests: "Chests Only"
        case .groins: "Groins Only"
        }
    }

    /** The start of the sentence that says so. */
    var nothing: String {
        switch self {
        case .faces: "No faces were found"
        case .intimate: "Nobody was found whose chest or hips can be seen"
        case .both: "Nobody was found"
        case .chests: "Nobody was found whose chest can be seen"
        case .groins: "Nobody was found whose hips can be seen"
        }
    }
}

extension VideoRect {
    func touches(_ o: VideoRect) -> Bool { x < o.x + o.w && o.x < x + w && y < o.y + o.h && o.y < y + h }
}

/** A part seen in one frame: its box in fractions of the picture (y down). */
struct VideoSighting: Equatable, Sendable {
    var part: VideoBodyPart
    var rect: VideoRect
    var sure = 1.0
}

/**
 * The joints of one body in a picture, in pixels (y down); nil where a joint isn't seen. Private parts are found from how
 * the body stands, so it doesn't matter whether they are bare: nobody has to be recognised as naked first.
 */
struct VideoBody {
    struct Point: Equatable {
        var x: Double
        var y: Double

        static func + (a: Point, b: Point) -> Point { Point(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Point, b: Point) -> Point { Point(x: a.x - b.x, y: a.y - b.y) }
        static func * (a: Point, k: Double) -> Point { Point(x: a.x * k, y: a.y * k) }
        var length: Double { hypot(x, y) }
        /** The same direction, 1 long; nil when there is none. */
        var unit: Point? { length > 1e-6 ? self * (1 / length) : nil }
    }

    var nose: Point?
    var eyes: [Point] = []
    var ears: [Point] = []
    var neck: Point?
    var leftShoulder: Point?
    var rightShoulder: Point?
    var root: Point?
    var leftHip: Point?
    var rightHip: Point?
    var leftKnee: Point?
    var rightKnee: Point?

    private static func middle(_ a: Point?, _ b: Point?) -> Point? {
        guard let a, let b else { return nil }
        return (a + b) * 0.5
    }

    /** The middles of the shoulders and of the hips. */
    private var top: Point? { Self.middle(leftShoulder, rightShoulder) ?? neck }
    private var bottom: Point? { Self.middle(leftHip, rightHip) ?? root }
    fileprivate var shoulders: Double { leftShoulder.flatMap { l in rightShoulder.map { (l - $0).length } } ?? 0 }
    private var hips: Double { leftHip.flatMap { l in rightHip.map { (l - $0).length } } ?? 0 }

    /**
     * From the shoulders to the hips: its direction and how long it is. A torso seen from the front or from behind is about
     * 1.4 shoulder widths or 2.2 hip widths long and as long as 1.2 thighs; a foreshortened one (someone bending towards the camera, or
     * lying) is shorter in the picture than its shoulders say, and then they count.
     */
    private var torso: (down: Point, length: Double)? {
        if let top, let bottom, let down = (bottom - top).unit {
            return (down, max((bottom - top).length, 1.1 * shoulders, 1.7 * hips))
        }
        if let top, shoulders > 0 {
            // Hips out of the picture: away from the head, else down.
            var down = Point(x: 0, y: 1)
            if let l = leftShoulder, let r = rightShoulder, let across = (l - r).unit {
                down = Point(x: -across.y, y: across.x)
                let away = nose.map { top - $0 } ?? Point(x: 0, y: 1)
                if down.x * away.x + down.y * away.y < 0 { down = down * -1 }
            }
            return (down, 1.4 * shoulders)
        }
        guard let bottom else { return nil }
        // Only the lower body is seen.
        let thighs = [(leftHip ?? bottom, leftKnee), (rightHip ?? bottom, rightKnee)].compactMap { h, k in k.map { $0 - h } }
        let length = max(2.2 * hips, 1.2 * (thighs.map(\.length).max() ?? 0))
        guard length > 0 else { return nil }
        return (thighs.reduce(Point(x: 0, y: 0), +).unit ?? Point(x: 0, y: 1), length)
    }

    /** Where the chest and the groin are, in pixels: boxes that hold them whichever way the body is turned. */
    var areas: [(part: VideoBodyPart, middle: Point, width: Double, height: Double)] {
        guard let torso else { return [] }
        let (down, l) = torso
        var out: [(part: VideoBodyPart, middle: Point, width: Double, height: Double)] = []
        if let top {
            // As wide as between the shoulders across, a third of the torso along; the box round that, turned with the body.
            let across = max(shoulders * 1.05, 0.55 * l), along = 0.4 * l
            out.append((.chest, top + down * (0.38 * l), abs(down.y) * across + abs(down.x) * along, abs(down.x) * across + abs(down.y) * along))
        }
        if let bottom {
            // From behind the hips are what there is to hide: wide enough for those too.
            let side = max(0.48 * l, 1.25 * hips)
            out.append((.groin, bottom + down * (0.17 * l), side, side))
        }
        return out
    }

    /** The parts as fractions of a [width] × [height] picture; those outside it are left out. */
    func sightings(width: Double, height: Double, sure: Double = 1) -> [VideoSighting] {
        guard width > 0, height > 0 else { return [] }
        return areas.compactMap { a in
            let r = VideoRect(x: (a.middle.x - a.width / 2) / width, y: (a.middle.y - a.height / 2) / height, w: a.width / width, h: a.height / height)
            guard r.x < 1, r.y < 1, r.x + r.w > 0, r.y + r.h > 0 else { return nil }
            return VideoSighting(part: a.part, rect: r, sure: sure)
        }
    }
}

extension VideoBody {
    /** The face as the joints of the head say; nil from behind, where only the ears are seen. */
    func face(width: Double, height: Double) -> VideoSighting? {
        guard width > 0, height > 0, let nose = nose ?? eyes.first else { return nil }
        let all = [nose] + eyes + ears
        let middle = all.reduce(Point(x: 0, y: 0), +) * (1 / Double(all.count))
        // The head is about 0.45 shoulder widths wide; the ears are that far apart when it faces us.
        let spread = all.map { ($0 - middle).length }.max() ?? 0
        let side = max(2.6 * spread, 0.55 * shoulders)
        guard side > 0 else { return nil }
        return VideoSighting(part: .face, rect: VideoRect(x: (middle.x - side / 2) / width, y: (middle.y - side * 0.45) / height,
                                                          w: side / width, h: side * 1.1 / height), sure: 0.7)
    }
}

/**
 * Joins what is seen in the frames of a clip, given in their order, into paths: one for each face or part, from a moment
 * before it is first seen until a moment after it is last seen. While something isn't seen its path goes on with what a
 * tracker says ([follow]) or stays where it was, marked as unsure, so that a cover rather hides too much than too little.
 */
struct VideoSightings {
    struct Path {
        let part: VideoBodyPart
        var points: [VideoTrackPoint]
        /** In how many frames it was seen, and when last. */
        var seen = 1
        var last: Double
        var open = true

        var box: VideoRect {
            let p = points[points.count - 1]
            return VideoRect(x: p.x - p.w / 2, y: p.y - p.h / 2, w: p.w, h: p.h)
        }
    }

    /** Seconds a path stays without its subject being seen or followed. */
    static let patience = 1.0
    /** Seconds a tracker is believed on its own. */
    static let trust = 6.0
    /** Seconds before it was first seen that something is covered already. */
    static let lead = 0.5
    /** What a point that nobody saw is worth: less than [VideoTrack.unsure]. */
    static let followed = 0.4, held = 0.1

    /** The picture's width / height: distances count in both directions alike. */
    let aspect: Double
    let from: Double
    let to: Double
    private(set) var paths: [Path] = []
    private var frames = 0

    init(aspect: Double, from: Double, to: Double) {
        self.aspect = aspect
        self.from = from
        self.to = to
    }

    /** The frame at [t] shows [found]. The paths that nothing was found for are returned: ask a tracker, then call [follow]. */
    mutating func add(_ found: [VideoSighting], at t: Double) -> [Int] {
        frames += 1
        var pairs: [(path: Int, sighting: Int, distance: Double)] = []
        for (i, p) in paths.enumerated() where p.open {
            for (k, s) in found.enumerated() where s.part == p.part {
                let b = p.box
                let size = max(b.w * aspect, b.h, s.rect.w * aspect, s.rect.h)
                let d = hypot((b.midX - s.rect.midX) * aspect, b.midY - s.rect.midY) / max(1e-6, size)
                // Between two frames it moves less than its own size; after a while unseen it may be further off.
                if d < 0.8 + 1.5 * min(1, t - p.last) { pairs.append((i, k, d)) }
            }
        }
        var taken = Set<Int>(), used = Set<Int>()
        for m in pairs.sorted(by: { $0.distance < $1.distance }) where !taken.contains(m.path) && !used.contains(m.sighting) {
            taken.insert(m.path)
            used.insert(m.sighting)
            paths[m.path].points.append(Self.point(found[m.sighting].rect, found[m.sighting].sure, t))
            paths[m.path].seen += 1
            paths[m.path].last = t
        }
        let missing = paths.indices.filter { paths[$0].open && !taken.contains($0) }
        for (k, s) in found.enumerated() where !used.contains(k) {
            var points: [VideoTrackPoint] = []
            // It was there before the first frame that shows it clearly.
            let start = max(from, t - Self.lead)
            if start < t - 0.01 { points.append(Self.point(s.rect, Self.held, start)) }
            points.append(Self.point(s.rect, s.sure, t))
            paths.append(Path(part: s.part, points: points, last: t))
        }
        return missing
    }

    /** Where a tracker says that path [i] is at [t]; nil when it has lost it. */
    mutating func follow(_ i: Int, _ rect: VideoRect?, at t: Double) {
        let unseen = t - paths[i].last
        if let rect, unseen < Self.trust {
            paths[i].points.append(Self.point(rect, Self.followed, t))
            return
        }
        // Held from the last point that anybody saw or followed.
        let since = paths[i].points.last { $0.sure > Self.held }?.t ?? paths[i].last
        if t - since > Self.patience { paths[i].open = false } else { paths[i].points.append(Self.point(paths[i].box, Self.held, t)) }
    }

    private static func point(_ r: VideoRect, _ sure: Double, _ t: Double) -> VideoTrackPoint {
        VideoTrackPoint(t: t, x: r.midX, y: r.midY, w: r.w, h: r.h, sure: sure)
    }

    /**
     * The paths as tracks of covers. Something seen in a single frame was a mistake. Paths of the same part that follow
     * one another share a track, which has nothing to cover in between, so a clip needs as many covers as there are parts
     * in the picture at once. Those that are covered longest come first.
     */
    func tracks() -> [(part: VideoBodyPart, track: VideoTrack)] {
        let gap = 0.002
        var lanes: [(part: VideoBodyPart, points: [VideoTrackPoint], shown: Double)] = []
        for p in paths.filter({ $0.seen >= min(2, frames) }).sorted(by: { $0.points[0].t < $1.points[0].t }) {
            let start = p.points[0], end = p.points[p.points.count - 1]
            var points = p.points
            if start.t > from + 0.1 { points.insert(.absent(start, at: start.t - gap), at: 0) }
            if end.t < to - 0.1 { points.append(.absent(end, at: end.t + gap)) }
            if let k = lanes.firstIndex(where: { $0.part == p.part && $0.points[$0.points.count - 1].t < points[0].t }) {
                lanes[k].points += points
                lanes[k].shown += end.t - start.t
            } else {
                lanes.append((p.part, points, end.t - start.t))
            }
        }
        return lanes.sorted { $0.shown > $1.shown }.map { l in
            var points = l.points
            // Absent from the very beginning, and to the very end.
            if points[0].isAbsent { points.insert(.absent(points[0], at: from), at: 0) }
            if let last = points.last, last.isAbsent { points.append(.absent(last, at: to)) }
            return (l.part, VideoTrack(points: VideoTrack(points: points).steadied(seconds: 0.1).points.map(\.rounded)))
        }
    }
}
