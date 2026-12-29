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

    /** Fraction of [other]'s area that lies inside [self] (0...1). */
    func coverage(of other: VideoRect) -> Double {
        let area = other.w * other.h
        guard area > 0 else { return 0 }
        let ix = max(0, min(x + w, other.x + other.w) - max(x, other.x))
        let iy = max(0, min(y + h, other.y + other.h) - max(y, other.y))
        return (ix * iy) / area
    }

    /** Whether [self] largely contains [other] (at least 85% of [other]'s area lies inside [self]). */
    func largelyContains(_ other: VideoRect) -> Bool { coverage(of: other) >= 0.85 }
}

/** A part seen in one frame: its box in fractions of the picture (y down). */
struct VideoSighting: Equatable, Sendable {
    var part: VideoBodyPart
    var rect: VideoRect
    var sure = 1.0
    /** How much of it is under fabric, 0...1 ([VideoFabric.share]); nil where nobody looked or it can't be told. */
    var fabric: Double?

    /** Appends sightings from [extra] unless an existing sighting of the same part largely contains them. */
    static func union(_ base: [VideoSighting], with extra: [VideoSighting]) -> [VideoSighting] {
        var out = base
        for s in extra where !out.contains(where: { $0.part == s.part && $0.rect.largelyContains(s.rect) }) {
            out.append(s)
        }
        return out
    }

    /**
     * Combines detected [faces] with body-pose sightings from [bodies] for [parts] at [detection].
     * Above 70%, each body entry supplies both its 0.15-threshold pose ([standard]) and its lower-threshold pose
     * ([relaxed]): [base] keeps the exact 70% boxes intact, and [all] appends relaxed boxes (and body-pose faces)
     * only when not already largely contained by an existing box of the same part.
     */
    static func combine(
        faces: [VideoSighting],
        bodies: [(standard: VideoBody, relaxed: VideoBody?)],
        width: Double,
        height: Double,
        parts: Set<VideoBodyPart>,
        detection: VideoCoverDetection
    ) -> (base: [VideoSighting], all: [VideoSighting]) {
        guard !detection.isOff else { return ([], []) }
        var base = parts.contains(.face) ? faces : []
        for b in bodies {
            for s in b.standard.sightings(width: width, height: height) where parts.contains(s.part) { base.append(s) }
            // A face turned away or half hidden, which the face detector misses.
            if parts.contains(.face), detection.useBodyFace, let face = b.standard.face(width: width, height: height),
               !base.contains(where: { $0.part == .face && $0.rect.touches(face.rect) }) {
                base.append(face)
            }
        }
        guard detection.level > VideoCoverDetection.standard else { return (base, base) }
        var extra: [VideoSighting] = []
        for b in bodies {
            if parts.contains(.face), detection.useBodyFace, let face = b.standard.face(width: width, height: height) {
                extra.append(face)
            }
            guard let relaxed = b.relaxed else { continue }
            for s in relaxed.sightings(width: width, height: height) where parts.contains(s.part) { extra.append(s) }
            if parts.contains(.face), detection.useBodyFace, let face = relaxed.face(width: width, height: height) {
                extra.append(face)
            }
        }
        return (base, union(base, with: extra))
    }
}

/** What the model of VideoFabricFinder.swift tells apart, in its order. */
enum VideoSkinKind: Int, CaseIterable, Sendable {
    case background, hair, bodySkin, faceSkin, clothes, other

    var isSkin: Bool { self == .bodySkin || self == .faceSkin }
}

/**
 * How much Auto Cover detects and covers, from 0 (nothing) through 70 (the default, unchanged from before the slider) to
 * 100 (catches more). Pure Foundation, so Windows can share the exact mapping.
 */
struct VideoCoverDetection: Equatable, Sendable {
    static let standard = 70
    static let range = 0...100

    /** Whole percentage, clamped to 0...100. */
    let level: Int

    init(_ level: Int = VideoCoverDetection.standard) {
        self.level = min(Self.range.upperBound, max(Self.range.lowerBound, level))
    }

    init(_ level: Double) { self.init(Int(level.rounded())) }

    var isOff: Bool { level <= 0 }

