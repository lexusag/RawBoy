import CoreGraphics
import CryptoKit
import Foundation

/**
 * Local frame description model specification, protocol, prompt, strict JSON parser,
 * privacy filter and in-memory cache.
 *
 * Compiled into both `RawBoyDesktop` and `RawBoyEngineTestsMac` (no MLX imports here).
 * The real MLX implementation lives in `ios/Desktop/Describe/` (app only).
 */

/** Pinned specification for the local frame description VLM (`mlx-community/Qwen3.5-4B-MLX-4bit`). */
enum DescribeModelSpec {
    static let displayName = "Qwen3.5 4B (4-bit)"
    static let repo = "mlx-community/Qwen3.5-4B-MLX-4bit"
    static let revision = "32f3e8ecf65426fc3306969496342d504bfa13f3"
    static let licenceURL = URL(string: "https://huggingface.co/mlx-community/Qwen3.5-4B-MLX-4bit")!

    /** Macs with less than 16 GB RAM are refused before loading the 4-bit 4B VLM. */
    static let minimumMemoryBytes: UInt64 = 16 * 1024 * 1024 * 1024
    static let maxLongSide = 768
    static let maxTokens = 200
    static let maxFramesPerCall = 40
    static let defaultEverySeconds = 4.0
    static let idleUnloadSeconds: TimeInterval = 60

    static let standard: DownloadableModel = {
        func file(_ name: String, _ size: Int64, _ sha: String) -> DownloadableModel.File {
            DownloadableModel.File(
                name: name,
                size: size,
                sha256: sha,
                url: URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(name)")!
            )
        }
        return DownloadableModel(label: "the description model", files: [
            file("config.json", 3_366, "f3efc81b2ea8d96a45301037d3ccccbcccdef44a961845c87f286aaddbc6eaaa"),
            file("preprocessor_config.json", 390, "27225450ac9c6529872ee1924fcb0962ff5634834f817040f444118116f4e516"),
            file("tokenizer_config.json", 1_139, "e98f1901ac6f0adff67b1d540bfa0c36ac1a0cf59eb72ed78146ef89aafa1182"),
            file("chat_template.jinja", 7_756, "a4aee8afcf2e0711942cf848899be66016f8d14a889ff9ede07bca099c28f715"),
            file("tokenizer.json", 19_989_343, "87a7830d63fcf43bf241c3c5242e96e62dd3fdc29224ca26fed8ea333db72de4"),
            file("model.safetensors", 3_034_300_695, "5fb9acd0246866381cf8c5c354c6db1019f6498eec4ccb4f5edcc71ffeacb2db"),
        ])
    }()

    /** Where the app stores the downloaded VLM files (`~/Library/Application Support/RawBoy Desktop/Describe`). */
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RawBoy Desktop/Describe", isDirectory: true)

    /** Returns a clear reason if this Mac lacks the required memory, or nil if memory suffices. */
    static func memoryUnavailableReason(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String? {
        guard physicalMemory < minimumMemoryBytes else { return nil }
        let gb = Double(physicalMemory) / Double(1 << 30)
        return String(format: "Describing frames requires a Mac with at least 16 GB of memory (this Mac has %.0f GB).", gb)
    }

    static let downloadGuidance = "The local description model is not installed. Download it in RawBoy Desktop › Settings › Claude › Download Model."
}

/**
 * Abstraction over the local VLM so `AssistantHandler` and tests can run without MLX.
 * Implementations must run off `@MainActor`, respect `work.isCancelled`, never write descriptions
 * to disk or logs, and drop GPU weights on `unload()`.
 */
protocol FrameDescribing: AnyObject, Sendable {
    /** Non-nil when this Mac cannot run the model (e.g. < 16 GB RAM or no Apple silicon GPU). */
    var unavailableReason: String? { get }
    /** True when every required model file is present at its expected size. */
    var isModelInstalled: Bool { get }
    /** Generates one raw reply for [image] (long side already <= 768 px) and [prompt], in a fresh session. */
    func describeRaw(image: CGImage, prompt: String, work: VideoWork) async throws -> String
    /** Drops any resident model weights from memory. */
    func unload()
}

/** Structured, privacy-filtered description of a single rendered video frame. */
struct FrameDescription: Equatable, Sendable {
    enum Shot: String, CaseIterable, Sendable { case wide, medium, close, detail }
    enum People: String, CaseIterable, Sendable { case none, one, two, more }
    enum Subject: String, CaseIterable, Sendable { case left, centre, right, spread }
    enum Facing: String, CaseIterable, Sendable { case camera, away, side, none }
    enum Light: String, CaseIterable, Sendable { case soft, hard, backlit, dark, mixed }
    enum Tone: String, CaseIterable, Sendable { case warm, neutral, cool }
    enum Sharp: String, CaseIterable, Sendable { case sharp, soft, blurred }
    enum Exposure: String, CaseIterable, Sendable { case dark, balanced, bright }
    enum Setting: String, CaseIterable, Sendable { case indoors, outdoors, studio, unclear }
    enum Activity: String, CaseIterable, Sendable {
        case talking, walking, posing, handling_object, working, still, other
    }

