import AppKit
import AVFoundation
import Combine
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers

/**
 * Video mode's state (RawBoy Desktop, ⌘4): the open `.rbvideo` project, the selection, the player that previews the
 * timeline through the grade compositor, undo, and the export. Every change goes through [edit], which keeps undo and
 * rebuilds the preview: a change of clips, trims, sound or sequence rebuilds the composition; a grade or reframing
 * change only swaps the video composition, so sliders stay quick.
 */
@MainActor
final class VideoEditorModel: ObservableObject {
    @Published private(set) var project = VideoProject()
    @Published var selected: UUID?
    @Published private(set) var projectURL: URL?
    @Published private(set) var dirty = false
    /** The playhead, seconds on the timeline (follows the player). */
    @Published private(set) var currentTime: Double = 0
    @Published var message: String?
    @Published var exportSettings: VideoExportSettings {
        didSet { if let data = try? JSONEncoder().encode(exportSettings) { UserDefaults.standard.set(data, forKey: Self.exportKey) } }
    }
    @Published var showingExport = false
    /** 0...1 while an export runs, else nil. */
    @Published private(set) var exportProgress: Double?
    @Published private(set) var lastExport: URL?
    @Published private(set) var loading = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    let player = AVPlayer()
    /** Bundled and the user's LUTs, for a clip's look. */
    private(set) lazy var looks: [LutEntry] = {
        let library = LutRepository.library()
        return library.bundled + library.user
    }()
    /** Film stocks, for a clip's film grade. */
    private(set) lazy var filmStocks: [FilmStock] = (try? FilmStocks.all()) ?? []

    private static let exportKey = "desktop.video.export"
    private var media: [String: VideoMedia] = [:]
    private var built: BuiltTimeline?
    private var builtStructure: Structure?
    private var undoStack: [VideoProject] = []
    private var redoStack: [VideoProject] = []
    private var coalesceKey: String?
    private var coalesceAt = Date.distantPast
    private var rebuildTask: Task<Void, Never>?
    private var exporter: VideoExporter?
    private var timeObserver: Any?

