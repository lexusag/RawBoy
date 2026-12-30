import Foundation

// What hides a face, a body part or a sign in a clip, and follows it. Pure: how a cover is drawn is VideoCoverLooks.swift's
// and VideoGradeRenderer's part, how things are found and followed VideoAnalysis.swift's.

enum VideoCoverKind: String, Codable, CaseIterable, Sendable {
    case blur, leak, flare

    var label: String {
        switch self {
        case .blur: "Lens blur"
        case .leak: "Light leak"
        case .flare: "Lens flare"
        }
    }

    /** Edge softness a cover starts with, as Pro's Censor has it. */
    var softness: Double { self == .blur ? 50 : 30 }
}

/** The light leak of a cover, in the Censor's terms: type and palette are `FilmLeakType`'s and `FilmPalette`'s names. */
struct VideoCoverLeak: Codable, Equatable, Sendable {
    var type = "streak"
    var palette = "warm"
    var seed = 0.5
    /** Degrees, clockwise: where a beam points. */
    var angle = -15.0
    var brightness = 100.0
    var softness = 50.0
    var texture = 15.0

    init() {}

    private enum CodingKeys: String, CodingKey { case type, palette, seed, angle, brightness, softness, texture }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        type = c.value(.type, type)
        palette = c.value(.palette, palette)
        seed = c.value(.seed, seed)
        angle = c.value(.angle, angle)
        brightness = c.value(.brightness, brightness)
        softness = c.value(.softness, softness)
        texture = c.value(.texture, texture)
    }
}

/** The lens flare of a cover: type is a `FlareType`'s name. */
struct VideoCoverFlare: Codable, Equatable, Sendable {
    var type = "ball"
    var seed = 0.5
    var angle = 0.0
    var brightness = 60.0
    var softness = 25.0
    var hue = 30.0
    /** How far the flare's own colours go to [hue], 0...100. */
    var tint = 0.0

    init() {}

    private enum CodingKeys: String, CodingKey { case type, seed, angle, brightness, softness, hue, tint }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        type = c.value(.type, type)
        seed = c.value(.seed, seed)
        angle = c.value(.angle, angle)
        brightness = c.value(.brightness, brightness)
        softness = c.value(.softness, softness)
        hue = c.value(.hue, hue)
        tint = c.value(.tint, tint)
    }
}

/**
 * What the person set by hand at one moment: how far the cover is moved from where it was found, and how many times as large
 * it is. It holds for that moment and fades out on both sides.
 */
struct VideoCoverChange: Codable, Equatable, Sendable {
    /** Source time. */
    var t: Double
    var dx = 0.0
    var dy = 0.0
    var scale = 1.0
    /** Source seconds until nothing of it is left. */
    var reach = VideoCoverChange.seconds

    /** Seconds of the video, not of the file, that a change takes to fade. */
    static let seconds = 1.5
}

/**
 * Hides a tracked part of a clip with one of the looks of Pro's Censor. Whatever the look, the picture under it is averaged
 * away first over a good part of the cover's own size, so a light never lets the original through. [size] scales the tracked
 * box. The settings of every look are kept, so trying another one loses nothing.
 */
struct VideoCover: Codable, Equatable, Identifiable, Sendable {
    /** Covers drawn on a clip's picture at once. The clip can have any number of them. */
    static let most = 16
    static let sizes = 0.5...4.0
    /** The range of [blur], fractions of the picture's long side (Censor's Effect size). */
    static let blurs = 0.006...0.08

    var id = UUID()
    var kind: VideoCoverKind = .blur
    var track: VideoTrack
    var size: Double = 1.4
    /** What the person changed by hand here and there, in the order of time. [track] stays as it was found. */
    var changes: [VideoCoverChange] = []
    /** What it was put on by itself, nil when it was picked by hand. */
    var found: VideoBodyPart?
    /** True when the person asked for this cover with Find on one clip; Auto Cover skips it. */
    var own = false
    /** 0...100, how far it fades out past its outline; nil = as the kind has it. What is inside stays covered. */
    var edge: Double?
    /** Lens blur: how strong, and the iris's blades (0 = round). */
    var blur = 0.022
    var blades = 0
    var leak = VideoCoverLeak()
    var flare = VideoCoverFlare()

    init(kind: VideoCoverKind, track: VideoTrack) {
        self.kind = kind
        self.track = track
    }