    static let maxNoteLength = 80
    static let maxRawLength = 2_000

    static let allowedKeys: Set<String> = [
        "shot", "people", "subject", "facing", "light",
        "tone", "sharp", "exposure", "setting", "activity", "note",
    ]

    var shot: Shot
    var people: People
    var subject: Subject
    var facing: Facing
    var light: Light
    var tone: Tone
    var sharp: Sharp
    var exposure: Exposure
    var setting: Setting
    var activity: Activity
    var note: String?

    func withoutNote() -> FrameDescription {
        var copy = self
        copy.note = nil
        return copy
    }

    func toJSON(includeNote: Bool) -> AssistantJSON {
        var obj: [String: AssistantJSON] = [
            "shot": .string(shot.rawValue),
            "people": .string(people.rawValue),
            "subject": .string(subject.rawValue),
            "facing": .string(facing.rawValue),
            "light": .string(light.rawValue),
            "tone": .string(tone.rawValue),
            "sharp": .string(sharp.rawValue),
            "exposure": .string(exposure.rawValue),
            "setting": .string(setting.rawValue),
            "activity": .string(activity.rawValue),
        ]
        if includeNote, let note, !note.isEmpty {
            obj["note"] = .string(note)
        }
        return .object(obj)
    }

    /**
     * Strictly parses a raw model reply into a `FrameDescription`.
     * Rejects non-JSON text, refusals, unknown keys, missing fixed fields, invalid enum values,
     * wrong JSON types, and notes longer than 80 characters. Never passes raw model text through.
     */
    static func parse(_ raw: String, allowNote: Bool = true) -> FrameDescription? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxRawLength else { return nil }
        guard trimmed.first == "{", trimmed.last == "}" else { return nil }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONDecoder().decode(AssistantJSON.self, from: data),
              case .object(let dict) = json
        else { return nil }

        // Reject any extra/unknown keys so unexpected model output never slips through.
        guard Set(dict.keys).isSubset(of: allowedKeys) else { return nil }

        func pick<E: RawRepresentable>(_ key: String) -> E? where E.RawValue == String {
            guard let s = dict[key]?.stringValue else { return nil }
            return E(rawValue: s)
        }

        guard let shot: Shot = pick("shot"),
              let people: People = pick("people"),
              let subject: Subject = pick("subject"),
              let facing: Facing = pick("facing"),
              let light: Light = pick("light"),
              let tone: Tone = pick("tone"),
              let sharp: Sharp = pick("sharp"),
              let exposure: Exposure = pick("exposure"),
              let setting: Setting = pick("setting"),
              let activity: Activity = pick("activity")
        else { return nil }

        var parsedNote: String?
        if let rawNote = dict["note"], rawNote != .null {
            guard let noteStr = rawNote.stringValue else { return nil }
            let clean = noteStr
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.count > maxNoteLength { return nil }
            if looksLikeRefusal(clean) { return nil }
            if allowNote && !clean.isEmpty {
                parsedNote = clean
            }
        }

