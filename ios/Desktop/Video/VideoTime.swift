import Foundation

/** The frame rates people name (23.976, 29.97, 59.94) and the exact ones broadcast means by them. */
enum VideoRate {
    /** Composition ticks a second. A frame of every rate [VideoProject.frameRates] offers is a whole number of them. */
    static let timescale: Int32 = 120_000

    /** The true rate behind a named one: 29.97 is 30000/1001. */
    static func exact(_ fps: Double) -> Double {
        let whole = fps.rounded(.up)
        if fps > 1, abs(whole * 1000 / 1001 - fps) < 0.005 { return whole * 1000 / 1001 }
        return max(1, fps)
    }

    /** One frame in ticks of [timescale]. */
    static func frameTicks(_ fps: Double) -> Int64 { Int64((Double(timescale) / exact(fps)).rounded()) }

    /** A measured or stored rate under the name people know it by, when it is one of the broadcast rates. */
    static func named(_ fps: Double) -> Double {
        for n in [23.976, 29.97, 59.94] where abs(exact(n) - fps) < 0.005 { return n }
        return fps
    }

    /** The offered rate nearest to a file's measured one; a tie goes to the whole number (phones record "about 30"). */
    static func nearest(_ fps: Double) -> Double {
        guard fps > 0 else { return 30 }
        return VideoProject.frameRates.min { abs(exact($0) - fps) < abs(exact($1) - fps) } ?? 30
    }

    static func label(_ fps: Double) -> String {
        fps == fps.rounded() ? "\(Int(fps))" : String(format: "%.3f", fps).replacingOccurrences(of: "0+$", with: "", options: .regularExpression)
    }
}

/** A stretch of a source played at one speed. */
struct VideoSpeedSegment: Equatable, Sendable {
    var from: Double
    var to: Double
    var speed: Double
    var duration: Double { max(0, to - from) / max(0.02, speed) }
}

/** The ready speed curves. */
enum VideoRampShape: String, Codable, CaseIterable, Sendable {
    case slowMiddle, slowEnd, slowStart, fastMiddle

    var label: String {
        switch self {
        case .slowMiddle: "Slow in the middle"
        case .slowEnd: "Slow down"
        case .slowStart: "Speed up"
        case .fastMiddle: "Fast in the middle"
        }
    }
}

/**
 * A speed that changes along a clip. The curve lies on the source span [from]..[to] it was made for, so a trim or a cut
 * leaves every moment at the speed it had. [factor] is the changed speed (0.25 = a quarter), 1 the ordinary one.
 */
struct VideoSpeedRamp: Codable, Equatable, Sendable {
    var shape: VideoRampShape
    var factor: Double
    var from: Double
    var to: Double

    /** Pieces the curve is cut into: AVFoundation plays each at a steady speed, short enough that the steps don't show. */
    static let pieces = 32

    /** How much of [factor] applies at source time [t], 0..1. */
    private func weight(_ t: Double) -> Double {
        let u = min(1, max(0, (t - from) / max(1e-6, to - from)))
        func smooth(_ a: Double, _ b: Double) -> Double {
            let x = min(1, max(0, (u - a) / (b - a)))
            return x * x * (3 - 2 * x)
        }
        switch shape {
        case .slowMiddle, .fastMiddle: return smooth(0.15, 0.4) * (1 - smooth(0.6, 0.85))
        case .slowEnd: return smooth(0.3, 0.7)
        case .slowStart: return 1 - smooth(0.3, 0.7)
        }
    }

    /** The speed at source time [t]: the two speeds blended by ratio, so the change feels even. */
    func speed(at t: Double) -> Double { pow(max(0.02, factor), weight(t)) }

    func segments(from a: Double, to b: Double, speed: Double) -> [VideoSpeedSegment] {
        guard b > a else { return [] }
        let step = max((to - from) / Double(Self.pieces), 1e-3)
        var out: [VideoSpeedSegment] = []
        var t = a
        while t < b - 1e-9 {
            // Cuts fall on the curve's own grid, so the pieces don't move when the clip is trimmed.
            var next = from + ((t - from) / step + 1e-6).rounded(.down) * step + step
            if b - next < step * 0.25 || out.count > 4000 { next = b }
            next = min(next, b)
            out.append(VideoSpeedSegment(from: t, to: next, speed: max(0.02, speed * self.speed(at: (t + next) / 2))))
            t = next
        }
        return out
    }
}

