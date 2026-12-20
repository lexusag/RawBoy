import Foundation

/**
 * How a clip's pixels are encoded, which decides how the grade turns them back into scene light (the web Video page's
 * `VideoGrade.input`). [auto] is resolved per file by [guess].
 */
enum VideoSourceFormat: String, Codable, CaseIterable, Sendable {
    case auto, rec709, appleLog, hlg

    var label: String {
        switch self {
        case .auto: "Automatic"
        case .rec709: "Normal video (Rec.709)"
        case .appleLog: "Flat (Apple Log)"
        case .hlg: "HLG (HDR phone video)"
        }
    }

    /** The shader's input number (web `render.ts`): 0 Rec.709/sRGB, 1 Apple Log, 2 HLG. */
    var shaderInput: Int32 {
        switch self {
        case .auto, .rec709: 0
        case .appleLog: 1
        case .hlg: 2
        }
    }

    /**
     * The format a file most likely holds, from its name and its transfer function tag (CoreVideo's
     * `kCVImageBufferTransferFunctionKey` value, nil when untagged). RawBoy Camera and RawBoy Video name their flat
     * clips `…_Log_HEVC` / `…_Log_AV1` / `…-flat` (Android's `VideoClipRules.guessTransfer`); PQ is graded as HLG for
     * now, as on Android. Never returns [auto].
     */
    static func guess(fileName: String, transfer: String?) -> VideoSourceFormat {
        let name = fileName.lowercased()
        if name.contains("_log_hevc") || name.contains("_log_av1") || name.contains("-flat") || name.contains("_flat") {
            return .appleLog
        }
        let t = (transfer ?? "").lowercased()
        if t.contains("applelog") || t.contains("apple_log") { return .appleLog }
        if t.contains("hlg") || t.contains("2100") || t.contains("2084") || t.contains("pq") { return .hlg }
        return .rec709
    }
}

/** What the grade does on top of the source: nothing, a display LUT (a look), or a film stock (film + print LUTs). */
enum VideoLookKind: String, Codable, CaseIterable, Sendable {
    case original, look, film

    var label: String {
        switch self {
        case .original: "Original"
        case .look: "Look"
        case .film: "Film stock"
        }
    }

    /** The shader's mode number (web `render.ts`): 0 original, 1 look, 2 film stock. */
    var shaderMode: Int32 {
        switch self {
        case .original: 0
        case .look: 1
        case .film: 2
        }
    }
}

/**
 * One clip's grade: the web Video page's controls, so a clip graded here and there looks the same. Unknown or missing
 * keys decode as the defaults, so older and newer project files open.
 */
struct VideoGrade: Codable, Equatable, Sendable {
    var source: VideoSourceFormat = .auto
    var kind: VideoLookKind = .original
    /** A LUT id (`asset:…` / `file:…`) for a look, a film stock id for a film stock. */
    var choice: String?
    /** 0..1 mix of the graded picture over the source. */
    var strength: Double = 1
    /** Exposure in stops, -3..3. */
    var exposureEv: Double = 0
    /** 1 = unchanged; a power of luma / 0.18 around middle grey (0.6..1.6). */
    var contrast: Double = 1
    /** 0..1. */
    var grain: Double = 0

    init() {}

    private enum CodingKeys: String, CodingKey { case source, kind, choice, strength, exposureEv, contrast, grain }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = (try? c.decodeIfPresent(VideoSourceFormat.self, forKey: .source)) ?? .auto
        kind = (try? c.decodeIfPresent(VideoLookKind.self, forKey: .kind)) ?? .original
        choice = try c.decodeIfPresent(String.self, forKey: .choice)
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        exposureEv = try c.decodeIfPresent(Double.self, forKey: .exposureEv) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? 0
    }
}

/**
 * Reframing: the clip always fills the sequence frame (no bars); [zoom] crops further in and [centerX]/[centerY] (0..1
 * of the upright source) say where the frame looks. A 16:9 clip in a 9:16 sequence shows its middle strip until moved.
 */
