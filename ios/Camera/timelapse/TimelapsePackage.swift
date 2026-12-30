import Foundation

/**
 * What a timelapse is on disk: one folder `<id>.rbtl` in Application Support (not the cache, kept out of the backup),
 * one item in the gallery, whatever is inside. Frames of a RAW timelapse never go to Photos: only a finished export does.
 *
 *     <id>.rbtl/
 *         manifest.json   version, kind, size, fps, edits, state
 *         source.mov      quick: the recording (no sound)
 *         frames/         RAW series: 00000.dng, 00001.dng... (.heic or .jpg when shot so; on a drive of its own when the manifest has a `drive`)
 *         frames.jsonl    RAW series: a line per frame (IntervalFrame), added after its file
 *         clip.mov        RAW series: the last video exported, for "Keep only the video"
 *         cover.jpg       first frame for the gallery tile
 *         compress.json   RAW series: the frames whose compression failed, while it goes on (SeriesCompressor)
 *         motion.bin      (later) the phone's motion for stabilization
 *
 * No UIKit, so the engine tests compile it.
 */
struct TimelapseManifest: Codable, Equatable {
    enum Kind: String, Codable { case quick, rawFrames, stills }

    /** Where in its life the package is: `recording` is a take that never finished (a crash). */
    enum State: String, Codable { case recording, ready }

    var version = 1
    var kind: Kind
    var id: String
    var created: Date
    var state: State = .recording
    /** Length of the source in seconds (quick), or frames / fps (later kinds). */
    var duration: Double = 0
    var frameCount: Int = 0
    var fps: Double = 30
    var width: Int = 0
    var height: Int = 0
    var bytes: Int64 = 0
    /** Whether an export (video to Photos, GIF, a share) ever finished: only a hint, the original stays either way. */
    var exported = false
    var edits = TimelapseEdits()
    /** A RAW series: how it was shot and how it is edited. Nil for the quick kind (and in packages written before it). */
    var series: Series?

    struct Series: Codable, Equatable {
        /** Seconds between frames. */
        var interval: Int
        /** Frames that were planned, 0 = until stopped. */
        var planned: Int
        var format: IntervalFormat
        var smooth = false
        /**
         * The frames are to be stored as lossy JPEG XL once the series is over: the Compress RAW setting as it was at the
         * start. False: that is done. Nil: not asked for.
         */
        var compress: Bool?
        /** Why it ended; nil while it runs (or a crash: `removeUnfinished` puts `interrupted`). */
        var ended: IntervalEnd?
        /** The folder of the frames on an external drive, as a bookmark, and the drive's name; nil = in the package. */
        var drive: Data?
        var driveName: String?
        /** The camera's settings the frames are developed with, as the photo editor stores them (Edits.encodeFull). */
        var shot: String?
        /** The look they were shot with (LookPick.text). */
        var look: String?
        /** How the frames are decoded and rendered besides (RenderContext as JSON). */
        var context: String?
        /** The same as `shot` after the person's edits; nil = as shot. */
        var edited: String?
        /** Frames a second of the clip, and which frames it takes: every one, every 2nd, every 4th. */
        var fps = IntervalForecast.clipFps
        var every = 1
        /** Trim as fractions of the frames: 0...1. */
        var trimStart = 0.0
        var trimEnd = 1.0

        /** The finished files kept (`SeriesExportKind`), by kind, and the edits each was made with: asked for again, nothing is rendered. */
        var made: [String: String]?

        static let rates = [24, 25, 30]
        static let steps = [1, 2, 4]

        /** What the editor changes, taken over from [other]; how the series was shot stays as it is here. */
        mutating func takeEdits(from other: Series) {
            edited = other.edited
            fps = other.fps
            every = other.every
            trimStart = other.trimStart
            trimEnd = other.trimEnd
        }

        /** Indices into [count] frames that the clip shows, after the trim and the thinning. Never empty while there are frames. */
        func picked(count: Int) -> [Int] {
            guard count > 0 else { return [] }
            let first = min(max(Int((trimStart * Double(count)).rounded(.down)), 0), count - 1)
            let last = min(max(Int((trimEnd * Double(count)).rounded(.up)) - 1, first), count - 1)
            return Array(stride(from: first, through: last, by: max(1, every)))
        }

