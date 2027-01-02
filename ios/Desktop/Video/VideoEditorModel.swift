import AppKit
import AVFoundation
import Combine
import ImageIO
import RawBoyEngine
import SwiftUI
import UniformTypeIdentifiers

/** A long job in the corner of the preview: what it is doing, how far it is, and its Cancel. */
struct VideoTaskLine: Identifiable {
    let id = UUID()
    /** Changes as the job goes on; the line stays the same one, or nobody could take it away at the end. */
    var name: String
    let work: VideoWork
    var progress = 0.0
    /** Another job has the turn; this one hasn't started. */
    var waiting = false
}

/** The playhead, apart from the rest of the model: it moves 20 times a second, and only what shows it needs to follow. */
@MainActor
final class VideoClock: ObservableObject {
    @Published var time: Double = 0
}

/** A frame shown over the preview while an edge is dragged. */
struct VideoPeek {
    let image: CGImage
    let note: String
}

/** What a click on the preview is for, when it isn't framing or picking things. */
enum VideoPick: Equatable {
    /** The person or thing the frame should follow. */
    case follow
    /** What to cover. */
    case cover(VideoCoverKind)
}

/** Visible line shown in the Video window while Claude is working or after the user clicked Stop. */
enum VideoAssistantStatus: Equatable, Sendable {
    /** A client call or background job is active (e.g. "Claude: cutting 14 pauses"). */
    case working(String)
    /** The user clicked Stop: jobs were cancelled and further calls are refused until allowed again. */
    case stopped
}

/** One non-modal folder access request shown in the Video window when Claude asks for an unapproved folder. */
struct VideoFolderRequest: Identifiable, Equatable, Sendable {
    let id: UUID
    let folderPath: String
    let folderName: String
    let parentName: String

    var promptText: String {
        "Claude asks to use the folder \u{201C}\(folderName)\u{201D} (in \(parentName))"
    }
}

/** A file that could not be imported into the video project, with why. */
struct VideoImportProblem: Equatable, Sendable {
    let path: String
    let message: String
}

/** Media loaded off `@MainActor` ready to be inserted into a `VideoProject` in one undo step. */
struct VideoImportBatch: Sendable {
    var clips: [VideoClip] = []
    var sounds: [VideoAudio] = []
    var problems: [VideoImportProblem] = []
    var media: [String: VideoMedia] = [:]
    var stills: [String: VideoStill] = [:]
    var firstSize: (width: Double, height: Double, fps: Double)?
}

/** Result of building a montage off `@MainActor` without touching the live model's `material`. */
struct VideoMontageBuilt: Sendable {
    var project: VideoProject
    var bpm: Double
    var beatGrid: BeatGrid?
    var musicFallbackMessage: String?
    var media: [String: VideoMedia] = [:]
    var stills: [String: VideoStill] = [:]
    var problems: [VideoImportProblem] = []
}

/** Failure while building a montage (e.g. no readable files or unreadable music in strict mode). */
struct VideoMontageFailure: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/** Target clip or footage overlay opened in the "Check for Claude" sheet. */
struct VideoClaudeCheckTarget: Identifiable, Equatable, Sendable {
    let id = UUID()
    let clipID: UUID
    let isOverlay: Bool
    let versionID: UUID?
}

/** Confirmation state for "Mark Every Clip…" in the current version. */
struct VideoClaudeMarkAllPrompt: Identifiable, Equatable, Sendable {
    /** A clip the question is about, with the check it would get: exactly what was there when the question was asked. */
    struct Candidate: Equatable, Sendable {
        let clipID: UUID
        let name: String
        let check: VideoClaudeCheck
    }

    struct Skipped: Equatable, Sendable {
        let name: String
        let reason: String
    }

    let id = UUID()
    let versionID: UUID?
    let versionName: String
    let candidates: [Candidate]
    let skipped: [Skipped]

    var uncheckedCount: Int { candidates.count }
}

/**
 * Video mode's state (RawBoy Desktop, ⌘4): the open `.rbvideo` project, the selection, the player that previews the
 * timeline through the grade compositor, undo, imports (photos, RAW takes, other formats) and the auto montage. Every
 * change goes through [edit] (or [drag] while the mouse is down), which keeps undo, autosaves and rebuilds the preview: a
 * change of clips, trims, speed, transitions or sound rebuilds the composition; a grade, framing, title or fade change only
 * swaps the video composition, so sliders stay quick. [project] is the whole edit, [shown] what the version on screen
 * makes of it. Its other parts: VideoEditing.swift (the timeline's operations), VideoStudio.swift (finding and making
 * things from the clips), VideoSaving.swift (files, autosave, moved files), VideoExporting.swift (the queue).
 */
@MainActor
final class VideoEditorModel: ObservableObject {
    /** The whole edit. Change it through [edit] or [drag] only. */
    @Published var project = VideoProject() {
        didSet { refreshShown() }
    }
    /** The edit as the version on screen shows it (the edit itself when none is). */
    @Published private(set) var shown = VideoProject()
    /** The version on screen, nil for the edit's own frame. */
    @Published var versionID: UUID? {
        didSet {
            guard versionID != oldValue else { return }
            refreshShown()
            scheduleRebuild()
        }
    }
    /** The selected clip, title, picture above or sound: the one the side panel shows. */
    @Published var selected: UUID? {
        didSet {
            if !also.isEmpty { also = [] }
            if selected != nil, wholeVideo { wholeVideo = false }
            guard selected != oldValue else { return }
            picking = nil
            if typingTitle != nil, typingTitle != selected { typingTitle = nil }
        }
    }
    /** More of the timeline selected beside [selected] (⇧- or ⌘-click); a change of [selected] ends it. */
    @Published var also: Set<UUID> = []
    /** The side panel shows the whole video's settings though something is selected. */
    @Published var wholeVideo = false
    /** The part of a clip's settings the side panel shows. */
    @Published var clipTab = VideoClipTab.look {
        didSet { store.set(clipTab.rawValue, forKey: "desktop.video.clipTab") }
    }
    /** A section of the side panel to go to, by its title. */
    @Published var panelSection: String?
    /** The captions' text is open in the side panel. */
    @Published var captionsListed = false
    /** The caption (by its start) whose text is to be typed next. */
    @Published var captionWanted: Double?
    @Published var projectURL: URL?
    @Published var dirty = false
    let clock = VideoClock()
    @Published var message: String?
    @Published var saveFailure: VideoSaveFailure?
    /** The file the last save failed for, until one succeeds. */
    var unsaved: URL?
    @Published var exportSettings: VideoExportSettings {
        didSet { if let data = try? JSONEncoder().encode(exportSettings) { store.set(data, forKey: Self.exportKey) } }
    }
    @Published var userPresets: [VideoExportPreset] = []
    @Published var showingExport = false
    @Published var showingMontage = false
    @Published var showingPaste = false
    /** The "?" sheet. */
    @Published var showingHelp = false
    /** Sheet for inspecting a single clip or overlay before marking it "OK for Claude". */
    @Published var claudeCheckTarget: VideoClaudeCheckTarget?
    /** Confirmation dialog for "Mark Every Clip…". */
    @Published var claudeMarkAllPrompt: VideoClaudeMarkAllPrompt?
    /** Cached file stamps (`path -> size + modNanos`), always read off `@MainActor`, for UI OK-for-Claude state. */
    @Published private(set) var fileStamps: [String: VideoFileStamp] = [:]
    /** Whether Settings › Claude › Pictures allows marked clips (drives the timeline sign). */
    @Published private(set) var picturesAllowedForClaude = false
    @Published var jobs: [VideoExportJob] = []
    @Published var lastExport: URL?
    /**
     * The user's own imports and montages under way: each has its own line and Cancel, and `name` is what it says now
     * ("Developing VID_… 40 %").
     */
    @Published var imports: [VideoTaskLine] = []
    /** What the import that works says (else the first queued one); nil when the user imports nothing. */
    var busy: String? { (imports.first { !$0.waiting } ?? imports.first)?.name }
    /** Long jobs running beside the editing. */
    @Published var works: [VideoTaskLine] = []
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /** Optional label of the newest undo / redo step (e.g. "Claude: cut 14 pauses") for the Edit menu. */
    @Published private(set) var undoLabel: String?
    @Published private(set) var redoLabel: String?
    /** True when the newest undo step was made by the MCP assistant (so `video_undo` may undo it). */
    @Published private(set) var canUndoAssistant = false
    /** Visible activity / Stop banner for the Video window, driven by `AssistantBridge`. */
    @Published var assistantStatus: VideoAssistantStatus?
    /** Non-modal folder approval prompts shown in the Video window, driven by `AssistantBridge`. */
    @Published var assistantFolderRequests: [VideoFolderRequest] = []
    var onStopAssistant: (() -> Void)?
    var onAllowAssistant: (() -> Void)?
    var onAnswerFolderRequest: ((UUID, Bool) -> Void)?
    /** Increments on user/project edits (`edit`, `endDrag`, `undo`, `redo`, `use`), never on background `learn`. */
    @Published private(set) var revision = 0
    /** Changes whenever `use(_:url:dirty:)` opens a different project so background jobs never write into another project. */
    private(set) var projectToken = UUID()
    /** Notified when `use(_:url:dirty:)` replaces the open project. */
    var onProjectReplaced: (() -> Void)?
    /** Awaited before each export, so that a model kept in memory is gone first, and called when the last one is over. */
    var beforeExport: (() async -> Void)?
    var afterExports: (() -> Void)?
    /** The clip ⌘C copied, whose settings ⌘V and ⌥⌘V give to other clips. */
    @Published var copiedClip: VideoClip?
    /** Waiting for a click or a box on the preview. */
    @Published var picking: VideoPick?
    /** The look a new cover gets: the one last chosen. */
    var coverKind: VideoCoverKind {
        get { store.string(forKey: "desktop.video.coverKind").flatMap(VideoCoverKind.init) ?? .blur }
        set { store.set(newValue.rawValue, forKey: "desktop.video.coverKind") }
    }
    /** People and faces outlined while picking. */
    @Published var found: [VideoFinder.Found] = []
    /** The clip's whole graded picture, shown while picking: the frame may crop the very person to pick. */
    @Published var pickPicture: CGImage?
    /** The frame at the edge being dragged, shown over the preview meanwhile. */
    @Published var peek: VideoPeek?
    /** Zooms the timeline by a factor, or shows all of it (nil); set by the timeline. */
    var timelineZoom: (Double?) -> Void = { _ in }
    /** Whether dragged edges stick to cuts, markers and the playhead. */
    @Published var snapping = true
    /** The site whose own buttons and captions are outlined over the preview. */
    @Published var safeAreaOf: String?
    /** The preview is covered by a title being typed. */
    @Published var typingTitle: UUID?
    @Published var scopesShown = false {
        didSet {
            aids.tap = scopesShown ? VideoScopeTap() : nil
        }
    }
    /** What only the preview shows (divider, clipping, scopes). */
    @Published var aids = VideoPreviewAids() {
        didSet { if aids != oldValue { scheduleRebuild() } }
    }
    /** Files the project names that aren't where they were. */
    @Published var missing: [String] = []
    /** An unsaved video from a run that ended without saving it. */
    @Published var recovery: VideoRecovery?
    /** The microphone is recording a voice-over that starts at this time. */
    @Published var recordingFrom: Double?

