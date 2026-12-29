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

    /** Tool names implemented by this handler; must stay identical to `AssistantCatalog.tools`. */
    nonisolated static let supportedTools: Set<String> = [
        "rawboy_status",
        "video_timeline",
        "video_catalog",
        "video_transcript",
        "video_moments",
    ]

    private weak var host: AssistantHost?

    init(host: AssistantHost) {
        self.host = host
    }

    private func requireHost() throws -> AssistantHost {
        guard let host else {
            throw AssistantError(code: .unavailable, message: "RawBoy Desktop is shutting down.")
        }
        return host
    }

    func handle(_ request: AssistantRequest) -> AssistantResponse {
        do {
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
            "jobs": .array([]),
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
}