struct VideoCrop: Codable, Equatable, Sendable {
    var zoom: Double = 1
    var centerX: Double = 0.5
    var centerY: Double = 0.5

    static let full = VideoCrop()

    /**
     * The part of the upright source ([sourceWidth] x [sourceHeight] pixels) drawn into an [outWidth] x [outHeight]
     * frame, as fractions of the source: x, y, width, height. The largest rect of the frame's aspect, divided by the
     * zoom, centred on the centre point but kept inside the picture.
     */
    func sampleRect(sourceWidth: Double, sourceHeight: Double, outWidth: Double, outHeight: Double)
        -> (x: Double, y: Double, width: Double, height: Double)
    {
        guard sourceWidth > 0, sourceHeight > 0, outWidth > 0, outHeight > 0 else { return (0, 0, 1, 1) }
        let srcAspect = sourceWidth / sourceHeight, outAspect = outWidth / outHeight
        var w = 1.0, h = 1.0
        if srcAspect > outAspect { w = outAspect / srcAspect } else { h = srcAspect / outAspect }
        let z = max(1, zoom)
        w /= z
        h /= z
        let x = min(max(centerX - w / 2, 0), 1 - w)
        let y = min(max(centerY - h / 2, 0), 1 - h)
        return (x, y, w, h)
    }
}

/** What a timeline piece shows: part of a video file, or a still photo held for a while (montages). */
enum VideoClipKind: String, Codable, Sendable {
    case video, photo
}

/** How a clip comes in over the one before it (the web Montage's transitions). */
enum VideoTransitionKind: String, Codable, CaseIterable, Sendable {
    case cut, fade, dip, push

    var label: String {
        switch self {
        case .cut: "Cut"
        case .fade: "Crossfade"
        case .dip: "Dip to black"
        case .push: "Push"
        }
    }
}

/** The transition into a clip: [duration] seconds, centred on the cut, overlapping the clip before. */
struct VideoTransition: Codable, Equatable, Sendable {
    var kind: VideoTransitionKind = .fade
    var duration: Double = 0.5

    init(kind: VideoTransitionKind = .fade, duration: Double = 0.5) {
        self.kind = kind
        self.duration = duration
    }
}

/** A rect in fractions of the upright picture (0..1), y down. */
struct VideoRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static let full = VideoRect(x: 0, y: 0, w: 1, h: 1)
}

/** A Ken Burns move: the part of a photo the frame shows goes from [from] to [to] over the clip, linearly. */
struct VideoMotion: Codable, Equatable, Sendable {
    var from: VideoRect
    var to: VideoRect

    /** The rect at [p] (0..1) along the move (web `rectAt`). */
    func at(_ p: Double) -> VideoRect {
        let q = min(max(p, 0), 1)
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * q }
        return VideoRect(x: lerp(from.x, to.x), y: lerp(from.y, to.y), w: lerp(from.w, to.w), h: lerp(from.h, to.h))
    }
}

/**
 * One piece of a source file on the timeline: [sourceIn]..[sourceOut] seconds of it, graded and reframed, played at
 * [speed]. A photo uses the same fields: [sourceIn]..[sourceOut] is how long it shows (its [sourceDuration] is 0, no
 * limit) and [motion], when set, moves the frame over it in place of [crop].
 */
