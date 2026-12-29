import AVFoundation
import Foundation
import Photos
import RawBoyEngine

/**
 * The shutter presses whose shot isn't in the develop queue yet (the camera is still capturing it): they count against
 * the queue's limit, so rapid taps can't all pass it and hold their raws in memory at once.
 */
struct ShotSlots {
    private(set) var reserved = 0

    func isFull(queued: Int, max: Int) -> Bool { queued + reserved >= max }
    mutating func reserve() { reserved += 1 }
    mutating func release() { reserved = Swift.max(0, reserved - 1) }
}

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
 * A shot that stays in RawBoy (Settings › Saving › Save to) waits in folders of its own, `queuedInApp` and `recordingInApp`:
 * where a file is says where it goes, also after a crash and whatever the setting is by then. Finished, it moves straight into
 * `InAppLibrary`, never into `ready`: everything there goes to Photos.
 *
 * No UIKit, so the engine tests compile it.
 */
enum UnsavedStore {
    enum Kind { case raw, photo, video }

    /** Root for tests: they point it at a temporary folder. */
    nonisolated(unsafe) static var root: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Unsaved", isDirectory: true)

    static var queued: URL { directory("queued") }
    static var ready: URL { directory("ready") }
    /** As `queued` and `recording`, for what stays in RawBoy. */
    static var queuedInApp: URL { directory("queued-inapp") }
    static var recordingInApp: URL { directory("recording-inapp") }

    /** Whether [file], a captured shot or a recording, stays in RawBoy. */
    static func staysInApp(_ file: URL) -> Bool { [queuedInApp, recordingInApp].contains { isIn($0, file) } }

    private static func isIn(_ folder: URL, _ file: URL) -> Bool {
        file.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
            == folder.standardizedFileURL.resolvingSymlinksInPath().path
    }
    /**
     * The video being recorded, and what a crash left of one. Fragmented MP4 (`VideoRecorder.movieFragmentInterval`),
     * so a file cut off by a kill or a dead battery still plays up to its last fragment. A finished recording moves to
     * `ready` through `stage` like any other file.
     */
    static var recording: URL { directory("recording") }
    /**
     * Files the develop makes for a shot (the DNG with its preview embedded) while it runs. Not `ready`: Retry saves
     * everything there that isn't busy, and a file the develop is still writing would be picked up (saved and deleted)
     * before the shot's own save. `PhotoSaver` moves it into `ready` through `stage`, which marks it busy in the same
     * step.
     */
    static var developed: URL { directory("developed") }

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

    /**
     * Writes a captured file into `queued`, or `queuedInApp` when the shot stays [inApp] (atomically: a half-written file must not look like a shot). Replaces a
     * file of the same name, so shot names must come from `uniqueName`.
     */
    static func store(_ data: Data, name: String, inApp: Bool) throws -> URL {
        let url = (inApp ? queuedInApp : queued).appendingPathComponent(name + "." + fileExtension(of: data))
        try data.write(to: url, options: .atomic)
        return url
    }

    private static let handedOutLock = NSLock()
    nonisolated(unsafe) private static var handedOut: Set<String> = []

    /**
     * A name for a new shot or video that no file in `InAppLibrary`, `queued`, `ready` or `recording` uses (any extension) and that was
     * not handed out before: [base], else `base_2`, `base_3`... Names are timestamps to the second, so two shots in one
     * second collide; and two captures can be in flight before either file exists, so every name returned is remembered
     * for the session (plus [taken], for callers that know of others). `recording` counts too: a new recording must
     * never reuse the path of one that is still being finished (its writer would delete that file).
     */
    static func uniqueName(_ base: String, taken: Set<String> = []) -> String {
        handedOutLock.lock()
        defer { handedOutLock.unlock() }
        let used = Set([queued, queuedInApp, ready, recording, recordingInApp].flatMap(files)
            .map { $0.deletingPathExtension().lastPathComponent })
        let inApp = InAppLibrary.shared.stems()
        var name = base
        var n = 2
        while used.contains(name) || taken.contains(name) || handedOut.contains(name)
            || inApp.contains(GalleryPairing.stem(of: name + ".x")) {
            name = "\(base)_\(n)"
            n += 1
        }
        handedOut.insert(name)
        return name
    }

    /** Forgets what `uniqueName` handed out (tests only: they reuse names under a fresh root). */
    static func resetHandedOutNames() {
        handedOutLock.lock()
        handedOut.removeAll()
        handedOutLock.unlock()
    }

    /** Moves [file] into `ready`, the folder Retry saves from. Returns its new place. */
    static func stage(_ file: URL) throws -> URL {
        // The develop writes some files straight into `ready`: removing the "older" file of that name would delete
        // the file itself.
        if isIn(ready, file) { return file }
        let target = ready.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }

    /** A free name in `ready` for a file the develop writes itself. */
    static func readyURL(name: String, ext: String) -> URL { ready.appendingPathComponent(name + "." + ext) }

    /** Where the develop writes a file for a shot (see `developed`). */
    static func developedURL(name: String, ext: String) -> URL { developed.appendingPathComponent(name + "." + ext) }

