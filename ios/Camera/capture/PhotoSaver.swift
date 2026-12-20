import Foundation
import AVFoundation
import ImageIO
import os
import RawBoyEngine
import UIKit

/** A captured raw (or a lens without RAW's JPEG) waiting to be developed, with the controls as they were at the shutter. */
struct CapturedShot {
    /** The captured file in UnsavedStore.queued: shots live on disk from the shutter, not in memory. */
    let file: URL
    let name: String
    let settings: CameraSettings
    /** The viewfinder's scene key at the shutter, for calibrating previewScale. */
    let viewfinderKey: Float?
    /** Sensor ISO from the capture, in case the DNG lacks it. */
    let iso: Float
    /** Exposure duration in seconds at the shutter (0 = unknown, falls back to DNG EXIF). */
    let exposureSeconds: Float
    /** EV the raw got over AE's metering (Exposure's manual exposure or ProRAW target bias), taken back out by the develop. */
    let compensationEv: Float
    /** Highlight Protection (`DR`) underexposure applied during capture (EV >= 0); patched as DNG `BaselineExposure` delta. */
    var drEv: Float = 0
    /** The camera saw a face at the shutter: run skin detection. */
    let mayHaveFace: Bool
    /** The viewfinder's 512 px copy at the shutter (debug snapshots and Pure RAW thumbnail). */
    let viewfinder: PreviewImage?
    /** Live auto exposure (EV) at the shutter, used to tone-map the Pure RAW viewfinder thumbnail. */
    let viewfinderExposure: Float
    /** Where the photo is metered, in the photo's own (level) orientation: see meterArea. */
    let meter: MeterArea
    /** Capture timestamp, used when settings.photoFrame is .dateStamp. */
    let date: Date
    /** 1-based daily frame counter, used when settings.photoFrame is .pentax645. */
    let frameNumber: Int
    /** True when metered on a tapped focus point, false for auto centre metering. */
    let spotMetered: Bool
    /** Auto-develop exposure (EV) held while AE/WB lock is active; nil when unlocked. */
    let lockedExposureEv: Float?
    /** The raw format the camera recorded (ProRAW falls back to Bayer on phones without it). */
    let rawFormat: RawFormat
    /** The shot's number in a tuning data collection (TuningData), with the viewfinder's note; nil when not collecting. */
    let tuning: Int?
    let tuningNote: String
    /** Per-lens digital zoom factor at the shutter (>= 1): crops the developed JPEG/preview while keeping the DNG full-sensor. */
    let digitalZoom: Float
    /** White balance set by hand at the shutter (K), only logged against the raw's as-shot white; nil = auto or locked. */
    let setKelvin: Double?
    /** ISO and shutter speed were set by hand: the develop adds no lift of its own. */
    let byHand: Bool
    /**
     * ProRAW taken through a manual exposure (CameraController asks for .speed: one frame, no fusion): the viewfinder's
     * key at the shutter taken back to AE's metering, in raw units. Those raws came out ~1.4 EV darker than the balanced
     * captures previewScale is learned on, so the develop matches the shot to the viewfinder by it. nil: not such a shot.
     */
    var matchKey: Float? = nil
    /** Effective frame count from Bayer burst merge (`1` for single shots); divides develop noise ISO scale. */
    var effectiveFrames: Float = 1
    /** Extra EV already added to the merged DNG's `BaselineExposure` by highlight-bracket merge (for logging). */
    var burstExtraBaselineEv: Float = 0
    /**
     * The DR level the tone curve takes when DR rode in the burst's tail frames (`DrBurstPlan.curveEv`); 0 otherwise.
     * (`drEv` stays 0 then: the merge already put the headroom into BaselineExposure.)
     */
    var drCurveEv: Float = 0
}

/** What the develop made of a shot, as files (nothing big is held in memory). */
struct ShotOutcome {
    /** The developed JPEG (a temporary file), when the settings save one. */
    var jpeg: URL?
    /** The DNG with the developed preview embedded, in UnsavedStore.ready; nil: the original raw goes into Photos as it is. */
    var dng: URL?
    /** The developed preview (JPEG bytes) when there is no standalone JPEG: it only feeds the thumbnail. */
    var preview: Data?
    /** The preview's orientation, for that thumbnail. */
    var orientation: Int
}