struct VideoClip: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /** Absolute while the editor holds it; relative to the project file's folder inside a saved `.rbvideo`. */
    var path: String
    var kind: VideoClipKind = .video
    var sourceIn: Double
    var sourceOut: Double
    /** The whole file's length, so trims can't run past its end; 0 for photos. */
    var sourceDuration: Double
    var grade = VideoGrade()
    var crop = VideoCrop.full
    /** Photos: a Ken Burns move (fractions of the upright photo), used instead of [crop]. */
    var motion: VideoMotion?
    /** The clip's own sound: 0 = muted, 1 = as recorded. */
    var volume: Double = 1
    /** Sound fades at the clip's ends, seconds. */
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /** Playback speed: 0.5 = half speed (slow motion), 2 = twice as fast. */
    var speed: Double = 1
    /** Clockwise quarter turns and a left-right mirror the person added (on top of the file's own turn). */
    var turns: Int = 0
    var flip = false
    /** How this clip comes in over the previous one; nil = a plain cut. */
    var transition: VideoTransition?

    /** Seconds the clip lasts on the timeline. */
    var duration: Double { max(0, sourceOut - sourceIn) / max(0.05, speed) }
    var name: String { (path as NSString).lastPathComponent }
    var isPhoto: Bool { kind == .photo }

    init(path: String, sourceDuration: Double) {
        self.path = path
        self.sourceIn = 0
        self.sourceOut = sourceDuration
        self.sourceDuration = sourceDuration
    }

    /** A photo shown for [seconds]. */
    init(photo path: String, seconds: Double) {
        self.path = path
        self.kind = .photo
        self.sourceIn = 0
        self.sourceOut = seconds
        self.sourceDuration = 0
        self.volume = 0
    }

    private enum CodingKeys: String, CodingKey {
        case id, path, kind, sourceIn, sourceOut, sourceDuration, grade, crop, motion, volume, fadeIn, fadeOut, speed, turns,
             flip, transition
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        path = try c.decode(String.self, forKey: .path)
        kind = (try? c.decodeIfPresent(VideoClipKind.self, forKey: .kind)) ?? .video
        sourceIn = try c.decodeIfPresent(Double.self, forKey: .sourceIn) ?? 0
        sourceDuration = try c.decodeIfPresent(Double.self, forKey: .sourceDuration) ?? 0
        sourceOut = try c.decodeIfPresent(Double.self, forKey: .sourceOut) ?? sourceDuration
        grade = try c.decodeIfPresent(VideoGrade.self, forKey: .grade) ?? VideoGrade()
        crop = try c.decodeIfPresent(VideoCrop.self, forKey: .crop) ?? .full
        motion = try? c.decodeIfPresent(VideoMotion.self, forKey: .motion)
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        turns = try c.decodeIfPresent(Int.self, forKey: .turns) ?? 0
        flip = try c.decodeIfPresent(Bool.self, forKey: .flip) ?? false
        transition = try? c.decodeIfPresent(VideoTransition.self, forKey: .transition)
    }
}

/**
 * A sound file under the timeline: it starts at [start] seconds; [loop] repeats it to the end of the video. [duck] is the
 * level it drops to while a clip's own sound plays (1 = never ducks). Fades in and out at its ends.
 */
struct VideoAudio: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var path: String
    var start: Double = 0
    var volume: Double = 1
    var fadeIn: Double = 0
    var fadeOut: Double = 2
    var loop = true
    var duck: Double = 1

    var name: String { (path as NSString).lastPathComponent }

    init(path: String) { self.path = path }

    private enum CodingKeys: String, CodingKey { case id, path, start, volume, fadeIn, fadeOut, loop, duck }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        path = try c.decode(String.self, forKey: .path)
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 2
        loop = try c.decodeIfPresent(Bool.self, forKey: .loop) ?? true
        duck = try c.decodeIfPresent(Double.self, forKey: .duck) ?? 1
    }
}

/** Version 1 projects' single music track (read only: it becomes the first [VideoAudio]). */
struct VideoMusic: Codable, Equatable, Sendable {
    var path: String
    var volume: Double = 1
    var fadeOut: Double = 2

    init(path: String) { self.path = path }
}

/** A sequence size the editor offers. */
struct VideoFrameSize: Equatable, Hashable, Sendable {
    let width: Int
    let height: Int
    let label: String

    static let presets: [VideoFrameSize] = [
        VideoFrameSize(width: 1920, height: 1080, label: "1080p 16:9"),
        VideoFrameSize(width: 1280, height: 720, label: "720p 16:9"),
        VideoFrameSize(width: 3840, height: 2160, label: "4K 16:9"),
        VideoFrameSize(width: 1080, height: 1920, label: "1080 × 1920 9:16"),
        VideoFrameSize(width: 2160, height: 3840, label: "2160 × 3840 9:16"),
        VideoFrameSize(width: 1080, height: 1080, label: "1080 square"),
        VideoFrameSize(width: 1080, height: 1350, label: "1080 × 1350 4:5"),
    ]
}