    var softness: Double { edge ?? kind.softness }

    /** The moment it first has something to cover. */
    var firstSeen: Double { track.points.first { !$0.isAbsent }?.t ?? 0 }

    /** The same look as [other]'s; what it covers and how large stay. */
    mutating func takeLook(of other: VideoCover) {
        kind = other.kind
        edge = other.edge
        blur = other.blur
        blades = other.blades
        leak = other.leak
        flare = other.flare
    }

    /** Whether it has [other]'s look, whichever way its light points. */
    func looks(like other: VideoCover) -> Bool {
        var a = self
        a.takeLook(of: other)
        a.leak.angle = leak.angle
        a.flare.angle = flare.angle
        return a == self
    }

    /**
     * Whether this automatic cover was changed by hand: moved or resized on the picture ([changes]), given another
     * overall size than [found]'s default, or given a look different from [autoLook] (when provided).
     */
    func isHandChanged(autoLook: VideoCover? = nil) -> Bool {
        if !changes.isEmpty { return true }
        if let part = found, abs(size - part.coverSize) > 1e-6 { return true }
        if let autoLook, !looks(like: autoLook) { return true }
        return false
    }

    /** The cover in the picture turned by [turns] clockwise quarter turns: its light turns with it. */
    func turned(_ turns: Int) -> VideoCover {
        var c = self
        c.track = track.turned(turns)
        for _ in 0..<(((turns % 4) + 4) % 4) { for i in c.changes.indices { (c.changes[i].dx, c.changes[i].dy) = (-c.changes[i].dy, c.changes[i].dx) } }
        c.leak.angle = Self.angle(leak.angle + 90 * Double(turns))
        c.flare.angle = Self.angle(flare.angle + 90 * Double(turns))
        return c
    }

    var mirrored: VideoCover {
        var c = self
        c.track = track.mirrored
        for i in c.changes.indices { c.changes[i].dx = -c.changes[i].dx }
        c.leak.angle = Self.angle(180 - leak.angle)
        c.flare.angle = Self.angle(180 - flare.angle)
        return c
    }

    /** Degrees between -180 and 180. */
    private static func angle(_ a: Double) -> Double {
        let d = (a + 180).truncatingRemainder(dividingBy: 360)
        return (d < 0 ? d + 360 : d) - 180
    }

    private enum CodingKeys: String, CodingKey { case id, kind, track, size, changes, found, own, edge, blur, blades, leak, flare }
    /** What covers had before they had looks of their own. */
    private enum OldKeys: String, CodingKey { case seed }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, UUID())
        kind = c.value(.kind, .blur)
        track = c.value(.track, VideoTrack(points: []))
        size = c.value(.size, 1.4)
        changes = c.value(.changes, [])
        found = c.value(.found, nil)
        own = c.value(.own, false)
        edge = c.value(.edge, nil)
        blur = c.value(.blur, 0.022)
        blades = c.value(.blades, 0)
        leak = c.value(.leak, VideoCoverLeak())
        flare = c.value(.flare, VideoCoverFlare())
        if let old = try? decoder.container(keyedBy: OldKeys.self).decode(Int.self, forKey: .seed) {
            leak.seed = Double(abs(old) % 1000) / 1000
            flare.seed = leak.seed
        }
    }

    /**
     * How much larger the cover is where the tracker says [sure]: a third where it may have lost what it follows, growing to
     * that gradually, so that a light doesn't jump.
     */
    static func margin(sure: Double) -> Double {
        let t = min(1, max(0, (0.65 - sure) / (0.65 - VideoTrack.unsure)))
        return 1 + 0.35 * t
    }
}

// MARK: Changes by hand

extension VideoCover {
    /**
     * What the changes come to at source time [t]. Each holds in full at its own moment, whatever the others are: one fades
     * out by the next at the latest. [weight] is how much of it is the person's.
     */
    func change(at t: Double) -> (dx: Double, dy: Double, scale: Double, weight: Double) {
        var dx = 0.0, dy = 0.0, scale = 0.0, weight = 0.0
        for (i, c) in changes.enumerated() {
            var reach = max(0.05, c.reach)
            if t < c.t, i > 0 { reach = min(reach, c.t - changes[i - 1].t) }
            if t > c.t, i + 1 < changes.count { reach = min(reach, changes[i + 1].t - c.t) }
            let d = abs(t - c.t) / max(1e-6, reach)
            guard d < 1 else { continue }
            let w = 1 - d * d * (3 - 2 * d)
            dx += w * c.dx
            dy += w * c.dy
            scale += w * log(max(1e-3, c.scale))
            weight += w
        }
        return (dx, dy, exp(scale), min(1, weight))
    }

