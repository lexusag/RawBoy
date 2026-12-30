import Foundation
import os
import RawBoyEngine

/**
 * Stores the frames of finished RAW series as lossy JPEG XL, one at a time and only while the phone has nothing else to do.
 * What is left to do is in the packages (`Series.compress`, and each file says whether it is done), so a locked phone or a
 * killed app only pauses it: it goes on the next time RawBoy is open.
 *
 * No UIKit, so the engine tests compile it.
 */
@MainActor
final class SeriesCompressor: ObservableObject {
    private static let log = Logger(subsystem: "app.rawboy", category: "RawBoyCompress")

    /** A frame is being compressed. */
    @Published private(set) var running = false
    /** The Compress RAW setting. Off: nothing is replaced any more, and what waits goes on when it is on again. */
    var enabled: Bool {
        get { on.withLock { $0 } }
        set {
            guard newValue != enabled else { return }
            on.withLock { $0 = newValue }
            // The task may still be letting go of the frame it had.
            again = newValue && task != nil
            if newValue { wake() }
        }
    }
    /** Read on the compressing thread too, right before an original goes. */
    private let on = OSAllocatedUnfairLock(initialState: true)
    private var again = false
    /** Whether the camera and the phone leave room for this right now. */
    var allowed: () -> Bool = { true }
    /** Whether there is memory for a frame of this format. */
    var memory: (IntervalFormat) -> Bool = { _ in true }
    /** The disk can't take a compressed frame: the raws stay as they are until the next `wake`. */
    var onNoSpace: () -> Void = {}
    /** A series is done: what its compressed frames weigh of what they did. */
    var onRatio: (Double, IntervalFormat) -> Void = { _, _ in }
    /** A series was gone through, and its size in the package is up to date. */
    var onSeries: () -> Void = {}
    /** How often it looks again while not allowed. */
    var pause: Duration = .seconds(1)
    /** Looks that find too little memory before the series is left for the next `wake`, and the next one has its turn. */
    var memoryLooks = 60
    var compress: @Sendable (URL, URL, @Sendable () -> Bool) throws -> FrameCompress.Outcome = {
        try FrameCompress.compress($0, temporary: $1, proceed: $2)
    }
    var free: @Sendable () -> Int64 = { UnsavedStore.freeBytes() }
    /** Room a frame's copy needs, and plenty to spare. */
    static let room: Int64 = 200_000_000
    /** Off the charger it needs this much battery. */
    static let minBattery: Float = 0.3
    /** Failures after which a frame stays as shot, and failures in a row after which the series waits for the next `wake`. */
    private static let most = 3

    private(set) var task: Task<Void, Never>?
    /** The frame being worked on, and its failures before. */
    private var current: (id: String, name: String, tries: Int)?

    /** The series that still have frames to compress. Those on a drive stay as shot. */
    static func waiting() -> [TimelapseManifest] {
        TimelapseStore.list().filter { $0.series?.compress == true && $0.series?.drive == nil }
    }

    /** On the charger, or with battery to spare and no Low Power Mode. [battery] below 0: not known (the simulator). */
    static func powered(battery: Float, charging: Bool, lowPower: Bool) -> Bool {
        charging || (!lowPower && (battery < 0 || battery >= minBattery))
    }

    /** Goes through what is waiting; nothing when it is at it already. */
    func wake() {
        if let current { mark(current.name, Self.most, in: current.id) }
        guard task == nil, enabled, !Self.waiting().isEmpty else { return }
        task = Task { [weak self] in
            await self?.run()
            self?.ended()
        }
    }

    private func ended() {
        task = nil
        guard again else { return }
        again = false
        wake()
    }

    /** The app leaves the screen: iOS may end it there, which says nothing against the frame being worked on. */
    func left() {
        if let current { mark(current.name, current.tries, in: current.id) }
    }

    private func run() async {
        defer { running = false }
        // Each once: one that couldn't be finished waits for the next `wake`.
        var seen: Set<String> = []
        while let next = Self.waiting().first(where: { !seen.contains($0.id) }) {
            seen.insert(next.id)
            guard await series(next.id) else { return }
        }
    }

    // MARK: - Failures

    /**
     * Failures of a series' frames by file name, in its package. A frame counts as given up while it is worked on: one that
     * takes the app down with it isn't tried at every launch.
     */
    private static func triesURL(_ id: String) -> URL { TimelapseStore.folder(id).appendingPathComponent("compress.json") }