/**
 * The editor's document (`*.rbvideo`, JSON next to the media): a sequence size and rate, the clips one after another
 * (each with its own sound, overlapping the one before by its transition), sound tracks under them, markers, an export
 * range and fades from and to black. Times are seconds.
 */
struct VideoProject: Codable, Equatable, Sendable {
    static let fileExtension = "rbvideo"
    static let frameRates: [Int] = [24, 25, 30, 50, 60]

    var version = 2
    var width = 1920
    var height = 1080
    var fps = 30
    /** True while the size follows the first clip ("Automatic"); choosing a size by hand turns it off. */
    var automaticSize = true
    var clips: [VideoClip] = []
    var audio: [VideoAudio] = []
    /** Timeline times the person marked (M). */
    var markers: [Double] = []
    /** The part exported (I and O); nil = from the start / to the end. */
    var rangeIn: Double?
    var rangeOut: Double?
    /** The picture fades in from black and out to black over these many seconds. */
    var fadeIn: Double = 0
    var fadeOut: Double = 0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case version, width, height, automaticSize, fps, clips, audio, music, markers, rangeIn, rangeOut, fadeIn, fadeOut
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        automaticSize = try c.decodeIfPresent(Bool.self, forKey: .automaticSize) ?? true
        clips = try c.decodeIfPresent([VideoClip].self, forKey: .clips) ?? []
        audio = try c.decodeIfPresent([VideoAudio].self, forKey: .audio) ?? []
        // Version 1: one music track, looped from the start.
        if audio.isEmpty, let m = try c.decodeIfPresent(VideoMusic.self, forKey: .music) {
            var a = VideoAudio(path: m.path)
            a.volume = m.volume
            a.fadeOut = m.fadeOut
            audio = [a]
        }
        markers = try c.decodeIfPresent([Double].self, forKey: .markers) ?? []
        rangeIn = try c.decodeIfPresent(Double.self, forKey: .rangeIn)
        rangeOut = try c.decodeIfPresent(Double.self, forKey: .rangeOut)
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        version = 2
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(width, forKey: .width)
        try c.encode(height, forKey: .height)
        try c.encode(fps, forKey: .fps)
        try c.encode(automaticSize, forKey: .automaticSize)
        try c.encode(clips, forKey: .clips)
        try c.encode(audio, forKey: .audio)
        try c.encode(markers, forKey: .markers)
        try c.encodeIfPresent(rangeIn, forKey: .rangeIn)
        try c.encodeIfPresent(rangeOut, forKey: .rangeOut)
        try c.encode(fadeIn, forKey: .fadeIn)
        try c.encode(fadeOut, forKey: .fadeOut)
    }

    /** The sequence size a first clip of [width] × [height] gives: even pixels. */
    static func automaticSize(forPicture width: Double, _ height: Double) -> (width: Int, height: Int)? {
        guard width >= 2, height >= 2 else { return nil }
        return (Int(width / 2) * 2, Int(height / 2) * 2)
    }

    /** The shortest piece a split or trim may leave: one frame. */
    var minimumClip: Double { 1 / Double(max(1, fps)) }

    /**
     * How much clip [index] overlaps the one before: its transition's length, at most half of either clip (so no more
     * than two clips ever show at once); 0 for the first clip and for cuts.
     */
    func overlap(_ index: Int) -> Double {
        guard index > 0, clips.indices.contains(index), let t = clips[index].transition, t.kind != .cut else { return 0 }
        return max(0, min(t.duration, 0.5 * min(clips[index - 1].duration, clips[index].duration)))
    }

    /** Where each clip starts on the timeline. */
    var starts: [Double] {
        var out: [Double] = []
        out.reserveCapacity(clips.count)
        var t = 0.0
        for i in clips.indices {
            if i > 0 { t += clips[i - 1].duration - overlap(i) }
            out.append(t)
        }
        return out
    }

    var duration: Double {
        guard let last = clips.indices.last else { return 0 }
        return starts[last] + clips[last].duration
    }

    /** The exported span: the In and Out marks, else the whole timeline. */
    var exportRange: (start: Double, end: Double) {
        let d = duration
        let a = min(max(rangeIn ?? 0, 0), d)
        let b = min(max(rangeOut ?? d, 0), d)
        return b - a >= minimumClip ? (a, b) : (0, d)
    }

    /**
     * The clip under timeline time [t] (the later one inside a transition) and the source time there; the end of the
     * timeline counts as the last clip's.
     */
    func locate(_ t: Double) -> (index: Int, sourceTime: Double)? {
        guard !clips.isEmpty else { return nil }
        let s = starts
        var i = 0
        while i + 1 < clips.count, s[i + 1] <= t + 1e-9 { i += 1 }
        let clip = clips[i]
        let within = min(max(t - s[i], 0), clip.duration)
        return (i, clip.sourceIn + within * clip.speed)
    }

    /** Splits the clip under [t] in two; false when [t] is within a frame of a cut (nothing to split). */
    @discardableResult
    mutating func split(at t: Double) -> Bool {
        guard let (i, s) = locate(t) else { return false }
        let clip = clips[i]
        guard s - clip.sourceIn >= minimumClip * clip.speed, clip.sourceOut - s >= minimumClip * clip.speed else { return false }
        var first = clip, second = clip
        first.sourceOut = s
        first.fadeOut = 0
        second.id = UUID()
        second.sourceIn = s
        second.transition = nil
        second.fadeIn = 0
        if let m = clip.motion {
            // The move carries on across the cut.
            let p = (s - clip.sourceIn) / max(1e-9, clip.sourceOut - clip.sourceIn)
            first.motion = VideoMotion(from: m.from, to: m.at(p))
            second.motion = VideoMotion(from: m.at(p), to: m.to)
        }
        clips.replaceSubrange(i...i, with: [first, second])
        return true
    }

    /** Moves clip [index]'s start to source time [sourceTime], keeping at least a frame. */
    mutating func trimStart(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index) else { return }
        let c = clips[index]
        let hi = max(0, c.sourceOut - minimumClip * c.speed)
        clips[index].sourceIn = min(max(sourceTime, 0), hi)
    }

    /** Moves clip [index]'s end to source time [sourceTime], keeping at least a frame. */
    mutating func trimEnd(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index) else { return }
        let c = clips[index]
        let limit = c.sourceDuration > 0 ? c.sourceDuration : .greatestFiniteMagnitude
        let lo = min(limit, c.sourceIn + minimumClip * c.speed)
        clips[index].sourceOut = max(min(sourceTime, limit), lo)
    }

    /** Moves the clip at [from] to position [to] (clamped). */
    mutating func move(_ from: Int, to: Int) {
        guard clips.indices.contains(from) else { return }
        let clip = clips.remove(at: from)
        clips.insert(clip, at: min(max(to, 0), clips.count))
    }

    /** Adds a marker at [t], or removes the one within half a frame of it. */
    mutating func toggleMarker(at t: Double) {
        let half = 0.5 / Double(max(1, fps))
        if let i = markers.firstIndex(where: { abs($0 - t) <= half }) {
            markers.remove(at: i)
        } else {
            markers.append(max(0, t))
            markers.sort()
        }
    }

    /** The next marker or clip boundary after [t] (or before it when [forward] is false), for jumping the playhead. */
    func nextStop(after t: Double, forward: Bool) -> Double? {
        let s = starts
        var stops = markers + s + [duration]
        stops += clips.indices.map { s[$0] + clips[$0].duration }
        let eps = 0.5 / Double(max(1, fps))
        return forward ? stops.filter { $0 > t + eps }.min() : stops.filter { $0 < t - eps }.max()
    }

    // MARK: Files

    /** The project with every path written relative to [folder] where the file sits inside it (saved form). */
    func relativized(to folder: URL) -> VideoProject {
        var p = self
        for i in p.clips.indices { p.clips[i].path = Self.relativePath(p.clips[i].path, from: folder) }
        for i in p.audio.indices { p.audio[i].path = Self.relativePath(p.audio[i].path, from: folder) }
        return p
    }

    /** The project with every relative path resolved against [folder] (the form the editor works with). */
    func resolved(from folder: URL) -> VideoProject {
        var p = self
        for i in p.clips.indices { p.clips[i].path = Self.absolutePath(p.clips[i].path, from: folder) }
        for i in p.audio.indices { p.audio[i].path = Self.absolutePath(p.audio[i].path, from: folder) }
        return p
    }

    static func relativePath(_ path: String, from folder: URL) -> String {
        let base = folder.standardizedFileURL.path
        let file = URL(fileURLWithPath: path).standardizedFileURL.path
        let prefix = base.hasSuffix("/") ? base : base + "/"
        return file.hasPrefix(prefix) ? String(file.dropFirst(prefix.count)) : file
    }

    static func absolutePath(_ path: String, from folder: URL) -> String {
        path.hasPrefix("/") ? path : folder.appendingPathComponent(path).standardizedFileURL.path
    }

    /** Pretty, key-sorted JSON (stable diffs when a project lives in a synced folder). */
    func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    static func decode(_ data: Data) throws -> VideoProject { try JSONDecoder().decode(VideoProject.self, from: data) }
}