/** What shows where a changed speed has no recorded frame, or more of them than it can show. */
enum VideoBetween: String, Codable, CaseIterable, Sendable {
    /** The nearest recorded one: slow motion steps, fast motion stutters. */
    case recorded
    /** The recorded ones mixed: a soft double picture in slow motion, motion blur in fast motion. */
    case blend
    /** New ones, worked out from how everything moves. */
    case drawn

    var label: String {
        switch self {
        case .recorded: "Recorded ones only"
        case .blend: "Blended"
        case .drawn: "Drawn in"
        }
    }
}

extension VideoClip {
    /** The speeds the panel, the length field and the timeline give a clip. */
    static let speeds = 0.1...20.0

    /**
     * How many recorded frames pass for each one shown, at the clip's slowest and at its fastest part: under 1 some are
     * missing, over 1 some are left out. Nil when that isn't known or means nothing (photos, held frames).
     */
    func framesPerShown(sourceFps: Double, fps: Double) -> ClosedRange<Double>? {
        let speeds = segments.map(\.speed)
        guard !isPhoto, sourceFps > 0, let lo = speeds.min(), let hi = speeds.max() else { return nil }
        let k = sourceFps / VideoRate.exact(fps)
        return lo * k...hi * k
    }

    /** Whether [between] shows anything other than the recorded frames do. */
    func gains(from between: VideoBetween, sourceFps: Double, fps: Double) -> Bool {
        guard between != .recorded, let r = framesPerShown(sourceFps: sourceFps, fps: fps) else { return false }
        if between == .drawn, r.upperBound - r.lowerBound < 0.03, r.lowerBound > 0.97 {
            // Every second or third frame of a fast recording is a recorded one already.
            return abs(r.lowerBound - r.lowerBound.rounded()) > 0.03
        }
        return r.lowerBound < 0.95 || r.upperBound > 1.05
    }

    /** What a copy with the frames in between is made from: with another recipe it holds the wrong moments. */
    func betweenRecipe(fps: Double) -> String {
        var s = String(format: "%@ %.3f %.4f", between.rawValue, VideoRate.exact(fps), speed)
        if let r = ramp { s += String(format: " %@ %.4f %.4f %.4f", r.shape.rawValue, r.factor, r.from, r.to) }
        if patches { s += " patched" }
        return s
    }

    /**
     * The source moments a sequence of [fps] frames a second shows of [from]..[to] at the clip's speeds, one for each of its
     * frames, counted from the clip's first one. Frames made for just these moments move evenly at any speed; twice or four
     * times as many of them would still be picked from unevenly.
     */
    func shownMoments(from: Double, to: Double, fps: Double) -> [Double] {
        var c = self
        c.hold = nil
        c.sourceIn = from
        c.sourceOut = to
        let frame = 1 / VideoRate.exact(fps), length = c.duration
        var at = c.offset(ofSource: sourceIn).truncatingRemainder(dividingBy: frame)
        if frame - at < 1e-6 { at = 0 }
        let first = at
        var out: [Double] = []
        while at < length - 1e-6 {
            out.append(c.sourceTime(at: at))
            at = first + Double(out.count) * frame
        }
        return out
    }

    /** Makes the clip last [seconds] by its speed, as near as [speeds] allows; a speed that changes along it keeps its shape. */
    mutating func fit(_ seconds: Double) {
        guard hold == nil, !isPhoto, seconds > 0, duration > 0 else { return }
        speed = min(Self.speeds.upperBound, max(Self.speeds.lowerBound, speed * duration / seconds))
        conformed = false
    }

    /** A speed that changes along the used part of the clip; nil shape = steady speed throughout. */
    mutating func setRamp(_ shape: VideoRampShape?, factor: Double) {
        ramp = shape.map { VideoSpeedRamp(shape: $0, factor: factor, from: sourceIn, to: sourceOut) }
        conformed = false
    }

    /** Speed that plays one recorded frame per frame of a sequence at [fps]; nil when either rate is unknown. */
    static func conformedSpeed(sourceFps: Double, fps: Double) -> Double? {
        guard sourceFps > 0, sourceFps.isFinite, fps > 0, fps.isFinite else { return nil }
        return VideoRate.exact(fps) / sourceFps
    }

    /** Whether "Every Recorded Frame" set this clip's speed and it still matches [fps] with no ramp. */
    func isConformed(sourceFps: Double, fps: Double) -> Bool {
        guard conformed, !isPhoto, hold == nil, ramp == nil,
              let expected = Self.conformedSpeed(sourceFps: sourceFps, fps: fps)
        else { return false }
        return abs(speed - expected) <= max(1e-5, expected * 1e-4)
    }

