import AppKit
import AVFoundation
import Combine
import ImageIO
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers

/** One file waiting in, going through or done with the export queue. */
struct VideoExportJob: Identifiable, Sendable {
    enum State: Equatable, Sendable {
        case waiting
        case running(progress: Double, pass: Int)
        case done(String)
        case failed(String)
        case cancelled
    }

    let id = UUID()
    let url: URL
    let project: VideoProject
    let settings: VideoExportSettings
    let media: [String: VideoMedia]
    let stills: [String: VideoStill]
    let filler: VideoMedia?
    var state: State = .waiting

    var isActive: Bool {
        switch state {
        case .waiting, .running: true
        default: false
        }
    }
}

/**
 * Video mode's state (RawBoy Desktop, ⌘4): the open `.rbvideo` project, the selection, the player that previews the
 * timeline through the grade compositor, undo, imports (photos, RAW takes, other formats), the auto montage and the
 * export queue. Every change goes through [edit], which keeps undo and rebuilds the preview: a change of clips, trims,
 * speed, transitions or sound rebuilds the composition; a grade, framing or fade change only swaps the video
 * composition, so sliders stay quick.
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
    @Published private(set) var userPresets: [VideoExportPreset] = []
    @Published var showingExport = false
    @Published var showingMontage = false
    @Published private(set) var jobs: [VideoExportJob] = []
    @Published private(set) var lastExport: URL?
    /** What a long import is doing ("Developing VID_… 40 %"), nil when idle. */
    @Published private(set) var busy: String?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /** The grade ⌘C copied, for ⌘V onto other clips. */
    @Published private(set) var copiedGrade: VideoGrade?

    let player = AVPlayer()
    /** Bundled and the user's LUTs, for a clip's look. */
    private(set) lazy var looks: [LutEntry] = {
        let library = LutRepository.library()
        return library.bundled + library.user
    }()
    /** Film stocks, for a clip's film grade. */
    private(set) lazy var filmStocks: [FilmStock] = (try? FilmStocks.all()) ?? []

    private static let exportKey = "desktop.video.export"
    private static let presetsKey = "desktop.video.presets"
    private var media: [String: VideoMedia] = [:]
    private var stills: [String: VideoStill] = [:]
    private var filler: VideoMedia?
    private var built: BuiltTimeline?
    private var builtStructure: Structure?
    private var undoStack: [VideoProject] = []
    private var redoStack: [VideoProject] = []
    private var coalesceKey: String?
    private var coalesceAt = Date.distantPast
    private var rebuildTask: Task<Void, Never>?
    private var exporter: VideoExporter?
    private var queueRunning = false
    private var timeObserver: Any?
    private let importCancel = CancelFlag()

    /** A flag a background job polls. */
    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set(_ v: Bool) { lock.withLock { value = v } }
    }

    /** What forces a new composition (as opposed to a new video composition only). */
    private struct Structure: Equatable {
        struct Piece: Equatable {
            let path: String
            let kind: VideoClipKind
            let sourceIn: Double
            let sourceOut: Double
            let speed: Double
            let volume: Double
            let fadeIn: Double
            let fadeOut: Double
            let transition: VideoTransition?
        }
        let pieces: [Piece]
        let audio: [VideoAudio]
        init(_ p: VideoProject) {
            pieces = p.clips.map {
                Piece(path: $0.path, kind: $0.kind, sourceIn: $0.sourceIn, sourceOut: $0.sourceOut, speed: $0.speed,
                      volume: $0.volume, fadeIn: $0.fadeIn, fadeOut: $0.fadeOut, transition: $0.transition)
            }
            audio = p.audio
        }
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.exportKey),
           let s = try? JSONDecoder().decode(VideoExportSettings.self, from: data) {
            exportSettings = s
        } else {
            exportSettings = VideoExportSettings()
        }
        if let data = UserDefaults.standard.data(forKey: Self.presetsKey),
           let p = try? JSONDecoder().decode([VideoExportPreset].self, from: data) {
            userPresets = p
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
    /** An export is running or waiting. */
    var exporting: Bool { jobs.contains { $0.isActive } }
    /** The running export's progress (0...1) and pass, else nil. */
    var exportProgress: (progress: Double, pass: Int)? {
        for j in jobs { if case .running(let p, let pass) = j.state { return (p, pass) } }
        return nil
    }

    /** The format a clip is graded as: its choice, or the guess from its file when Automatic. */
    func resolvedSource(_ clip: VideoClip) -> VideoSourceFormat {
        guard clip.grade.source == .auto else { return clip.grade.source }
        if clip.isPhoto { return .rec709 }
        return VideoSourceFormat.guess(fileName: clip.name, transfer: media[clip.path]?.transfer)
    }

    /** The upright picture size of a clip's file (after its own turns), once opened. */
    func pictureSize(_ clip: VideoClip) -> (width: Double, height: Double)? {
        VideoTimeline.pictureSize(clip, media: media, stills: stills).map { ($0.0, $0.1) }
    }

    /** A clip file's own frame rate (0 for photos and unknown). */
    func sourceFps(_ clip: VideoClip) -> Double { clip.isPhoto ? 0 : media[clip.path]?.fps ?? 0 }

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
        edit { $0.width = size.width; $0.height = size.height; $0.automaticSize = false }
    }

    /** Back to Automatic: the size follows the first clip again (kept as it is while that clip's size isn't known). */
    func setAutomaticSize() {
        let size = project.clips.first.flatMap { pictureSize($0) }.flatMap { VideoProject.automaticSize(forPicture: $0.width, $0.height) }
        edit {
            $0.automaticSize = true
            if let size { $0.width = size.width; $0.height = size.height }
        }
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

    /** ⌘C: the selected clip's grade. */
    func copyGrade() {
        guard let clip = selectedClip else { return }
        copiedGrade = clip.grade
        message = nil
    }

    /** ⌘V: the copied grade onto the selected clip (which keeps its own source format). */
    func pasteGrade() {
        guard let grade = copiedGrade else { return }
        editSelected { c in
            let source = c.grade.source
            c.grade = grade
            c.grade.source = source
        }
    }

    /** Turns the selected clip by quarter turns (clockwise for positive [by]); a photo's move is dropped (it no longer fits). */
    func rotateSelected(_ by: Int) {
        editSelected { c in
            c.turns = ((c.turns + by) % 4 + 4) % 4
            if by % 2 != 0 { c.motion = nil }
        }
    }

    func flipSelected() { editSelected { $0.flip.toggle() } }

    /** Gives the selected photo a Ken Burns move (a new one each time), or takes it away. */
    func toggleKenBurns() {
        guard let clip = selectedClip, clip.isPhoto, let size = pictureSize(clip) else { return }
        if clip.motion != nil {
            editSelected { $0.motion = nil }
        } else {
            let random = MontagePlanner.rng(UInt32.random(in: 1...UInt32.max))
            let m = MontagePlanner.kenBurns(size.width, size.height, Double(project.width), Double(project.height), random)
            editSelected { $0.motion = m }
        }
    }

    /** Plays a 50/60 fps clip at the sequence's rate: every frame shown, slowed down; its sound is muted. */
    func conformSelected() {
        guard let clip = selectedClip else { return }
        let fps = sourceFps(clip)
        guard fps > Double(project.fps) * 1.2 else { return }
        let speed = Double(project.fps) / fps
        editSelected { $0.speed = speed; $0.volume = 0 }
    }

    func setTransition(_ kind: VideoTransitionKind?) {
        editSelected { c in
            if let kind, kind != .cut {
                c.transition = VideoTransition(kind: kind, duration: c.transition?.duration ?? 0.5)
            } else {
                c.transition = nil
            }
        }
    }

    // MARK: Marks and markers

    func toggleMarker() {
        let t = currentTime
        edit { $0.toggleMarker(at: t) }
    }

    /** Jumps to the next (or previous) marker or clip boundary. */
    func jump(forward: Bool) {
        if let t = project.nextStop(after: currentTime, forward: forward) { seek(to: t) }
    }

    func markIn() {
        let t = currentTime
        edit { p in
            p.rangeIn = t
            if let out = p.rangeOut, out <= t { p.rangeOut = nil }
        }
    }

    func markOut() {
        let t = currentTime
        edit { p in
            p.rangeOut = t
            if let i = p.rangeIn, i >= t { p.rangeIn = nil }
        }
    }

    func clearRange() { edit { $0.rangeIn = nil; $0.rangeOut = nil } }

    // MARK: Sound tracks

    func addSoundPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        panel.message = "Choose sound files: MP3, AAC/M4A, WAV, AIFF, FLAC or ALAC (a video's sound works too)"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { addAudio(url) }
    }

    /** Adds a sound track at the playhead (at 0 for the first one, looped to the end). */
    func addAudio(_ url: URL) {
        Task {
            do {
                let m = try await load(url)
                guard m.audio != nil else {
                    message = "\(url.lastPathComponent) has no sound."
                    return
                }
                let at = project.audio.isEmpty ? 0 : currentTime
                edit { p in
                    var a = VideoAudio(path: url.path)
                    a.start = at
                    a.loop = p.audio.isEmpty
                    p.audio.append(a)
                }
            } catch {
                message = "Cannot open \(url.lastPathComponent): this Mac does not read that format."
            }
        }
    }

    func editAudio(_ id: UUID, _ key: String? = nil, _ change: @escaping (inout VideoAudio) -> Void) {
        guard let i = project.audio.firstIndex(where: { $0.id == id }) else { return }
        edit(key.map { "\($0)-\(id)" }) { change(&$0.audio[i]) }
    }

    func removeAudio(_ id: UUID) { edit { $0.audio.removeAll { $0.id == id } } }

    func soundLength(_ a: VideoAudio) -> Double { media[a.path]?.duration ?? 0 }

    // MARK: Adding media

    func addClipsPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        var types: [UTType] = [.movie, .audio, .image]
        if let raw = UTType(filenameExtension: "rbraw") { types.append(raw) }
        for ext in VideoConverter.foreign { if let t = UTType(filenameExtension: ext) { types.append(t) } }
        panel.allowedContentTypes = types
        panel.message = "Choose clips, photos, RAW takes (take.rbraw) and sound files"
        guard panel.runModal() == .OK else { return }
        addFiles(panel.urls)
    }

    func addMusicPanel() { addSoundPanel() }

    /**
     * Video files, photos and RAW takes become clips at the end of the timeline (RAW takes and foreign formats are
     * converted first); sound-only files become sound tracks.
     */
    func addFiles(_ urls: [URL]) {
        Task {
            var added: [VideoClip] = []
            var first: (width: Double, height: Double, fps: Double)?
            importCancel.set(false)
            defer { busy = nil }
            for url in urls {
                if importCancel.isSet { break }
                if url.pathExtension.lowercased() == "rbraw" {
                    guard let (clip, m) = await importTake(url) else { continue }
                    if first == nil { first = (m.width, m.height, m.fps) }
                    added.append(clip)
                    continue
                }
                if VideoStill.isPhoto(url) {
                    guard let still = VideoStill.load(url) else {
                        message = "Cannot read \(url.lastPathComponent)."
                        continue
                    }
                    stills[url.path] = still
                    if first == nil { first = (still.width, still.height, 0) }
                    added.append(VideoClip(photo: url.path, seconds: 3))
                    continue
                }
                guard let m = await openVideo(url) else { continue }
                if m.video == nil {
                    if m.audio != nil { addAudio(m.url) } else { message = "\(url.lastPathComponent) has no picture or sound." }
                    continue
                }
                if first == nil { first = (m.width, m.height, m.fps) }
                added.append(VideoClip(path: m.url.path, sourceDuration: m.duration))
            }
            guard !added.isEmpty else { return }
            let wasEmpty = project.clips.isEmpty
            edit { p in
                // The first clips set the sequence when Automatic is selected: their picture size (even pixels) and nearest frame rate.
                if wasEmpty, p.automaticSize, let f = first, let size = VideoProject.automaticSize(forPicture: f.width, f.height) {
                    p.width = size.width
                    p.height = size.height
                    if f.fps > 0 { p.fps = VideoProject.frameRates.min { abs(Double($0) - f.fps) < abs(Double($1) - f.fps) } ?? 30 }
                }
                p.clips.append(contentsOf: added)
            }
            if selected == nil { selected = added.first?.id }
        }
    }

    /** Opens a video file, converting it through ffmpeg first when AVFoundation can't show its picture. */
    private func openVideo(_ url: URL) async -> VideoMedia? {
        if !VideoConverter.isForeign(url), let m = try? await load(url) {
            // (`await` can't go on the right of `||`: that side is an autoclosure.)
            guard let track = m.video else { return m }
            let decodable = (try? await track.load(.isDecodable)) ?? false
            if decodable { return m }
        }
        busy = "Converting \(url.lastPathComponent) with ffmpeg…"
        do {
            let proxy = try await VideoConverter.convert(url)
            return try await load(proxy)
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    /** Develops a RawBoy Video take into an Apple Log ProRes file next to it (reused when already there). */
    private func importTake(_ take: URL) async -> (VideoClip, VideoMedia)? {
        let output = RawTakeConverter.outputURL(for: take)
        let fm = FileManager.default
        let made = (try? fm.attributesOfItem(atPath: output.path))?[.modificationDate] as? Date
        let original = (try? fm.attributesOfItem(atPath: take.path))?[.modificationDate] as? Date
        if made == nil || original.map({ made! < $0 }) == true {
            let name = take.deletingLastPathComponent().lastPathComponent
            busy = "Developing \(name)…"
            let cancel = importCancel
            let progress = ProgressBox()
            let ticker = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self?.busy = "Developing \(name): \(Int((progress.value * 100).rounded())) %"
                }
            }
            defer { ticker.cancel() }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try await RawTakeConverter.convert(take, to: output, progress: { progress.value = $0 },
                                                       isCancelled: { cancel.isSet })
                }.value
            } catch is CancellationError {
                return nil
            } catch {
                message = "Cannot develop \(name): \(error.localizedDescription)"
                return nil
            }
        }
        guard let m = try? await load(output) else {
            message = "Cannot open the developed take \(output.lastPathComponent)."
            return nil
        }
        var clip = VideoClip(path: output.path, sourceDuration: m.duration)
        clip.grade.source = .appleLog
        return (clip, m)
    }

    func cancelImport() { importCancel.set(true) }

    /** A progress value a background job writes and the main thread reads. */
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v = 0.0
        var value: Double {
            get { lock.withLock { v } }
            set { lock.withLock { v = newValue } }
        }
    }

    private func load(_ url: URL) async throws -> VideoMedia {
        if let m = media[url.path] { return m }
        let m = try await VideoMedia.load(url)
        media[url.path] = m
        return m
    }

    // MARK: Auto montage

    /**
     * Lays [files] (photos and clips, in name order) out on [music]'s beats (a steady 120 BPM without it) as the web
     * Montage page does, and opens the result as a new, ordinary project.
     */
    func makeMontage(files: [URL], music: URL?, pace: MontagePace, style: MontageStyle, size: VideoFrameSize, fps: Int,
                     seed: UInt32, clipSound: Bool) {
        guard !files.isEmpty, confirmDiscard() else { return }
        showingMontage = false
        Task {
            defer { busy = nil }
            busy = "Reading the photos and clips…"
            var items: [MontageItem] = []
            var paths: [String] = []
            for url in files.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                if VideoStill.isPhoto(url) {
                    guard let still = VideoStill.load(url) else { continue }
                    stills[url.path] = still
                    items.append(MontageItem(kind: .photo, width: still.width, height: still.height))
                    paths.append(url.path)
                } else if let m = await openVideo(url), m.video != nil {
                    items.append(MontageItem(kind: .clip, width: m.width, height: m.height, duration: m.duration))
                    paths.append(m.url.path)
                }
            }
            guard !items.isEmpty else {
                message = "None of those files could be read."
                return
            }
            var grid = MontageBeats.steady(bpm: 120, duration: 3600)
            if let music {
                busy = "Finding the beats in \(music.lastPathComponent)…"
                do {
                    _ = try await load(music)
                    let samples = try await VideoTimeline.monoSamples(music)
                    if samples.count > 44_100 {
                        grid = await Task.detached(priority: .userInitiated) { MontageBeats.detect([samples], sampleRate: 44_100) }.value
                    }
                } catch {
                    message = "Cannot read \(music.lastPathComponent)'s sound; the montage uses a steady 120 BPM."
                }
            }
            let plan = MontagePlanner.plan(items, grid: grid, pace: pace, style: style, width: Double(size.width),
                                           height: Double(size.height), seed: seed)
            let p = MontagePlanner.project(plan, items: items, paths: paths, music: music?.path, fps: fps, clipSound: clipSound)
            rebuildTask?.cancel()
            rebuildTask = nil
            player.replaceCurrentItem(with: nil)
            currentTime = 0
            coalesceKey = nil
            project = p
            projectURL = nil
            selected = nil
            dirty = true
            undoStack.removeAll()
            redoStack.removeAll()
            updateUndoState()
            builtStructure = nil
            built = nil
            scheduleRebuild()
            message = "Montage of \(p.clips.count) shots at \(Int(grid.bpm.rounded())) BPM, \(VideoEditBar.clock(p.duration)). "
                + "Every cut, move and transition can be changed."
        }
    }

    // MARK: Files

    func newProject() {
        guard confirmDiscard() else { return }
        rebuildTask?.cancel()
        rebuildTask = nil
        player.replaceCurrentItem(with: nil)
        currentTime = 0
        coalesceKey = nil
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
            rebuildTask?.cancel()
            rebuildTask = nil
            player.replaceCurrentItem(with: nil)
            currentTime = 0
            coalesceKey = nil
            project = p
            projectURL = url
            selected = p.clips.first?.id
            dirty = false
            undoStack.removeAll()
            redoStack.removeAll()
            updateUndoState()
            built = nil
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

    /**
     * J / K / L: L plays forward, faster with each press (1×, 2×, 4×, 8×); J the same backwards (where the timeline can
     * play backwards; otherwise it steps back a second); K stops.
     */
    func shuttle(_ direction: Int) {
        let rate = player.rate
        if direction == 0 {
            player.pause()
            return
        }
        if direction > 0 {
            player.rate = rate <= 0 ? 1 : min(8, rate * 2)
        } else if player.currentItem?.canPlayReverse == true {
            player.rate = rate >= 0 ? -1 : max(-8, rate * 2)
        } else {
            player.pause()
            seek(to: currentTime - 1)
        }
    }

    /** One frame forward or back. */
    func step(_ frames: Int) {
        player.pause()
        if let item = player.currentItem, item.canStepForward || item.canStepBackward {
            item.step(byCount: frames)
        } else {
            seek(to: currentTime + Double(frames) / Double(max(1, project.fps)))
        }
    }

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

    /** Opens every file the project names that isn't open yet; returns the names that couldn't be. */
    private func openAll() async -> [String] {
        var missing: [String] = []
        for clip in project.clips {
            if clip.isPhoto {
                if stills[clip.path] == nil {
                    if let s = VideoStill.load(URL(fileURLWithPath: clip.path)) { stills[clip.path] = s } else { missing.append(clip.name) }
                }
            } else if media[clip.path] == nil {
                do { _ = try await load(URL(fileURLWithPath: clip.path)) } catch { missing.append(clip.name) }
            }
        }
        for a in project.audio where media[a.path] == nil {
            do { _ = try await load(URL(fileURLWithPath: a.path)) } catch { missing.append(a.name) }
        }
        if project.clips.contains(where: \.isPhoto), filler == nil { filler = await VideoFiller.media() }
        return missing
    }

    private func rebuild() async {
        let missing = await openAll()
        guard !Task.isCancelled else { return }
        if !missing.isEmpty { message = "Missing or unreadable: " + missing.joined(separator: ", ") }
        await preloadLuts()
        guard !Task.isCancelled else { return }
        guard !project.clips.isEmpty else {
            player.replaceCurrentItem(with: nil)
            built = nil
            builtStructure = nil
            return
        }
        let structure = Structure(project)
        if structure == builtStructure, let built, let item = player.currentItem {
            let video = VideoTimeline.videoComposition(project, media: media, stills: stills, trackIDs: built.trackIDs)
            item.videoComposition = video
            self.built = BuiltTimeline(composition: built.composition, videoComposition: video, audioMix: built.audioMix,
                                       videoTracks: built.videoTracks, trackIDs: built.trackIDs,
                                       audioTracks: built.audioTracks, duration: built.duration)
            if player.rate == 0 { await player.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero) }
            return
        }
        do {
            let b = try VideoTimeline.build(project, media: media, stills: stills, filler: filler)
            let at = min(player.currentTime(), b.duration)
            let item = AVPlayerItem(asset: b.composition)
            item.videoComposition = b.videoComposition
            item.audioMix = b.audioMix
            item.audioTimePitchAlgorithm = .spectral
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

    // MARK: Frame grab

    /** Saves the frame under the playhead, graded, as TIFF, PNG or JPEG. */
    func grabFrame() {
        guard let built, let video = built.videoComposition else { return }
        player.pause()
        let t = currentTime
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.tiff, .png, .jpeg]
        let stamp = VideoEditBar.clock(t).replacingOccurrences(of: ":", with: "m").replacingOccurrences(of: ".", with: "s")
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "Frame") + " \(stamp).tiff"
        if let first = project.clips.first { panel.directoryURL = URL(fileURLWithPath: first.path).deletingLastPathComponent() }
        panel.message = "Saves the frame under the playhead, graded, at the sequence size"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = video
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = false
        Task {
            do {
                let (image, _) = try await generator.image(at: VideoTimeline.time(t))
                let ext = url.pathExtension.lowercased()
                let type: UTType = ext == "png" ? .png : (ext == "jpg" || ext == "jpeg") ? .jpeg : .tiff
                guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
                    throw VideoGradeRenderer.Failure(message: "Cannot write \(url.lastPathComponent)")
                }
                CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
                guard CGImageDestinationFinalize(dest) else { throw VideoGradeRenderer.Failure(message: "Cannot write \(url.lastPathComponent)") }
                lastExport = url
                message = "Saved \(url.lastPathComponent)."
            } catch {
                message = "Cannot grab the frame: \(error.localizedDescription)"
            }
        }
    }

    // MARK: Export

    func applyPreset(_ preset: VideoExportPreset) { exportSettings = preset.settings }

    /** Keeps the sheet's settings under [name] (replacing a preset of that name). */
    func savePreset(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        userPresets.removeAll { $0.name == trimmed }
        userPresets.append(VideoExportPreset(name: trimmed, settings: exportSettings))
        storePresets()
    }

    func deletePreset(_ preset: VideoExportPreset) {
        userPresets.removeAll { $0.name == preset.name }
        storePresets()
    }

    private func storePresets() {
        if let data = try? JSONEncoder().encode(userPresets) { UserDefaults.standard.set(data, forKey: Self.presetsKey) }
    }

    /**
     * Asks where to write the file, then adds the timeline (its In-Out range, or all of it) to the export queue with
     * [exportSettings]. Edits made afterwards don't change a queued export.
     */
    func export() {
        guard !project.clips.isEmpty else { return }
        let panel = NSSavePanel()
        let ext = exportSettings.codec.fileExtension
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .movie]
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "RawBoy video") + "." + ext
        if let first = project.clips.first { panel.directoryURL = URL(fileURLWithPath: first.path).deletingLastPathComponent() }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        jobs.removeAll { !$0.isActive && $0.url == url }
        jobs.append(VideoExportJob(url: url, project: project, settings: exportSettings, media: media, stills: stills,
                                   filler: filler))
        player.pause()
        runQueue()
    }

    private func runQueue() {
        guard !queueRunning, let job = jobs.first(where: { $0.state == .waiting }) else { return }
        queueRunning = true
        Task {
            await run(job)
            queueRunning = false
            runQueue()
        }
    }

    private func setState(_ id: UUID, _ state: VideoExportJob.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        // A cancelled job stays cancelled.
        if jobs[i].state == .cancelled, state != .cancelled { return }
        jobs[i].state = state
    }

    private func run(_ job: VideoExportJob) async {
        let id = job.id
        setState(id, .running(progress: 0, pass: 1))
        let exporter = VideoExporter()
        self.exporter = exporter
        defer { self.exporter = nil }
        let report: @Sendable (Double, Int) -> Void = { p, pass in
            Task { @MainActor [weak self] in
                guard let self, let j = self.jobs.first(where: { $0.id == id }), case .running = j.state else { return }
                self.setState(id, .running(progress: p, pass: pass))
            }
        }
        do {
            // A timeline of its own: the player keeps its composition.
            let timeline = try VideoTimeline.build(job.project, media: job.media, stills: job.stills, filler: job.filler)
            let r = job.project.exportRange
            let end = min(r.end, timeline.duration.seconds)
            let range = CMTimeRange(start: VideoTimeline.time(r.start), end: VideoTimeline.time(end))
            var result = try await exporter.export(timeline, project: job.project, settings: job.settings, range: range,
                                                   to: job.url, onProgress: report)
            var passes = "\(result.passes) pass\(result.passes == 1 ? "" : "es")"
            // A size target the encoder could do in one pass only: RawBoy's own second pass corrects the bitrate.
            let s = job.settings
            if s.multiPass, s.codec.hasRateControl, s.rateMode == .fileSize, result.passes <= 1 {
                let duration = range.duration.seconds
                let target = s.targetMB * 1_000_000
                if let first = VideoExportMath.videoBitrate(s, duration: duration), target > 0,
                   abs(Double(result.bytes) - target) / target > 0.04 {
                    let corrected = VideoExportMath.correctedBitrate(previous: first, actualBytes: Double(result.bytes),
                                                                     targetBytes: target, duration: duration,
                                                                     audioBitsPerSecond: s.audioBitsPerSecond)
                    let again = try VideoTimeline.build(job.project, media: job.media, stills: job.stills, filler: job.filler)
                    let second: @Sendable (Double, Int) -> Void = { p, _ in report(p, 2) }
                    result = try await exporter.export(again, project: job.project, settings: s, range: range,
                                                       bitrate: corrected, to: job.url, onProgress: second)
                    passes = "2 passes"
                }
            }
            let mb = Double(result.bytes) / 1_000_000
            setState(id, .done(String(format: "%.1f MB", mb) + ", " + passes))
            lastExport = job.url
        } catch is CancellationError {
            setState(id, .cancelled)
        } catch {
            setState(id, .failed(error.localizedDescription))
        }
    }

    /** Stops the running export and drops the waiting ones. */
    func cancelExport() {
        for i in jobs.indices where jobs[i].isActive { jobs[i].state = .cancelled }
        exporter?.cancel()
    }

    func clearFinishedJobs() { jobs.removeAll { !$0.isActive } }

    func showLastExportInFinder() {
        if let url = lastExport { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
}
