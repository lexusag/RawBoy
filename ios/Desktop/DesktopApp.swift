import AppKit
import RawBoyEngine
import SwiftUI
import ViewerUI

/** RawBoy Desktop: RawBoy's editor on the Mac, edits kept in the photo's XMP sidecar. */
@main
struct RawBoyDesktopApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /** Before [model]: the music and describe probes run and quit without the app reading or writing a setting. */
    private let probes: Void = {
        MusicProbe.runIfRequested()
        DescribeProbe.runIfRequested()
    }()
    @ObservedObject private var model = DesktopModel.shared

    init() {
        // The open controls tab lasts for the session: a fresh start opens Light.
        UserDefaults.standard.removeObject(forKey: "pro.tab")
    }

    var body: some Scene {
        Window("RawBoy Desktop", id: "main") {
            DesktopRoot(model: model)
                // The bundled Viewer's Settings › Interface size sizes every mode, not only Browse (which scales itself).
                .environment(\.interfaceScale, model.interfaceScale)
                .frame(minWidth: 720, minHeight: 520)
                .preferredColorScheme(.dark)
                .tint(DesktopTheme.amber)
        }
        .defaultSize(width: 1280, height: 860)
        .commands { DesktopCommands(model: model) }
        // ⌘, and the app menu's Settings…: the bundled Viewer's settings, which are Browse's (kept under `desktop.browse.`),
        // and Video mode's.
        Settings {
            TabView {
                ViewerSettingsRoot(app: model.browse)
                    .tabItem { Label("General", systemImage: "gearshape") }
                VideoScratchSettings()
                    .tabItem { Label("Video", systemImage: "film") }
                AssistantSettingsView(
                    listening: model.assistant.listening,
                    stoppedByUser: model.assistant.stoppedByUser,
                    statusError: model.assistant.lastError,
                    approvedFolders: model.assistant.approvedFolders,
                    modelInstalled: model.assistant.describeModelInstalled,
                    modelDownloading: model.assistant.describeModelDownloading,
                    modelDownloadProgress: model.assistant.describeModelDownloadProgress,
                    modelUnavailableReason: model.assistant.describeModelUnavailableReason,
                    modelError: model.assistant.describeModelError,
                    picturesMode: model.assistant.picturesMode,
                    onToggle: { model.assistant.setEnabled($0) },
                    onPicturesMode: { model.assistant.setPicturesMode($0) },
                    onAllowAgain: { model.assistant.allowAgain() },
                    onRemoveApprovedFolder: { model.assistant.removeApprovedFolder($0) },
                    onDownloadModel: { model.assistant.downloadDescribeModel() },
                    onCancelDownload: { model.assistant.cancelDescribeModelDownload() },
                    onRemoveModel: { model.assistant.removeDescribeModel() }
                )
                .onAppear { model.assistant.approvals.refresh() }
                .tabItem { Label("Claude", systemImage: "sparkles") }
            }
            .tint(DesktopTheme.amber)
        }
    }
}

