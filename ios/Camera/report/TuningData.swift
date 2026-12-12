import Foundation
import OSLog
import RawBoyEngine

/**
 * Settings › Collect tuning data: what's needed to tune RawBoy Camera to an iPhone nobody here has, from anyone with
 * the app (TestFlight testers), without a Mac or Xcode. Port of Android's `report/TuningData.kt` (the Galaxy Z Fold7's
 * profile came from one of its zips); the zip's layout is the same, so `tools/camera_fit/fit.py` reads both.
 *
 * For each of the next [shotCount] shots it keeps, in Application Support/tuning, numbered on from the last collection:
 * - `<n>-vf.f16` / `<n>-raw.f16`: the viewfinder's 512 px linear copy at the shutter and the raw's (half-float RGB,
 *   upright), each with a `.txt` (`width height fullWidth fullHeight`, then a line of numbers);
 * - `<n>-crop.f16`: a 256 px full-resolution crop from the middle of the raw (noise: what the sensor gives at that ISO,
 *   which the 512 px copies average away), with its `.txt`;
 * - `<n>-shot.txt`: the shot's ISO, exposure, measured noise, the denoise it got, the viewfinder's GPU time and the
 *   decode and develop timings (the speed of an older phone).
 * The testers are asked for a few ordinary scenes, two shots with a finger over the lens (dark frames: read noise and
 * black level) and two of a plain evenly lit wall (grey frames: noise against brightness, shading). RawBoy's own log
 * lines (OSLogStore, this process only) are appended to `log.txt` after each shot (in the background: reading the store
 * took 10-20 s on an iPhone 11 Pro, and while it held the settings lock the shutter froze the viewfinder) and before
 * zipping.
 * [writeBundle] zips it all with the device report (DeviceReport) for the share sheet. Nothing leaves the phone otherwise.
 */
enum TuningData {
    /** Shots one collection takes, as on Android: every lens, a few scenes, the dark and grey frames. */
    static let shotCount = 10

    struct State: Equatable {
        /** Shots still to collect (0 = off). */
        var remaining: Int
        /** Shots with both copies saved. */
        var shots: Int
    }

