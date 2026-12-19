import Foundation

/**
 * What a timelapse is on disk: one folder `<id>.rbtl` in Application Support (not the cache, kept out of the backup),
 * one item in the gallery, whatever is inside. Frames of a RAW timelapse (later) never go to Photos: only a finished
 * export does. Version 1 holds the quick kind: `source.mov`, a cover and the manifest.
 *
 *     <id>.rbtl/
 *         manifest.json   version, kind, size, fps, edits, state
 *         source.mov      quick: the recording (no sound); later `frames/` of DNG or JPEG XL
 *         cover.jpg       first frame for the gallery tile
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

    var speed = 8
    /** Trim as fractions of the source: 0...1. */
    var trimStart = 0.0
    var trimEnd = 1.0
    var loop = false
    var crop = Crop.original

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
        let base = keptSeconds(sourceDuration: sourceDuration) / Double(max(1, speed))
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

    /** Takes a crash left: folders in state `recording`. They are removed on launch (the video is in `Unsaved`). */
    static func removeUnfinished() {
        ensureRoot()
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.pathExtension == "rbtl" {
            let id = folder.deletingPathExtension().lastPathComponent
            if load(id)?.state != .ready { try? FileManager.default.removeItem(at: folder) }
        }
    }

    static func delete(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    /** Bytes the package takes on disk. */
    static func bytes(of id: String) -> Int64 {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder(id), includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return urls.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }
}
