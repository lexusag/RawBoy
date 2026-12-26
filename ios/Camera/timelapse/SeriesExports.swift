import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import OSLog
import RawBoyEngine
import UIKit
import UniformTypeIdentifiers

/**
 * Makes the finished files of RAW series, one at a time: a video from the originals, or a GIF. Belongs to no screen: the
 * editor can be closed meanwhile, and the series' tile shows how far it is. It needs the GPU, so it stands still while the
 * app is in the background and goes on when it is back.
 */
@MainActor
final class SeriesExports: ObservableObject {
    static let shared = SeriesExports()
    nonisolated private static let log = Logger(subsystem: "app.rawboy.camera", category: "SeriesExport")

    enum Kind: Equatable { case photos, share, gif }

    struct Job: Equatable {
        let id: String
        let kind: Kind
        let total: Int
        var done = 0
        /** Seconds the rest takes at the pace so far; nil in the first frames. */
        var left: Int?
        var fraction: Double { Double(done) / Double(max(1, total)) }
    }

    @Published private(set) var job: Job?
    /** A finished file for the share sheet, and what went wrong or right, for the screen that is open. */
    @Published var shared: URL?
    @Published var notices: [Notice] = []
    /** Counts the packages changed here, so that the gallery's list is read again. */
    @Published private(set) var changes = 0

    nonisolated static let videoSide = 3840
    nonisolated static let gifWidth = 480
    nonisolated static let gifFps = 12
    nonisolated static let gifSeconds = 30

    private var task: Task<Void, Never>?

    /** The phone is too hot to develop (ThermalPolicy.pauseDevelop): the export stands still, and the screen may lock. */
    @Published private(set) var hot = false
    func setHot(_ on: Bool) { if hot != on { hot = on } }
    /** At work now, so the screen has to stay on. */
    var busy: Bool { job != nil && !hot }

    func cancel() { task?.cancel() }

    /** [state]: the develop of every frame. [save]: the camera's way into Photos (its error, or nil). */
    func start(_ kind: Kind, _ manifest: TimelapseManifest, state: String, save: @escaping (URL) async -> Error?) {
        guard job == nil, let series = manifest.series else { return }
        guard let source = SeriesSource(manifest) else {
            notices.post(Notice(tr("The frames can't be opened. If they are on an SSD, connect it."), level: .critical))
            return
        }
        var picked = series.picked(count: source.count)
        if kind == .gif {
            let step = Double(series.fps) / Double(Self.gifFps)
            let clip = picked
            let count = min(Self.gifSeconds * Self.gifFps, max(1, Int(Double(clip.count) / max(1, step))))
            picked = (0..<count).map { clip[min(clip.count - 1, Int(Double($0) * max(1, step)))] }
        }
        Self.waited = 0
        job = Job(id: manifest.id, kind: kind, total: picked.count)
        let name = manifest.id + (kind == .gif ? ".gif" : ".mp4")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        task = Task {
            do {
                let size: (Int, Int)
                if kind == .gif {
                    size = try await Self.gif(source, picked, state, to: file, report)
                } else {
                    size = try await Self.video(source, picked, state, fps: series.fps, to: file, report)
                }
                try Task.checkCancellation()
                if kind != .gif { keepClip(manifest.id, file, frames: picked.count, size: size) }
                if kind == .photos {
                    if let error = await save(file) {
                        notices.post(Notice(tr("Could not save the video: %s. It is kept: tap Retry.", error.localizedDescription), level: .critical,
                                            action: NoticeAction(tr("Retry")) { self.saveAgain(manifest.id, save) }))
                    } else {
                        notices.post(Notice(tr("Video saved to Photos › %s", Edition.album)))
                    }
                } else {
                    shared = file
                }
                if var m = TimelapseStore.load(manifest.id) {
                    m.exported = true
                    try? TimelapseStore.save(m)
                }
            } catch {
                try? FileManager.default.removeItem(at: file)
                if !(error is CancellationError) {
                    Self.log.error("series export: \(error.localizedDescription, privacy: .public)")
                    notices.post(Notice(tr("Export failed: %s", error.localizedDescription), level: .critical))
                }
            }
            job = nil
            task = nil
            changes += 1
        }
    }