    private static let defaults = UserDefaults.standard
    private static let remainingKey = "tuning.remaining"
    private static let nextKey = "tuning.next"
    /** The newest log line appended, as Date's own reference-date seconds (exact, so no line is appended twice). */
    private static let lastLogKey = "tuning.lastLogReference"
    private static let oldLastLogKey = "tuning.lastLogDate"
    /** Guards the counters only; never held while reading the log. */
    private static let lock = NSLock()
    /** Log appends, one at a time (logLock: between an append and a clear or zip). */
    private static let logQueue = DispatchQueue(label: "RawBoy-tuning-log", qos: .utility)
    private static let logLock = NSLock()
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCamera")

    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tuning")
    }

    static func state() -> State {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let shots = names.filter { $0.hasSuffix("-raw.f16") && names.contains($0.replacingOccurrences(of: "-raw.", with: "-vf.")) }.count
        return State(remaining: lock.withLock { defaults.integer(forKey: remainingKey) }, shots: shots)
    }

    /** Collects the next [shotCount] shots, keeping what was collected before. */
    static func start() {
        lock.withLock { defaults.set(shotCount, forKey: remainingKey) }
        log.notice("tuning data: collecting the next \(shotCount, privacy: .public) shots")
    }

    static func stop() { lock.withLock { defaults.set(0, forKey: remainingKey) } }

    /** Deletes everything collected and stops. */
    static func clear() {
        logLock.withLock {
            lock.withLock {
                try? FileManager.default.removeItem(at: dir)
                defaults.set(0, forKey: remainingKey)
                defaults.removeObject(forKey: lastLogKey)
                defaults.removeObject(forKey: oldLastLogKey)
            }
        }
    }

    /** At the shutter: the shot's number in the collection, or nil when not collecting. */
    static func claim() -> Int? {
        lock.withLock {
            let remaining = defaults.integer(forKey: remainingKey)
            guard remaining > 0 else { return nil }
            let n = max(defaults.integer(forKey: nextKey), 1)
            defaults.set(n + 1, forKey: nextKey)
            defaults.set(remaining - 1, forKey: remainingKey)
            return n
        }
    }

    /** A copy as `<name>.f16` + `<name>.txt`, as Android's DebugProbe.writeCopy writes them. */
    static func writeCopy(_ name: String, width: Int, height: Int, fullWidth: Int, fullHeight: Int, pixels: [UInt16], note: String) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try pixels.withUnsafeBytes { Data($0) }.write(to: dir.appendingPathComponent("\(name).f16"))
            try "\(width) \(height) \(fullWidth) \(fullHeight)\n\(note)\n".write(to: dir.appendingPathComponent("\(name).txt"),
                                                                                    atomically: true, encoding: .utf8)
        } catch {
            log.error("tuning data: \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    static func writeCopy(_ name: String, _ image: PreviewImage, note: String) {
        writeCopy(name, width: image.width, height: image.height, fullWidth: image.fullWidth, fullHeight: image.fullHeight,
                  pixels: image.pixels, note: note)
    }

    /** The middle [side] px of [img] at full resolution (`<n>-crop`). Call on the develop queue, image open. */
    static func writeCrop(_ n: Int, _ img: RawImage, side: Int = 256) {
        let w = min(side, img.width)
        let h = min(side, img.height)
        guard w > 0, h > 0 else { return }
        let x = (img.width - w) / 2
        let y = (img.height - h) / 2
        var pixels = [UInt16](repeating: 0, count: w * h * 3)
        pixels.withUnsafeMutableBufferPointer { _ = img.copyTile(x: x, y: y, w: w, h: h, out: $0.baseAddress!) }
        writeCopy("\(n)-crop", width: w, height: h, fullWidth: img.width, fullHeight: img.height, pixels: pixels,
                  note: "x \(x) y \(y) clip \(img.clipLevel) iso \(img.iso) make \(img.make)")
    }

    static func writeText(_ name: String, _ text: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    /** [appendLog] on a background queue; returns at once. Appends queued behind a running one are folded into one. */
    static func appendLogLater() {
        let queued = lock.withLock { () -> Bool in
            if logAppendQueued { return false }
            logAppendQueued = true
            return true
        }
        guard queued else { return }
        logQueue.async {
            lock.withLock { logAppendQueued = false }
            appendLog()
        }
    }

    private nonisolated(unsafe) static var logAppendQueued = false

    /**
     * Appends RawBoy's log lines written since the last append to `log.txt`. OSLogStore sees only this process, so
     * lines from before a restart are lost (as logcat's few minutes are on Android); after each shot and before zipping.
     * Slow (seconds): never on the main thread.
     */
    static func appendLog() {
        logLock.withLock {
            do {
                let store = try OSLogStore(scope: .currentProcessIdentifier)
                let last = defaults.object(forKey: lastLogKey) as? Double
                    ?? (defaults.object(forKey: oldLastLogKey) as? Double).map { Date(timeIntervalSince1970: $0).timeIntervalSinceReferenceDate }
                let from = last.map { Date(timeIntervalSinceReferenceDate: $0) }
                let position = from.map { store.position(date: $0) } ?? store.position(timeIntervalSinceLatestBoot: 0)
                let entries = try store.getEntries(at: position, matching: NSPredicate(format: "subsystem == %@", "app.rawboy"))
                var lines: [String] = []
                var newest = from
                let format = ISO8601DateFormatter()
                format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                for case let e as OSLogEntryLog in entries {
                    if let from, e.date <= from { continue }
                    lines.append("\(format.string(from: e.date)) \(e.category) \(e.composedMessage)")
                    newest = e.date
                }
                guard !lines.isEmpty, let newest else { return }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent("log.txt")
                let text = Data((lines.joined(separator: "\n") + "\n").utf8)
                if let h = try? FileHandle(forWritingTo: url) {
                    defer { try? h.close() }
                    try h.seekToEnd()
                    try h.write(contentsOf: text)
                } else {
                    try text.write(to: url)
                }
                defaults.set(newest.timeIntervalSinceReferenceDate, forKey: lastLogKey)
                defaults.removeObject(forKey: oldLastLogKey)
            } catch {
                log.error("tuning data: log: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /**
     * Zips the collected files, the log, a README and [report] (DeviceReport) into a temporary
     * `rawboy-camera-tuning-<model>.zip` (the system zips a folder for sharing: NSFileCoordinator's forUploading).
     */
    static func writeBundle(report: String, model: String) throws -> URL {
        appendLog()
        let fm = FileManager.default
        let name = "rawboy-camera-tuning-\(model.replacingOccurrences(of: ",", with: "-"))"
        let staging = fm.temporaryDirectory.appendingPathComponent(name)
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        try Data(readme.utf8).write(to: staging.appendingPathComponent("README.txt"))
        try Data(report.utf8).write(to: staging.appendingPathComponent("device-report.txt"))
        for file in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
            try fm.copyItem(at: dir.appendingPathComponent(file), to: staging.appendingPathComponent(file))
        }
        let out = fm.temporaryDirectory.appendingPathComponent(name + ".zip")
        try? fm.removeItem(at: out)
        var coordinated: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &coordinated) { zip in
            do { try fm.copyItem(at: zip, to: out) } catch { copyError = error }
        }
        if let e = coordinated ?? copyError { throw e }
        return out
    }

    private static let readme = """
        RawBoy Camera tuning data (iPhone)

        Made by Settings › Collect tuning data, for tuning RawBoy Camera to this iPhone. It holds:
        - device-report.txt: the phone's model, cameras, their formats (ISO and shutter ranges), GPU and what the camera
          has learned on it (no serial numbers, accounts or locations);
        - <n>-vf.f16 / <n>-raw.f16: for each collected shot, a 512 px copy of what the viewfinder showed and of the
          photo's raw (half-float linear RGB, no metadata), with a .txt of numbers beside each;
        - <n>-crop.f16: a 256 px crop from the middle of the raw at full resolution (for measuring noise);
        - <n>-shot.txt: the shot's ISO, shutter speed, measured noise, denoise and timings;
        - log.txt: RawBoy Camera's own log lines from those shots (exposure, colour, frame rate and timing).
        No full-size photos, locations, sound or other apps' data. Read the copies with tools/camera_fit/fit.py.

        """
}