/** DESIGN.md's tokens, the ones the Mac window needs beyond the editor's own colours. */
enum DesktopTheme {
    /** safelight-amber */
    static let amber = RawBoyColors.amber
    /** Amber Ink #1a1206: text on amber (`PrimaryButtonStyle`) */
    static let amberInk = RawBoyColors.amberInk
    /** done / success #6fcf73 */
    static let ok = RawBoyColors.ok
    /** failed / error #ff6b6b */
    static let danger = RawBoyColors.danger
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyboard: KeyboardShortcuts?

    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = DesktopModel.shared
        keyboard = KeyboardShortcuts(model: model)
        keyboard?.start()
        ProcessScratch.removeEnded(in: FileManager.default.temporaryDirectory)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // The photo's pointer position (Z, the wheel) needs mouse-moved events.
        for window in NSApp.windows { window.acceptsMouseMovedEvents = true }
        for url in Self.launchFiles() { model.open(url) }
        // `--browse folder-or-photo`: Browse mode on it (for scripts and tests).
        if let url = Self.launchFiles(after: "--browse").first {
            model.mode = .browse
            model.browse.open(url)
        }
        // `--video project.rbvideo|clips...`: Video mode on a project or clips (for scripts and tests).
        let videoArgs = Self.launchFiles(after: "--video")
        if let first = videoArgs.first {
            model.mode = .video
            if first.pathExtension.lowercased() == VideoProject.fileExtension {
                model.video.open(first)
            } else {
                model.addToVideo(videoArgs)
            }
        }
        // A plain launch: Browse back in the folder the last session left (the Viewer's "Open the last folder at launch" setting).
        if Self.launchFiles().isEmpty && Self.launchFiles(after: "--browse").isEmpty && Self.launchFiles(after: "--auto").isEmpty && videoArgs.isEmpty {
            model.browse.openLastFolderIfWanted()
        }
        let batch = Self.launchFiles(after: "--auto")
        if !batch.isEmpty { model.addToAuto(batch, as: Self.launchValue(after: "--import-as").flatMap(ImportMode.init(rawValue:))) }
        #if DEBUG
        BrowseProbe.runIfRequested(model)
        AutoBatchProbe.runIfRequested(model)
        AutoBatchProbe.openDetailIfRequested(model)
        AutoBatchProbe.mouseProbeIfRequested(model)
        AutoBatchProbe.screenProbeIfRequested(model)
        AutoBatchProbe.sliderProbeIfRequested(model)
        AutoBatchProbe.resetProbeIfRequested(model)
        AutoBatchProbe.looksProbeIfRequested(model)
        AutoBatchProbe.selfTestIfRequested(model)
        AutoBatchProbe.packProbeIfRequested(model)
        #endif
    }

    @MainActor
    func applicationDidBecomeActive(_ notification: Notification) {
        for window in NSApp.windows { window.acceptsMouseMovedEvents = true }
        // Another instance may have saved presets meanwhile: reload, so saving here doesn't drop them.
        NotificationCenter.default.post(name: PresetStore.changed, object: nil)
        DesktopModel.shared.video.refreshFileStamps()
        DesktopModel.shared.assistant.refreshPhotoClaudeCheck()
        DesktopModel.shared.assistant.refreshAutoClaudeChecks()
    }

    /** The Dock icon's menu. */
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let item = NSMenuItem(title: "New Instance", action: #selector(openNewInstance), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    @MainActor
    @objc private func openNewInstance() { Self.launchNewInstance() }

    /**
     * Another copy of RawBoy Desktop in a process of its own, with its own window, Dock icon, photo and batch. Settings,
     * presets and caches are shared; a photo edited in two instances keeps the edits saved last.
     */
    @MainActor
    static func launchNewInstance() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard let error else { return }
            Task { @MainActor in NSApp.presentError(error) }
        }
    }

    /** Finder's Open With, a file dropped on the Dock icon, `open -a`. */
    @MainActor
    func application(_ application: NSApplication, open urls: [URL]) {
        let model = DesktopModel.shared
        // RawBoy Viewer's rawboy-desktop://auto links.
        let links = urls.filter { !$0.isFileURL }
        links.forEach { model.handle(link: $0) }
        let urls = urls.filter(\.isFileURL)
        // Whatever the Finder hands over opens in Browse (the bundled Viewer), whichever mode was showing: a photo with its
        // folder around it, a folder as the folder. Editing starts from there (E, Send to Auto).
        if let url = urls.first {
            model.mode = .browse
            model.browse.open(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let model = DesktopModel.shared
        model.sidecars.flush()
        model.autoSidecars.flush()
        model.browse.writePendingNow()
        // Closing the window quits too (last window), so this one question covers both. Edits are already on disk by now.
        let work = model.quitWork
        if work.isEmpty || ProcessInfo.processInfo.environment["RAWBOY_NO_QUIT_PROMPT"] != nil { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit RawBoy Desktop?"
        alert.informativeText = work.message
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    @MainActor
    func applicationWillTerminate(_ notification: Notification) {
        DesktopModel.shared.assistant.stop()
    }

    /** The value after [flag] on the command line (`--import-as looks|film|plain`, for `--auto`). */
    private static func launchValue(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /** Files named on the command line (`RawBoy\ Desktop --open photo.RAF`; `--auto a.RAF b.RAF folder/` fills Auto's batch, `--import-as film` as Film), for scripts and tests. */
    private static func launchFiles(after flag: String = "--open") -> [URL] {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag) else { return [] }
        return args[(i + 1)...].prefix { !$0.hasPrefix("--") }.map { URL(fileURLWithPath: $0) }
    }
}

/** The menu bar: every shortcut of the editor, the way the web lists them in its help. */
struct DesktopCommands: Commands {
    @ObservedObject var model: DesktopModel

    private var state: EditorState { model.vm.state }
    private var proMode: Bool { model.mode == .pro }
    private var browseMode: Bool { model.mode == .browse }
    private var packerMode: Bool { model.mode == .packer }
    private var videoMode: Bool { model.mode == .video }
    private var video: VideoEditorModel { model.video }
    // Exports run from snapshots in a queue, so editing goes on while they run.
    private var videoReady: Bool { videoMode }
    private var hasClips: Bool { !video.project.clips.isEmpty }
    private var hasVideo: Bool { videoReady && hasClips }
    private var clip: VideoClip? { video.selectedClip }
    private var ready: Bool { proMode && state.hasImage && !state.busy }
    /** Photos picked in Pro's filmstrip for a batch export (0 or 2+). */
    private var proBatch: Int { model.filmstrip.batch.count }
    private var auto: AutoViewModel { model.auto }
    private var autoReady: Bool { model.mode == .auto && auto.export == nil }
    private var autoExportable: Bool { autoReady && auto.photos.contains { $0.analysis != nil } }

    private var undoMenuTitle: String {
        if videoMode, let l = video.undoLabel { return "Undo \(l)" }
        if proMode, let l = model.vm.undoLabel { return "Undo \(l)" }
        if model.mode == .auto, let id = auto.selected, let l = auto.undoLabel(id) { return "Undo \(l)" }
        return "Undo"
    }

    private var redoMenuTitle: String {
        if videoMode, let l = video.redoLabel { return "Redo \(l)" }
        if proMode, let l = model.vm.redoLabel { return "Redo \(l)" }
        if model.mode == .auto, let id = auto.selected, let l = auto.redoLabel(id) { return "Redo \(l)" }
        return "Redo"
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(packerMode ? "Add Files to Pack…" : proMode ? "Open…" : browseMode ? "Open Folder…" : videoMode ? "Add Clips…" : "Add Photos…") {
                if packerMode { PackerModel.shared.addFilesPanel() } else if proMode { model.openPanel() } else if browseMode { model.browse.openFolderPanel() }
                else if videoMode { video.addClipsPanel() } else { model.addPhotosPanel() }
            }
            .keyboardShortcut("o")
            Button("Add a Folder to Auto…") { model.addFolderPanel() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Pack Raws…") { model.mode = .packer }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("New Instance") { AppDelegate.launchNewInstance() }.keyboardShortcut("n", modifiers: [.command, .shift])
            Divider()
            Button(proMode ? (proBatch > 1 ? "Export \(proBatch) Photos…" : "Export…") : videoMode ? "Export Video…" : "Export All…") {
                if proMode { model.commands.send(.export) } else if videoMode { video.showingExport = true } else { auto.requestExport() }
            }
            .keyboardShortcut("e")
            .disabled(browseMode || (proMode ? !ready : videoMode ? (!videoReady || video.project.clips.isEmpty) : !autoExportable))
            Button("Show Last Export in Finder") { if videoMode { video.showLastExportInFinder() } else { model.showLastExportInFinder() } }
                .disabled(packerMode || (proMode ? model.vm.lastExport == nil : videoMode ? video.lastExport == nil : model.lastAutoExport == nil))
            Button("Show Sidecar in Finder") { model.showSidecarInFinder() }.disabled(model.vm.currentURL == nil || !proMode)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(undoMenuTitle) { model.undoOrTextUndo() }.keyboardShortcut("z")
                .disabled(packerMode || (browseMode ? false : videoMode ? !video.canUndo : proMode ? !state.canUndo : !(auto.selected.map(auto.canUndo) ?? false)))
            Button(redoMenuTitle) { model.redoOrTextRedo() }.keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(packerMode || browseMode || (videoMode ? !video.canRedo : proMode ? !state.canRedo : !(auto.selected.map(auto.canRedo) ?? false)))
            Divider()
            Button("Reset All") { model.vm.reset() }.disabled(!ready)
            Button("Auto Dev") { model.vm.applyAuto() }.disabled(!ready)
        }
        CommandMenu("Mode") {
            Button("Pro: One Photo in the Editor") { model.mode = .pro }.keyboardShortcut("1").disabled(model.mode == .pro)
            Button("Auto: a Batch Developed Automatically") { model.mode = .auto }.keyboardShortcut("2").disabled(model.mode == .auto)
            Button("Browse: Folders, Ratings and Culling") { model.mode = .browse }.keyboardShortcut("3").disabled(browseMode)
            Button("Video: Cut, Grade and Export Clips") { model.mode = .video }.keyboardShortcut("4").disabled(videoMode)
            Button("Pack: Raws to Smaller DNGs") { model.mode = .packer }.keyboardShortcut("5").disabled(packerMode)
            Toggle("Full-Screen Viewer in Browse", isOn: $model.immersiveViewer)
            Button("Open Selection in the Other Viewer") { model.browse.openSelectedInViewer(inHostWindow: model.immersiveViewer) }
                .keyboardShortcut(.return, modifiers: [.command, .option]).disabled(!browseMode)
            Divider()
            Button("Previous Photo") { auto.page(-1) }.keyboardShortcut(.leftArrow, modifiers: []).disabled(!autoReady || auto.selected == nil)
            Button("Next Photo") { auto.page(1) }.keyboardShortcut(.rightArrow, modifiers: []).disabled(!autoReady || auto.selected == nil)
            Button("Crop & Rotate Photo") { auto.requestCrop() }.disabled(!autoReady || auto.selected == nil || auto.sessionReady != auto.selected)
            Button("Remove Photo from Batch") { if let id = auto.selected { auto.removeOpened(id) } }
                .keyboardShortcut(.deleteForward, modifiers: []).disabled(!autoReady || auto.selected == nil)
            Button("Edit in Pro (E)") { model.editInPro() }.keyboardShortcut(.return, modifiers: .command)
                .disabled(!autoReady || model.autoPhotoForPro == nil)
            Button("Send to Auto (E)") { model.sendToAuto() }.keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!proMode || model.vm.currentURL == nil)
            Divider()
            Button("Select All Photos") { auto.selectAll() }.disabled(!autoReady || auto.selected != nil || auto.photos.isEmpty)
            Button("Remove Selected Photos…") { auto.requestRemoveSelection() }.disabled(!autoReady || auto.selected != nil || auto.selection.isEmpty)
            Button("Reset All Photos…") { auto.requestReset() }.disabled(!autoReady || auto.photos.isEmpty)
            Button("Clear Batch…") { auto.requestClear() }.disabled(!autoReady || auto.photos.isEmpty)
            Divider()
            Button("Open Focused Photo") { auto.openFocused() }.keyboardShortcut(.return, modifiers: [])
                .disabled(!autoReady || auto.selected != nil || auto.focusedId == nil)
            Button("Back to the Grid") { auto.goBack() }.keyboardShortcut(.escape, modifiers: []).disabled(!autoReady || auto.selected == nil)
        }
        ViewerPhotoCommands(app: model.browse, title: "Browse", enabled: browseMode)
        CommandMenu("Video") {
            // Single keys (Space, S, Q, W, ⌫) come through the key monitor (KeyboardShortcuts.handleVideo).
            Button("New Project") { video.newProject() }.keyboardShortcut("n").disabled(!videoReady)
            Button("Open Project…") { video.openPanel() }.disabled(!videoReady)
            Menu("Open Recent") {
                ForEach(video.recent, id: \.self) { url in Button(url.deletingPathExtension().lastPathComponent) { video.open(url) } }
            }.disabled(!videoReady || video.recent.isEmpty)
            Button("Save Project") { video.save() }.keyboardShortcut("s").disabled(!videoReady || video.project.clips.isEmpty)
            Button("Save Project As…") { video.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!videoReady || video.project.clips.isEmpty)
            Divider()
            Button("Add Clips, Photos and RAW Takes…") { video.addClipsPanel() }.disabled(!videoReady)
            Button("Insert at Playhead…") { video.insertPanel() }.disabled(!hasVideo)
            Button("Replace Clip…") { video.replacePanel() }.disabled(!videoReady || clip == nil)
            Menu("Add Above the Clips") {
                Button("Title (T)") { video.addTitle(.plain) }
                ForEach(VideoTitleStyle.allCases.filter { $0 != .plain }, id: \.self) { style in
                    Button(style.label) { video.addTitle(style) }
                }
                Divider()
                Button("Picture or Clip…") { video.addAbovePanel() }
                ForEach(VideoLightKind.allCases, id: \.self) { kind in Button(kind.label) { video.addLight(kind) } }
            }.disabled(!hasVideo)
            Button("Add Sound…") { video.addSoundPanel() }.disabled(!videoReady)
            Button("Generate Music…") { video.showMusic() }.disabled(!videoReady || video.musicMaker == nil)
            Button(video.recordingFrom == nil ? "Record a Voice-over" : "Stop Recording") { video.toggleVoiceOver() }.disabled(!hasVideo)
            Button("New Montage…") { video.showingMontage = true }.disabled(!videoReady)
            Divider()
            Menu("Play") {
                Button("Play / Pause (Space)") { video.togglePlay() }
                Button("Play Backwards (J)") { video.shuttle(-1) }
                Button("Stop (K)") { video.shuttle(0) }
                Button("Play Forwards (L)") { video.shuttle(1) }
                Button("Next Marker or Cut (↓)") { video.jump(forward: true) }
                Button("Previous Marker or Cut (↑)") { video.jump(forward: false) }
                Button("Full Screen (F)") { video.toggleFullScreen() }
            }.disabled(!videoMode || !hasClips)
            Menu("Timeline") {
                Button("Zoom In (=)") { video.timelineZoom(1.5) }
                Button("Zoom Out (−)") { video.timelineZoom(1 / 1.5) }
                Button("Show the Whole Video (0)") { video.timelineZoom(nil) }
                Toggle("Snapping (N)", isOn: Binding { video.snapping } set: { video.snapping = $0 })
                Divider()
                Button("Add or Remove Marker (M)") { video.toggleMarker() }
                Button("Export From Here (I)") { video.markIn() }
                Button("Export Up To Here (O)") { video.markOut() }
                Button("Export the Whole Timeline (X)") { video.clearRange() }
                    .disabled(video.project.rangeIn == nil && video.project.rangeOut == nil)
            }.disabled(!videoReady || !hasClips)
            Menu("Version") {
                Button("Main") { video.versionID = nil }
                ForEach(video.project.versions) { v in Button(v.name) { video.versionID = v.id } }
            }.disabled(!videoReady || video.project.versions.isEmpty)
            Button("Before and After (B)") { video.toggleDivider() }.disabled(!videoMode || !hasClips)
            Button("Save Frame as Picture… (G)") { video.grabFrame() }.disabled(!videoMode || !hasClips)
            Divider()
            Button("Split at Playhead (S)") { video.splitAtPlayhead() }.disabled(!hasVideo)
            Button("Trim Start to Playhead (Q)") { video.trimStartAtPlayhead() }.disabled(!hasVideo)
            Button("Trim End to Playhead (W)") { video.trimEndAtPlayhead() }.disabled(!hasVideo)
            Button("Align Cuts to Beat") { video.alignCutsToBeat() }
                .disabled(!hasVideo || !video.canAlignBeats(for: video.songForBeatAlign))
            Button("Freeze Frame") { video.freezeFrame() }.disabled(!hasVideo)
            Button("Duplicate (⌘D)") { video.duplicateSelected() }.disabled(!videoReady || video.selected == nil)
            Button("Select All Clips (⌘A)") { video.selectAllClips() }.disabled(!videoReady || !hasClips)
            Button("Leave Out or Show Again (H)") { video.toggleHidden() }.disabled(!videoReady || video.selected == nil)
            Button("Delete (⌫)") { video.deleteSelected() }.disabled(!videoReady || video.selected == nil)
            Divider()
            Button("Copy Look and Settings (⌘C)") { video.copyGrade() }.disabled(!videoReady || clip == nil)
            Button("Paste Look (⌘V)") { video.pasteGrade() }.disabled(!videoReady || clip == nil || video.copiedClip == nil)
            Button("Paste Settings… (⌥⌘V)") { video.showingPaste = true }.disabled(!videoReady || clip == nil || video.copiedClip == nil)
            Button("Turn Clip Right") { video.rotateSelected(1) }.disabled(!videoReady || clip == nil)
            Button("Turn Clip Left") { video.rotateSelected(-1) }.disabled(!videoReady || clip == nil)
            Button("Mirror Clip") { video.flipSelected() }.disabled(!videoReady || clip == nil)
        }
        CommandMenu("Photo") {
            Button("Crop & Rotate") { model.commands.send(.toggleMode(.geometry)) }.keyboardShortcut("c", modifiers: []).disabled(!ready)
            Button("Masks") { model.commands.send(.toggleMode(.masks)) }.disabled(!ready)
            Button("Healing Brush") { model.commands.send(.toggleMode(.heal)) }.disabled(!ready)
            Button("Censor (X)") { model.commands.send(.toggleMode(.censor)) }.disabled(!ready)
            Button("Light Leaks & Effects") { model.commands.send(.toggleMode(.leaks)) }.disabled(!ready)
            Button("Lens Flares") { model.commands.send(.toggleMode(.flares)) }.disabled(!ready)
            Button("Presets") { model.commands.send(.toggleMode(.presets)) }.disabled(!proMode || state.busy)
            // ⌘C and ⌘V are taken by the key monitor (KeyboardShortcuts), which leaves text fields their own copy and paste.
            Button("Copy Edits (⌘C)") { model.copyEdits(nil) }.disabled(!(proMode ? ready : autoReady))
            Button("Copy Edits…  (⌘C ⌘C)") { model.copyingGroups = true }.disabled(!(proMode ? ready : autoReady))
            Button("Paste Edits (⌘V)") { model.pasteEdits() }.disabled(!(proMode ? ready : autoReady))
            Button("Copy Previous Photo's Settings") { model.commands.send(.copyPrevious) }
                .keyboardShortcut("c", modifiers: .shift).disabled(!ready || !model.vm.canCopyPrevious)
            Divider()
            // Picking photos in the filmstrip for a batch export (also ⌘-click and ⇧-click there).
            Button("Select All in Filmstrip") { model.filmstrip.selectAll() }
                .disabled(!proMode || model.filmstrip.files.count < 2)
            Button("Deselect Filmstrip") { model.filmstrip.deselectAll() }.disabled(!proMode || proBatch == 0)
            Button("Stop Batch Export") { model.batchExport.stop() }.disabled(!model.batchExport.running)
            Divider()
            Button("Rotate Left") { model.vm.rotate(-1) }.keyboardShortcut("[", modifiers: .command).disabled(!ready)
            Button("Rotate Right") { model.vm.rotate(1) }.keyboardShortcut("]", modifiers: .command).disabled(!ready)
            Button("Flip Horizontal") { model.vm.flip(false) }.disabled(!ready)
            Button("Flip Vertical") { model.vm.flip(true) }.disabled(!ready)
            if model.commands.showClaudeCheck {
                Divider()
                if model.mode == .auto {
                    let targets: [String] = auto.selected.map { [$0] } ?? auto.photos.filter { auto.selection.contains($0.id) }.map(\.id)
                    let targetPhotos = targets.compactMap { auto.photo($0) }
                    let allAnalysed = !targetPhotos.isEmpty && targetPhotos.count == targets.count && targetPhotos.allSatisfy { $0.analysis != nil }
                    let detailBlocked = auto.selected.map { id in auto.cropping || auto.sessionReady != id || auto.session.isHealingOrRetouching } ?? false
                    let allMarked = allAnalysed && targets.allSatisfy { auto.claudeCheckedIDs.contains($0) }
                    let title: String = {
                        if targets.count > 1 {
                            return allMarked ? "Take Back OK for Claude (\(targets.count) Photos)" : "Mark \(targets.count) Photos OK for Claude"
                        }
                        return allMarked ? "Take Back OK for Claude" : "Mark OK for Claude"
                    }()
                    Button(title) {
                        model.assistant.toggleAutoClaudeChecks(for: targets)
                    }
                    .disabled(!autoReady || !allAnalysed || detailBlocked)
                } else {
                    Button(model.commands.claudeChecked ? "Take Back OK for Claude" : "Mark OK for Claude") {
                        model.assistant.toggleProClaudeCheck()
                    }
                    .disabled(!ready || model.commands.claudeCheckBlockedReason != nil)
                }
            }
            Divider()
            Button("Close Tool") { model.commands.send(.done) }.disabled(!ready)
        }
        CommandMenu("View") {
            Button("100% at the Pointer / Whole Photo") { model.commands.send(.zoom100AtPointer) }
                .keyboardShortcut("z", modifiers: []).disabled(!ready)
            Button("Whole Photo") { model.commands.send(.zoomFit) }.disabled(!ready)
            Button("Compare with As Shot") { model.commands.send(.toggleCompare) }
                .keyboardShortcut("\\", modifiers: []).disabled(!ready)
            Button("Before/After Slider") { model.commands.send(.toggleSplit) }
                .keyboardShortcut("y", modifiers: []).disabled(!ready)
            Button("Photo Only (Tab)") { model.commands.send(.togglePhotoOnly) }
                .keyboardShortcut("f", modifiers: []).disabled(!ready)
            Button("Frame Colour") { model.commands.send(.cycleFrame) }.keyboardShortcut("d", modifiers: []).disabled(!ready)
            Button("Mark Clipped Highlights and Shadows") { model.vm.toggleClipWarning() }.disabled(!ready)
        }
        CommandMenu("Masks") {
            Button("Brush (Healing brush outside Masks)") { model.commands.send(.maskTool(.brush)) }.keyboardShortcut("b", modifiers: []).disabled(!ready)
            Button("Erase (To Auto outside Masks)") { model.commands.send(.maskTool(.erase)) }.keyboardShortcut("e", modifiers: []).disabled(!ready)
            Button("Move") { model.commands.send(.maskTool(.move)) }.keyboardShortcut("v", modifiers: []).disabled(!ready)
            Button("Smaller Brush") { model.commands.send(.brushSize(-1)) }.keyboardShortcut("[", modifiers: []).disabled(!ready)
            Button("Larger Brush") { model.commands.send(.brushSize(1)) }.keyboardShortcut("]", modifiers: []).disabled(!ready)
        }
        CommandGroup(replacing: .help) {
            // The version, at the top of the Help menu (the standard About panel is still the app menu's).
            Button("About \(AppVersion.line)") {}.disabled(true)
            Divider()
            Button("RawBoy Desktop Help") { if videoMode { video.showHelp() } else { model.commands.send(.help) } }
                .keyboardShortcut("/", modifiers: .command)
        }
    }
}

extension DesktopModel {
    /** ⌘Z while text is being edited undoes the text; otherwise the photo's edit. */
    func undoOrTextUndo() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.undoManager?.undo() }
        else if mode == .browse { browse.undo() }
        else if mode == .video { video.undo() }
        else if mode != .packer { vm.undo() }
    }

    func redoOrTextRedo() {
        if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.undoManager?.redo() }
        else if mode == .video { video.redo() }
        else if mode != .packer, mode != .browse { vm.redo() }
    }
}