    /** Plays every recorded frame once per frame at [fps], muted; false when the clip isn't faster than [fps]. */
    @discardableResult
    mutating func conform(sourceFps: Double, fps: Double) -> Bool {
        guard !isPhoto, hold == nil, sourceFps > fps * 1.2,
              let target = Self.conformedSpeed(sourceFps: sourceFps, fps: fps)
        else { return false }
        speed = target
        ramp = nil
        volume = 0
        conformed = true
        return true
    }

    /**
     * Whether [smooth] should supply frames at sequence [fps] for a recording of [sourceFps].
     * Never true when the clip no longer gains from a copy at [fps] (for instance after raising the project rate).
     * With [allowStale], an older copy whose recipe no longer matches still stands in while a new one can be made
     * ([canDraw] for drawn frames), unless its frames are both no denser than the recording and slower than [fps] needs.
     */
    func usesSmoothCopy(sourceFps: Double, fps: Double, canDraw: Bool = true, allowStale: Bool = false) -> Bool {
        guard between != .recorded, !isPhoto, hold == nil, let s = smooth, s.covers(sourceIn, sourceOut),
              gains(from: between, sourceFps: sourceFps, fps: fps)
        else { return false }
        if s.recipe == betweenRecipe(fps: fps) { return true }
        guard allowStale, between != .drawn || canDraw else { return false }
        guard let recipe = s.recipe else { return true }
        let parts = recipe.split(separator: " ")
        guard parts.count >= 3, let madeFps = Double(parts[1]), let madeSpeed = Double(parts[2]), madeFps > 0, madeSpeed > 0 else { return true }
        // Source frames per source second in the old copy (at its densest stretch for a slow ramp).
        var copyRate = madeFps / madeSpeed
        if parts.count >= 5, VideoRampShape(rawValue: String(parts[3])) != nil, let factor = Double(parts[4]), factor > 0, factor < 1 {
            copyRate = madeFps / (madeSpeed * factor)
        }
        let slowest = segments.map(\.speed).min() ?? max(0.05, speed)
        return copyRate > sourceFps * 1.01 || copyRate * slowest >= VideoRate.exact(fps) * 0.95
    }
}

/** A moment the person marked; a named one can become a YouTube chapter. */
struct VideoMarker: Equatable, Sendable, Codable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {
    var time: Double
    var name: String = ""

    init(time: Double, name: String = "") {
        self.time = time
        self.name = name
    }

    init(floatLiteral value: Double) { time = value }
    init(integerLiteral value: Int) { time = Double(value) }

    private enum CodingKeys: String, CodingKey { case time, name }

    /** Projects up to version 2 hold plain numbers. */
    init(from decoder: Decoder) throws {
        if let t = try? decoder.singleValueContainer().decode(Double.self) {
            time = t
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(Double.self, forKey: .time)
        name = c.value(.name, "")
    }

    func encode(to encoder: Encoder) throws {
        if name.isEmpty {
            var c = encoder.singleValueContainer()
            try c.encode(time)
        } else {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(time, forKey: .time)
            try c.encode(name, forKey: .name)
        }
    }
}

// MARK: What stays attached to what

extension VideoProject {
    /** A moment pinned to what it lay on: a clip and a source time there. */
    private struct Anchor {
        let clip: VideoClip
        let index: Int
        let source: Double
        let within: Double
    }

    private func anchor(_ t: Double, starts: [Double]) -> Anchor? {
        guard t < duration, let (i, s) = locate(t) else { return nil }
        return Anchor(clip: clips[i], index: i, source: s, within: t - starts[i])
    }

    /** Where [a], pinned in an older state of this project, lies now; nil when its clip has gone. */
    private func place(_ a: Anchor, starts: [Double]) -> Double? {
        func shows(_ c: VideoClip) -> Bool {
            !c.hidden && c.path == a.clip.path && (c.hold != nil) == (a.clip.hold != nil)
                && c.sourceIn <= a.source + 1e-6 && a.source <= c.sourceOut + 1e-6
        }
        // The clip itself, or the half of it that a cut made.
        let same = clips.firstIndex { $0.id == a.clip.id && !$0.hidden }
        if let i = same, shows(clips[i]) || a.clip.hold != nil {
            let inside = a.clip.hold != nil ? min(a.within, clips[i].duration) : clips[i].offset(ofSource: a.source)
            return starts[i] + inside
        }
        if a.clip.hold == nil, let i = clips.firstIndex(where: shows) { return starts[i] + clips[i].offset(ofSource: a.source) }
        // Trimmed away: to the nearer end of what is left.
        if let i = same { return starts[i] + clips[i].offset(ofSource: a.source) }
        return nil
    }