    /// 0 at 70, 1 at 1 (how far below the default).
    private var below: Double { level < Self.standard ? Double(Self.standard - level) / Double(Self.standard - 1) : 0 }
    /// 0 at 70, 1 at 100 (how far above the default).
    private var above: Double { level > Self.standard ? Double(level - Self.standard) / Double(Self.range.upperBound - Self.standard) : 0 }

    /** Minimum Vision face confidence (0...1). At 70 and above every face Vision finds counts. */
    var faceConfidence: Double { level >= Self.standard ? 0 : 0.95 * pow(below, 0.45) }

    /** Whether a face can also be placed from the body pose's head joints when the face detector misses it. */
    var useBodyFace: Bool { level >= 50 }

    /** Minimum Vision body-pose joint confidence (0...1). 0.15 at 70. */
    var jointConfidence: Double {
        if level == Self.standard { return 0.15 }
        return level < Self.standard ? 0.15 + 0.60 * below : 0.15 - 0.12 * above
    }

    /** Extra contrast- and shadow-lifted Vision passes unioned onto the base frame (0 at <=70, 1 at 80+, 2 at 90+). */
    var extraLooks: Int { level >= 90 ? 2 : level >= 80 ? 1 : 0 }

    /** Minimum Vision object-tracker confidence (0...1) while a part is unseen. 0.4 at 70. */
    var trackConfidence: Double {
        if level == Self.standard { return 0.4 }
        return level < Self.standard ? 0.4 + 0.45 * below : 0.4 - 0.2 * above
    }

    /** Minimum frames a sighting must appear in before becoming a cover (clamped by the clip's frames). 2 at 70. */
    var minSeen: Int {
        if level >= 90 { return 1 }
        if level >= 55 { return 2 }
        return 2 + Int((6 * Double(55 - level) / 54).rounded())
    }

    /** Seconds before a part is first seen that its cover already begins. 0.5 at 70. */
    var lead: Double {
        if level == Self.standard { return VideoSightings.lead }
        return level < Self.standard ? VideoSightings.lead * (1 - below) : VideoSightings.lead + 0.5 * above
    }

    /** Seconds a path stays held after its subject was last seen or followed. 1.0 at 70. */
    var patience: Double {
        if level == Self.standard { return VideoSightings.patience }
        return level < Self.standard ? VideoSightings.patience - 0.8 * below : VideoSightings.patience + 1.0 * above
    }

    /** Seconds an object tracker is believed on its own without a fresh detection. 6.0 at 70. */
    var trust: Double {
        if level == Self.standard { return VideoSightings.trust }
        return level < Self.standard ? VideoSightings.trust - 5.0 * below : VideoSightings.trust + 4.0 * above
    }

    /** Bare-skin-only: share of a part that must be under fabric to count as dressed. 0.6 at 70. */
    var dressed: Double {
        if level == Self.standard { return VideoFabric.dressed }
        return level < Self.standard ? VideoFabric.dressed - 0.35 * below : VideoFabric.dressed + 0.30 * above
    }

    /** Bare-skin-only: fraction of skin pixels around the part below which it counts as having no skin. 0.03 at 70. */
    var noSkin: Double {
        if level == Self.standard { return VideoFabric.noSkin }
        return level < Self.standard ? VideoFabric.noSkin + 0.15 * below : VideoFabric.noSkin - 0.025 * above
    }

    /** Bare-skin-only: seconds between two dressed moments bridged as dressed. 3.0 at 70. */
    var fabricGap: Double {
        if level == Self.standard { return VideoFabric.gap }
        return level < Self.standard ? VideoFabric.gap + 2.0 * below : VideoFabric.gap - 1.5 * above
    }

    /** Bare-skin-only: shortest dressed stretch (seconds) allowed to uncover. 1.0 at 70. */
    var fabricLeast: Double {
        if level == Self.standard { return VideoFabric.least }
        return level < Self.standard ? VideoFabric.least - 0.6 * below : VideoFabric.least + 1.0 * above
    }
}

/** How much of a part was under fabric at one moment. */
struct VideoFabric: Equatable, Sendable {
    var t: Double
    var share: Double