    /** The box it covers at source time [t], before [size]: where it was found, with what was changed by hand. */
    func at(_ t: Double) -> VideoTrackPoint? { track.at(t).map(changed) }

    /** The path with the changes in it. */
    var path: VideoTrack { changes.isEmpty ? track : VideoTrack(points: track.points.map(changed)) }

    private func changed(_ p: VideoTrackPoint) -> VideoTrackPoint {
        guard !p.isAbsent, !changes.isEmpty else { return p }
        let c = change(at: p.t)
        guard c.weight > 0 else { return p }
        var q = p
        q.x = min(1, max(0, p.x + c.dx))
        q.y = min(1, max(0, p.y + c.dy))
        q.w *= c.scale
        q.h *= c.scale
        // What the person has set by hand is certain.
        if c.weight > 0.7 { q.sure = 1 }
        return q
    }

    /** Moves the cover by [dx], [dy] and makes it [scale] times as large at source time [t], going back in [reach] seconds either way. */
    mutating func change(at t: Double, dx: Double = 0, dy: Double = 0, scale: Double = 1, reach: Double = VideoCoverChange.seconds) {
        guard let found = track.at(t), !found.isAbsent else { return }
        let was = change(at: t)
        // Not off the picture, or the way back would be longer than what is seen.
        let x = min(1, max(0, found.x + was.dx + dx)) - found.x, y = min(1, max(0, found.y + was.dy + dy)) - found.y
        let whole = min(Self.sizes.upperBound, max(Self.sizes.lowerBound, size * was.scale * scale))
        // The same frame, or as good as: one change.
        changes.removeAll { abs($0.t - t) < 0.05 }
        changes.append(VideoCoverChange(t: t, dx: x, dy: y, scale: whole / max(1e-3, size), reach: reach))
        changes.sort { $0.t < $1.t }
    }

    /** Takes back what was changed by hand round source time [t]. */
    mutating func unchange(at t: Double) { changes.removeAll { abs($0.t - t) < $0.reach } }
}

/** What a clip was looked through for, and which part of its file (seconds). What was found is among the clip's covers. */
struct VideoCoverSearch: Codable, Equatable, Sendable {
    var parts: [VideoBodyPart]
    var from: Double
    var to: Double
    /** Private parts were left uncovered where they are dressed. */
    var bareOnly = false
    /** Detection level (0...100) the search ran at; missing in older projects reads as 70. */
    var detection = VideoCoverDetection.standard
    /** Which way of telling that did it. */
    var way = VideoCoverSearch.way

    /**
     * 1: a single close look; took white clothes for bare, and what a tracker had lost too. 2: a clip could have eight covers,
     * and what was found beyond those was left open. 3: turning a mirrored clip turned its covers the other way.
     */
    static let way = 4

    init(parts: [VideoBodyPart], from: Double, to: Double, bareOnly: Bool = false, detection: Int = VideoCoverDetection.standard) {
        (self.parts, self.from, self.to, self.bareOnly, self.detection) = (parts, from, to, bareOnly, VideoCoverDetection(detection).level)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        parts = try c.decode([VideoBodyPart].self, forKey: .parts)
        from = try c.decode(Double.self, forKey: .from)
        to = try c.decode(Double.self, forKey: .to)
        bareOnly = c.value(.bareOnly, false)
        detection = VideoCoverDetection(c.value(.detection, VideoCoverDetection.standard)).level
        way = c.value(.way, 1)
    }

    /** What it says about [parts], when private parts are wanted only where they are bare, or not, at [detection]. */
    func known(bareOnly: Bool, detection: Int = VideoCoverDetection.standard) -> Set<VideoBodyPart> {
        guard self.detection == VideoCoverDetection(detection).level else { return [] }
        return Set(parts.filter { $0 == .face || (self.bareOnly == bareOnly && (!bareOnly || way >= 2)) })
    }
}

/** Auto Cover: every clip is looked through for [search] by itself, and what is found gets [look]. */
struct VideoAutoCover: Codable, Equatable, Sendable {
    static let searches: [VideoBodySearch] = [.intimate, .faces, .both]

