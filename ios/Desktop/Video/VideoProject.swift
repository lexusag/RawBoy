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

/** One piece of a source file on the timeline: [sourceIn]..[sourceOut] seconds of it, graded and reframed. */
struct VideoClip: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /** Absolute while the editor holds it; relative to the project file's folder inside a saved `.rbvideo`. */
    var path: String
    var sourceIn: Double
    var sourceOut: Double
    /** The whole file's length, so trims can't run past its end. */
    var sourceDuration: Double
    var grade = VideoGrade()
    var crop = VideoCrop.full
    /** The clip's own sound: 0 = muted, 1 = as recorded. */
    var volume: Double = 1

    var duration: Double { max(0, sourceOut - sourceIn) }
    var name: String { (path as NSString).lastPathComponent }

    init(path: String, sourceDuration: Double) {
        self.path = path
        self.sourceIn = 0
        self.sourceOut = sourceDuration
        self.sourceDuration = sourceDuration
    }

    private enum CodingKeys: String, CodingKey { case id, path, sourceIn, sourceOut, sourceDuration, grade, crop, volume }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        path = try c.decode(String.self, forKey: .path)
        sourceIn = try c.decodeIfPresent(Double.self, forKey: .sourceIn) ?? 0
        sourceDuration = try c.decodeIfPresent(Double.self, forKey: .sourceDuration) ?? 0
        sourceOut = try c.decodeIfPresent(Double.self, forKey: .sourceOut) ?? sourceDuration
        grade = try c.decodeIfPresent(VideoGrade.self, forKey: .grade) ?? VideoGrade()
        crop = try c.decodeIfPresent(VideoCrop.self, forKey: .crop) ?? .full
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
    }
}

/** A music file under the whole timeline: looped when shorter, faded out over the last [fadeOut] seconds. */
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
        VideoFrameSize(width: 3840, height: 2160, label: "4K 16:9"),
        VideoFrameSize(width: 1080, height: 1920, label: "1080 × 1920 9:16"),
        VideoFrameSize(width: 2160, height: 3840, label: "2160 × 3840 9:16"),
        VideoFrameSize(width: 1080, height: 1080, label: "1080 square"),
        VideoFrameSize(width: 1080, height: 1350, label: "1080 × 1350 4:5"),
    ]
}

/**
 * The editor's document (`*.rbvideo`, JSON next to the media): a sequence size and rate, the clips one after another on
 * one video track (each with its own sound), and an optional music track. Times are seconds.
 */
struct VideoProject: Codable, Equatable, Sendable {
    static let fileExtension = "rbvideo"
    static let frameRates: [Int] = [24, 25, 30, 50, 60]

    var version = 1
    var width = 1920
    var height = 1080
    var fps = 30
    var clips: [VideoClip] = []
    var music: VideoMusic?

    init() {}

    private enum CodingKeys: String, CodingKey { case version, width, height, fps, clips, music }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        clips = try c.decodeIfPresent([VideoClip].self, forKey: .clips) ?? []
        music = try c.decodeIfPresent(VideoMusic.self, forKey: .music)
    }

    /** The shortest piece a split or trim may leave: one frame. */
    var minimumClip: Double { 1 / Double(max(1, fps)) }

    var duration: Double { clips.reduce(0) { $0 + $1.duration } }

    /** Where each clip starts on the timeline. */
    var starts: [Double] {
        var t = 0.0
        return clips.map { clip in
            defer { t += clip.duration }
            return t
        }
    }

    /** The clip under timeline time [t] and the source time there; the end of the timeline counts as the last clip's. */
    func locate(_ t: Double) -> (index: Int, sourceTime: Double)? {
        guard !clips.isEmpty else { return nil }
        var start = 0.0
        for (i, clip) in clips.enumerated() {
            let end = start + clip.duration
            if t < end || i == clips.count - 1 {
                let within = min(max(t - start, 0), clip.duration)
                return (i, clip.sourceIn + within)
            }
            start = end
        }
        return nil
    }

    /** Splits the clip under [t] in two; false when [t] is within a frame of a cut (nothing to split). */
    @discardableResult
    mutating func split(at t: Double) -> Bool {
        guard let (i, s) = locate(t) else { return false }
        let clip = clips[i]
        guard s - clip.sourceIn >= minimumClip, clip.sourceOut - s >= minimumClip else { return false }
        var first = clip, second = clip
        first.sourceOut = s
        second.id = UUID()
        second.sourceIn = s
        clips.replaceSubrange(i...i, with: [first, second])
        return true
    }

    /** Moves clip [index]'s start to source time [sourceTime], keeping at least a frame. */
    mutating func trimStart(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index) else { return }
        let c = clips[index]
        clips[index].sourceIn = min(max(sourceTime, 0), c.sourceOut - minimumClip)
    }

    /** Moves clip [index]'s end to source time [sourceTime], keeping at least a frame. */
    mutating func trimEnd(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index) else { return }
        let c = clips[index]
        let limit = c.sourceDuration > 0 ? c.sourceDuration : .greatestFiniteMagnitude
        clips[index].sourceOut = max(min(sourceTime, limit), c.sourceIn + minimumClip)
    }

    /** Moves the clip at [from] to position [to] (clamped). */
    mutating func move(_ from: Int, to: Int) {
        guard clips.indices.contains(from) else { return }
        let clip = clips.remove(at: from)
        clips.insert(clip, at: min(max(to, 0), clips.count))
    }

    // MARK: Files

    /** The project with every path written relative to [folder] where the file sits inside it (saved form). */
    func relativized(to folder: URL) -> VideoProject {
        var p = self
        for i in p.clips.indices { p.clips[i].path = Self.relativePath(p.clips[i].path, from: folder) }
        if let m = p.music { p.music?.path = Self.relativePath(m.path, from: folder) }
        return p
    }

    /** The project with every relative path resolved against [folder] (the form the editor works with). */
    func resolved(from folder: URL) -> VideoProject {
        var p = self
        for i in p.clips.indices { p.clips[i].path = Self.absolutePath(p.clips[i].path, from: folder) }
        if let m = p.music { p.music?.path = Self.absolutePath(m.path, from: folder) }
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