        return FrameDescription(
            shot: shot,
            people: people,
            subject: subject,
            facing: facing,
            light: light,
            tone: tone,
            sharp: sharp,
            exposure: exposure,
            setting: setting,
            activity: activity,
            note: allowNote ? parsedNote : nil
        )
    }

    private static let refusalMarkers = [
        "i cannot", "i can't", "i am unable", "i'm unable", "i'm sorry", "i am sorry",
        "cannot describe", "can't describe", "cannot assist", "can't assist",
        "cannot fulfill", "against my", "not appropriate", "unable to comply",
        "as an ai", "inappropriate content", "explicit content",
    ]

    static func looksLikeRefusal(_ text: String) -> Bool {
        let lower = text.lowercased()
        return refusalMarkers.contains { lower.contains($0) }
    }
}

/** Prompt builder and one-retry runner for `FrameDescribing`. */
enum FrameDescriptionPrompt {
    static let version = 1

    static let systemPrompt = """
    You classify a single video frame for a video editor. Reply with one valid JSON object only — no markdown, no code fences, no explanation, no extra keys. Do not comment on clothing, undress or covers.
    """

    static func userPrompt(includeNote: Bool, retry: Bool) -> String {
        let noteRule = includeNote
            ? "note: short neutral factual summary of the visible scene in at most 80 characters (no clothing/undress or cover commentary)."
            : "note: always set to \"\"."
        let retryLine = retry
            ? "Your previous answer was not valid JSON matching the schema. Return ONLY the single JSON object with exact enum spellings (including \"centre\").\n"
            : ""
        return """
        \(retryLine)Describe this video frame using ONLY this exact JSON object and exact allowed values:
        {"shot":"wide|medium|close|detail","people":"none|one|two|more","subject":"left|centre|right|spread","facing":"camera|away|side|none","light":"soft|hard|backlit|dark|mixed","tone":"warm|neutral|cool","sharp":"sharp|soft|blurred","exposure":"dark|balanced|bright","setting":"indoors|outdoors|studio|unclear","activity":"talking|walking|posing|handling_object|working|still|other","note":"..."}
        \(noteRule)
        """
    }
}

enum FrameDescriberRunner {
    /**
     * Runs one frame through [describer] with at most one retry on invalid/refused output.
     * Returns `nil` when unreadable; raw model text is never returned.
     */
    static func describe(
        image: CGImage,
        using describer: any FrameDescribing,
        allowNote: Bool,
        work: VideoWork
    ) async throws -> FrameDescription? {
        for attempt in 0..<2 {
            try work.check()
            let prompt = FrameDescriptionPrompt.userPrompt(includeNote: allowNote, retry: attempt > 0)
            let raw = try await describer.describeRaw(image: image, prompt: prompt, work: work)
            if let parsed = FrameDescription.parse(raw, allowNote: allowNote) {
                return parsed
            }
        }
        return nil
    }
}

/**
 * Bounded, in-memory-only LRU cache for frame descriptions.
 * Never persists to disk or logs. All state is guarded by `lock`.
 */
final class FrameDescriptionCache: @unchecked Sendable {
    static let defaultLimit = 500

    private let lock = NSLock()
    private let limit: Int
    private var values: [String: FrameDescription] = [:]
    private var lruOrder: [String] = []

    init(limit: Int = defaultLimit) {
        self.limit = max(1, limit)
    }

    func get(_ key: String) -> FrameDescription? {
        lock.withLock {
            guard let found = values[key] else { return nil }
            if let idx = lruOrder.firstIndex(of: key) {
                lruOrder.remove(at: idx)
                lruOrder.append(key)
            }
            return found
        }
    }

    func set(_ key: String, value: FrameDescription) {
        lock.withLock {
            values[key] = value
            if let idx = lruOrder.firstIndex(of: key) {
                lruOrder.remove(at: idx)
            }
            lruOrder.append(key)
            while lruOrder.count > limit {
                let oldest = lruOrder.removeFirst()
                values.removeValue(forKey: oldest)
            }
        }
    }