/**
 * Takes each shot from the shutter to Photos, one at a time, and never loses one on the way (Android's ShotSaver, in
 * spirit):
 *  - a shot is on disk from the moment it is captured (UnsavedStore), so killing the app, a crash or a slow develop
 *    queue costs nothing, and the queue is bounded (`refusal`);
 *  - when the develop fails, the RAW itself goes to Photos instead (`rescue`); the DNG goes in before the JPEG;
 *  - a file Photos refuses stays on the phone and is offered again (`retryUnsaved`, and on every return to the app);
 *  - in the background the GPU is not available, so no develop starts there: the queue waits for the app to return
 *    (`setForeground`), and a develop that dies because the app left is run again.
 *
 * How a raw is developed is the view model's (`developer`); this type owns the queue, the files and Photos.
 */
@MainActor
final class PhotoSaver {
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCamera")

    /** Shots allowed to wait for their develop; one more is refused until the queue shrinks. */
    static let maxQueued = 8
    /** Below this much free space the shutter is refused: a 48 MP ProRAW is ~75 MB, and the develop needs room too. */
    static let minFreeBytes: Int64 = 500_000_000
    /** A develop interrupted by the app leaving the screen is tried again this many times before the RAW is rescued. */
    private static let maxBackgroundTries = 3

    private let gallery: GalleryStore
    /** Develops a shot into files; set by the view model. */
    var developer: (@MainActor (CapturedShot) async throws -> ShotOutcome)?
    /** A queued shot has left the queue for good (saved or rescued): the view model's `pending` goes down. */
    var onFinished: (() -> Void)?
    var onThumbnail: ((UIImage) -> Void)?
    /** Information (a recovered video, kept files saved): shown briefly. */
    var onMessage: ((String) -> Void)?
    /** Something went wrong with a shot: shown until dismissed. */
    var onFailure: ((String) -> Void)?
    /** A shot couldn't reach Photos and waits in the waiting room: shown until dismissed, with Retry. */
    var onUnsavedFailure: ((String) -> Void)?
    /** Files in Photos' waiting room (kept after a failed save). */
    var onUnsavedChanged: ((Int) -> Void)?

    private var queue: [CapturedShot] = []
    /** Shots being captured, not queued yet (see ShotSlots). */
    private var slots = ShotSlots()
    private var running = false
    private var foreground = true
    /** The phone is too hot (ThermalPolicy.pauseDevelop): shots wait on disk, nothing is developed. */
    private var thermalHold = false
    private var retrying = false
    private var tries: [String: Int] = [:]
    /**
     * Files being saved right now (path -> how many saves hold it), which Retry must not pick up. A count, not a set: two
     * saves can hold one file (a Retry and the shot's own save), and the first to end must not free it for the other.
     */
    private var inFlight: [String: Int] = [:]
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /** Files left in `queued` by an earlier run, found at start (see recoverQueued). */
    let recovered: Int
    private(set) var unsaved = 0 {
        didSet { if unsaved != oldValue { onUnsavedChanged?(unsaved) } }
    }

    init(gallery: GalleryStore) {
        self.gallery = gallery
        recovered = UnsavedStore.recoverQueued()
        unsaved = Self.waiting(excluding: [])
        // The list is taken now, before any new recording starts in the same folder.
        let leftovers = UnsavedStore.files(in: UnsavedStore.recording)
        if !leftovers.isEmpty {
            Task { [weak self] in
                let kept = await Self.playable(leftovers)
                guard let self else { return }
                for file in kept { _ = try? UnsavedStore.stage(file) }
                self.refreshUnsaved()
                if !kept.isEmpty {
                    self.onMessage?(tr("Recovered a video from last time"))
                    self.retryUnsaved(quiet: true)
                }
            }
        }
    }

    /**
     * Of the recordings a crash left behind, the ones that play (fragmented MP4 plays up to its last fragment). The
     * others hold nothing to save and are deleted.
     */
    private nonisolated static func playable(_ files: [URL]) async -> [URL] {
        var kept: [URL] = []
        for file in files {
            if await UnsavedStore.isPlayable(file) { kept.append(file) } else { try? FileManager.default.removeItem(at: file) }
        }
        return kept
    }

    private static func waiting(excluding busy: Set<String>) -> Int {
        UnsavedStore.files(in: UnsavedStore.ready).filter { !busy.contains($0.path) }.count
    }

    private func refreshUnsaved() { unsaved = Self.waiting(excluding: Set(inFlight.keys)) }

    private func markBusy(_ path: String) { inFlight[path, default: 0] += 1 }

    private func unmarkBusy(_ path: String) {
        let n = (inFlight[path] ?? 1) - 1
        inFlight[path] = n > 0 ? n : nil
    }

