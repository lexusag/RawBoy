import Foundation

/**
 * What the Video window says about Claude, and whether its calls are let in: the calls and jobs that run, the line that
 * stays for a moment after them, and Stop. Everything here lives on the main actor.
 */
@MainActor
final class AssistantActivity {
    /**
     * How long the line stays after a call. An edit takes a few milliseconds and the client then thinks about its next one:
     * without this nobody could read the line, let alone press Stop.
     */
    nonisolated static let lingerSeconds = 10.0

    private(set) var isStopped = false { didSet { if isStopped != oldValue { onStoppedChange?(isStopped) } } }
    private(set) var status: VideoAssistantStatus?
    var onStoppedChange: ((Bool) -> Void)?
    var onStatusChange: ((VideoAssistantStatus?) -> Void)?
    var onStop: (() -> Void)?

    private weak var video: VideoEditorModel?
    private let jobs: AssistantJobs
    private let linger: TimeInterval
    private let isDraggingCheck: @MainActor () -> Bool
    private var calls: [(id: UUID, label: String, work: VideoWork?)] = []
    private var last: (label: String, until: Date)?
    private var later: Task<Void, Never>?

    init(
        video: VideoEditorModel,
        jobs: AssistantJobs,
        linger: TimeInterval = lingerSeconds,
        isDragging: (@MainActor () -> Bool)? = nil
    ) {
        self.video = video
        self.jobs = jobs
        self.linger = linger
        self.isDraggingCheck = isDragging ?? { [weak video] in video?.isDragging == true }
        video.onStopAssistant = { [weak self] in self?.stop() }
        video.onAllowAssistant = { [weak self] in self?.allowAgain() }
        jobs.onChange = { [weak self] in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func begin(label: String, work: VideoWork? = nil) -> UUID {
        let id = UUID()
        calls.append((id, AssistantSanitize.cleanSingleLine(label), work))
        refresh()
        return id
    }

    func end(_ id: UUID) {
        guard let i = calls.firstIndex(where: { $0.id == id }) else { return }
        last = (calls.remove(at: i).label, Date().addingTimeInterval(linger))
        refresh()
    }

    /** The Stop button: cancels the client's jobs and active calls, and refuses new calls until allowed again. */
    func stop() {
        isStopped = true
        last = nil
        for call in calls { call.work?.cancel() }
        jobs.cancelAll(reason: "Stopped by the user in RawBoy Desktop.")
        onStop?()
        refresh()
    }

    func allowAgain() {
        isStopped = false
        refresh()
    }

    /** The switch went off, or on again: nothing is left of what was. */
    func reset() {
        isStopped = false
        for call in calls { call.work?.cancel() }
        calls.removeAll()
        last = nil
        later?.cancel()
        show(nil)
    }

    func refresh() {
        // The line takes room at the top of the window, which must not move under the mouse during a drag.
        if isDraggingCheck() { return refresh(after: 0.2) }
        if isStopped { return show(.stopped) }
        if let call = calls.last { return show(.working(call.label)) }
        let running = jobs.list().filter { $0.state == .running }
        if let job = running.last {
            let more = running.count > 1 ? " (+\(running.count - 1) more)" : ""
            return show(.working("Claude: \(AssistantSanitize.cleanSingleLine(job.detail ?? job.label))\(more)"))
        }
        if let last, last.until > Date() {
            show(.working(last.label))
            return refresh(after: last.until.timeIntervalSinceNow + 0.01)
        }
        last = nil
        show(nil)
    }

    private func refresh(after seconds: TimeInterval) {
        later?.cancel()
        later = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1e9))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    private func show(_ next: VideoAssistantStatus?) {
        if status != next {
            status = next
            onStatusChange?(next)
        }
        if let video, video.assistantStatus != next { video.assistantStatus = next }
    }
}
