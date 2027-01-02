import Darwin
import Foundation
import RawBoyEngine

/**
 * Narrow interface to the host application so `AssistantHandler` stays independent of `DesktopModel`
 * and compiles into `RawBoyEngineTestsMac`.
 */
@MainActor
protocol AssistantHost: AnyObject {
    var instanceID: String { get }
    var modeName: String { get }
    var videoModel: VideoEditorModel { get }
    var describeModelInstalled: Bool { get }
    var jobs: AssistantJobs { get }
    var approvals: AssistantFolderApprovals { get }
    var mediaFinder: any AssistantMediaFinding { get }
    var describer: (any FrameDescribing)? { get }
    var describeCache: FrameDescriptionCache { get }
    var describeFreely: Bool { get }
    var picturesAllowed: Bool { get }
    var isAssistantEnabled: Bool { get }
    var isStopped: Bool { get }
    var photoHost: (any AssistantPhotoHosting)? { get }
    func beginCall(label: String, work: VideoWork?) -> UUID
    func endCall(_ token: UUID)
    func switchToVideoMode()
}

extension AssistantHost {
    var photoHost: (any AssistantPhotoHosting)? { nil }
    func beginCall(label: String) -> UUID { beginCall(label: label, work: nil) }
}

/**
 * `@MainActor` validator and dispatcher for RawBoy Desktop's MCP tools.
 * Every argument is strictly checked against its schema (unknown fields, wrong types and invalid values
 * return structured errors with `allowed` values rather than being clamped or ignored).
 */
@MainActor
final class AssistantHandler {
    static let timelinePageLimit = 200
    static let findMediaPageLimit = 200
    nonisolated static let defaultFindMediaMaxEntries = 10_000
    static let transcriptPageLimit = 1500
    static let defaultMinPause = 0.5
    /** The most rows of one kind `video_moments` gives; `truncated` names the kinds that had more. */
    static let momentLimit = 1000
    nonisolated static let maxErrorListEntries = 40

    static let defaultWaitSeconds = 25.0
    static let maxWaitSeconds = 40.0
    nonisolated static let defaultDragWaitSeconds = 5.0
    nonisolated static let defaultLookTimeoutSeconds = 44.0

    static let stoppedMessage = "Stopped by the user in RawBoy Desktop. Ask the user to click Allow Again in the RawBoy Desktop window or toggle Let Claude edit in Settings."
    static let picturesOffMessage = "Pictures are set to Never in RawBoy Desktop › Settings › Claude. Switch Pictures to \"Clips and photos marked OK for Claude\" to allow video_look and photo_look."

    /** Tool names implemented by this handler; must stay identical to `AssistantCatalog.tools`. */
    nonisolated static let supportedTools: Set<String> = [
        "rawboy_status",
        "video_timeline",
        "video_catalog",
        "video_transcript",
        "video_moments",
        "rawboy_jobs",
        "video_describe",
        "video_analyse",
        "video_edit",
        "video_undo",
        "video_show",
        "rawboy_find_media",
        "video_import",
        "video_project",
        "video_export",
        "video_look",
        "video_montage",
        "video_music",
        "photo_state",
        "photo_catalog",
        "photo_edit",
        "photo_undo",
        "photo_export",
        "photo_look",
        "photo_list",
        "photo_describe",
        "photo_rate",
        "photo_rate_undo",
        "photo_open",
        "photo_batch",
        "photo_batch_add",
        "photo_batch_edit",
        "photo_batch_export",
    ]

    private weak var host: AssistantHost?
    private let dragWaitSeconds: TimeInterval
    private let findMediaMaxEntries: Int
    private let lookTimeoutSeconds: TimeInterval
    /** In-memory tracking of ratings set by `photo_rate` and the last batch for `photo_rate_undo` (`@MainActor`-owned). */
    let photoRateState = AssistantPhotoRateState()
    /** Music files generated via `video_music(action: "generate")` that count as "in the project" even when `add: false`. */
    private var generatedFilesByProject: [UUID: Set<String>] = [:]

    private func projectSourcePaths(for video: VideoEditorModel) -> [String] {
        var paths = video.project.sourcePaths
        if let extra = generatedFilesByProject[video.projectToken] {
            paths.append(contentsOf: extra)
        }
        return paths
    }

    private func recordGeneratedFile(_ path: String, for token: UUID) {
        generatedFilesByProject = generatedFilesByProject.filter { $0.key == token }
        generatedFilesByProject[token, default: []].insert(path)
    }

    init(
        host: AssistantHost,
        dragWaitSeconds: TimeInterval = defaultDragWaitSeconds,
        findMediaMaxEntries: Int = defaultFindMediaMaxEntries,
        lookTimeoutSeconds: TimeInterval = defaultLookTimeoutSeconds
    ) {
        self.host = host
        self.dragWaitSeconds = dragWaitSeconds
        self.findMediaMaxEntries = findMediaMaxEntries
        self.lookTimeoutSeconds = lookTimeoutSeconds
    }

    private func requireHost() throws -> AssistantHost {
        guard let host else {
            throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
        }
        return host
    }

    func requireHostForPhoto() throws -> AssistantHost { try requireHost() }
    var photoDragWaitSeconds: TimeInterval { dragWaitSeconds }
    var photoLookTimeoutSeconds: TimeInterval { lookTimeoutSeconds }
    var photoListMaxEntries: Int { findMediaMaxEntries }

    func handle(_ request: AssistantRequest) async -> AssistantResponse {
        do {
            let host = try requireHost()
            guard host.isAssistantEnabled else {
                throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
            }
            guard !host.isStopped else {
                throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
            }

            let result: AssistantJSON
            var image: AssistantImagePayload?
            switch request.tool {
            case "rawboy_status":
                result = try handleStatus(request.arguments)
            case "video_timeline":
                result = try await handleTimeline(request.arguments)
            case "video_catalog":
                result = try handleCatalog(request.arguments)
            case "video_transcript":
                result = try handleTranscript(request.arguments)
            case "video_moments":
                result = try handleMoments(request.arguments)
            case "rawboy_jobs":
                result = try await handleJobs(request.arguments)
            case "video_describe":
                result = try handleDescribe(request.arguments)
            case "video_analyse":
                result = try handleAnalyse(request.arguments)
            case "video_edit":
                result = try await handleEdit(request.arguments)
            case "video_undo":
                result = try await handleUndo(request.arguments)
            case "video_show":
                result = try handleShow(request.arguments)
            case "rawboy_find_media":
                result = try await handleFindMedia(request.arguments)
            case "video_import":
                result = try await handleImport(request.arguments)
            case "video_project":
                result = try await handleProject(request.arguments)
            case "video_export":
                result = try await handleExport(request.arguments)
            case "video_look":
                let (json, payload) = try await handleLook(request.arguments)
                result = json
                image = payload
            case "video_montage":
                result = try await handleMontage(request.arguments)
            case "video_music":
                result = try await handleMusic(request.arguments)
            case "photo_state":
                result = try await handlePhotoState(request.arguments)
            case "photo_catalog":
                result = try await handlePhotoCatalog(request.arguments)
            case "photo_edit":
                result = try await handlePhotoEdit(request.arguments)
            case "photo_undo":
                result = try await handlePhotoUndo(request.arguments)
            case "photo_export":
                result = try await handlePhotoExport(request.arguments)
            case "photo_look":
                let (json, payload) = try await handlePhotoLook(request.arguments)
                result = json
                image = payload
            case "photo_list":
                result = try await handlePhotoList(request.arguments)
            case "photo_describe":
                result = try await handlePhotoDescribe(request.arguments)
            case "photo_rate":
                result = try await handlePhotoRate(request.arguments)
            case "photo_rate_undo":
                result = try await handlePhotoRateUndo(request.arguments)
            case "photo_open":
                result = try await handlePhotoOpen(request.arguments)
            case "photo_batch":
                result = try await handlePhotoBatch(request.arguments)
            case "photo_batch_add":
                result = try await handlePhotoBatchAdd(request.arguments)
            case "photo_batch_edit":
                result = try await handlePhotoBatchEdit(request.arguments)
            case "photo_batch_export":
                result = try await handlePhotoBatchExport(request.arguments)
            default:
                throw AssistantError(
                    code: .not_found,
                    message: "Unknown tool '\(request.tool)'.",
                    allowed: AssistantCatalog.tools.map(\.name)
                )
            }
            return AssistantResponse(id: request.id, result: result, image: image)
        } catch let err as AssistantError {
            return AssistantResponse(id: request.id, error: err)
        } catch {
            return AssistantResponse(id: request.id, error: AssistantError(code: .failed, message: error.localizedDescription))
        }
    }

    // MARK: - Argument validation helpers

    private func validateKeys(_ args: [String: AssistantJSON], allowed: [String]) throws {
        var allowedSet = Set(allowed)
        allowedSet.insert("instance")
        let sortedAllowed = allowedSet.sorted()
        for key in args.keys.sorted() where !allowedSet.contains(key) {
            throw AssistantError(code: .invalid, message: "Unknown argument '\(key)'.", allowed: sortedAllowed)
        }
        if let inst = args["instance"], inst != .null, inst.stringValue == nil {
            throw AssistantError(code: .invalid, message: "Argument 'instance' must be a string.")
        }
    }