    /** From here on the part is dressed. Less may be a low neckline, or half of it bare. */
    static let dressed = 0.6
    /** Fraction of skin pixels around the part below which it counts as having no skin at the default level. */
    static let noSkin = 0.03
    /** Seconds between two moments that are both dressed for which it is taken to be dressed in between. */
    static let gap = 3.0
    /** The shortest time a cover is left out for, so that it doesn't flicker. */
    static let least = 1.0

    /**
     * The share of a part that is under fabric, 1 when nothing bare is there at all; nil when it can't be told. [middle] and
     * [around] are places in its middle and all over it and a little past, each with what every look at the picture made of it.
     * One look that sees skin is enough: close up the model takes white clothes before a white wall for the wall, in the dark
     * skin for nothing. [seen] says that a body was found here; else a tracker was only believed to follow one.
     */
    static func share(middle: [[VideoSkinKind]], around: [[VideoSkinKind]], seen: Bool,
                      detection: VideoCoverDetection = VideoCoverDetection()) -> Double? {
        guard !middle.isEmpty, !around.isEmpty else { return nil }
        func isSkin(_ p: [VideoSkinKind]) -> Bool { p.contains(where: \.isSkin) }
        let noSkin = Double(around.filter(isSkin).count) < detection.noSkin * Double(around.count)
        let body = middle.filter { $0.contains { $0 != .background } }
        // Mostly wall: whoever was here has gone, or the model misses somebody.
        guard Double(body.count) >= 0.4 * Double(middle.count) else { return seen || !noSkin ? nil : 1 }
        if noSkin { return 1 }
        let fabric = body.filter { p in !isSkin(p) && p.contains { $0 == .clothes || $0 == .other } }
        return Double(fabric.count) / Double(body.count)
    }
}

/** Something found in a clip: its path, and where anybody looked, how far it is dressed. */
struct VideoFound: Sendable {
    var part: VideoBodyPart
    var track: VideoTrack
    var fabric: [VideoFabric] = []

    /**
     * The path only where the part is bare, or may be: it has nothing to cover while everything that was seen of it was
     * fabric. nil when it is dressed all along.
     */
    var bare: VideoTrack? { bare(detection: VideoCoverDetection()) }

    func bare(detection: VideoCoverDetection) -> VideoTrack? {
        guard !detection.isOff else { return nil }
        guard part != .face else { return track }
        var points: [VideoTrackPoint] = []
        let moment = 0.002
        for stretch in track.points.split(whereSeparator: \.isAbsent) {
            let a = stretch[stretch.startIndex].t, b = stretch[stretch.endIndex - 1].t
            let spans = dressed(from: a, to: b, detection: detection)
            func isBare(_ t: Double) -> Bool { !spans.contains { $0.from <= t && t <= $0.to } }
            var own = stretch.filter { isBare($0.t) }
            for s in spans {
                if s.from > a, var p = track.at(s.from) {
                    p.t = s.from - moment
                    own.append(p)
                    own.append(.absent(p, at: s.from))
                }
                if s.to < b, var p = track.at(s.to) {
                    own.append(.absent(p, at: s.to))
                    p.t = s.to + moment
                    own.append(p)
                }
            }
            guard own.contains(where: { !$0.isAbsent }) else { continue }
            own.sort { $0.t < $1.t }
            // Nothing before and after it, whatever was cut off.
            if own[0].t > track.points[0].t { own.insert(.absent(own[0], at: own[0].t - moment), at: 0) }
            if let last = own.last, last.t < track.points[track.points.count - 1].t { own.append(.absent(last, at: last.t + moment)) }
            points += own
        }
        guard let first = points.first, let last = points.last else { return nil }
        // Known to have nothing to cover from the very beginning, and to the very end.
        if first.t > track.points[0].t { points.insert(.absent(first, at: track.points[0].t), at: 0) }
        let end = track.points[track.points.count - 1].t
        if last.t < end { points.append(.absent(last, at: end)) }
        return VideoTrack(points: points)
    }

