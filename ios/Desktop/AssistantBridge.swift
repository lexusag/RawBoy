import Combine
import Foundation

/**
 * Connects `DesktopModel` to `AssistantServer`, `AssistantHandler`, `AssistantJobs` and `DescribeEngine`,
 * starting or stopping the Unix socket as the *Let Claude edit* preference changes, and managing the
 * local description model's download/removal lifecycle. Compiled into `RawBoyDesktop` only.
 */
@MainActor
final class AssistantBridge: ObservableObject, AssistantHost {
    private unowned let desktop: DesktopModel
    private var server: AssistantServer?
    private var handler: AssistantHandler?
    private var defaultsObserver: AnyCancellable?

    let jobs = AssistantJobs()
    let describeCache = FrameDescriptionCache()
    private let describeEngine = DescribeEngine()
    private var downloadWork: VideoWork?
    private var downloadTask: Task<Void, Never>?

    @Published private(set) var listening = false
    @Published private(set) var stoppedByUser = false
    @Published private(set) var lastError: String?
    @Published private(set) var describeModelInstalled = false
    @Published private(set) var describeModelDownloading = false
    @Published private(set) var describeModelDownloadProgress = 0.0
    @Published private(set) var describeModelError: String?

    private let activity: AssistantActivity

    init(desktop: DesktopModel) {
        self.desktop = desktop
        self.activity = AssistantActivity(video: desktop.video, jobs: jobs)
        self.describeModelInstalled = describeEngine.isModelInstalled
        self.handler = AssistantHandler(host: self)

        desktop.video.onProjectReplaced = { [weak self] in
            self?.jobs.cancelAll(reason: "A different project was opened.")
            self?.describeCache.clear()
        }
        desktop.video.beforeExport = { [weak self] in await self?.describeEngine.hold() }
        desktop.video.afterExports = { [weak self] in self?.describeEngine.resume() }
        activity.onStoppedChange = { [weak self] in self?.stoppedByUser = $0 }

        self.defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncFromPreferences()
            }
        syncFromPreferences()
    }

    var instanceID: String { String(getpid()) }
    var modeName: String { desktop.mode.rawValue }
    var videoModel: VideoEditorModel { desktop.video }
    var describer: (any FrameDescribing)? { describeEngine }
    var describeModelUnavailableReason: String? { describeEngine.unavailableReason }
    var describeFreely: Bool { UserDefaults.standard.bool(forKey: AssistantPreferences.describeFreelyKey) }
    var isAssistantEnabled: Bool {
        AssistantPreferences.available && UserDefaults.standard.bool(forKey: AssistantPreferences.enabledKey)
    }
    var isStopped: Bool { activity.isStopped }

    func beginCall(label: String) -> UUID { activity.begin(label: label) }
    func endCall(_ token: UUID) { activity.end(token) }
    func allowAgain() { activity.allowAgain() }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
    }

    func syncFromPreferences() {
        let enabled = UserDefaults.standard.bool(forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
        let installed = describeEngine.isModelInstalled
        if installed != describeModelInstalled { describeModelInstalled = installed }
    }

    func stop() {
        jobs.cancelAll(reason: "RawBoy Desktop stopped the assistant.")
        describeCache.clear()
        downloadWork?.cancel()
        downloadTask?.cancel()
        downloadWork = nil
        downloadTask = nil
        describeModelDownloading = false
        describeEngine.unload()
        server?.stop()
        server = nil
        listening = false
        activity.reset()
    }

    // MARK: - Local description model download & removal

    func downloadDescribeModel() {
        guard !describeModelDownloading else { return }
        if let reason = describeEngine.unavailableReason {
            describeModelError = reason
            return
        }
        describeModelError = nil
        describeModelDownloading = true
        describeModelDownloadProgress = 0

        let work = VideoWork()
        downloadWork = work
        let model = describeEngine.model
        let folder = describeEngine.folder

        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.downloadWork === work else { return }
                self.describeModelDownloadProgress = work.progress
            }
        }

        downloadTask = Task { [weak self] in
            defer {
                ticker.cancel()
                if let self, self.downloadWork === work {
                    self.downloadWork = nil
                    self.downloadTask = nil
                    self.describeModelDownloading = false
                    self.describeModelInstalled = self.describeEngine.isModelInstalled
                }
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await ModelDownload.run(model, to: folder, work: work)
                }.value
                self?.describeModelDownloadProgress = 1
                self?.describeModelError = nil
            } catch is CancellationError {
                self?.describeModelError = nil
            } catch {
                if !work.isCancelled {
                    self?.describeModelError = "Download failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func cancelDescribeModelDownload() {
        downloadWork?.cancel()
        downloadTask?.cancel()
    }

    func removeDescribeModel() {
        guard !describeModelDownloading else { return }
        describeModelError = nil
        jobs.cancelAll(kind: "describe", reason: "The description model was removed.")
        describeCache.clear()
        let engine = describeEngine
        let model = engine.model
        let folder = engine.folder
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    engine.unloadSynchronously()
                    try model.remove(from: folder)
                }.value
                self?.describeModelInstalled = engine.isModelInstalled
                self?.describeModelError = nil
            } catch {
                self?.describeModelError = "Could not remove model: \(error.localizedDescription)"
            }
        }
    }

    private func apply(enabled: Bool) {
        if enabled && AssistantPreferences.available {
            guard server == nil else { return }
            guard let handler else { return }
            let srv = AssistantServer { request in
                await handler.handle(request)
            }
            do {
                try srv.start()
                server = srv
                listening = true
                lastError = nil
            } catch {
                listening = false
                lastError = error.localizedDescription
            }
        } else {
            // This runs at every change of any preference: only the switch going off has something to stop.
            if lastError != nil { lastError = nil }
            guard server != nil else { return }
            jobs.cancelAll(reason: "Assistant was switched off.")
            describeCache.clear()
            describeEngine.unload()
            server?.stop()
            server = nil
            listening = false
            activity.reset()
        }
    }
}
