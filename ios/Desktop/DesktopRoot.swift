import AppKit
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers
import ViewerUI

/** The window's content: the editor, a drop target for photos, the toast and the window title. */
struct DesktopRoot: View {
    @ObservedObject var model: DesktopModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared
    @State private var dropping = false

    var body: some View {
        VStack(spacing: 0) {
            AssistantNoticeBanner(
                status: model.assistant.bannerStatus,
                folderRequests: model.assistant.bannerFolderRequests,
                onStop: { model.assistant.stopAssistant() },
                onAllowAgain: { model.assistant.allowAgain() },
                onAnswerFolder: { id, allow in model.assistant.answerFolderRequest(id: id, allow: allow) }
            )
            .interfaceScaled()
            Group {
                switch model.mode {
                case .pro:
                    EditorScreen(vm: model.vm, session: model.vm.session, openFromPhotos: nil, openFromFiles: { model.openPanel() },
                                 commands: model.commands)
                        .notices(Binding(get: { model.vm.notices }, set: { model.vm.notices = $0 }))
                case .auto:
                    AutoDesktopRoot(model: model, vm: model.auto)
                case .browse:
                    BrowseDesktopRoot(app: model.browse)
                case .video:
                    VideoEditorView(model: model.video, showAssistantNotice: false)
                case .packer:
                    PackerView(model: PackerModel.shared)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(title)
        .toolbar {
            // Beside the window's title, which is the project's name.
            if model.mode == .video {
                ToolbarItem(placement: .navigation) { NewProjectButton(video: model.video) }
            }
            // The mode switch: one photo in the full editor, or a batch developed automatically.
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $model.mode) {
                    Text("Pro").tag(AppMode.pro)
                    Text("Auto").tag(AppMode.auto)
                    Text("Browse").tag(AppMode.browse)
                    Text("Video").tag(AppMode.video)
                    Text("Pack").tag(AppMode.packer)
                }
                .pickerStyle(.segmented)
                .neutralSegments()
                .frame(width: 310)
                .help("Pro edits one photo\(hotkey("app.modePro")); Auto develops a batch\(hotkey("app.modeAuto")); Browse culls a folder\(hotkey("app.modeBrowse")); Video cuts and grades clips\(hotkey("app.modeVideo")); Pack re-saves raws as smaller DNGs\(hotkey("app.modePack"))")
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(6).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard !providers.isEmpty else { return false }
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.fileURL(provider) { urls.append(url) }
                }
                // .cube and HaldCLUT .png files go to Your LUTs (as on the web), outside Browse, which shows folders.
                if model.mode == .video {
                    model.video.addFiles(urls)
                    return
                }
                if model.mode == .packer {
                    PackerModel.shared.add(urls)
                    return
                }
                if model.mode != .browse {
                    let luts = urls.filter(LutRepository.isSurelyLut)
                    if !luts.isEmpty {
                        urls.removeAll(where: LutRepository.isSurelyLut)
                        model.importLuts(luts)
                    }
                }
                guard !urls.isEmpty else { return }
                // Browse shows the folder (or the photo's folder); Auto takes any number of photos and folders; Pro opens
                // the first photo.
                if model.mode == .browse {
                    model.browse.open(urls[0])
                } else if model.mode == .auto || urls.count > 1 || urls[0].hasDirectoryPath {
                    model.addToAuto(urls)
                } else {
                    model.open(urls[0])
                }
            }
            return true
        }
        .sheet(isPresented: $model.copyingGroups) {
            CopyEditsSheet(isPresented: $model.copyingGroups) { model.copyEdits($0) }
        }
        .background(WindowSetup())
    }

    private var title: String {
        switch model.mode {
        case .pro: model.vm.state.fileName ?? "RawBoy Desktop"
        case .auto: model.auto.selected.flatMap { model.auto.photo($0)?.name } ?? "RawBoy Auto"
        case .browse: model.browse.folder?.lastPathComponent ?? "RawBoy Browse"
        case .video: model.video.title
        case .packer: "RawBoy Packer"
        }
    }

    private static func fileURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }
}

/** Video mode's New Project, in the title bar. The menu's command and ⌘N do the same. */
struct NewProjectButton: View {
    @ObservedObject var video: VideoEditorModel
    /** For the keys in the tooltips. */
    @ObservedObject var hotkeys = Hotkeys.shared

    var body: some View {
        Button { video.newProject() } label: {
            Label("New Project", systemImage: "doc.badge.plus").labelStyle(.titleAndIcon)
        }
        .disabled(!video.canStartNew)
        .help("New project\(hotkey("video.newProject"))")
        .accessibilityLabel("New Project")
    }
}

/** Browse mode in the window: RawBoy Viewer's grid and sidebar, with its viewer or Compare over them while one is open in this window (the screen-filling ones are windows of their own). */
struct BrowseDesktopRoot: View {
    let app: AppModel

    var body: some View {
        ZStack {
            BrowserRoot(app: app)
            if app.isViewerOpen {
                ViewerView(app: app).background(Color.black)
            }
            if app.compareOpen {
                CompareView(app: app).background(Color.black)
            }
        }
    }
}