    private func optionalString(_ args: [String: AssistantJSON], _ key: String) throws -> String? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let s = raw.stringValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a string.")
        }
        return s
    }

    private func requiredString(_ args: [String: AssistantJSON], _ key: String, allowed: [String]? = nil) throws -> String {
        guard let raw = args[key], raw != .null else {
            throw AssistantError(code: .invalid, message: "Missing required argument '\(key)'.", allowed: allowed)
        }
        guard let s = raw.stringValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a string.", allowed: allowed)
        }
        if let allowed, !allowed.contains(s) {
            throw AssistantError(code: .invalid, message: "Invalid value '\(s)' for '\(key)'.", allowed: allowed)
        }
        return s
    }

    private func optionalDouble(_ args: [String: AssistantJSON], _ key: String) throws -> Double? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let d = raw.doubleValue, d.isFinite else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a finite number.")
        }
        return d
    }

    private func optionalBool(_ args: [String: AssistantJSON], _ key: String) throws -> Bool? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let b = raw.boolValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a boolean.")
        }
        return b
    }

    private func optionalInt(_ args: [String: AssistantJSON], _ key: String) throws -> Int? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let i = raw.intValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be an integer.")
        }
        return i
    }

    private func requiredInt(_ args: [String: AssistantJSON], _ key: String) throws -> Int {
        guard let raw = args[key], raw != .null else {
            throw AssistantError(code: .invalid, message: "Missing required integer argument '\(key)'.")
        }
        guard let i = raw.intValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be an integer.")
        }
        return i
    }

    private func optionalCursor(_ args: [String: AssistantJSON]) throws -> Int {
        guard let raw = args["cursor"], raw != .null else { return 0 }
        guard let s = raw.stringValue, let offset = Int(s), offset >= 0, String(offset) == s else {
            throw AssistantError(code: .invalid, message: "Argument 'cursor' must be a valid pagination cursor.")
        }
        return offset
    }

    private func parseUUID(_ value: String, field: String) throws -> UUID {
        guard let uuid = UUID(uuidString: value) else {
            throw AssistantError(code: .not_found, message: "No \(field) with id '\(value)'.")
        }
        return uuid
    }

    // MARK: - rawboy_status

    private func handleStatus(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: [])
        let host = try requireHost()
        let video = host.videoModel
        let projectName = video.projectURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        let works: [AssistantJSON] = video.works.map { w in
            var line: [String: AssistantJSON] = [
                "name": .string(w.name),
                "progress": .seconds(w.progress),
            ]
            if w.waiting { line["waiting"] = .bool(true) }
            return .object(line)
        }
        let exportJobs: [AssistantJSON] = video.jobs.map { j in
            let stateText: String
            switch j.state {
            case .waiting: stateText = "waiting"
            case .running(let p, let pass): stateText = "running (\(Int((p * 100).rounded()))%, pass \(pass))"
            case .done: stateText = "done"
            case .failed(let msg): stateText = "failed: \(msg)"
            case .cancelled: stateText = "cancelled"
            }
            return .object([
                "id": .string(j.id.uuidString),
                "name": .string(j.url.lastPathComponent),
                "state": .string(stateText),
            ])
        }
        let assistantJobs = host.jobs.list().map { $0.toJSON(includeResult: false) }
        var obj: [String: AssistantJSON] = [
            "instance": .string(host.instanceID),
            "mode": .string(host.modeName),
            "project": .string(projectName),
            "saved": .bool(video.projectURL != nil),
            "dirty": .bool(video.dirty),
            "revision": .int(video.revision),
            "is_dragging": .bool(video.isDragging),
            "clip_count": .int(video.project.clips.count),
            "duration": .seconds(video.project.duration),
            "works": .array(works),
            "export_jobs": .array(exportJobs),
            "jobs": .array(assistantJobs),
            "model_installed": .bool(host.describeModelInstalled),
            "pictures_allowed": .bool(host.picturesAllowed),
        ]
        let (photoOpen, photoSummary) = photoStatusSummary(for: host)
        obj["photo_open"] = .bool(photoOpen)
        if let photoSummary { obj["photo"] = photoSummary }
        if let v = video.versionID {
            obj["active_version"] = .string(v.uuidString)
        }
        return .object(obj)
    }

    // MARK: - video_timeline

    private func handleTimeline(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["version", "cursor"])
        let host = try requireHost()
        let video = host.videoModel
        let offset = try optionalCursor(args)

        var versionUUID: UUID?
        if let versionStr = try optionalString(args, "version") {
            let uuid = try parseUUID(versionStr, field: "version")
            guard video.project.versions.contains(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No version with id '\(versionStr)'.",
                    allowed: video.project.versions.map { $0.id.uuidString }
                )
            }
            versionUUID = uuid
        }

        let baseProject = video.project
        let snapshotRevision = video.revision
        let macID = video.macID
        let trouble = video.coverTrouble
        let p = baseProject.applied(versionUUID)
        let starts = p.starts
        let totalClips = p.clips.count
        let sliceEnd = min(totalClips, offset + Self.timelinePageLimit)

        // Read file stamps off `@MainActor` only when pictures are allowed and this project has checks.
        let picturesAllowed = host.picturesAllowed
        var stamps: [String: VideoFileStamp] = [:]
        if picturesAllowed && !baseProject.checked.isEmpty {
            var paths = Set<String>()
            if offset < sliceEnd {
                for i in offset..<sliceEnd where !p.clips[i].path.isEmpty { paths.insert(p.clips[i].path) }
            }
            if offset == 0 {
                for o in p.overlays where o.light == nil && !o.clip.path.isEmpty { paths.insert(o.clip.path) }
            }
            let pathList = Array(paths)
            stamps = await Task.detached(priority: .userInitiated) {
                var out: [String: VideoFileStamp] = [:]
                for path in pathList {
                    if let s = VideoFileStamp.read(atPath: path) { out[path] = s }
                }
                return out
            }.value
        }

        func isOK(_ clip: VideoClip, isOverlay: Bool) -> Bool {
            guard picturesAllowed, let stamp = stamps[clip.path] else { return false }
            guard VideoClaudeCheck.ineligibilityReason(
                for: clip, in: baseProject, versionID: versionUUID, coverTrouble: trouble, stamp: stamp
            ) == nil else { return false }
            return baseProject.isOKForClaude(clip, in: versionUUID, stamp: stamp, macID: macID, isOverlay: isOverlay)
        }

        var clipItems: [AssistantJSON] = []
        if offset < sliceEnd {
            clipItems.reserveCapacity(sliceEnd - offset)
            for i in offset..<sliceEnd {
                clipItems.append(encodeClip(
                    p.clips[i], start: starts[i], overlap: p.overlap(i), in: p, model: video,
                    okForClaude: isOK(p.clips[i], isOverlay: false)
                ))
            }
        }

        var out: [String: AssistantJSON] = [
            "revision": .int(snapshotRevision),
            "width": .int(p.width),
            "height": .int(p.height),
            "fps": .seconds(p.fps),
            "duration": .seconds(p.duration),
            "fade_in": .seconds(p.fadeIn),
            "fade_out": .seconds(p.fadeOut),
            "even_loudness": .bool(p.evenLoudness),
            "covers_shown": .bool(p.coversShown),
            "captions": .object([
                "burn_in": .bool(p.captions.burnIn),
                "style": .string(p.captions.style.rawValue),
                "highlight": .bool(p.captions.highlight),
                "y": .seconds(p.captions.y),
                "scale": .seconds(p.captions.scale),
            ]),
            "clips": .array(clipItems),
            "total_clips": .int(totalClips),
        ]
        if let versionUUID { out["version"] = .string(versionUUID.uuidString) }
        if let rangeIn = p.rangeIn { out["range_in"] = .seconds(rangeIn) }
        if let rangeOut = p.rangeOut { out["range_out"] = .seconds(rangeOut) }
        if let autoCover = p.autoCover {
            out["auto_cover"] = .object([
                "search": .string(autoCover.search.rawValue),
                "bare_only": .bool(autoCover.bareOnly),
                "detection": .int(autoCover.detection),
                "kind": .string(autoCover.look.kind.rawValue),
            ])
        }
        if sliceEnd < totalClips {
            out["next"] = .string(String(sliceEnd))
        }

        if offset == 0 {
            out["titles"] = .array(p.titles.map { t in
                var d: [String: AssistantJSON] = [
                    "id": .string(t.id.uuidString),
                    "start": .seconds(t.start),
                    "duration": .seconds(t.duration),
                    "text": .string(t.text),
                    "style": .string(t.style.rawValue),
                    "move": .string(t.move.rawValue),
                    "scale": .seconds(t.scale),
                    "colour": .string(t.colour),
                    "place": .object([
                        "x": .seconds(t.place.x),
                        "y": .seconds(t.place.y),
                        "width": .seconds(t.place.width),
                    ]),
                    "hidden": .bool(t.hidden),
                ]
                if let font = t.font { d["font"] = .string(font) }
                return .object(d)
            })
            out["overlays"] = .array(p.overlays.map { o in
                var d: [String: AssistantJSON] = [
                    "id": .string(o.id.uuidString),
                    "start": .seconds(o.start),
                    "duration": .seconds(o.duration),
                    "opacity": .seconds(o.opacity),
                    "blend": .string(o.blend.rawValue),
                    "fade": .seconds(o.fade),
                    "place": .object([
                        "x": .seconds(o.place.x),
                        "y": .seconds(o.place.y),
                        "width": .seconds(o.place.width),
                    ]),
                    "hidden": .bool(o.hidden),
                ]
                if let light = o.light {
                    d["light"] = .string(light.rawValue)
                } else {
                    d["name"] = .string(o.clip.name)
                    d["kind"] = .string(o.clip.kind.rawValue)
                    if isOK(o.clip, isOverlay: true) { d["ok_for_claude"] = .bool(true) }
                    if !o.clip.covers.isEmpty {
                        d["covers"] = .array(o.clip.covers.map { cov in
                            var cd: [String: AssistantJSON] = [
                                "id": .string(cov.id.uuidString),
                                "kind": .string(cov.kind.rawValue),
                                "own": .bool(cov.own),
                            ]
                            if let found = cov.found { cd["found"] = .string(found.rawValue) }
                            return .object(cd)
                        })
                    }
                }
                return .object(d)
            })
            out["audio"] = .array(p.audio.map { a in
                var d: [String: AssistantJSON] = [
                    "id": .string(a.id.uuidString),
                    "name": .string(a.name),
                    "start": .seconds(a.start),
                    "source_in": .seconds(a.sourceIn),
                    "volume": .seconds(a.volume),
                    "fade_in": .seconds(a.fadeIn),
                    "fade_out": .seconds(a.fadeOut),
                    "loop": .bool(a.loop),
                    "duck": .seconds(a.duck),
                    "is_voice": .bool(a.isVoice),
                ]
                if let len = a.length { d["length"] = .seconds(len) }
                if let mediaDur = video.material.media[a.path]?.duration {
                    d["file_duration"] = .seconds(mediaDur)
                }
                return .object(d)
            })
            out["markers"] = .array(p.markers.map { m in
                .object([
                    "time": .seconds(m.time),
                    "name": .string(m.name),
                ])
            })
            out["versions"] = .array(p.versions.map { v in
                .object([
                    "id": .string(v.id.uuidString),
                    "name": .string(v.name),
                    "width": .int(v.width),
                    "height": .int(v.height),
                    "covers_shown": .bool(v.coversShown),
                ])
            })
        }

        return .object(out)
    }

    /** A clip without what is at its default: 200 whole ones would be more than a client takes in one answer. */
    private func encodeClip(_ c: VideoClip, start: Double, overlap: Double, in project: VideoProject, model: VideoEditorModel, okForClaude: Bool = false) -> AssistantJSON {
        let usual = VideoClip(path: c.path, sourceDuration: c.sourceDuration)
        var obj: [String: AssistantJSON] = [
            "id": .string(c.id.uuidString),
            "name": .string(c.name),
            "kind": .string(c.kind.rawValue),
            "timeline_start": .seconds(start),
            "duration": .seconds(c.duration),
            "source_in": .seconds(c.sourceIn),
            "source_out": .seconds(c.sourceOut),
            "source_duration": .seconds(c.sourceDuration),
            "has_transcript": .bool(project.transcripts[c.path] != nil),
            "has_speech": .bool(project.speech[c.path] != nil),
        ]
        if okForClaude { obj["ok_for_claude"] = .bool(true) }
        func number(_ key: String, _ path: KeyPath<VideoClip, Double>) {
            if c[keyPath: path] != usual[keyPath: path] { obj[key] = .seconds(c[keyPath: path]) }
        }
        number("speed", \.speed)
        number("volume", \.volume)
        number("fade_in", \.fadeIn)
        number("fade_out", \.fadeOut)
        number("retouch", \.retouch)
        if c.hidden { obj["hidden"] = .bool(true) }
        if c.turns != usual.turns { obj["turns"] = .int(c.turns) }
        if c.flip { obj["flip"] = .bool(true) }
        if c.fill != usual.fill { obj["fill"] = .string(c.fill.rawValue) }
        if c.followOn { obj["follow_on"] = .bool(true) }
        if c.stabilise { obj["stabilise"] = .bool(true) }
        if c.crop != usual.crop {
            obj["crop"] = .object([
                "zoom": .seconds(c.crop.zoom),
                "center_x": .seconds(c.crop.centerX),
                "center_y": .seconds(c.crop.centerY),
            ])
        }

        var grade: [String: AssistantJSON] = ["resolved_source": .string(model.resolvedSource(c).rawValue)]
        func graded(_ key: String, _ path: KeyPath<VideoGrade, Double>) {
            if c.grade[keyPath: path] != usual.grade[keyPath: path] { grade[key] = .seconds(c.grade[keyPath: path]) }
        }
        if c.grade.source != usual.grade.source { grade["source"] = .string(c.grade.source.rawValue) }
        if c.grade.kind != usual.grade.kind { grade["kind"] = .string(c.grade.kind.rawValue) }
        if let choice = c.grade.choice { grade["choice"] = .string(choice) }
        graded("strength", \.strength)
        graded("exposure_ev", \.exposureEv)
        graded("contrast", \.contrast)
        graded("highlights", \.highlights)
        graded("shadows", \.shadows)
        graded("temperature", \.temperature)
        graded("tint", \.tint)
        graded("saturation", \.saturation)
        graded("grain", \.grain)
        obj["grade"] = .object(grade)

        if let hold = c.hold { obj["hold"] = .seconds(hold) }
        if let ramp = c.ramp {
            obj["ramp"] = .object([
                "shape": .string(ramp.shape.rawValue),
                "factor": .seconds(ramp.factor),
                "from": .seconds(ramp.from),
                "to": .seconds(ramp.to),
            ])
        }
        if let t = c.transition {
            obj["transition"] = .object([
                "kind": .string(t.kind.rawValue),
                "duration": .seconds(t.duration),
                "overlap": .seconds(overlap),
            ])
        }
        if !c.covers.isEmpty {
            obj["covers"] = .array(c.covers.map { cov in
                var cd: [String: AssistantJSON] = [
                    "id": .string(cov.id.uuidString),
                    "kind": .string(cov.kind.rawValue),
                    "own": .bool(cov.own),
                ]
                if let found = cov.found { cd["found"] = .string(found.rawValue) }
                return .object(cd)
            })
        }
        return .object(obj)
    }

    // MARK: - video_catalog

    private func handleCatalog(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["kind"])
        let kind = try requiredString(args, "kind", allowed: AssistantCatalog.catalogKinds)
        let video = try requireHost().videoModel

        let items: AssistantJSON
        switch kind {
        case "looks":
            items = .array(video.looks.map { l in
                .object([
                    "id": .string(l.id),
                    "name": .string(l.name),
                    "bundled": .bool(l.bundled),
                ])
            })
        case "film_stocks":
            items = .array(video.filmStocks.map { s in
                .object([
                    "id": .string(s.id),
                    "name": .string(s.name),
                    "slide": .bool(s.print == nil),
                ])
            })
        case "transitions":
            items = .array(VideoTransitionKind.allCases.map { t in
                .object([
                    "id": .string(t.rawValue),
                    "label": .string(t.label),
                ])
            })
        case "title_styles":
            items = .array(VideoTitleStyle.allCases.map { s in
                .object([
                    "id": .string(s.rawValue),
                    "label": .string(s.label),
                    "size": .seconds(s.size),
                ])
            })
        case "ramp_shapes":
            items = .array(VideoRampShape.allCases.map { r in
                .object([
                    "id": .string(r.rawValue),
                    "label": .string(r.label),
                ])
            })
        case "destinations":
            items = .array(VideoDestination.all.map { d in
                var obj: [String: AssistantJSON] = [
                    "id": .string(d.id),
                    "name": .string(d.name),
                    "suffix": .string(d.suffix),
                    "best_width": .int(d.bestWidth),
                    "best_height": .int(d.bestHeight),
                    "max_long_side": .int(d.maxLongSide),
                    "max_fps": .seconds(d.maxFps),
                    "codec": .string(d.codec.rawValue),
                    "audio_kbps": .seconds(d.audioKbps),
                    "notes": .array(d.notes.map { .string($0) }),
                    "checked": .string(VideoDestination.checked),
                ]
                if let maxSec = d.maxSeconds { obj["max_seconds"] = .seconds(maxSec) }
                if let maxBytes = d.maxBytes { obj["max_bytes"] = .double(maxBytes) }
                if let safe = d.safe {
                    obj["safe"] = .object([
                        "top": .seconds(safe.top),
                        "bottom": .seconds(safe.bottom),
                        "left": .seconds(safe.left),
                        "right": .seconds(safe.right),
                    ])
                }
                return .object(obj)
            })
        case "grade_ranges":
            let defaults = VideoGrade()
            items = .object([
                "source": .object([
                    "type": .string("enum"),
                    "allowed": .array(VideoSourceFormat.allCases.map { .string($0.rawValue) }),
                    "default": .string(defaults.source.rawValue),
                ]),
                "kind": .object([
                    "type": .string("enum"),
                    "allowed": .array(VideoLookKind.allCases.map { .string($0.rawValue) }),
                    "default": .string(defaults.kind.rawValue),
                ]),
                "strength": .object(["min": .double(0), "max": .double(1), "default": .double(defaults.strength)]),
                "exposure_ev": .object(["min": .double(-3), "max": .double(3), "default": .double(defaults.exposureEv)]),
                "contrast": .object(["min": .double(0.6), "max": .double(1.6), "default": .double(defaults.contrast)]),
                "highlights": .object(["min": .double(-1), "max": .double(1), "default": .double(defaults.highlights)]),
                "shadows": .object(["min": .double(-1), "max": .double(1), "default": .double(defaults.shadows)]),
                "temperature": .object(["min": .double(-1), "max": .double(1), "default": .double(defaults.temperature)]),
                "tint": .object(["min": .double(-1), "max": .double(1), "default": .double(defaults.tint)]),
                "saturation": .object(["min": .double(0), "max": .double(2), "default": .double(defaults.saturation)]),
                "grain": .object(["min": .double(0), "max": .double(1), "default": .double(defaults.grain)]),
            ])
        case "montage":
            items = .object([
                "paces": .array(MontagePace.allCases.map { pace in
                    .object([
                        "id": .string(pace.rawValue),
                        "label": .string(pace.label),
                        "seconds": .seconds(pace.seconds),
                    ])
                }),
                "transitions": .array(MontageStyle.allCases.map { style in
                    .object([
                        "id": .string(style.rawValue),
                        "label": .string(style.label),
                    ])
                }),
                "frame_presets": .array(VideoFrameSize.presets.map { preset in
                    .object([
                        "name": .string(preset.label),
                        "width": .int(preset.width),
                        "height": .int(preset.height),
                    ])
                }),
                "frame_rates": .array(VideoProject.frameRates.map { .double($0) }),
                "defaults": .object([
                    "pace": .string(MontagePace.medium.rawValue),
                    "transitions": .string(MontageStyle.mixed.rawValue),
                    "preset": .string(VideoFrameSize.presets[0].label),
                    "fps": .double(30),
                    "clip_sound": .bool(false),
                ]),
            ])
        default:
            throw AssistantError(code: .invalid, message: "Unknown catalog kind '\(kind)'.", allowed: AssistantCatalog.catalogKinds)
        }

        return .object([
            "revision": .int(video.revision),
            "kind": .string(kind),
            "items": items,
        ])
    }

    // MARK: - video_transcript

    /** Something with words: a clip, or a sound on the timeline. */
    private struct Spoken {
        /** `clip` or `audio`. */
        let key: String
        let id: UUID
        let name: String
        let path: String
        let from: Double
        let to: Double
        /** Where a source time is on the main edit. */
        let onTimeline: (Double) -> Double
    }

    private func spoken(_ c: VideoClip, start: Double) -> Spoken {
        Spoken(key: "clip", id: c.id, name: c.name, path: c.path, from: c.sourceIn, to: c.sourceOut) { start + c.offset(ofSource: $0) }
    }

    private func spoken(_ a: VideoAudio) -> Spoken {
        Spoken(key: "audio", id: a.id, name: a.name, path: a.path, from: a.sourceIn, to: a.length.map { a.sourceIn + $0 } ?? .infinity) {
            a.start + $0 - a.sourceIn
        }
    }

    private func handleTranscript(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["clip", "from", "to", "cursor"])
        let video = try requireHost().videoModel
        let p = video.project
        let from = try optionalDouble(args, "from"), to = try optionalDouble(args, "to")
        for (key, value) in [("from", from), ("to", to)] {
            if let value, value < 0 { throw AssistantError(code: .invalid, message: "Argument '\(key)' must be >= 0.") }
        }
        if let from, let to, to < from {
            throw AssistantError(code: .invalid, message: "Argument 'to' must be >= 'from'.")
        }
        let offset = try optionalCursor(args)
        let starts = p.starts
        let named = try optionalString(args, "clip")

        var sources: [Spoken]
        if let named {
            let uuid = try parseUUID(named, field: "clip")
            if let i = p.clips.firstIndex(where: { $0.id == uuid }) {
                sources = [spoken(p.clips[i], start: starts[i])]
            } else if let a = p.audio.first(where: { $0.id == uuid }) {
                sources = [spoken(a)]
            } else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip with id '\(named)'.",
                    allowed: p.clips.map { $0.id.uuidString }
                )
            }
        } else {
            sources = p.clips.indices.filter { !p.clips[$0].hidden && !p.clips[$0].isPhoto && p.clips[$0].hold == nil }
                .map { spoken(p.clips[$0], start: starts[$0]) }
            sources += p.audio.filter(\.isVoice).map { spoken($0) }
        }

        // [from] and [to] are source seconds with a clip, seconds of the main edit without one.
        var missing: [AssistantJSON] = []
        var words: [(source: Int, word: VideoWord)] = []
        for (n, source) in sources.enumerated() {
            guard let transcript = p.transcripts[source.path] else {
                missing.append(.string(source.id.uuidString))
                continue
            }
            for w in transcript.words where w.to > source.from + 1e-6 && w.from < source.to - 1e-6 {
                let a = named != nil ? w.from : source.onTimeline(max(w.from, source.from))
                let b = named != nil ? w.to : source.onTimeline(min(w.to, source.to))
                if b > (from ?? 0) + 1e-6, a < (to ?? .infinity) - 1e-6 { words.append((n, w)) }
            }
        }

        let end = min(words.count, offset + Self.transcriptPageLimit)
        var parts: [AssistantJSON] = []
        var i = offset
        while i < end {
            let source = sources[words[i].source]
            var rows: [AssistantJSON] = []
            let first = words[i].word
            var last = first
            let n = words[i].source
            while i < end, words[i].source == n {
                last = words[i].word
                rows.append(.array([.seconds(last.from), .seconds(last.to), .string(last.text)]))
                i += 1
            }
            parts.append(.object([
                source.key: .string(source.id.uuidString),
                "name": .string(source.name),
                "language": .string(p.transcripts[source.path]?.language ?? ""),
                "timeline_from": .seconds(source.onTimeline(max(first.from, source.from))),
                "timeline_to": .seconds(source.onTimeline(min(last.to, source.to))),
                "words": .array(rows),
            ]))
        }

        var out: [String: AssistantJSON] = [
            "revision": .int(video.revision),
            "parts": .array(parts),
            "total_words": .int(words.count),
            "without_transcript": .array(missing),
        ]
        if end < words.count { out["next"] = .string(String(end)) }
        return .object(out)
    }

    // MARK: - video_moments

    private func handleMoments(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["clip", "kinds", "min_pause"])
        let video = try requireHost().videoModel
        let p = video.project

        guard let rawKinds = args["kinds"], rawKinds != .null else {
            throw AssistantError(code: .invalid, message: "Missing required argument 'kinds'.", allowed: AssistantCatalog.momentKinds)
        }
        guard let kindsArr = rawKinds.arrayValue, !kindsArr.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'kinds' must be a non-empty array of strings.", allowed: AssistantCatalog.momentKinds)
        }
        var kindSet = Set<String>()
        for entry in kindsArr {
            guard let k = entry.stringValue else {
                throw AssistantError(code: .invalid, message: "Each entry in 'kinds' must be a string.", allowed: AssistantCatalog.momentKinds)
            }
            guard AssistantCatalog.momentKinds.contains(k) else {
                throw AssistantError(code: .invalid, message: "Invalid moment kind '\(k)'.", allowed: AssistantCatalog.momentKinds)
            }
            kindSet.insert(k)
        }

        let minPause = try optionalDouble(args, "min_pause") ?? Self.defaultMinPause
        guard minPause > 0 else {
            throw AssistantError(code: .invalid, message: "Argument 'min_pause' must be > 0.")
        }

        let starts = p.starts
        let targetClips: [(index: Int, clip: VideoClip)]
        if let clipStr = try optionalString(args, "clip") {
            let uuid = try parseUUID(clipStr, field: "clip")
            guard let idx = p.clips.firstIndex(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip with id '\(clipStr)'.",
                    allowed: p.clips.map { $0.id.uuidString }
                )
            }
            targetClips = [(idx, p.clips[idx])]
        } else {
            targetClips = p.clips.enumerated().filter { !$0.element.hidden }.map { ($0.offset, $0.element) }
        }

        var out: [String: AssistantJSON] = [
            "revision": .int(video.revision),
        ]

        // Rows by clip, [source from, source to, timeline from]: a long talk has hundreds.
        let heard = targetClips.filter { !$0.clip.isPhoto && $0.clip.hold == nil }
        var truncated: [AssistantJSON] = []
        func byClip(_ kind: String, _ rows: (VideoClip) -> [[AssistantJSON]]?, from label: ((VideoClip) -> String)? = nil) {
            var left = Self.momentLimit, items: [AssistantJSON] = [], unknown: [AssistantJSON] = [], cut = false
            for (_, c) in heard {
                guard let all = rows(c) else {
                    unknown.append(.string(c.id.uuidString))
                    continue
                }
                if all.count > left { cut = true }
                let kept = all.prefix(left)
                left -= kept.count
                guard !kept.isEmpty else { continue }
                var item: [String: AssistantJSON] = [
                    "clip": .string(c.id.uuidString),
                    "name": .string(c.name),
                    "ranges": .array(kept.map { .array($0) }),
                ]
                if let label { item["from"] = .string(label(c)) }
                items.append(.object(item))
            }
            out[kind] = .array(items)
            if !unknown.isEmpty { out["\(kind)_not_analysed"] = .array(unknown) }
            if cut { truncated.append(.string(kind)) }
        }
        func row(_ c: VideoClip, _ a: Double, _ b: Double) -> [AssistantJSON] {
            let start = p.clips.firstIndex { $0.id == c.id }.map { starts[$0] } ?? 0
            return [.seconds(a), .seconds(b), .seconds(start + c.offset(ofSource: a))]
        }

        if kindSet.contains("pauses") {
            out["min_pause"] = .seconds(minPause)
            byClip("pauses", { c in
                // The words first: the speech finder is made for ducking music, so it is a second wide of the mark and joins
                // speech over short pauses (a silence of 3 s came out as 1.75 s, one of 1.5 s not at all).
                let spans = p.transcripts[c.path].map { $0.words.map { ($0.from, $0.to) } }
                    ?? p.speech[c.path].map { $0.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil } }
                return spans.map { Self.pauses(in: $0, from: c.sourceIn, to: c.sourceOut, minDuration: minPause).map { row(c, $0.0, $0.1) } }
            }, from: { p.transcripts[$0.path] != nil ? "transcript" : "speech" })
        }
        if kindSet.contains("speech") {
            byClip("speech", { c in
                p.speech[c.path]?.compactMap { s in
                    guard s.count == 2 else { return nil }
                    let a = max(s[0], c.sourceIn), b = min(s[1], c.sourceOut)
                    return b > a + 1e-6 ? row(c, a, b) : nil
                }
            })
        }
        if kindSet.contains("drops") {
            byClip("drops", { c in
                guard let info = video.drops[c.path] ?? video.gaps[c.path] else { return nil }
                return (info.holes(from: c.sourceIn, to: c.sourceOut) + info.long(from: c.sourceIn, to: c.sourceOut))
                    .sorted { $0.from < $1.from }
                    .map { row(c, max($0.from, c.sourceIn), min($0.to, c.sourceOut)) + [.int($0.missing)] }
            })
        }
        if kindSet.contains("beats") {
            var left = Self.momentLimit, tracks: [AssistantJSON] = [], unknown: [AssistantJSON] = []
            for a in p.audio where !a.isVoice {
                guard video.beats[a.path] != nil else {
                    unknown.append(.string(a.id.uuidString))
                    continue
                }
                let all = video.beatTimes(of: a, until: p.duration)
                if all.count > left, !truncated.contains(.string("beats")) { truncated.append(.string("beats")) }
                let kept = all.prefix(left)
                left -= kept.count
                var entry: [String: AssistantJSON] = [
                    "audio": .string(a.id.uuidString),
                    "name": .string(a.name),
                    "times": .array(kept.map { .seconds($0) }),
                ]
                if let bpm = video.beatGrids[a.path]?.bpm { entry["bpm"] = .seconds(bpm) }
                tracks.append(.object(entry))
            }
            out["beats"] = .array(tracks)
            if !unknown.isEmpty { out["beats_not_analysed"] = .array(unknown) }
        }
        if !truncated.isEmpty { out["truncated"] = .array(truncated) }
        return .object(out)
    }

    /** Complement of [speech] intervals inside [from]...[to] that last at least [minDuration] seconds. */
    static func pauses(in speech: [(Double, Double)], from: Double, to: Double, minDuration: Double) -> [(Double, Double)] {
        guard to > from else { return [] }
        let clipped = speech
            .map { (max($0.0, from), min($0.1, to)) }
            .filter { $0.1 > $0.0 + 1e-6 }
            .sorted { $0.0 < $1.0 }

        var merged: [(Double, Double)] = []
        for s in clipped {
            if let last = merged.last, s.0 <= last.1 + 1e-6 {
                merged[merged.count - 1].1 = max(last.1, s.1)
            } else {
                merged.append(s)
            }
        }

        var gaps: [(Double, Double)] = []
        var cursor = from
        for s in merged {
            if s.0 - cursor >= minDuration - 1e-6 {
                gaps.append((cursor, s.0))
            }
            cursor = max(cursor, s.1)
        }
        if to - cursor >= minDuration - 1e-6 {
            gaps.append((cursor, to))
        }
        return gaps
    }

    // MARK: - rawboy_jobs

    private func handleJobs(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["action", "job", "seconds"])
        let host = try requireHost()
        let action = try requiredString(args, "action", allowed: AssistantCatalog.jobActions)

        switch action {
        case "list":
            if let rawJob = args["job"], rawJob != .null {
                throw AssistantError(code: .invalid, message: "Argument 'job' is not allowed when action is 'list'.")
            }
            if let rawSec = args["seconds"], rawSec != .null {
                throw AssistantError(code: .invalid, message: "Argument 'seconds' is not allowed when action is 'list'.")
            }
            let list = host.jobs.list().map { $0.toJSON(includeResult: false) }
            return .object([
                "revision": .int(host.videoModel.revision),
                "jobs": .array(list),
            ])

        case "wait":
            let jobID = try requiredString(args, "job")
            let seconds = try optionalDouble(args, "seconds") ?? Self.defaultWaitSeconds
            guard seconds > 0, seconds <= Self.maxWaitSeconds else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'seconds' must be > 0 and <= \(Int(Self.maxWaitSeconds))."
                )
            }
            let jobs = host.jobs
            guard let snap = await jobs.wait(id: jobID, seconds: seconds) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No job with id '\(jobID)'.",
                    allowed: jobs.list().map(\.id)
                )
            }
            return snap.toJSON(includeResult: true)

        case "cancel":
            let jobID = try requiredString(args, "job")
            if let rawSec = args["seconds"], rawSec != .null {
                throw AssistantError(code: .invalid, message: "Argument 'seconds' is not allowed when action is 'cancel'.")
            }
            guard let snap = host.jobs.cancel(id: jobID, reason: "Cancelled by client.") else {
                throw AssistantError(
                    code: .not_found,
                    message: "No job with id '\(jobID)'.",
                    allowed: host.jobs.list().map(\.id)
                )
            }
            return snap.toJSON(includeResult: snap.result != nil)

        default:
            throw AssistantError(code: .invalid, message: "Invalid action '\(action)'.", allowed: AssistantCatalog.jobActions)
        }
    }

    // MARK: - video_describe

    private struct DescribeSample: Sendable {
        let clipIndex: Int
        let clip: VideoClip
        let resolvedSource: VideoSourceFormat
        let sourceTime: Double
        let timelineTime: Double
        let allowNote: Bool
        /** The clips and overlays in the picture, whose covers decide about the note. */
        let shown: Set<UUID>
    }

    /** Whether free words about a picture with the clips [shown] may go out. */
    private static func mayNote(_ p: VideoProject, _ shown: Set<UUID>, freely: Bool) -> Bool {
        freely || (p.autoCover == nil && !(p.clips + p.overlays.map(\.clip)).contains { shown.contains($0.id) && !$0.covers.isEmpty })
    }

    private func checkRoom(_ jobs: AssistantJobs) throws {
        guard jobs.activeCount < AssistantJobs.maxRunning else {
            throw AssistantError(code: .app_busy, message: "\(AssistantJobs.maxRunning) jobs are running already. Wait for one with rawboy_jobs, or cancel it.")
        }
    }

    private func handleDescribe(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["clip", "from", "to", "every"])
        let host = try requireHost()
        let video = host.videoModel

        guard let describer = host.describer else {
            throw AssistantError(code: .unavailable, message: "Frame description is not available in this host.")
        }
        if let reason = describer.unavailableReason {
            throw AssistantError(code: .unavailable, message: reason)
        }
        guard describer.isModelInstalled else {
            throw AssistantError(code: .unavailable, message: DescribeModelSpec.downloadGuidance)
        }

        let clipArg = try optionalString(args, "clip")
        let fromArg = try optionalDouble(args, "from")
        let toArg = try optionalDouble(args, "to")
        let everyArg = try optionalDouble(args, "every")

        if clipArg == nil {
            for (k, v) in [("from", fromArg), ("to", toArg), ("every", everyArg)] where v != nil {
                throw AssistantError(code: .invalid, message: "Argument '\(k)' requires 'clip'.")
            }
        }
        if let everyArg, everyArg <= 0 {
            throw AssistantError(code: .invalid, message: "Argument 'every' must be > 0.")
        }
        if let fromArg, fromArg < 0 {
            throw AssistantError(code: .invalid, message: "Argument 'from' must be >= 0.")
        }
        if let toArg, toArg < 0 {
            throw AssistantError(code: .invalid, message: "Argument 'to' must be >= 0.")
        }
        if let fromArg, let toArg, toArg < fromArg {
            throw AssistantError(code: .invalid, message: "Argument 'to' must be >= 'from'.")
        }

        let projectSnapshot = video.project
        let materialSnapshot = video.material
        let startToken = video.projectToken
        let startRevision = video.revision
        let describeFreely = host.describeFreely
        let starts = projectSnapshot.starts

        var samples: [DescribeSample] = []

        func add(_ idx: Int, _ c: VideoClip, _ resolved: VideoSourceFormat, source: Double, timeline: Double) {
            let shown = Set([c.id] + FrameDescriptionCache.clipsShown(projectSnapshot, at: timeline).map(\.id)
                + FrameDescriptionCache.overlaysShown(projectSnapshot, at: timeline).map(\.clip.id))
            samples.append(DescribeSample(clipIndex: idx, clip: c, resolvedSource: resolved, sourceTime: source, timelineTime: timeline,
                                          allowNote: Self.mayNote(projectSnapshot, shown, freely: describeFreely), shown: shown))
        }

        if let clipArg {
            let uuid = try parseUUID(clipArg, field: "clip")
            guard let idx = projectSnapshot.clips.firstIndex(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip with id '\(clipArg)'.",
                    allowed: projectSnapshot.clips.map { $0.id.uuidString }
                )
            }
            let c = projectSnapshot.clips[idx]
            guard !c.hidden else {
                throw AssistantError(code: .invalid, message: "Clip '\(c.name)' is hidden on the main timeline.")
            }
            let resolved = video.resolvedSource(c)
            if c.isPhoto || c.hold != nil {
                if let fromArg, fromArg < c.sourceIn - 1e-6 || fromArg > c.sourceOut + 1e-6 {
                    throw AssistantError(code: .invalid, message: "Argument 'from' (\(fromArg)) is outside clip range [\(AssistantJSON.round3(c.sourceIn)), \(AssistantJSON.round3(c.sourceOut))].")
                }
                if let toArg, toArg < c.sourceIn - 1e-6 || toArg > c.sourceOut + 1e-6 {
                    throw AssistantError(code: .invalid, message: "Argument 'to' (\(toArg)) is outside clip range [\(AssistantJSON.round3(c.sourceIn)), \(AssistantJSON.round3(c.sourceOut))].")
                }
                add(idx, c, resolved, source: c.sourceIn, timeline: starts[idx] + c.duration / 2)
            } else {
                let startSec = fromArg ?? c.sourceIn
                let endSec = toArg ?? c.sourceOut
                if startSec < c.sourceIn - 1e-6 || startSec > c.sourceOut + 1e-6 {
                    throw AssistantError(code: .invalid, message: "Argument 'from' (\(startSec)) is outside clip range [\(AssistantJSON.round3(c.sourceIn)), \(AssistantJSON.round3(c.sourceOut))].")
                }
                if endSec < c.sourceIn - 1e-6 || endSec > c.sourceOut + 1e-6 {
                    throw AssistantError(code: .invalid, message: "Argument 'to' (\(endSec)) is outside clip range [\(AssistantJSON.round3(c.sourceIn)), \(AssistantJSON.round3(c.sourceOut))].")
                }
                let step = everyArg ?? DescribeModelSpec.defaultEverySeconds
                var t = startSec
                while t <= endSec + 1e-6 {
                    let st = min(t, endSec)
                    let tl = starts[idx] + c.offset(ofSource: st)
                    add(idx, c, resolved, source: st, timeline: tl)
                    if samples.count > DescribeModelSpec.maxFramesPerCall {
                        throw AssistantError(
                            code: .invalid,
                            message: "At most \(DescribeModelSpec.maxFramesPerCall) frames can be described per call; pass a narrower 'from'/'to' range or a larger 'every' interval."
                        )
                    }
                    t += step
                }
            }
        } else {
            let visible = projectSnapshot.clips.enumerated().filter { !$0.element.hidden }
            guard !visible.isEmpty else {
                throw AssistantError(code: .invalid, message: "The timeline has no visible clips to describe.")
            }
            guard visible.count <= DescribeModelSpec.maxFramesPerCall else {
                throw AssistantError(
                    code: .invalid,
                    message: "At most \(DescribeModelSpec.maxFramesPerCall) frames can be described per call (this timeline has \(visible.count) visible clips); pass 'clip' to describe one clip at a time."
                )
            }
            for (idx, c) in visible {
                let resolved = video.resolvedSource(c)
                let tl = starts[idx] + c.duration / 2
                let st = (c.isPhoto || c.hold != nil) ? c.sourceIn : c.sourceTime(at: c.duration / 2)
                add(idx, c, resolved, source: st, timeline: tl)
            }
        }

        let cache = host.describeCache
        let jobs = host.jobs
        try checkRoom(jobs)
        let label = clipArg != nil
            ? "Describe \(samples[0].clip.name) (\(samples.count) frame\(samples.count == 1 ? "" : "s"))"
            : "Describe \(samples.count) clip\(samples.count == 1 ? "" : "s")"
        let capturedSamples = samples

        let snap = jobs.start(kind: "describe", label: label) { [weak self] jobID, work in
            try await video.inQueue("Claude: Describing clips", work: work) { [weak self] () async throws -> AssistantJSON in
                // 1. Compute cache keys off @MainActor (file stat + SHA-256).
                var keys: [String?] = []
                keys.reserveCapacity(capturedSamples.count)
                var results = [FrameDescription?](repeating: nil, count: capturedSamples.count)
                var missIndices: [Int] = []

                for (i, sample) in capturedSamples.enumerated() {
                    try work.check()
                    let key = FrameDescriptionCache.pictureKey(
                        project: projectSnapshot,
                        clip: sample.clip,
                        resolvedSource: sample.resolvedSource,
                        sourceTime: sample.sourceTime,
                        timelineTime: sample.timelineTime,
                        allowNote: sample.allowNote
                    )
                    keys.append(key)
                    if let key, let cached = cache.get(key) {
                        results[i] = sample.allowNote ? cached : cached.withoutNote()
                    } else {
                        missIndices.append(i)
                    }
                }

                // 2. Render only cache-miss frames through the shared finished-frame renderer (off @MainActor).
                if !missIndices.isEmpty {
                    jobs.updateProgress(id: jobID, progress: 0.05, detail: "Rendering \(missIndices.count) frame\(missIndices.count == 1 ? "" : "s")")
                    let missTimes = missIndices.map { capturedSamples[$0].timelineTime }
                    let images = try await VideoEditorModel.renderFrames(
                        project: projectSnapshot,
                        material: materialSnapshot,
                        times: missTimes,
                        maxLongSide: DescribeModelSpec.maxLongSide,
                        // Slowed parts whose in-between frames aren't made yet are good enough to describe.
                        allowStaleBetween: true,
                        work: work
                    )
                    guard images.count == missIndices.count else {
                        throw AssistantError(code: .failed, message: "Could not render all requested frames.")
                    }

                    for (pos, sampleIdx) in missIndices.enumerated() {
                        try work.check()
                        let sample = capturedSamples[sampleIdx]
                        jobs.updateProgress(
                            id: jobID,
                            progress: 0.1 + 0.85 * Double(pos) / Double(missIndices.count),
                            detail: "Describing \(sample.clip.name) (\(pos + 1)/\(missIndices.count))"
                        )
                        if let desc = try await FrameDescriberRunner.describe(
                            image: images[pos],
                            using: describer,
                            allowNote: sample.allowNote,
                            work: work
                        ) {
                            let filtered = sample.allowNote ? desc : desc.withoutNote()
                            results[sampleIdx] = filtered
                            if let key = keys[sampleIdx] { cache.set(key, value: filtered) }
                        } else {
                            results[sampleIdx] = nil
                        }
                    }
                }

                // 3. The switch, Stop, the project and the covers may have changed meanwhile: what holds now decides.
                let noteNow: [Bool]? = await MainActor.run { [weak self] in
                    guard let host = self?.host, host.isAssistantEnabled, !host.isStopped, host.videoModel.projectToken == startToken else { return nil }
                    return capturedSamples.map { $0.allowNote && Self.mayNote(host.videoModel.project, $0.shown, freely: host.describeFreely) }
                }
                guard let noteNow else { throw CancellationError() }
                try work.check()

                // 4. Group results by clip for compact output.
                var clipGroups: [AssistantJSON] = []
                var unreadableCount = 0
                var omitted: [String] = []
                var i = 0
                while i < capturedSamples.count {
                    let clipID = capturedSamples[i].clip.id
                    let clipName = capturedSamples[i].clip.name
                    var frameRows: [AssistantJSON] = []
                    while i < capturedSamples.count, capturedSamples[i].clip.id == clipID {
                        let s = capturedSamples[i]
                        var row: [String: AssistantJSON] = [
                            "source": .seconds(s.sourceTime),
                            "timeline": .seconds(s.timelineTime),
                        ]
                        if let desc = results[i] {
                            row["description"] = desc.toJSON(includeNote: noteNow[i])
                        } else {
                            row["unreadable"] = .bool(true)
                            unreadableCount += 1
                        }
                        if !noteNow[i], omitted.last != clipID.uuidString { omitted.append(clipID.uuidString) }
                        frameRows.append(.object(row))
                        i += 1
                    }
                    clipGroups.append(.object([
                        "clip": .string(clipID.uuidString),
                        "name": .string(clipName),
                        "frames": .array(frameRows),
                    ]))
                }

                var out: [String: AssistantJSON] = [
                    "revision": .int(startRevision),
                    "clips": .array(clipGroups),
                ]
                if !omitted.isEmpty {
                    out["notes_omitted"] = .array(omitted.map { .string($0) })
                }
                if unreadableCount > 0 {
                    out["unreadable_count"] = .int(unreadableCount)
                }
                return .object(out)
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "frames": .int(samples.count),
        ])
    }

    // MARK: - video_analyse

    private struct TranscribeTarget: Sendable {
        let id: UUID
        let isAudio: Bool
        let name: String
        let path: String
    }

    private func handleAnalyse(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["what", "clip", "language", "parts", "look", "at", "version"])
        let what = try requiredString(args, "what", allowed: AssistantCatalog.analyseKinds)
        switch what {
        case "transcribe":
            for disallowed in ["parts", "look", "at", "version"] where args[disallowed] != nil && args[disallowed] != .null {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument '\(disallowed)' is not allowed when 'what' is 'transcribe'.",
                    allowed: ["clip", "instance", "language", "what"]
                )
            }
            return try handleAnalyseTranscribe(args)
        case "find_covers":
            for disallowed in ["language", "at", "version"] where args[disallowed] != nil && args[disallowed] != .null {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument '\(disallowed)' is not allowed when 'what' is 'find_covers'.",
                    allowed: ["clip", "instance", "look", "parts", "what"]
                )
            }
            return try handleAnalyseFindCovers(args)
        case "follow":
            for disallowed in ["language", "parts", "look"] where args[disallowed] != nil && args[disallowed] != .null {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument '\(disallowed)' is not allowed when 'what' is 'follow'.",
                    allowed: ["at", "clip", "instance", "version", "what"]
                )
            }
            return try handleAnalyseFollow(args)
        default:
            throw AssistantError(code: .invalid, message: "Invalid analysis kind '\(what)'.", allowed: AssistantCatalog.analyseKinds)
        }
    }

    private func handleAnalyseTranscribe(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel

        guard let captioner = video.captioner else {
            throw AssistantError(code: .unavailable, message: "Speech transcription is not available in this host.")
        }

        var language: String?
        if let rawLang = try optionalString(args, "language") {
            let trimmed = rawLang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let valid = (trimmed.count == 2 || trimmed.count == 3) && trimmed.allSatisfy { $0 >= "a" && $0 <= "z" }
            guard valid else {
                throw AssistantError(code: .invalid, message: "Argument 'language' must be a two-letter ISO language code (e.g. 'en', 'uk').")
            }
            language = trimmed
        }

        let p = video.project
        let startToken = video.projectToken
        let clipArg = try optionalString(args, "clip")

        var targets: [TranscribeTarget] = []
        var alreadyTranscribed: [String] = []
        var skipped: [AssistantJSON] = []
        /** The words may have been corrected by hand: only naming the language writes them down again. */
        func known(_ path: String) -> Bool { p.transcripts[path] != nil && language == nil }

        if let clipArg {
            let uuid = try parseUUID(clipArg, field: "clip")
            if let c = p.clips.first(where: { $0.id == uuid }) {
                if c.isPhoto || c.hold != nil {
                    throw AssistantError(code: .invalid, message: "Clip '\(c.name)' is a photo or freeze frame and has no speech to transcribe.")
                }
                if let media = video.material.media[c.path], media.audio == nil {
                    throw AssistantError(code: .invalid, message: "Clip '\(c.name)' has no audio track.")
                }
                if known(c.path) { alreadyTranscribed.append(c.id.uuidString) } else {
                    targets.append(TranscribeTarget(id: c.id, isAudio: false, name: c.name, path: c.path))
                }
            } else if let a = p.audio.first(where: { $0.id == uuid }) {
                if let media = video.material.media[a.path], media.audio == nil {
                    throw AssistantError(code: .invalid, message: "Audio track '\(a.name)' has no audio stream.")
                }
                if known(a.path) { alreadyTranscribed.append(a.id.uuidString) } else {
                    targets.append(TranscribeTarget(id: a.id, isAudio: true, name: a.name, path: a.path))
                }
            } else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip or audio track with id '\(clipArg)'.",
                    allowed: p.clips.map { $0.id.uuidString } + p.audio.map { $0.id.uuidString }
                )
            }
        } else {
            var seenPaths = Set<String>()
            for c in p.clips where !c.hidden {
                if c.isPhoto || c.hold != nil {
                    skipped.append(.object(["clip": .string(c.id.uuidString), "reason": .string("photo_or_freeze")]))
                    continue
                }
                if let media = video.material.media[c.path], media.audio == nil {
                    skipped.append(.object(["clip": .string(c.id.uuidString), "reason": .string("no_audio")]))
                    continue
                }
                if p.transcripts[c.path] != nil {
                    alreadyTranscribed.append(c.id.uuidString)
                    continue
                }
                if seenPaths.insert(c.path).inserted {
                    targets.append(TranscribeTarget(id: c.id, isAudio: false, name: c.name, path: c.path))
                }
            }
            for a in p.audio where a.isVoice {
                if p.transcripts[a.path] != nil {
                    alreadyTranscribed.append(a.id.uuidString)
                    continue
                }
                if seenPaths.insert(a.path).inserted {
                    targets.append(TranscribeTarget(id: a.id, isAudio: true, name: a.name, path: a.path))
                }
            }
            if targets.isEmpty && alreadyTranscribed.isEmpty {
                throw AssistantError(code: .invalid, message: "No visible clips or voice-overs with sound to transcribe.")
            }
        }

        let jobs = host.jobs
        try checkRoom(jobs)
        let label = targets.count == 1
            ? "Transcribe \(targets[0].name)"
            : "Transcribe \(targets.count) clip\(targets.count == 1 ? "" : "s")"
        let capturedTargets = targets
        let capturedAlready = alreadyTranscribed
        let capturedSkipped = skipped
        let capturedLang = language

        let snap = jobs.start(kind: "transcribe", label: label) { [weak self] jobID, work in
            try await video.inQueue("Claude: Transcribing", work: work) { [weak self] () async throws -> AssistantJSON in
                var produced: [(target: TranscribeTarget, transcript: VideoTranscript)] = []
                var failed: [AssistantJSON] = []
                var trouble = ""

                for (index, target) in capturedTargets.enumerated() {
                    try work.check()
                    let baseProgress = Double(index) / Double(max(1, capturedTargets.count))
                    let sliceWidth = 1.0 / Double(max(1, capturedTargets.count))
                    jobs.updateProgress(id: jobID, progress: baseProgress, detail: "Transcribing \(target.name)")

                    let url = URL(fileURLWithPath: target.path)
                    let itemWork = VideoWork()
                    let cancelBridge = Task {
                        while !Task.isCancelled {
                            if work.isCancelled { itemWork.cancel(); return }
                            try? await Task.sleep(nanoseconds: 50_000_000)
                        }
                    }
                    defer { cancelBridge.cancel() }

                    do {
                        let transcript = try await captioner.transcribe(url, language: capturedLang, work: itemWork) { status in
                            let p = baseProgress + sliceWidth * itemWork.progress
                            jobs.updateProgress(id: jobID, progress: p, detail: status)
                        }
                        try work.check()
                        produced.append((target, transcript))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        try work.check()
                        // One file that can't be read doesn't cost the others their words.
                        trouble = error.localizedDescription
                        failed.append(.object([target.isAudio ? "audio" : "clip": .string(target.id.uuidString), "message": .string(trouble)]))
                    }
                }
                if produced.isEmpty, !failed.isEmpty { throw AssistantError(code: .failed, message: "Nothing could be transcribed: \(trouble)") }
                let capturedFailed = failed

                // Apply transcripts atomically on @MainActor in ONE labelled undo step (never setting burnIn, never via learn).
                let finalProduced = produced
                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    // Everything that cancels a job does so on the main actor, so from here to `finish` nothing can.
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    // A drag works everything out again from where it began, and would lose this.
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while transcription was running; transcripts were not applied."
                        ))
                    }

                    var kept: [(target: TranscribeTarget, transcript: VideoTranscript)] = []
                    var removedIDs: [String] = []
                    for item in finalProduced {
                        let exists: Bool
                        if item.target.isAudio {
                            exists = video.project.audio.contains { $0.id == item.target.id && $0.path == item.target.path }
                        } else {
                            exists = video.project.clips.contains { $0.id == item.target.id && $0.path == item.target.path }
                        }
                        if exists {
                            kept.append(item)
                        } else {
                            removedIDs.append(item.target.id.uuidString)
                        }
                    }

                    if !kept.isEmpty {
                        let undoLabel = kept.count == 1
                            ? "Claude: transcribe \(kept[0].target.name)"
                            : "Claude: transcribe \(kept.count) clips"
                        video.keep(Dictionary(kept.map { ($0.target.path, $0.transcript) }) { _, new in new }, burnIn: false, label: undoLabel, byAssistant: true)
                    }

                    let transcribedRows: [AssistantJSON] = kept.map { item in
                        .object([
                            item.target.isAudio ? "audio" : "clip": .string(item.target.id.uuidString),
                            "name": .string(item.target.name),
                            "language": .string(item.transcript.language),
                            "words": .int(item.transcript.words.count),
                        ])
                    }
                    var out: [String: AssistantJSON] = [
                        "revision": .int(video.revision),
                        "transcribed": .array(transcribedRows),
                    ]
                    if !capturedAlready.isEmpty {
                        out["already_transcribed"] = .array(capturedAlready.map { .string($0) })
                    }
                    if !capturedSkipped.isEmpty {
                        out["skipped"] = .array(capturedSkipped)
                    }
                    if !removedIDs.isEmpty {
                        out["removed_clips"] = .array(removedIDs.map { .string($0) })
                    }
                    if !capturedFailed.isEmpty { out["failed"] = .array(capturedFailed) }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }
                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }

                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "targets": .int(targets.count),
        ])
    }

    private func handleAnalyseFindCovers(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel
        let p = video.project

        let clipStr = try requiredString(args, "clip")
        let requestedUUID = try parseUUID(clipStr, field: "clip")
        let partsStr = try requiredString(args, "parts", allowed: AssistantCatalog.coverSearchParts)
        guard let search = VideoBodySearch(rawValue: partsStr) else {
            throw AssistantError(code: .invalid, message: "Invalid value '\(partsStr)' for 'parts'.", allowed: AssistantCatalog.coverSearchParts)
        }

        let coverKind: VideoCoverKind
        if let lookStr = try optionalString(args, "look") {
            guard let k = VideoCoverKind(rawValue: lookStr) else {
                throw AssistantError(code: .invalid, message: "Invalid value '\(lookStr)' for 'look'.", allowed: AssistantCatalog.coverKinds)
            }
            coverKind = k
        } else {
            coverKind = video.coverKind
        }

        let targetClip: VideoClip
        if let c = p.clips.first(where: { $0.id == requestedUUID }) {
            targetClip = c
        } else if let o = p.overlays.first(where: { $0.id == requestedUUID || $0.clip.id == requestedUUID }) {
            guard o.light == nil else {
                throw AssistantError(code: .invalid, message: "Light overlay has no footage to look through for covers.")
            }
            targetClip = o.clip
        } else {
            let allowed = (p.clips.map(\.id) + p.overlays.filter { $0.light == nil }.map(\.id))
                .prefix(Self.maxErrorListEntries).map(\.uuidString)
            throw AssistantError(
                code: .not_found,
                message: "No clip or footage overlay with id '\(clipStr)'.",
                allowed: allowed
            )
        }

        let jobs = host.jobs
        try checkRoom(jobs)

        let partPhrase: String
        switch search {
        case .faces: partPhrase = "faces"
        case .intimate: partPhrase = "private parts"
        case .both: partPhrase = "faces and private parts"
        case .chests: partPhrase = "chests"
        case .groins: partPhrase = "groins"
        }

        let startToken = video.projectToken
        let startClip = targetClip
        let reportedID = requestedUUID
        let targetClipID = targetClip.id
        let hasFakeFinder = video.coverFinder != nil || video.coverFinderWithDetection != nil
        let existingMedia = video.material.media
        let label = "looking for \(partPhrase) in \(startClip.name)"

        let snap = jobs.start(kind: "find_covers", label: label) { [weak self] jobID, work in
            try await video.inQueue("Claude: Looking for what to cover", work: work) { [weak self] () async throws -> AssistantJSON in
                try work.check()
                if !hasFakeFinder && !startClip.isPhoto && existingMedia[startClip.path] == nil {
                    let url = URL(fileURLWithPath: startClip.path)
                    let loaded: VideoMedia
                    do {
                        loaded = try await VideoMedia.load(url)
                    } catch {
                        throw AssistantError(code: .unavailable, message: "Cannot open \(startClip.name): \(error.localizedDescription)")
                    }
                    try work.check()
                    await MainActor.run { [weak self] in
                        guard let v = self?.host?.videoModel, v.projectToken == startToken else { return }
                        if v.material.media[startClip.path] == nil { v.material.media[startClip.path] = loaded }
                    }
                }

                let finds: VideoCoverFinds
                do {
                    guard let videoRef = await MainActor.run(body: { [weak self] in self?.host?.videoModel }) else {
                        throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
                    }
                    finds = try await videoRef.find(search.parts, in: startClip, work: work, showInWorks: false)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: "Cannot look through \(startClip.name): \(error.localizedDescription)")
                }
                try work.check()

                let candidates: [VideoCover] = await MainActor.run { [weak self] in
                    guard let v = self?.host?.videoModel else { return [] }
                    return v.covers(finds, in: startClip) { .automatic(coverKind) }.map { raw in
                        var c = raw
                        c.own = true
                        return c
                    }
                }

                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while looking for covers; nothing was added."
                        ))
                    }
                    guard let current = video.project.clip(targetClipID), current.hasPicture(of: startClip) else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "\(startClip.name) was removed, turned, mirrored or replaced while looking for covers; nothing was added."
                        ))
                    }

                    var candidateProject = video.project
                    var added: [VideoCover] = []
                    candidateProject.changeClip(targetClipID) { c in
                        added = c.addCovers(candidates)
                    }

                    // Check crowded covers across Main and every version, even where covers are currently switched off.
                    if !added.isEmpty {
                        let versionIDs: [UUID?] = [nil] + candidateProject.versions.map { Optional($0.id) }
                        for vID in versionIDs {
                            var checkP = candidateProject.applied(vID)
                            checkP.coversShown = true
                            if let crowded = checkP.crowdedCovers().first(where: { $0.clip.id == targetClipID }) {
                                let vName = vID.flatMap { id in candidateProject.versions.first { $0.id == id }?.name } ?? "Main"
                                return .failure(AssistantError(
                                    code: .not_allowed,
                                    message: "Adding covers would put more than \(VideoCover.most) covers on screen at once on '\(crowded.clip.name)' at \(AssistantJSON.round3(crowded.at)) s (in \(vName)); nothing was added."
                                ))
                            }
                        }
                    }

                    if !added.isEmpty {
                        let undoLabel = "Claude: find \(partPhrase) in \(startClip.name)"
                        video.edit(nil, carry: false, label: undoLabel, byAssistant: true) { $0 = candidateProject }
                    }

                    var coversOffWhere: [String] = []
                    if !video.project.coversShown { coversOffWhere.append("Main") }
                    for v in video.project.versions where !v.coversShown { coversOffWhere.append(v.name) }

                    var countByPart: [String: Int] = [:]
                    var addedRows: [AssistantJSON] = []
                    for cov in added {
                        let partName = cov.found?.rawValue ?? "other"
                        countByPart[partName, default: 0] += 1
                        addedRows.append(.object([
                            "id": .string(cov.id.uuidString),
                            "part": .string(partName),
                            "kind": .string(cov.kind.rawValue),
                            "first_seen": .seconds(cov.firstSeen),
                        ]))
                    }

                    let missNote = "RawBoy can miss close-ups, small, dark or half-hidden people; watch the clip through to check. Signs and other things are covered by the user by hand."
                    let note: String
                    if finds.found.isEmpty {
                        note = "\(search.nothing) in \(startClip.name). \(missNote)"
                    } else if added.isEmpty {
                        note = "Everything found in \(startClip.name) was already covered at least as well. \(missNote)"
                    } else {
                        note = missNote
                    }

                    var out: [String: AssistantJSON] = [
                        "revision": .int(video.revision),
                        "clip": .string(reportedID.uuidString),
                        "parts": .string(search.rawValue),
                        "added_count": .int(added.count),
                        "added_by_part": .object(countByPart.mapValues { .int($0) }),
                        "added": .array(addedRows),
                        "note": .string(note),
                    ]
                    let alreadyCovered = candidates.count - added.count
                    if alreadyCovered > 0 {
                        out["already_covered_count"] = .int(alreadyCovered)
                    }
                    if !coversOffWhere.isEmpty {
                        out["warnings"] = .array([
                            .string("Covers are switched off in: \(coversOffWhere.joined(separator: ", ")). The covers were still added but won't show there until the user switches covers on."),
                        ])
                    }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "clip": .string(reportedID.uuidString),
        ])
    }

    private func handleAnalyseFollow(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel
        let p = video.project

        let clipStr = try requiredString(args, "clip")
        let clipUUID = try parseUUID(clipStr, field: "clip")
        guard let clip = p.clips.first(where: { $0.id == clipUUID }) else {
            if p.overlays.contains(where: { $0.id == clipUUID || $0.clip.id == clipUUID }) {
                throw AssistantError(code: .invalid, message: "Overlays cannot be followed; choose a video clip on the main timeline.")
            }
            throw AssistantError(
                code: .not_found,
                message: "No clip with id '\(clipStr)'.",
                allowed: p.clips.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
            )
        }
        if clip.isPhoto {
            throw AssistantError(code: .invalid, message: "Cannot follow a subject in photo '\(clip.name)'; photos use framing or Ken Burns moves.")
        }
        if clip.hold != nil {
            throw AssistantError(code: .invalid, message: "Cannot follow a subject in freeze frame '\(clip.name)'; a held frame does not move.")
        }

        let sourceTime: Double
        if let atArg = try optionalDouble(args, "at") {
            guard atArg >= clip.sourceIn - 1e-6, atArg <= clip.sourceOut + 1e-6 else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'at' (\(AssistantJSON.round3(atArg))) is outside clip source range [\(AssistantJSON.round3(clip.sourceIn)), \(AssistantJSON.round3(clip.sourceOut))]."
                )
            }
            sourceTime = min(clip.sourceOut, max(clip.sourceIn, atArg))
        } else {
            sourceTime = clip.sourceTime(at: clip.duration / 2)
        }

        var versionUUID: UUID?
        if let versionStr = try optionalString(args, "version") {
            let uuid = try parseUUID(versionStr, field: "version")
            guard p.versions.contains(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No version with id '\(versionStr)'.",
                    allowed: p.versions.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                )
            }
            versionUUID = uuid
        }

        let jobs = host.jobs
        try checkRoom(jobs)

        let startToken = video.projectToken
        let startClip = clip
        let existingMedia = video.material.media
        let capturedVersion = versionUUID
        let label = "following in \(startClip.name)"

        let snap = jobs.start(kind: "follow", label: label) { [weak self] jobID, work in
            try await video.inQueue("Claude: Following", work: work) { [weak self] () async throws -> AssistantJSON in
                try work.check()
                let media: VideoMedia
                if let existing = existingMedia[startClip.path] {
                    media = existing
                } else {
                    let url = URL(fileURLWithPath: startClip.path)
                    do {
                        media = try await VideoMedia.load(url)
                    } catch {
                        throw AssistantError(code: .unavailable, message: "Cannot open \(startClip.name): \(error.localizedDescription)")
                    }
                    try work.check()
                    await MainActor.run { [weak self] in
                        guard let v = self?.host?.videoModel, v.projectToken == startToken else { return }
                        if v.material.media[startClip.path] == nil { v.material.media[startClip.path] = media }
                    }
                }

                let found: (subject: VideoFinder.Subject, track: VideoTrack)?
                do {
                    guard let videoRef = await MainActor.run(body: { [weak self] in self?.host?.videoModel }) else {
                        throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
                    }
                    found = try await videoRef.findSubjectFollow(for: startClip, media: media, at: sourceTime, work: work)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: "Could not follow subject in \(startClip.name): \(error.localizedDescription)")
                }
                try work.check()

                guard let result = found else {
                    throw AssistantError(
                        code: .failed,
                        message: "Nobody and nothing to follow was found in \(startClip.name) at \(AssistantJSON.round3(sourceTime)) s; nothing changed."
                    )
                }

                let followedKind: String
                switch result.subject {
                case .person: followedKind = "person"
                case .face: followedKind = "face"
                case .thing, .chest, .groin: followedKind = "something that draws the eye"
                }

                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while following; nothing changed."
                        ))
                    }
                    guard let current = video.project.clips.first(where: { $0.id == startClip.id }),
                          current.hasPicture(of: startClip)
                    else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "\(startClip.name) was removed, turned, mirrored or replaced while following; nothing changed."
                        ))
                    }
                    if let vID = capturedVersion, !video.project.versions.contains(where: { $0.id == vID }) {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "Version '\(vID.uuidString)' was removed while following; nothing changed."
                        ))
                    }

                    let undoLabel = "Claude: follow in \(startClip.name)"
                    video.edit(label: undoLabel, byAssistant: true) { p in
                        p.applyFollow(result.track, to: startClip.id, in: capturedVersion)
                    }

                    var out: [String: AssistantJSON] = [
                        "revision": .int(video.revision),
                        "clip": .string(startClip.id.uuidString),
                        "at": .seconds(sourceTime),
                        "followed": .string(followedKind),
                    ]
                    if let vID = capturedVersion {
                        out["version"] = .string(vID.uuidString)
                    }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "clip": .string(startClip.id.uuidString),
        ])
    }

    // MARK: - video_edit, video_undo, video_show

    /** Waits up to `dragWaitSeconds` while a mouse drag is in progress; re-checks enabled/stopped on each tick. */
    private func waitForDragToEnd(host: AssistantHost) async throws {
        let video = host.videoModel
        guard video.isDragging else { return }
        let deadline = Date().addingTimeInterval(dragWaitSeconds)
        while video.isDragging {
            if Task.isCancelled { throw CancellationError() }
            if !host.isAssistantEnabled {
                throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
            }
            if host.isStopped {
                throw AssistantError(code: .not_allowed, message: "Stopped by the user before any edit was applied; nothing changed.")
            }
            if Date() >= deadline {
                throw AssistantError(
                    code: .app_busy,
                    message: "A drag is in progress in RawBoy Desktop; wait until the user lets go and try again."
                )
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /** Loads look and film-stock ids off `@MainActor`, only if an edit needs them. */
    private func catalogContextIfNeeded(for operations: [AssistantJSON]) async throws -> AssistantEdits.CatalogContext {
        let needsCatalog = operations.contains { item in
            guard let obj = item.objectValue, obj["op"]?.stringValue == "grade" else { return false }
            let kind = obj["kind"]?.stringValue
            let hasChoice = obj["choice"] != nil && obj["choice"] != .null
            return kind == "look" || kind == "film" || hasChoice
        }
        guard needsCatalog else { return AssistantEdits.CatalogContext() }
        // Read anew each time: the user can add a LUT at any moment.
        return try await Task.detached(priority: .userInitiated) { () -> AssistantEdits.CatalogContext in
            let lib = LutRepository.library()
            let stocks: [FilmStock]
            do { stocks = try FilmStocks.all() } catch {
                throw AssistantError(code: .failed, message: "RawBoy Desktop couldn't read its film stocks; nothing changed.")
            }
            return AssistantEdits.CatalogContext(lookIDs: (lib.bundled + lib.user).map(\.id), filmStockIDs: stocks.map(\.id))
        }.value
    }

    /** Throws unless the client may change the project now, and it is the one the client read. */
    private func mayChange(_ host: AssistantHost, _ expectedRevision: Int) throws {
        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else {
            throw AssistantError(code: .not_allowed, message: "Stopped by the user in RawBoy Desktop; nothing changed.")
        }
        let video = host.videoModel
        guard !video.isDragging else {
            throw AssistantError(code: .app_busy, message: "A drag is in progress in RawBoy Desktop; wait until the user lets go and try again.")
        }
        guard video.revision == expectedRevision else {
            throw AssistantError(
                code: .stale,
                message: "Project changed since revision \(expectedRevision); current revision is \(video.revision). Read the timeline again before retrying."
            )
        }
    }

    private func handleEdit(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["expected_revision", "label", "operations"])
        let host = try requireHost()
        let expectedRevision = try requiredInt(args, "expected_revision")
        let rawLabel = try requiredString(args, "label")
        let cleanLabel = try AssistantSanitize.sanitizeLabel(rawLabel)
        let menuLabel = AssistantSanitize.claudeLabel(cleanLabel)

        guard let rawOps = args["operations"], rawOps != .null, let ops = rawOps.arrayValue, !ops.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'operations' must be a non-empty array of operation objects.")
        }

        let callToken = host.beginCall(label: menuLabel)
        defer { host.endCall(callToken) }

        let video = host.videoModel
        var catalog = try await catalogContextIfNeeded(for: ops)
        // Read remembered Auto Cover preferences without writing them; Detection is never lower than standard.
        catalog.defaultAutoCoverKind = video.rememberedAutoCoverKind
        catalog.defaultAutoCoverDetection = max(VideoCoverDetection.standard, video.rememberedAutoCoverDetection)

        // Worked out on a copy away from the main actor (seconds for hundreds of operations), then put in if nothing has
        // changed meanwhile. The checks and the edit have no `await` between them: Stop comes before the whole edit or after it.
        var done: (outcome: AssistantEdits.Outcome, changed: Bool)?
        for _ in 0..<5 where done == nil {
            try await waitForDragToEnd(host: host)
            try mayChange(host, expectedRevision)
            let base = video.project
            let capturedCatalog = catalog
            let outcome = try await Task.detached(priority: .userInitiated) {
                try AssistantEdits.apply(ops, to: base, catalog: capturedCatalog)
            }.value
            if video.isDragging { continue }
            try mayChange(host, expectedRevision)
            // The same revision, but something was found out about the clips in the background: that must not get lost.
            guard video.project == base else { continue }
            let changed = outcome.project != base
            if changed {
                if outcome.project.autoCover != base.autoCover { video.coverTrouble = [:] }
                video.edit(nil, carry: false, label: menuLabel, byAssistant: true) { $0 = outcome.project }
            }
            done = (outcome, changed)
        }
        guard let (outcome, changed) = done else {
            throw AssistantError(code: .app_busy, message: "RawBoy Desktop is still looking through the clips; nothing changed. Try again in a few seconds.")
        }

        var out: [String: AssistantJSON] = [
            "revision": .int(video.revision),
            "duration": .seconds(video.project.duration),
            "label": .string(menuLabel),
            "changed": .bool(changed),
            "results": .array(outcome.results),
        ]
        if !outcome.named.isEmpty {
            out["named"] = .object(outcome.named.mapValues { .string($0.uuidString) })
        }
        if !outcome.warnings.isEmpty {
            out["warnings"] = .array(outcome.warnings.map { .string($0) })
        }
        return .object(out)
    }

    private func handleUndo(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["expected_revision"])
        let host = try requireHost()
        let expectedRevision = try requiredInt(args, "expected_revision")

        let callToken = host.beginCall(label: "Claude: undoing")
        defer { host.endCall(callToken) }

        try await waitForDragToEnd(host: host)

        // No `await` between the checks and the undo.
        try mayChange(host, expectedRevision)
        let video = host.videoModel
        guard video.canUndo else {
            throw AssistantError(code: .invalid, message: "There is nothing to undo.")
        }
        guard video.canUndoAssistant else {
            throw AssistantError(
                code: .not_allowed,
                message: "The newest undo step was made by the user, not Claude. video_undo can only undo Claude's own newest step."
            )
        }
        guard let targetProject = video.nextUndoProject else {
            throw AssistantError(code: .invalid, message: "There is nothing to undo.")
        }
        try AssistantEdits.verifyUndoCovers(current: video.project, target: targetProject)

        let undoneLabel = video.undoLabel ?? ""
        video.undo()

        return .object([
            "undone": .string(undoneLabel),
            "revision": .int(video.revision),
            "duration": .seconds(video.project.duration),
            "can_undo_more": .bool(video.canUndoAssistant),
        ])
    }

    private func handleShow(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["clip", "at"])
        let host = try requireHost()
        let video = host.videoModel

        guard !video.isDragging else {
            throw AssistantError(code: .app_busy, message: "A drag is in progress in RawBoy Desktop; wait until the user lets go and try again.")
        }
        let clipStr = try requiredString(args, "clip")
        let clipID = try parseUUID(clipStr, field: "clip")
        guard let idx = video.project.clips.firstIndex(where: { $0.id == clipID }) else {
            throw AssistantError(
                code: .not_found,
                message: "No clip with id '\(clipStr)'.",
                allowed: video.project.clips.map { $0.id.uuidString }
            )
        }

        let clip = video.project.clips[idx]
        let atArg = try optionalDouble(args, "at")
        let sourceTime: Double
        if let atArg {
            guard atArg >= clip.sourceIn - 1e-6, atArg <= clip.sourceOut + 1e-6 else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'at' (\(AssistantJSON.round3(atArg))) is outside clip range [\(AssistantJSON.round3(clip.sourceIn)), \(AssistantJSON.round3(clip.sourceOut))]."
                )
            }
            sourceTime = min(clip.sourceOut, max(clip.sourceIn, atArg))
        } else {
            sourceTime = clip.sourceIn
        }

        let shown = video.shown
        let starts = shown.starts
        let shownClip = shown.clips[idx]
        let timelineTime = shownClip.hidden ? starts[idx] : starts[idx] + shownClip.offset(ofSource: sourceTime)

        video.selected = clip.id
        video.seek(to: timelineTime)

        var out: [String: AssistantJSON] = [
            "clip": .string(clip.id.uuidString),
            "name": .string(clip.name),
            "source_time": .seconds(sourceTime),
            "timeline_time": .seconds(timelineTime),
            "revision": .int(video.revision),
        ]
        if shownClip.hidden {
            out["hidden"] = .bool(true)
        }
        if host.modeName != "video" {
            out["warnings"] = .array([.string("RawBoy Desktop isn't showing its Video page: ask the user to open it (⌘4).")])
        }
        return .object(out)
    }

    // MARK: - Path & folder approval helpers

    private func requireApprovedFolder(_ rawFolder: String, host: AssistantHost) throws -> AssistantPaths.ResolvedPath {
        let resolved: AssistantPaths.ResolvedPath
        do {
            resolved = try AssistantPaths.resolve(rawFolder)
        } catch {
            throw AssistantError(code: .invalid, message: error.localizedDescription)
        }

        // Before a look at the disk: nothing is said about what is in there.
        if !host.approvals.isAllowed(resolved), let reason = AssistantPaths.approvalRefusalReason(for: resolved) {
            throw AssistantError(code: .not_allowed, message: reason)
        }
        guard let entry = AssistantPaths.statEntry(atPath: resolved.path) else {
            throw AssistantError(code: .not_found, message: "Folder '\(resolved.lastComponent)' does not exist.")
        }
        guard entry == .directory else {
            throw AssistantError(code: .invalid, message: "'\(resolved.lastComponent)' is not a folder.")
        }

        switch host.approvals.requestApproval(for: resolved.path) {
        case .alreadyApproved:
            return resolved
        case .queued(let req), .alreadyWaiting(let req):
            let modeNote = host.modeName == "video" ? "" : " (RawBoy Desktop is currently in \(host.modeName) mode; ask the user to switch to Video mode.)"
            throw AssistantError(
                code: .needs_approval,
                message: "Folder '\(req.folderName)' is not approved yet. RawBoy Desktop is asking the user in the Video window. Ask the user to click Allow, then call this tool again.\(modeNote)"
            )
        case .queueFull(let name):
            throw AssistantError(
                code: .needs_approval,
                message: "Folder '\(name)' is not approved yet, and \(AssistantFolderApprovals.maxWaitingRequests) folder requests are already waiting in RawBoy Desktop. Ask the user to answer them in the Video window, then call this tool again."
            )
        case .deniedPreviously(let name):
            throw AssistantError(
                code: .not_allowed,
                message: "The user declined access to folder '\(name)' in RawBoy Desktop."
            )
        case .forbidden(let reason):
            throw AssistantError(code: .not_allowed, message: reason)
        }
    }

    /** Its folder is approved and it still isn't allowed: it is hidden, or inside a library or an app. */
    private static func hiddenFile(_ file: AssistantPaths.ResolvedPath) -> AssistantError {
        AssistantError(code: .not_allowed, message: "'\(AssistantSanitize.cleanSingleLine(file.lastComponent))' is hidden or inside a library or an app; Claude can't use it.")
    }

    private func requireApprovedFile(
        _ rawPath: String,
        mustExist: Bool,
        host: AssistantHost
    ) throws -> AssistantPaths.ResolvedPath {
        let resolved: AssistantPaths.ResolvedPath
        do {
            resolved = try AssistantPaths.resolve(rawPath)
        } catch {
            throw AssistantError(code: .invalid, message: error.localizedDescription)
        }

        if !host.approvals.isAllowed(resolved) {
            _ = try requireApprovedFolder(resolved.parent.path, host: host)
            throw Self.hiddenFile(resolved)
        }

        if mustExist {
            guard let entry = AssistantPaths.statEntry(atPath: resolved.path) else {
                throw AssistantError(code: .not_found, message: "File '\(resolved.lastComponent)' does not exist.")
            }
            guard entry == .regular else {
                throw AssistantError(code: .invalid, message: "'\(resolved.lastComponent)' is not a regular file.")
            }
        } else {
            guard AssistantPaths.statEntry(atPath: resolved.parent.path) == .directory else {
                throw AssistantError(code: .not_found, message: "Parent folder '\(resolved.parent.lastComponent)' does not exist.")
            }
        }
        return resolved
    }

    /** Why [url] can't be read for a client: reading a file that is only in the cloud would start a download. */
    private nonisolated static func offlineReason(_ url: URL) -> String? {
        VideoFileStamp.isOffline(atPath: url.path)
            ? "\(url.lastPathComponent) is only in the cloud, not on this Mac. Ask the user to download it first." : nil
    }

    // MARK: - rawboy_find_media

    private func handleFindMedia(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["folder", "kinds", "cursor"])
        let host = try requireHost()
        let folderArg = try requiredString(args, "folder")
        let offset = try optionalCursor(args)

        var kindSet = Set(AssistantCatalog.mediaKinds)
        if let rawKinds = args["kinds"], rawKinds != .null {
            guard let arr = rawKinds.arrayValue, !arr.isEmpty else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'kinds' must be a non-empty array of strings.",
                    allowed: AssistantCatalog.mediaKinds
                )
            }
            var parsed = Set<String>()
            for item in arr {
                guard let s = item.stringValue, AssistantCatalog.mediaKinds.contains(s) else {
                    throw AssistantError(
                        code: .invalid,
                        message: "Invalid media kind in 'kinds'.",
                        allowed: AssistantCatalog.mediaKinds
                    )
                }
                parsed.insert(s)
            }
            kindSet = parsed
        }

        let resolvedFolder = try requireApprovedFolder(folderArg, host: host)
        let finder = host.mediaFinder
        let approvals = host.approvals
        let maxEntries = self.findMediaMaxEntries

        let walk = Task.detached(priority: .userInitiated) {
            try finder.findMedia(in: resolvedFolder, kinds: kindSet, maxEntries: maxEntries) {
                approvals.isAllowedOffMain(resolvedFolder.path)
            }
        }
        let scan = try await withTaskCancellationHandler { try await walk.value } onCancel: { walk.cancel() }

        guard host.isAssistantEnabled else {
            throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
        }
        guard !host.isStopped else {
            throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
        }
        guard host.approvals.isAllowed(resolvedFolder) else {
            throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
        }

        let total = scan.entries.count
        let sliceEnd = min(total, offset + Self.findMediaPageLimit)
        var rows: [AssistantJSON] = []
        if offset < sliceEnd {
            rows.reserveCapacity(sliceEnd - offset)
            for i in offset..<sliceEnd {
                let e = scan.entries[i]
                rows.append(.array([
                    .string(e.relativePath),
                    .string(e.kind),
                    .int(Int(e.bytes)),
                    .string(e.modified),
                ]))
            }
        }

        var out: [String: AssistantJSON] = [
            "folder": .string(resolvedFolder.path),
            "columns": .array([.string("path"), .string("kind"), .string("bytes"), .string("modified")]),
            "files": .array(rows),
            "total": .int(total),
        ]
        if sliceEnd < total {
            out["next"] = .string(String(sliceEnd))
        }
        if scan.stoppedCounting {
            out["stopped_counting"] = .bool(true)
        }
        if scan.unreadableFolders > 0 {
            out["unreadable_folders"] = .int(scan.unreadableFolders)
        }
        return .object(out)
    }

    // MARK: - video_import

    private func handleImport(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["paths", "at", "expected_revision"])
        let host = try requireHost()
        let video = host.videoModel
        let expectedRevision = try requiredInt(args, "expected_revision")

        guard let rawPaths = args["paths"], rawPaths != .null, let pathItems = rawPaths.arrayValue, !pathItems.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'paths' must be a non-empty array of absolute file paths.")
        }
        guard pathItems.count <= AssistantCatalog.maxImportPaths else {
            throw AssistantError(code: .invalid, message: "Argument 'paths' has \(pathItems.count) entries; import at most \(AssistantCatalog.maxImportPaths) files at once.")
        }
        var rawPathStrings: [String] = []
        rawPathStrings.reserveCapacity(pathItems.count)
        for item in pathItems {
            guard let s = item.stringValue, !s.isEmpty else {
                throw AssistantError(code: .invalid, message: "Each entry in 'paths' must be a non-empty string.")
            }
            rawPathStrings.append(s)
        }

        var atUUID: UUID?
        if let atStr = try optionalString(args, "at") {
            let uuid = try parseUUID(atStr, field: "clip")
            guard video.project.clips.contains(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip with id '\(atStr)'.",
                    allowed: video.project.clips.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                )
            }
            atUUID = uuid
        }

        guard video.revision == expectedRevision else {
            throw AssistantError(
                code: .stale,
                message: "Project changed since revision \(expectedRevision); current revision is \(video.revision). Read the timeline again before retrying."
            )
        }

        let startToken = video.projectToken
        let approvals = host.approvals

        // Every path is looked at before the job starts, away from the main actor: hundreds of them read the disk a lot.
        let sourcePaths = projectSourcePaths(for: video)
        let (projectFiles, files) = try await Task.detached(priority: .userInitiated) {
            let known = AssistantPaths.ProjectFiles(sourcePaths)
            var files: [(file: AssistantPaths.ResolvedPath, allowed: Bool)] = []
            for raw in rawPathStrings {
                let file: AssistantPaths.ResolvedPath
                do { file = try AssistantPaths.resolve(raw) } catch {
                    throw AssistantError(code: .invalid, message: "\(error.localizedDescription) ('\((raw as NSString).lastPathComponent)')")
                }
                let allowed = known.contains(file) || approvals.isAllowedOffMain(file.path)
                if allowed {
                    switch AssistantPaths.statEntry(atPath: file.path) {
                    case .regular: break
                    case nil: throw AssistantError(code: .not_found, message: "File '\(file.lastComponent)' does not exist.")
                    default: throw AssistantError(code: .invalid, message: "'\(file.lastComponent)' is not a regular file.")
                    }
                }
                files.append((file, allowed))
            }
            return (known, files)
        }.value
        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }

        // All folders that are missing are asked for in one go; the first answer goes to the client.
        var folders: [AssistantPaths.ResolvedPath] = []
        for f in files where !f.allowed && !folders.contains(f.file.parent) { folders.append(f.file.parent) }
        var refusal: AssistantError?
        for folder in folders.prefix(AssistantFolderApprovals.maxWaitingRequests) {
            do { _ = try requireApprovedFolder(folder.path, host: host) } catch let e as AssistantError { refusal = refusal ?? e }
        }
        if let refusal { throw refusal }
        if folders.count <= AssistantFolderApprovals.maxWaitingRequests, let hidden = files.first(where: { !$0.allowed && !approvals.isAllowed($0.file) }) {
            throw Self.hiddenFile(hidden.file)
        }
        let resolvedURLs = files.map(\.file.url)

        let jobs = host.jobs
        try checkRoom(jobs)

        let startRevision = expectedRevision
        let existingMedia = video.material.media
        let existingStills = video.material.stills
        let capturedURLs = resolvedURLs
        let capturedAt = atUUID
        let jobLabel = "Import \(capturedURLs.count) file\(capturedURLs.count == 1 ? "" : "s")"

        let snap = jobs.start(kind: "import", label: jobLabel) { [weak self] jobID, work in
            let ticket = UUID()
            if VideoEditorModel.needsConversion(capturedURLs) {
                guard await video.takeTurn(ticket, work) else { throw CancellationError() }
            }
            let run: @Sendable () async throws -> AssistantJSON = { [weak self] in
                var combined = VideoImportBatch()
                var loadedMedia = existingMedia
                var loadedStills = existingStills
                var revokedCount = 0

                for (idx, url) in capturedURLs.enumerated() {
                    try work.check()
                    let base = Double(idx) / Double(max(1, capturedURLs.count))
                    jobs.updateProgress(id: jobID, progress: base, detail: "Importing \(url.lastPathComponent) (\(idx + 1)/\(capturedURLs.count))")

                    // Re-check approval right before using each file.
                    let allowedNow = approvals.isAllowedOffMain(url.path)
                        || projectFiles.contains(url.path)
                    guard allowedNow else {
                        revokedCount += 1
                        combined.problems.append(VideoImportProblem(path: url.path, message: "Folder is no longer approved for Claude."))
                        continue
                    }

                    let one = await VideoEditorModel.loadImportBatch(
                        [url],
                        existingMedia: loadedMedia,
                        existingStills: loadedStills,
                        isCancelled: { work.isCancelled },
                        canRead: { Self.offlineReason($0) },
                        onStatus: { text in
                            jobs.updateProgress(id: jobID, progress: base, detail: text)
                        }
                    )
                    try work.check()
                    for (k, v) in one.media { loadedMedia[k] = v; combined.media[k] = v }
                    for (k, v) in one.stills { loadedStills[k] = v; combined.stills[k] = v }
                    if combined.firstSize == nil { combined.firstSize = one.firstSize }
                    combined.clips.append(contentsOf: one.clips)
                    combined.sounds.append(contentsOf: one.sounds)
                    combined.problems.append(contentsOf: one.problems)
                }

                try work.check()
                if combined.clips.isEmpty && combined.sounds.isEmpty {
                    let capped = combined.problems.prefix(Self.maxErrorListEntries)
                        .map { "\((($0.path as NSString).lastPathComponent)): \($0.message)" }
                        .joined(separator: "; ")
                    let code: AssistantErrorCode = revokedCount == capturedURLs.count ? .not_allowed : .failed
                    throw AssistantError(code: code, message: "Nothing could be imported: \(capped)")
                }

                let finalBatch = combined
                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while import was running; nothing was imported."
                        ))
                    }

                    let insertIndex: Int
                    if let capturedAt {
                        guard let idx = video.project.clips.firstIndex(where: { $0.id == capturedAt }) else {
                            return .failure(AssistantError(
                                code: .stale,
                                message: "Clip '\(capturedAt.uuidString)' for 'at' is no longer in the project (current revision is \(video.revision)); nothing was imported."
                            ))
                        }
                        insertIndex = idx
                    } else {
                        insertIndex = video.project.clips.count
                    }

                    let changedMeanwhile = video.revision != startRevision
                    video.mergeImportedMaterial(finalBatch)

                    let totalAdded = finalBatch.clips.count + finalBatch.sounds.count
                    let undoLabel = "Claude: import \(totalAdded) file\(totalAdded == 1 ? "" : "s")"
                    let wasEmpty = video.project.clips.isEmpty

                    var preparedSounds = finalBatch.sounds
                    var hasNonVoice = video.project.audio.contains { !$0.isVoice }
                    for i in preparedSounds.indices {
                        let isFirst = !hasNonVoice
                        preparedSounds[i].start = 0
                        preparedSounds[i].loop = isFirst
                        hasNonVoice = true
                    }

                    video.edit(nil, label: undoLabel, byAssistant: true) { p in
                        if wasEmpty, p.automaticSize, let f = finalBatch.firstSize,
                           let size = VideoProject.automaticSize(forPicture: f.width, f.height) {
                            p.width = size.width
                            p.height = size.height
                            if f.fps > 0 { p.fps = VideoRate.nearest(f.fps) }
                        }
                        if !finalBatch.clips.isEmpty {
                            p.clips.insert(contentsOf: finalBatch.clips, at: min(insertIndex, p.clips.count))
                        }
                        if !preparedSounds.isEmpty {
                            p.audio.append(contentsOf: preparedSounds)
                        }
                    }

                    let clipRows: [AssistantJSON] = finalBatch.clips.map { c in
                        .object([
                            "id": .string(c.id.uuidString),
                            "name": .string(c.name),
                            "kind": .string(c.kind.rawValue),
                            "duration": .seconds(c.duration),
                        ])
                    }
                    var out: [String: AssistantJSON] = [
                        "revision": .int(video.revision),
                        "duration": .seconds(video.project.duration),
                        "label": .string(undoLabel),
                        "clips": .array(clipRows),
                    ]
                    if !preparedSounds.isEmpty {
                        out["audio"] = .array(preparedSounds.map { a in
                            .object(["id": .string(a.id.uuidString), "name": .string(a.name)])
                        })
                    }
                    if !finalBatch.problems.isEmpty {
                        out["problems"] = .array(finalBatch.problems.prefix(Self.maxErrorListEntries).map { p in
                            .object(["name": .string((p.path as NSString).lastPathComponent), "message": .string(p.message)])
                        })
                        if finalBatch.problems.count > Self.maxErrorListEntries {
                            out["problems_truncated"] = .int(finalBatch.problems.count - Self.maxErrorListEntries)
                        }
                    }
                    if changedMeanwhile {
                        out["warnings"] = .array([.string("The project was edited while importing; the files were added to revision \(video.revision).")])
                    }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
            do {
                let result = try await run()
                await video.endTurn(ticket)
                return result
            } catch {
                await video.endTurn(ticket)
                throw error
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "files": .int(resolvedURLs.count),
        ])
    }

    // MARK: - video_project

    /** The user's own import or montage puts its clips into the open project when it is done: that must stay the same one. */
    private func refuseWhileBusy(_ video: VideoEditorModel) throws {
        guard video.busy == nil else {
            throw AssistantError(code: .app_busy, message: "RawBoy Desktop is importing files for the user; wait until that is done and try again.")
        }
    }

    private func handleProject(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["action", "path"])
        let host = try requireHost()
        let action = try requiredString(args, "action", allowed: AssistantCatalog.projectActions)

        let callToken = host.beginCall(label: "Claude: \(action == "new" ? "new project" : action == "open" ? "opening project" : "saving project")")
        defer { host.endCall(callToken) }

        try await waitForDragToEnd(host: host)
        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }

        let video = host.videoModel

        switch action {
        case "new":
            if let rawPath = args["path"], rawPath != .null {
                throw AssistantError(code: .invalid, message: "Argument 'path' is not allowed when action is 'new'.")
            }
            try refuseWhileBusy(video)
            if let reason = video.flushForProjectSwitch() {
                throw AssistantError(
                    code: .not_allowed,
                    message: "\(reason) Ask the user to save it in RawBoy Desktop, or call video_project with action 'save_as'."
                )
            }
            video.dropRecoveryFile()
            video.use(VideoProject(), url: nil, dirty: false)
            host.switchToVideoMode()
            return .object([
                "action": .string("new"),
                "project": .string("Untitled"),
                "revision": .int(video.revision),
                "duration": .seconds(0),
            ])

        case "open":
            let rawPath = try requiredString(args, "path")
            let ext = URL(fileURLWithPath: rawPath).pathExtension.lowercased()
            guard ext == VideoProject.fileExtension else {
                throw AssistantError(code: .invalid, message: "Only '.\(VideoProject.fileExtension)' project files can be opened.")
            }
            let resolved = try requireApprovedFile(rawPath, mustExist: true, host: host)
            try refuseWhileBusy(video)
            if let reason = video.flushForProjectSwitch() {
                throw AssistantError(
                    code: .not_allowed,
                    message: "\(reason) Ask the user to save it in RawBoy Desktop, or call video_project with action 'save_as'."
                )
            }

            let approvals = host.approvals
            let decoded: VideoProject = try await Task.detached(priority: .userInitiated) {
                guard approvals.isAllowedOffMain(resolved.path) else {
                    throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                }
                do {
                    return try VideoEditorModel.decodeProject(at: resolved.url)
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: "Cannot open '\(resolved.lastComponent)': \(error.localizedDescription)")
                }
            }.value

            try await waitForDragToEnd(host: host)
            guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
            guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }
            guard host.approvals.isAllowed(resolved) else {
                throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
            }
            try refuseWhileBusy(video)
            if let reason = video.flushForProjectSwitch() {
                throw AssistantError(
                    code: .not_allowed,
                    message: "\(reason) Ask the user to save it in RawBoy Desktop, or call video_project with action 'save_as'."
                )
            }

            video.dropRecoveryFile()
            video.use(decoded, url: resolved.url, dirty: false)
            video.noteRecent(resolved.url)
            host.switchToVideoMode()
            return .object([
                "action": .string("open"),
                "project": .string(resolved.url.deletingPathExtension().lastPathComponent),
                "revision": .int(video.revision),
                "clip_count": .int(decoded.clips.count),
                "duration": .seconds(decoded.duration),
            ])

        case "save_as":
            let rawPath = try requiredString(args, "path")
            guard rawPath.hasPrefix("/"), !rawPath.contains("\0") else {
                throw AssistantError(code: .invalid, message: "Path must be an absolute path starting with '/'.")
            }
            guard !rawPath.hasSuffix("/") else {
                throw AssistantError(code: .invalid, message: "Argument 'path' must name a file, not a folder.")
            }
            let rawURL = URL(fileURLWithPath: rawPath)
            let normalizedPath: String
            let ext = rawURL.pathExtension
            if ext.isEmpty {
                guard !rawURL.lastPathComponent.isEmpty, rawURL.lastPathComponent != "/" else {
                    throw AssistantError(code: .invalid, message: "Argument 'path' must name a file.")
                }
                normalizedPath = rawURL.path + "." + VideoProject.fileExtension
            } else if ext.lowercased() == VideoProject.fileExtension {
                normalizedPath = rawPath
            } else {
                throw AssistantError(code: .invalid, message: "Project path must end with '.\(VideoProject.fileExtension)' or omit the extension.")
            }

            let resolved = try requireApprovedFile(normalizedPath, mustExist: false, host: host)
            if AssistantPaths.entryExists(atPath: resolved.path) {
                throw AssistantError(
                    code: .not_allowed,
                    message: "File '\(resolved.lastComponent)' already exists; save_as never overwrites an existing file."
                )
            }

            let snapshot = video.project
            let startToken = video.projectToken
            let approvals = host.approvals

            try await Task.detached(priority: .userInitiated) {
                guard approvals.isAllowedOffMain(resolved.path) else {
                    throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                }
                let data = try snapshot.relativized(to: resolved.url.deletingLastPathComponent()).encoded()
                do {
                    try AssistantPaths.writeExclusive(data, to: resolved.url)
                } catch let posix as POSIXError where posix.code == .EEXIST {
                    throw AssistantError(
                        code: .not_allowed,
                        message: "File '\(resolved.lastComponent)' already exists; save_as never overwrites an existing file."
                    )
                } catch {
                    throw AssistantError(code: .failed, message: "Cannot save '\(resolved.lastComponent)': \(error.localizedDescription)")
                }
            }.value

            let sameProject = video.projectToken == startToken
            if sameProject {
                video.projectURL = resolved.url
                video.dirty = (video.project != snapshot)
                video.unsaved = nil
                video.dropRecoveryFile()
                video.noteRecent(resolved.url)
                // Edits made while it was written.
                if video.dirty { video.scheduleSave() }
            }
            host.switchToVideoMode()
            var out: [String: AssistantJSON] = [
                "action": .string("save_as"),
                "project": .string(resolved.url.deletingPathExtension().lastPathComponent),
                "file": .string(resolved.lastComponent),
                "revision": .int(video.revision),
            ]
            if !sameProject {
                out["warnings"] = .array([.string("The file was written, but the user opened another project meanwhile; that one is open now.")])
            }
            return .object(out)

        default:
            throw AssistantError(code: .invalid, message: "Invalid action '\(action)'.", allowed: AssistantCatalog.projectActions)
        }
    }

    // MARK: - video_export

    /** Thread-safe tracker tying one client `video_export` job to its queued `VideoExportJob` IDs. */
    private final class ExportSubJobTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var subJobIDs: [UUID] = []
        private var cancelled = false

        func register(_ id: UUID) -> Bool {
            lock.withLock {
                if cancelled { return false }
                subJobIDs.append(id)
                return true
            }
        }

        func markCancelled() -> [UUID] {
            lock.withLock {
                cancelled = true
                return subJobIDs
            }
        }

        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    private func parseExportSettings(_ raw: AssistantJSON) throws -> VideoExportSettings {
        guard let obj = raw.objectValue else {
            throw AssistantError(code: .invalid, message: "Argument 'settings' must be an object.")
        }
        let allowedKeys = ["codec", "rate_mode", "quality", "bitrate_mbps", "target_mb", "audio_kbps", "multi_pass", "ten_bit"]
        let allowedSet = Set(allowedKeys)
        for key in obj.keys.sorted() where !allowedSet.contains(key) {
            throw AssistantError(code: .invalid, message: "Unknown field '\(key)' in 'settings'.", allowed: allowedKeys.sorted())
        }

        var s = VideoExportSettings()
        if let rawCodec = obj["codec"], rawCodec != .null {
            guard let str = rawCodec.stringValue, let codec = VideoCodecChoice(rawValue: str) else {
                throw AssistantError(code: .invalid, message: "Invalid 'settings.codec'.", allowed: AssistantCatalog.exportCodecs)
            }
            s.codec = codec
        }

        let explicitRateMode = obj["rate_mode"] != nil && obj["rate_mode"] != .null
        if let rawRate = obj["rate_mode"], rawRate != .null {
            guard let str = rawRate.stringValue, let mode = VideoRateMode(rawValue: str) else {
                throw AssistantError(code: .invalid, message: "Invalid 'settings.rate_mode'.", allowed: AssistantCatalog.exportRateModes)
            }
            s.rateMode = mode
        }

        if let rawTenBit = obj["ten_bit"], rawTenBit != .null {
            guard let b = rawTenBit.boolValue else {
                throw AssistantError(code: .invalid, message: "Field 'settings.ten_bit' must be a boolean.")
            }
            if s.codec == .h264 && b {
                throw AssistantError(code: .invalid, message: "H.264 supports 8-bit only ('ten_bit' cannot be true for h264).")
            }
            if s.codec == .proRes422HQ && !b {
                throw AssistantError(code: .invalid, message: "ProRes 422 HQ is always 10-bit ('ten_bit' cannot be false).")
            }
            s.tenBit = b
        } else if s.codec == .h264 {
            s.tenBit = false
        }

        if !s.codec.hasRateControl {
            if explicitRateMode && s.rateMode != .quality {
                throw AssistantError(code: .invalid, message: "ProRes 422 HQ does not use 'rate_mode'.")
            }
            for key in ["quality", "bitrate_mbps", "target_mb", "multi_pass"] {
                if let v = obj[key], v != .null {
                    throw AssistantError(code: .invalid, message: "Field 'settings.\(key)' is not used with ProRes 422 HQ.")
                }
            }
        } else {
            if let rawQuality = obj["quality"], rawQuality != .null {
                guard s.rateMode == .quality else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.quality' is only valid when rate_mode is 'quality'.")
                }
                guard let q = rawQuality.doubleValue, q >= 0.3, q <= 1.0 else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.quality' must be a number between 0.3 and 1.0.")
                }
                s.quality = q
            }
            if let rawBitrate = obj["bitrate_mbps"], rawBitrate != .null {
                guard s.rateMode == .bitrate else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.bitrate_mbps' is only valid when rate_mode is 'bitrate'.")
                }
                guard let b = rawBitrate.doubleValue, b >= 0.1, b <= 500 else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.bitrate_mbps' must be a number between 0.1 and 500.")
                }
                s.bitrateMbps = b
            }
            if let rawTarget = obj["target_mb"], rawTarget != .null {
                guard s.rateMode == .fileSize else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.target_mb' is only valid when rate_mode is 'fileSize'.")
                }
                guard let t = rawTarget.doubleValue, t >= 0.5, t <= 100_000 else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.target_mb' must be a number between 0.5 and 100000.")
                }
                s.targetMB = t
            }
            if let rawMulti = obj["multi_pass"], rawMulti != .null {
                guard let b = rawMulti.boolValue else {
                    throw AssistantError(code: .invalid, message: "Field 'settings.multi_pass' must be a boolean.")
                }
                if b && s.rateMode == .quality {
                    throw AssistantError(code: .invalid, message: "Field 'settings.multi_pass' is only valid for 'bitrate' or 'fileSize' mode.")
                }
                s.multiPass = b
            }
        }

        if let rawAudio = obj["audio_kbps"], rawAudio != .null {
            guard let kbps = rawAudio.intValue, AssistantCatalog.exportAudioKbps.contains(kbps) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Field 'settings.audio_kbps' must be one of 128, 192, 256 or 320.",
                    allowed: AssistantCatalog.exportAudioKbps.map(String.init)
                )
            }
            s.audioKbps = Double(kbps)
        }
        return s
    }

    private struct ParsedExtras {
        var withoutMusic = false
        var preview: Double = 0
        var chapters = false
        var captions = false
        var cover = false
        var coverAt: Double?
    }

    private func parseExportExtras(_ raw: AssistantJSON?) throws -> ParsedExtras {
        guard let raw, raw != .null else { return ParsedExtras() }
        guard let obj = raw.objectValue else {
            throw AssistantError(code: .invalid, message: "Argument 'extras' must be an object.")
        }
        let allowedKeys = ["without_music", "preview", "chapters", "captions", "cover", "cover_at"]
        let allowedSet = Set(allowedKeys)
        for key in obj.keys.sorted() where !allowedSet.contains(key) {
            throw AssistantError(code: .invalid, message: "Unknown field '\(key)' in 'extras'.", allowed: allowedKeys.sorted())
        }
        var out = ParsedExtras()
        func optBool(_ k: String) throws -> Bool {
            guard let v = obj[k], v != .null else { return false }
            guard let b = v.boolValue else { throw AssistantError(code: .invalid, message: "Field 'extras.\(k)' must be a boolean.") }
            return b
        }
        out.withoutMusic = try optBool("without_music")
        out.chapters = try optBool("chapters")
        out.captions = try optBool("captions")
        out.cover = try optBool("cover")
        if let rawPreview = obj["preview"], rawPreview != .null {
            guard let p = rawPreview.doubleValue, p >= 10, p <= 120 else {
                throw AssistantError(code: .invalid, message: "Field 'extras.preview' must be a number between 10 and 120 seconds.")
            }
            out.preview = p
        }
        if let rawCoverAt = obj["cover_at"], rawCoverAt != .null {
            guard out.cover else {
                throw AssistantError(code: .invalid, message: "Field 'extras.cover_at' requires 'extras.cover' to be true.")
            }
            guard let t = rawCoverAt.doubleValue, t >= 0 else {
                throw AssistantError(code: .invalid, message: "Field 'extras.cover_at' must be a number >= 0.")
            }
            out.coverAt = t
        }
        return out
    }

    private func handleExport(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(args, allowed: ["folder", "name", "version", "sites", "settings", "extras"])
        let host = try requireHost()
        let video = host.videoModel

        let folderArg = try requiredString(args, "folder")
        let hasSites = args["sites"] != nil && args["sites"] != .null
        let hasSettings = args["settings"] != nil && args["settings"] != .null
        guard hasSites != hasSettings else {
            throw AssistantError(code: .invalid, message: "Pass either 'sites' or 'settings', not both and not neither.")
        }

        var siteSet = Set<String>()
        if hasSites {
            guard let arr = args["sites"]?.arrayValue, !arr.isEmpty else {
                throw AssistantError(code: .invalid, message: "Argument 'sites' must be a non-empty array of site ids.", allowed: AssistantCatalog.exportSites)
            }
            for item in arr {
                guard let id = item.stringValue, AssistantCatalog.exportSites.contains(id) else {
                    throw AssistantError(code: .invalid, message: "Invalid site id in 'sites'.", allowed: AssistantCatalog.exportSites)
                }
                siteSet.insert(id)
            }
        }
        let customSettings = hasSettings ? try parseExportSettings(args["settings"]!) : nil
        let extras = try parseExportExtras(args["extras"])

        var baseName = video.projectURL?.deletingPathExtension().lastPathComponent ?? "RawBoy video"
        if let rawName = try optionalString(args, "name") {
            let clean = AssistantSanitize.cleanSingleLine(rawName)
                .map { "/:\\".contains($0) ? "-" : String($0) }.joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A name on disk has 255 bytes at most, and each file adds its own ending.
            guard !clean.isEmpty, clean.count <= 120, clean.utf8.count <= 200, !clean.hasPrefix(".") else {
                throw AssistantError(code: .invalid, message: "Argument 'name' must be a file name of 1 to 120 characters (200 bytes) that doesn't start with a dot.")
            }
            baseName = clean
        }

        // Files of a project opened a moment ago may not be open yet: without them its clips would come out black.
        var lost: [String] = []
        var seen = -1
        for _ in 0..<5 where seen != video.revision {
            try await waitForDragToEnd(host: host)
            seen = video.revision
            lost = await video.openAll()
        }
        try await waitForDragToEnd(host: host)
        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }

        // Snapshot timeline ONCE so later edits never alter this export.
        let projectSnapshot = video.project
        let materialSnapshot = video.material
        let startRevision = video.revision

        var versionUUID: UUID?
        if let versionStr = try optionalString(args, "version") {
            let uuid = try parseUUID(versionStr, field: "version")
            guard projectSnapshot.versions.contains(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No version with id '\(versionStr)'.",
                    allowed: projectSnapshot.versions.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                )
            }
            versionUUID = uuid
        }

        let targetProject = projectSnapshot.applied(versionUUID)
        guard targetProject.duration > 0 else {
            throw AssistantError(code: .invalid, message: "The timeline has no visible clips to export.")
        }

        let plan: VideoExportPlan
        if hasSites {
            plan = VideoEditorModel.planForSites(
                sites: siteSet,
                in: projectSnapshot,
                preferredVersion: versionUUID,
                only: versionUUID != nil,
                baseName: baseName,
                fallbackSettings: VideoExportSettings(),
                withoutMusic: extras.withoutMusic,
                previewSeconds: extras.preview,
                chapters: extras.chapters,
                captions: extras.captions,
                cover: extras.cover,
                coverTime: extras.coverAt
            )
            if plan.videos.isEmpty {
                let reasons = plan.skippedSites.map { "\($0.site): \($0.reason)" }.joined(separator: " ")
                throw AssistantError(code: .invalid, message: "None of the requested sites match a version in this project. \(reasons)")
            }
        } else {
            plan = VideoEditorModel.planForSettings(
                customSettings!,
                in: projectSnapshot,
                versionID: versionUUID,
                baseName: baseName,
                withoutMusic: extras.withoutMusic,
                previewSeconds: extras.preview,
                chapters: extras.chapters,
                captions: extras.captions,
                cover: extras.cover,
                coverTime: extras.coverAt
            )
        }

        if let cover = plan.cover, let coverAt = extras.coverAt {
            let r = cover.project.exportRange
            guard coverAt >= r.start - 1e-6 && coverAt < r.end else {
                throw AssistantError(
                    code: .invalid,
                    message: "Field 'extras.cover_at' (\(AssistantJSON.round3(coverAt))) is outside the exported range: from \(AssistantJSON.round3(r.start)) to before \(AssistantJSON.round3(r.end)) s."
                )
            }
        }

        // Check destination folder approval AFTER validating arguments.
        let resolvedFolder = try requireApprovedFolder(folderArg, host: host)

        let jobs = host.jobs
        try checkRoom(jobs)

        // Collect warnings (covers switched off, Detection == 0, site problems).
        var warnings: [String] = []
        func addWarning(_ w: String) { if !warnings.contains(w) { warnings.append(w) } }
        func checkCoverWarnings(_ p: VideoProject, versionID: UUID?) {
            if !p.coversShown {
                let vName = versionID.flatMap { id in projectSnapshot.versions.first { $0.id == id }?.name } ?? "Main"
                addWarning("Covers are switched off in version '\(vName)'.")
            }
            if let auto = p.autoCover, VideoCoverDetection(auto.detection).isOff {
                addWarning("Auto Cover Detection is 0%, so automatic covers are not applied.")
            }
        }
        if !lost.isEmpty {
            let names = lost.prefix(5).map { AssistantSanitize.cleanSingleLine(($0 as NSString).lastPathComponent) }.joined(separator: ", ")
            addWarning("\(lost.count) file\(lost.count == 1 ? " isn't" : "s aren't") where the project expects them, so their picture or sound is missing: \(names)\(lost.count > 5 ? "…" : "").")
        }
        if let chapters = plan.chapters, chapters.text != nil, let problem = chapters.problem { addWarning(problem) }
        for item in plan.videos {
            checkCoverWarnings(item.project, versionID: item.versionID)
            for w in item.warnings { addWarning(w) }
        }
        if let cov = plan.cover {
            checkCoverWarnings(cov.project, versionID: cov.versionID)
        }

        let totalFiles = plan.videos.count
            + (plan.chapters != nil ? 1 : 0)
            + (extras.captions ? 2 : 0)
            + (plan.cover != nil ? 1 : 0)

        let tracker = ExportSubJobTracker()
        let approvals = host.approvals
        let capturedWarnings = warnings
        let versionNames: [UUID?: String] = Dictionary(
            projectSnapshot.versions.map { (UUID?.some($0.id), AssistantSanitize.cleanSingleLine($0.name)) }, uniquingKeysWith: { a, _ in a }
        )
        let capturedPlan = plan
        let capturedBaseName = baseName
        let capturedMacID = video.macID
        let folderURL = resolvedFolder.url
        let folderPath = resolvedFolder.path
        let jobLabel = totalFiles == 1
            ? "Export \(plan.videos.first?.fileName ?? baseName)"
            : "Export \(totalFiles) files"

        let snap = jobs.start(
            kind: "export",
            label: jobLabel,
            onCancel: { [weak video] in
                let ids = tracker.markCancelled()
                guard !ids.isEmpty, let video else { return }
                Task { @MainActor in
                    for id in ids { video.cancelExport(id: id) }
                }
            }
        ) { [weak video] jobID, work in
            guard let video else {
                throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
            }
            let canWrite: @Sendable () -> Bool = { approvals.isAllowedOffMain(folderPath) }
            let videoCount = capturedPlan.videos.count
            let extraCount = (capturedPlan.chapters != nil ? 1 : 0) + (extras.captions ? 2 : 0) + (capturedPlan.cover != nil ? 1 : 0)
            let totalWeight = Double(videoCount) + Double(extraCount) * 0.25

            // Compute visible clips not marked OK for Claude in each exported version (off `@MainActor`, list only).
            var visiblePaths = Set<String>()
            var perVideoVisible: [[VideoVisibleItem]] = []
            for item in capturedPlan.videos {
                let versionProject = projectSnapshot.applied(item.versionID)
                let visible = VideoTimeline.visibleItems(in: versionProject, from: item.range.start, to: item.range.end)
                perVideoVisible.append(visible)
                for v in visible where !v.clip.path.isEmpty { visiblePaths.insert(v.clip.path) }
            }
            let coverVisible: [VideoVisibleItem] = capturedPlan.cover.map { cov in
                let vp = projectSnapshot.applied(cov.versionID)
                let vis = VideoTimeline.visibleItems(in: vp, at: cov.time)
                for v in vis where !v.clip.path.isEmpty { visiblePaths.insert(v.clip.path) }
                return vis
            } ?? []
            var exportStamps: [String: VideoFileStamp] = [:]
            for path in visiblePaths {
                if let s = VideoFileStamp.read(atPath: path) { exportStamps[path] = s }
            }
            var perVideoUnmarked: [(names: [String], count: Int)] = []
            var combinedUnmarked: [AssistantJSON] = []
            var seenCombined = Set<String>()
            var totalCombinedUnmarked = 0
            let unmarkedGroups: [(items: [VideoVisibleItem], versionID: UUID?, isVideo: Bool)] =
                capturedPlan.videos.enumerated().map { (perVideoVisible[$0.offset], $0.element.versionID, true) }
                + (capturedPlan.cover.map { [(coverVisible, $0.versionID, false)] } ?? [])
            for group in unmarkedGroups {
                var names: [String] = []
                var seenItem = Set<String>()
                var count = 0
                let vName = versionNames[group.versionID] ?? "Main"
                for v in group.items {
                    let ok = projectSnapshot.isOKForClaude(
                        v.clip, in: group.versionID, stamp: exportStamps[v.clip.path], macID: capturedMacID, isOverlay: v.isOverlay
                    )
                    guard !ok else { continue }
                    let localKey = "\(v.isOverlay ? "o" : "c"):\(v.itemID.uuidString)"
                    if seenItem.insert(localKey).inserted {
                        count += 1
                        if names.count < Self.maxErrorListEntries { names.append(v.clip.name) }
                    }
                    let globalKey = "\(group.versionID?.uuidString ?? "main"):\(localKey)"
                    if seenCombined.insert(globalKey).inserted {
                        totalCombinedUnmarked += 1
                        if combinedUnmarked.count < Self.maxErrorListEntries {
                            var entry: [String: AssistantJSON] = [
                                v.isOverlay ? "overlay" : "clip": .string(v.itemID.uuidString),
                                "name": .string(v.clip.name),
                            ]
                            if group.versionID != nil { entry["version"] = .string(vName) }
                            combinedUnmarked.append(.object(entry))
                        }
                    }
                }
                if group.isVideo {
                    perVideoUnmarked.append((names, count))
                }
            }

            var written: [AssistantJSON] = []
            var failed: [AssistantJSON] = []
            for skipped in capturedPlan.skippedSites {
                failed.append(.object([
                    "kind": .string(skipped.site),
                    "reason": .string(skipped.reason),
                ]))
            }

            // 1. Queue all video files on VideoEditorModel's export queue (shares beforeExport/afterExports with user exports).
            final class VideoWaiter: @unchecked Sendable {
                private let lock = NSLock()
                private var result: VideoExportJob?
                private var continuation: CheckedContinuation<VideoExportJob?, Never>?

                func finish(_ job: VideoExportJob) {
                    let cont: CheckedContinuation<VideoExportJob?, Never>? = lock.withLock {
                        if result != nil { return nil }
                        result = job
                        let c = continuation
                        continuation = nil
                        return c
                    }
                    cont?.resume(returning: job)
                }

                func cancelWait() {
                    let cont: CheckedContinuation<VideoExportJob?, Never>? = lock.withLock {
                        let c = continuation
                        continuation = nil
                        return c
                    }
                    cont?.resume(returning: nil)
                }

                func wait() async -> VideoExportJob? {
                    await withTaskCancellationHandler {
                        await withCheckedContinuation { c in
                            let immediate: VideoExportJob?? = lock.withLock {
                                if let r = result { return .some(r) }
                                if Task.isCancelled { return .some(nil) }
                                continuation = c
                                return nil
                            }
                            if let immediate { c.resume(returning: immediate) }
                        }
                    } onCancel: {
                        self.cancelWait()
                    }
                }
            }

            final class ProgressTracker: @unchecked Sendable {
                private let lock = NSLock()
                private var perVideo: [Double]
                private var extraDone = 0.0
                init(videoCount: Int) { perVideo = Array(repeating: 0, count: videoCount) }
                func setVideo(_ i: Int, _ p: Double) -> Double {
                    lock.withLock {
                        if perVideo.indices.contains(i) { perVideo[i] = min(1, max(0, p)) }
                        return perVideo.reduce(0, +) + extraDone
                    }
                }
                func addExtra(_ delta: Double) -> Double {
                    lock.withLock {
                        extraDone += delta
                        return perVideo.reduce(0, +) + extraDone
                    }
                }
            }
            let progressTracker = ProgressTracker(videoCount: videoCount)

            var queuedItems: [(index: Int, item: VideoExportPlan.VideoItem, waiter: VideoWaiter)] = []
            for (index, item) in capturedPlan.videos.enumerated() {
                try work.check()
                let waiter = VideoWaiter()
                let desired = folderURL.appendingPathComponent(item.fileName)
                let unmarkedInfo = perVideoUnmarked[index]
                let queued: (id: UUID, url: URL)? = await MainActor.run {
                    if tracker.isCancelled { return nil }
                    return video.queueClientExport(
                        item.project,
                        item.settings,
                        item.range,
                        desiredURL: desired,
                        material: materialSnapshot,
                        assistantJobID: jobID,
                        canWriteToFolder: canWrite,
                        unmarkedForClaude: unmarkedInfo.names,
                        unmarkedForClaudeCount: unmarkedInfo.count
                    ) { updated in
                        switch updated.state {
                        case .running(let p, _):
                            let done = progressTracker.setVideo(index, p)
                            jobs.updateProgress(
                                id: jobID,
                                progress: totalWeight > 0 ? done / totalWeight : 0,
                                detail: "Exporting \(updated.url.lastPathComponent) (\(index + 1)/\(totalFiles))"
                            )
                        case .done, .failed, .cancelled:
                            let done = progressTracker.setVideo(index, 1)
                            jobs.updateProgress(
                                id: jobID,
                                progress: totalWeight > 0 ? done / totalWeight : 1,
                                detail: "Exported \(updated.url.lastPathComponent)"
                            )
                            waiter.finish(updated)
                        case .waiting:
                            break
                        }
                    }
                }
                if let queued {
                    if !tracker.register(queued.id) {
                        await MainActor.run { video.cancelExport(id: queued.id) }
                        throw CancellationError()
                    }
                    queuedItems.append((index, item, waiter))
                } else {
                    if tracker.isCancelled || work.isCancelled { throw CancellationError() }
                    failed.append(.object([
                        "kind": .string(item.kind),
                        "name": .string(item.fileName),
                        "reason": .string("Could not find a free file name in the destination folder."),
                    ]))
                }
            }

            // Await every queued video item; one failure never stops the others.
            var cancelledByExportPanel = 0
            for entry in queuedItems {
                guard let finalJob = await entry.waiter.wait() else {
                    throw CancellationError()
                }
                switch finalJob.state {
                case .done(let detail):
                    let bytes = ((try? FileManager.default.attributesOfItem(atPath: finalJob.url.path)[.size]) as? NSNumber)?.int64Value ?? 0
                    written.append(.object([
                        "kind": .string(entry.item.kind),
                        "file": .string(finalJob.url.lastPathComponent),
                        "version": .string(versionNames[entry.item.versionID] ?? "Main"),
                        "bytes": .int(Int(bytes)),
                        "detail": .string(detail),
                    ]))
                case .failed(let why):
                    failed.append(.object([
                        "kind": .string(entry.item.kind),
                        "name": .string(entry.item.fileName),
                        "reason": .string(why),
                    ]))
                case .cancelled:
                    cancelledByExportPanel += 1
                    if work.isCancelled || tracker.isCancelled { throw CancellationError() }
                    failed.append(.object([
                        "kind": .string(entry.item.kind),
                        "name": .string(entry.item.fileName),
                        "reason": .string("Cancelled in the Export panel."),
                    ]))
                case .waiting, .running:
                    break
                }
            }

            try work.check()
            if cancelledByExportPanel > 0 && cancelledByExportPanel == queuedItems.count && written.isEmpty {
                throw CancellationError()
            }

            // Helper to write a text extra atomically into a free name, reserving against concurrent jobs.
            func writeTextExtra(kind: String, fileName: String, text: String) async {
                let desired = folderURL.appendingPathComponent(fileName)
                let reservedURL: URL? = await MainActor.run {
                    guard let free = AssistantPaths.pickFreeURL(desired: desired, reserved: video.activeExportPaths) else { return nil }
                    video.reserveExportPath(free.path)
                    return free
                }
                guard let reservedURL else {
                    failed.append(.object(["kind": .string(kind), "name": .string(fileName), "reason": .string("Could not find a free file name.")]))
                    return
                }
                defer {
                    Task { @MainActor in video.releaseExportPath(reservedURL.path) }
                }
                do {
                    guard canWrite() else {
                        throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                    }
                    let temp = folderURL.appendingPathComponent(".rawboy-extra-\(UUID().uuidString).part")
                    try Data(text.utf8).write(to: temp, options: .atomic)
                    let finalURL = try AssistantPaths.moveIntoFreeURL(from: temp, desired: desired, startingAt: reservedURL, canProceed: canWrite)
                    let bytes = ((try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size]) as? NSNumber)?.int64Value ?? 0
                    written.append(.object([
                        "kind": .string(kind),
                        "file": .string(finalURL.lastPathComponent),
                        "bytes": .int(Int(bytes)),
                    ]))
                } catch {
                    failed.append(.object([
                        "kind": .string(kind),
                        "name": .string(fileName),
                        "reason": .string(error.localizedDescription),
                    ]))
                }
                let done = progressTracker.addExtra(0.25)
                jobs.updateProgress(id: jobID, progress: totalWeight > 0 ? done / totalWeight : 1)
            }

            // 2. Write extras (chapters, captions, cover).
            if let ch = capturedPlan.chapters {
                try work.check()
                if let text = ch.text {
                    await writeTextExtra(kind: "chapters", fileName: ch.fileName, text: text)
                } else {
                    failed.append(.object([
                        "kind": .string("chapters"),
                        "name": .string(ch.fileName),
                        "reason": .string(ch.problem ?? "Could not build chapters."),
                    ]))
                    let done = progressTracker.addExtra(0.25)
                    jobs.updateProgress(id: jobID, progress: totalWeight > 0 ? done / totalWeight : 1)
                }
            }

            if extras.captions {
                try work.check()
                let hasAnyText = capturedPlan.captions.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if !hasAnyText {
                    failed.append(.object([
                        "kind": .string("captions"),
                        "name": .string("\(capturedBaseName).srt"),
                        "reason": .string("There are no captions in the exported range."),
                    ]))
                    let done = progressTracker.addExtra(0.5)
                    jobs.updateProgress(id: jobID, progress: totalWeight > 0 ? done / totalWeight : 1)
                } else {
                    for cap in capturedPlan.captions {
                        try work.check()
                        let kind = cap.fileName.hasSuffix(".vtt") ? "captions_vtt" : "captions_srt"
                        await writeTextExtra(kind: kind, fileName: cap.fileName, text: cap.text)
                    }
                }
            }

            if let cov = capturedPlan.cover {
                try work.check()
                jobs.updateProgress(id: jobID, progress: min(0.99, progressTracker.addExtra(0) / max(1, totalWeight)), detail: "Writing cover \(cov.fileName)")
                let desired = folderURL.appendingPathComponent(cov.fileName)
                let reservedURL: URL? = await MainActor.run {
                    guard let free = AssistantPaths.pickFreeURL(desired: desired, reserved: video.activeExportPaths) else { return nil }
                    video.reserveExportPath(free.path)
                    return free
                }
                if let reservedURL {
                    defer {
                        Task { @MainActor in video.releaseExportPath(reservedURL.path) }
                    }
                    do {
                        guard canWrite() else {
                            throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                        }
                        let (finalURL, bytes) = try await video.writeCoverFrame(
                            project: cov.project,
                            material: materialSnapshot,
                            at: cov.time,
                            to: desired,
                            startingAt: reservedURL,
                            canWrite: canWrite,
                            work: work
                        )
                        written.append(.object([
                            "kind": .string("cover"),
                            "file": .string(finalURL.lastPathComponent),
                            "bytes": .int(Int(bytes)),
                        ]))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failed.append(.object([
                            "kind": .string("cover"),
                            "name": .string(cov.fileName),
                            "reason": .string(error.localizedDescription),
                        ]))
                    }
                } else {
                    failed.append(.object([
                        "kind": .string("cover"),
                        "name": .string(cov.fileName),
                        "reason": .string("Could not find a free file name."),
                    ]))
                }
                let done = progressTracker.addExtra(0.25)
                jobs.updateProgress(id: jobID, progress: totalWeight > 0 ? done / totalWeight : 1)
            }

            try work.check()
            if written.isEmpty && !failed.isEmpty {
                let reasons = failed.prefix(Self.maxErrorListEntries).compactMap { entry -> String? in
                    guard let obj = entry.objectValue else { return nil }
                    let label = obj["name"]?.stringValue ?? obj["kind"]?.stringValue ?? "export"
                    let reason = obj["reason"]?.stringValue ?? "failed"
                    return "\(label): \(reason)"
                }.joined(separator: "; ")
                throw AssistantError(code: .failed, message: "Export failed: \(reasons)")
            }

            var out: [String: AssistantJSON] = [
                "revision": .int(startRevision),
                "folder": .string(folderPath),
                "written": .array(written),
            ]
            if !failed.isEmpty {
                out["failed"] = .array(Array(failed.prefix(Self.maxErrorListEntries)))
                if failed.count > Self.maxErrorListEntries {
                    out["failed_truncated"] = .int(failed.count - Self.maxErrorListEntries)
                }
            }
            if !capturedWarnings.isEmpty {
                out["warnings"] = .array(capturedWarnings.map { .string($0) })
            }
            if totalCombinedUnmarked > 0 {
                out["unmarked_clips"] = .array(combinedUnmarked)
                out["unmarked_clips_count"] = .int(totalCombinedUnmarked)
            }
            return .object(out)
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "files": .int(totalFiles),
            "revision": .int(startRevision),
        ])
    }

    // MARK: - video_look

    private func handleLook(_ args: [String: AssistantJSON]) async throws -> (AssistantJSON, AssistantImagePayload) {
        try validateKeys(args, allowed: ["version", "times", "clip", "count", "size"])
        let host = try requireHost()
        let began = Date()

        // Refuse immediately when Settings › Claude › Pictures is set to Never (without rendering or touching files).
        guard host.picturesAllowed else {
            throw AssistantError(code: .not_allowed, message: Self.picturesOffMessage)
        }

        let hasTimes = args["times"] != nil && args["times"] != .null
        let hasClip = args["clip"] != nil && args["clip"] != .null
        guard hasTimes != hasClip else {
            throw AssistantError(code: .invalid, message: "Pass either 'times' or 'clip', not both and not neither.")
        }
        if hasTimes, let rawCount = args["count"], rawCount != .null {
            throw AssistantError(code: .invalid, message: "Argument 'count' is only valid when 'clip' is given.")
        }

        let targetSize: Int
        if let rawSize = args["size"], rawSize != .null {
            guard let s = rawSize.intValue, s >= AssistantLookSheet.minSize, s <= AssistantLookSheet.maxSize else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'size' must be an integer between \(AssistantLookSheet.minSize) and \(AssistantLookSheet.maxSize)."
                )
            }
            targetSize = s
        } else {
            targetSize = AssistantLookSheet.defaultSize
        }

        let requestedClipCount: Int
        if let rawCount = args["count"], rawCount != .null {
            guard let c = rawCount.intValue, c >= 1, c <= AssistantLookSheet.maxFrames else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'count' must be an integer between 1 and \(AssistantLookSheet.maxFrames)."
                )
            }
            requestedClipCount = c
        } else {
            requestedClipCount = AssistantLookSheet.defaultClipCount
        }

        var parsedTimes: [Double] = []
        if hasTimes {
            guard let arr = args["times"]?.arrayValue, !arr.isEmpty, arr.count <= AssistantLookSheet.maxFrames else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'times' must be an array of 1 to \(AssistantLookSheet.maxFrames) finite numbers."
                )
            }
            for item in arr {
                guard let t = item.doubleValue, t.isFinite, t >= 0 else {
                    throw AssistantError(code: .invalid, message: "Every entry in 'times' must be a finite number >= 0.")
                }
                parsedTimes.append(t)
            }
        }

        let versionArg = try optionalString(args, "version")
        let clipArg = try optionalString(args, "clip")

        let video = host.videoModel
        // Open project media first so frames right after opening a project never render black.
        var seenRev = -1
        for _ in 0..<5 where seenRev != video.revision {
            seenRev = video.revision
            _ = await video.openAll()
        }
        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }
        guard host.picturesAllowed else { throw AssistantError(code: .not_allowed, message: Self.picturesOffMessage) }

        // Take ONE immutable snapshot of the project and material.
        let baseProject = video.project
        let materialSnapshot = video.material
        let startToken = video.projectToken
        let startRevision = video.revision
        let macID = video.macID
        let coverTroubleSnapshot = video.coverTrouble

        var versionUUID: UUID?
        if let versionArg {
            let uuid = try parseUUID(versionArg, field: "version")
            guard baseProject.versions.contains(where: { $0.id == uuid }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No version with id '\(versionArg)'.",
                    allowed: baseProject.versions.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                )
            }
            versionUUID = uuid
        }
        let versionName = versionUUID.flatMap { id in baseProject.versions.first { $0.id == id }?.name } ?? "Main"
        let appliedProject = baseProject.applied(versionUUID)
        let totalDuration = appliedProject.duration
        guard !appliedProject.playing.clips.isEmpty, totalDuration > 0 else {
            throw AssistantError(code: .invalid, message: "The timeline has no visible clips in \(versionName).")
        }

        let times: [Double]
        if let clipArg {
            let clipUUID = try parseUUID(clipArg, field: "clip")
            guard let idx = appliedProject.clips.firstIndex(where: { $0.id == clipUUID }) else {
                throw AssistantError(
                    code: .not_found,
                    message: "No clip with id '\(clipArg)'.",
                    allowed: appliedProject.clips.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                )
            }
            let c = appliedProject.clips[idx]
            guard !c.hidden, c.duration > 0 else {
                throw AssistantError(code: .invalid, message: "Clip '\(c.name)' is hidden in \(versionName).")
            }
            let clipStart = appliedProject.starts[idx]
            let clipDur = c.duration
            times = (0..<requestedClipCount).map { i in
                clipStart + (Double(i) + 0.5) / Double(requestedClipCount) * clipDur
            }
        } else {
            for t in parsedTimes where t > totalDuration + 1e-6 {
                throw AssistantError(
                    code: .invalid,
                    message: "Time \(AssistantJSON.round3(t)) s is past the end of \(versionName) (\(AssistantJSON.round3(totalDuration)) s)."
                )
            }
            times = parsedTimes.map { min($0, totalDuration) }
        }

        // Find EVERY clip and overlay visible at any requested time using VideoTimeline's own rules.
        var visibleItems: [VideoVisibleItem] = []
        var seenVisible = Set<String>()
        for t in times {
            for item in VideoTimeline.visibleItems(in: appliedProject, at: t) {
                let key = "\(item.isOverlay ? "o" : "c"):\(item.itemID.uuidString)"
                if seenVisible.insert(key).inserted {
                    visibleItems.append(item)
                }
            }
        }
        guard !visibleItems.isEmpty else {
            throw AssistantError(code: .invalid, message: "No visible clips found at the requested times in \(versionName).")
        }

        let work = VideoWork()
        let frameLabel = "Claude: looking at \(times.count) frame\(times.count == 1 ? "" : "s")"
        let callToken = host.beginCall(label: frameLabel, work: work)
        defer { host.endCall(callToken) }

        // Opening the files counts too: the helper stops waiting after 45 seconds.
        let timeoutSeconds = self.lookTimeoutSeconds - Date().timeIntervalSince(began)
        let timedOut = CancelFlagBox()
        let timeoutTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeoutSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            timedOut.set()
            work.cancel()
        }
        defer { timeoutTask.cancel() }

        let capturedItems = visibleItems
        let capturedVersionUUID = versionUUID
        let capturedTimes = times

        let renderOutcome: (composed: AssistantLookSheet.Composed, stampsAfter: [String: VideoFileStamp])
        do {
            renderOutcome = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    try work.check()

                    // 1. Read fresh file stamps for every visible file BEFORE rendering.
                    var uniquePaths: [String] = []
                    var seenPaths = Set<String>()
                    for item in capturedItems where seenPaths.insert(item.clip.path).inserted {
                        uniquePaths.append(item.clip.path)
                    }
                    var stampsBefore: [String: VideoFileStamp?] = [:]
                    for path in uniquePaths {
                        try work.check()
                        stampsBefore[path] = VideoFileStamp.read(atPath: path)
                    }

                    // 2. Refuse if ANY visible clip or overlay lacks a valid OK for Claude mark in this version.
                    var unmarkedNames: [String] = []
                    var seenUnmarked = Set<String>()
                    for item in capturedItems {
                        let stamp = stampsBefore[item.clip.path] ?? nil
                        if stamp == nil {
                            // If a check exists for this clip ignoring the stamp, it's missing/offline (reported below);
                            // otherwise it was never marked OK.
                            if !baseProject.hasClaudeCheckIgnoringStamp(
                                item.clip, in: capturedVersionUUID, macID: macID, isOverlay: item.isOverlay
                            ) {
                                if seenUnmarked.insert(item.clip.name).inserted { unmarkedNames.append(item.clip.name) }
                            }
                        } else if !baseProject.isOKForClaude(
                            item.clip, in: capturedVersionUUID, stamp: stamp, macID: macID, isOverlay: item.isOverlay
                        ) {
                            if seenUnmarked.insert(item.clip.name).inserted { unmarkedNames.append(item.clip.name) }
                        }
                    }
                    if !unmarkedNames.isEmpty {
                        let listed = unmarkedNames.prefix(Self.maxErrorListEntries).joined(separator: ", ")
                        let more = unmarkedNames.count > Self.maxErrorListEntries
                            ? " (and \(unmarkedNames.count - Self.maxErrorListEntries) more)" : ""
                        var extra = ""
                        if !appliedProject.coversShown {
                            extra = " Covers are also switched off in \(versionName)."
                        } else if let auto = appliedProject.autoCover, VideoCoverDetection(auto.detection).isOff {
                            extra = " Auto Cover Detection is also at 0%."
                        }
                        throw AssistantError(
                            code: .not_allowed,
                            message: "Not marked OK for Claude in \(versionName): \(listed)\(more).\(extra) Open each clip's Cover panel in \(versionName) and click Check… to mark it OK for Claude."
                        )
                    }

                    // 3. Refuse if covers are switched off in this version.
                    guard appliedProject.coversShown else {
                        throw AssistantError(
                            code: .not_allowed,
                            message: "Covers are switched off in \(versionName). Switch covers on in \(versionName) before calling video_look."
                        )
                    }

                    // 4. Refuse if Auto Cover is on with Detection at 0%.
                    if let auto = appliedProject.autoCover, VideoCoverDetection(auto.detection).isOff {
                        throw AssistantError(
                            code: .not_allowed,
                            message: "Auto Cover Detection is at 0%. Raise Detection or switch Auto Cover off before calling video_look."
                        )
                    }

                    // 5. Refuse at once (never waiting) if Auto Cover still has to look through any visible clip or failed.
                    if let auto = appliedProject.autoCover {
                        var failedNames: [String] = []
                        var seenFailed = Set<String>()
                        var pendingNames: [String] = []
                        var seenPending = Set<String>()
                        for item in capturedItems {
                            if coverTroubleSnapshot[item.clip.path] != nil {
                                if seenFailed.insert(item.clip.name).inserted { failedNames.append(item.clip.name) }
                            } else if !item.clip.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection).isEmpty {
                                if seenPending.insert(item.clip.name).inserted { pendingNames.append(item.clip.name) }
                            }
                        }
                        if !failedNames.isEmpty {
                            let listed = failedNames.prefix(Self.maxErrorListEntries).joined(separator: ", ")
                            let more = failedNames.count > Self.maxErrorListEntries ? " (+\(failedNames.count - Self.maxErrorListEntries) more)" : ""
                            throw AssistantError(
                                code: .unavailable,
                                message: "Auto Cover failed on: \(listed)\(more). Fix Auto Cover or leave those clips out before calling video_look."
                            )
                        }
                        if !pendingNames.isEmpty {
                            let listed = pendingNames.prefix(Self.maxErrorListEntries).joined(separator: ", ")
                            let more = pendingNames.count > Self.maxErrorListEntries ? " (+\(pendingNames.count - Self.maxErrorListEntries) more)" : ""
                            throw AssistantError(
                                code: .unavailable,
                                message: "Auto Cover is still looking through: \(listed)\(more). Wait until Auto Cover finishes and try again."
                            )
                        }
                    }

                    // 6. Refuse if more than 16 covers show at once at any requested time.
                    let frameMargin = 1.0 / max(1.0, VideoRate.exact(appliedProject.fps)) + 0.001
                    for t in capturedTimes {
                        let lo = max(0, t - frameMargin)
                        let hi = t + frameMargin
                        if let crowded = appliedProject.crowdedCovers(from: lo, to: hi).first {
                            throw AssistantError(
                                code: .not_allowed,
                                message: "\(crowded.clip.name) has more than \(VideoCover.most) covers at once at \(AssistantLookSheet.timecode(crowded.at)). Remove the ones that aren't needed before calling video_look."
                            )
                        }
                    }

                    // 7. Refuse if any visible file is missing or offline.
                    var missingNames: [String] = []
                    var seenMissing = Set<String>()
                    for item in capturedItems {
                        if (stampsBefore[item.clip.path] ?? nil) == nil {
                            if seenMissing.insert(item.clip.name).inserted { missingNames.append(item.clip.name) }
                        }
                    }
                    if !missingNames.isEmpty {
                        let listed = missingNames.prefix(Self.maxErrorListEntries).joined(separator: ", ")
                        let more = missingNames.count > Self.maxErrorListEntries ? " (+\(missingNames.count - Self.maxErrorListEntries) more)" : ""
                        throw AssistantError(
                            code: .unavailable,
                            message: "Missing or offline file(s): \(listed)\(more). Restore or download them on this Mac before calling video_look."
                        )
                    }

                    // A clip whose movement isn't known yet would be drawn unsteadied, with edges nobody checked.
                    let unsteadied = capturedItems.filter {
                        !$0.isOverlay && $0.clip.stabilise && !$0.clip.isPhoto && materialSnapshot.steady[$0.clip.path] == nil
                    }
                    if let first = unsteadied.first {
                        throw AssistantError(
                            code: .unavailable,
                            message: "\(first.clip.name) is still being steadied. Try again once that is done."
                        )
                    }

                    try work.check()

                    // The files are opened anew after their stamps were read, and only their own frames are drawn: what is in
                    // memory, or in a copy made earlier, may be from before a file was replaced.
                    var freshMaterial = materialSnapshot
                    for path in uniquePaths {
                        freshMaterial.media[path] = nil
                        freshMaterial.stills[path] = nil
                    }
                    var drawn = appliedProject
                    for i in drawn.clips.indices { drawn.clips[i].useSourceFrames() }
                    for i in drawn.overlays.indices { drawn.overlays[i].clip.useSourceFrames() }

                    // 8. Render the immutable snapshot off `@MainActor` with `renderFrames`.
                    let aspect = Double(max(1, appliedProject.width)) / Double(max(1, appliedProject.height))
                    let plannedLayout = AssistantLookSheet.layout(
                        frameCount: capturedTimes.count,
                        frameAspect: aspect,
                        targetLongSide: targetSize
                    )
                    let frames = try await VideoEditorModel.renderFrames(
                        project: drawn,
                        material: freshMaterial,
                        times: capturedTimes,
                        maxLongSide: plannedLayout.renderMaxLongSide,
                        allowStaleBetween: false,
                        work: work
                    )
                    guard frames.count == capturedTimes.count else {
                        throw AssistantError(code: .failed, message: "Could not render all requested frames.")
                    }
                    try work.check()

                    // 9. Re-read file stamps AFTER rendering: if any file changed, send nothing.
                    var stampsAfter: [String: VideoFileStamp] = [:]
                    for path in uniquePaths {
                        try work.check()
                        guard let after = VideoFileStamp.read(atPath: path),
                              let before = stampsBefore[path] ?? nil,
                              after == before
                        else {
                            throw AssistantError(
                                code: .stale,
                                message: "A clip file changed on disk while rendering; no picture was sent. Check the clip again in RawBoy Desktop."
                            )
                        }
                        stampsAfter[path] = after
                    }

                    // 10. Compose sRGB JPEG contact sheet in memory with timecodes only and zero metadata.
                    try work.check()
                    let composed = try AssistantLookSheet.compose(
                        frames: frames,
                        times: capturedTimes,
                        targetLongSide: targetSize
                    )
                    try work.check()
                    return (composed, stampsAfter)
                }.value
            } onCancel: {
                work.cancel()
            }
        } catch is CancellationError {
            if timedOut.isSet {
                throw AssistantError(
                    code: .failed,
                    message: "Rendering \(times.count) frame\(times.count == 1 ? "" : "s") took longer than 45 seconds. Ask for fewer frames or a smaller size."
                )
            }
            if host.isStopped {
                throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
            }
            if !host.isAssistantEnabled {
                throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
            }
            throw AssistantError(code: .failed, message: "video_look was cancelled.")
        }

        // 11. Final check right before answering (no `await` below): switch, Pictures setting, Stop, project and Take Back.
        guard !work.isCancelled && !Task.isCancelled else {
            if timedOut.isSet {
                throw AssistantError(
                    code: .failed,
                    message: "Rendering \(times.count) frame\(times.count == 1 ? "" : "s") took longer than 45 seconds. Ask for fewer frames or a smaller size."
                )
            }
            throw AssistantError(code: .failed, message: "video_look was cancelled.")
        }
        guard host.isAssistantEnabled else {
            throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
        }
        guard !host.isStopped else {
            throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
        }
        guard host.picturesAllowed else {
            throw AssistantError(code: .not_allowed, message: Self.picturesOffMessage)
        }
        guard video.projectToken == startToken else {
            throw AssistantError(code: .stale, message: "A different project was opened while rendering; no picture was sent.")
        }
        // Check whether any mark for the rendered items was taken back meanwhile.
        let liveChecks = video.project.checked
        let liveMacID = video.macID
        var takenBack: [String] = []
        var seenTakenBack = Set<String>()
        for item in visibleItems {
            let stamp = renderOutcome.stampsAfter[item.clip.path]
            let stillMarked = liveChecks.contains {
                $0.matches(clip: item.clip, in: baseProject, versionID: versionUUID, stamp: stamp, macID: liveMacID, isOverlay: item.isOverlay)
            }
            if !stillMarked && seenTakenBack.insert(item.clip.name).inserted {
                takenBack.append(item.clip.name)
            }
        }
        if !takenBack.isEmpty {
            let listed = takenBack.prefix(Self.maxErrorListEntries).joined(separator: ", ")
            let more = takenBack.count > Self.maxErrorListEntries ? " (+\(takenBack.count - Self.maxErrorListEntries) more)" : ""
            throw AssistantError(
                code: .not_allowed,
                message: "OK for Claude was taken back while rendering for: \(listed)\(more); no picture was sent."
            )
        }

        let clipRows: [AssistantJSON] = visibleItems.map { item in
            .object([
                item.isOverlay ? "overlay" : "clip": .string(item.itemID.uuidString),
                "name": .string(item.clip.name),
            ])
        }
        var meta: [String: AssistantJSON] = [
            "times": .array(times.map { .seconds($0) }),
            "clips": .array(clipRows),
            "size": .array([.int(renderOutcome.composed.width), .int(renderOutcome.composed.height)]),
            "revision": .int(startRevision),
        ]
        if let versionUUID {
            meta["version"] = .string(versionUUID.uuidString)
        }
        let imagePayload = AssistantImagePayload(
            mimeType: "image/jpeg",
            data: renderOutcome.composed.jpegData.base64EncodedString()
        )
        return (.object(meta), imagePayload)
    }

    // MARK: - video_montage

    private func handleMontage(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(
            args,
            allowed: ["files", "music", "pace", "transitions", "preset", "width", "height", "fps", "clip_sound", "seed", "expected_revision"]
        )
        let host = try requireHost()
        let video = host.videoModel
        let expectedRevision = try requiredInt(args, "expected_revision")

        guard let rawFiles = args["files"], rawFiles != .null, let fileItems = rawFiles.arrayValue, !fileItems.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'files' must be a non-empty array of absolute file paths.")
        }
        guard fileItems.count <= AssistantCatalog.maxImportPaths else {
            throw AssistantError(code: .invalid, message: "Argument 'files' has \(fileItems.count) entries; pass at most \(AssistantCatalog.maxImportPaths) files.")
        }
        var rawFileStrings: [String] = []
        rawFileStrings.reserveCapacity(fileItems.count)
        for item in fileItems {
            guard let s = item.stringValue, !s.isEmpty else {
                throw AssistantError(code: .invalid, message: "Each entry in 'files' must be a non-empty string.")
            }
            rawFileStrings.append(s)
        }

        let rawMusic = try optionalString(args, "music")
        if let rawMusic, rawMusic.isEmpty {
            throw AssistantError(code: .invalid, message: "Argument 'music' must be a non-empty file path when provided.")
        }

        let pace: MontagePace
        if let paceStr = try optionalString(args, "pace") {
            guard let p = MontagePace(rawValue: paceStr) else {
                throw AssistantError(code: .invalid, message: "Invalid value '\(paceStr)' for 'pace'.", allowed: AssistantCatalog.montagePaces)
            }
            pace = p
        } else {
            pace = .medium
        }

        let style: MontageStyle
        if let transStr = try optionalString(args, "transitions") {
            guard let st = MontageStyle(rawValue: transStr) else {
                throw AssistantError(code: .invalid, message: "Invalid value '\(transStr)' for 'transitions'.", allowed: AssistantCatalog.montageTransitions)
            }
            style = st
        } else {
            style = .mixed
        }

        let presetStr = try optionalString(args, "preset")
        let widthArg = try optionalInt(args, "width")
        let heightArg = try optionalInt(args, "height")
        if presetStr != nil && (widthArg != nil || heightArg != nil) {
            throw AssistantError(code: .invalid, message: "Pass either 'preset' or 'width'+'height', not both.")
        }
        if (widthArg != nil) != (heightArg != nil) {
            throw AssistantError(code: .invalid, message: "Provide both 'width' and 'height' together (or use 'preset').")
        }

        let frameSize: VideoFrameSize
        if let presetStr {
            guard let found = VideoFrameSize.presets.first(where: { $0.label == presetStr }) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Unknown frame preset '\(presetStr)'.",
                    allowed: VideoFrameSize.presets.map(\.label)
                )
            }
            frameSize = found
        } else if let w = widthArg, let h = heightArg {
            let range = AssistantEdits.versionDimensionRange
            guard range.contains(w), w % 2 == 0 else {
                throw AssistantError(code: .invalid, message: "Argument 'width' (\(w)) must be an even integer in [\(range.lowerBound), \(range.upperBound)].")
            }
            guard range.contains(h), h % 2 == 0 else {
                throw AssistantError(code: .invalid, message: "Argument 'height' (\(h)) must be an even integer in [\(range.lowerBound), \(range.upperBound)].")
            }
            frameSize = VideoFrameSize(width: w, height: h, label: "\(w) × \(h)")
        } else {
            frameSize = VideoFrameSize.presets[0]
        }

        let fps: Double
        if let fpsArg = try optionalDouble(args, "fps") {
            guard let matched = VideoProject.frameRates.first(where: { abs($0 - fpsArg) < 1e-4 }) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'fps' (\(AssistantJSON.round3(fpsArg))) is not a supported frame rate.",
                    allowed: VideoProject.frameRates.map { VideoRate.label($0) }
                )
            }
            fps = matched
        } else {
            fps = 30.0
        }

        let clipSound = try optionalBool(args, "clip_sound") ?? false

        let seed: UInt32
        if let seedArg = try optionalInt(args, "seed") {
            guard seedArg >= 0, seedArg <= Int(UInt32.max) else {
                throw AssistantError(code: .invalid, message: "Argument 'seed' must be an integer between 0 and \(UInt32.max).")
            }
            seed = UInt32(seedArg)
        } else {
            seed = UInt32.random(in: 1...UInt32.max)
        }

        try await waitForDragToEnd(host: host)
        try mayChange(host, expectedRevision)
        try refuseWhileBusy(video)
        if let reason = video.flushForProjectSwitch() {
            throw AssistantError(
                code: .not_allowed,
                message: "\(reason) Ask the user to save it in RawBoy Desktop, or call video_project with action 'save_as'."
            )
        }

        let startToken = video.projectToken
        let startRevision = video.revision
        let approvals = host.approvals
        let sourcePaths = projectSourcePaths(for: video)

        let (projectFiles, resolvedFiles, resolvedMusic) = try await Task.detached(priority: .userInitiated) {
            let known = AssistantPaths.ProjectFiles(sourcePaths)
            var checkedFiles: [(file: AssistantPaths.ResolvedPath, allowed: Bool)] = []
            for raw in rawFileStrings {
                let file: AssistantPaths.ResolvedPath
                do { file = try AssistantPaths.resolve(raw) } catch {
                    throw AssistantError(code: .invalid, message: "\(error.localizedDescription) ('\((raw as NSString).lastPathComponent)')")
                }
                let allowed = known.contains(file) || approvals.isAllowedOffMain(file.path)
                if allowed {
                    switch AssistantPaths.statEntry(atPath: file.path) {
                    case .regular: break
                    case .directory:
                        throw AssistantError(
                            code: .invalid,
                            message: "'\(file.lastComponent)' is a folder; call rawboy_find_media first to list files inside it, then pass those file paths."
                        )
                    case nil:
                        throw AssistantError(code: .not_found, message: "File '\(file.lastComponent)' does not exist.")
                    case .other:
                        throw AssistantError(code: .invalid, message: "'\(file.lastComponent)' is not a regular file.")
                    }
                }
                checkedFiles.append((file, allowed))
            }
            var checkedMusic: (file: AssistantPaths.ResolvedPath, allowed: Bool)?
            if let rawMusic {
                let mFile: AssistantPaths.ResolvedPath
                do { mFile = try AssistantPaths.resolve(rawMusic) } catch {
                    throw AssistantError(code: .invalid, message: "\(error.localizedDescription) ('\((rawMusic as NSString).lastPathComponent)')")
                }
                let allowed = known.contains(mFile) || approvals.isAllowedOffMain(mFile.path)
                if allowed {
                    switch AssistantPaths.statEntry(atPath: mFile.path) {
                    case .regular: break
                    case .directory:
                        throw AssistantError(code: .invalid, message: "'\(mFile.lastComponent)' is a folder; pass a sound file path for 'music'.")
                    case nil:
                        throw AssistantError(code: .not_found, message: "Music file '\(mFile.lastComponent)' does not exist.")
                    case .other:
                        throw AssistantError(code: .invalid, message: "'\(mFile.lastComponent)' is not a regular file.")
                    }
                }
                checkedMusic = (mFile, allowed)
            }
            return (known, checkedFiles, checkedMusic)
        }.value

        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }

        var unapprovedFiles = resolvedFiles
        if let resolvedMusic { unapprovedFiles.append(resolvedMusic) }
        var missingFolders: [AssistantPaths.ResolvedPath] = []
        for f in unapprovedFiles where !f.allowed {
            let folderToAsk = AssistantPaths.statEntry(atPath: f.file.path) == .directory ? f.file : f.file.parent
            if !missingFolders.contains(folderToAsk) { missingFolders.append(folderToAsk) }
        }
        var refusal: AssistantError?
        for folder in missingFolders.prefix(AssistantFolderApprovals.maxWaitingRequests) {
            do { _ = try requireApprovedFolder(folder.path, host: host) } catch let e as AssistantError { refusal = refusal ?? e }
        }
        if let refusal { throw refusal }
        if missingFolders.count <= AssistantFolderApprovals.maxWaitingRequests,
           let hidden = unapprovedFiles.first(where: { !$0.allowed && !approvals.isAllowed($0.file) }) {
            throw Self.hiddenFile(hidden.file)
        }

        let jobs = host.jobs
        try checkRoom(jobs)

        let fileURLs = resolvedFiles.map(\.file.url)
        let musicURL = resolvedMusic?.file.url
        let existingMedia = video.material.media
        let existingStills = video.material.stills

        let snap = jobs.start(kind: "montage", label: "making a montage") { [weak self] jobID, work in
            let ticket = UUID()
            if VideoEditorModel.needsConversion(fileURLs) {
                guard await video.takeTurn(ticket, work) else { throw CancellationError() }
            }
            let run: @Sendable () async throws -> AssistantJSON = { [weak self] in
                let built: VideoMontageBuilt
                do {
                    built = try await VideoEditorModel.buildMontage(
                        files: fileURLs,
                        music: musicURL,
                        pace: pace,
                        style: style,
                        size: frameSize,
                        fps: fps,
                        seed: seed,
                        clipSound: clipSound,
                        strictMusic: true,
                        existingMedia: existingMedia,
                        existingStills: existingStills,
                        isCancelled: { work.isCancelled },
                        canRead: { url in
                            guard approvals.isAllowedOffMain(url.path) || projectFiles.contains(url.path) else {
                                return "Folder is no longer approved for Claude."
                            }
                            if url.pathExtension.lowercased() == "rbraw" {
                                return "\(url.lastPathComponent) is a RAW take: bring it in with video_import first."
                            }
                            return Self.offlineReason(url)
                        },
                        onStatus: { text in
                            jobs.updateProgress(id: jobID, progress: 0.4, detail: text)
                        }
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch let fail as VideoMontageFailure {
                    throw AssistantError(code: .failed, message: fail.message)
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: error.localizedDescription)
                }
                try work.check()

                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    if video.busy != nil {
                        return .failure(AssistantError(code: .app_busy, message: "RawBoy Desktop is importing files for the user; nothing was replaced."))
                    }
                    if let reason = video.flushForProjectSwitch() {
                        return .failure(AssistantError(
                            code: .not_allowed,
                            message: "\(reason) Nothing was replaced."
                        ))
                    }
                    guard video.projectToken == startToken, video.revision == startRevision else {
                        return .failure(AssistantError(
                            code: .not_allowed,
                            message: "The project changed while the montage was being made; nothing was replaced."
                        ))
                    }

                    let replacedHadAutoCover = video.project.autoCover != nil
                    jobs.setProtectedFromCancelAll(jobID, true)
                    defer { jobs.setProtectedFromCancelAll(jobID, false) }
                    video.applyBuiltMontage(built)
                    host.switchToVideoMode()

                    var out: [String: AssistantJSON] = [
                        "revision": .int(video.revision),
                        "clips": .int(built.project.clips.count),
                        "duration": .seconds(built.project.duration),
                        "bpm": .seconds(built.bpm),
                        "width": .int(built.project.width),
                        "height": .int(built.project.height),
                        "fps": .seconds(built.project.fps),
                        "seed": .int(Int(seed)),
                        "auto_cover": .bool(false),
                    ]
                    if !built.problems.isEmpty {
                        out["problems"] = .array(built.problems.prefix(Self.maxErrorListEntries).map { prob in
                            .object([
                                "name": .string((prob.path as NSString).lastPathComponent),
                                "message": .string(prob.message),
                            ])
                        })
                        if built.problems.count > Self.maxErrorListEntries {
                            out["problems_truncated"] = .int(built.problems.count - Self.maxErrorListEntries)
                        }
                    }
                    if replacedHadAutoCover {
                        out["warnings"] = .array([
                            .string("Auto Cover is off in the new montage (it was on in the replaced project)."),
                        ])
                    }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
            do {
                let result = try await run()
                await video.endTurn(ticket)
                return result
            } catch {
                await video.endTurn(ticket)
                throw error
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "files": .int(fileURLs.count),
        ])
    }

    // MARK: - video_music

    private func handleMusic(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validateKeys(
            args,
            allowed: [
                "action",
                "path", "at", "loop", "volume", "fade_in", "fade_out",
                "description", "seconds", "tempo", "seed", "add",
                "song", "expected_revision",
            ]
        )
        let action = try requiredString(args, "action", allowed: AssistantCatalog.musicActions)
        switch action {
        case "add":
            let allowed = ["action", "at", "expected_revision", "fade_in", "fade_out", "instance", "loop", "path", "volume"]
            for key in args.keys.sorted() where !allowed.contains(key) {
                throw AssistantError(code: .invalid, message: "Argument '\(key)' is not allowed when action is 'add'.", allowed: allowed)
            }
            return try await handleMusicAdd(args)
        case "generate":
            let allowed = ["action", "add", "description", "instance", "seconds", "seed", "tempo"]
            for key in args.keys.sorted() where !allowed.contains(key) {
                throw AssistantError(code: .invalid, message: "Argument '\(key)' is not allowed when action is 'generate'.", allowed: allowed)
            }
            return try handleMusicGenerate(args)
        case "align":
            let allowed = ["action", "expected_revision", "instance", "song"]
            for key in args.keys.sorted() where !allowed.contains(key) {
                throw AssistantError(code: .invalid, message: "Argument '\(key)' is not allowed when action is 'align'.", allowed: allowed)
            }
            return try await handleMusicAlign(args)
        default:
            throw AssistantError(code: .invalid, message: "Invalid action '\(action)'.", allowed: AssistantCatalog.musicActions)
        }
    }

    private func handleMusicAdd(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel
        let rawPath = try requiredString(args, "path")
        let expectedRevision = try requiredInt(args, "expected_revision")
        let atArg = try optionalDouble(args, "at")
        let loopArg = try optionalBool(args, "loop")
        let volumeArg = try optionalDouble(args, "volume")
        let fadeInArg = try optionalDouble(args, "fade_in")
        let fadeOutArg = try optionalDouble(args, "fade_out")

        if let atArg {
            guard atArg >= 0, atArg <= AssistantEdits.maxTimelineTime else {
                throw AssistantError(code: .invalid, message: "Argument 'at' must be between 0 and \(Int(AssistantEdits.maxTimelineTime)) seconds.")
            }
        }
        if let v = volumeArg, (v < AssistantEdits.clipVolumeRange.lowerBound - 1e-9 || v > AssistantEdits.clipVolumeRange.upperBound + 1e-9) {
            throw AssistantError(code: .invalid, message: "Argument 'volume' must be in [0, 1.5].")
        }
        if let f = fadeInArg, (f < AssistantEdits.audioFadeRange.lowerBound - 1e-9 || f > AssistantEdits.audioFadeRange.upperBound + 1e-9) {
            throw AssistantError(code: .invalid, message: "Argument 'fade_in' must be in [0, 10].")
        }
        if let f = fadeOutArg, (f < AssistantEdits.audioFadeRange.lowerBound - 1e-9 || f > AssistantEdits.audioFadeRange.upperBound + 1e-9) {
            throw AssistantError(code: .invalid, message: "Argument 'fade_out' must be in [0, 10].")
        }

        let callToken = host.beginCall(label: "Claude: adding music")
        defer { host.endCall(callToken) }

        try await waitForDragToEnd(host: host)
        try mayChange(host, expectedRevision)

        let approvals = host.approvals
        let sourcePaths = projectSourcePaths(for: video)
        let (projectFiles, resolvedFile, allowed) = try await Task.detached(priority: .userInitiated) {
            let known = AssistantPaths.ProjectFiles(sourcePaths)
            let file: AssistantPaths.ResolvedPath
            do { file = try AssistantPaths.resolve(rawPath) } catch {
                throw AssistantError(code: .invalid, message: error.localizedDescription)
            }
            let isAllowed = known.contains(file) || approvals.isAllowedOffMain(file.path)
            if isAllowed {
                switch AssistantPaths.statEntry(atPath: file.path) {
                case .regular:
                    if VideoFileStamp.isOffline(atPath: file.path) {
                        throw AssistantError(code: .unavailable, message: "\(file.lastComponent) is only in the cloud, not on this Mac. Ask the user to download it first.")
                    }
                case nil:
                    throw AssistantError(code: .not_found, message: "File '\(file.lastComponent)' does not exist.")
                default:
                    throw AssistantError(code: .invalid, message: "'\(file.lastComponent)' is not a regular file.")
                }
            }
            return (known, file, isAllowed)
        }.value

        guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
        guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }

        if !allowed {
            _ = try requireApprovedFolder(resolvedFile.parent.path, host: host)
            throw Self.hiddenFile(resolvedFile)
        }

        let existingMedia = video.material.media
        let media: VideoMedia
        do {
            media = try await VideoEditorModel.loadAudioTrack(resolvedFile.url, existingMedia: existingMedia)
        } catch {
            throw AssistantError(code: .failed, message: error.localizedDescription)
        }

        try await waitForDragToEnd(host: host)
        try mayChange(host, expectedRevision)
        guard approvals.isAllowed(resolvedFile) || projectFiles.contains(resolvedFile) else {
            throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
        }

        let firstMusic = !video.project.audio.contains { !$0.isVoice }
        let start = atArg ?? 0
        let shouldLoop = loopArg ?? (firstMusic && atArg == nil)
        let volume = volumeArg.map { min(AssistantEdits.clipVolumeRange.upperBound, max(AssistantEdits.clipVolumeRange.lowerBound, $0)) } ?? 1.0
        let fadeIn = fadeInArg.map { min(AssistantEdits.audioFadeRange.upperBound, max(AssistantEdits.audioFadeRange.lowerBound, $0)) } ?? 0.0
        let fadeOut = fadeOutArg.map { min(AssistantEdits.audioFadeRange.upperBound, max(AssistantEdits.audioFadeRange.lowerBound, $0)) } ?? 2.0

        let added = video.insertAudioTrack(
            media,
            at: start,
            voice: false,
            loop: shouldLoop,
            volume: volume,
            fadeIn: fadeIn,
            fadeOut: fadeOut,
            label: "Claude: add music \(resolvedFile.lastComponent)",
            byAssistant: true
        )

        return .object([
            "action": .string("add"),
            "id": .string(added.id.uuidString),
            "name": .string(added.name),
            "start": .seconds(added.start),
            "loop": .bool(added.loop),
            "volume": .seconds(added.volume),
            "fade_in": .seconds(added.fadeIn),
            "fade_out": .seconds(added.fadeOut),
            "file_duration": .seconds(media.duration),
            "revision": .int(video.revision),
            "duration": .seconds(video.project.duration),
        ])
    }

    private func handleMusicGenerate(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel

        let rawDescription = try requiredString(args, "description")
        let cleanDescription = AssistantSanitize.cleanSingleLine(rawDescription)
        guard !cleanDescription.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'description' must be a non-empty string.")
        }
        guard cleanDescription.count <= AssistantCatalog.maxMusicDescriptionLength else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'description' must be at most \(AssistantCatalog.maxMusicDescriptionLength) characters (got \(cleanDescription.count))."
            )
        }

        guard let seconds = try optionalDouble(args, "seconds") else {
            throw AssistantError(code: .invalid, message: "Missing required number argument 'seconds'.")
        }
        guard seconds >= VideoMusicRules.lengths.lowerBound - 1e-9, seconds <= VideoMusicRules.lengths.upperBound + 1e-9 else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'seconds' (\(AssistantJSON.round3(seconds))) must be in [\(Int(VideoMusicRules.lengths.lowerBound)), \(Int(VideoMusicRules.lengths.upperBound))]."
            )
        }
        let clampedSeconds = min(VideoMusicRules.lengths.upperBound, max(VideoMusicRules.lengths.lowerBound, seconds))

        let tempoArg = try optionalInt(args, "tempo")
        if let tempoArg, !VideoMusicRules.tempos.contains(tempoArg) {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'tempo' (\(tempoArg)) must be in [\(VideoMusicRules.tempos.lowerBound), \(VideoMusicRules.tempos.upperBound)] BPM."
            )
        }

        let seedValue: UInt64
        if let seedArg = try optionalInt(args, "seed") {
            guard seedArg >= 0, seedArg <= Int(UInt32.max) else {
                throw AssistantError(code: .invalid, message: "Argument 'seed' must be an integer between 0 and \(UInt32.max).")
            }
            seedValue = UInt64(seedArg)
        } else {
            seedValue = UInt64.random(in: 0..<(1 << 32))
        }

        let shouldAdd = try optionalBool(args, "add") ?? true

        guard let maker = video.musicMaker else {
            throw AssistantError(code: .unavailable, message: "Generate Music is not available in this host.")
        }
        if let why = maker.unavailable {
            throw AssistantError(code: .unavailable, message: why)
        }
        guard video.musicInstalled else {
            throw AssistantError(
                code: .unavailable,
                message: "The music model is not installed. Ask the user to open Generate Music in RawBoy Desktop to download it; Claude never downloads models."
            )
        }
        guard video.music.work == nil else {
            throw AssistantError(
                code: .app_busy,
                message: "Generate Music is already running in RawBoy Desktop. Wait until it finishes and try again."
            )
        }
        let jobs = host.jobs
        if jobs.list().contains(where: { $0.kind == "music_generate" && $0.state == .running }) {
            throw AssistantError(
                code: .app_busy,
                message: "Music is already being generated for Claude. Wait for that job to finish or cancel it first."
            )
        }
        try checkRoom(jobs)

        let request = VideoMusicRequest(
            prompt: VideoMusicRules.prompt(cleanDescription, bpm: tempoArg),
            seconds: clampedSeconds + VideoMusicRules.spare,
            seed: seedValue
        )
        let modelsFolder = video.musicFolder
        let startToken = video.projectToken

        let snap = jobs.start(kind: "music_generate", label: "making music") { [weak self] jobID, work in
            try await video.inQueue("Claude: Making music", work: work) { [weak self] () async throws -> AssistantJSON in
                let progressTicker = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard !Task.isCancelled, !work.isCancelled else { return }
                        jobs.updateProgress(id: jobID, progress: min(0.95, work.progress))
                    }
                }
                defer { progressTicker.cancel() }

                let generated: VideoMusicAudio
                do {
                    generated = try await maker.make(request, models: modelsFolder, work: work)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let failure as VideoMusicFailure {
                    if failure.message.localizedCaseInsensitiveContains("already being made") {
                        throw AssistantError(code: .app_busy, message: failure.message)
                    }
                    throw AssistantError(code: .failed, message: failure.message)
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: error.localizedDescription)
                }
                try work.check()

                let finishedTrack = VideoMusicFinish.track(generated, seconds: clampedSeconds)
                let wavData = VideoMusicFinish.wav(finishedTrack)
                try work.check()

                // Checked before the file is written, so that nothing is left on the disk for a project that is gone.
                let targetFolder: URL = try await MainActor.run { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else { throw CancellationError() }
                    guard let host = self?.host else {
                        throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
                    }
                    guard host.isAssistantEnabled else { throw AssistantError(code: .off, message: AssistantPreferences.offMessage) }
                    guard !host.isStopped else { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }
                    guard host.videoModel.projectToken == startToken else {
                        throw AssistantError(code: .stale, message: "A different project was opened while generating music; nothing was saved.")
                    }
                    return host.videoModel.recordingFolder
                }

                let writtenURL: URL
                do {
                    writtenURL = try AssistantPaths.writeFreeMusicWAV(wavData, in: targetFolder)
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: "Cannot save generated music: \(error.localizedDescription)")
                }
                try work.check()

                let loadedMedia: VideoMedia?
                if shouldAdd {
                    do {
                        loadedMedia = try await VideoEditorModel.loadAudioTrack(writtenURL)
                    } catch {
                        throw AssistantError(code: .failed, message: error.localizedDescription)
                    }
                } else {
                    loadedMedia = nil
                }
                try work.check()

                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while generating music; \(writtenURL.lastPathComponent) was saved but not added."
                        ))
                    }

                    self.recordGeneratedFile(writtenURL.path, for: startToken)

                    var out: [String: AssistantJSON] = [
                        "action": .string("generate"),
                        "name": .string(writtenURL.lastPathComponent),
                        "path": .string(writtenURL.path),
                        "seconds": .seconds(finishedTrack.seconds),
                        "seed": .int(Int(seedValue)),
                        "added": .bool(shouldAdd),
                    ]
                    if shouldAdd, let loadedMedia {
                        let place = VideoMusicRules.placement(track: finishedTrack.seconds, video: video.project.duration)
                        let start = place.at ?? 0
                        let hasNonVoice = video.project.audio.contains { !$0.isVoice }
                        let shouldLoop = place.loop ?? (!hasNonVoice && place.at == nil)
                        let added = video.insertAudioTrack(
                            loadedMedia,
                            at: start,
                            voice: false,
                            loop: shouldLoop,
                            label: "Claude: generate music \(writtenURL.lastPathComponent)",
                            byAssistant: true
                        )
                        out["id"] = .string(added.id.uuidString)
                        out["start"] = .seconds(added.start)
                        out["loop"] = .bool(added.loop)
                        out["revision"] = .int(video.revision)
                        out["duration"] = .seconds(video.project.duration)
                    } else {
                        video.findBeatsIfNeeded(for: writtenURL.path)
                        out["revision"] = .int(video.revision)
                    }
                    jobs.finish(id: jobID, result: .object(out))
                    return .success(.object(out))
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "seconds": .seconds(clampedSeconds),
        ])
    }

    private func alignResponse(
        video: VideoEditorModel,
        song: VideoAudio,
        grid: BeatGrid,
        result: VideoBeatAlign.Result
    ) -> AssistantJSON {
        let stayedRows: [AssistantJSON] = result.stayed.prefix(Self.maxErrorListEntries).map { s in
            .object([
                "cut": .int(s.cutIndex),
                "clip_before": .string(s.clipBefore.uuidString),
                "clip_after": .string(s.clipAfter.uuidString),
                "at": .seconds(s.at),
                "reason": .string(s.reason),
            ])
        }
        var out: [String: AssistantJSON] = [
            "action": .string("align"),
            "song": .string(song.id.uuidString),
            "song_name": .string(song.name),
            "bpm": .seconds(grid.bpm),
            "moved": .int(result.moved),
            "already_aligned": .int(result.alreadyAligned),
            "left": .int(result.left),
            "largest_move": .seconds(result.largestMove),
            "stayed": .array(stayedRows),
            "revision": .int(video.revision),
            "duration": .seconds(video.project.duration),
        ]
        if result.stayed.count > Self.maxErrorListEntries {
            out["stayed_truncated"] = .int(result.stayed.count - Self.maxErrorListEntries)
        }
        return .object(out)
    }

    private nonisolated static func computeVerifiedBeatAlign(
        in base: VideoProject,
        song: VideoAudio,
        grid: BeatGrid,
        fileDuration: Double
    ) throws -> (project: VideoProject, result: VideoBeatAlign.Result) {
        guard let (aligned, result) = VideoEditorModel.computeBeatAlign(
            in: base, song: song, grid: grid, fileDuration: fileDuration
        ) else {
            throw AssistantError(code: .failed, message: "No beats were found in \(song.name).")
        }
        var lineage: [UUID: VideoClip] = [:]
        for c in base.clips { lineage[c.id] = c }
        for o in base.overlays where o.light == nil { lineage[o.clip.id] = o.clip }
        try AssistantEdits.verifyCovers(before: base, after: aligned, lineage: lineage, opIndex: nil)
        return (aligned, result)
    }

    private func handleMusicAlign(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        let host = try requireHost()
        let video = host.videoModel
        let expectedRevision = try requiredInt(args, "expected_revision")
        let songArg = try optionalString(args, "song")

        try await waitForDragToEnd(host: host)
        try mayChange(host, expectedRevision)

        guard video.hasCutsToAlign else {
            throw AssistantError(code: .invalid, message: "Needs at least two visible clips on the main timeline to align cuts.")
        }

        let chosenSong: VideoAudio
        if let songArg {
            let uuid = try parseUUID(songArg, field: "song")
            guard let found = video.project.audio.first(where: { $0.id == uuid }) else {
                let musicIDs = video.project.audio.filter { !$0.isVoice }.prefix(Self.maxErrorListEntries).map { $0.id.uuidString }
                throw AssistantError(
                    code: .not_found,
                    message: "No audio track with id '\(songArg)'.",
                    allowed: musicIDs.isEmpty ? nil : musicIDs
                )
            }
            guard !found.isVoice else {
                throw AssistantError(code: .invalid, message: "Audio track '\(found.name)' is a voice-over, not a music track.")
            }
            chosenSong = found
        } else {
            guard let autoSong = VideoBeatAlign.chooseSong(
                in: video.project,
                selected: nil,
                fileDuration: { video.material.media[$0.path]?.duration ?? 0 }
            ) else {
                throw AssistantError(code: .invalid, message: "Add a music track first to align cuts to the beat.")
            }
            chosenSong = autoSong
        }

        // Fast path: beats are already known -> align synchronously in one undo step.
        if let grid = video.beatGrids[chosenSong.path] {
            let callToken = host.beginCall(label: "Claude: aligning cuts to the beat")
            defer { host.endCall(callToken) }

            var fileDuration = video.material.media[chosenSong.path]?.duration ?? 0
            if fileDuration <= 0 {
                let url = URL(fileURLWithPath: chosenSong.path)
                if let loaded = try? await VideoEditorModel.loadAudioTrack(url) {
                    if video.material.media[chosenSong.path] == nil {
                        video.material.media[chosenSong.path] = loaded
                    }
                    fileDuration = loaded.duration
                }
            }

            try await waitForDragToEnd(host: host)
            try mayChange(host, expectedRevision)
            guard let liveSong = video.project.audio.first(where: { $0.id == chosenSong.id && !$0.isVoice }) else {
                throw AssistantError(code: .stale, message: "Music track '\(chosenSong.name)' is no longer in the project.")
            }
            let base = video.project
            let dur = fileDuration
            let (aligned, result) = try await Task.detached(priority: .userInitiated) {
                try Self.computeVerifiedBeatAlign(in: base, song: liveSong, grid: grid, fileDuration: dur)
            }.value

            try await waitForDragToEnd(host: host)
            try mayChange(host, expectedRevision)
            guard video.project == base else {
                throw AssistantError(code: .app_busy, message: "RawBoy Desktop updated clips in the background; try aligning again.")
            }
            if result.moved > 0 {
                video.edit(nil, carry: false, label: "Claude: align cuts to the beat", byAssistant: true) { $0 = aligned }
            }
            return alignResponse(video: video, song: liveSong, grid: grid, result: result)
        }

        if video.beats[chosenSong.path]?.isEmpty == true {
            throw AssistantError(code: .failed, message: "No beats were found in \(chosenSong.name).")
        }

        // Slow path: beats are not known yet -> background job.
        let jobs = host.jobs
        try checkRoom(jobs)

        let startToken = video.projectToken
        let songID = chosenSong.id
        let songPath = chosenSong.path
        let songName = chosenSong.name
        let existingMedia = video.material.media

        let snap = jobs.start(kind: "align_beats", label: "aligning cuts to the beat") { [weak self] jobID, work in
            try await video.inQueue("Claude: Finding the beats", work: work) { [weak self] () async throws -> AssistantJSON in
                try work.check()
                let url = URL(fileURLWithPath: songPath)
                let loadedMedia: VideoMedia?
                if let existing = existingMedia[songPath] {
                    loadedMedia = existing
                } else {
                    do {
                        loadedMedia = try await VideoEditorModel.loadAudioTrack(url)
                    } catch {
                        throw AssistantError(code: .failed, message: "Cannot read \(songName): \(error.localizedDescription)")
                    }
                }
                try work.check()

                let detected: BeatGrid?
                do {
                    detected = try await VideoEditorModel.detectBeatGrid(at: url)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw AssistantError(code: .failed, message: "Cannot find beats in \(songName): \(error.localizedDescription)")
                }
                try work.check()

                guard let grid = detected else {
                    await MainActor.run { [weak self] in
                        guard let v = self?.host?.videoModel, v.projectToken == startToken else { return }
                        v.beats[songPath] = []
                    }
                    throw AssistantError(code: .failed, message: "No beats were found in \(songName).")
                }

                let attempt: @MainActor @Sendable () -> Result<AssistantJSON, AssistantError>? = { [weak self] in
                    guard jobs.snapshot(id: jobID)?.state == .running else {
                        return .failure(AssistantError(code: .failed, message: "Job was cancelled."))
                    }
                    guard let self, let host = self.host else {
                        return .failure(AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down."))
                    }
                    guard host.isAssistantEnabled else {
                        return .failure(AssistantError(code: .off, message: AssistantPreferences.offMessage))
                    }
                    guard !host.isStopped else {
                        return .failure(AssistantError(code: .not_allowed, message: Self.stoppedMessage))
                    }
                    let video = host.videoModel
                    if video.isDragging { return nil }
                    guard video.projectToken == startToken else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "A different project was opened while finding beats; nothing changed."
                        ))
                    }
                    if let loadedMedia, video.material.media[songPath] == nil {
                        video.material.media[songPath] = loadedMedia
                    }
                    video.beatGrids[songPath] = grid
                    video.beats[songPath] = grid.beats

                    guard video.revision == expectedRevision else {
                        return .failure(AssistantError(
                            code: .stale,
                            message: "Project changed since revision \(expectedRevision); current revision is \(video.revision). Read the timeline again before retrying."
                        ))
                    }
                    guard video.hasCutsToAlign else {
                        return .failure(AssistantError(code: .invalid, message: "Needs at least two visible clips on the main timeline to align cuts."))
                    }
                    guard let liveSong = video.project.audio.first(where: { $0.id == songID && !$0.isVoice }) else {
                        return .failure(AssistantError(code: .stale, message: "Music track '\(songName)' is no longer in the project."))
                    }

                    let fileDuration = video.material.media[songPath]?.duration ?? loadedMedia?.duration ?? 0
                    let aligned: VideoProject
                    let result: VideoBeatAlign.Result
                    do {
                        (aligned, result) = try Self.computeVerifiedBeatAlign(
                            in: video.project,
                            song: liveSong,
                            grid: grid,
                            fileDuration: fileDuration
                        )
                    } catch let err as AssistantError {
                        return .failure(err)
                    } catch {
                        return .failure(AssistantError(code: .failed, message: error.localizedDescription))
                    }

                    if result.moved > 0 {
                        video.edit(nil, carry: false, label: "Claude: align cuts to the beat", byAssistant: true) { $0 = aligned }
                    }
                    let out = self.alignResponse(video: video, song: liveSong, grid: grid, result: result)
                    jobs.finish(id: jobID, result: out)
                    return .success(out)
                }

                var commit = await attempt()
                while commit == nil {
                    try work.check()
                    try await Task.sleep(nanoseconds: 100_000_000)
                    commit = await attempt()
                }
                switch commit! {
                case .success(let json): return json
                case .failure(let err): throw err
                }
            }
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "song": .string(songID.uuidString),
        ])
    }

    /** Thread-safe one-shot flag for `video_look` timeout detection. */
    private final class CancelFlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isSet: Bool { lock.withLock { flag } }
        func set() { lock.withLock { flag = true } }
    }
}