    /** Writes captions from speech; set by the app (it brings its own speech model). */
    var captioner: VideoCaptioning?
    /** Makes music from a description; set by the app (it brings its own model), so nil means the command isn't there. */
    var musicMaker: VideoMusicMaking?
    /** The model's files and where they are kept. */
    var musicModel = VideoMusicModel.standard
    var musicFolder = VideoMusicModel.folder
    /** The second model, ACE-Step: nil means Generate Music offers no choice. */
    var aceMaker: VideoMusicMaking?
    var aceModel = VideoMusicModel.aceStep
    var aceFolder = VideoMusicModel.aceStepFolder
    @Published var showingMusic = false
    /** What Generate Music holds: the form, the job and the take being listened to. */
    @Published var music = VideoMusicState()
    let thumbs = VideoThumbs()
    let recorder = VideoRecorder()
    let fullScreen = VideoFullScreen()
    let store: UserDefaults
    let player = AVPlayer()
    /** Bundled and the user's LUTs, for a clip's look. */
    private(set) lazy var looks: [LutEntry] = {
        let library = LutRepository.library()
        return library.bundled + library.user
    }()
    /** Film stocks, for a clip's film grade. */
    private(set) lazy var filmStocks: [FilmStock] = (try? FilmStocks.all()) ?? []

    static let exportKey = "desktop.video.export"
    static let presetsKey = "desktop.video.presets"
    /** What is known about the project's files. */
    var material = VideoMaterial()
    /** Beats of each sound file, for snapping. */
    var beats: [String: [Double]] = [:]
    /** Full beat grids of each sound file (tempo, beats, downbeat), for aligning cuts to the beat. */
    var beatGrids: [String: BeatGrid] = [:]
    /** Files being looked into for speech, beats or movement, so none is twice. */
    var lookingInto = Set<String>()
    /** The copies with frames in between that are being made, by clip. */
    var betweenJobs: [UUID: VideoBetweenJob] = [:]
    /** The files of such copies made since the app started. */
    var betweenMade = Set<String>()
    /** What is missing in the files looked through for it, by path, and in the others going by their frames' times alone. */
    @Published var drops: [String: VideoDrops] = [:]
    @Published var gaps: [String: VideoDrops] = [:]
    /** The files with frames for what is missing that are being made, by path. */
    var patchJobs: [String: VideoWork] = [:]
    /** The jobs that make such frames, in the order they were asked for: the first one runs, the others wait. */
    @Published var frameQueue: [VideoWork] = []
    /** The free bytes where such a copy goes: replaced in tests. */
    var freeSpace: (URL) -> Int64? = VideoRetime.freeSpace
    /** The copies already said not to fit, so that it isn't said again after every edit: by clip, and the patches by path. */
    var noRoomBetween: [UUID: String] = [:]
    var noRoomPatches = Set<String>()
    /** Auto Cover is looking through a clip. */
    var coveringByItself = false
    /** The background Auto Cover search currently running, and any cancelled only because settings changed. */
    var autoCoverWork: VideoWork?
    var supersededCoverWorks = Set<ObjectIdentifier>()
    /** What it found, by clip file and stretch, so that undoing something doesn't have it look again; and the searches going on. */
    var coverFinds: [String: VideoCoverFinds] = [:]
    var coverSearches = Set<String>()
    /** Looks through a clip in place of [find]: for tests. */
    var faceFinder: @Sendable (VideoMedia, Double, Double, VideoFaces?, VideoWork) throws -> VideoFaces = {
        try VideoFaceFinder.analyse($0, from: $1, to: $2, known: $3, work: $4)
    }
    var subjectFollower: @Sendable (VideoMedia, VideoClip, Double, VideoWork) throws -> (subject: VideoFinder.Subject, track: VideoTrack)? = {
        try VideoFinder.followSubject(in: $0, clip: $1, at: $2, work: $3)
    }
    var coverFinder: ((VideoClip, Set<VideoBodyPart>) async throws -> VideoCoverFinds)?
    /** Optional test hook that also sees the detection level; falls back to [coverFinder]. */
    var coverFinderWithDetection: ((VideoClip, Set<VideoBodyPart>, VideoCoverDetection) async throws -> VideoCoverFinds)?
    /** The files it couldn't look through, and why. */
    @Published var coverTrouble: [String: String] = [:]
    private(set) var built: BuiltTimeline?
    private var builtStructure: Structure?
    private struct UndoMeta {
        var label: String?
        var byAssistant: Bool
    }
    private var undoStack: [VideoProject] = []
    private var redoStack: [VideoProject] = []
    private var undoMeta: [UndoMeta] = []
    private var redoMeta: [UndoMeta] = []
    private var coalesceKey: String?
    private var coalesceAt = Date.distantPast
    private var dragBase: VideoProject?
    private var rebuildWanted = false
    private var keptCaptions: (of: VideoProject, captions: [VideoCaption])?
    private var rebuilding = false
    /** The player still holds an older composition, so its clock isn't the edit's until [rebuild] puts the new one in place. */
    private var replacing = false
    var saveTask: Task<Void, Never>?
    var peekTask: Task<Void, Never>?
    /** The playhead stands on an edge being dragged; the player doesn't. */
    var onEdge = false
    /** The place whose frame is made next. */
    var peekWanted: (project: VideoProject, time: Double, note: String)?
    /** Takes [peek] away once the player shows the same. */
    var peekEnd: Task<Void, Never>?
    let recoveryFile: URL
    var exporter: VideoExporter?
    /** What an export has made before it can start (frames in between); cancelled with it. */
    var exportWork: VideoWork?
    /** The job currently running in `run(_:)`, for single-job cancellation. */
    var runningJobID: UUID?
    /** The export whose finished file is being given its name. */
    var finishingJobID: UUID?
    /** Per-job state observers for client exports (cleared when each job finishes). */
    var exportObservers: [UUID: @MainActor (VideoExportJob) -> Void] = [:]
    /** Paths reserved by in-flight client extra writes (chapters, captions, covers) so concurrent jobs never collide. */
    var reservedExportPaths = Set<String>()
    var queueRunning = false
    /** The jobs that have or want the turn, in the order they asked: only the first one works (see `takeTurn`). */
    var jobLine: [UUID] = []
    /** The export that has made what it needs and waits for the turn to be written. */
    @Published var exportWaiting: UUID?
    private var timeObserver: Any?
    private var defaultsObserver: AnyCancellable?
    private var stampRefreshTask: Task<Void, Never>?
    /** What forces a new composition (as opposed to a new video composition only): the project without what is only drawn. */
    private struct Structure: Equatable {
        let project: VideoProject
        let talking: [[Double]]
        init(_ shown: VideoProject) {
            var p = shown.playing
            talking = p.audio.contains { $0.duck < 1 } ? p.talking.map { [$0.0, $0.1] } : []
            func plain(_ c: inout VideoClip) {
                c.grade = VideoGrade()
                c.crop = .full
                c.fill = .crop
                c.motion = nil
                c.follow = nil
                c.followOn = false
                c.covers = []
                c.searched = nil
                c.stabilise = false
                c.retouch = 0
                c.denoise = VideoClipDenoise()
                c.turns = 0
                c.flip = false
                c.conformed = false
            }
            for i in p.clips.indices { plain(&p.clips[i]) }
            p.overlays.removeAll { $0.light != nil }
            for i in p.overlays.indices {
                plain(&p.overlays[i].clip)
                p.overlays[i].place = VideoPlace()
                p.overlays[i].opacity = 1
                p.overlays[i].blend = .normal
            }
            var bare = VideoProject()
            bare.fps = p.fps
            bare.clips = p.clips
            bare.audio = p.audio
            bare.overlays = p.overlays
            project = bare
        }
    }