        func clipSeconds(count: Int) -> Double { Double(picked(count: count).count) / Double(max(1, fps)) }
    }

    var isSeries: Bool { kind == .rawFrames && series != nil }
}

extension TimelapseManifest: Identifiable {}

/** The quick edits of one timelapse. They only describe a render: the source is never changed. */
struct TimelapseEdits: Codable, Equatable {
    enum Crop: String, Codable, CaseIterable {
        case original, portrait9x16, square, portrait4x5

        /** Width over height of the cut, nil = the whole frame. */
        var aspect: Double? {
            switch self {
            case .original: nil
            case .portrait9x16: 9.0 / 16.0
            case .square: 1
            case .portrait4x5: 4.0 / 5.0
            }
        }

        /** The next one in the cycle a tap on the tool takes. */
        var next: Crop {
            let all = Crop.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    /** Speeds on offer: the output is the source this many times faster. */
    static let speeds = [2, 4, 8, 15, 30]
    /** A loop for a video file: the clip this many times in a row (a GIF has its own endless loop flag). */
    static let loopRepeats = 3
    /** Shortest piece the trim may leave, in source seconds. */
    static let minTrim = 0.5

    /** How much the camera's shake is taken out: the picture is cut a little to hide the moving borders. */
    enum Stabilize: String, Codable, CaseIterable {
        case off, light, strong

        /** Zoom the stabilized picture gets, and the frames either side the camera's path is averaged over. */
        var zoom: Double {
            switch self {
            case .off: 1
            case .light: 1.06
            case .strong: 1.12
            }
        }

        var radius: Int {
            switch self {
            case .off: 0
            case .light: 8
            case .strong: 24
            }
        }

        var next: Stabilize {
            let all = Stabilize.allCases
            return all[(all.firstIndex(of: self)! + 1) % all.count]
        }
    }

    /** Longest run of source frames blended into one picture by Motion blur (a 360 degree shutter at 100). */
    static let maxBlurFrames = 32
    /** Motion blur needs a gap between pictures to fill: from this speed on. */
    static let minBlurSpeed = 4

    var speed = 8
    /** Trim as fractions of the source: 0...1. */
    var trimStart = 0.0
    var trimEnd = 1.0
    var loop = false
    var crop = Crop.original
    /** Forwards, then backwards: the clip twice as long, one cycle (a loop repeats the cycle). */
    var boomerang = false
    /** A film look's id (`FilmLooks`), nil = no film, and how much of it: 0...100. */
    var film: String?
    var filmStrength = 100
    var stabilize = Stabilize.off
    /** 0...100: how much of the gap between two pictures is blended in. */
    var motionBlur = 0

    init() {}

    // The manifests written before these fields existed decode with their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        speed = try c.decodeIfPresent(Int.self, forKey: .speed) ?? 8
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0
        trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd) ?? 1
        loop = try c.decodeIfPresent(Bool.self, forKey: .loop) ?? false
        crop = try c.decodeIfPresent(Crop.self, forKey: .crop) ?? .original
        boomerang = try c.decodeIfPresent(Bool.self, forKey: .boomerang) ?? false
        film = try c.decodeIfPresent(String.self, forKey: .film)
        filmStrength = try c.decodeIfPresent(Int.self, forKey: .filmStrength) ?? 100
        stabilize = try c.decodeIfPresent(Stabilize.self, forKey: .stabilize) ?? .off
        motionBlur = try c.decodeIfPresent(Int.self, forKey: .motionBlur) ?? 0
    }

    /** Source frames blended into each picture: 1 = none. */
    var blurFrames: Int {
        guard speed >= Self.minBlurSpeed, motionBlur > 0 else { return 1 }
        let k = Int((Double(speed) * Double(min(100, motionBlur)) / 100).rounded())
        return min(Self.maxBlurFrames, max(1, k))
    }

    /** Whether the render goes through the frame by frame pipeline (the plain composition cannot do these). */
    var needsFrameRender: Bool {
        boomerang || film != nil || stabilize != .off || blurFrames > 1
    }

    /** Whether the render has to touch every pixel in a way that takes real time (not a cut and a re-encode). */
    var isHeavy: Bool { film != nil || stabilize != .off || blurFrames > 1 }

