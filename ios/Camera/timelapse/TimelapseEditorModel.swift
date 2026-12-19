import AVFoundation
import Combine
import OSLog
import RawBoyEngine
import SwiftUI
import UIKit

/** What the export sheet is doing now. */
enum TimelapseJob: Equatable {
    case video(save: Bool)
    case gif
    case original
}

/**
 * One timelapse being edited: its edits (saved to the manifest 0.8 s after the last change), the preview player (the
 * same composition an export renders, rebuilt a moment after an edit), and the exports. The player runs only while the
 * editor is on screen and nothing covers it; the idle timer is held off and a background task kept only while an
 * export runs.
 */
@MainActor
final class TimelapseEditorModel: ObservableObject {
    static let log = Logger(subsystem: "app.rawboy.camera", category: "Timelapse")

    @Published private(set) var manifest: TimelapseManifest
    @Published var edits: TimelapseEdits {
        didSet {
            guard edits != oldValue else { return }
            manifest.edits = edits
            scheduleSave()
            schedulePreview()
        }
    }
    @Published private(set) var strip: [CGImage] = []
    @Published private(set) var job: TimelapseJob?
    @Published private(set) var progress = 0.0
    @Published var notices: [Notice] = []
    @Published var shareURLs: [URL]?
    /** GIF options; the export sheet's pickers. */
    @Published var gifWidth = 480
    @Published var gifFps = 12

    let player = AVPlayer()
    /** Reads the saved-to-Photos step (the camera's `PhotoSaver`): nil when Photos has the file, else why not. */
    private let saveToPhotos: (URL) async -> Error?
    private var saveTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var background = UIBackgroundTaskIdentifier.invalid
    private var wantsPlaying = true
    private var sheetOpen = false

    static let gifWidths = [320, 480, 640]
    static let gifRates = [10, 12, 15]