    /** What forces a new composition (as opposed to a new video composition only). */
    private struct Structure: Equatable {
        struct Piece: Equatable {
            let path: String
            let sourceIn: Double
            let sourceOut: Double
            let volume: Double
        }
        let pieces: [Piece]
        let music: VideoMusic?
        init(_ p: VideoProject) {
            pieces = p.clips.map { Piece(path: $0.path, sourceIn: $0.sourceIn, sourceOut: $0.sourceOut, volume: $0.volume) }
            music = p.music
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.exportKey),
           let s = try? JSONDecoder().decode(VideoExportSettings.self, from: data) {
            exportSettings = s
        } else {
            exportSettings = VideoExportSettings()
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, t.isValid, t.seconds.isFinite else { return }
                self.currentTime = t.seconds
            }
        }
    }

    // MARK: Reading the project

    var title: String {
        let name = projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled video"
        return dirty ? name + " (edited)" : name
    }

    var selectedIndex: Int? { selected.flatMap { id in project.clips.firstIndex { $0.id == id } } }
    var selectedClip: VideoClip? { selectedIndex.map { project.clips[$0] } }
    var exporting: Bool { exportProgress != nil }

    /** The format a clip is graded as: its choice, or the guess from its file when Automatic. */
    func resolvedSource(_ clip: VideoClip) -> VideoSourceFormat {
        guard clip.grade.source == .auto else { return clip.grade.source }
        return VideoSourceFormat.guess(fileName: clip.name, transfer: media[clip.path]?.transfer)
    }

    /** The upright picture size of a clip's file, once opened. */
    func pictureSize(_ clip: VideoClip) -> (width: Double, height: Double)? {
        media[clip.path].map { ($0.width, $0.height) }
    }

    // MARK: Editing

    /**
     * Applies [change] as one undo step. Changes with the same [key] within 1.5 s (one slider drag) merge into one step.
     */
    func edit(_ key: String? = nil, _ change: (inout VideoProject) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        let now = Date()
        if key == nil || key != coalesceKey || now.timeIntervalSince(coalesceAt) > 1.5 {
            undoStack.append(project)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        coalesceKey = key
        coalesceAt = now
        project = next
        dirty = true
        updateUndoState()
        scheduleRebuild()
    }

    /** Changes the selected clip (nothing when none is selected). */
    func editSelected(_ key: String? = nil, _ change: @escaping (inout VideoClip) -> Void) {
        guard let i = selectedIndex else { return }
        edit(key.map { "\($0)-\(project.clips[i].id)" }) { change(&$0.clips[i]) }
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        restore(next)
    }

    private func restore(_ p: VideoProject) {
        project = p
        coalesceKey = nil
        dirty = true
        if let id = selected, !p.clips.contains(where: { $0.id == id }) { selected = nil }
        updateUndoState()
        scheduleRebuild()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func splitAtPlayhead() {
        let t = currentTime
        edit { _ = $0.split(at: t) }
    }

    /** Moves the start of the clip under the playhead to the playhead. */
    func trimStartAtPlayhead() {
        guard let (i, s) = project.locate(currentTime) else { return }
        let start = project.starts[i]
        edit { $0.trimStart(i, to: s) }
        seek(to: start)
    }

    /** Moves the end of the clip under the playhead to the playhead. */
    func trimEndAtPlayhead() {
        guard let (i, s) = project.locate(currentTime) else { return }
        edit { $0.trimEnd(i, to: s) }
    }

    func deleteSelected() {
        guard let i = selectedIndex else { return }
        edit { $0.clips.remove(at: i) }
        selected = nil
    }

    func moveSelected(_ by: Int) {
        guard let i = selectedIndex else { return }
        edit { $0.move(i, to: i + by) }
    }

    func setFrameSize(_ size: VideoFrameSize) {
        edit { $0.width = size.width; $0.height = size.height }
    }

    func setFps(_ fps: Int) { edit { $0.fps = fps } }

    /** Gives every clip the selected clip's grade (not its source format, which belongs to the file). */
    func applyGradeToAll() {
        guard let clip = selectedClip else { return }
        edit { p in
            for i in p.clips.indices {
                let source = p.clips[i].grade.source
                p.clips[i].grade = clip.grade
                p.clips[i].grade.source = source
            }
        }
    }

    // MARK: Adding media

    func addClipsPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.movie, .audio]
        panel.message = "Choose video clips (and a music file)"
        guard panel.runModal() == .OK else { return }
        addFiles(panel.urls)
    }

    func addMusicPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Choose a music file: MP3, AAC/M4A, WAV, AIFF, FLAC or ALAC"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setMusic(url)
    }

    /** Video files become clips at the end of the timeline; a sound-only file becomes the music. */
    func addFiles(_ urls: [URL]) {
        Task {
            loading = true
            defer { loading = false }
            var added: [VideoClip] = []
            var firstMedia: VideoMedia?
            for url in urls {
                do {
                    let m = try await load(url)
                    if m.video == nil {
                        if m.audio != nil { setMusic(url) } else { message = "\(url.lastPathComponent) has no picture or sound." }
                        continue
                    }
                    if firstMedia == nil { firstMedia = m }
                    added.append(VideoClip(path: url.path, sourceDuration: m.duration))
                } catch {
                    message = "Cannot open \(url.lastPathComponent): this Mac does not read that format yet."
                }
            }
            guard !added.isEmpty else { return }
            let wasEmpty = project.clips.isEmpty
            edit { p in
                // The first clips set the sequence: their picture size (even pixels) and nearest frame rate.
                if wasEmpty, let m = firstMedia, m.width > 0, m.height > 0 {
                    p.width = Int(m.width / 2) * 2
                    p.height = Int(m.height / 2) * 2
                    if m.fps > 0 { p.fps = VideoProject.frameRates.min { abs(Double($0) - m.fps) < abs(Double($1) - m.fps) } ?? 30 }
                }
                p.clips.append(contentsOf: added)
            }
            if selected == nil { selected = added.first?.id }
        }
    }

    func setMusic(_ url: URL) {
        Task {
            do {
                let m = try await load(url)
                guard m.audio != nil else {
                    message = "\(url.lastPathComponent) has no sound."
                    return
                }
                edit { $0.music = VideoMusic(path: url.path) }
            } catch {
                message = "Cannot open \(url.lastPathComponent): this Mac does not read that format yet."
            }
        }
    }

    func removeMusic() { edit { $0.music = nil } }

    private func load(_ url: URL) async throws -> VideoMedia {
        if let m = media[url.path] { return m }
        let m = try await VideoMedia.load(url)
        media[url.path] = m
        return m
    }

    // MARK: Files

    func newProject() {
        guard confirmDiscard() else { return }
        player.replaceCurrentItem(with: nil)
        project = VideoProject()
        projectURL = nil
        selected = nil
        dirty = false
        undoStack.removeAll()
        redoStack.removeAll()
        updateUndoState()
        built = nil
        builtStructure = nil
    }

    func openPanel() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: VideoProject.fileExtension) ?? .json]
        panel.message = "Open a RawBoy video project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url)
    }

    func open(_ url: URL) {
        do {
            let p = try VideoProject.decode(Data(contentsOf: url)).resolved(from: url.deletingLastPathComponent())
            project = p
            projectURL = url
            selected = p.clips.first?.id
            dirty = false
            undoStack.removeAll()
            redoStack.removeAll()
            updateUndoState()
            builtStructure = nil
            scheduleRebuild()
        } catch {
            message = "Cannot open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func save() {
        guard let url = projectURL else { return saveAs() }
        write(to: url)
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: VideoProject.fileExtension) ?? .json]
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled video") + "." + VideoProject.fileExtension
        // Next to the media: the first clip's folder.
        if let first = project.clips.first { panel.directoryURL = URL(fileURLWithPath: first.path).deletingLastPathComponent() }
        panel.message = "Projects are saved next to the clips, which they name by relative path"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url)
    }

    private func write(to url: URL) {
        do {
            try project.relativized(to: url.deletingLastPathComponent()).encoded().write(to: url, options: .atomic)
            projectURL = url
            dirty = false
        } catch {
            message = "Cannot save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /** True when there is nothing unsaved, or the person chose to discard it. */
    private func confirmDiscard() -> Bool {
        guard dirty, !project.clips.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard the changes to \(projectURL?.lastPathComponent ?? "this video")?"
        alert.informativeText = "They are not saved to a project file."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Playback

    func togglePlay() {
        if player.rate == 0 {
            if currentTime >= project.duration - 0.05 { seek(to: 0) }
            player.play()
        } else {
            player.pause()
        }
    }

    func pause() { player.pause() }

    func seek(to seconds: Double) {
        let t = min(max(seconds, 0), project.duration)
        currentTime = t
        player.seek(to: VideoTimeline.time(t), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func scheduleRebuild() {
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard !Task.isCancelled else { return }
            await self?.rebuild()
        }
    }

    private func rebuild() async {
        // Files of an opened project are read on first use.
        var missing: [String] = []
        for path in Set(project.clips.map(\.path) + [project.music?.path].compactMap { $0 }) where media[path] == nil {
            do { _ = try await load(URL(fileURLWithPath: path)) } catch { missing.append((path as NSString).lastPathComponent) }
        }
        if !missing.isEmpty { message = "Missing or unreadable: " + missing.joined(separator: ", ") }
        await preloadLuts()
        guard !project.clips.isEmpty else {
            player.replaceCurrentItem(with: nil)
            built = nil
            builtStructure = nil
            return
        }
        let structure = Structure(project)
        if structure == builtStructure, let built, let track = built.videoTrack, let item = player.currentItem {
            let video = VideoTimeline.videoComposition(project, media: media, trackID: track.trackID)
            item.videoComposition = video
            self.built = BuiltTimeline(composition: built.composition, videoComposition: video, audioMix: built.audioMix,
                                       videoTrack: built.videoTrack, audioTracks: built.audioTracks, duration: built.duration)
            if player.rate == 0 { await player.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
            return
        }
        do {
            let b = try VideoTimeline.build(project, media: media)
            let at = min(player.currentTime(), b.duration)
            let item = AVPlayerItem(asset: b.composition)
            item.videoComposition = b.videoComposition
            item.audioMix = b.audioMix
            player.replaceCurrentItem(with: item)
            await player.seek(to: at.isValid ? at : .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            built = b
            builtStructure = structure
        } catch {
            message = "Cannot lay out the timeline: \(error.localizedDescription)"
        }
    }

    /** Reads every LUT the clips use before the player needs them (off the main thread). */
    private func preloadLuts() async {
        let grades = project.clips.map { ResolvedVideoGrade($0.grade, source: .rec709) }.filter { $0.lookId != nil || $0.filmId != nil }
        guard !grades.isEmpty, let renderer = VideoGradeRenderer.shared else { return }
        await Task.detached(priority: .userInitiated) {
            for g in grades { renderer.preload(g) }
        }.value
    }

    // MARK: Export

    /** Asks where to write the file, then exports the whole timeline with [exportSettings]. */
    func export() {
        guard !project.clips.isEmpty, !exporting else { return }
        let panel = NSSavePanel()
        let ext = exportSettings.codec.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .movie]
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "RawBoy video") + "." + ext
        if let first = project.clips.first { panel.directoryURL = URL(fileURLWithPath: first.path).deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let project = project, settings = exportSettings, media = media
        let exporter = VideoExporter()
        self.exporter = exporter
        exportProgress = 0
        player.pause()
        Task {
            defer {
                self.exportProgress = nil
                self.exporter = nil
            }
            do {
                // A timeline of its own: the player keeps its composition.
                let timeline = try VideoTimeline.build(project, media: media)
                try await exporter.export(timeline, project: project, settings: settings, to: url) { p in
                    Task { @MainActor [weak self] in
                        if self?.exportProgress != nil { self?.exportProgress = p }
                    }
                }
                lastExport = url
                showingExport = false
                message = "Exported \(url.lastPathComponent)."
            } catch is CancellationError {
                message = "Export cancelled."
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    func cancelExport() { exporter?.cancel() }

    func showLastExportInFinder() {
        if let url = lastExport { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