    var search: VideoBodySearch
    /** The look of all of them; what else a cover has means nothing here. */
    var look: VideoCover
    /** Private parts aren't covered where they are dressed. */
    var bareOnly = false
    /** How much it detects and covers, 0...100 (70 = default, 0 = nothing covered). */
    var detection = VideoCoverDetection.standard

    init(search: VideoBodySearch, look: VideoCover, bareOnly: Bool = false, detection: Int = VideoCoverDetection.standard) {
        (self.search, self.look, self.bareOnly, self.detection) = (search, look, bareOnly, VideoCoverDetection(detection).level)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        search = try c.decode(VideoBodySearch.self, forKey: .search)
        look = try c.decode(VideoCover.self, forKey: .look)
        bareOnly = c.value(.bareOnly, false)
        detection = VideoCoverDetection(c.value(.detection, VideoCoverDetection.standard)).level
    }
}

extension VideoClip {
    /** Whether an earlier version may have left something open: a clip could have eight covers then. */
    private var wasCutShort: Bool { covers.count >= 8 && (searched?.way ?? VideoCoverSearch.way) < 3 }

    /** Whether an earlier version may have turned the covers away from what they hide. */
    private var mayBeMisplaced: Bool { (flip || turns % 4 != 0) && (searched?.way ?? VideoCoverSearch.way) < 4 }

    /** Whether it shows the same file the same way round as [other], so that places in one are places in the other. */
    func hasPicture(of other: VideoClip) -> Bool { path == other.path && turns == other.turns && flip == other.flip }

    /**
     * Source span `[from, to]` that every cover on this clip tracks or was searched over, clamped to the file's
     * duration; nil when the clip is a photo, a freeze frame or has no covers. Shared by beat alignment and assistant
     * cover-integrity checks.
     */
    func coveredSourceSpan() -> (from: Double, to: Double)? {
        let limit = sourceDuration > 0 ? sourceDuration : max(sourceOut, sourceIn)
        guard !isPhoto, hold == nil, !covers.isEmpty else { return nil }
        var lo = 0.0
        var hi = limit
        for c in covers {
            let searchedSpan: (Double, Double)? = (!c.own ? c.found : nil).flatMap { part in
                guard let s = searched, s.parts.contains(part) else { return nil }
                return (s.from, s.to)
            }
            let trackedSpan: (Double, Double)? = {
                guard let first = c.track.points.first, let last = c.track.points.last, last.t > first.t + 1e-6 else { return nil }
                return (first.t, last.t)
            }()
            let span: (Double, Double)
            switch (trackedSpan, searchedSpan) {
            case let (t?, s?): span = (max(t.0, s.0), min(t.1, s.1))
            case let (t?, nil): span = t
            case let (nil, s?): span = s
            case (nil, nil): span = (sourceIn, sourceOut)
            }
            lo = max(lo, span.0)
            hi = min(hi, span.1)
        }
        return (max(0, lo), min(limit, hi))
    }

    /** Which of [parts] the shown part of the clip has yet to be looked through for at [detection]. */
    func unsearched(_ parts: Set<VideoBodyPart>, bareOnly: Bool = false, detection: Int = VideoCoverDetection.standard) -> Set<VideoBodyPart> {
        guard !VideoCoverDetection(detection).isOff else { return [] }
        guard let s = searched else { return parts }
        if wasCutShort || mayBeMisplaced { return parts }
        // A hundredth of a second: times in files are rounded.
        let whole = isPhoto || (s.from <= sourceIn + 0.01 && (hold != nil ? sourceIn : sourceOut) <= s.to + 0.01)
        return whole ? parts.subtracting(s.known(bareOnly: bareOnly, detection: detection)) : parts
    }