    /** Why the next shutter press must wait (the queue is full, or the phone is out of space), nil when it can go ahead. */
    func refusal() -> (text: String, state: NoticeState?)? {
        if slots.isFull(queued: queue.count, max: Self.maxQueued) {
            return thermalHold ? (tr("The phone is too hot: photos wait to be developed"), .thermal)
                               : (tr("Still saving photos, wait a moment"), nil)
        }
        if UnsavedStore.freeBytes() < Self.minFreeBytes { return (tr("Not enough free space for another photo"), .storage) }
        return nil
    }

    /** Takes a place in the queue at the shutter; `release` gives it back once the shot is queued or has failed. */
    func reserve() { slots.reserve() }
    func release() { slots.release() }

    func enqueue(_ shot: CapturedShot) {
        queue.append(shot)
        kick()
    }

    /**
     * The app is in front (or not). Behind the screen the GPU is not ours, so the queue waits; coming back resumes it
     * and offers the files Photos refused earlier once more.
     */
    func setForeground(_ on: Bool) {
        foreground = on
        guard on else { return }
        kick()
        retryUnsaved(quiet: true)
    }

    /** Pauses (or resumes) the develop while the phone is too hot; the shots already on disk lose nothing. */
    func setThermalHold(_ on: Bool) {
        guard thermalHold != on else { return }
        thermalHold = on
        if !on { kick() }
    }

    // MARK: - The queue

    private func kick() {
        guard !running, foreground, !thermalHold, !queue.isEmpty else { return }
        running = true
        // One background task for the whole run: a shot already developing when the app leaves gets time to finish
        // (and its files to reach Photos), with no gap between one shot's task and the next.
        beginBackgroundTask()
        Task { await drain() }
    }

    private func drain() async {
        while foreground, !thermalHold, !queue.isEmpty {
            // Again per shot: a task that expired mid-run is taken up again once the app is back.
            beginBackgroundTask()
            await process(queue.removeFirst())
        }
        running = false
        endBackgroundTask()
        kick()
    }