    /**
     * Writes a shot's compressed DNG into `developed` as [name].dng and returns its place. The original raw is deleted for it, by the
     * shot's save or by `recoverQueued`, so it gets that name only once it was read back from the disk and decoded, at about [pixels]
     * (the original's size). Until then it has a name that nothing takes for a shot's file; a file that fails is deleted.
     */
    static func storeCompressed(_ dng: Data, name: String, pixels: Int) throws -> URL {
        let target = developedURL(name: name, ext: "dng")
        let part = developedURL(name: name, ext: "dng.part")
        defer { try? FileManager.default.removeItem(at: part) }
        try dng.write(to: part, options: .atomic)
        let back = try Data(contentsOf: part, options: .mappedIfSafe)
        guard back == dng else { throw CocoaError(.fileReadCorruptFile) }
        let image = try RawImage.open(data: back)
        let size = image.width * image.height
        image.close()
        guard abs(size - pixels) <= pixels / 10 else { throw CocoaError(.fileReadCorruptFile) }
        guard rename(part.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return target
    }

    static func kind(of url: URL) -> Kind {
        switch url.pathExtension.lowercased() {
        case "dng": .raw
        case "mov", "mp4", "m4v": .video
        default: .photo
        }
    }

    /** Whether a video file plays: a fragmented MP4 cut short does up to its last fragment, an empty shell doesn't. */
    static func isPlayable(_ file: URL) async -> Bool {
        let asset = AVURLAsset(url: file)
        return (try? await asset.load(.isPlayable, .duration)).map { $0.0 && $0.1.seconds > 0 } ?? false
    }

    /**
     * Whether Photos' `error` would meet every other file too (no access, no space, no library), so Retry stops at it.
     * Anything else is about that one file, and the files after it are still offered.
     */
    static func stopsRetry(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == PHPhotosErrorDomain, let code = PHPhotosError.Code(rawValue: e.code) {
            switch code {
            case .accessUserDenied, .accessRestricted, .notEnoughSpace, .libraryVolumeOffline,
                 .relinquishingLibraryBundleToWriter, .switchingSystemPhotoLibrary:
                return true
            default:
                return false
            }
        }
        return e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError
    }

    /**
     * Groups Retry's files: a developed photo and the DNG of the same shot (`IMG_x-<jpegSuffix>.jpg` + `IMG_x.dng`)
     * become `[photo, dng]`, saved as one Photos asset; every other file is a group of its own. Order follows [files].
     */
    static func retryGroups(_ files: [URL], jpegSuffix: String) -> [[URL]] {
        var rawByStem: [String: URL] = [:]
        for file in files where kind(of: file) == .raw {
            let key = GalleryPairing.stem(of: file.lastPathComponent, jpegSuffix: jpegSuffix)
            if rawByStem[key] == nil { rawByStem[key] = file }
        }
        var paired: Set<URL> = []
        var pairOf: [URL: URL] = [:]
        for file in files where kind(of: file) == .photo {
            let key = GalleryPairing.stem(of: file.lastPathComponent, jpegSuffix: jpegSuffix)
            if let raw = rawByStem[key], !paired.contains(raw) {
                paired.insert(raw)
                pairOf[file] = raw
            }
        }
        var groups: [[URL]] = []
        for file in files {
            if let raw = pairOf[file] {
                groups.append([file, raw])
            } else if !paired.contains(file) {
                groups.append([file])
            }
        }
        return groups
    }

    static func files(in folder: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /**
     * After a crash or a kill: whatever is still in `queued` was captured but never developed. Moves it to `ready`
     * (it is saved as it is) and returns how many files that was. Two cases are not a raw to rescue:
     *  - `ready` already holds a file of the same name: the shot's DNG got there (its own move, or the developed DNG
     *    with the preview) and the app went before the raw was deleted; staging the raw would replace that file, or save
     *    the shot twice. The raw is dropped.
     *  - the develop finished the DNG with the preview in `developed` but the app went before it moved: that DNG goes to
     *    `ready` in place of the plain raw.
     * A shot that stays in RawBoy goes into `InAppLibrary` by the same rules. One that can't be moved waits for the next start.
     * Whatever else is left in `developed` belongs to no shot any more and is deleted.
     */
    @discardableResult
    static func recoverQueued() -> Int {
        var n = 0
        let inReady = Set(files(in: ready).map(\.lastPathComponent))
        var developedByName: [String: URL] = [:]
        for file in files(in: developed) { developedByName[file.lastPathComponent] = file }
        for file in files(in: queuedInApp) {
            let name = file.lastPathComponent
            if InAppLibrary.shared.has(name) {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            if let dng = developedByName[name], (try? InAppLibrary.shared.add([dng])) != nil {
                try? FileManager.default.removeItem(at: file)
                n += 1
                continue
            }
            if (try? InAppLibrary.shared.add([file])) != nil { n += 1 }
        }
        for file in files(in: queued) {
            let name = file.lastPathComponent
            if inReady.contains(name) {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            if let dng = developedByName[name], (try? stage(dng)) != nil {
                try? FileManager.default.removeItem(at: file)
                n += 1
                continue
            }
            if (try? stage(file)) != nil { n += 1 }
        }
        for leftover in files(in: developed) { try? FileManager.default.removeItem(at: leftover) }
        return n
    }

    /**
     * Free space for new shots, in bytes (the system's own "important usage" figure where it has one). A file-system
     * call that touches no shared state: safe to run off the main thread (the recording's guard does).
     */
    static func freeBytes() -> Int64 {
        let values = try? root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? Int64.max
    }
}