    /**
     * Puts [new], what a search for [parts] between [from] and [to] at [detection] found, in place of what an earlier one had
     * found. A cover that is still about the same thing keeps its look, its size and what was changed by hand.
     * When [automatic] is true (Auto Cover), covers made by Find ([VideoCover.own]) are left alone, and an unmatched
     * hand-changed cover stays only when the detection level differs from the previous search or the part was cleared at 0%
     * (never when the earlier search was cut short or misplaced).
     */
    mutating func cover(_ new: [VideoCover], parts: Set<VideoBodyPart>, from: Double, to: Double, bareOnly: Bool = false,
                        detection: Int = VideoCoverDetection.standard, autoLook: VideoCover? = nil, automatic: Bool = true) {
        let level = VideoCoverDetection(detection).level
        func isOld(_ c: VideoCover) -> Bool { (!automatic || !c.own) && (c.found.map(parts.contains) ?? false) }
        let cut = wasCutShort || mayBeMisplaced
        var old = covers.filter(isOld)
        covers.removeAll(where: isOld)
        let made = new.map { c in
            guard let k = old.firstIndex(where: { $0.found == c.found && $0.track.meets(c.track) }) else { return c }
            var c = c
            let was = old.remove(at: k)
            c.id = was.id
            c.size = was.size
            c.changes = was.changes
            c.takeLook(of: was)
            return c
        }
        let keepUnmatched: (VideoCover) -> Bool = { c in
            guard automatic, !cut, let part = c.found, let s = searched else { return false }
            guard s.detection != level || !s.parts.contains(part) else { return false }
            return c.isHandChanged(autoLook: autoLook)
        }
        // What Find already covers just so is not covered a second time.
        let fresh = made.filter { n in
            !covers.contains { $0.own && $0.found == n.found && $0.changes.isEmpty && $0.size >= n.size && $0.track == n.track }
        }
        covers += old.filter(keepUnmatched) + fresh
        // A search for faces says nothing about whether private parts were left out where they are dressed.
        let bare = parts == [.face] ? searched?.bareOnly ?? bareOnly : bareOnly
        let before = searched.map { !cut && $0.from <= from + 0.01 && $0.to >= to - 0.01 ? $0.known(bareOnly: bare, detection: level) : [] } ?? []
        searched = VideoCoverSearch(parts: VideoBodyPart.allCases.filter(before.union(parts).contains), from: from, to: to, bareOnly: bare, detection: level)
    }

    /**
     * Adds only those covers from [candidates] that aren't already covered at least as well by existing covers on this clip.
     * Leaves every existing cover untouched field by field, marks added covers `own = true` so Auto Cover never removes or
     * replaces them, and leaves `searched` unchanged so it never claims more was searched or stops Auto Cover from looking later.
     * Returns the covers that were added.
     */
    @discardableResult
    mutating func addCovers(_ candidates: [VideoCover]) -> [VideoCover] {
        var added: [VideoCover] = []
        for raw in candidates {
            var candidate = raw
            candidate.own = true
            let presentPoints = candidate.track.points.filter { !$0.isAbsent }
            guard !presentPoints.isEmpty else { continue }
            guard !Self.isCoveredAtLeastAsWell(candidate, by: covers) else { continue }
            covers.append(candidate)
            added.append(candidate)
        }
        return added
    }

    /**
     * True iff at every present moment of [candidate] (including any time where an existing cover changes or appears/disappears
     * inside [candidate]'s stretches), some existing cover's drawn ellipse (with its size, sure margin and hand changes)
     * covers at least 90% of [candidate]'s drawn ellipse.
     */
    private static func isCoveredAtLeastAsWell(_ candidate: VideoCover, by existing: [VideoCover]) -> Bool {
        guard !existing.isEmpty else { return false }
        let stretches = candidate.track.stretches
        guard !stretches.isEmpty else { return false }

        // Gather times where existing covers may move, appear, disappear or change size inside candidate's stretches.
        var extraTimes: [Double] = []
        for e in existing {
            for pt in e.track.points { extraTimes.append(pt.t) }
            for ch in e.changes { extraTimes.append(ch.t) }
        }
        extraTimes.sort()

        func ellipse(_ p: VideoTrackPoint, size: Double) -> (x: Double, y: Double, rx: Double, ry: Double) {
            let k = size * VideoCover.margin(sure: p.sure) * 0.5
            return (p.x, p.y, p.w * k, p.h * k)
        }

        func coversPoint(_ q: VideoTrackPoint) -> Bool {
            let c = ellipse(q, size: candidate.size)
            guard c.rx > 1e-6, c.ry > 1e-6 else { return true }
            return existing.contains { e in
                guard let ep = e.at(q.t), !ep.isAbsent else { return false }
                let ex = ellipse(ep, size: e.size)
                guard ex.rx > 1e-6, ex.ry > 1e-6 else { return false }
                var inside = 0
                for s in Self.unitDiscSpots {
                    let dx = (c.x + s.x * c.rx - ex.x) / ex.rx
                    let dy = (c.y + s.y * c.ry - ex.y) / ex.ry
                    if dx * dx + dy * dy <= 1.0 + 1e-6 { inside += 1 }
                }
                return Double(inside) >= VideoCoverPath.hidden * Double(Self.unitDiscSpots.count)
            }
        }

        for stretch in stretches {
            guard let first = stretch.first, let last = stretch.last else { continue }
            for pt in stretch {
                if !coversPoint(pt) { return false }
            }
            if last.t > first.t + 1e-6 {
                for t in extraTimes where t > first.t + 1e-6 && t < last.t - 1e-6 {
                    if let q = candidate.track.at(t), !q.isAbsent, !coversPoint(q) { return false }
                }
            }
        }
        return true
    }

