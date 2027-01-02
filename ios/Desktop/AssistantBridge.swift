import AppKit
import Combine
import Foundation
import RawBoyEngine

/** Reuses `DesktopModel.videoFiles(in:)` and `photoFiles(in:)` behind `AssistantMediaFinding`. */
private struct DesktopMediaFinder: AssistantMediaFinding {
    func filterVideos(_ files: [URL]) -> [URL] { DesktopModel.videoFiles(in: files) }
    func filterPhotos(_ files: [URL]) -> [URL] { DesktopModel.photoFiles(in: files) }
}

/**
 * Connects `DesktopModel` to `AssistantServer`, `AssistantHandler`, `AssistantJobs`, `AssistantFolderApprovals`
 * and `DescribeEngine`, starting or stopping the Unix socket as the *Let Claude edit* preference changes, and
 * managing the local description model's download/removal lifecycle. Compiled into `RawBoyDesktop` only.
 */
@MainActor
final class AssistantBridge: ObservableObject, AssistantHost, AssistantPhotoHosting {
    private unowned let desktop: DesktopModel
    private var server: AssistantServer?
    private var handler: AssistantHandler?
    private var defaultsObserver: AnyCancellable?
    private var approvalsObserver: AnyCancellable?
    private var photoObservers: Set<AnyCancellable> = []

    let jobs = AssistantJobs()
    let approvals = AssistantFolderApprovals()
    let photoChecks = PhotoClaudeCheckStore()
    let mediaFinder: any AssistantMediaFinding = DesktopMediaFinder()
    let describeCache = FrameDescriptionCache()
    private let describeEngine = DescribeEngine()
    private var downloadWork: VideoWork?
    private var downloadTask: Task<Void, Never>?
    private var photoCheckGeneration = 0
    private var autoCheckGeneration = 0
    /** The open photo's file as it was when it was opened: a file replaced since then isn't the picture on screen. */
    private var openedFile: (token: UUID, stamp: VideoFileStamp?)?

    @Published private(set) var listening = false
    @Published private(set) var stoppedByUser = false
    @Published private(set) var lastError: String?
    @Published private(set) var describeModelInstalled = false
    @Published private(set) var describeModelDownloading = false
    @Published private(set) var describeModelDownloadProgress = 0.0
    @Published private(set) var describeModelError: String?
    @Published private(set) var picturesMode: AssistantPicturesMode = AssistantPreferences.picturesMode()
    @Published private(set) var bannerStatus: VideoAssistantStatus?
    @Published private(set) var bannerFolderRequests: [VideoFolderRequest] = []

    private let activity: AssistantActivity