    /** When the part is dressed between [a] and [b], where it is in the picture without a break. */
    private func dressed(from a: Double, to b: Double, detection: VideoCoverDetection) -> [(from: Double, to: Double)] {
        let looks = fabric.filter { $0.t >= a - 0.01 && $0.t <= b + 0.01 }.sorted { $0.t < $1.t }
        var spans: [(from: Double, to: Double)] = []
        var before: VideoFabric?
        for l in looks {
            defer { before = l }
            guard l.share >= detection.dressed else { continue }
            if let p = before, p.share >= detection.dressed, l.t - p.t <= detection.fabricGap {
                spans[spans.count - 1].to = l.t
            } else {
                spans.append((l.t, l.t))
            }
        }
        // To its ends, if nothing else was seen there: a path starts before it was first seen and stays a while.
        if let first = looks.first, first.share >= detection.dressed, first.t - a <= detection.fabricGap { spans[0].from = a }
        if let last = looks.last, last.share >= detection.dressed, b - last.t <= detection.fabricGap { spans[spans.count - 1].to = b }
        return spans.filter { ($0.from <= a && $0.to >= b) || $0.to - $0.from >= detection.fabricLeast }
    }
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
        var fabric: [VideoFabric] = []
        /** True for the 70%-baseline path built alongside levels above 70% so higher levels never cover less. */
        var isStandard = false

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
    let detection: VideoCoverDetection
    private(set) var paths: [Path] = []
    private var frames = 0
    private var hasStandard: Bool { detection.level > VideoCoverDetection.standard }

    init(aspect: Double, from: Double, to: Double, detection: VideoCoverDetection = VideoCoverDetection()) {
        self.aspect = aspect
        self.from = from
        self.to = to
        self.detection = detection
    }

    /**
     * The frame at [t] shows [found] (and, above 70%, [base] for the 70% sightings alone; defaults to [found]).
     * The paths that nothing was found for are returned: ask a tracker, then call [follow].
     */
    mutating func add(_ found: [VideoSighting], base: [VideoSighting]? = nil, at t: Double) -> [Int] {
        frames += 1
        var missing = add(found, at: t, standard: false)
        if hasStandard {
            missing += add(base ?? found, at: t, standard: true)
        }
        return missing
    }