    init(manifest: TimelapseManifest, saveToPhotos: @escaping (URL) async -> Error?) {
        self.manifest = manifest
        self.edits = manifest.edits
        self.saveToPhotos = saveToPhotos
        player.isMuted = true
        player.actionAtItemEnd = .none
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.player.seek(to: .zero)
                if self.wantsPlaying, !self.sheetOpen { self.player.play() }
            }
        }
    }

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    var source: URL { TimelapseStore.sourceURL(manifest.id) }

    // MARK: - Numbers the screen shows

    var outputSeconds: Double { edits.outputSeconds(sourceDuration: manifest.duration) }
    var keptSeconds: Double { edits.keptSeconds(sourceDuration: manifest.duration) }

    var gifFrames: Int {
        TimelapseRender.gifFrames(seconds: edits.outputSeconds(sourceDuration: manifest.duration, forVideo: false), fps: gifFps)
    }

    /** The GIF's size line: width, rate and the rough file size. */
    var gifEstimate: Int64 {
        let size = edits.croppedSize(width: manifest.width, height: manifest.height)
        let w = min(gifWidth, size.width)
        let h = Int((Double(w) * Double(size.height) / Double(max(1, size.width))).rounded())
        return TimelapseGifEstimate.bytes(frames: gifFrames, width: w, height: h)
    }

    var gifCut: Bool {
        edits.outputSeconds(sourceDuration: manifest.duration, forVideo: false) > TimelapseGifEstimate.maxSeconds
    }

    var busy: Bool { job != nil }

    // MARK: - Lifecycle

    func appeared() {
        wantsPlaying = true
        if strip.isEmpty {
            Task {
                strip = await TimelapseRender.strip(of: source, count: 10, maxSide: 120)
            }
        }
        schedulePreview(immediately: true)
    }

    func disappeared() {
        player.pause()
        wantsPlaying = false
        flushSave()
    }

    /** A sheet or the share panel covers the picture: no decoding behind it. */
    func setCovered(_ covered: Bool) {
        sheetOpen = covered
        if covered { player.pause() } else if wantsPlaying { player.play() }
    }

    func togglePlay() {
        if player.timeControlStatus == .paused {
            wantsPlaying = true
            player.play()
        } else {
            wantsPlaying = false
            player.pause()
        }
    }

    // MARK: - Edits

    func setSpeed(_ speed: Int) { edits.speed = speed }

    /** A handle stops where the other one holds the minimum piece: it never pushes it. */
    func setTrimStart(_ value: Double) {
        var e = edits
        e.trimStart = max(0, min(value, e.trimEnd - minFraction))
        edits = e
    }

    func setTrimEnd(_ value: Double) {
        var e = edits
        e.trimEnd = min(1, max(value, e.trimStart + minFraction))
        edits = e
    }

    /** The shortest trim as a fraction of the source. */
    var minFraction: Double { min(1, TimelapseEdits.minTrim / max(0.001, manifest.duration)) }

    func toggleLoop() { edits.loop.toggle() }
    func cycleCrop() { edits.crop = edits.crop.next }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.flushSave()
        }
    }

    private func flushSave() {
        saveTask?.cancel()
        saveTask = nil
        try? TimelapseStore.save(manifest)
    }

    private func schedulePreview(immediately: Bool = false) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard !Task.isCancelled, let self else { return }
            let plan: TimelapseRender.Plan
            do {
                plan = try await TimelapseRender.plan(source: self.source, edits: self.edits)
            } catch {
                Self.log.error("timelapse preview: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: plan.composition)
            item.videoComposition = plan.previewComposition
            self.player.replaceCurrentItem(with: item)
            if self.wantsPlaying, !self.sheetOpen { self.player.play() }
        }
    }

    // MARK: - Export

    func cancelExport() { exportTask?.cancel() }

    /** A new MP4 render: saved to Photos, or handed to the share panel. */
    func exportVideo(toPhotos: Bool) {
        run(.video(save: toPhotos)) { [self] in
            let plan = try await TimelapseRender.plan(source: source, edits: edits)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(manifest.id + "-" + stamp() + ".mp4")
            try await TimelapseRender.exportVideo(plan, to: url) { [weak self] p in
                Task { @MainActor in self?.progress = p }
            }
            if toPhotos {
                // The saver moves the file into the unsaved folder first: a refusal keeps it there for Retry.
                if let error = await saveToPhotos(url) {
                    notices.post(Notice(tr("Could not save the video: %s. It is kept: tap Retry.", error.localizedDescription),
                                        level: .critical))
                } else {
                    markExported()
                    notices.post(Notice(tr("Video saved to Photos › %s", Edition.album)))
                }
            } else {
                markExported()
                shareURLs = [url]
            }
        }
    }

    /** The GIF, written to a temporary file and shared (Photos keeps the video only). */
    func exportGif() {
        run(.gif) { [self] in
            let plan = try await TimelapseRender.plan(source: source, edits: edits, forVideo: false)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(manifest.id + "-" + stamp() + ".gif")
            try await TimelapseRender.exportGif(plan, width: gifWidth, fps: gifFps, to: url) { [weak self] p in
                Task { @MainActor in self?.progress = p }
            }
            markExported()
            shareURLs = [url]
        }
    }

    /** The original recording, for Files. Nothing to render. */
    func shareOriginal() {
        shareURLs = [source]
    }

    private func run(_ kind: TimelapseJob, _ work: @escaping () async throws -> Void) {
        guard job == nil else { return }
        job = kind
        progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        background = UIApplication.shared.beginBackgroundTask(withName: "RawBoy timelapse export") { [weak self] in
            MainActor.assumeIsolated { self?.cancelExport() }
        }
        exportTask = Task { [weak self] in
            do {
                try await work()
            } catch is CancellationError {
                // The user's own cancel: nothing to say.
            } catch {
                Self.log.error("export: \(error.localizedDescription, privacy: .public)")
                self?.notices.post(Notice(tr("Export failed: %s", error.localizedDescription), level: .critical))
            }
            self?.finishJob()
        }
    }

    private func finishJob() {
        job = nil
        exportTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    private func markExported() {
        manifest.exported = true
        flushSave()
    }

    private func stamp() -> String {
        String(Int(Date().timeIntervalSince1970))
    }
}