    init(desktop: DesktopModel) {
        self.desktop = desktop
        self.activity = AssistantActivity(
            video: desktop.video,
            jobs: jobs,
            isDragging: { [weak desktop] in
                guard let desktop else { return false }
                return desktop.video.isDragging || desktop.vm.isDragging || NSEvent.pressedMouseButtons != 0
            }
        )
        self.describeModelInstalled = describeEngine.isModelInstalled
        self.handler = AssistantHandler(host: self)

        desktop.video.onProjectReplaced = { [weak self] in
            // Exports hold their own immutable snapshot and keep running; imports, describe and transcribe stop.
            self?.jobs.cancelAll(exceptKind: "export", reason: "A different project was opened.")
            self?.describeCache.clear()
        }
        desktop.video.beforeExport = { [weak self] in await self?.describeEngine.hold() }
        desktop.video.afterExports = { [weak self] in self?.describeEngine.resume() }
        desktop.video.onAnswerFolderRequest = { [weak self] id, allow in
            self?.approvals.answer(id: id, allow: allow)
        }
        approvals.onPendingChange = { [weak self] _ in self?.showFolderRequests() }
        approvalsObserver = approvals.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        activity.onStoppedChange = { [weak self] in self?.stoppedByUser = $0 }
        activity.onStatusChange = { [weak self] next in
            if self?.bannerStatus != next { self?.bannerStatus = next }
        }
        activity.onStop = { [weak self] in self?.approvals.clearPending() }

        desktop.commands.onToggleClaudeCheck = { [weak self] in self?.toggleProClaudeCheck() }
        desktop.vm.onPhotoChanged = { [weak self] in
            self?.rememberOpenedFile()
            self?.refreshPhotoClaudeCheck()
        }
        rememberOpenedFile()
        desktop.vm.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncProClaudeCheckUI() }
        }.store(in: &photoObservers)
        desktop.vm.session.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncProClaudeCheckUI() }
        }.store(in: &photoObservers)
        desktop.commands.$claudeViewObscured.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncProClaudeCheckUI() }
        }.store(in: &photoObservers)

        desktop.auto.onToggleClaudeCheck = { [weak self] ids in
            self?.toggleAutoClaudeChecks(for: ids)
        }
        desktop.auto.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.syncAutoClaudeCheckUI() }
        }.store(in: &photoObservers)

        self.defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncFromPreferences()
            }
        syncFromPreferences()
        refreshPhotoClaudeCheck()
        refreshAutoClaudeChecks()
    }

    var instanceID: String { String(getpid()) }
    var modeName: String { desktop.mode.rawValue }
    var videoModel: VideoEditorModel { desktop.video }
    var photoHost: (any AssistantPhotoHosting)? { self }
    var photoEditor: EditorViewModel { desktop.vm }
    var autoBatch: AutoViewModel? { desktop.auto }
    var photoMacID: String { VideoClaudeMacID.current() }
    var isProBatchExporting: Bool { desktop.batchExport.running }
    var unsavedProPhoto: URL? { desktop.sidecars.unsavedPhoto }
    var describer: (any FrameDescribing)? { describeEngine }

    func flushPendingSidecars() {
        desktop.browse.writePendingNow()
        desktop.sidecars.flush()
        desktop.autoSidecars.flush()
    }

    func flushProSidecar() {
        desktop.sidecars.flush()
    }

    func showPro() {
        desktop.mode = .pro
    }

    func openPhotoInPro(_ url: URL) {
        desktop.open(url)
    }

    @discardableResult
    func addPhotosToAutoWithoutSwitching(_ urls: [URL], as mode: ImportMode) async -> [URL] {
        await desktop.addToAutoNow(urls, as: mode, sidecarOnly: mode == .plain, switchMode: false)
    }

    func noteAutoMarksChanged() {
        refreshAutoClaudeChecks()
    }
    var describeModelUnavailableReason: String? { describeEngine.unavailableReason }
    var describeFreely: Bool { UserDefaults.standard.bool(forKey: AssistantPreferences.describeFreelyKey) }
    var picturesAllowed: Bool { AssistantPreferences.picturesAllowed() }
    var isAssistantEnabled: Bool {
        UserDefaults.standard.bool(forKey: AssistantPreferences.enabledKey)
    }
    var isStopped: Bool { activity.isStopped }
    var approvedFolders: [String] { approvals.approvedFolders }

    func beginCall(label: String, work: VideoWork?) -> UUID { activity.begin(label: label, work: work) }
    func endCall(_ token: UUID) { activity.end(token) }
    func stopAssistant() { activity.stop() }
    func allowAgain() { activity.allowAgain() }
    func answerFolderRequest(id: UUID, allow: Bool) { approvals.answer(id: id, allow: allow) }
    func removeApprovedFolder(_ path: String) { approvals.removeApproved(path) }
    func setPicturesMode(_ mode: AssistantPicturesMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: AssistantPreferences.picturesModeKey)
        if picturesMode != mode { picturesMode = mode }
        desktop.video.syncClaudePicturesPreference()
        refreshPhotoClaudeCheck()
        refreshAutoClaudeChecks()
    }
    func switchToVideoMode() {
        if desktop.mode != .video { desktop.mode = .video }
    }

    private var isWindowDragging: Bool {
        desktop.video.isDragging || desktop.vm.isDragging || NSEvent.pressedMouseButtons != 0
    }

    /** The banner takes room at the top of the window, which must not move under the mouse: wait for drags to end. */
    private func showFolderRequests() {
        guard !isWindowDragging else {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                self?.showFolderRequests()
            }
            return
        }
        let pending = approvals.pendingRequests
        if bannerFolderRequests != pending { bannerFolderRequests = pending }
        if desktop.video.assistantFolderRequests != pending { desktop.video.assistantFolderRequests = pending }
    }

    // MARK: - Pro "OK for Claude" mark state & toggle

    private func rememberOpenedFile() {
        guard let token = desktop.vm.photoToken, let url = desktop.vm.currentURL else {
            openedFile = nil
            return
        }
        openedFile = (token, VideoFileStamp.read(atPath: url.path))
    }

    private func photoClaudeBlockedReason() -> String? {
        let vm = desktop.vm
        if vm.state.loading { return "Wait for the photo to finish loading." }
        if !vm.state.hasImage || vm.currentURL == nil { return "No photo is open." }
        if vm.state.exporting || vm.state.autoRunning { return "Wait for the current action to finish." }
        if vm.session.isHealingOrRetouching { return "Wait for healing or retouch to finish before marking." }
        if desktop.commands.claudeViewObscured { return "Close Compare, Crop, Looks or mask/check views before marking." }
        return nil
    }

    private var lastCheckedSignature: (token: UUID?, rev: Int, lensfun: String?, pictures: AssistantPicturesMode)?

    private func syncProClaudeCheckUI() {
        var menuChanged = false
        let show = (picturesMode == .marked)
        if desktop.commands.showClaudeCheck != show { desktop.commands.showClaudeCheck = show; menuChanged = true }
        let blocked = photoClaudeBlockedReason()
        if desktop.commands.claudeCheckBlockedReason != blocked { desktop.commands.claudeCheckBlockedReason = blocked; menuChanged = true }
        if menuChanged { objectWillChange.send() }

        let vm = desktop.vm
        let sig = (vm.photoToken, vm.revision, vm.session.lensInfo.lensfunLabel, picturesMode)
        if lastCheckedSignature?.token != sig.0
            || lastCheckedSignature?.rev != sig.1
            || lastCheckedSignature?.lensfun != sig.2
            || lastCheckedSignature?.pictures != sig.3 {
            lastCheckedSignature = sig
            refreshPhotoClaudeCheck()
        }
    }

    func refreshPhotoClaudeCheck() {
        let show = (picturesMode == .marked)
        if desktop.commands.showClaudeCheck != show { desktop.commands.showClaudeCheck = show }
        let blocked = photoClaudeBlockedReason()
        if desktop.commands.claudeCheckBlockedReason != blocked { desktop.commands.claudeCheckBlockedReason = blocked }

        photoCheckGeneration &+= 1
        let gen = photoCheckGeneration
        let vm = desktop.vm
        guard show, vm.state.hasImage, let url = vm.currentURL else {
            if desktop.commands.claudeChecked { desktop.commands.claudeChecked = false }
            return
        }
        let params = vm.paramsSnapshotWithAutoDenoise()
        let defaults = vm.state.defaults
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let macID = photoMacID
        let store = photoChecks

        Task { [weak self] in
            let valid: Bool = await Task.detached(priority: .userInitiated) {
                let stamp = VideoFileStamp.read(atPath: url.path)
                return store.isValid(
                    url: url, params: params, defaults: defaults,
                    lensfunLabel: lensfunLabel, stamp: stamp, macID: macID
                )
            }.value
            guard let self, self.photoCheckGeneration == gen else { return }
            if self.desktop.commands.claudeChecked != valid {
                self.desktop.commands.claudeChecked = valid
                self.objectWillChange.send()
            }
        }
    }

    func toggleProClaudeCheck() {
        guard picturesMode == .marked else { return }
        if let blocked = photoClaudeBlockedReason() {
            desktop.vm.message = blocked
            return
        }
        let vm = desktop.vm
        guard let url = vm.currentURL, let token = vm.photoToken else { return }
        let revision = vm.revision
        let params = vm.paramsSnapshotWithAutoDenoise()
        let defaults = vm.state.defaults
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let macID = photoMacID
        let store = photoChecks
        let currentlyMarked = desktop.commands.claudeChecked

        if currentlyMarked {
            Task { [weak self] in
                do {
                    try await Task.detached(priority: .userInitiated) {
                        _ = try store.revoke(url: url, macID: macID)
                    }.value
                    guard let self else { return }
                    self.desktop.commands.claudeChecked = false
                    self.objectWillChange.send()
                    self.desktop.vm.message = "Took back OK for Claude for \(url.lastPathComponent)"
                } catch {
                    self?.desktop.vm.fail("Could not update OK for Claude mark: \(error.localizedDescription)")
                }
            }
        } else {
            Task { [weak self] in
                let stamp: VideoFileStamp? = await Task.detached(priority: .userInitiated) {
                    VideoFileStamp.read(atPath: url.path)
                }.value
                guard let self else { return }
                guard let stamp else {
                    self.desktop.vm.fail("The photo file isn't available on this Mac.")
                    return
                }
                guard let opened = self.openedFile, opened.token == token, opened.stamp == stamp else {
                    self.desktop.vm.fail("The photo file changed after it was opened. Open it again, then mark it.")
                    return
                }
                // Re-verify nothing changed while reading the file stamp.
                guard self.picturesMode == .marked,
                      self.photoClaudeBlockedReason() == nil,
                      self.desktop.vm.photoToken == token,
                      self.desktop.vm.revision == revision,
                      self.desktop.vm.session.lensInfo.lensfunLabel == lensfunLabel
                else {
                    self.refreshPhotoClaudeCheck()
                    return
                }
                let check = PhotoClaudeCheck.make(
                    url: url, params: params, defaults: defaults,
                    lensfunLabel: lensfunLabel, stamp: stamp, macID: macID
                )
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try store.set(check)
                    }.value
                    self.desktop.commands.claudeChecked = true
                    self.objectWillChange.send()
                    self.desktop.vm.message = "Marked \(url.lastPathComponent) OK for Claude"
                } catch {
                    self.desktop.vm.fail("Could not save OK for Claude mark: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Auto "OK for Claude" mark state & toggle (off-main for large grids)

    private var lastAutoCheckedSignature: (version: Int, pictures: AssistantPicturesMode)?

    private func syncAutoClaudeCheckUI() {
        let show = (picturesMode == .marked)
        if desktop.auto.showClaudeCheck != show {
            desktop.auto.showClaudeCheck = show
            objectWillChange.send()
        }
        let sig = (desktop.auto.developVersion, picturesMode)
        if lastAutoCheckedSignature?.version != sig.0 || lastAutoCheckedSignature?.pictures != sig.1 {
            lastAutoCheckedSignature = sig
            // A slider being dragged changes the batch many times a second: look at the marks once it rests.
            refreshAutoClaudeChecks(after: 0.2)
        }
    }

    func refreshAutoClaudeChecks(after delay: TimeInterval = 0) {
        let show = (picturesMode == .marked)
        if desktop.auto.showClaudeCheck != show { desktop.auto.showClaudeCheck = show }

        autoCheckGeneration &+= 1
        let gen = autoCheckGeneration
        guard show else {
            if !desktop.auto.claudeCheckedIDs.isEmpty {
                desktop.auto.claudeCheckedIDs = []
                objectWillChange.send()
            }
            return
        }

        let store = photoChecks
        let macID = photoMacID
        Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard let auto = self?.desktop.auto, self?.autoCheckGeneration == gen else { return }
            let items: [(id: String, url: URL, params: DevelopParams, defaults: DevelopParams, lensfunLabel: String?)] =
                auto.photos.compactMap { p in
                    guard let a = p.analysis, let params = p.params else { return nil }
                    return (p.id, p.url, params, a.defaults, nil)
                }
            let valid: Set<String> = await Task.detached(priority: .userInitiated) {
                store.validIDs(for: items, macID: macID)
            }.value
            guard let self, self.autoCheckGeneration == gen else { return }
            if self.desktop.auto.claudeCheckedIDs != valid {
                self.desktop.auto.claudeCheckedIDs = valid
                self.objectWillChange.send()
            }
        }
    }

    func toggleAutoClaudeChecks(for ids: [String]) {
        guard picturesMode == .marked, !ids.isEmpty else { return }
        let auto = desktop.auto
        guard auto.export == nil else {
            auto.message = "Wait for Auto's export to finish."
            return
        }
        if ids.count == 1, auto.selected == ids[0] {
            if auto.cropping {
                auto.message = "Finish Crop & rotate before marking OK for Claude."
                return
            }
            if auto.healing {
                auto.message = "Put the healing brush down before marking OK for Claude."
                return
            }
            if auto.sessionReady != ids[0] || auto.session.isHealingOrRetouching {
                auto.message = "Wait for the photo to finish loading, healing or retouching before marking."
                return
            }
        }

        var candidates: [AssistantPhotoBatch.AutoMarkCandidate] = []
        candidates.reserveCapacity(ids.count)
        for id in ids {
            guard let p = auto.photo(id), let a = p.analysis, let params = p.params else {
                auto.message = "Wait for all selected photos to finish analysing before marking OK for Claude."
                return
            }
            let stamp = p.analyzedFileStamp.map { VideoFileStamp(size: $0.size, modNanos: $0.modNanos) }
            candidates.append(AssistantPhotoBatch.AutoMarkCandidate(
                id: p.id,
                url: p.url,
                name: p.name,
                params: params,
                defaults: a.defaults,
                analyzedStamp: stamp
            ))
        }

        let store = photoChecks
        let macID = photoMacID

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                AssistantPhotoBatch.toggleAutoMarks(candidates, store: store, macID: macID)
            }.value
            guard let self else { return }
            self.refreshAutoClaudeChecks()
            self.refreshPhotoClaudeCheck()

            switch outcome.action {
            case .revoked:
                if !outcome.failedNames.isEmpty {
                    self.desktop.auto.fail("Could not take back OK for Claude for \(outcome.failedNames.count) photo\(outcome.failedNames.count == 1 ? "" : "s").")
                } else if outcome.changedCount == 1, let only = candidates.first {
                    self.desktop.auto.message = "Took back OK for Claude for \(only.name)"
                } else if outcome.changedCount > 0 {
                    self.desktop.auto.message = "Took back OK for Claude for \(outcome.changedCount) photos"
                }
            case .marked:
                var parts: [String] = []
                if outcome.changedCount == 1, candidates.count == 1, let only = candidates.first {
                    parts.append("Marked \(only.name) OK for Claude")
                } else if outcome.changedCount > 0 {
                    parts.append("Marked \(outcome.changedCount) photo\(outcome.changedCount == 1 ? "" : "s") OK for Claude")
                }
                if !outcome.changedFileNames.isEmpty {
                    let n = outcome.changedFileNames.count
                    parts.append("\(n) photo\(n == 1 ? "" : "s") changed on disk since analysis (re-add to mark)")
                }
                if !outcome.missingFileNames.isEmpty {
                    let n = outcome.missingFileNames.count
                    parts.append("\(n) unavailable on this Mac")
                }
                if !outcome.failedNames.isEmpty {
                    let n = outcome.failedNames.count
                    parts.append("\(n) failed to save")
                }
                let text = parts.joined(separator: " · ")
                if !outcome.changedFileNames.isEmpty || !outcome.missingFileNames.isEmpty || !outcome.failedNames.isEmpty {
                    self.desktop.auto.fail(text)
                } else if !text.isEmpty {
                    self.desktop.auto.message = text
                }
            }
        }
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
    }

    func syncFromPreferences() {
        let enabled = UserDefaults.standard.bool(forKey: AssistantPreferences.enabledKey)
        apply(enabled: enabled)
        let installed = describeEngine.isModelInstalled
        if installed != describeModelInstalled { describeModelInstalled = installed }
        let picMode = AssistantPreferences.picturesMode()
        if picMode != picturesMode {
            picturesMode = picMode
            refreshPhotoClaudeCheck()
            refreshAutoClaudeChecks()
        }
        desktop.video.syncClaudePicturesPreference()
    }

    func stop() {
        jobs.cancelAll(reason: "RawBoy Desktop stopped the assistant.")
        approvals.clearPending()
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
        if enabled {
            guard server == nil else { return }
            guard let handler else { return }
            approvals.resetSession()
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
            approvals.resetSession()
            describeCache.clear()
            describeEngine.unload()
            server?.stop()
            server = nil
            listening = false
            activity.reset()
        }
    }
}