    private func report(_ done: Int, _ seconds: Double) {
        guard var j = job else { return }
        j.done = done
        j.left = done >= 3 ? Int(max(0, seconds - Self.waited) / Double(done) * Double(j.total - done)) : nil
        job = j
    }

    /** The clip kept in the package, into Photos once more. */
    private func saveAgain(_ id: String, _ save: @escaping (URL) async -> Error?) {
        notices = []
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".mp4")
        let clip = TimelapseStore.clipURL(id)
        Task {
            do {
                // The saver may take its file away: the package keeps its own. Without that one the first file is all there is.
                if FileManager.default.fileExists(atPath: clip.path) {
                    try? FileManager.default.removeItem(at: file)
                    try FileManager.default.copyItem(at: clip, to: file)
                }
                if let error = await save(file) { throw error }
                notices.post(Notice(tr("Video saved to Photos › %s", Edition.album)))
            } catch {
                notices.post(Notice(tr("Could not save the video: %s. It is kept: tap Retry.", error.localizedDescription), level: .critical,
                                    action: NoticeAction(tr("Retry")) { self.saveAgain(id, save) }))
            }
        }
    }

    /** The video stays with the series: the originals can go later and leave it (`TimelapseStore.keepOnlyVideo`). */
    private func keepClip(_ id: String, _ file: URL, frames: Int, size: (Int, Int)) {
        let clip = TimelapseStore.clipURL(id)
        try? FileManager.default.removeItem(at: clip)
        // A clone on the phone's own disk: it takes no room of its own while Photos has the same file.
        do { try FileManager.default.copyItem(at: file, to: clip) } catch {
            Self.log.error("series clip: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Making

    private typealias Report = @MainActor (Int, Double) -> Void

    /** Times the app has left the screen since launch: iOS stops the GPU and the encoder then, whatever they are in the middle of. */
    private static var departures = 0
    private init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.departures += 1 }
        }
    }

    /** Frames in a piece of the video: what is done again at most after the app was away. */
    private nonisolated static let piece = 150

    /** Seconds spent waiting in this export: they say nothing about its pace. */
    private static var waited = 0.0

    /** Waits while the app is not on screen, as the GPU isn't ours then, and while the phone is too hot. */
    private static func onScreen() async throws {
        while UIApplication.shared.applicationState == .background || shared.hot {
            let from = Date()
            try await Task.sleep(for: .milliseconds(500))
            waited += Date().timeIntervalSince(from)
        }
        try Task.checkCancellation()
    }

    /**
     * The video, in pieces that are joined without encoding again: an encoder doesn't survive the app leaving the screen, so the
     * piece that was being written then is made anew and the rest stands.
     */
    private nonisolated static func video(_ source: SeriesSource, _ picked: [Int], _ state: String, fps: Int, to file: URL,
                                          _ report: Report) async throws -> (Int, Int) {
        let gpu = ExportGpu()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("series-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var size = (0, 0), pieces: [URL] = []
        let start = Date()
        while pieces.count * piece < picked.count {
            let first = pieces.count * piece
            let url = folder.appendingPathComponent("\(pieces.count).mp4")
            try await onScreen()
            let before = await departures
            var writer: FrameWriter?
            do {
                for n in first..<min(first + piece, picked.count) {
                    try await onScreen()
                    let image = try await onQueue { try source.full(picked[n], state, side: videoSide, gpu: gpu) }
                    if writer == nil {
                        if size.0 == 0 { size = (image.width / 2 * 2, image.height / 2 * 2) }
                        writer = try FrameWriter(url: url, width: size.0, height: size.1, fps: fps, bitsPerPixel: TimelapseFrames.finalBpp,
                                                 format: kCVPixelFormatType_32BGRA)
                    }
                    guard let writer, let buffer = writer.makeBuffer(), draw(image, into: buffer, size) else {
                        throw TimelapseFrames.Failure(message: tr("Not enough memory for the video"))
                    }
                    try await writer.append(buffer, index: n - first)
                    await report(n + 1, Date().timeIntervalSince(start))
                }
                try await writer?.finish()
                pieces.append(url)
            } catch {
                writer?.cancel()
                try? FileManager.default.removeItem(at: url)
                // Away meanwhile: that is why. Else it is a real failure.
                guard !(error is CancellationError), await departures != before else { throw error }
                log.notice("series video: piece \(pieces.count) again after the background")
            }
        }
        while true {
            try await onScreen()
            let before = await departures
            do {
                try await join(pieces, to: file)
                break
            } catch {
                guard !(error is CancellationError), await departures != before else { throw error }
            }
        }
        let seconds = Date().timeIntervalSince(start)
        log.notice("series video: \(picked.count) frames \(size.0)x\(size.1) in \(seconds, privacy: .public) s")
        return size
    }

    private nonisolated static func join(_ pieces: [URL], to file: URL) async throws {
        try? FileManager.default.removeItem(at: file)
        if pieces.count == 1 { return try FileManager.default.copyItem(at: pieces[0], to: file) }
        let whole = AVMutableComposition()
        guard let track = whole.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw TimelapseFrames.Failure(message: tr("Export failed: %s", "MP4"))
        }
        var at = CMTime.zero
        for url in pieces {
            let asset = AVURLAsset(url: url)
            guard let from = try await asset.loadTracks(withMediaType: .video).first else { continue }
            let range = try await from.load(.timeRange)
            try track.insertTimeRange(range, of: from, at: at)
            at = at + range.duration
        }
        guard let export = AVAssetExportSession(asset: whole, presetName: AVAssetExportPresetPassthrough) else {
            throw TimelapseFrames.Failure(message: tr("Export failed: %s", "MP4"))
        }
        export.outputURL = file
        export.outputFileType = .mp4
        await export.export()
        if export.status != .completed { throw export.error ?? TimelapseFrames.Failure(message: tr("Export failed: %s", "MP4")) }
    }

    /** Decodes and develops off the cooperative threads, which must not be blocked for a second at a time. */
    private nonisolated static let queue = DispatchQueue(label: "RawBoy-series-export", qos: .userInitiated)
    private nonisolated static func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            queue.async { c.resume(with: Result { try autoreleasepool(invoking: work) }) }
        }
    }

    private nonisolated static func draw(_ image: CGImage, into buffer: CVPixelBuffer, _ size: (Int, Int)) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let to = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: size.0, height: size.1, bitsPerComponent: 8,
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        // An odd side loses its last pixel row, nothing is scaled.
        to.draw(image, in: CGRect(x: 0, y: size.1 - image.height, width: image.width, height: image.height))
        return true
    }

    private nonisolated static func gif(_ source: SeriesSource, _ picked: [Int], _ state: String, to file: URL,
                                        _ report: Report) async throws -> (Int, Int) {
        guard let to = CGImageDestinationCreateWithURL(file as CFURL, UTType.gif.identifier as CFString, picked.count, nil) else {
            throw TimelapseFrames.Failure(message: tr("Export failed: %s", "GIF"))
        }
        CGImageDestinationSetProperties(to, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let each = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / Double(gifFps)]] as CFDictionary
        var size = (0, 0)
        let start = Date()
        for (n, index) in picked.enumerated() {
            while true {
                try await onScreen()
                let before = await departures
                do {
                    let probe = try await source.image(index, state, side: gifWidth * 2)
                    // The width is what counts for a GIF, whichever way the series was shot.
                    let side = probe.width >= probe.height ? gifWidth : gifWidth * probe.height / max(1, probe.width)
                    let image = try await source.image(index, state, side: side)
                    size = (image.width, image.height)
                    CGImageDestinationAddImage(to, image, each)
                    break
                } catch {
                    guard !(error is CancellationError), await departures != before else { throw error }
                }
            }
            await report(n + 1, Date().timeIntervalSince(start))
        }
        guard CGImageDestinationFinalize(to) else { throw TimelapseFrames.Failure(message: tr("Export failed: %s", "GIF")) }
        return size
    }
}