    /** Spots spread evenly over the unit disc (matches `VideoCoverPath`'s coverage check). */
    private static let unitDiscSpots: [(x: Double, y: Double)] = (0..<60).map { i in
        let r = ((Double(i) + 0.5) / 60).squareRoot(), a = Double(i) * 2.399963
        return (r * cos(a), r * sin(a))
    }

    /** Whether the clip still holds untouched automatic covers for [parts]. */
    func hasUntouchedAutoCovers(_ parts: Set<VideoBodyPart>, autoLook: VideoCover? = nil) -> Bool {
        covers.contains { !$0.own && ($0.found.map(parts.contains) ?? false) && !$0.isHandChanged(autoLook: autoLook) }
    }

    /** Removes untouched automatic covers for [parts] while keeping Find covers and covers made or changed by hand. */
    mutating func clearAutoCovers(_ parts: Set<VideoBodyPart>, autoLook: VideoCover? = nil) {
        covers.removeAll { !$0.own && ($0.found.map(parts.contains) ?? false) && !$0.isHandChanged(autoLook: autoLook) }
        if var s = searched {
            s.parts.removeAll(where: parts.contains)
            searched = s
        } else if covers.contains(where: { !$0.own && ($0.found.map(parts.contains) ?? false) }) {
            searched = VideoCoverSearch(parts: [], from: sourceIn, to: sourceOut, detection: 0)
        }
    }

    /** Takes away the automatic covers that were found for [parts], as if nobody had looked; Find covers stay. */
    mutating func uncover(_ parts: Set<VideoBodyPart>) {
        covers.removeAll { !$0.own && ($0.found.map(parts.contains) ?? false) }
        searched?.parts.removeAll(where: parts.contains)
    }
}

extension VideoTrack {
    /** Whether both are in the same place at some moment. */
    func meets(_ other: VideoTrack) -> Bool {
        points.contains { p in
            guard !p.isAbsent, let o = other.at(p.t), !o.isAbsent else { return false }
            return p.box.touches(o.box)
        }
    }
}

extension VideoTrack {
    /** Whether it is there more than once, with nothing to cover in between. */
    var isBroken: Bool { zip(points, points.dropFirst()).filter { !$0.isAbsent && $1.isAbsent }.count + (points.last.map { $0.isAbsent ? 0 : 1 } ?? 0) > 1 }

    /** The path without the stretch round source time [t], from where it comes to where it goes. */
    func without(stretchAt t: Double) -> VideoTrack {
        guard let i = points.lastIndex(where: { $0.t <= t }) ?? points.indices.first, !points[i].isAbsent else { return self }
        var a = i, b = i
        while a > 0, !points[a - 1].isAbsent { a -= 1 }
        while b + 1 < points.count, !points[b + 1].isAbsent { b += 1 }
        var out = points
        out.replaceSubrange(a...b, with: [.absent(points[a], at: points[a].t)] + (b > a ? [.absent(points[b], at: points[b].t)] : []))
        return VideoTrack(points: out)
    }
}

extension VideoTrackPoint {
    var box: VideoRect { VideoRect(x: x - w / 2, y: y - h / 2, w: w, h: h) }
}

extension VideoProject {
    /** The clip [id], on the timeline or in the row above it. */
    func clip(_ id: UUID) -> VideoClip? { clips.first { $0.id == id } ?? overlays.first { $0.light == nil && $0.clip.id == id }?.clip }

    mutating func changeClip(_ id: UUID, _ change: (inout VideoClip) -> Void) { changeClips { if $0.id == id { change(&$0) } } }