    /** Trim with the minimum length kept and both ends inside the source. */
    func clampedTrim(duration: Double) -> (start: Double, end: Double) {
        guard duration > 0 else { return (0, 1) }
        let minFraction = min(1, Self.minTrim / duration)
        var s = min(max(trimStart, 0), 1)
        var e = min(max(trimEnd, 0), 1)
        if e - s < minFraction {
            if s + minFraction <= 1 { e = s + minFraction } else { s = e - minFraction }
        }
        return (max(0, s), min(1, e))
    }

    /** Source seconds that stay after the trim. */
    func keptSeconds(sourceDuration: Double) -> Double {
        let t = clampedTrim(duration: sourceDuration)
        return (t.end - t.start) * sourceDuration
    }

    /** Length of the render: the kept piece at `speed`, repeated for a loop when [forVideo]. */
    func outputSeconds(sourceDuration: Double, forVideo: Bool = true) -> Double {
        var base = keptSeconds(sourceDuration: sourceDuration) / Double(max(1, speed))
        if boomerang { base *= 2 }
        return forVideo && loop ? base * Double(Self.loopRepeats) : base
    }

    /** The picture size after the crop: the largest rectangle of that shape inside the frame, even numbers (encoders). */
    func croppedSize(width: Int, height: Int) -> (width: Int, height: Int) {
        guard let aspect = crop.aspect, width > 0, height > 0 else { return (width, height) }
        let frame = Double(width) / Double(height)
        var w = Double(width)
        var h = Double(height)
        if frame > aspect { w = h * aspect } else { h = w / aspect }
        return (max(2, Int(w) / 2 * 2), max(2, Int(h) / 2 * 2))
    }
}

/** A rough size of a GIF of `frames` pictures of `width` x `height`: dithered photos land around 0.3 byte a pixel. */
enum TimelapseGifEstimate {
    static let bytesPerPixel = 0.3
    /** A GIF over this many seconds is cut: the file runs into the hundreds of MB. */
    static let maxSeconds = 30.0

    static func bytes(frames: Int, width: Int, height: Int) -> Int64 {
        Int64(Double(frames) * Double(width) * Double(height) * bytesPerPixel)
    }
}

/** Free space rules of a take: stop before the phone has none left, refuse to start with less than the floor. */
enum TimelapseLimits {
    /** Longest quick take, in seconds. */
    static let maxSeconds = 5 * 60
    /** A take starts only with this much free space, and stops when it falls under it. */
    static let freeFloor: Int64 = 1_000_000_000
    /** Bytes a second of the recording takes at its bitrate. */
    static func bytesPerSecond(bitrate: Int) -> Int64 { Int64(bitrate / 8) }

    /** How many more seconds fit before the floor, at `bitrate`; capped by what is left of the 5 minutes. */
    static func secondsLeft(freeBytes: Int64, bitrate: Int, elapsed: Int = 0) -> Int {
        let room = max(0, freeBytes - freeFloor)
        let bySpace = Int(room / max(1, bytesPerSecond(bitrate: bitrate)))
        return max(0, min(bySpace, maxSeconds - elapsed))
    }
}

/** The packages on disk. */
enum TimelapseStore {
    /** Root for tests: they point it at a temporary folder. */
    nonisolated(unsafe) static var root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Timelapses", isDirectory: true)

    static let manifestName = "manifest.json"
    static let sourceName = "source.mov"
    static let coverName = "cover.jpg"
    static let framesName = "frames"
    static let frameLogName = "frames.jsonl"

    /** The series being shot now: no sweep touches it, however long it runs. Main thread only. */
    nonisolated(unsafe) static var live: String?
    /** A timelapse's editor is on screen. Main thread only. */
    nonisolated(unsafe) static var editorOpen = false

