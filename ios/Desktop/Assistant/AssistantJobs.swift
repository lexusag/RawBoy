import Foundation

enum AssistantJobState: String, Codable, Equatable, Sendable {
    case running
    case done
    case failed
    case cancelled

    var isTerminal: Bool { self != .running }
}

struct AssistantJobSnapshot: Equatable, Sendable {
    let id: String
    let kind: String
    let label: String
    var state: AssistantJobState
    var progress: Double
    var detail: String?
    var result: AssistantJSON?
    var error: AssistantError?

    func toJSON(includeResult: Bool = true) -> AssistantJSON {
        var obj: [String: AssistantJSON] = [
            "job": .string(id),
            "kind": .string(kind),
            "label": .string(label),
            "state": .string(state.rawValue),
        ]
        if state == .running || progress > 0 {
            obj["progress"] = .seconds(min(1, max(0, progress)))
        }
        if let detail, !detail.isEmpty {
            obj["detail"] = .string(detail)
        }
        if includeResult, let result {
            obj["result"] = result
        }
        if let error {
            var errObj: [String: AssistantJSON] = [
                "code": .string(error.code.rawValue),
                "message": .string(error.message),
            ]
            if let allowed = error.allowed {
                errObj["allowed"] = .array(allowed.map { .string($0) })
            }
            obj["error"] = .object(errObj)
        }
        return .object(obj)
    }
}

/**
 * Thread-safe registry and coordinator for long-running assistant jobs (`video_describe`, `video_analyse`, …).
 *
 * Ownership: ALL mutable state (`entries`, `order`, `waiters`) is owned by `lock` (`NSLock`).
 * Every terminal transition (`done`, `failed`, `cancelled`) checks `state == .running` inside `lock`,
 * so racing finish, cancel, shutdown or project-switch calls have strictly one winner.
 * Every `wait(id:seconds:)` continuation is stored and removed under `lock` so it is resumed
 * exactly once without blocking `@MainActor`.
 */
final class AssistantJobs: @unchecked Sendable {
    static let maxFinishedHistory = 50
    /** More at once would only wait for each other, with their frames in memory. */
    static let maxRunning = 4

    private struct Entry {
        var snapshot: AssistantJobSnapshot
        let work: VideoWork
        var task: Task<Void, Never>?
        let onCancel: (@Sendable () -> Void)?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var waiters: [String: [UUID: CheckedContinuation<AssistantJobSnapshot, Never>]] = [:]
    private var protectedFromCancelAll = Set<String>()
    private var _onChange: (@Sendable () -> Void)?

    /**
     * Temporarily shields [id] from `cancelAll` while that job itself replaces the project (which synchronously
     * triggers `onProjectReplaced` -> `cancelAll` to cancel other stale jobs on the old project).
     */
    func setProtectedFromCancelAll(_ id: String, _ protected: Bool) {
        lock.withLock {
            if protected { protectedFromCancelAll.insert(id) } else { protectedFromCancelAll.remove(id) }
        }
    }

    /** Notified off-lock whenever a job starts, finishes, fails, cancels or updates its detail text. */
    var onChange: (@Sendable () -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }

    private func notifyChange() {
        let cb = lock.withLock { _onChange }
        cb?()
    }

    /**
     * Registers and starts a new running job. [body] runs off `@MainActor` and calls `finish`/`fail`
     * (or returns a result / throws an error handled here).
     */
    func start(
        kind: String,
        label: String,
        work: VideoWork = VideoWork(),
        onCancel: (@Sendable () -> Void)? = nil,
        body: @escaping @Sendable (_ jobID: String, _ work: VideoWork) async throws -> AssistantJSON
    ) -> AssistantJobSnapshot {
        let id = UUID().uuidString
        let initial = AssistantJobSnapshot(
            id: id,
            kind: kind,
            label: label,
            state: .running,
            progress: 0
        )
        lock.withLock {
            entries[id] = Entry(snapshot: initial, work: work, task: nil, onCancel: onCancel)
            order.append(id)
        }

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try await body(id, work)
                if work.isCancelled || Task.isCancelled {
                    _ = self.cancel(id: id, reason: "Job was cancelled.")
                } else {
                    _ = self.finish(id: id, result: result)
                }
            } catch is CancellationError {
                _ = self.cancel(id: id, reason: "Job was cancelled.")
            } catch let err as AssistantError {
                if work.isCancelled || Task.isCancelled {
                    _ = self.cancel(id: id, reason: "Job was cancelled.")
                } else {
                    _ = self.fail(id: id, error: err)
                }
            } catch {
                if work.isCancelled || Task.isCancelled {
                    _ = self.cancel(id: id, reason: "Job was cancelled.")
                } else {
                    _ = self.fail(id: id, error: AssistantError(code: .failed, message: error.localizedDescription))
                }
            }
        }

