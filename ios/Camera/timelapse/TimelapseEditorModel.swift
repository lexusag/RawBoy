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
    /** One picture of the clip with the film look on, drawn over the player: the look at a glance, not the render. */
    @Published private(set) var filmSample: CGImage?
    /** GIF options; the export sheet's pickers. */

    let player = AVQueuePlayer()
    /** Gapless looping of the plain preview (a seek back to zero flashed black between runs). */
    private var looper: AVPlayerLooper?
    /** A still picture shown while a trim handle is dragged: the start or end picture under the handle. */
    @Published private(set) var scrubFrame: CGImage?
    private var scrubbing = false
    private var scrubTask: Task<Void, Never>?
    /** The camera path the stabilization preview works from, kept while the pictures it covers do not change. */
    private var stabSteps: [CGPoint]?
    private var stabKey = ""
    /** Reads the saved-to-Photos step (the camera's `PhotoSaver`): nil when Photos has the file, else why not. */
    private let saveToPhotos: (URL) async -> Error?
    private var saveTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var filmTask: Task<Void, Never>?
    private var film: TimelapseFilm?
    private var filmId: String?
    private var endObserver: NSObjectProtocol?
    private var tickObserver: Any?
    /** Boomerang's preview: the player is running the clip backwards. */
    private var reversing = false
    private var background = UIBackgroundTaskIdentifier.invalid
    private var wantsPlaying = true
    private var sheetOpen = false

    /** GIF settings, best first: the first whose file stays under `gifTargetBytes` (a message app's comfortable size) wins. */
    static let gifLadder: [(width: Int, fps: Int)] = [(480, 12), (400, 12), (320, 10)]
    static let gifTargetBytes: Int64 = 8 << 20

    init(manifest: TimelapseManifest, saveToPhotos: @escaping (URL) async -> Error?) {
        self.manifest = manifest
        self.edits = manifest.edits
        self.saveToPhotos = saveToPhotos
        player.isMuted = true
        player.actionAtItemEnd = .none
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.edits.boomerang, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
                guard item.canPlayReverse, !self.reversing else { self.restart(); return }
                // Boomerang: back again, picture by picture, from the last picture.
                self.reversing = true
                let last = CMTimeSubtract(item.duration, CMTime(value: 1, timescale: 60))
                self.player.seek(to: last, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    DispatchQueue.main.async {
                        guard let self, self.reversing, self.wantsPlaying, !self.sheetOpen, !self.scrubbing else { return }
                        self.player.rate = -1
                    }
                }
            }
        }
        // A backwards run ends at the start without an end notice: watch for it.
        tickObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.reversing, self.player.rate < 0, time.seconds < 0.06 else { return }
                self.restart()
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RAWBOY_TIMELAPSE_AUTOTEST"] != nil { runAutotest() }
        #endif
    }

    #if DEBUG
    /**
     * RAWBOY_TIMELAPSE_AUTOTEST=1: sets Boomerang + film + light stabilization at 8x, renders the video and the GIF to
     * temporary files (nothing goes to Photos, no share sheet is waited on) and logs the times, sizes and heat
     * (category TimelapseAutotest).
     */
    private func runAutotest() {
        let log = Logger(subsystem: "app.rawboy", category: "TimelapseAutotest")
        edits.speed = 8
        edits.boomerang = true
        edits.film = "portra400"
        edits.stabilize = .light
        Task { [self] in
            log.notice("autotest start: source \(manifest.duration, privacy: .public) s, \(manifest.width, privacy: .public)x\(manifest.height, privacy: .public), heat \(ProcessInfo.processInfo.thermalState.rawValue, privacy: .public), estimate \(renderEstimate ?? -1, privacy: .public) s")
            let t0 = Date()
            do {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("autotest-" + stamp() + ".mp4")
                try await renderVideo(to: url)
                let probe = await TimelapseRender.probe(url)
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
                log.notice("autotest video done in \(Date().timeIntervalSince(t0), privacy: .public) s: \(probe?.duration ?? -1, privacy: .public) s \(probe?.width ?? 0, privacy: .public)x\(probe?.height ?? 0, privacy: .public), \(size ?? 0, privacy: .public) bytes, heat \(ProcessInfo.processInfo.thermalState.rawValue, privacy: .public)")
                try? FileManager.default.removeItem(at: url)
            } catch {
                log.error("autotest video failed: \(error.localizedDescription, privacy: .public)")
            }
            let t1 = Date()
            exportGif()
            while shareURLs == nil, exportTask != nil { try? await Task.sleep(nanoseconds: 500_000_000) }
            let gif = shareURLs?.first
            let gifSize = gif.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int64 } ?? 0
            log.notice("autotest gif \(gif != nil ? "done" : "FAILED", privacy: .public) in \(Date().timeIntervalSince(t1), privacy: .public) s, \(gifSize ?? 0, privacy: .public) bytes, heat \(ProcessInfo.processInfo.thermalState.rawValue, privacy: .public)")
            shareURLs = nil
        }
    }
    #endif

    deinit {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let tickObserver { player.removeTimeObserver(tickObserver) }
    }

    var source: URL { TimelapseStore.sourceURL(manifest.id) }

    // MARK: - Numbers the screen shows

    var outputSeconds: Double { edits.outputSeconds(sourceDuration: manifest.duration) }
    var keptSeconds: Double { edits.keptSeconds(sourceDuration: manifest.duration) }

    private func gifBytes(width: Int, fps: Int) -> Int64 {
        let seconds = edits.outputSeconds(sourceDuration: manifest.duration, forVideo: false)
        let size = edits.croppedSize(width: manifest.width, height: manifest.height)
        let w = min(width, size.width)
        let h = Int((Double(w) * Double(size.height) / Double(max(1, size.width))).rounded())
        return TimelapseGifEstimate.bytes(frames: TimelapseRender.gifFrames(seconds: seconds, fps: fps), width: w, height: h)
    }

    /** Width and rate the GIF is made at: no choice is offered, the size follows the clip's length. */
    var gifSettings: (width: Int, fps: Int) {
        Self.gifLadder.first { gifBytes(width: $0.width, fps: $0.fps) <= Self.gifTargetBytes } ?? Self.gifLadder[Self.gifLadder.count - 1]
    }

    /** The GIF's rough file size. */
    var gifEstimate: Int64 { gifBytes(width: gifSettings.width, fps: gifSettings.fps) }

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
        if covered { player.pause() } else if wantsPlaying { resume() }
    }

    /** Back to the first picture, exactly, and forwards. */
    private func restart() {
        reversing = false
        player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.wantsPlaying, !self.sheetOpen, !self.scrubbing else { return }
                self.player.play()
            }
        }
    }

    private func resume() {
        if reversing { player.rate = -1 } else { player.play() }
    }

    func togglePlay() {
        if player.timeControlStatus == .paused {
            wantsPlaying = true
            resume()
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
        scrub(to: e.trimStart)
    }

    func setTrimEnd(_ value: Double) {
        var e = edits
        e.trimEnd = min(1, max(value, e.trimStart + minFraction))
        edits = e
        scrub(to: e.trimEnd)
    }

    /** A trim handle is held: the player stops and the picture under the handle shows still. */
    func beginScrub() {
        scrubbing = true
        player.pause()
    }

    private func scrub(to fraction: Double) {
        guard scrubbing else { return }
        scrubTask?.cancel()
        // The last picture sits a hair before the end.
        let t = max(0, min(fraction * manifest.duration, manifest.duration - 0.05))
        let source = source
        scrubTask = Task { [weak self] in
            let image = await TimelapseRender.frame(of: source, at: t, maxSide: 720)
            guard !Task.isCancelled, let self, self.scrubbing, let image else { return }
            self.scrubFrame = image
        }
    }

    /** The handle is let go: the still goes and the clip plays the new piece. */
    func endScrub() {
        scrubbing = false
        scrubTask?.cancel()
        scrubFrame = nil
        if wantsPlaying, !sheetOpen { resume() }
    }

    /** The shortest trim as a fraction of the source. */
    var minFraction: Double { min(1, TimelapseEdits.minTrim / max(0.001, manifest.duration)) }

    func toggleLoop() { edits.loop.toggle() }
    func toggleBoomerang() {
        edits.boomerang.toggle()
        reversing = false
    }
    /** Nil = no film look. */
    func setFilm(_ id: String?) { edits.film = id }
    func setFilmStrength(_ value: Int) { edits.filmStrength = min(100, max(0, value)) }
    func setStabilize(_ mode: TimelapseEdits.Stabilize) { edits.stabilize = mode }
    func setMotionBlur(_ value: Int) { edits.motionBlur = min(100, max(0, value)) }

    /** Motion blur has a gap to fill only when the clip is sped up enough. */
    var blurAvailable: Bool { edits.speed >= TimelapseEdits.minBlurSpeed }

    /**
     * A rough time the heavy stages take, in seconds, nil when the render is a plain one. A film look is ~0.1 s a picture
     * at the render's size, a stabilization ~0.03 s, every blended source picture ~0.02 s (iPhone 17 Pro Max, 1080p).
     */
    var renderEstimate: Double? {
        guard edits.isHeavy else { return nil }
        let pictures = edits.outputSeconds(sourceDuration: manifest.duration, forVideo: false) * 30
        var each = Double(edits.blurFrames) * 0.02
        if edits.film != nil { each += 0.1 }
        if edits.stabilize != .off { each += 0.03 }
        return pictures * each
    }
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
            self.show(plan, corrections: nil)
            self.scheduleFilmSample()
            await self.prepareStabilization()
        }
    }

    /** Puts [plan] on the player; with [corrections] each picture is moved onto the smoothed camera path. */
    private func show(_ plan: TimelapseRender.Plan, corrections: [CGPoint]?) {
        let item = AVPlayerItem(asset: plan.composition)
        if let corrections, !corrections.isEmpty, let video = stabilizedPreview(plan, corrections: corrections) {
            item.videoComposition = video
        } else {
            item.videoComposition = plan.previewComposition
        }
        reversing = false
        looper?.disableLooping()
        looper = nil
        if edits.boomerang {
            player.removeAllItems()
            player.insert(item, after: nil)
        } else {
            looper = AVPlayerLooper(player: player, templateItem: item)
        }
        if wantsPlaying, !sheetOpen, !scrubbing { player.play() }
    }

    /** The player's picture with the stabilization on: a Core Image pass per picture, crop and zoom included. */
    private func stabilizedPreview(_ plan: TimelapseRender.Plan, corrections: [CGPoint]) -> AVVideoComposition? {
        guard let track = plan.composition.tracks(withMediaType: .video).first else { return nil }
        let shown = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform)
        let fw = abs(shown.width), fh = abs(shown.height)
        let cut = plan.size
        let crop = CGRect(x: (fw - cut.width) / 2, y: (fh - cut.height) / 2, width: cut.width, height: cut.height)
        let out = CGRect(origin: .zero, size: cut)
        let zoom = edits.stabilize.zoom
        let fps = max(1, Int(plan.videoComposition.frameDuration.timescale))
        let video = AVMutableVideoComposition(asset: plan.composition) { request in
            var image = request.sourceImage.cropped(to: crop)
                .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            let index = max(0, Int((request.compositionTime.seconds * Double(fps)).rounded()))
            image = TimelapseFrames.stabilized(image, shift: corrections[index % corrections.count], zoom: zoom, rect: out)
            request.finish(with: image, context: nil)
        }
        video.renderSize = cut
        video.frameDuration = plan.videoComposition.frameDuration
        return video
    }

    /** Works out the camera path of the kept piece (once per piece) and swaps the stabilized picture in. */
    private func prepareStabilization() async {
        guard edits.stabilize != .off else { return }
        let trim = edits.clampedTrim(duration: manifest.duration)
        let key = "\(trim.start)-\(trim.end)-\(edits.speed)-\(edits.crop.rawValue)"
        var cut = edits
        cut.loop = false
        guard let plan = try? await TimelapseRender.plan(source: source, edits: cut, forVideo: false) else { return }
        if key != stabKey || stabSteps == nil {
            stabSteps = nil
            let fps = max(1, Int(plan.videoComposition.frameDuration.timescale))
            guard let steps = try? await TimelapseFrames.pathSteps(plan: plan, fps: fps, progress: { _ in }) else { return }
            stabSteps = steps
            stabKey = key
        }
        guard !Task.isCancelled, let steps = stabSteps, edits.stabilize != .off else { return }
        var loopPlan = edits
        loopPlan.loop = edits.loop
        guard let shownPlan = try? await TimelapseRender.plan(source: source, edits: loopPlan) else { return }
        guard !Task.isCancelled else { return }
        show(shownPlan, corrections: TimelapseFrames.stabilizationCorrections(steps: steps, mode: edits.stabilize))
    }

    /** The film look on one picture from the middle of the kept piece, 720 px: what the look does, not the render. */
    private func scheduleFilmSample() {
        filmTask?.cancel()
        guard let id = edits.film else {
            filmSample = nil
            return
        }
        let strength = edits.filmStrength
        let trim = edits.clampedTrim(duration: manifest.duration)
        let at = (trim.start + trim.end) / 2 * manifest.duration
        let source = source
        filmTask = Task { [weak self] in
            // Reading the stock and developing block a thread: keep both off the main actor, one at a time.
            let sample: CGImage? = await Task.detached(priority: .userInitiated) { [weak self] () -> CGImage? in
                guard let frame = await TimelapseRender.frame(of: source, at: at, maxSide: 720) else { return nil }
                let film: TimelapseFilm
                if let have = await self?.cachedFilm(id) { film = have } else {
                    guard let made = try? TimelapseFilm(look: id) else { return nil }
                    await self?.keepFilm(made, id)
                    film = made
                }
                return try? await film.develop(frame, strength: strength)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.filmSample = sample
        }
    }

    private func cachedFilm(_ id: String) -> TimelapseFilm? { filmId == id ? film : nil }
    private func keepFilm(_ made: TimelapseFilm, _ id: String) {
        film = made
        filmId = id
    }

    // MARK: - Export

    func cancelExport() { exportTask?.cancel() }

    /** A new MP4 render: saved to Photos, or handed to the share panel. */
    func exportVideo(toPhotos: Bool) {
        run(.video(save: toPhotos)) { [self] in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(manifest.id + "-" + stamp() + ".mp4")
            try await renderVideo(to: url)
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
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(manifest.id + "-" + stamp() + ".gif")
            if edits.needsFrameRender {
                // Boomerang, film, stabilization and blur are made in a video first; the GIF is made from that.
                let video = FileManager.default.temporaryDirectory.appendingPathComponent(manifest.id + "-" + stamp() + "-gif.mp4")
                defer { try? FileManager.default.removeItem(at: video) }
                var forGif = edits
                forGif.loop = false
                try await renderVideo(to: video, edits: forGif, share: 0.7)
                var plain = TimelapseEdits()
                plain.speed = 1
                let plan = try await TimelapseRender.plan(source: video, edits: plain, forVideo: false)
                try await TimelapseRender.exportGif(plan, width: gifSettings.width, fps: gifSettings.fps, to: url) { [weak self] p in
                    Task { @MainActor in self?.progress = 0.7 + 0.3 * p }
                }
            } else {
                let plan = try await TimelapseRender.plan(source: source, edits: edits, forVideo: false)
                try await TimelapseRender.exportGif(plan, width: gifSettings.width, fps: gifSettings.fps, to: url) { [weak self] p in
                    Task { @MainActor in self?.progress = p }
                }
            }
            markExported()
            shareURLs = [url]
        }
    }

    /** The MP4 of [edits]: a plain composition export, or the picture by picture render when an effect asks. */
    private func renderVideo(to url: URL, edits: TimelapseEdits? = nil, share: Double = 1) async throws {
        let edits = edits ?? self.edits
        let report: @Sendable (Double) -> Void = { [weak self] p in
            Task { @MainActor in self?.progress = share * p }
        }
        if edits.needsFrameRender {
            // Reading the stock's LUTs blocks: not on the main actor.
            let stage = try await Task.detached { try TimelapseFilm.stage(for: edits) }.value
            try await TimelapseFrames.export(source: source, edits: edits, film: stage, to: url, progress: report)
        } else {
            let plan = try await TimelapseRender.plan(source: source, edits: edits)
            try await TimelapseRender.exportVideo(plan, to: url, progress: report)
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