    /** Where what [old] shows at [t] is now: it goes with its clip; past the end it keeps its distance from it. */
    func moved(_ t: Double, from old: VideoProject) -> Double {
        let now = starts
        guard let a = old.anchor(t, starts: old.starts) else { return max(0, t + duration - old.duration) }
        if let p = place(a, starts: now) { return p }
        for k in old.clips.indices where k > a.index {
            if let i = clips.firstIndex(where: { $0.id == old.clips[k].id }) { return now[i] }
        }
        return duration
    }

    /**
     * After an edit of the clips: titles, pictures above, markers and placed sounds move with the clip they lay on in
     * [old]. What the edit itself moved, looped music, and any sound listed in [keepingAudio] stay where they are. An
     * item whose clip went away goes to where the next clip now starts.
     */
    mutating func carry(from old: VideoProject, keepingAudio: Set<UUID> = []) {
        guard old.clips != clips else { return }
        func moved(_ t: Double) -> Double { self.moved(t, from: old) }
        for i in titles.indices {
            guard let before = old.titles.first(where: { $0.id == titles[i].id }), before.start == titles[i].start else { continue }
            titles[i].start = moved(before.start)
        }
        for i in overlays.indices {
            guard let before = old.overlays.first(where: { $0.id == overlays[i].id }), before.start == overlays[i].start else { continue }
            overlays[i].start = moved(before.start)
        }
        for i in audio.indices where !audio[i].loop && !keepingAudio.contains(audio[i].id) {
            guard let before = old.audio.first(where: { $0.id == audio[i].id }), before.start == audio[i].start else { continue }
            // Music that starts with the video stays with its start.
            if before.start > 0 { audio[i].start = moved(before.start) }
        }
        if markers == old.markers {
            for i in markers.indices { markers[i].time = moved(markers[i].time) }
            markers.sort { $0.time < $1.time }
        }
    }

    /**
     * Changes the sequence frame rate to [newFps] and retimes every clip still conformed with "Every Recorded Frame"
     * to `exact(newFps) / sourceFps`, leaving its volume as it is. Hand-set speeds, ramped clips and older projects
     * without the conform flag are left alone.
     */
    mutating func setFps(_ newFps: Double, sourceFps: (VideoClip) -> Double) {
        let oldFps = fps
        fps = newFps
        guard abs(VideoRate.exact(newFps) - VideoRate.exact(oldFps)) > 1e-9 else { return }
        func retime(_ c: inout VideoClip) {
            guard c.conformed else { return }
            let src = sourceFps(c)
            guard src > 0, src.isFinite else { return }
            if c.isConformed(sourceFps: src, fps: oldFps), let next = VideoClip.conformedSpeed(sourceFps: src, fps: newFps) {
                c.speed = next
            } else {
                c.conformed = false
            }
        }
        for i in clips.indices { retime(&clips[i]) }
        for i in overlays.indices where overlays[i].light == nil { retime(&overlays[i].clip) }
    }
}

// MARK: Dragging

/** The timeline's arithmetic while something is dragged (pure, tested). */
enum VideoDrag {
    /** What an edge can stick to: cuts, markers, beats, the playhead and the video's ends. */
    static func targets(_ p: VideoProject, playhead: Double?, beats: [Double] = [], excluding: UUID? = nil) -> [Double] {
        var out: [Double] = [0, p.duration]
        let starts = p.starts
        for i in p.clips.indices where !p.clips[i].hidden && p.clips[i].id != excluding {
            out.append(starts[i])
            out.append(starts[i] + p.clips[i].duration)
        }
        out += p.markers.map(\.time)
        for t in p.titles where t.id != excluding { out += [t.start, t.start + t.duration] }
        for o in p.overlays where o.id != excluding { out += [o.start, o.start + o.duration] }
        for a in p.audio where a.id != excluding { out.append(a.start) }
        out += beats
        if let playhead { out.append(playhead) }
        return out
    }

    /**
     * The shift that brings one of [edges] onto the nearest target within [reach] seconds, and that target; nil when none
     * is near.
     */
    static func snap(_ edges: [Double], to targets: [Double], reach: Double) -> (shift: Double, target: Double)? {
        var best: (shift: Double, target: Double)?
        for e in edges {
            for t in targets where abs(t - e) <= reach && abs(t - e) < abs(best?.shift ?? .infinity) { best = (t - e, t) }
        }
        return best
    }