    private static func tries(_ id: String) -> [String: Int] {
        (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: triesURL(id)))) ?? [:]
    }

    private func mark(_ name: String, _ count: Int, in id: String) {
        var all = Self.tries(id)
        all[name] = count == 0 ? nil : count
        // Nothing to write into when the series was deleted meanwhile.
        try? JSONEncoder().encode(all).write(to: Self.triesURL(id), options: .atomic)
    }

    // MARK: - A series

    private enum Turn { case go, off, noMemory }

    private func turn(_ format: IntervalFormat) async -> Turn {
        var looks = 0
        while enabled, !Task.isCancelled {
            if allowed() {
                if memory(format) { return .go }
                looks += 1
                if looks >= memoryLooks { return .noMemory }
            }
            running = false
            try? await Task.sleep(for: pause)
        }
        return .off
    }

    /** False: stopped short, and there is no use going on to the next one. */
    private func series(_ id: String) async -> Bool {
        // Outside the package: a series deleted meanwhile must not find anything of its own left.
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("rb-series-frame.part")
        guard let format = TimelapseStore.load(id)?.series?.format else { return true }
        let tries = Self.tries(id)
        var before = 0, after = 0, inRow = 0
        /** Frames that failed and are to be tried once more, another time. */
        var unfinished = false
        for frame in TimelapseStore.frames(in: TimelapseStore.framesURL(id)) {
            let name = frame.lastPathComponent
            let failed = tries[name] ?? 0
            guard failed < Self.most else { continue }
            switch await turn(format) {
            case .go: break
            case .off: return false
            case .noMemory:
                Self.log.notice("\(id, privacy: .public): too little memory, left for later")
                return true
            }
            // Deleted, or only its video is left.
            guard TimelapseStore.load(id)?.series?.compress == true else { return true }
            current = (id, name, failed)
            defer { current = nil }
            mark(name, Self.most, in: id)
            // Off the main thread: the system can take a while to say what is free.
            let free = free
            guard await Task.detached(priority: .utility, operation: { free() }).value >= Self.room else {
                mark(name, failed, in: id)
                onNoSpace()
                return false
            }
            running = true
            let size = (try? frame.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            do {
                let compress = compress, on = on
                let outcome = try await Task.detached(priority: .utility) {
                    try compress(frame, temporary) { on.withLock { $0 } }
                }.value
                inRow = 0
                switch outcome {
                case .compressed(let saved):
                    before += size
                    after += size - saved
                    mark(name, 0, in: id)
                case .done:
                    mark(name, 0, in: id)
                case .kept:
                    // Its mark stays: another try would come out the same.
                    Self.log.notice("\(name, privacy: .public) of \(id, privacy: .public) stays as shot")
                }
            } catch is CancellationError {
                // Switched off: the original is there.
                mark(name, failed, in: id)
                return false
            } catch {
                if Self.isNoSpace(error) {
                    mark(name, failed, in: id)
                    onNoSpace()
                    return false
                }
                // This frame stays as it is, for now or, after enough tries, for good.
                Self.log.error("\(name, privacy: .public) of \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                mark(name, failed + 1, in: id)
                if failed + 1 < Self.most { unfinished = true }
                inRow += 1
                if inRow >= Self.most { return true }
            }
        }
        if !unfinished { try? FileManager.default.removeItem(at: Self.triesURL(id)) }
        // A walk over thousands of files. The manifest is read after it: the editor may write it meanwhile.
        let bytes = await Task.detached(priority: .utility) { TimelapseStore.bytes(of: id) }.value
        guard var m = TimelapseStore.load(id), m.series != nil else { return true }
        if !unfinished { m.series?.compress = false }
        m.bytes = bytes
        try? TimelapseStore.save(m)
        if before > 0 { onRatio(Double(after) / Double(before), format) }
        onSeries()
        return true
    }

    nonisolated static func isNoSpace(_ error: Error) -> Bool {
        let e = error as NSError
        return (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError)
            || (e.domain == NSPOSIXErrorDomain && (e.code == Int(ENOSPC) || e.code == Int(EDQUOT)))
            || (e.userInfo[NSUnderlyingErrorKey] as? Error).map(isNoSpace) == true
    }
}
