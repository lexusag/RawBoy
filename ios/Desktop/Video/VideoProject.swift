import Foundation

extension KeyedDecodingContainer {
    /** The value under [key], or [fallback] when it is missing or of another kind: older and newer projects both open. */
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }
}

/**
 * How a clip's pixels are encoded, which decides how the grade turns them back into scene light (the web Video page's
 * `VideoGrade.input`). [auto] is resolved per file by [guess].
 */
enum VideoSourceFormat: String, Codable, CaseIterable, Sendable {
    case auto, rec709, appleLog, hlg, sLog3Cine, sLog3, fLog, fLog2, nLog

    var label: String {
        switch self {
        case .auto: "Automatic"
        case .rec709: "Normal video (Rec.709)"
        case .appleLog: "Flat (Apple Log)"
        case .hlg: "HLG (HDR phone video)"
        case .sLog3Cine: "Sony S-Log3 (S-Gamut3.Cine)"
        case .sLog3: "Sony S-Log3 (S-Gamut3)"
        case .fLog: "Fujifilm F-Log"
        case .fLog2: "Fujifilm F-Log2"
        case .nLog: "Nikon N-Log"
        }
    }

    /**
     * The shader's input number (web `render.ts`): 0 Rec.709/sRGB, 1 Apple Log, 2 HLG; from 3 on the camera makers' logs,
     * which only the Mac knows ([VideoLogCurve] has their formulas).
     */
    var shaderInput: Int32 {
        switch self {
        case .auto, .rec709: 0
        case .appleLog: 1
        case .hlg: 2
        case .sLog3Cine: 3
        case .sLog3: 4
        case .fLog: 5
        case .fLog2: 6
        case .nLog: 7
        }
    }

    /**
     * The format a file most likely holds, from its name and its transfer function tag (CoreVideo's
     * `kCVImageBufferTransferFunctionKey` value, nil when untagged). RawBoy Camera and RawBoy Video name their flat
     * clips `…_Log_HEVC` / `…_Log_AV1` / `…-flat` (Android's `VideoClipRules.guessTransfer`); PQ is graded as HLG for
     * now, as on Android. Sony's, Fujifilm's and Nikon's cameras leave their log untagged, so those are found by name only
     * (people do name them) and otherwise chosen by hand. Never returns [auto].
     */
    static func guess(fileName: String, transfer: String?) -> VideoSourceFormat {
        let name = fileName.lowercased()
        if name.contains("_log_hevc") || name.contains("_log_av1") || name.contains("-flat") || name.contains("_flat") {
            return .appleLog
        }
        if name.contains("slog3") || name.contains("s-log3") { return .sLog3Cine }
        if name.contains("flog2") || name.contains("f-log2") { return .fLog2 }
        if name.contains("flog") || name.contains("f-log") { return .fLog }
        if name.contains("nlog") || name.contains("n-log") { return .nLog }
        let t = (transfer ?? "").lowercased()
        if t.contains("s_log3") || t.contains("slog3") || t.contains("s-log3") { return .sLog3Cine }
        if t.contains("applelog") || t.contains("apple_log") { return .appleLog }
        if t.contains("hlg") || t.contains("2100") || t.contains("2084") || t.contains("pq") { return .hlg }
        return .rec709
    }
}

/**
 * What the grade does on top of the source: nothing, only turning a flat clip into a normal picture, a display LUT (a
 * look), or a film stock (film + print LUTs).
 */
enum VideoLookKind: String, Codable, CaseIterable, Sendable {
    case original, plain, look, film

    var label: String {
        switch self {
        case .original: "Original"
        case .plain: "Plain"
        case .look: "Look"
        case .film: "Film stock"
        }
    }

