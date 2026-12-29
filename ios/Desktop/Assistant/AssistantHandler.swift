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
    var describer: (any FrameDescribing)? { get }
    var describeCache: FrameDescriptionCache { get }
    var describeFreely: Bool { get }
    var isAssistantEnabled: Bool { get }
    var isStopped: Bool { get }
    func beginCall(label: String) -> UUID
    func endCall(_ token: UUID)
}

/**
 * `@MainActor` validator and dispatcher for RawBoy Desktop's MCP tools.
 * Every argument is strictly checked against its schema (unknown fields, wrong types and invalid values
 * return structured errors with `allowed` values rather than being clamped or ignored).
 */
@MainActor
final class AssistantHandler {
    static let timelinePageLimit = 200
    static let transcriptPageLimit = 1500
    static let defaultMinPause = 0.5
    /** The most rows of one kind `video_moments` gives; `truncated` names the kinds that had more. */
    static let momentLimit = 1000

    static let defaultWaitSeconds = 25.0
    static let maxWaitSeconds = 40.0
    nonisolated static let defaultDragWaitSeconds = 5.0

    static let stoppedMessage = "Stopped by the user in RawBoy Desktop. Ask the user to click Allow Again in the Video window or toggle Let Claude edit in Settings."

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
    ]

    private weak var host: AssistantHost?
    private let dragWaitSeconds: TimeInterval

    init(host: AssistantHost, dragWaitSeconds: TimeInterval = defaultDragWaitSeconds) {
        self.host = host
        self.dragWaitSeconds = dragWaitSeconds
    }

    private func requireHost() throws -> AssistantHost {
        guard let host else {
            throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
        }
        return host
    }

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
            switch request.tool {
            case "rawboy_status":
                result = try handleStatus(request.arguments)
            case "video_timeline":
                result = try handleTimeline(request.arguments)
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
            default:
                throw AssistantError(
                    code: .not_found,
                    message: "Unknown tool '\(request.tool)'.",
                    allowed: AssistantCatalog.tools.map(\.name)
                )
            }
            return AssistantResponse(id: request.id, result: result)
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
            .object([
                "name": .string(w.name),
                "progress": .seconds(w.progress),
            ])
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
        ]
        if let v = video.versionID {
            obj["active_version"] = .string(v.uuidString)
        }
        return .object(obj)
    }

    // MARK: - video_timeline

    private func handleTimeline(_ args: [String: AssistantJSON]) throws -> AssistantJSON {
        try validateKeys(args, allowed: ["version", "cursor"])
        let video = try requireHost().videoModel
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

        let p = video.project.applied(versionUUID)
        let starts = p.starts
        let totalClips = p.clips.count
        let sliceEnd = min(totalClips, offset + Self.timelinePageLimit)
        var clipItems: [AssistantJSON] = []
        if offset < sliceEnd {
            clipItems.reserveCapacity(sliceEnd - offset)
            for i in offset..<sliceEnd {
                clipItems.append(encodeClip(p.clips[i], start: starts[i], overlap: p.overlap(i), in: p, model: video))
            }
        }

        var out: [String: AssistantJSON] = [
            "revision": .int(video.revision),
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
    private func encodeClip(_ c: VideoClip, start: Double, overlap: Double, in project: VideoProject, model: VideoEditorModel) -> AssistantJSON {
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
            return snap.toJSON(includeResult: false)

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
        try validateKeys(args, allowed: ["what", "clip", "language"])
        let host = try requireHost()
        let video = host.videoModel

        let what = try requiredString(args, "what", allowed: AssistantCatalog.analyseKinds)
        guard what == "transcribe" else {
            throw AssistantError(code: .invalid, message: "Invalid analysis kind '\(what)'.", allowed: AssistantCatalog.analyseKinds)
        }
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
                guard let host = self?.host else {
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

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
            "targets": .int(targets.count),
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

        let catalog = try await catalogContextIfNeeded(for: ops)
        let video = host.videoModel

        // Worked out on a copy away from the main actor (seconds for hundreds of operations), then put in if nothing has
        // changed meanwhile. The checks and the edit have no `await` between them: Stop comes before the whole edit or after it.
        var done: (outcome: AssistantEdits.Outcome, changed: Bool)?
        for _ in 0..<5 where done == nil {
            try await waitForDragToEnd(host: host)
            try mayChange(host, expectedRevision)
            let base = video.project
            let outcome = try await Task.detached(priority: .userInitiated) {
                try AssistantEdits.apply(ops, to: base, catalog: catalog)
            }.value
            if video.isDragging { continue }
            try mayChange(host, expectedRevision)
            // The same revision, but something was found out about the clips in the background: that must not get lost.
            guard video.project == base else { continue }
            let changed = outcome.project != base
            if changed { video.edit(nil, carry: false, label: menuLabel, byAssistant: true) { $0 = outcome.project } }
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
}
