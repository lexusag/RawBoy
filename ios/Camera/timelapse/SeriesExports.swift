import AVFoundation
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import OSLog
import RawBoyEngine
import UIKit
import os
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

    typealias Kind = SeriesExportKind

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
    /** A finished file waiting for the iPhone's share menu (`share`). */
    private(set) var ready: URL?
    /** The progress window is up: the menu opens once that is gone, instead of a message. */
    var watched = false
    /** What went wrong, or that a file is ready, for whichever screen is open. */
    @Published var notices: [Notice] = []
    /** Counts the packages changed here, so that the gallery's list is read again. */
    @Published private(set) var changes = 0

    nonisolated static let gifWidth = 480
    nonisolated static let gifFps = 12
    nonisolated static let gifSeconds = 30

    /** How many frames of a clip of [count] frames at [fps] a GIF takes. */
    nonisolated static func gifFrames(_ count: Int, fps: Int) -> Int {
        let step = max(1, Double(fps) / Double(gifFps))
        return min(gifSeconds * gifFps, max(1, Int(Double(count) / step)))
    }

    private var task: Task<Void, Never>?

    /** The phone is too hot to develop (ThermalPolicy.pauseDevelop): the export stands still, and the screen may lock. */
    @Published private(set) var hot = false
    func setHot(_ on: Bool) { if hot != on { hot = on } }
    /** At work now, so the screen has to stay on. */
    var busy: Bool { job != nil && !hot }

    func cancel() { task?.cancel() }

    private static func limit(_ kind: Kind) -> FrameDeveloper.Limit {
        kind == .final ? FrameDeveloper.Limit(short: 2160, long: 3840) : FrameDeveloper.Limit(short: 1080, long: 1920)
    }

    /** What a finished file was made of: with the same again it needn't be made. */
    private static func edits(_ series: TimelapseManifest.Series, _ state: String, frames: Int) -> String {
        let text = "1|\(state)|\(series.fps)|\(series.every)|\(series.trimStart)|\(series.trimEnd)|\(frames)"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /** The finished file of [kind] with these very edits is there already. */
    static func isMade(_ kind: Kind, _ manifest: TimelapseManifest, state: String, frames: Int) -> Bool {
        guard let series = manifest.series, let made = TimelapseStore.load(manifest.id)?.series?.made?[kind.rawValue] else { return false }
        return made == edits(series, state, frames: frames) && FileManager.default.fileExists(atPath: TimelapseStore.madeURL(manifest.id, kind).path)
    }

    /** [state]: the develop of every frame. A file that is there already is only put before the share menu. */
    func start(_ kind: Kind, _ manifest: TimelapseManifest, state: String) {
        guard let series = manifest.series else { return }
        guard let source = SeriesSource(manifest) else {
            notices.post(Notice(tr("The frames can't be opened. If they are on an SSD, connect it."), level: .critical))
            return
        }
        let file = Self.shareFile(manifest, kind)
        if Self.isMade(kind, manifest, state: state, frames: source.count) {
            try? FileManager.default.removeItem(at: file)
            if (try? FileManager.default.copyItem(at: TimelapseStore.madeURL(manifest.id, kind), to: file)) != nil {
                ready = file
                return
            }
        }
        guard job == nil else {
            notices.post(Notice(tr("Another series is being exported. Start this one when it ends."), level: .warning))
            return
        }
        ready = nil
        notices.clear(key: Self.readyKey)
        var picked = series.picked(count: source.count)
        if kind == .gif {
            let step = Double(series.fps) / Double(Self.gifFps)
            let clip = picked
            let count = Self.gifFrames(clip.count, fps: series.fps)
            picked = (0..<count).map { clip[min(clip.count - 1, Int(Double($0) * max(1, step)))] }
        }
        Self.waited = 0
        job = Job(id: manifest.id, kind: kind, total: picked.count)
        task = Task {
            do {
                let start = Date()
                let missing = kind == .gif
                    ? try await Self.gif(source, picked, state, to: file, report)
                    : try await Self.video(source, picked, state, fps: series.fps, limit: Self.limit(kind), to: file, report)
                try Task.checkCancellation()
                SeriesPace().learn(series.format, kind, frames: picked.count, seconds: Date().timeIntervalSince(start) - Self.waited)
                keep(manifest.id, kind, file, edits: Self.edits(series, state, frames: source.count))
                if watched { ready = file } else { offer(file) }
                if missing > 0 {
                    notices.post(Notice(tr("Frames that couldn't be read: %s. A neighbouring frame stands in for each.", missing),
                                        level: .warning, key: "seriesGaps", held: true))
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

    private static let readyKey = "seriesReady"

    /** Says the file is there; the menu opens from the message only, never over some later sheet. */
    private func offer(_ file: URL) {
        notices.post(Notice(tr(file.pathExtension == "gif" ? "The GIF is ready" : "The video is ready"), level: .warning,
                            icon: "checkmark.circle.fill", key: Self.readyKey, action: NoticeAction(tr("Save or share")) { [weak self] in
            self?.notices.clear(key: Self.readyKey)
            self?.ready = file
            self?.share()
        }))
    }

    /** The name other apps show: "RawBoy timelapse 2026-12-26 1913.mp4". */
    private static func shareFile(_ manifest: TimelapseManifest, _ kind: Kind) -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmm"
        let name = "RawBoy timelapse \(f.string(from: manifest.created))" + (kind == .fast ? " 1080p.mp4" : kind == .final ? " 4K.mp4" : ".gif")
        return FileManager.default.temporaryDirectory.appendingPathComponent(name)
    }

    /**
     * The iPhone's own menu over whatever is on screen: Photos, Files, other apps. Shown by UIKit, as the finished file may meet the
     * editor, the gallery or the camera. Closed without a choice nothing is lost: the file is kept with the series.
     */
    func share() {
        guard let file = ready else { return }
        ready = nil
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        // Not on screen (a call, another app): the menu would be lost.
        guard var top = scene?.keyWindow?.rootViewController else { return offer(file) }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let menu = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        menu.popoverPresentationController?.sourceView = top.view
        top.present(menu, animated: true)
    }

    private func report(_ done: Int, _ seconds: Double) {
        guard var j = job else { return }
        j.done = done
        j.left = done >= 3 && done < j.total ? max(1, Int(max(0, seconds - Self.waited) / Double(done) * Double(j.total - done))) : nil
        job = j
    }

    /** The file stays with the series: shared again without a render, and the originals can go later and leave the video. */
    private func keep(_ id: String, _ kind: Kind, _ file: URL, edits: String) {
        let kept = TimelapseStore.madeURL(id, kind)
        let part = kept.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: part)
        // A clone on the phone's own disk: it takes no room of its own while the shared one is there. The last one stays
        // until this one is whole.
        do {
            try FileManager.default.copyItem(at: file, to: part)
            if FileManager.default.fileExists(atPath: kept.path) {
                _ = try FileManager.default.replaceItemAt(kept, withItemAt: part)
            } else {
                try FileManager.default.moveItem(at: part, to: kept)
            }
        } catch {
            try? FileManager.default.removeItem(at: part)
            Self.log.error("series clip: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard var m = TimelapseStore.load(id) else { return }
        m.exported = true
        var made = m.series?.made ?? [:]
        made[kind.rawValue] = edits
        m.series?.made = made
        try? TimelapseStore.save(m)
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
    private nonisolated static func video(_ source: SeriesSource, _ picked: [Int], _ state: String, fps: Int, limit: FrameDeveloper.Limit,
                                          to file: URL, _ report: Report) async throws -> Int {
        let developer = try FrameDeveloper()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("series-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var size = (0, 0), pieces: [URL] = []
        var gaps = SeriesGaps<CVPixelBuffer>(frames: picked.count)
        let start = Date()
        while pieces.count * piece < picked.count {
            let first = pieces.count * piece
            let url = folder.appendingPathComponent("\(pieces.count).mp4")
            try await onScreen()
            let before = await departures
            var writer: FrameWriter?
            func opened() throws -> FrameWriter {
                try FrameWriter(url: url, width: size.0, height: size.1, fps: fps, bitsPerPixel: TimelapseFrames.finalBpp,
                                format: kCVPixelFormatType_32BGRA, srgb: true)
            }
            // Frames are decoded a few ahead, each on a thread of its own, while the GPU develops one and the encoder writes another.
            var ahead: [Task<FrameDeveloper.Frame, Error>] = []
            var next = first
            let end = min(first + piece, picked.count)
            let gapsBefore = gaps
            var written = 0
            defer { ahead.forEach { $0.cancel() } }
            do {
                for n in first..<end {
                    try await onScreen()
                    let lanes = lanes(source.format)
                    while next < end, ahead.count < lanes + 1 {
                        let index = picked[next]
                        ahead.append(Task { try await decode(lanes) { try twice { try source.frame(index, state, limit: limit, on: developer) } } })
                        next += 1
                    }
                    let picture: Result<CVPixelBuffer, Error>
                    switch await ahead.removeFirst().result {
                    case let .success(frame):
                        if size.0 == 0 { size = frame.size }
                        if writer == nil { writer = try opened() }
                        guard let buffer = writer?.makeBuffer() else {
                            throw TimelapseFrames.Failure(message: tr("Not enough memory for the video"))
                        }
                        let into = UncheckedBuffer(buffer)
                        try await onQueue { try developer.render(frame, into: into.value) }
                        picture = .success(buffer)
                    case let .failure(error):
                        // The frames are gone (a drive pulled out), or iOS took the GPU: not this frame's fault.
                        if !FileManager.default.fileExists(atPath: source.files[picked[n]].path) { throw error }
                        if await departures != before { throw error }
                        picture = .failure(error)
                    }
                    for buffer in try gaps.next(picture) {
                        if writer == nil { writer = try opened() }
                        try await writer?.append(buffer, index: written)
                        written += 1
                    }
                    await report(n + 1, Date().timeIntervalSince(start))
                }
                try await writer?.finish()
                pieces.append(url)
            } catch {
                writer?.cancel()
                try? FileManager.default.removeItem(at: url)
                // Away meanwhile: that is why. Else it is a real failure.
                guard !(error is CancellationError), await departures != before else { throw error }
                gaps = gapsBefore
                log.notice("series video: piece \(pieces.count) again after the background")
            }
        }
        try gaps.end()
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
        log.notice("series video: \(picked.count) frames, \(gaps.missing) unreadable, \(size.0)x\(size.1) in \(seconds, privacy: .public) s")
        return gaps.missing
    }

    /** A frame that didn't open is tried once more: memory may have been short for a moment. */
    private nonisolated static func twice<T>(_ work: () throws -> T) throws -> T {
        do { return try work() } catch { return try work() }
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

    /**
     * Threads that decode at once. A ProRAW frame is decoded by the processor alone and holds about 25 bytes a pixel (300 MB for
     * 12 MP). A sensor's frame takes little, and half of its time its thread only waits for the GPU: more of them keep both busy.
     */
    private nonisolated static func lanes(_ format: IntervalFormat) -> Int {
        let cores = ProcessInfo.processInfo.activeProcessorCount, light = format != .proRaw
        let room = Int(os_proc_available_memory() / (light ? 200 << 20 : 500 << 20))
        return max(1, min(light ? cores + 1 : min(4, cores - 2), room))
    }

    private nonisolated static let decoders: OperationQueue = {
        let q = OperationQueue()
        q.name = "RawBoy-series-decode"
        q.qualityOfService = .userInitiated
        return q
    }()

    private nonisolated static func decode<T: Sendable>(_ lanes: Int, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        decoders.maxConcurrentOperationCount = lanes
        return try await withCheckedThrowingContinuation { c in
            decoders.addOperation { c.resume(with: Result { try autoreleasepool(invoking: work) }) }
        }
    }

    /** A buffer handed to the queue that draws it, and used by nobody else meanwhile. */
    private struct UncheckedBuffer: @unchecked Sendable {
        let value: CVPixelBuffer
        init(_ value: CVPixelBuffer) { self.value = value }
    }

    private nonisolated static func gif(_ source: SeriesSource, _ picked: [Int], _ state: String, to file: URL,
                                        _ report: Report) async throws -> Int {
        // Made in a folder of its own: a GIF that is stopped would leave ImageIO's unfinished file beside the target.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("series-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = folder.appendingPathComponent("clip.gif")
        guard let to = CGImageDestinationCreateWithURL(part as CFURL, UTType.gif.identifier as CFString, picked.count, nil) else {
            throw TimelapseFrames.Failure(message: tr("Export failed: %s", "GIF"))
        }
        CGImageDestinationSetProperties(to, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let each = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / Double(gifFps)]] as CFDictionary
        let developer = try FrameDeveloper()
        let start = Date()
        var gaps = SeriesGaps<CGImage>(frames: picked.count)
        for (n, index) in picked.enumerated() {
            let made: Result<CGImage, Error>
            while true {
                try await onScreen()
                let before = await departures
                do {
                    made = .success(try await onQueue { try twice { try picture(source, index, state, developer) } })
                    break
                } catch {
                    if error is CancellationError { throw error }
                    // Away meanwhile: again.
                    if await departures != before { continue }
                    if !FileManager.default.fileExists(atPath: source.files[index].path) { throw error }
                    made = .failure(error)
                    break
                }
            }
            for image in try gaps.next(made) { CGImageDestinationAddImage(to, image, each) }
            await report(n + 1, Date().timeIntervalSince(start))
        }
        try gaps.end()
        guard CGImageDestinationFinalize(to) else { throw TimelapseFrames.Failure(message: tr("Export failed: %s", "GIF")) }
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: part, to: file)
        return gaps.missing
    }

    /** A frame for a GIF: developed as the 1080p video's and scaled down. The width is what counts, whichever way it was shot. */
    private nonisolated static func picture(_ source: SeriesSource, _ index: Int, _ state: String, _ developer: FrameDeveloper) throws -> CGImage {
        let frame = try source.frame(index, state, limit: FrameDeveloper.Limit(short: 1080, long: 1920), on: developer)
        let (w, h) = frame.size
        var made: CVPixelBuffer?
        let options = [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, options, &made)
        guard let buffer = made else { throw TimelapseFrames.Failure(message: tr("Not enough memory for the video")) }
        try developer.render(frame, into: buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        let height = max(1, Int((Double(h) * Double(gifWidth) / Double(w)).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let whole = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)?.makeImage(),
              let small = CGContext(data: nil, width: gifWidth, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) else {
            throw TimelapseFrames.Failure(message: tr("Not enough memory for the video"))
        }
        small.interpolationQuality = .high
        small.draw(whole, in: CGRect(x: 0, y: 0, width: gifWidth, height: height))
        guard let image = small.makeImage() else { throw TimelapseFrames.Failure(message: tr("Not enough memory for the video")) }
        return image
    }
}