    /** The times of the first and the last frame that show clip, title or picture [id]; nil for anything else. */
    static func ends(_ p: VideoProject, _ id: UUID) -> (first: Double, last: Double)? {
        let start: Double, length: Double
        if let i = p.clips.firstIndex(where: { $0.id == id }) {
            (start, length) = (p.starts[i], p.length(i))
        } else if let t = p.titles.first(where: { $0.id == id }) {
            (start, length) = (t.start, t.duration)
        } else if let o = p.overlays.first(where: { $0.id == id }) {
            (start, length) = (o.start, o.duration)
        } else { return nil }
        let end = min(start + length, p.duration)
        return (min(start, max(0, end - p.minimumClip)), max(start, end - p.minimumClip))
    }

    /** Clip [id] by itself as the video shows it, with nothing over it and no transition into it; nil when there is none. */
    static func alone(_ p: VideoProject, _ id: UUID) -> VideoProject? {
        guard var c = p.clips.first(where: { $0.id == id }), !c.hidden else { return nil }
        c.transition = nil
        var q = p
        q.clips = [c]
        q.audio = []
        q.titles = []
        q.overlays = []
        q.transcripts = [:]
        q.fadeIn = 0
        q.fadeOut = 0
        return q
    }

    /** The place in the clip row (0 = first) a clip dropped at timeline time [t] goes to: before or after what it is over. */
    static func insertion(_ p: VideoProject, at t: Double) -> Int {
        let starts = p.starts
        for i in p.clips.indices where !p.clips[i].hidden && t < starts[i] + p.clips[i].duration / 2 { return i }
        return p.clips.count
    }

    /** The clip row with the clip at [from] put at gap [gap] (as [insertion] counts them). */
    static func reorder(_ p: inout VideoProject, from: Int, toGap gap: Int) {
        p.move(from, to: gap > from ? gap - 1 : gap)
    }

    /** The clip row with the clips [ids] together at gap [gap], in the order they had. */
    static func reorder(_ p: inout VideoProject, moving ids: Set<UUID>, toGap gap: Int) {
        let group = p.clips.filter { ids.contains($0.id) }
        let at = p.clips.prefix(max(0, gap)).filter { !ids.contains($0.id) }.count
        p.clips.removeAll { ids.contains($0.id) }
        p.clips.insert(contentsOf: group, at: at)
    }

    /** Rows for items that overlap in time, so none covers another: the row of each, in the order given. */
    static func rows(_ spans: [(start: Double, end: Double)]) -> [Int] {
        var ends: [Double] = []
        var out = [Int](repeating: 0, count: spans.count)
        for i in spans.indices.sorted(by: { spans[$0].start < spans[$1].start }) {
            if let r = ends.firstIndex(where: { $0 <= spans[i].start + 1e-6 }) {
                ends[r] = spans[i].end
                out[i] = r
            } else {
                out[i] = ends.count
                ends.append(spans[i].end)
            }
        }
        return out
    }

    /** Seconds between the ruler's labels when a second is [pps] points wide: labels stay at least 70 points apart. */
    static func rulerStep(pps: Double) -> Double {
        for s in [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600] where s * pps >= 70 { return s }
        return 1800
    }
}

// MARK: Moved files

/** Finds files a project names that are no longer where they were. */
enum VideoRelink {
    struct Candidate: Equatable, Sendable {
        var path: String
        var bytes: Int64
    }

    /**
     * For each missing path, the file most likely to be it: one of the same name (the one sharing most of its folders
     * when there are several). A renamed file can't be told from its name; [matches] compares lengths for those.
     */
    static func byName(_ missing: [String], among files: [Candidate]) -> [String: String] {
        var byName: [String: [String]] = [:]
        for f in files { byName[name(f.path), default: []].append(f.path) }
        var out: [String: String] = [:]
        for m in missing {
            let folders = Array((m as NSString).pathComponents.dropLast().reversed())
            func shared(_ path: String) -> Int {
                zip((path as NSString).pathComponents.dropLast().reversed(), folders).prefix { $0.0 == $0.1 }.count
            }
            if let best = byName[name(m)]?.max(by: { shared($0) < shared($1) }) { out[m] = best }
        }
        return out
    }

    /** Names compared as the Mac's disks do: without case, and with accents in one form. */
    private static func name(_ path: String) -> String {
        (path as NSString).lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
    }

    /** Whether a file of the same type and [length] seconds is the one a clip of [wanted] seconds came from. */
    static func matches(path: String, length: Double, wantedPath: String, wanted: Double) -> Bool {
        wanted > 0.2 && abs(length - wanted) < 0.012
            && (path as NSString).pathExtension.lowercased() == (wantedPath as NSString).pathExtension.lowercased()
    }
}
