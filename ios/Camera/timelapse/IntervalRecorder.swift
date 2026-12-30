import AVFoundation
import Foundation
import OSLog
import RawBoyEngine
import SwiftUI
import UIKit

extension IntervalFormat {
    /** The camera's own format behind it; a finished photo is taken beside Bayer, whose viewfinder it shares. */
    var camera: RawFormat { self == .proRaw ? .proRaw : .bayer }
    /** The finished photo's codec; nil for a raw. */
    var photo: AVVideoCodecType? {
        switch self {
        case .heic: .hevc
        case .jpeg: .jpeg
        case .compressed, .proRaw: nil
        }
    }
}

/** What a series needs from the camera, so that the loop can be run without one. */
struct IntervalCamera {
    struct Shot {
        /** The frame's file, in the series' format. */
        let file: Data
        /** The exposure the frame was taken at. */
        let exposure: ExposureRamp.Exposure
    }

    var capture: @MainActor () async throws -> Shot
    /** How far the scene meters from the camera's own aim now, EV. */
    var offset: @MainActor () -> Double?
    var expose: @MainActor (ExposureRamp.Exposure) -> Void
    /** The exposure held at the start and the lens's ranges. */
    var start: ExposureRamp.Exposure
    var isoRange: ClosedRange<Double>
    var secondsRange: ClosedRange<Double>
}

/**
 * Shoots a RAW timelapse: a frame at every slot (`IntervalClock`), each written into the package on its own before the next
 * one is due, so whatever ends the series (space, heat, a call, a crash) costs no frame that was taken. Owned by the camera's
 * view model, which holds the exposure, white balance and focus for it and tells it when the camera goes away.
 */
@MainActor
final class IntervalRecorder: ObservableObject {
    nonisolated static let log = Logger(subsystem: "app.rawboy.camera", category: "Interval")

    /** A series under way. */
    struct Run: Equatable {
        let id: String
        let planned: Int?
        let step: Int
        let format: IntervalFormat
        let bytesPerFrame: Int64
        /** `ProcessInfo.systemUptime` at the first slot, and when the next frame is due. */
        let start: TimeInterval
        var nextAt: TimeInterval
        var taken = 0
        var bytes: Int64 = 0

        var clipSeconds: Int { IntervalForecast.clipSeconds(frames: taken) }
        /** Seconds until the last planned frame; nil until stopped. */
        func left(now: TimeInterval) -> Int? { planned.map { max(0, Int((start + Double($0 * step) - now).rounded())) } }
        /** 0...1 of the planned series. */
        var done: Double? { planned.map { min(1, Double(taken) / Double(max(1, $0))) } }
    }

    @Published var settings: IntervalSettings { didSet { if settings != oldValue { store() } } }
    /** TIMELAPSE opens in Interval (else in the quick mode). */
    @Published var wanted: Bool { didSet { UserDefaults.standard.set(wanted, forKey: Self.wantedKey) } }
    @Published private(set) var run: Run?
    /** The screen has gone black to keep the phone cool; the series goes on. */
    @Published private(set) var dark = false
    /** Bytes free where the series would be written; nil before the first reading. */
    @Published private(set) var free: Int64?
    /** The note under the smooth exposure switch: what it will do. */
    @Published var smoothHint = false
    /** The drive the next series is written to; nil = the phone. */
    @Published private(set) var drive: SeriesDrive?

    /** The series is over and its manifest is on disk (nil: not one frame was taken). */
    var onEnd: (TimelapseManifest?, IntervalEnd) -> Void = { _, _ in }
    /** The first frame is on disk: its develop, size and cover. */
    var onFirstFrame: (URL, String) -> Void = { _, _ in }

    private static let settingsKey = "camera.interval"
    private static let wantedKey = "camera.intervalMode"
    private static let driveKey = "camera.intervalDrive"
    private static let guardSeconds: TimeInterval = 5
    /** The black screen comes this long after the start or the last touch. */
    static let darkAfter: TimeInterval = 10

    private var manifest: TimelapseManifest?
    private var folder: URL?
    private var task: Task<Void, Never>?
    private var darkTask: Task<Void, Never>?
    private(set) var darkAt: TimeInterval = 0