    /** [store] and [recovery] are the app's own unless a test brings others. */
    init(store: UserDefaults = .standard, recovery folder: URL = VideoRecovery.folder) {
        self.store = store
        recoveryFile = folder.appendingPathComponent("\(UUID().uuidString).json")
        if let data = store.data(forKey: Self.exportKey), let s = try? JSONDecoder().decode(VideoExportSettings.self, from: data) {
            exportSettings = s
        } else {
            exportSettings = VideoExportSettings()
        }
        if let data = store.data(forKey: Self.presetsKey), let p = try? JSONDecoder().decode([VideoExportPreset].self, from: data) {
            userPresets = p
        }
        clipTab = store.string(forKey: "desktop.video.clipTab").flatMap(VideoClipTab.init) ?? .look
        picturesAllowedForClaude = AssistantPreferences.picturesAllowed(in: store)
        defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let allowed = AssistantPreferences.picturesAllowed(in: self.store)
                if allowed != self.picturesAllowedForClaude { self.picturesAllowedForClaude = allowed }
            }
        recovery = VideoRecovery.newest(in: folder)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                // While an edge is dragged or a new composition is on the way, the player stands on the old timeline.
                guard let self, !self.onEdge, !self.replacing, t.isValid, t.seconds.isFinite else { return }
                // A new timeline starts at 0 before it is taken to the playhead.
                guard self.player.rate != 0 || (!self.rebuilding && abs(t.seconds - self.clock.time) > 0.5) else { return }
                self.clock.time = min(t.seconds, max(self.shown.duration, 0))
            }
        }
    }

    private func refreshShown() {
        if let v = versionID, !project.versions.contains(where: { $0.id == v }) {
            versionID = nil
            return
        }
        let next = project.applied(versionID)
        if next != shown { shown = next }
    }

    // MARK: Reading the project

    var title: String {
        let name = projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled video"
        return dirty ? name + " (edited)" : name
    }

    /** The playhead, seconds on the timeline. */
    var currentTime: Double { clock.time }
    /** The version on screen. */
    var version: VideoVersion? { project.versions.first { $0.id == versionID } }

    var selectedIndex: Int? { selected.flatMap { id in shown.clips.firstIndex { $0.id == id } } }
    /** The selected clip as the version on screen shows it. */
    var selectedClip: VideoClip? { selectedIndex.map { shown.clips[$0] } }
    var selectedTitle: VideoTitle? { selected.flatMap { id in shown.titles.first { $0.id == id } } }
    var selectedOverlay: VideoOverlay? { selected.flatMap { id in shown.overlays.first { $0.id == id } } }
    var selectedSound: VideoAudio? { selected.flatMap { id in shown.audio.first { $0.id == id } } }
    /** The captions as the version on screen has them. */
    var captions: [VideoCaption] {
        if let c = keptCaptions, c.of == shown { return c.captions }
        let all = shown.transcripts.isEmpty ? [] : VideoCaptions.of(shown)
        keptCaptions = (shown, all)
        return all
    }

    /** The clip under the playhead. */
    var clipAtPlayhead: VideoClip? { shown.duration > 0 ? shown.locate(currentTime).map { shown.clips[$0.index] } : nil }
    /** Where a time of the version on screen is in the whole edit. */
    func editTime(_ t: Double) -> Double { versionID == nil ? t : project.moved(t, from: shown) }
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
        return VideoSourceFormat.guess(fileName: clip.name, transfer: material.media[clip.path]?.transfer)
    }

    /** The upright picture size of a clip's file (after its own turns), once opened. */
    func pictureSize(_ clip: VideoClip) -> (width: Double, height: Double)? {
        VideoTimeline.pictureSize(clip, media: material.media, stills: material.stills).map { ($0.0, $0.1) }
    }

    /** A clip file's own frame rate (0 for photos and unknown). */
    func sourceFps(_ clip: VideoClip) -> Double { clip.isPhoto ? 0 : material.media[clip.path]?.fps ?? 0 }

    /** This Mac's random identifier (stored in `store`), used to scope "OK for Claude" checks to this Mac. */
    var macID: String { VideoClaudeMacID.current(in: store) }

    /** Refreshes `picturesAllowedForClaude` from `store` immediately (useful in tests and Settings changes). */
    func syncClaudePicturesPreference() {
        let allowed = AssistantPreferences.picturesAllowed(in: store)
        if allowed != picturesAllowedForClaude { picturesAllowedForClaude = allowed }
    }

    /**
     * Reads size and exact modification timestamp for [paths] (or all project source paths) off `@MainActor`
     * and updates `fileStamps`. Missing or offline files are removed from `fileStamps`.
     */
    func refreshFileStamps(for paths: [String]? = nil) {
        let full = (paths == nil)
        let targetPaths = Array(Set((paths ?? project.sourcePaths).filter { !$0.isEmpty }))
        let token = projectToken
        if full { stampRefreshTask?.cancel() }
        let task = Task { [weak self] in
            let read: [String: VideoFileStamp?] = await Task.detached(priority: .utility) {
                var out: [String: VideoFileStamp?] = [:]
                for path in targetPaths {
                    if Task.isCancelled { return out }
                    out[path] = VideoFileStamp.read(atPath: path)
                }
                return out
            }.value
            guard !Task.isCancelled, let self, self.projectToken == token else { return }
            if full {
                var next: [String: VideoFileStamp] = [:]
                for (path, stamp) in read {
                    if let stamp { next[path] = stamp }
                }
                if next != self.fileStamps { self.fileStamps = next }
            } else {
                var next = self.fileStamps
                for (path, stamp) in read {
                    if let stamp { next[path] = stamp } else { next.removeValue(forKey: path) }
                }
                if next != self.fileStamps { self.fileStamps = next }
            }
        }
        if full { stampRefreshTask = task }
    }

    /** Updates one cached file stamp on `@MainActor` after an off-main read (never performs disk I/O). */
    func updateFileStamp(_ stamp: VideoFileStamp?, for path: String) {
        if let stamp {
            if fileStamps[path] != stamp { fileStamps[path] = stamp }
        } else {
            fileStamps.removeValue(forKey: path)
        }
    }

    /** True iff [clip] is marked OK for Claude in [versionID] using cached file stamps (no disk I/O on main actor). */
    func isClipOKForClaude(_ clip: VideoClip, in versionID: UUID?, isOverlay: Bool = false) -> Bool {
        project.isOKForClaude(clip, in: versionID, stamp: fileStamps[clip.path], macID: macID, isOverlay: isOverlay)
    }

    /** Records one user-confirmed "OK for Claude" check (no undo step, marks project unsaved so it saves). */
    func addClaudeCheck(_ check: VideoClaudeCheck) {
        var next = project
        next.addClaudeCheck(check)
        guard next.checked != project.checked else { return }
        project = next
        dirty = true
        scheduleSave()
    }

    /**
     * Takes back "OK for Claude" for [clip] in [versionID]: removes every check of its footage in that version.
     * Not an undo step (undo does not bring it back); marks the project unsaved so it saves.
     */
    func revokeClaudeChecks(for clip: VideoClip, in versionID: UUID?, isOverlay: Bool = false) {
        var next = project
        let removed = next.revokeClaudeChecks(for: clip, in: versionID, macID: macID, isOverlay: isOverlay)
        guard removed > 0 else { return }
        project = next
        dirty = true
        scheduleSave()
    }

    /** Prepares the confirmation prompt for "Mark Every Clip…" in the version on screen (reads stamps off-main). */
    func prepareMarkAllClaudeChecks() {
        let vID = versionID
        let vName = versionName(vID)
        let snapshot = project
        let applied = snapshot.applied(vID)
        let trouble = coverTrouble
        let currentMac = macID
        let token = projectToken
        let visibleClips: [(clip: VideoClip, isOverlay: Bool)] =
            applied.clips.filter { !$0.hidden }.map { ($0, false) }
            + applied.overlays.filter { !$0.hidden && $0.light == nil }.map { ($0.clip, true) }
        let paths = Array(Set(visibleClips.map(\.clip.path).filter { !$0.isEmpty }))
        Task { [weak self] in
            let stamps: [String: VideoFileStamp?] = await Task.detached(priority: .userInitiated) {
                var out: [String: VideoFileStamp?] = [:]
                for path in paths { out[path] = VideoFileStamp.read(atPath: path) }
                return out
            }.value
            guard let self, self.projectToken == token, self.versionID == vID else { return }
            for (path, stamp) in stamps { self.updateFileStamp(stamp, for: path) }
            var candidates: [VideoClaudeMarkAllPrompt.Candidate] = []
            var skipped: [VideoClaudeMarkAllPrompt.Skipped] = []
            var seenSkipped = Set<String>()
            for item in visibleClips {
                let stamp = stamps[item.clip.path] ?? nil
                if let reason = VideoClaudeCheck.ineligibilityReason(
                    for: item.clip, in: snapshot, versionID: vID, coverTrouble: trouble, stamp: stamp
                ) {
                    if seenSkipped.insert(item.clip.name).inserted {
                        skipped.append(.init(name: item.clip.name, reason: reason))
                    }
                    continue
                }
                guard let stamp,
                      !snapshot.isOKForClaude(item.clip, in: vID, stamp: stamp, macID: currentMac, isOverlay: item.isOverlay)
                else { continue }
                candidates.append(.init(clipID: item.clip.id, name: item.clip.name, check: VideoClaudeCheck.make(
                    for: item.clip, in: snapshot, versionID: vID, isOverlay: item.isOverlay, stamp: stamp, macID: currentMac
                )))
            }
            if candidates.isEmpty && skipped.isEmpty {
                self.message = "Every visible clip in \(vName) is already marked OK for Claude."
                return
            }
            if candidates.isEmpty {
                let names = skipped.prefix(40).map { "\($0.name) (\($0.reason))" }.joined(separator: "; ")
                let extra = skipped.count > 40 ? " (+\(skipped.count - 40) more)" : ""
                self.message = "No clips could be marked in \(vName): \(names)\(extra)"
                return
            }
            self.claudeMarkAllPrompt = VideoClaudeMarkAllPrompt(
                versionID: vID,
                versionName: vName,
                candidates: candidates,
                skipped: skipped
            )
        }
    }

    /**
     * Marks the clips [prompt] asked about, once the owner said yes. Only those, and only while each is still as it was when
     * the question was asked: Claude or a background job may have changed the project behind the question.
     */
    func confirmMarkAllClaudeChecks(_ prompt: VideoClaudeMarkAllPrompt) {
        claudeMarkAllPrompt = nil
        let token = projectToken
        let paths = Array(Set(prompt.candidates.map(\.check.path)))
        Task { [weak self] in
            let stamps: [String: VideoFileStamp?] = await Task.detached(priority: .userInitiated) {
                var out: [String: VideoFileStamp?] = [:]
                for path in paths { out[path] = VideoFileStamp.read(atPath: path) }
                return out
            }.value
            guard let self, self.projectToken == token else { return }
            for (path, stamp) in stamps { self.updateFileStamp(stamp, for: path) }
            let live = self.project
            let applied = live.applied(prompt.versionID)
            var next = live
            var changed: [String] = []
            for candidate in prompt.candidates {
                let check = candidate.check
                let stamp = stamps[check.path] ?? nil
                let clip = check.isOverlay
                    ? applied.overlays.first { $0.light == nil && $0.clip.id == candidate.clipID }?.clip
                    : applied.clips.first { $0.id == candidate.clipID }
                guard let clip,
                      VideoClaudeCheck.ineligibilityReason(
                          for: clip, in: live, versionID: prompt.versionID, coverTrouble: self.coverTrouble, stamp: stamp
                      ) == nil,
                      check.matches(clip: clip, in: live, versionID: prompt.versionID, stamp: stamp, macID: self.macID, isOverlay: check.isOverlay)
                else {
                    if !changed.contains(candidate.name) { changed.append(candidate.name) }
                    continue
                }
                next.addClaudeCheck(check)
            }
            if next.checked != live.checked {
                self.project = next
                self.dirty = true
                self.scheduleSave()
            }
            if !changed.isEmpty {
                let extra = changed.count > 40 ? " (+\(changed.count - 40) more)" : ""
                self.message = "Not marked, because they changed meanwhile: \(changed.prefix(40).joined(separator: ", "))\(extra)"
            }
        }
    }

    // MARK: Editing

    /**
     * Applies [change] as one undo step. Changes with the same [key] within 1.5 s (one slider drag) merge into one step.
     * Pass [carry] false when [change] has already carried items itself. [label] names the step in the Edit menu when set;
     * [byAssistant] marks whether the step belongs to the MCP assistant (only its own newest step may be undone via `video_undo`).
     */
    func edit(_ key: String? = nil, carry: Bool = true, label: String? = nil, byAssistant: Bool = false, _ change: (inout VideoProject) -> Void) {
        let keptChecked = project.checked
        var next = project
        change(&next)
        // "OK for Claude" marks are never modified by timeline edits or undo steps.
        next.checked = keptChecked
        guard next != project else { return }
        if carry { next.carry(from: project) }
        let now = Date()
        if key == nil || key != coalesceKey || now.timeIntervalSince(coalesceAt) > 1.5 {
            remember(project, label: label, byAssistant: byAssistant)
        }
        coalesceKey = key
        coalesceAt = now
        project = next
        changed()
    }

    /** Takes in what was found out about the clips: saved with the project, but no step to undo. */
    func learn(_ change: (inout VideoProject) -> Void) {
        var next = project
        let keptChecked = project.checked
        change(&next)
        next.checked = keptChecked
        guard next != project else { return }
        project = next
        dirty = true
        scheduleRebuild()
        scheduleSave()
    }

    private func remember(_ p: VideoProject, label: String? = nil, byAssistant: Bool = false) {
        undoStack.append(p)
        undoMeta.append(UndoMeta(label: label, byAssistant: byAssistant))
        if undoStack.count > 200 {
            undoStack.removeFirst()
            undoMeta.removeFirst()
        }
        redoStack.removeAll()
        redoMeta.removeAll()
    }

    private func changed() {
        revision += 1
        dirty = true
        updateUndoState()
        scheduleRebuild()
        scheduleSave()
    }

    // MARK: Dragging

    /** The mouse went down on something: what follows is one undo step, each move worked out from here. */
    func beginDrag() {
        if dragBase == nil { dragBase = project }
    }

    /** The project as it was when the drag began. */
    var beforeDrag: VideoProject { dragBase ?? project }

    /** Shows [change] made to the project as it was at the start of the drag; [live] redraws the preview meanwhile. */
    func drag(live: Bool = false, _ change: (inout VideoProject) -> Void) {
        guard let base = dragBase else { return }
        let keptChecked = project.checked
        var next = base
        change(&next)
        next.carry(from: base)
        next.checked = keptChecked
        guard next != project else { return }
        project = next
        if live { scheduleRebuild() }
    }

    func endDrag() {
        guard let base = dragBase else { return }
        dragBase = nil
        var baseWithChecked = base
        baseWithChecked.checked = project.checked
        guard project != baseWithChecked else {
            endPeek()
            // The edge came back to where it was.
            if onEdge { seek(to: currentTime) }
            onEdge = false
            return
        }
        onEdge = false
        remember(baseWithChecked)
        coalesceKey = nil
        changed()
        endPeekOnceRebuilt()
    }

    /** Esc while dragging: everything back to where it was. */
    func cancelDrag() {
        guard let base = dragBase else { return }
        dragBase = nil
        onEdge = false
        endPeek()
        var restored = base
        restored.checked = project.checked
        project = restored
        scheduleRebuild()
    }

    var isDragging: Bool { dragBase != nil }

    /** Changes the selected clip, and with it the others of its kind that are selected (nothing when none is). */
    func editSelected(_ key: String? = nil, _ change: @escaping (inout VideoClip) -> Void) {
        guard let clip = selectedClip else { return }
        let ids = alike(clip)
        edit(key.map { "\($0)-\(clip.id)" }) { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) { change(&p.clips[i]) }
        }
    }

    /** Changes how the selected clips are framed in the version on screen. */
    func frameSelected(_ key: String? = nil, _ change: (inout VideoFraming) -> Void) {
        guard let clip = selectedClip else { return }
        let ids = alike(clip)
        edit(key.map { "\($0)-\(clip.id)" }) { p in
            for id in ids { p.setFraming(id, in: versionID, change) }
        }
    }

    /** The state that `undo()` would restore to (read-only), or nil if the undo stack is empty. */
    var nextUndoProject: VideoProject? { undoStack.last }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        let meta = undoMeta.popLast() ?? UndoMeta(label: nil, byAssistant: false)
        redoStack.append(project)
        redoMeta.append(meta)
        restore(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        let meta = redoMeta.popLast() ?? UndoMeta(label: nil, byAssistant: false)
        undoStack.append(project)
        undoMeta.append(meta)
        restore(next)
    }

    private func restore(_ p: VideoProject) {
        var p = p
        // What was heard in the files and "OK for Claude" marks stay as they are now.
        p.speech.merge(project.speech) { _, new in new }
        p.checked = project.checked
        project = p
        coalesceKey = nil
        if let id = selected, !p.clips.contains(where: { $0.id == id }), !p.titles.contains(where: { $0.id == id }),
           !p.overlays.contains(where: { $0.id == id }), !p.audio.contains(where: { $0.id == id }) { selected = nil }
        keepSelection()
        changed()
    }

    private func updateUndoState() {
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
        undoLabel = undoMeta.last?.label
        redoLabel = redoMeta.last?.label
        canUndoAssistant = undoMeta.last?.byAssistant ?? false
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

    func setFps(_ fps: Double) {
        edit { p in p.setFps(fps) { sourceFps($0) } }
    }

    /** The offered frame rate covering the most timeline time on the clip row, or nil when none is known. */
    var detectedFps: Double? { VideoFrameRateDetect.detect(from: project) { sourceFps($0) } }

    /** The offered frame rate for [clip]'s file, or nil for photos and unknown rates. */
    func detectedFps(for clip: VideoClip) -> Double? { VideoFrameRateDetect.rate(for: clip, sourceFps: sourceFps(clip)) }

    /** Sets the project's frame rate to what covers the most time on the clip row (one undo step, size untouched). */
    func detectFpsFromClips() {
        if let fps = detectedFps { setFps(fps) }
    }

    /** Sets the project's frame rate to [clip]'s nearest offered rate (one undo step, size untouched). */
    func useClipFps(_ clip: VideoClip) {
        if let fps = detectedFps(for: clip) { setFps(fps) }
    }

    /** Gives the selected photos a Ken Burns move each (a new one each time), or takes it away. */
    func toggleKenBurns() {
        guard let clip = selectedClip, clip.isPhoto else { return }
        if clip.motion != nil { return editSelected { $0.motion = nil } }
        varyKenBurns()
    }

    /** Another Ken Burns move for each of the selected photos. */
    func varyKenBurns() {
        guard let clip = selectedClip, clip.isPhoto else { return }
        let ids = alike(clip), w = Double(shown.width), h = Double(shown.height)
        edit { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                guard let size = pictureSize(p.clips[i]) else { continue }
                let random = MontagePlanner.rng(UInt32.random(in: 1...UInt32.max))
                p.clips[i].motion = MontagePlanner.kenBurns(size.width, size.height, w, h, random)
            }
        }
    }

    /** Plays the selected 50/60 fps clips at the sequence's rate: every frame shown, slowed down; their sound is muted. */
    func conformSelected() {
        guard let clip = selectedClip else { return }
        let ids = alike(clip)
        edit { p in
            for i in p.clips.indices where ids.contains(p.clips[i].id) {
                p.clips[i].conform(sourceFps: sourceFps(p.clips[i]), fps: p.fps)
            }
        }
    }

    // MARK: Marks and markers

    func toggleMarker() {
        let t = editTime(currentTime)
        edit { $0.toggleMarker(at: t) }
    }

    /** Jumps to the next (or previous) marker or clip boundary. */
    func jump(forward: Bool) {
        if let t = shown.nextStop(after: currentTime, forward: forward) { seek(to: t) }
    }

    func markIn() {
        let t = editTime(currentTime)
        edit { p in
            p.rangeIn = t
            if let out = p.rangeOut, out <= t { p.rangeOut = nil }
        }
    }

    func markOut() {
        let t = editTime(currentTime)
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

    /** Loads an audio file off `@MainActor` and verifies that it contains a sound track. */
    nonisolated static func loadAudioTrack(
        _ url: URL,
        existingMedia: [String: VideoMedia] = [:]
    ) async throws -> VideoMedia {
        if let existing = existingMedia[url.path] {
            guard existing.audio != nil else {
                throw VideoFinder.Trouble(message: "\(url.lastPathComponent) has no sound.")
            }
            return existing
        }
        let m: VideoMedia
        do {
            m = try await VideoMedia.load(url)
        } catch {
            throw VideoFinder.Trouble(message: "Cannot open \(url.lastPathComponent): this Mac does not read that format.")
        }
        guard m.audio != nil else {
            throw VideoFinder.Trouble(message: "\(url.lastPathComponent) has no sound.")
        }
        return m
    }

    /** Inserts an already-loaded sound track into `project` in one undo step without touching selection or playhead. */
    @discardableResult
    func insertAudioTrack(
        _ media: VideoMedia,
        at start: Double,
        voice: Bool = false,
        loop: Bool,
        volume: Double = 1,
        fadeIn: Double = 0,
        fadeOut: Double? = nil,
        label: String? = nil,
        byAssistant: Bool = false
    ) -> VideoAudio {
        if material.media[media.url.path] == nil {
            objectWillChange.send()
            material.media[media.url.path] = media
        }
        var a = VideoAudio(path: media.url.path)
        a.start = start
        a.loop = loop
        a.isVoice = voice
        a.volume = volume
        a.fadeIn = fadeIn
        if let fadeOut {
            a.fadeOut = fadeOut
        } else if voice {
            a.fadeOut = 0
        }
        edit(label: label, byAssistant: byAssistant) { $0.audio.append(a) }
        if !voice { findBeatsIfNeeded(for: a.path) }
        return a
    }

    /**
     * Adds a sound track at [at], else at the playhead (the first at 0, looped to the end); [voice] makes it a voice-over,
     * [loop] says whether it repeats instead of that rule.
     */
    func addAudio(_ url: URL, at: Double? = nil, voice: Bool = false, loop: Bool? = nil) {
        let existing = material.media
        Task {
            do {
                let m = try await Self.loadAudioTrack(url, existingMedia: existing)
                let first = !project.audio.contains { !$0.isVoice }
                let start = at ?? (first ? 0 : editTime(currentTime))
                let shouldLoop = loop ?? (first && !voice && at == nil)
                let a = insertAudioTrack(m, at: start, voice: voice, loop: shouldLoop)
                selected = a.id
            } catch {
                message = error.localizedDescription
            }
        }
    }

    func editAudio(_ id: UUID, _ key: String? = nil, _ change: @escaping (inout VideoAudio) -> Void) {
        guard let i = project.audio.firstIndex(where: { $0.id == id }) else { return }
        edit(key.map { "\($0)-\(id)" }) { change(&$0.audio[i]) }
    }

    func removeAudio(_ id: UUID) { edit { $0.audio.removeAll { $0.id == id } } }

    func soundLength(_ a: VideoAudio) -> Double { a.used(of: material.media[a.path]?.duration ?? 0) }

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

    /** Opens a video or sound file, converting it through ffmpeg first when AVFoundation can't show its picture. */
    nonisolated static func openMedia(
        _ url: URL,
        loaded: [String: VideoMedia] = [:],
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> VideoMedia {
        func load(_ u: URL) async throws -> VideoMedia {
            if let m = loaded[u.path] { return m }
            return try await VideoMedia.load(u)
        }
        if !VideoConverter.isForeign(url), let m = try? await load(url) {
            // (`await` can't go on the right of `||`: that side is an autoclosure.)
            guard let track = m.video else { return m }
            let decodable = (try? await track.load(.isDecodable)) ?? false
            if decodable { return m }
        }
        try Task.checkCancellation()
        onStatus?("Converting \(url.lastPathComponent) with ffmpeg…")
        return try await load(try await VideoConverter.convert(url))
    }

    /**
     * Loads [urls] (videos, photos, RAW takes and sound files) off `@MainActor` without touching UI state
     * (`imports`, `selected`, playhead or `message`). [canRead], if given, is checked right
     * before each file is opened (returning an error reason if refused).
     */
    nonisolated static func loadImportBatch(
        _ urls: [URL],
        existingMedia: [String: VideoMedia] = [:],
        existingStills: [String: VideoStill] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        canRead: (@Sendable (URL) -> String?)? = nil,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async -> VideoImportBatch {
        var batch = VideoImportBatch()
        var loadedMedia = existingMedia
        var loadedStills = existingStills

        func loadMedia(_ url: URL) async throws -> VideoMedia {
            if let existing = loadedMedia[url.path] { return existing }
            let m = try await VideoMedia.load(url)
            loadedMedia[url.path] = m
            batch.media[url.path] = m
            return m
        }

        for url in urls {
            if isCancelled() || Task.isCancelled { break }
            if let refusal = canRead?(url) {
                batch.problems.append(VideoImportProblem(path: url.path, message: refusal))
                continue
            }

            if url.pathExtension.lowercased() == "rbraw" {
                let output = RawTakeConverter.outputURL(for: url)
                let fm = FileManager.default
                let made = (try? fm.attributesOfItem(atPath: output.path))?[.modificationDate] as? Date
                let original = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                var stale = made == nil || original.map({ made! < $0 }) == true
                if !stale { stale = await !RawTakeConverter.isCurrent(output) }
                let name = url.deletingLastPathComponent().lastPathComponent
                if stale {
                    onStatus?("Developing \(name)…")
                    let progress = ProgressBox()
                    let ticker = Task {
                        while !Task.isCancelled {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            if Task.isCancelled || isCancelled() { return }
                            onStatus?("Developing \(name): \(Int((progress.value * 100).rounded())) %")
                        }
                    }
                    defer { ticker.cancel() }
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try await RawTakeConverter.convert(url, to: output, progress: { progress.value = $0 },
                                                               isCancelled: isCancelled)
                        }.value
                    } catch is CancellationError {
                        break
                    } catch {
                        batch.problems.append(VideoImportProblem(path: url.path, message: "Cannot develop \(name): \(error.localizedDescription)"))
                        continue
                    }
                }
                guard let m = try? await loadMedia(output) else {
                    batch.problems.append(VideoImportProblem(path: url.path, message: "Cannot open the developed take \(output.lastPathComponent)."))
                    continue
                }
                var clip = VideoClip(path: output.path, sourceDuration: m.duration)
                clip.grade.source = .appleLog
                if batch.firstSize == nil, let size = VideoTimeline.pictureSize(clip, media: loadedMedia, stills: loadedStills) {
                    batch.firstSize = (size.0, size.1, m.fps)
                }
                batch.clips.append(clip)
                continue
            }

            if VideoStill.isPhoto(url) {
                let still: VideoStill?
                if let existing = loadedStills[url.path] {
                    still = existing
                } else {
                    still = await Task.detached(priority: .userInitiated) { VideoStill.load(url) }.value
                    if let still {
                        loadedStills[url.path] = still
                        batch.stills[url.path] = still
                    }
                }
                guard let still else {
                    batch.problems.append(VideoImportProblem(path: url.path, message: "Cannot read \(url.lastPathComponent)."))
                    continue
                }
                let clip = VideoClip(photo: url.path, seconds: 3)
                if batch.firstSize == nil {
                    batch.firstSize = (still.width, still.height, 0)
                }
                batch.clips.append(clip)
                continue
            }

            let m: VideoMedia
            do {
                if isCancelled() || Task.isCancelled { break }
                m = try await openMedia(url, loaded: loadedMedia, onStatus: onStatus)
                if loadedMedia[m.url.path] == nil {
                    loadedMedia[m.url.path] = m
                    batch.media[m.url.path] = m
                }
            } catch is CancellationError {
                break
            } catch {
                batch.problems.append(VideoImportProblem(path: url.path, message: error.localizedDescription))
                continue
            }
            if m.video == nil {
                if m.audio != nil {
                    batch.sounds.append(VideoAudio(path: m.url.path))
                } else {
                    batch.problems.append(VideoImportProblem(path: url.path, message: "\(url.lastPathComponent) has no picture or sound."))
                }
                continue
            }
            let clip = VideoClip(path: m.url.path, sourceDuration: m.duration)
            if batch.firstSize == nil, let size = VideoTimeline.pictureSize(clip, media: loadedMedia, stills: loadedStills) {
                batch.firstSize = (size.0, size.1, m.fps)
            }
            batch.clips.append(clip)
        }
        return batch
    }

    /**
     * Imports [urls] into loaded `clips`, `sounds` and `problems`, updating `material` with any newly
     * opened media or stills. Called by `addFiles`; never mutates timeline/selection/message itself.
     */
    func importClips(
        _ urls: [URL],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onStatus: (@MainActor @Sendable (String) -> Void)? = nil
    ) async -> (clips: [VideoClip], sounds: [VideoAudio], problems: [VideoImportProblem]) {
        let existingMedia = material.media
        let existingStills = material.stills
        // A status still on its way when the import is over must not show again.
        let shown = StatusLine()
        shown.show = onStatus
        defer { shown.show = nil }
        let batch = await Self.loadImportBatch(
            urls,
            existingMedia: existingMedia,
            existingStills: existingStills,
            isCancelled: isCancelled,
            onStatus: { text in Task { @MainActor in shown.show?(text) } }
        )
        mergeImportedMaterial(batch)
        return (batch.clips, batch.sounds, batch.problems)
    }

    @MainActor private final class StatusLine {
        var show: (@MainActor @Sendable (String) -> Void)?
    }

    /** Installs media and stills loaded by [batch] into `material`. */
    func mergeImportedMaterial(_ batch: VideoImportBatch) {
        if !batch.media.isEmpty {
            objectWillChange.send()
            for (k, v) in batch.media where material.media[k] == nil { material.media[k] = v }
        }
        for (k, v) in batch.stills where material.stills[k] == nil { material.stills[k] = v }
    }

    /**
     * Video files, photos and RAW takes become clips at the end of the timeline (RAW takes and foreign formats are
     * converted first), or at place [gap] in the row; sound-only files become sound tracks.
     */
    func addFiles(_ urls: [URL], at gap: Int? = nil) {
        Task { [weak self] in
            guard let self else { return }
            let job = VideoTaskLine(name: "Importing…", work: VideoWork())
            let work = job.work
            defer { self.endImport(job) }
            if Self.needsConversion(urls) {
                guard await self.takeImportTurn(job, waiting: "Waiting for other jobs to import…") else { return }
            }
            defer { self.endTurn(job.id) }
            let (added, sounds, problems) = await self.importClips(urls, isCancelled: { work.isCancelled }) { [weak self] status in
                self?.showImport(job, status)
            }
            if let lastProblem = problems.last {
                message = lastProblem.message
            }
            guard !added.isEmpty || !sounds.isEmpty else { return }
            var first: (width: Double, height: Double, fps: Double)?
            for clip in added where first == nil {
                if let size = pictureSize(clip) { first = (size.width, size.height, sourceFps(clip)) }
            }
            let wasEmpty = project.clips.isEmpty
            let playhead = editTime(currentTime)
            var preparedSounds = sounds
            var hasNonVoice = project.audio.contains { !$0.isVoice }
            for i in preparedSounds.indices {
                let isFirst = !hasNonVoice
                preparedSounds[i].start = isFirst ? 0 : playhead
                preparedSounds[i].loop = isFirst
                hasNonVoice = true
            }
            edit { p in
                // The first clips set the sequence when Automatic is selected: their picture size (even pixels) and nearest frame rate.
                if wasEmpty, p.automaticSize, let f = first, let size = VideoProject.automaticSize(forPicture: f.width, f.height) {
                    p.width = size.width
                    p.height = size.height
                    if f.fps > 0 { p.fps = VideoRate.nearest(f.fps) }
                }
                if !added.isEmpty {
                    p.clips.insert(contentsOf: added, at: min(gap ?? p.clips.count, p.clips.count))
                }
                if !preparedSounds.isEmpty {
                    p.audio.append(contentsOf: preparedSounds)
                }
            }
            if !added.isEmpty {
                if selected == nil || gap != nil { selected = added.first?.id }
            } else if let sound = preparedSounds.first {
                selected = sound.id
            }
        }
    }

    /** A clip of a whole file or a photo; sound files become sound tracks instead (nil), as do files that can't be read. */
    func clip(from url: URL, work: VideoWork = VideoWork()) async -> VideoClip? {
        let job = VideoTaskLine(name: "Importing…", work: work)
        defer { endImport(job) }
        if Self.needsConversion([url]) {
            guard await takeImportTurn(job, waiting: "Waiting for other jobs to import…") else { return nil }
        }
        defer { endTurn(job.id) }
        let (clips, sounds, problems) = await importClips([url], isCancelled: { work.isCancelled }) { [weak self] status in
            self?.showImport(job, status)
        }
        if let problem = problems.last { message = problem.message }
        if let sound = sounds.first { addAudio(URL(fileURLWithPath: sound.path)) }
        return clips.first
    }

    func cancelImport() { imports.forEach { $0.work.cancel() } }

    /** Puts [text] on the import's line, adding the line if it has none yet. */
    private func showImport(_ job: VideoTaskLine, _ text: String, waiting: Bool = false) {
        var line = job
        line.name = text
        line.waiting = waiting
        if let i = imports.firstIndex(where: { $0.id == job.id }) { imports[i] = line } else { imports.append(line) }
    }

    private func endImport(_ job: VideoTaskLine) { imports.removeAll { $0.id == job.id } }

    /** `takeTurn` for a user's import or montage, which says [text] while it is queued. */
    private func takeImportTurn(_ job: VideoTaskLine, waiting text: String) async -> Bool {
        let queued = !jobLine.isEmpty
        showImport(job, queued ? text : job.name, waiting: queued)
        guard await takeTurn(job.id, job.work) else { return false }
        showImport(job, job.name)
        return true
    }

    /** A progress value a background job writes and the main thread reads. */
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private var v = 0.0
        var value: Double {
            get { lock.withLock { v } }
            set { lock.withLock { v = newValue } }
        }
    }

    func load(_ url: URL) async throws -> VideoMedia {
        if let m = material.media[url.path] { return m }
        let m = try await VideoMedia.load(url)
        // Media metadata isn't published; notify so panel readouts and frame rate detection update once files open.
        objectWillChange.send()
        material.media[url.path] = m
        return m
    }

    // MARK: Auto montage

    /**
     * Async core of auto montage (off `@MainActor`, never touches the live model's `material`, `busy`, `message`
     * or dialogs). Files are sorted by name (`localizedStandardCompare`) to match `VideoMontageSheet`; unreadable
     * files are omitted and reported in `problems`. When [strictMusic] is true, an unreadable or too-short song
     * throws instead of falling back to 120 BPM.
     */
    nonisolated static func buildMontage(
        files: [URL],
        music: URL?,
        pace: MontagePace,
        style: MontageStyle,
        size: VideoFrameSize,
        fps: Double,
        seed: UInt32,
        clipSound: Bool,
        strictMusic: Bool = false,
        existingMedia: [String: VideoMedia] = [:],
        existingStills: [String: VideoStill] = [:],
        isCancelled: @escaping @Sendable () -> Bool = { false },
        canRead: (@Sendable (URL) -> String?)? = nil,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> VideoMontageBuilt {
        var loadedMedia = existingMedia
        var loadedStills = existingStills
        var newMedia: [String: VideoMedia] = [:]
        var newStills: [String: VideoStill] = [:]
        var problems: [VideoImportProblem] = []
        var items: [MontageItem] = []
        var paths: [String] = []

        onStatus?("Reading the photos and clips…")
        let sorted = files.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for url in sorted {
            if isCancelled() || Task.isCancelled { throw CancellationError() }
            if let refusal = canRead?(url) {
                problems.append(VideoImportProblem(path: url.path, message: refusal))
                continue
            }
            if VideoStill.isPhoto(url) {
                let still: VideoStill?
                if let existing = loadedStills[url.path] {
                    still = existing
                } else {
                    still = await Task.detached(priority: .userInitiated) { VideoStill.load(url) }.value
                    if let still {
                        loadedStills[url.path] = still
                        newStills[url.path] = still
                    }
                }
                guard let still else {
                    problems.append(VideoImportProblem(path: url.path, message: "Cannot read photo \(url.lastPathComponent)."))
                    continue
                }
                items.append(MontageItem(kind: .photo, width: still.width, height: still.height))
                paths.append(url.path)
            } else {
                let m: VideoMedia
                do {
                    m = try await openMedia(url, loaded: loadedMedia, onStatus: onStatus)
                    if loadedMedia[m.url.path] == nil {
                        loadedMedia[m.url.path] = m
                        newMedia[m.url.path] = m
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    problems.append(VideoImportProblem(path: url.path, message: error.localizedDescription))
                    continue
                }
                guard m.video != nil else {
                    problems.append(VideoImportProblem(path: url.path, message: "\(url.lastPathComponent) has no picture."))
                    continue
                }
                items.append(MontageItem(kind: .clip, width: m.width, height: m.height, duration: m.duration))
                paths.append(m.url.path)
            }
        }
        guard !items.isEmpty else {
            throw VideoMontageFailure(message: "None of those files could be read.")
        }
        if isCancelled() || Task.isCancelled { throw CancellationError() }

        var grid = MontageBeats.steady(bpm: 120, duration: 3600)
        var detectedGrid: BeatGrid?
        var musicFallback: String?
        if let music {
            if let refusal = canRead?(music) {
                if strictMusic { throw VideoMontageFailure(message: refusal) }
                musicFallback = refusal
            } else {
                onStatus?("Finding the beats in \(music.lastPathComponent)…")
                do {
                    let m = try await loadAudioTrack(music, existingMedia: loadedMedia)
                    if loadedMedia[m.url.path] == nil {
                        loadedMedia[m.url.path] = m
                        newMedia[m.url.path] = m
                    }
                    if isCancelled() || Task.isCancelled { throw CancellationError() }
                    let samples = try await VideoTimeline.monoSamples(music)
                    if isCancelled() || Task.isCancelled { throw CancellationError() }
                    if samples.count > 44_100 {
                        let found = await Task.detached(priority: .userInitiated) {
                            MontageBeats.detect([samples], sampleRate: 44_100)
                        }.value
                        grid = found
                        detectedGrid = found
                    } else if strictMusic {
                        throw VideoMontageFailure(message: "Cannot detect beats in \(music.lastPathComponent): the audio is shorter than 1 second.")
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let failure as VideoMontageFailure {
                    throw failure
                } catch {
                    if strictMusic {
                        throw VideoMontageFailure(message: "Cannot read \(music.lastPathComponent)'s sound: \(error.localizedDescription)")
                    }
                    musicFallback = "Cannot read \(music.lastPathComponent)'s sound; the montage uses a steady 120 BPM."
                }
            }
        }
        if isCancelled() || Task.isCancelled { throw CancellationError() }

        let plan = MontagePlanner.plan(items, grid: grid, pace: pace, style: style, width: Double(size.width),
                                       height: Double(size.height), seed: seed)
        let p = MontagePlanner.project(plan, items: items, paths: paths, music: music?.path, fps: fps, clipSound: clipSound)
        return VideoMontageBuilt(
            project: p,
            bpm: grid.bpm,
            beatGrid: detectedGrid,
            musicFallbackMessage: musicFallback,
            media: newMedia,
            stills: newStills,
            problems: problems
        )
    }

    /** Installs media, stills and detected beats from a built montage into `material` and replaces the open project. */
    func applyBuiltMontage(_ built: VideoMontageBuilt) {
        if !built.media.isEmpty {
            objectWillChange.send()
            for (k, v) in built.media where material.media[k] == nil { material.media[k] = v }
        }
        for (k, v) in built.stills where material.stills[k] == nil { material.stills[k] = v }
        if let musicPath = built.project.audio.first?.path, let grid = built.beatGrid {
            beatGrids[musicPath] = grid
            beats[musicPath] = grid.beats
        }
        dropRecoveryFile()
        use(built.project, url: nil, dirty: true)
        scheduleSave()
    }

    /**
     * Lays [files] (photos and clips, in name order) out on [music]'s beats (a steady 120 BPM without it) as the web
     * Montage page does, and opens the result as a new, ordinary project.
     */
    func makeMontage(files: [URL], music: URL?, pace: MontagePace, style: MontageStyle, size: VideoFrameSize, fps: Double,
                     seed: UInt32, clipSound: Bool) {
        guard !files.isEmpty, confirmDiscard() else { return }
        showingMontage = false
        let existingMedia = material.media
        let existingStills = material.stills
        Task { [weak self] in
            guard let self else { return }
            let job = VideoTaskLine(name: "Making a montage…", work: VideoWork())
            let work = job.work
            defer { self.endImport(job) }
            let shown = StatusLine()
            shown.show = { [weak self] text in self?.showImport(job, text) }
            defer { shown.show = nil }
            if Self.needsConversion(files) {
                guard await self.takeImportTurn(job, waiting: "Waiting for other jobs to make the montage…") else { return }
            }
            defer { self.endTurn(job.id) }
            do {
                let built = try await Self.buildMontage(
                    files: files,
                    music: music,
                    pace: pace,
                    style: style,
                    size: size,
                    fps: fps,
                    seed: seed,
                    clipSound: clipSound,
                    strictMusic: false,
                    existingMedia: existingMedia,
                    existingStills: existingStills,
                    isCancelled: { work.isCancelled },
                    onStatus: { text in Task { @MainActor in shown.show?(text) } }
                )
                try work.check()
                self.applyBuiltMontage(built)
                let made = "Montage of \(built.project.clips.count) shots at \(Int(built.bpm.rounded())) BPM, \(VideoEditBar.clock(built.project.duration)). "
                    + "Every cut, move and transition can be changed."
                self.message = built.musicFallbackMessage.map { "\($0) \(made)" } ?? made
            } catch is CancellationError {
                return
            } catch {
                self.message = error.localizedDescription
            }
        }
    }

    /** Opens [p] in place of what was there. */
    func use(_ p: VideoProject, url: URL?, dirty: Bool) {
        player.replaceCurrentItem(with: nil)
        clock.time = 0
        wholeVideo = false
        captionsListed = false
        captionWanted = nil
        coalesceKey = nil
        dragBase = nil
        versionID = nil
        selected = nil
        picking = nil
        missing = []
        unsaved = nil
        saveFailure = nil
        project = p
        projectURL = url
        self.dirty = dirty
        projectToken = UUID()
        revision += 1
        undoStack.removeAll()
        redoStack.removeAll()
        undoMeta.removeAll()
        redoMeta.removeAll()
        updateUndoState()
        built = nil
        builtStructure = nil
        fileStamps = [:]
        claudeCheckTarget = nil
        claudeMarkAllPrompt = nil
        onProjectReplaced?()
        refreshFileStamps()
        scheduleRebuild()
    }

    // MARK: Playback

    func togglePlay() {
        if player.rate == 0 {
            if currentTime >= shown.duration - 0.05 { seek(to: 0) }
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
        seek(to: shown.onFrame(currentTime + Double(frames) / VideoRate.exact(shown.fps)))
    }

    func seek(to seconds: Double) {
        let t = min(max(seconds, 0), shown.duration)
        clock.time = t
        guard !replacing else { return }
        // While the mouse drags the playhead a new place overtakes the last one.
        player.seek(to: VideoTimeline.time(t), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /** Lays the preview out again though the edit is the same: a file it uses came back. */
    func rebuildAnew() {
        builtStructure = nil
        scheduleRebuild()
    }

    /** Lays the preview out again soon; changes that come meanwhile are taken in one go. */
    func scheduleRebuild() {
        rebuildWanted = true
        if !replacing, Structure(shown) != builtStructure { replacing = true }
        guard !rebuilding else { return }
        rebuilding = true
        Task { [weak self] in
            while let self, self.rebuildWanted {
                self.rebuildWanted = false
                try? await Task.sleep(nanoseconds: 25_000_000)
                // A new composition replaces what plays: it waits until the changes pause.
                while Structure(self.shown) != self.builtStructure {
                    self.replacing = true
                    self.rebuildWanted = false
                    try? await Task.sleep(nanoseconds: 90_000_000)
                    if !self.rebuildWanted { break }
                }
                await self.rebuild()
            }
            self?.replacing = false
            self?.rebuilding = false
        }
    }

    /** True while the preview doesn't show the last change yet. */
    var isRebuilding: Bool { rebuilding }

    /** Opens every file the project names that isn't open yet; returns the paths that couldn't be. */
    func openAll() async -> [String] {
        var lost: [String] = []
        for clip in project.clips + project.overlays.filter({ $0.light == nil }).map(\.clip) {
            let url = URL(fileURLWithPath: clip.path)
            if clip.isPhoto {
                if material.stills[clip.path] == nil {
                    if let s = VideoStill.load(url) { material.stills[clip.path] = s } else { lost.append(clip.path) }
                }
            } else if material.media[clip.path] == nil {
                do { _ = try await load(url) } catch { lost.append(clip.path) }
            }
            // Copies made from the clip are done without when they are gone.
            for made in [clip.smooth?.path, clip.patched?.path, clip.voice?.path].compactMap({ $0 }) where material.media[made] == nil {
                _ = try? await load(URL(fileURLWithPath: made))
            }
        }
        for a in project.audio where material.media[a.path] == nil {
            do { _ = try await load(URL(fileURLWithPath: a.path)) } catch { lost.append(a.path) }
        }
        if material.filler == nil { material.filler = await VideoFiller.media() }
        let missingStamps = project.sourcePaths.filter { fileStamps[$0] == nil && !lost.contains($0) }
        if !missingStamps.isEmpty { refreshFileStamps(for: missingStamps) }
        var seen = Set<String>()
        return lost.filter { seen.insert($0).inserted }
    }

    private func rebuild() async {
        let lost = await openAll()
        if lost != missing {
            missing = lost
            if !lost.isEmpty { lookForMissing() }
        }
        await preloadLuts()
        let p = shown
        guard !p.playing.clips.isEmpty else {
            player.replaceCurrentItem(with: nil)
            built = nil
            builtStructure = Structure(p)
            return
        }
        lookInto(p)
        let structure = Structure(p)
        if structure == builtStructure, let built, let item = player.currentItem {
            let video = VideoTimeline.videoComposition(p, material, trackIDs: built.trackIDs, overlayIDs: built.overlayIDs, aids: aids,
                                                       allowStaleBetween: built.allowStaleBetween)
            item.videoComposition = video
            self.built = BuiltTimeline(composition: built.composition, videoComposition: video, audioMix: built.audioMix,
                                       videoTracks: built.videoTracks, trackIDs: built.trackIDs, overlayIDs: built.overlayIDs,
                                       audioTracks: built.audioTracks, duration: built.duration, allowStaleBetween: built.allowStaleBetween)
            let stale = replacing
            // The player's timeline is the edit's again: a seek made while this one waits has to reach it.
            replacing = false
            if player.rate == 0 || stale { await player.seek(to: VideoTimeline.time(currentTime), toleranceBefore: .zero, toleranceAfter: .zero) }
            return
        }
        do {
            let b = try VideoTimeline.build(p, material, aids: aids, allowStaleBetween: true)
            let at = min(VideoTimeline.time(currentTime), b.duration)
            let playing = player.rate
            if playing != 0 { player.pause() }
            let item = AVPlayerItem(asset: b.composition)
            item.videoComposition = b.videoComposition
            item.audioMix = b.audioMix
            item.audioTimePitchAlgorithm = .spectral
            player.replaceCurrentItem(with: item)
            // Set again by an edit made from here on; a seek made while this one waits has to reach the new item.
            replacing = false
            await player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
            if playing != 0, playing < 0 || CMTimeCompare(at, b.duration) < 0 { player.rate = playing }
            built = b
            builtStructure = structure
        } catch {
            message = "Cannot lay out the timeline: \(error.localizedDescription)"
        }
    }

    /** Reads every LUT the clips use before the player needs them (off the main thread). */
    private func preloadLuts() async {
        let grades = (project.clips + project.overlays.map(\.clip)).map { ResolvedVideoGrade($0.grade, source: .rec709) }
            .filter { $0.lookId != nil || $0.filmId != nil }
        guard !grades.isEmpty, let renderer = VideoGradeRenderer.shared else { return }
        await Task.detached(priority: .userInitiated) {
            for g in grades { renderer.preload(g) }
        }.value
    }

    // MARK: Frame grab

    /** Saves the frame under the playhead, graded, as TIFF, PNG or JPEG. */
    func grabFrame() {
        guard let built, built.videoComposition != nil else { return }
        player.pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.tiff, .png, .jpeg]
        let stamp = VideoEditBar.clock(currentTime).replacingOccurrences(of: ":", with: "m").replacingOccurrences(of: ".", with: "s")
        panel.nameFieldStringValue = (projectURL?.deletingPathExtension().lastPathComponent ?? "Frame") + " \(stamp).tiff"
        if let first = project.clips.first { panel.directoryURL = URL(fileURLWithPath: first.path).deletingLastPathComponent() }
        panel.message = "Saves the frame under the playhead, graded, at the sequence size"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await writeFrame(to: url, quiet: false) }
    }

    /**
     * Shared finished-frame renderer (off `@MainActor`): renders one or more timeline moments of an
     * immutable `(project, material)` snapshot through `VideoTimeline` and `VideoGradeCompositor`,
     * without preview-only aids. When [maxLongSide] is set, scales the render size proportionally
     * (even dimensions) so callers like `video_describe` never render full 4K unnecessarily.
     */
    nonisolated static func renderFrames(
        project: VideoProject,
        material: VideoMaterial,
        times: [Double],
        maxLongSide: Int? = nil,
        allowStaleBetween: Bool = false,
        work: VideoWork = VideoWork()
    ) async throws -> [CGImage] {
        guard !times.isEmpty else { return [] }
        guard !project.playing.clips.isEmpty else {
            throw VideoGradeRenderer.Failure(message: "The timeline has no visible clips.")
        }
        var renderProject = project
        if let maxSide = maxLongSide, maxSide > 0 {
            let longest = max(renderProject.width, renderProject.height)
            if longest > maxSide {
                let scale = Double(maxSide) / Double(longest)
                renderProject.width = max(16, Int((Double(renderProject.width) * scale / 2).rounded()) * 2)
                renderProject.height = max(16, Int((Double(renderProject.height) * scale / 2).rounded()) * 2)
            }
        }
        var mat = material
        var needsFiller = false
        for clip in renderProject.clips + renderProject.overlays.filter({ $0.light == nil }).map(\.clip) where !clip.hidden {
            if clip.isPhoto || clip.hold != nil { needsFiller = true }
            if clip.isPhoto {
                if mat.stills[clip.path] == nil {
                    guard let still = VideoStill.load(URL(fileURLWithPath: clip.path)) else {
                        throw VideoGradeRenderer.Failure(message: "Cannot read photo '\(clip.name)'.")
                    }
                    mat.stills[clip.path] = still
                }
            } else if mat.media[clip.path] == nil {
                mat.media[clip.path] = try await VideoMedia.load(URL(fileURLWithPath: clip.path))
            }
        }
        if needsFiller && mat.filler == nil {
            mat.filler = await VideoFiller.media()
        }
        let timeline = try VideoTimeline.build(renderProject, mat, allowStaleBetween: allowStaleBetween)
        guard let videoComposition = timeline.videoComposition else {
            throw VideoGradeRenderer.Failure(message: "Cannot build video composition for frame rendering.")
        }
        let generator = AVAssetImageGenerator(asset: timeline.composition)
        generator.videoComposition = videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.appliesPreferredTrackTransform = false

        let hasDenoise = (renderProject.clips + renderProject.overlays.map(\.clip)).contains(where: { $0.denoise.isOn })
        var images: [CGImage] = []
        images.reserveCapacity(times.count)
        for t in times {
            try work.check()
            if hasDenoise {
                for back in stride(from: 4, to: 0, by: -1) where t >= Double(back) / renderProject.fps {
                    try work.check()
                    _ = try? await generator.image(at: VideoTimeline.time(t - Double(back) / renderProject.fps))
                }
            }
            let clamped = min(max(0, t), max(0, timeline.duration.seconds - 0.001))
            let (image, _) = try await generator.image(at: VideoTimeline.time(clamped))
            images.append(image)
        }
        return images
    }

    /** Convenience wrapper for rendering a single finished frame off `@MainActor`. */
    nonisolated static func renderFrame(
        project: VideoProject,
        material: VideoMaterial,
        at t: Double,
        maxLongSide: Int? = nil,
        work: VideoWork = VideoWork()
    ) async throws -> CGImage {
        let images = try await renderFrames(project: project, material: material, times: [t], maxLongSide: maxLongSide, work: work)
        guard let first = images.first else {
            throw VideoGradeRenderer.Failure(message: "No frame could be rendered at \(t) s.")
        }
        return first
    }

    /**
     * Writes one finished frame of [snapshot] at timeline time [t] through both safety checks of
     * `writeFrame` (`withCovers` and `crowdedNote`), rendering and encoding off `@MainActor`.
     * Writes to a temp file and moves it into the first free
     * name (`Name.jpg`, `Name 2.jpg`…) after re-checking [canWrite]. Never touches `message` or `lastExport`.
     */
    func writeCoverFrame(
        project snapshot: VideoProject,
        material mat: VideoMaterial,
        at t: Double,
        to desiredURL: URL,
        startingAt: URL? = nil,
        canWrite: @escaping @Sendable () -> Bool = { true },
        work: VideoWork = VideoWork()
    ) async throws -> (url: URL, bytes: Int64) {
        let covered = try await withCovers(snapshot, mat, work: work)
        if let note = crowdedNote(covered, from: t, to: t + 0.001) {
            throw VideoFinder.Trouble(message: "The frame isn't saved. \(note)")
        }
        guard !covered.playing.clips.isEmpty else {
            throw VideoGradeRenderer.Failure(message: "The timeline has no visible clips.")
        }
        return try await Task.detached(priority: .userInitiated) {
            try work.check()
            let image = try await Self.renderFrame(project: covered, material: mat, at: t, work: work)
            try work.check()
            let folder = desiredURL.deletingLastPathComponent()
            let ext = desiredURL.pathExtension.lowercased()
            let tempURL = folder.appendingPathComponent(".rawboy-frame-\(UUID().uuidString).part.\(ext.isEmpty ? "jpg" : ext)")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try Self.encode(image, to: tempURL, named: desiredURL.lastPathComponent)
            try work.check()
            let finalURL = try AssistantPaths.moveIntoFreeURL(from: tempURL, desired: desiredURL, startingAt: startingAt, canProceed: canWrite)
            let bytes = ((try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
            return (finalURL, bytes)
        }.value
    }

    /** Writes a picture in the format its file's extension names. */
    nonisolated private static func encode(_ image: CGImage, to url: URL, named name: String) throws {
        let ext = url.pathExtension.lowercased()
        let type: UTType = ext == "png" ? .png : (ext == "jpg" || ext == "jpeg") ? .jpeg : .tiff
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw VideoGradeRenderer.Failure(message: "Cannot write \(name)")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw VideoGradeRenderer.Failure(message: "Cannot write \(name)") }
    }

    /** Writes the frame under the playhead to [url], without what only the preview shows. */
    func writeFrame(to url: URL, quiet: Bool) async {
        let t = currentTime
        do {
            try await untilCovered()
        } catch {
            message = "The frame isn't saved: \(error.localizedDescription)"
            return
        }
        if let note = crowdedNote(shown, from: t, to: t + 0.001) {
            message = "The frame isn't saved. \(note)"
            return
        }
        guard !shown.playing.clips.isEmpty else { return }
        let snapshot = shown
        let mat = material
        do {
            let image = try await Task.detached(priority: .userInitiated) {
                try await Self.renderFrame(project: snapshot, material: mat, at: t)
            }.value
            try await Task.detached(priority: .userInitiated) {
                try Self.encode(image, to: url, named: url.lastPathComponent)
            }.value
            if !quiet {
                lastExport = url
                message = "Saved \(url.lastPathComponent)."
            }
        } catch {
            message = "Cannot save the frame: \(error.localizedDescription)"
        }
    }
}