        var shouldCancelTask = false
        lock.withLock {
            if var entry = entries[id], entry.snapshot.state == .running {
                entry.task = task
                entries[id] = entry
            } else {
                shouldCancelTask = true
            }
        }
        if shouldCancelTask {
            task.cancel()
        }
        notifyChange()
        return initial
    }

    func updateProgress(id: String, progress: Double, detail: String? = nil) {
        var detailChanged = false
        lock.withLock {
            guard var entry = entries[id], entry.snapshot.state == .running else { return }
            entry.snapshot.progress = min(1, max(0, progress))
            if let detail, entry.snapshot.detail != detail {
                entry.snapshot.detail = detail
                detailChanged = true
            }
            entries[id] = entry
        }
        if detailChanged { notifyChange() }
    }

    /** Stores the latest partial result while [id] is still running, so cancelling preserves completed items. */
    func updatePartialResult(id: String, result: AssistantJSON) {
        lock.withLock {
            guard var entry = entries[id], entry.snapshot.state == .running else { return }
            entry.snapshot.result = result
            entries[id] = entry
        }
    }

    /** Transitions a running job to `.done`. Returns `true` iff this call won the terminal transition. */
    @discardableResult
    func finish(id: String, result: AssistantJSON) -> Bool {
        var toWake: [CheckedContinuation<AssistantJobSnapshot, Never>] = []
        var finalSnapshot: AssistantJobSnapshot?
        lock.withLock {
            guard var entry = entries[id], entry.snapshot.state == .running else { return }
            entry.snapshot.state = .done
            entry.snapshot.progress = 1
            entry.snapshot.result = result
            entry.snapshot.error = nil
            entry.task = nil
            entries[id] = entry
            finalSnapshot = entry.snapshot
            if let waiting = waiters.removeValue(forKey: id) {
                toWake = Array(waiting.values)
            }
            pruneFinishedLocked()
        }
        if let finalSnapshot {
            for c in toWake { c.resume(returning: finalSnapshot) }
            notifyChange()
            return true
        }
        return false
    }

    /** Transitions a running job to `.failed`. Returns `true` iff this call won the terminal transition. */
    @discardableResult
    func fail(id: String, error: AssistantError) -> Bool {
        var toWake: [CheckedContinuation<AssistantJobSnapshot, Never>] = []
        var finalSnapshot: AssistantJobSnapshot?
        lock.withLock {
            guard var entry = entries[id], entry.snapshot.state == .running else { return }
            entry.snapshot.state = .failed
            entry.snapshot.error = error
            entry.task = nil
            entries[id] = entry
            finalSnapshot = entry.snapshot
            if let waiting = waiters.removeValue(forKey: id) {
                toWake = Array(waiting.values)
            }
            pruneFinishedLocked()
        }
        if let finalSnapshot {
            for c in toWake { c.resume(returning: finalSnapshot) }
            notifyChange()
            return true
        }
        return false
    }

    /**
     * Cancels job [id] if still running; returns the job's snapshot, or `nil` if [id] does not exist.
     * Calling cancel on an already-finished job returns its existing terminal snapshot without changing it.
     */
    @discardableResult
    func cancel(id: String, reason: String? = nil) -> AssistantJobSnapshot? {
        var toCancel: (VideoWork, Task<Void, Never>?, (@Sendable () -> Void)?)?
        var toWake: [CheckedContinuation<AssistantJobSnapshot, Never>] = []
        let snapshot: AssistantJobSnapshot? = lock.withLock {
            guard var entry = entries[id] else { return nil }
            if entry.snapshot.state == .running {
                entry.snapshot.state = .cancelled
                if let reason, !reason.isEmpty {
                    entry.snapshot.detail = reason
                }
                let task = entry.task
                entry.task = nil
                entries[id] = entry
                toCancel = (entry.work, task, entry.onCancel)
                if let waiting = waiters.removeValue(forKey: id) {
                    toWake = Array(waiting.values)
                }
                pruneFinishedLocked()
            }
            return entry.snapshot
        }
        if let (work, task, onCancel) = toCancel {
            work.cancel()
            task?.cancel()
            onCancel?()
            notifyChange()
        }
        if let snapshot {
            for c in toWake { c.resume(returning: snapshot) }
        }
        return snapshot
    }

    /** Cancels every running job, or only those of one [kind] (or all except [exceptKind]). */
    func cancelAll(kind: String? = nil, exceptKind: String? = nil, reason: String) {
        var toCancel: [(VideoWork, Task<Void, Never>?, (@Sendable () -> Void)?)] = []
        var toWake: [(AssistantJobSnapshot, [CheckedContinuation<AssistantJobSnapshot, Never>])] = []
        lock.withLock {
            for id in order {
                guard var entry = entries[id], entry.snapshot.state == .running,
                      !protectedFromCancelAll.contains(id),
                      kind == nil || entry.snapshot.kind == kind,
                      exceptKind == nil || entry.snapshot.kind != exceptKind else { continue }
                entry.snapshot.state = .cancelled
                entry.snapshot.detail = reason
                let task = entry.task
                entry.task = nil
                entries[id] = entry
                toCancel.append((entry.work, task, entry.onCancel))
                if let waiting = waiters.removeValue(forKey: id) {
                    toWake.append((entry.snapshot, Array(waiting.values)))
                }
            }
            pruneFinishedLocked()
        }
        for (work, task, onCancel) in toCancel {
            work.cancel()
            task?.cancel()
            onCancel?()
        }
        for (snap, list) in toWake {
            for c in list { c.resume(returning: snap) }
        }
        if !toCancel.isEmpty { notifyChange() }
    }

    func snapshot(id: String) -> AssistantJobSnapshot? {
        lock.withLock { entries[id]?.snapshot }
    }

    func list() -> [AssistantJobSnapshot] {
        lock.withLock { order.compactMap { entries[$0]?.snapshot } }
    }

    var activeCount: Int {
        lock.withLock { entries.values.filter { $0.snapshot.state == .running }.count }
    }

    /**
     * Suspends without blocking `@MainActor` until job [id] finishes or [seconds] elapse.
     * Returns `nil` only if [id] does not exist.
     */
    func wait(id: String, seconds: Double) async -> AssistantJobSnapshot? {
        if let current = snapshot(id: id) {
            if current.state.isTerminal || seconds <= 0 { return current }
        } else {
            return nil
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AssistantJobSnapshot, Never>) in
                let immediate: AssistantJobSnapshot? = lock.withLock {
                    guard let entry = entries[id] else {
                        return AssistantJobSnapshot(id: id, kind: "", label: "", state: .cancelled, progress: 0)
                    }
                    if entry.snapshot.state.isTerminal { return entry.snapshot }
                    waiters[id, default: [:]][waiterID] = continuation
                    return nil
                }
                if let immediate {
                    continuation.resume(returning: immediate)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) { [weak self] in
                    self?.resumeWaiter(jobID: id, waiterID: waiterID)
                }
                // Cancelled before the continuation was there to be resumed.
                if Task.isCancelled { resumeWaiter(jobID: id, waiterID: waiterID) }
            }
        } onCancel: { [weak self] in
            self?.resumeWaiter(jobID: id, waiterID: waiterID)
        }
    }

    private func resumeWaiter(jobID: String, waiterID: UUID) {
        var continuation: CheckedContinuation<AssistantJobSnapshot, Never>?
        var snap: AssistantJobSnapshot?
        lock.withLock {
            if var map = waiters[jobID], let found = map.removeValue(forKey: waiterID) {
                if map.isEmpty { waiters.removeValue(forKey: jobID) } else { waiters[jobID] = map }
                continuation = found
                snap = entries[jobID]?.snapshot
            }
        }
        if let continuation {
            continuation.resume(returning: snap ?? AssistantJobSnapshot(id: jobID, kind: "", label: "", state: .cancelled, progress: 0))
        }
    }

    private func pruneFinishedLocked() {
        let finished = order.filter { entries[$0]?.snapshot.state.isTerminal == true }
        let excess = finished.count - Self.maxFinishedHistory
        guard excess > 0 else { return }
        let drop = Set(finished.prefix(excess))
        order.removeAll { drop.contains($0) }
        for id in drop {
            entries.removeValue(forKey: id)
            waiters.removeValue(forKey: id)
        }
    }
}