    private mutating func add(_ found: [VideoSighting], at t: Double, standard: Bool) -> [Int] {
        let det = standard ? VideoCoverDetection() : detection
        var pairs: [(path: Int, sighting: Int, distance: Double)] = []
        for (i, p) in paths.enumerated() where p.open && p.isStandard == standard {
            let since = p.points.last { $0.sure > Self.held }?.t ?? p.last
            let extendedHold = !standard && hasStandard && t - since > Self.patience
            for (k, s) in found.enumerated() where s.part == p.part {
                let b = p.box
                // A path kept open only by longer patience above 70% must not swallow a subject reappearing elsewhere,
                // or the new place would lose its lead-in.
                if extendedHold && !b.largelyContains(s.rect) { continue }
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
            if let f = found[m.sighting].fabric { paths[m.path].fabric.append(VideoFabric(t: t, share: f)) }
        }
        let missing = paths.indices.filter { paths[$0].open && paths[$0].isStandard == standard && !taken.contains($0) }
        for (k, s) in found.enumerated() where !used.contains(k) {
            var points: [VideoTrackPoint] = []
            // It was there before the first frame that shows it clearly.
            let start = max(from, t - det.lead)
            if start < t - 0.01 { points.append(Self.point(s.rect, Self.held, start)) }
            points.append(Self.point(s.rect, s.sure, t))
            paths.append(Path(part: s.part, points: points, last: t,
                              fabric: s.fabric.map { [VideoFabric(t: t, share: $0)] } ?? [], isStandard: standard))
        }
        return missing
    }

    /** Where a tracker says that path [i] is at [t]; nil when it has lost it. [fabric]: how far what is there is dressed. */
    mutating func follow(_ i: Int, _ rect: VideoRect?, fabric: Double? = nil, at t: Double) {
        let det = paths[i].isStandard ? VideoCoverDetection() : detection
        if let fabric { paths[i].fabric.append(VideoFabric(t: t, share: fabric)) }
        let unseen = t - paths[i].last
        if let rect, unseen < det.trust {
            paths[i].points.append(Self.point(rect, Self.followed, t))
            return
        }
        // Held from the last point that anybody saw or followed.
        let since = paths[i].points.last { $0.sure > Self.held }?.t ?? paths[i].last
        if t - since > det.patience { paths[i].open = false } else { paths[i].points.append(Self.point(paths[i].box, Self.held, t)) }
    }

    private static func point(_ r: VideoRect, _ sure: Double, _ t: Double) -> VideoTrackPoint {
        VideoTrackPoint(t: t, x: r.midX, y: r.midY, w: r.w, h: r.h, sure: sure)
    }

    /**
     * The paths as tracks of covers. Something seen in a single frame was a mistake. Paths of the same part that follow
     * one another share a track, which has nothing to cover in between, so a clip needs as many covers as there are parts
     * in the picture at once. Those that are covered longest come first.
     */
    func tracks() -> [VideoFound] {
        guard !detection.isOff else { return [] }
        let main = buildTracks(paths.filter { !$0.isStandard }, detection: detection)
        guard hasStandard else { return main }
        let base = buildTracks(paths.filter { $0.isStandard }, detection: VideoCoverDetection())
        return Self.unite(main, with: base, detection: detection)
    }

    private func buildTracks(_ source: [Path], detection det: VideoCoverDetection) -> [VideoFound] {
        let gap = 0.002
        var lanes: [(part: VideoBodyPart, points: [VideoTrackPoint], shown: Double, fabric: [VideoFabric])] = []
        for p in source.filter({ $0.seen >= min(det.minSeen, frames) }).sorted(by: { $0.points[0].t < $1.points[0].t }) {
            let start = p.points[0], end = p.points[p.points.count - 1]
            var points = p.points
            if start.t > from + 0.1 { points.insert(.absent(start, at: start.t - gap), at: 0) }
            if end.t < to - 0.1 { points.append(.absent(end, at: end.t + gap)) }
            if let k = lanes.firstIndex(where: { $0.part == p.part && $0.points[$0.points.count - 1].t < points[0].t }) {
                lanes[k].points += points
                lanes[k].shown += end.t - start.t
                lanes[k].fabric += p.fabric
            } else {
                lanes.append((p.part, points, end.t - start.t, p.fabric))
            }
        }
        return lanes.sorted { $0.shown > $1.shown }.map { l in
            var points = l.points
            // Absent from the very beginning, and to the very end.
            if points[0].isAbsent { points.insert(.absent(points[0], at: from), at: 0) }
            if let last = points.last, last.isAbsent { points.append(.absent(last, at: to)) }
            return VideoFound(part: l.part, track: VideoTrack(points: VideoTrack(points: points).steadied(seconds: 0.1).points.map(\.rounded)), fabric: l.fabric)
        }
    }

    /** Keeps every [main] track and adds any 70%-baseline track from [base] that isn't already completely covered by [main]. */
    private static func unite(_ main: [VideoFound], with base: [VideoFound], detection: VideoCoverDetection) -> [VideoFound] {
        var out = main
        for b in base {
            // With fabric seen, a peer counts only as far as "Bare skin only" would keep it.
            let peers = main.filter { $0.part == b.part }.compactMap { b.fabric.isEmpty ? $0.track : $0.bare(detection: detection) }
            func covered(_ p: VideoTrackPoint) -> Bool {
                peers.contains { m in
                    guard let q = m.at(p.t), !q.isAbsent else { return false }
                    return q.sure >= min(p.sure, VideoTrack.unsure) && q.box.largelyContains(p.box)
                }
            }
            let turns = peers.flatMap { $0.points.map(\.t) }.sorted()
            var fullyCovered = true
            outer: for s in b.track.stretches {
                for point in s {
                    // Read as the peers are: between points the lower certainty of the two counts.
                    if !covered(b.track.at(point.t) ?? point) {
                        fullyCovered = false
                        break outer
                    }
                }
                for (a, c) in zip(s, s.dropFirst()) {
                    let midT = 0.5 * (a.t + c.t)
                    if let mid = b.track.at(midT), !mid.isAbsent, !covered(mid) {
                        fullyCovered = false
                        break outer
                    }
                    for t in turns where t > a.t && t < c.t {
                        if let q = b.track.at(t), !q.isAbsent, !covered(q) {
                            fullyCovered = false
                            break outer
                        }
                    }
                }
            }
            if !fullyCovered { out.append(b) }
        }
        return out
    }
}