    init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(IntervalSettings.self, from: $0) } ?? IntervalSettings()
        wanted = UserDefaults.standard.bool(forKey: Self.wantedKey)
    }

    private func store() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
    }

    /** [picked]: a folder on a drive; nil: back to the phone. False when it can't be used. */
    @discardableResult
    func setDrive(_ picked: URL?) -> Bool {
        guard run == nil else { return false }
        drive = picked.flatMap(SeriesDrive.init(picked:))
        UserDefaults.standard.set(drive?.bookmark, forKey: Self.driveKey)
        Task { await refreshFree() }
        return picked == nil || drive != nil
    }

    /** The drive used last, if it is connected; one that was unplugged is let go. */
    func findDrive() {
        guard run == nil else { return }
        if let drive, (try? drive.url.checkResourceIsReachable()) != true { self.drive = nil }
        if drive == nil, let kept = UserDefaults.standard.data(forKey: Self.driveKey) { drive = SeriesDrive(bookmark: kept) }
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: - Forecast

    /** Frames the free space holds, when that is fewer than planned (or than an hour of an endless series); nil = enough. */
    var short: Int? {
        guard let free else { return nil }
        let fit = IntervalForecast.framesThatFit(freeBytes: free, bytesPerFrame: settings.bytesPerFrame(settings.format))
        return fit < (settings.frames ?? 3600 / settings.step) ? fit : nil
    }

    /** The series can't be started: it doesn't fit. One without an end may, as long as there is room for a frame; it ends by itself. */
    var blocked: Bool { short.map { !settings.endless || $0 == 0 } ?? false }

    /** Bytes missing for the series (for a frame, without an end); 0 = it fits. */
    var missing: Int64 {
        guard let free else { return 0 }
        let f = settings.format
        return IntervalForecast.missing(settings.endless ? settings.bytesPerFrame(f) : settings.bytes(f), freeBytes: free)
    }

    func refreshFree() async {
        let folder = folder ?? drive?.url
        take(free: await Task.detached(priority: .utility) { Self.freeBytes(folder) }.value)
    }

    /** The disk a series would go to and its space as they are right now, for the press of the shutter. */
    func checkFree() {
        findDrive()
        take(free: Self.freeBytes(drive?.url))
    }

    private func take(free read: Int64?) {
        var bytes = read
        #if DEBUG
        // A full phone, for the screenshots.
        if let set = ProcessInfo.processInfo.environment["RAWBOY_FREE_BYTES"].flatMap({ Int64($0) }) { bytes = set }
        #endif
        if bytes != free { free = bytes }
    }

    /** Free bytes on the disk that has [folder]; the phone's own without one. */
    nonisolated static func freeBytes(_ folder: URL?) -> Int64 {
        guard var folder else { return UnsavedStore.freeBytes() }
        // The URL keeps the first answer it got otherwise.
        folder.removeAllCachedResourceValues()
        guard let v = try? folder.resourceValues(forKeys: [.volumeIsInternalKey, .volumeAvailableCapacityKey]),
              v.volumeIsInternal == false, let bytes = v.volumeAvailableCapacity else { return UnsavedStore.freeBytes() }
        return Int64(bytes)
    }

    func toggleSmooth() {
        settings.smooth.toggle()
        withAnimation(.easeOut(duration: 0.16)) { smoothHint = settings.smooth }
    }

    // MARK: - The series

    /** Begins a series; the camera holds its exposure, white balance and focus already. Throws when the package can't be made. */
    func start(_ camera: IntervalCamera, smooth: Bool, compress: Bool = false) throws {
        guard run == nil else { return }
        var m = try TimelapseStore.create(kind: .rawFrames)
        m.series = .init(interval: settings.step, planned: settings.frames ?? 0, format: settings.format, smooth: smooth)
        m.series?.compress = compress && IntervalSettings.compresses(settings.format, onDrive: drive != nil) ? true : nil
        m.series?.drive = drive?.bookmark
        m.series?.driveName = drive?.name
        let folder = drive?.url.appendingPathComponent(m.id, isDirectory: true) ?? TimelapseStore.framesURL(m.id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TimelapseStore.save(m)
        } catch {
            TimelapseStore.delete(m.id)
            throw error
        }
        TimelapseStore.live = m.id
        manifest = m
        self.folder = folder
        smoothHint = false
        let t0 = Self.now
        run = Run(id: m.id, planned: settings.frames, step: settings.step, format: settings.format,
                  bytesPerFrame: settings.bytesPerFrame(settings.format), start: t0, nextAt: t0)
        keepLight()
        Self.log.notice("series \(m.id, privacy: .public): every \(self.settings.step) s, \(self.settings.frames ?? 0) frames, \(self.settings.format.rawValue, privacy: .public), smooth \(smooth)")
        task = Task { await loop(m.id, camera, folder, smooth: smooth) }
    }

    /** Ends the series now. A frame still being taken is let go; those on disk stay. */
    func stop(_ end: IntervalEnd) {
        guard let run, var m = manifest else { return }
        settings.smooth = false
        let written = folder
        task?.cancel()
        task = nil
        darkTask?.cancel()
        darkTask = nil
        dark = false
        self.run = nil
        manifest = nil
        folder = nil
        TimelapseStore.live = nil
        Self.log.notice("series \(run.id, privacy: .public) ended: \(end.rawValue, privacy: .public), \(run.taken) frames, \(run.bytes) bytes")
        guard run.taken > 0 else {
            if let written { try? FileManager.default.removeItem(at: written) }
            TimelapseStore.delete(run.id)
            return onEnd(nil, end)
        }
        m.series?.ended = end
        m.state = .ready
        m.frameCount = run.taken
        m.bytes = run.bytes
        m.fps = Double(IntervalForecast.clipFps)
        m.duration = Double(run.taken) / m.fps
        // An unwritable manifest (no space at all) stays `recording`: the next start finds the frames (removeUnfinished).
        try? TimelapseStore.save(m)
        settings.frameBytes[run.format.rawValue] = run.bytes / Int64(run.taken)
        onEnd(m, end)
    }

    /** The running series' manifest, if it is [id]. */
    func manifest(_ id: String) -> TimelapseManifest? { manifest?.id == id ? manifest : nil }

    /** What the first frame said about the series: its develop as shot and its size. */
    func describe(_ id: String, _ edit: (inout TimelapseManifest) -> Void) {
        if var m = manifest, m.id == id {
            edit(&m)
            manifest = m
            try? TimelapseStore.save(m)
        } else if var m = TimelapseStore.load(id) {
            // The series was over before its first frame was developed.
            edit(&m)
            try? TimelapseStore.save(m)
        }
    }

    private func loop(_ id: String, _ camera: IntervalCamera, _ folder: URL, smooth: Bool) async {
        guard let first = run else { return }
        let clock = IntervalClock(interval: Double(first.step), slots: first.planned)
        var ramp = smooth ? ExposureRamp(start: camera.start, isoRange: camera.isoRange,
                                                  secondsRange: camera.secondsRange, interval: Double(first.step)) : nil
        var slot = -1, n = 0, failures = 0
        var nextGuard = first.start
        while let next = clock.next(after: slot, elapsed: Self.now - first.start) {
            let due = first.start + clock.time(of: next)
            run?.nextAt = due
            // The room is looked at while waiting, never between a slot and its frame.
            if Self.now >= nextGuard {
                nextGuard = Self.now + Self.guardSeconds
                await refreshFree()
                guard !Task.isCancelled else { return }
                if let free, free - (run?.bytesPerFrame ?? 0) < TimelapseLimits.freeFloor { return stop(.space) }
                let battery = UIDevice.current.batteryLevel
                let state = UIDevice.current.batteryState
                if battery >= 0, battery <= RecordingGuard.minBattery, state != .charging, state != .full { return stop(.battery) }
            }
            let wait = due - Self.now
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            slot = next
            let target = ramp?.targetEv ?? 0
            do {
                let shot = try await camera.capture()
                guard !Task.isCancelled else { return }
                let frame = IntervalFrame(n: n, t: clock.time(of: next),
                                          ev: ramp == nil ? 0 : ExposureRamp.correctionEv(targetEv: target, applied: shot.exposure, start: camera.start))
                let url = folder.appendingPathComponent(IntervalFrame.fileName(n, first.format))
                do {
                    try await Task.detached(priority: .userInitiated) { [frame] in
                        var frame = frame
                        frame.bytes = Int64(shot.file.count)
                        if !first.format.isRaw { frame.light = PictureFrame.light(shot.file) }
                        try shot.file.write(to: url, options: .atomic)
                        try TimelapseStore.log(frame, to: id)
                    }.value
                } catch {
                    Self.log.error("series frame \(n): \(error.localizedDescription, privacy: .public)")
                    return stop(Self.isFull(error) ? .space : drive != nil ? .disk : .interrupted)
                }
                guard !Task.isCancelled else { return }
                n += 1
                failures = 0
                run?.taken = n
                run?.bytes += Int64(shot.file.count)
                if n == 1 { onFirstFrame(url, id) }
            } catch {
                failures += 1
                Self.log.error("series slot \(next): \(error.localizedDescription, privacy: .public)")
                guard !Task.isCancelled else { return }
                // One missed frame is not the end of a night; a camera that gave three no more is gone.
                if failures >= 3 { return stop(.interrupted) }
            }
            if let offset = camera.offset(), ramp != nil {
                let before = ramp?.targetEv
                if let exposure = ramp?.advance(offset: offset), ramp?.targetEv != before { camera.expose(exposure) }
            }
        }
        if !Task.isCancelled { stop(.done) }
    }

    private static func isFull(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError
            || e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC)
    }

    // MARK: - The black screen

    /** A touch, or the start: the screen is lit, and goes black again after `darkAfter`. */
    func keepLight() {
        guard run != nil else { return }
        if dark { dark = false }
        darkAt = Self.now + Self.darkAfter
        darkTask?.cancel()
        darkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.darkAfter))
            // Not under VoiceOver, which needs the controls.
            guard !Task.isCancelled, let self, run != nil else { return }
            guard !UIAccessibility.isVoiceOverRunning else { return keepLight() }
            dark = true
        }
    }

    #if DEBUG
    /** A series as it would look under way, for the Simulator's screenshots. */
    func probe(taken: Int, dark: Bool) {
        run = Run(id: "probe", planned: settings.frames, step: settings.step, format: settings.format, bytesPerFrame: 8_500_000,
                  start: Self.now - Double(taken * settings.step), nextAt: Self.now + 3, taken: taken, bytes: Int64(taken) * 8_500_000)
        self.dark = dark
        darkAt = Self.now + 10
    }
    #endif
}