/**
 * A sound's level over its span as keyframes (linear between them): its volume, faded in and out at the ends, ducked to
 * [duck] × volume over [duckRamp] seconds around each of [duckIntervals] (where a clip's own sound plays). Pure, tested;
 * the timeline turns the keys into AVFoundation volume ramps.
 */
enum VideoSoundEnvelope {
    static func level(at t: Double, start: Double, end: Double, volume: Double, fadeIn: Double, fadeOut: Double,
                      duck: Double = 1, duckIntervals: [(Double, Double)] = [], duckRamp: Double = 0.3) -> Double {
        guard t >= start - 1e-9, t <= end + 1e-9, end > start else { return 0 }
        let half = (end - start) / 2
        let fi = min(max(0, fadeIn), half), fo = min(max(0, fadeOut), half)
        var g = volume
        if fi > 0 { g *= min(1, max(0, (t - start) / fi)) }
        if fo > 0 { g *= min(1, max(0, (end - t) / fo)) }
        if duck < 1 {
            var d = 1.0
            for (a, b) in duckIntervals {
                var f = 1.0
                if t >= a && t <= b {
                    f = duck
                } else if duckRamp > 0, t < a, t > a - duckRamp {
                    f = 1 + (duck - 1) * (t - (a - duckRamp)) / duckRamp
                } else if duckRamp > 0, t > b, t < b + duckRamp {
                    f = duck + (1 - duck) * (t - b) / duckRamp
                }
                d = min(d, f)
            }
            g *= d
        }
        return g
    }

    static func keys(start: Double, end: Double, volume: Double, fadeIn: Double, fadeOut: Double, duck: Double = 1,
                     duckIntervals: [(Double, Double)] = [], duckRamp: Double = 0.3) -> [(time: Double, level: Double)] {
        guard end > start else { return [] }
        let half = (end - start) / 2
        var points = [start, start + min(max(0, fadeIn), half), end - min(max(0, fadeOut), half), end]
        if duck < 1 {
            for (a, b) in duckIntervals { points += [a - duckRamp, a, b, b + duckRamp] }
        }
        let sorted = points.filter { $0 >= start - 1e-9 && $0 <= end + 1e-9 }.sorted()
        var unique: [Double] = []
        for p in sorted where unique.last.map({ p - $0 > 1e-6 }) ?? true { unique.append(p) }
        return unique.map {
            (time: $0, level: level(at: $0, start: start, end: end, volume: volume, fadeIn: fadeIn, fadeOut: fadeOut,
                                    duck: duck, duckIntervals: duckIntervals, duckRamp: duckRamp))
        }
    }
}