    func clear() {
        lock.withLock {
            values.removeAll()
            lruOrder.removeAll()
        }
    }

    /** The clips in the picture at [t]: two during a transition. */
    static func clipsShown(_ project: VideoProject, at t: Double) -> [VideoClip] {
        zip(project.clips, project.starts).filter { c, start in !c.hidden && t >= start - 1e-4 && t <= start + c.duration + 1e-4 }.map(\.0)
    }

    /** The pictures laid over the video at [t]. */
    static func overlaysShown(_ project: VideoProject, at t: Double) -> [VideoOverlay] {
        project.overlays.filter { !$0.hidden && t >= $0.start - 1e-4 && t <= $0.start + $0.duration + 1e-4 }
    }

    /**
     * A key of everything that changes the picture at [timelineTime]: the clips in it with their files' size and date,
     * the project's size, fades and covers, and the titles, overlays and captions of that moment. Nil if there is
     * none: then the frame isn't cached. Reads the files' dates, so not for the main actor.
     */
    static func pictureKey(
        project: VideoProject,
        clip: VideoClip,
        resolvedSource: VideoSourceFormat,
        sourceTime: Double,
        timelineTime: Double,
        allowNote: Bool
    ) -> String? {
        struct FileStamp: Encodable {
            let path: String
            let size: Int64
            let mtime: Double
        }
        func stamp(_ path: String) -> FileStamp {
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let size = (attrs?[.size] as? Int64) ?? -1
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? -1
            return FileStamp(path: path, size: size, mtime: mtime)
        }
        struct KeyPayload: Encodable {
            let promptVersion: Int
            let modelRevision: String
            let allowNote: Bool
            let width: Int
            let height: Int
            let fps: Double
            let background: String
            let fadeIn: Double
            let fadeOut: Double
            let coversShown: Bool
            let clipFile: FileStamp
            let sourceMs: Int
            let timelineMs: Int
            let clip: VideoClip
            let shown: [VideoClip]
            let shownFiles: [FileStamp]
            let shownStarts: [Double]
            let resolvedSource: String
            let titles: [VideoTitle]
            let overlays: [VideoOverlay]
            let overlayFiles: [FileStamp]
            let burnInCaptions: Bool
            let captionSettings: VideoCaptionSettings?
            let captionText: String?
        }

        let overlappingTitles = project.titles.filter { !$0.hidden && timelineTime >= $0.start - 1e-4 && timelineTime <= $0.start + $0.duration + 1e-4 }
        let overlappingOverlays = overlaysShown(project, at: timelineTime)
        let shown = clipsShown(project, at: timelineTime), ids = Set(shown.map(\.id))
        let overlayFiles = overlappingOverlays.filter { $0.light == nil }.map { stamp($0.clip.path) }
        var captionText: String?
        if project.captions.burnIn {
            let active = VideoCaptions.of(project).filter { timelineTime >= $0.from - 1e-4 && timelineTime <= $0.to + 1e-4 }
            if !active.isEmpty {
                captionText = active.map(\.text).joined(separator: "|")
            }
        }

        let payload = KeyPayload(
            promptVersion: FrameDescriptionPrompt.version,
            modelRevision: DescribeModelSpec.revision,
            allowNote: allowNote,
            width: project.width,
            height: project.height,
            fps: project.fps,
            background: project.background,
            fadeIn: project.fadeIn,
            fadeOut: project.fadeOut,
            coversShown: project.coversShown,
            clipFile: stamp(clip.path),
            sourceMs: Int((sourceTime * 1000).rounded()),
            timelineMs: Int((timelineTime * 1000).rounded()),
            clip: clip,
            shown: shown,
            shownFiles: shown.map { stamp($0.path) },
            shownStarts: zip(project.clips, project.starts).filter { ids.contains($0.0.id) }.map(\.1),
            resolvedSource: resolvedSource.rawValue,
            titles: overlappingTitles,
            overlays: overlappingOverlays,
            overlayFiles: overlayFiles,
            burnInCaptions: project.captions.burnIn,
            captionSettings: project.captions.burnIn ? project.captions : nil,
            captionText: captionText
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
