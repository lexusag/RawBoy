import Foundation

/**
 * Where a shot lives from the shutter until Photos has it, so that no step in between can lose it (the app killed
 * for memory, a crash, Photos refusing the file, the GPU gone while the app is in the background).
 *
 * Two folders in Application Support (kept out of the backup):
 *  - `queued`: a captured raw (or a lens without RAW's JPEG) that is not developed yet. After a crash the ones left
 *    here are saved as they are (`recoverQueued`): the develop is lost, the raw isn't.
 *  - `recording`: the video being recorded; after a crash the playable ones move to `ready`, the rest are dropped.
 *  - `ready`: a finished file waiting for Photos (the JPEG, the DNG with its preview, a rescued raw, a video). A file
 *    leaves it only once Photos has it; the ones left are what "Retry" saves.
 *
 * Pure Foundation, so the engine tests compile it.
 */
enum UnsavedStore {
    enum Kind { case raw, photo, video }

    /** Root for tests: they point it at a temporary folder. */
    nonisolated(unsafe) static var root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Unsaved", isDirectory: true)

    static var queued: URL { directory("queued") }
    static var ready: URL { directory("ready") }
    /**
     * The video being recorded, and what a crash left of one. Fragmented MP4 (`VideoRecorder.movieFragmentInterval`),
     * so a file cut off by a kill or a dead battery still plays up to its last fragment. A finished recording moves to
     * `ready` through `stage` like any other file.
     */
    static var recording: URL { directory("recording") }

    private static func directory(_ name: String) -> URL {
        var dir = root.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        return dir
    }

    /** The file extension a captured file's bytes call for: DNG (TIFF), JPEG or HEIF. */
    static func fileExtension(of data: Data) -> String {
        if data.count >= 2, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 { return "jpg" }
        if data.count >= 12, data[data.startIndex + 4...data.startIndex + 7].elementsEqual("ftyp".utf8) { return "heic" }
        return "dng"
    }

    /** Writes a captured file into `queued` (atomically: a half-written file must not look like a shot). */
    static func store(_ data: Data, name: String) throws -> URL {
        let url = queued.appendingPathComponent(name + "." + fileExtension(of: data))
        try data.write(to: url, options: .atomic)
        return url
    }

    /** Moves [file] into `ready`, the folder Retry saves from. Returns its new place. */
    static func stage(_ file: URL) throws -> URL {
        let target = ready.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    /** A free name in `ready` for a file the develop writes itself. */
    static func readyURL(name: String, ext: String) -> URL { ready.appendingPathComponent(name + "." + ext) }

    static func kind(of url: URL) -> Kind {
        switch url.pathExtension.lowercased() {
        case "dng": .raw
        case "mov", "mp4", "m4v": .video
        default: .photo
        }
    }

    static func files(in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /**
     * After a crash or a kill: whatever is still in `queued` was captured but never developed. Moves it to `ready`
     * (it is saved as it is) and returns how many files that was.
     */
    @discardableResult
    static func recoverQueued() -> Int {
        var n = 0
        for file in files(in: queued) where (try? stage(file)) != nil { n += 1 }
        return n
    }

    /** Free space for new shots, in bytes (the system's own "important usage" figure where it has one). */
    static func freeBytes() -> Int64 {
        let values = try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }
}