    /** The shader's mode number (web `render.ts`): 0 original, 1 look, 2 film stock; 3 plain is the Mac's own. */
    var shaderMode: Int32 {
        switch self {
        case .original: 0
        case .plain: 3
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
    /** White balance, -1 (cooler) .. 1 (warmer), and -1 (greener) .. 1 (more magenta). */
    var temperature: Double = 0
    var tint: Double = 0
    /** 0 (grey) .. 2; 1 = unchanged. */
    var saturation: Double = 1
    /** -1 (darker) .. 1 (lighter): only the tones below / above middle grey. */
    var shadows: Double = 0
    var highlights: Double = 0

    init() {}

    private enum CodingKeys: String, CodingKey {
        case source, kind, choice, strength, exposureEv, contrast, grain, temperature, tint, saturation, shadows, highlights
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = (try? c.decodeIfPresent(VideoSourceFormat.self, forKey: .source)) ?? .auto
        kind = (try? c.decodeIfPresent(VideoLookKind.self, forKey: .kind)) ?? .original
        choice = try c.decodeIfPresent(String.self, forKey: .choice)
        strength = try c.decodeIfPresent(Double.self, forKey: .strength) ?? 1
        exposureEv = try c.decodeIfPresent(Double.self, forKey: .exposureEv) ?? 0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1
        grain = try c.decodeIfPresent(Double.self, forKey: .grain) ?? 0
        temperature = c.value(.temperature, 0)
        tint = c.value(.tint, 0)
        saturation = c.value(.saturation, 1)
        shadows = c.value(.shadows, 0)
        highlights = c.value(.highlights, 0)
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
    case cut, fade, dip, white, push, wipe, zoom, leak, flare

    var label: String {
        switch self {
        case .cut: "Cut"
        case .fade: "Crossfade"
        case .dip: "Dip to black"
        case .white: "Dip to white"
        case .push: "Push"
        case .wipe: "Wipe"
        case .zoom: "Zoom"
        case .leak: "Light leak"
        case .flare: "Lens flare"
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

    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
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
    /** A speed that changes along the clip, multiplying [speed]; nil = steady. */
    var ramp: VideoSpeedRamp?
    /** A freeze frame: the picture at [sourceIn] held this many seconds, silent. */
    var hold: Double?
    /** Clockwise quarter turns and a left-right mirror the person added (on top of the file's own turn). */
    var turns: Int = 0
    var flip = false
    /** How this clip comes in over the previous one; nil = a plain cut. */
    var transition: VideoTransition?
    /** Left out: it takes no time on the timeline, and stays in the project. */
    var hidden = false
    /** What the frame shows around a picture of another shape: nothing (it is cropped), itself blurred, or a colour. */
    var fill: VideoFill = .crop
    /** Where the subject is, in the displayed picture; the frame follows it while [followOn]. */
    var follow: VideoTrack?
    var followOn = false
    /** Blurs and lights over a tracked part of the picture, drawn where the version shows covers. */
    var covers: [VideoCover] = []
    /** What RawBoy has looked for in the clip to cover it. */
    var searched: VideoCoverSearch?
    /** Steady the picture (by its motion data, or an analysis kept in the caches); zooms in by [VideoStabiliser.zoom]. */
    var stabilise = false
    /** The clip's own sound with the voice cleaned, mixed in by its amount. */
    var voice: VideoVoice?
    /** What shows where the speed lacks frames or leaves some out. */
    var between: VideoBetween = .recorded
    /** A copy of a stretch of the file with the frames [between] asks for. */
    var smooth: VideoSmoothCopy?
    /** Whether frames the camera left out are replaced by new ones, and the file that has those. */
    var patches = false
    var patched: VideoPatchCopy?
    /** How much the skin of the faces in it is smoothed, 0..1 (0 = not at all). */
    var retouch = 0.0
    /** Noise taken out of its picture, before the grade. */
    var denoise = VideoClipDenoise()
    /** Slowed or hurried sound keeps its pitch; otherwise it goes deep or high, as a tape does. */
    var keepPitch = true
    /** True while [speed] was set by "Every Recorded Frame" to follow the sequence's frame rate. */
    var conformed = false

    /** Seconds the clip lasts on the timeline. */
    var duration: Double {
        if let hold { return max(0, hold) }
        guard let ramp else { return max(0, sourceOut - sourceIn) / max(0.05, speed) }
        return ramp.segments(from: sourceIn, to: sourceOut, speed: speed).reduce(0) { $0 + $1.duration }
    }

    /** The pieces of the source the clip plays, each at one speed (one piece unless the speed changes along it). */
    var segments: [VideoSpeedSegment] {
        if hold != nil { return [] }
        if let ramp { return ramp.segments(from: sourceIn, to: sourceOut, speed: speed) }
        return [VideoSpeedSegment(from: sourceIn, to: sourceOut, speed: max(0.05, speed))]
    }

    /** The source time [within] seconds into the clip. */
    func sourceTime(at within: Double) -> Double {
        if hold != nil { return sourceIn }
        guard ramp != nil else { return sourceIn + min(max(within, 0), duration) * speed }
        var left = max(0, within)
        let all = segments
        for s in all {
            if left <= s.duration { return s.from + left * s.speed }
            left -= s.duration
        }
        return sourceOut
    }

    /** Source seconds that go by in a second of the video at source time [source]. */
    func rate(ofSource source: Double) -> Double { max(0.05, (segments.first { source <= $0.to } ?? segments.last)?.speed ?? 1) }

    /** How far into the clip source time [source] plays, held inside the clip. */
    func offset(ofSource source: Double) -> Double {
        if hold != nil { return 0 }
        let t = min(max(source, sourceIn), sourceOut)
        guard ramp != nil else { return (t - sourceIn) / max(0.05, speed) }
        var sum = 0.0
        for s in segments {
            if t <= s.to { return sum + max(0, t - s.from) / s.speed }
            sum += s.duration
        }
        return sum
    }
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
             flip, transition, ramp, hold, hidden, fill, follow, followOn, covers, searched, stabilise, voice, smooth, between, patches, patched, retouch, denoise, keepPitch, conformed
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
        ramp = c.value(.ramp, nil)
        hold = c.value(.hold, nil)
        hidden = c.value(.hidden, false)
        fill = c.value(.fill, .crop)
        follow = c.value(.follow, nil)
        followOn = c.value(.followOn, false)
        covers = c.value(.covers, [])
        searched = c.value(.searched, nil)
        stabilise = c.value(.stabilise, false)
        voice = c.value(.voice, nil)
        smooth = c.value(.smooth, nil)
        // Projects from before the choice had a switch on the copy.
        between = c.value(.between, smooth?.on == true ? .drawn : .recorded)
        patches = c.value(.patches, false)
        patched = c.value(.patched, nil)
        retouch = min(1, max(0, c.value(.retouch, 0)))
        denoise = c.value(.denoise, VideoClipDenoise())
        keepPitch = c.value(.keepPitch, true)
        conformed = c.value(.conformed, false)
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
    /** The part of the file used: from [sourceIn], for [length] seconds (nil = to its end). A loop repeats this part. */
    var sourceIn: Double = 0
    var length: Double?
    /** Speech (a voice-over): the other tracks duck under it, and it is what "without music" keeps. */
    var isVoice = false

    var name: String { (path as NSString).lastPathComponent }

    /** Seconds of the file used when the whole file is [fileDuration] long. */
    func used(of fileDuration: Double) -> Double {
        let left = max(0, fileDuration - sourceIn)
        return min(left, max(0, length ?? left))
    }

    init(path: String) { self.path = path }

    private enum CodingKeys: String, CodingKey {
        case id, path, start, volume, fadeIn, fadeOut, loop, duck, sourceIn, length, isVoice
    }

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
        sourceIn = c.value(.sourceIn, 0)
        length = c.value(.length, nil)
        isVoice = c.value(.isVoice, false)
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
    static let frameRates: [Double] = [23.976, 24, 25, 29.97, 30, 50, 59.94, 60]

    var version = 3
    var width = 1920
    var height = 1080
    /** Frames a second as people name them; [VideoRate.exact] has the broadcast rates' true value. */
    var fps = 30.0
    /** True while the size follows the first clip ("Automatic"); choosing a size by hand turns it off. */
    var automaticSize = true
    var clips: [VideoClip] = []
    var audio: [VideoAudio] = []
    /** Timeline times the person marked (M). */
    var markers: [VideoMarker] = []
    /** The part exported (I and O); nil = from the start / to the end. */
    var rangeIn: Double?
    var rangeOut: Double?
    /** The picture fades in from black and out to black over these many seconds. */
    var fadeIn: Double = 0
    var fadeOut: Double = 0
    /** The row above the clips: logos, second pictures, lights. */
    var overlays: [VideoOverlay] = []
    var titles: [VideoTitle] = []
    var captions = VideoCaptionSettings()
    /** What was said in each file, by path, in the file's own time: cuts don't lose it. */
    var transcripts: [String: VideoTranscript] = [:]
    /** Where someone speaks in each file, by path, as pairs of source seconds; the music ducks there. */
    var speech: [String: [[Double]]] = [:]
    /** The same edit in other shapes. */
    var versions: [VideoVersion] = []
    /** Whether the clips' covers are drawn (each version has its own answer). */
    var coversShown = true
    /** Faces or private parts are found and covered in every clip by themselves. */
    var autoCover: VideoAutoCover?
    /** Behind a picture that doesn't fill the frame, when its fill is a colour: `#RRGGBB`. */
    var background = "#000000"
    /** Even the finished video's loudness out to [VideoLoudness.target], peaks held at -1 dB. */
    var evenLoudness = false
    /** Clips the owner checked and marked "OK for Claude" (beside the clips, not an undo step). */
    var checked: [VideoClaudeCheck] = []

    init() {}

    /** A project of a newer RawBoy, with things in it this one doesn't know. */
    struct Newer: LocalizedError {
        var errorDescription: String? { "it was made with a newer RawBoy Desktop." }
    }

    private enum CodingKeys: String, CodingKey {
        case version, width, height, automaticSize, fps, clips, audio, music, markers, rangeIn, rangeOut, fadeIn, fadeOut,
             overlays, titles, captions, transcripts, speech, versions, coversShown, autoCover, background, evenLoudness,
             checked
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        // Read by halves it would be saved by halves: projects save themselves.
        if version > 3 { throw Newer() }
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1920
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1080
        fps = VideoRate.named(try c.decodeIfPresent(Double.self, forKey: .fps) ?? 30)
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
        markers = try c.decodeIfPresent([VideoMarker].self, forKey: .markers) ?? []
        rangeIn = try c.decodeIfPresent(Double.self, forKey: .rangeIn)
        rangeOut = try c.decodeIfPresent(Double.self, forKey: .rangeOut)
        fadeIn = try c.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0
        fadeOut = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0
        overlays = c.value(.overlays, [])
        titles = c.value(.titles, [])
        captions = c.value(.captions, VideoCaptionSettings())
        transcripts = c.value(.transcripts, [:])
        speech = c.value(.speech, [:])
        versions = c.value(.versions, [])
        coversShown = c.value(.coversShown, true)
        autoCover = c.value(.autoCover, nil)
        background = c.value(.background, "#000000")
        evenLoudness = c.value(.evenLoudness, false)
        checked = (try? c.decodeIfPresent(LossyDecodableArray<VideoClaudeCheck>.self, forKey: .checked))?.elements ?? []
        version = 3
        separateCopies()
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
        try c.encode(overlays, forKey: .overlays)
        try c.encode(titles, forKey: .titles)
        try c.encode(captions, forKey: .captions)
        try c.encode(transcripts, forKey: .transcripts)
        try c.encode(speech, forKey: .speech)
        try c.encode(versions, forKey: .versions)
        try c.encode(coversShown, forKey: .coversShown)
        try c.encodeIfPresent(autoCover, forKey: .autoCover)
        try c.encode(background, forKey: .background)
        try c.encode(evenLoudness, forKey: .evenLoudness)
        if !checked.isEmpty { try c.encode(checked, forKey: .checked) }
    }

    /** The sequence size a first clip of [width] × [height] gives: even pixels. */
    static func automaticSize(forPicture width: Double, _ height: Double) -> (width: Int, height: Int)? {
        guard width >= 2, height >= 2 else { return nil }
        return (Int(width / 2) * 2, Int(height / 2) * 2)
    }

    /** The shortest piece a split or trim may leave: one frame. */
    var minimumClip: Double { 1 / VideoRate.exact(fps) }

    /** [t] on the nearest frame of the sequence. */
    func onFrame(_ t: Double) -> Double {
        let rate = VideoRate.exact(fps)
        return (t * rate).rounded() / rate
    }

    /** Seconds clip [index] takes on the timeline: none while it is hidden. */
    func length(_ index: Int) -> Double { clips[index].hidden ? 0 : clips[index].duration }

    /** The shown clip before [index], if any. */
    func shownBefore(_ index: Int) -> Int? {
        guard index > 0 else { return nil }
        return clips[..<index].lastIndex { !$0.hidden }
    }

    /** The project as it plays: hidden clips and hidden rows left out. */
    var playing: VideoProject {
        var p = self
        p.clips.removeAll(where: \.hidden)
        p.overlays.removeAll(where: \.hidden)
        p.titles.removeAll(where: \.hidden)
        return p
    }

    /**
     * How much clip [index] overlaps the shown one before: its transition's length, at most half of either clip (so no
     * more than two clips ever show at once); 0 for the first clip and for cuts.
     */
    func overlap(_ index: Int) -> Double {
        guard clips.indices.contains(index), !clips[index].hidden, let before = shownBefore(index),
              let t = clips[index].transition, t.kind != .cut
        else { return 0 }
        return max(0, min(t.duration, 0.5 * min(clips[before].duration, clips[index].duration)))
    }

    /** Where each clip starts on the timeline (a hidden one where the clip after it would). */
    var starts: [Double] {
        var out: [Double] = []
        out.reserveCapacity(clips.count)
        var end = 0.0
        for i in clips.indices {
            let start = max(0, end - overlap(i))
            out.append(start)
            if !clips[i].hidden { end = start + clips[i].duration }
        }
        return out
    }

    var duration: Double {
        guard let last = clips.lastIndex(where: { !$0.hidden }) else { return 0 }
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
        let s = starts
        let shown = clips.indices.filter { !clips[$0].hidden }
        guard let i = shown.last(where: { s[$0] <= t + 1e-9 }) ?? shown.first else { return nil }
        return (i, clips[i].sourceTime(at: min(max(t - s[i], 0), clips[i].duration)))
    }

    /** Splits the clip under [t] in two; false when [t] is within a frame of a cut (nothing to split). */
    @discardableResult
    mutating func split(at t: Double) -> Bool {
        guard let (i, _) = locate(t) else { return false }
        return split(i, within: t - starts[i])
    }

    /** Cuts clip [i] [within] seconds after its start; false when that would leave less than a frame. */
    @discardableResult
    mutating func split(_ i: Int, within: Double) -> Bool {
        let clip = clips[i], s = clip.sourceTime(at: within)
        guard within >= minimumClip - 1e-9, clip.duration - within >= minimumClip - 1e-9 else { return false }
        var first = clip, second = clip
        first.fadeOut = 0
        second.id = UUID()
        second.transition = nil
        second.fadeIn = 0
        if let hold = clip.hold {
            first.hold = within
            second.hold = hold - within
        } else {
            first.sourceOut = s
            second.sourceIn = s
        }
        if let m = clip.motion {
            // The move carries on across the cut.
            let p = clip.hold != nil ? within / max(1e-9, clip.duration) : (s - clip.sourceIn) / max(1e-9, clip.sourceOut - clip.sourceIn)
            first.motion = VideoMotion(from: m.from, to: m.at(p))
            second.motion = VideoMotion(from: m.at(p), to: m.to)
        }
        clips.replaceSubrange(i...i, with: [first, second])
        for v in versions.indices { versions[v].copyClip(clip.id, to: second.id) }
        return true
    }

    /** Moves clip [index]'s start to source time [sourceTime], keeping at least a frame. */
    mutating func trimStart(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index), clips[index].hold == nil else { return }
        let c = clips[index]
        let hi = max(0, c.sourceOut - minimumClip * c.speed)
        clips[index].sourceIn = min(max(sourceTime, 0), hi)
    }

    /** Moves clip [index]'s end to source time [sourceTime], keeping at least a frame. */
    mutating func trimEnd(_ index: Int, to sourceTime: Double) {
        guard clips.indices.contains(index), clips[index].hold == nil else { return }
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

    /** Removes timeline items (clips, titles, overlays, audio tracks) matching [ids]; never touches files. */
    mutating func removeItems(_ ids: Set<UUID>) {
        clips.removeAll { ids.contains($0.id) }
        titles.removeAll { ids.contains($0.id) }
        overlays.removeAll { ids.contains($0.id) }
        audio.removeAll { ids.contains($0.id) }
    }

    /** Sets the incoming transition of clip [id] (`.cut` clears it). */
    mutating func setTransition(_ id: UUID, kind: VideoTransitionKind, duration: Double? = nil) {
        changeClip(id) { c in
            c.transition = kind == .cut ? nil : VideoTransition(
                kind: kind,
                duration: duration ?? c.transition?.duration ?? (kind == .leak || kind == .flare ? 1 : 0.5)
            )
        }
    }

    /** Appends [title]; when [autoPlace] is true, moves it clear of upright safe areas and captions in every version. */
    mutating func addTitle(_ title: VideoTitle, autoPlace: Bool = true) {
        titles.append(title)
        guard autoPlace else { return }
        // Under an app's buttons nobody would read it.
        for v in [nil] + versions.map(\.id) where applied(v).isUpright { freeWords(in: v, from: .upright, only: title.id) }
        for v in [nil] + versions.map(\.id) { liftOverCaptions(title.id, in: v) }
    }

    /** Adds a new version with the given dimensions and places upright words/captions clear of app buttons. */
    @discardableResult
    mutating func addVersion(name: String, width: Int, height: Int) -> VideoVersion {
        let v = VideoVersion(name: name, width: width, height: height)
        versions.append(v)
        if applied(v.id).isUpright {
            freeWords(in: v.id, from: .upright)
            // Captions that are still to be written start free of the apps' buttons as well.
            if versions[versions.count - 1].captionY == nil, transcripts.isEmpty || !captions.burnIn {
                setCaptionY(min(captions.y, VideoCaptionSettings.uprightY), in: v.id)
            }
        }
        return v
    }

    /** Adds a marker at [t], or removes the one within half a frame of it. */
    mutating func toggleMarker(at t: Double) {
        let half = 0.5 * minimumClip
        if let i = markers.firstIndex(where: { abs($0.time - t) <= half }) {
            markers.remove(at: i)
        } else {
            markers.append(VideoMarker(time: max(0, t)))
            markers.sort { $0.time < $1.time }
        }
    }

    /** The next marker or clip boundary after [t] (or before it when [forward] is false), for jumping the playhead. */
    func nextStop(after t: Double, forward: Bool) -> Double? {
        let s = starts
        var stops = markers.map(\.time) + s + [duration]
        stops += clips.indices.map { s[$0] + length($0) }
        let eps = 0.5 * minimumClip
        return forward ? stops.filter { $0 > t + eps }.min() : stops.filter { $0 < t - eps }.max()
    }

    // MARK: Files

    /** The project with every path written relative to [folder] where the file sits inside it (saved form). */
    func relativized(to folder: URL) -> VideoProject { mappingPaths { Self.relativePath($0, from: folder) } }

    /** The project with every relative path resolved against [folder] (the form the editor works with). */
    func resolved(from folder: URL) -> VideoProject { mappingPaths { Self.absolutePath($0, from: folder) } }

    /** The project with [change] applied to every file it names. */
    func mappingPaths(_ change: (String) -> String) -> VideoProject {
        var p = self
        func fix(_ c: inout VideoClip) {
            c.path = change(c.path)
            if let f = c.voice?.path { c.voice?.path = change(f) }
            if let f = c.smooth?.path { c.smooth?.path = change(f) }
            if let f = c.patched?.path { c.patched?.path = change(f) }
        }
        for i in p.clips.indices { fix(&p.clips[i]) }
        for i in p.overlays.indices where !p.overlays[i].clip.path.isEmpty { fix(&p.overlays[i].clip) }
        for i in p.audio.indices { p.audio[i].path = change(p.audio[i].path) }
        p.transcripts = Dictionary(p.transcripts.map { (change($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        p.speech = Dictionary(p.speech.map { (change($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        for i in p.checked.indices { p.checked[i].path = change(p.checked[i].path) }
        return p
    }

    /** The files the person put in (not the copies RawBoy made), each once. */
    var sourcePaths: [String] {
        var seen = Set<String>()
        let all = clips.map(\.path) + overlays.map(\.clip.path).filter { !$0.isEmpty } + audio.map(\.path)
        return all.filter { seen.insert($0).inserted }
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