    private static func ensureRoot() {
        guard !FileManager.default.fileExists(atPath: root.path) else { return }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id + ".rbtl", isDirectory: true) }
    static func sourceURL(_ id: String) -> URL { folder(id).appendingPathComponent(sourceName) }
    static func coverURL(_ id: String) -> URL { folder(id).appendingPathComponent(coverName) }
    static func framesURL(_ id: String) -> URL { folder(id).appendingPathComponent(framesName, isDirectory: true) }

    /** Where the finished file of [kind] is kept. */
    static func madeURL(_ id: String, _ kind: SeriesExportKind) -> URL { folder(id).appendingPathComponent(kind.fileName) }

    /** The video that stays when the originals go: the 4K one, unless only a 1080p one was made or that one shows newer edits. */
    static func clipURL(_ id: String) -> URL {
        let final = madeURL(id, .final), fast = madeURL(id, .fast)
        func date(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        guard let fastDate = date(fast) else { return final }
        guard let finalDate = date(final) else { return fast }
        let made = load(id)?.series?.made ?? [:]
        let same = made[SeriesExportKind.final.rawValue] == made[SeriesExportKind.fast.rawValue]
        return same || finalDate >= fastDate ? final : fast
    }

    // MARK: - Series

    /** The frames in [folder], in the order they were shot. */
    static func frames(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
            // A Mac leaves "._00001.dng" beside the frames of a drive it has opened.
            .filter { url in
                IntervalFormat.allCases.contains { $0.fileExtension == url.pathExtension.lowercased() } && !url.lastPathComponent.hasPrefix("._")
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /** What was noted about each frame, by its number; a line cut short by a crash is left out. */
    static func frameLog(_ id: String) -> [Int: IntervalFrame] {
        guard let data = try? Data(contentsOf: folder(id).appendingPathComponent(frameLogName)) else { return [:] }
        let decoder = JSONDecoder()
        return data.split(separator: UInt8(ascii: "\n")).reduce(into: [:]) { log, line in
            if let f = try? decoder.decode(IntervalFrame.self, from: Data(line)) { log[f.n] = f }
        }
    }

    /** Adds a frame's line; the log is never rewritten, so a crash costs one line at most. */
    static func log(_ frame: IntervalFrame, to id: String) throws {
        var line = try JSONEncoder().encode(frame)
        line.append(UInt8(ascii: "\n"))
        let url = folder(id).appendingPathComponent(frameLogName)
        guard let handle = try? FileHandle(forWritingTo: url) else { return try line.write(to: url) }
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /**
     * A finished series with only its last exported video left: the frames go, and it is a quick timelapse of that video from
     * then on. Nothing is deleted before the video and the new manifest are in place.
     */
    static func keepOnlyVideo(_ id: String, duration: Double, fps: Double, frames: Int, width: Int, height: Int) throws -> TimelapseManifest {
        guard var m = load(id), FileManager.default.fileExists(atPath: clipURL(id).path) else { throw CocoaError(.fileNoSuchFile) }
        try? FileManager.default.removeItem(at: sourceURL(id))
        // A copy (which takes no room of its own): until the manifest speaks of it the series needs its video where it is.
        try FileManager.default.copyItem(at: clipURL(id), to: sourceURL(id))
        m.kind = .quick
        m.series = nil
        m.edits = TimelapseEdits()
        // The clip is at its speed already.
        m.edits.speed = 1
        m.duration = duration
        m.fps = fps
        m.frameCount = frames
        m.width = width
        m.height = height
        m.bytes = Int64((try? sourceURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        do {
            try save(m)
        } catch {
            try? FileManager.default.removeItem(at: sourceURL(id))
            throw error
        }
        try? FileManager.default.removeItem(at: framesURL(id))
        try? FileManager.default.removeItem(at: folder(id).appendingPathComponent(frameLogName))
        for kind in SeriesExportKind.allCases { try? FileManager.default.removeItem(at: madeURL(id, kind)) }
        return m
    }

    /** What a crash or a closed app left of a series becomes one that was interrupted: its frames are all there. */
    private static func recovered(_ manifest: TimelapseManifest) -> TimelapseManifest? {
        guard var series = manifest.series else { return nil }
        let files = frames(in: framesURL(manifest.id))
        // On a drive that may not be connected now: the log says how many there are, and their size.
        let log = series.drive == nil ? [:] : frameLog(manifest.id)
        let count = series.drive == nil ? files.count : log.count
        guard count > 0 else { return nil }
        var kept = manifest
        series.ended = .interrupted
        kept.series = series
        kept.frameCount = count
        kept.duration = Double(count) / Double(max(1, series.fps))
        kept.bytes = series.drive == nil ? bytes(of: manifest.id) : log.values.reduce(0) { $0 + ($1.bytes ?? 0) }
        kept.state = .ready
        return kept
    }

    /** A new package folder with its first manifest (state `recording`). */
    @discardableResult
    static func create(kind: TimelapseManifest.Kind = .quick, now: Date = Date()) throws -> TimelapseManifest {
        ensureRoot()
        var id = "TL_" + stamp(now)
        var n = 2
        while FileManager.default.fileExists(atPath: folder(id).path) {
            id = "TL_" + stamp(now) + "_\(n)"
            n += 1
        }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let manifest = TimelapseManifest(kind: kind, id: id, created: now)
        try save(manifest)
        return manifest
    }

    /** What a timelapse's recording is called while it is being written, so one a crash left is told from a video. */
    static let recordingPrefix = "TL_"
    static func isRecording(_ file: URL) -> Bool { file.lastPathComponent.hasPrefix(recordingPrefix) }

    /**
     * A recording a crash left becomes a package of its own (unprobed: the caller fills in what it can read), so a
     * timelapse never ends up in Photos as a plain video. Throws when it could not be moved: the file stays where it was.
     */
    static func adopt(_ file: URL, now: Date = Date()) throws -> TimelapseManifest {
        var manifest = try create(now: now)
        do {
            try FileManager.default.moveItem(at: file, to: sourceURL(manifest.id))
        } catch {
            delete(manifest.id)
            throw error
        }
        manifest.bytes = Int64((try? sourceURL(manifest.id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        manifest.state = .ready
        try? save(manifest)  // not saved: `removeUnfinished` lists it later
        return manifest
    }

    static func save(_ manifest: TimelapseManifest) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: folder(manifest.id).appendingPathComponent(manifestName), options: .atomic)
    }

    static func load(_ id: String) -> TimelapseManifest? {
        guard let data = try? Data(contentsOf: folder(id).appendingPathComponent(manifestName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(TimelapseManifest.self, from: data)
    }

    /** Every finished package, newest first. A take that never finished (no source) is not listed. */
    static func list() -> [TimelapseManifest] {
        ensureRoot()
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders
            .filter { $0.pathExtension == "rbtl" }
            .compactMap { load($0.deletingPathExtension().lastPathComponent) }
            .filter { $0.state == .ready }
            .sorted { $0.created > $1.created }
    }

    /** A package younger than this is a take being kept right now (`keepTimelapse`), never a crash leftover. */
    static let youngSeconds: TimeInterval = 120

    /**
     * Takes a crash left: folders in state `recording` without a source (nothing to lose). One that already holds
     * `source.mov` is kept and becomes `ready` (the video would be lost), and so is any package younger than
     * `youngSeconds`, so a launch-time sweep never removes the folder a concurrent `keepTimelapse` is filling.
     */
    static func removeUnfinished(now: Date = Date()) {
        ensureRoot()
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.pathExtension == "rbtl" {
            let id = folder.deletingPathExtension().lastPathComponent
            // Only a manifest that says `recording` is a crash leftover; an unreadable one is kept.
            guard id != live, let manifest = load(id), manifest.state == .recording else { continue }
            // A RAW series is its frames: kept from the first one on, however young (the app may be opened right after a crash).
            if manifest.kind == .rawFrames, let kept = recovered(manifest) {
                try? save(kept)
                continue
            }
            if now.timeIntervalSince(manifest.created) < youngSeconds { continue }
            if FileManager.default.fileExists(atPath: sourceURL(id).path) {
                // Its video is there, only the last manifest never got written (no space, the app was killed): listed
                // from now on, unprobed (the tile shows zeros), or nobody would ever see the take again.
                var kept = manifest
                kept.state = .ready
                kept.bytes = Int64((try? sourceURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                try? save(kept)
                continue
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /** Bytes the package takes on disk. */
    static func bytes(of id: String) -> Int64 {
        // With the frames of a series, a folder further down.
        guard let files = FileManager.default.enumerator(at: folder(id), includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var sum: Int64 = 0
        for case let url as URL in files {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            sum += Int64(v.fileSize ?? 0)
        }
        return sum
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}
