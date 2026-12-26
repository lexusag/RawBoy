import Foundation
import Network
import Photos
import os

/** Whether the phone has a connection, for telling "no internet" from other failures and for trying again once there is one. */
final class Connection: @unchecked Sendable {
    static let shared = Connection()

    private let monitor = NWPathMonitor()
    private let up = OSAllocatedUnfairLock(initialState: true)
    static let changed = Notification.Name("RawBoyConnectionChanged")

    private init() {
        monitor.pathUpdateHandler = { [up] path in
            up.withLock { $0 = path.status == .satisfied }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Connection.changed, object: nil) }
        }
        monitor.start(queue: DispatchQueue(label: "RawBoy-connection", qos: .utility))
    }

    /** Starts listening; what it says counts from a moment later. */
    func start() {}

    var isUp: Bool { up.withLock { $0 } }
}

/** Writes a Photos resource into a file as it comes, and stops when its task is cancelled. */
enum ResourceWriter {
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var id = PHInvalidAssetResourceDataRequestID
        var cancelled = false
        var failure: Error?
    }

    static func write(_ resource: PHAssetResource, to target: URL, network: Bool, progress: ((Double) -> Void)?) async throws {
        try? FileManager.default.removeItem(at: target)
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: target)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = network
        options.progressHandler = progress
        let state = State()
        let manager = PHAssetResourceManager.default()
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    // Both handlers come one after another on a queue of Photos.
                    let id = manager.requestData(for: resource, options: options) { data in
                        guard state.failure == nil else { return }
                        do { try out.write(contentsOf: data) } catch { state.failure = error }
                    } completionHandler: { error in
                        try? out.close()
                        if let error = state.failure ?? error { c.resume(throwing: error) } else { c.resume() }
                    }
                    let late = state.lock.withLock {
                        state.id = id
                        return state.cancelled
                    }
                    if late { manager.cancelDataRequest(id) }
                }
            } onCancel: {
                let id = state.lock.withLock {
                    state.cancelled = true
                    return state.id
                }
                if id != PHInvalidAssetResourceDataRequestID { manager.cancelDataRequest(id) }
            }
            try Task.checkCancellation()
        } catch {
            // What was written before the failure is not the photo.
            try? FileManager.default.removeItem(at: target)
            try Task.checkCancellation()
            throw error
        }
    }
}

#if DEBUG
/** Originals that act as if they were in iCloud, for looking at those states: RAWBOY_PRETEND_CLOUD=<seconds>,
"offline" (back after 6 s), or "slow" (here, but 5 s to read). */
enum PretendCloud {
    private static let mode = ProcessInfo.processInfo.environment["RAWBOY_PRETEND_CLOUD"]
    /** Then the working copies of photos opened before are not used either. */
    static let on = mode != nil
    private static let start = Date()

    static func wait(network: Bool, progress: ((Double) -> Void)?) async throws {
        guard let mode else { return }
        if mode == "slow" { return try await Task.sleep(nanoseconds: 5_000_000_000) }
        guard network else { throw OriginalError.inCloud }
        progress?(0)
        if mode == "offline" {
            guard Date().timeIntervalSince(start) > 6 else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NotificationCenter.default.post(name: Connection.changed, object: nil) }
                throw OriginalError.offline
            }
            return
        }
        for i in 1...20 {
            try await Task.sleep(nanoseconds: UInt64((Double(mode) ?? 2) / 20 * 1e9))
            progress?(Double(i) / 20)
        }
    }
}
#endif