    private func process(_ shot: CapturedShot) async {
        let started = Date()
        if shot.settings.pureRaw {
            // Pure RAW: no standalone JPEG and no embedded preview -> no decode, analysis, GPU develop, or DNG SDK
            // rewrite (keeps Apple's embedded preview intact; DR BaselineExposure is not patched on Pure RAW or on
            // crash-recovered queued raws).
            let thumb = await Task.detached(priority: .userInitiated) {
                shot.viewfinder.flatMap { Self.viewfinderThumbnail($0, exposureEv: shot.viewfinderExposure) }
            }.value
            if let thumb { onThumbnail?(thumb) }
            // Staging moves the raw itself; when it can't, the raw stays in `queued` (recovered on the next start).
            let raw = stage(shot.file)
            if let raw, let error = await savePhotos(raw, preview: thumb, staged: true) { failed(shot.name, error) }
            finish(shot, deleteFile: raw != nil)
            Self.log.notice("saved pure RAW \(shot.name, privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            return
        }
        let outcome: ShotOutcome
        do {
            guard let developer else { throw CameraController.Failure(message: "no developer") }
            outcome = try await developer(shot)
        } catch {
            let n = tries[shot.name, default: 0]
            if !foreground, n < Self.maxBackgroundTries {
                // The GPU went with the app: the shot is on disk, so it waits for the app to come back.
                tries[shot.name] = n + 1
                queue.insert(shot, at: 0)
                Self.log.notice("develop \(shot.name, privacy: .public) interrupted in the background (try \(n + 1)): \(error.localizedDescription, privacy: .public)")
                return
            }
            Self.log.error("develop \(shot.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            await rescue(shot, error)
            return
        }
        let staged = await save(shot, outcome)
        finish(shot, deleteFile: staged)
        Self.log.notice("saved \(shot.name, privacy: .public) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    }

    /**
     * The develop failed: the original raw goes into Photos as it is, so the shot is not lost (only its JPEG and the
     * preview embedded in a DNG need the develop).
     */
    private func rescue(_ shot: CapturedShot, _ error: Error) async {
        var rescued = false
        let raw = stage(shot.file)
        if let raw {
            let saveError = await savePhotos(raw, preview: nil, staged: true)
            if saveError == nil {
                rescued = true
            } else if let saveError {
                failed(shot.name, saveError)
            }
        }
        if rescued {
            onFailure?(tr("Could not develop %s: %s. The RAW was saved instead.", shot.name, error.localizedDescription))
        }
        finish(shot, deleteFile: raw != nil)
    }

    /**
     * A shot is done with. [deleteFile]: what had to be kept of it is in `ready`, so the captured file is no longer
     * needed. False when a move into `ready` failed: then the captured file may be the only copy, and it stays in
     * `queued`, where the next start rescues it (`UnsavedStore.recoverQueued`).
     */
    private func finish(_ shot: CapturedShot, deleteFile: Bool = true) {
        if deleteFile { try? FileManager.default.removeItem(at: shot.file) }
        tries[shot.name] = nil
        onFinished?()
    }

    // MARK: - Saving

    /**
     * Saves a developed shot: the DNG first (the RAW is the part that can't be made again), then the JPEG. Each file
     * is its own try: one refused by Photos stays in `ready` and the other still goes in. Returns whether the files the
     * shot keeps (the DNG when it keeps one, else the JPEG) reached `ready`, so the captured raw may go.
     */
    private func save(_ shot: CapturedShot, _ outcome: ShotOutcome) async -> Bool {
        let s = shot.settings
        var small: UIImage?
        var forGallery: UIImage?
        var jpegFile: URL?
        if let jpeg = outcome.jpeg {
            jpegFile = stage(jpeg)
            if let jpegFile {
                // JPEG only: the JPEG in `ready` is what the shot keeps. The captured raw goes now, so a kill during the
                // save can't rescue it on the next start as a RAW nobody asked for.
                if !s.keepDng { try? FileManager.default.removeItem(at: shot.file) }
                let thumbs = await Task.detached(priority: .userInitiated) { Self.thumbnails(of: jpegFile) }.value
                small = thumbs?.small
                forGallery = thumbs?.gallery
            }
        } else if let preview = outcome.preview {
            let orientation = outcome.orientation
            small = await Task.detached(priority: .userInitiated) { Self.orientedThumbnail(preview, exifOrientation: orientation) }.value
        }
        if let small { onThumbnail?(small) }
        var errors: [Error] = []
        // What the shot keeps is in `ready`: the DNG when it keeps one, else the JPEG.
        var kept = !s.keepDng && jpegFile != nil
        var raw: URL?
        if s.keepDng {
            // The DNG with the developed preview, else the original as it was captured.
            raw = stage(outcome.dng ?? shot.file)
            if raw != nil {
                kept = true
                // The developed DNG (same name) is in `ready` now: the captured raw goes before the save to Photos, so a
                // kill in between can't rescue it on the next start as a second copy of the shot.
                if outcome.dng != nil { try? FileManager.default.removeItem(at: shot.file) }
            }
        }
        if let raw, let jpegFile {
            // RAW + JPEG: one asset, so the look survives Edit in Photos. Only a refused pair goes on as two files.
            switch await savePair(photo: jpegFile, raw: raw, preview: forGallery ?? small) {
            case .saved:
                return kept
            case .failed(let e):
                failed(shot.name, e)
                return kept
            case .refused:
                break
            }
        }
        if let raw, let e = await savePhotos(raw, preview: forGallery ?? small, staged: true) { errors.append(e) }
        if let jpegFile, let e = await savePhotos(jpegFile, preview: forGallery ?? small, staged: true) { errors.append(e) }
        if let first = errors.first { failed(shot.name, first) }
        return kept
    }

    enum PairOutcome {
        /** Photos has both files as one asset. */
        case saved
        /** Photos refused this pair: save the files one by one (their busy marks stay for those saves). */
        case refused
        /** No access or no space: the files would meet it too; both stay in `ready` for Retry. */
        case failed(Error)
    }

    /**
     * Puts a staged developed photo and its staged DNG into Photos as one asset: the photo is what Photos shows and
     * keeps through Edit → Cancel / Revert, the DNG its RAW alternate. Takes over both busy marks from `stage`; on
     * `.refused` it hands them on to the one-by-one saves that follow.
     */
    private func savePair(photo: URL, raw: URL, preview: UIImage?) async -> PairOutcome {
        do {
            let id = try await PhotoLibraryOutput.savePair(photo: photo, raw: raw,
                                                           albums: [CameraViewModel.jpegNaming.folder, CameraViewModel.rawNaming.folder])
            unmarkBusy(photo.path)
            unmarkBusy(raw.path)
            refreshUnsaved()
            let ext = photo.pathExtension.lowercased()
            gallery.recordSaved(id: id, displayName: photo.lastPathComponent, preview: preview, isRaw: false, isVideo: false,
                                fileExtension: ext.isEmpty ? "jpg" : ext, rawAlternate: raw.lastPathComponent)
            return .saved
        } catch {
            Self.log.error("photos pair \(photo.lastPathComponent, privacy: .public) + \(raw.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            if error is PhotoLibraryOutput.Failure || UnsavedStore.stopsRetry(error) {
                unmarkBusy(photo.path)
                unmarkBusy(raw.path)
                refreshUnsaved()
                return .failed(error)
            }
            return .refused
        }
    }

    /**
     * Moves [file] into `ready` and marks it busy, in one step on the main actor (so Retry can't pick it up between the
     * two); the mark passes to the `savePhotos(staged: true)` that follows. Nil (with a message) when it can't be moved.
     */
    private func stage(_ file: URL) -> URL? {
        do {
            let staged = try UnsavedStore.stage(file)
            markBusy(staged.path)
            return staged
        } catch {
            Self.log.error("stage \(file.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            onFailure?(tr("Could not keep %s: %s", file.lastPathComponent, error.localizedDescription))
            return nil
        }
    }

    /**
     * Puts a staged file into Photos; on failure it stays in `ready`. Returns the error, nil when Photos has it.
     * [staged]: the file comes from `stage`, whose busy mark this save takes over (and ends).
     */
    private func savePhotos(_ file: URL, preview: UIImage?, staged: Bool = false) async -> Error? {
        let kind = UnsavedStore.kind(of: file)
        let name = file.lastPathComponent
        let ext = file.pathExtension.lowercased()
        if !staged { markBusy(file.path) }
        defer {
            unmarkBusy(file.path)
            refreshUnsaved()
        }
        do {
            let id = try await PhotoLibraryOutput.save(file, naming: kind == .raw ? CameraViewModel.rawNaming : CameraViewModel.jpegNaming,
                                                       video: kind == .video, keepOnFailure: true)
            gallery.recordSaved(id: id, displayName: name, preview: preview, isRaw: kind == .raw, isVideo: kind == .video,
                                fileExtension: ext.isEmpty ? (kind == .video ? "mov" : kind == .raw ? "dng" : "jpg") : ext)
            return nil
        } catch {
            Self.log.error("photos \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return error
        }
    }

    private func failed(_ name: String, _ error: Error) {
        onUnsavedFailure?(tr("Could not save %s to Photos: %s. It is kept: tap Retry.", name, error.localizedDescription))
    }

    /** A recorded video, kept on the phone if Photos refuses it. Nil when Photos has it, else why not. */
    func saveVideo(_ file: URL, thumbnail: UIImage?) async -> Error? {
        guard let staged = stage(file) else { return CameraController.Failure(message: "could not keep the video") }
        return await savePhotos(staged, preview: thumbnail, staged: true)
    }

    /**
     * Saves again every file Photos refused: after the user fixed the access, freed space or tapped Retry.
     * [quiet]: no message when it still fails (the automatic try on coming back to the app).
     */
    func retryUnsaved(quiet: Bool = false) {
        guard !retrying else { return }
        let files = UnsavedStore.files(in: UnsavedStore.ready).filter { inFlight[$0.path] == nil }
        guard !files.isEmpty else {
            refreshUnsaved()
            return
        }
        retrying = true
        // Ends the task once: by the expiration handler (iOS is about to suspend the app) or after the loop, whichever
        // comes first. An empty handler lets iOS kill the app when the time runs out.
        let task = RetryBackgroundTask()
        task.id = UIApplication.shared.beginBackgroundTask(withName: "RawBoy retry") {
            MainActor.assumeIsolated { task.end() }
        }
        Task {
            var saved = 0
            var failure: Error?
            retry: for group in UnsavedStore.retryGroups(files, jpegSuffix: Edition.jpegSuffix) {
                if group.count == 2 {
                    // A shot's photo and DNG go back in as one asset, as the first save would have put them.
                    for file in group { markBusy(file.path) }
                    switch await savePair(photo: group[0], raw: group[1], preview: nil) {
                    case .saved:
                        saved += 2
                        continue retry
                    case .failed(let e):
                        failure = e
                        break retry
                    case .refused:
                        break  // one by one below, with the marks taken here
                    }
                }
                // No access or no space: the rest meet it too. A file Photos rejects doesn't hold the others back. A
                // refused pair's second file still gets its try: it holds a busy mark only its own save ends.
                var stop = false
                for file in group {
                    if let e = await savePhotos(file, preview: nil, staged: group.count == 2) {
                        failure = e
                        if e is PhotoLibraryOutput.Failure || UnsavedStore.stopsRetry(e) { stop = true }
                        continue
                    }
                    saved += 1
                }
                if stop { break retry }
            }
            retrying = false
            task.end()
            if let failure {
                if !quiet { onUnsavedFailure?(tr("Still can't save to Photos: %s", failure.localizedDescription)) }
            } else if saved > 0 {
                onMessage?(tr("Saved %s kept files to Photos", saved))
            }
        }
    }

    /** The retry's background task, ended at most once (the handler and the loop's end both call `end`). */
    @MainActor
    private final class RetryBackgroundTask {
        var id: UIBackgroundTaskIdentifier = .invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    // MARK: - Background time

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "RawBoy photos") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Thumbnails (off the main thread: they decode whole photos)

    /**
     * A 160 px thumbnail for the shutter button and a 2048 px picture for the in-session gallery (Photos with add-only
     * access can't be read back), from the saved JPEG, made by ImageIO without decoding it twice at full size.
     */
    nonisolated static func thumbnails(of jpeg: URL) -> (small: UIImage, gallery: UIImage)? {
        guard let src = CGImageSourceCreateWithURL(jpeg as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        let big = UIImage(cgImage: cg)
        guard let small = big.preparingThumbnail(of: CGSize(width: 160, height: 160)) else { return nil }
        return (small, big)
    }

    nonisolated static func orientedThumbnail(_ preview: Data, exifOrientation: Int) -> UIImage? {
        guard let raw = UIImage(data: preview), let cg = raw.cgImage else { return nil }
        let uiOrient: UIImage.Orientation
        switch exifOrientation {
        case 2: uiOrient = .upMirrored
        case 3: uiOrient = .down
        case 4: uiOrient = .downMirrored
        case 5: uiOrient = .leftMirrored
        case 6: uiOrient = .right
        case 7: uiOrient = .rightMirrored
        case 8: uiOrient = .left
        default: uiOrient = .up
        }
        return UIImage(cgImage: cg, scale: 1, orientation: uiOrient).preparingThumbnail(of: CGSize(width: 160, height: 160))
    }

    /**
     * Builds a tiny (~160 px) sRGB thumbnail from the live 512 px linear Rec.2020 viewfinder frame in <1 ms,
     * so Pure RAW shots still update the shutter thumbnail without decoding the DNG.
     */
    nonisolated static func viewfinderThumbnail(_ preview: PreviewImage, exposureEv: Float) -> UIImage? {
        let srcW = preview.width
        let srcH = preview.height
        guard srcW > 0, srcH > 0, preview.pixels.count >= srcW * srcH * 3 else { return nil }
        let step = max(1, max(srcW, srcH) / 160)
        let dstW = (srcW + step - 1) / step
        let dstH = (srcH + step - 1) / step
        let gain = powf(2, exposureEv)
        var rgba = [UInt8](repeating: 255, count: dstW * dstH * 4)
        var out = 0
        for y in 0..<dstH {
            let sy = min(y * step, srcH - 1)
            for x in 0..<dstW {
                let sx = min(x * step, srcW - 1)
                let off = (sy * srcW + sx) * 3
                let r2020 = Float(Float16(bitPattern: preview.pixels[off])) * gain
                let g2020 = Float(Float16(bitPattern: preview.pixels[off + 1])) * gain
                let b2020 = Float(Float16(bitPattern: preview.pixels[off + 2])) * gain
                // Linear Rec.2020 -> sRGB, soft Reinhard roll-off, sRGB gamma.
                let r = max(0, 1.6605 * r2020 - 0.5876 * g2020 - 0.0728 * b2020)
                let g = max(0, -0.1246 * r2020 + 1.1329 * g2020 - 0.0083 * b2020)
                let b = max(0, -0.0182 * r2020 - 0.1006 * g2020 + 1.1187 * b2020)
                rgba[out] = UInt8(min(max((255 * powf(r / (1 + r), 1 / 2.2)).rounded(), 0), 255))
                rgba[out + 1] = UInt8(min(max((255 * powf(g / (1 + g), 1 / 2.2)).rounded(), 0), 255))
                rgba[out + 2] = UInt8(min(max((255 * powf(b / (1 + b), 1 / 2.2)).rounded(), 0), 255))
                out += 4
            }
        }
        guard let cg = try? ThumbnailRenderer.cgImage(rgba, dstW, dstH) else { return nil }
        return UIImage(cgImage: cg)
    }
}