    /** Changes every clip, the ones in the row above too. */
    mutating func changeClips(_ change: (inout VideoClip) -> Void) {
        for i in clips.indices { change(&clips[i]) }
        for i in overlays.indices where overlays[i].light == nil { change(&overlays[i].clip) }
    }

    /**
     * Gives clips that share an id one of their own: copies of something in the row above did in projects of earlier versions,
     * and what was found in one was put on the other. All of them have to be looked through again.
     */
    mutating func separateCopies() {
        var seen = Set<UUID>(), mixed = Set<UUID>()
        func own(_ c: inout VideoClip) -> UUID? {
            guard !seen.insert(c.id).inserted else { return nil }
            let was = c.id
            c.id = UUID()
            mixed.formUnion([was, c.id])
            return was
        }
        for i in clips.indices {
            guard let was = own(&clips[i]) else { continue }
            for v in versions.indices { versions[v].copyClip(was, to: clips[i].id) }
        }
        for i in overlays.indices { _ = own(&overlays[i].clip) }
        guard !mixed.isEmpty else { return }
        changeClips { if mixed.contains($0.id) { $0.searched = nil } }
    }

    /** What Auto Cover still has to do before nothing uncovered can be in the video. */
    var unsearched: [(clip: VideoClip, parts: Set<VideoBodyPart>)] {
        guard let auto = autoCover, coversShown, !VideoCoverDetection(auto.detection).isOff else { return [] }
        let all = clips.filter { !$0.hidden } + overlays.filter { !$0.hidden && $0.light == nil }.map(\.clip)
        return all.map { ($0, $0.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection)) }.filter { !$0.1.isEmpty }
    }

    /** Switches Auto Cover to [search], or off; covers that it isn't there for any more go. [look], [bareOnly] and [detection] are for its first time. */
    mutating func setAutoCover(_ search: VideoBodySearch?, look: @autoclosure () -> VideoCover, bareOnly: Bool = false,
                               detection: Int = VideoCoverDetection.standard) {
        let gone = (autoCover?.search.parts ?? []).subtracting(search?.parts ?? [])
        if !gone.isEmpty { changeClips { $0.uncover(gone) } }
        autoCover = search.map {
            VideoAutoCover(search: $0, look: autoCover?.look ?? look(), bareOnly: autoCover?.bareOnly ?? bareOnly,
                           detection: autoCover?.detection ?? detection)
        }
        guard search != nil else { return }
        // Covered everywhere to begin with; a version can still be told to show everything.
        coversShown = true
        for v in versions.indices { versions[v].coversShown = true }
    }

    /** Sets Auto Cover's detection level (0...100); changing to 0% clears untouched automatic covers while hand edits and Find covers stay. */
    mutating func setAutoCoverDetection(_ level: Int) {
        let clamped = VideoCoverDetection(level).level
        guard let auto = autoCover, auto.detection != clamped else { return }
        autoCover?.detection = clamped
        if VideoCoverDetection(clamped).isOff {
            changeClips { $0.clearAutoCovers(auto.search.parts, autoLook: auto.look) }
        }
    }
}

/** A stretch of the timeline where covers of a clip may have come off what they hide: to be looked at before publishing. */
struct VideoCoverDoubt: Equatable, Identifiable, Sendable {
    var clip: UUID
    var start: Double
    var end: Double
    var id: String { "\(clip)-\(start)" }
}

extension VideoProject {
    /** Every stretch where a shown clip's covers have an unsure track, in timeline order; one for covers that are unsure together. */
    var coverDoubts: [VideoCoverDoubt] {
        let starts = starts
        var out: [VideoCoverDoubt] = []
        for (i, c) in clips.enumerated() where !c.hidden {
            let to = c.hold != nil ? c.sourceIn + 0.001 : c.sourceOut
            var spans: [(from: Double, to: Double)] = []
            for s in c.covers.flatMap({ $0.path.unsureSpans(from: c.sourceIn, to: to) }).sorted(by: { $0.from < $1.from }) {
                if let last = spans.last, s.from <= last.to { spans[spans.count - 1].to = max(last.to, s.to) } else { spans.append(s) }
            }
            out += spans.map { s in
                VideoCoverDoubt(clip: c.id, start: starts[i] + c.offset(ofSource: s.from), end: starts[i] + (c.hold ?? c.offset(ofSource: s.to)))
            }
        }
        return out.sorted { $0.start < $1.start }
    }
}
