#if canImport(Darwin)
import Darwin
#endif
import Foundation

// "OK for Claude" checks: pure, Foundation-only model of what the owner inspected for one clip in one version.
// Stored beside the clips on `VideoProject.checked` (never inside clips, never an undo step, never reachable by tools).

/** File size and exact modification time (nanoseconds since 1970). Never read on the main actor. */
struct VideoFileStamp: Codable, Equatable, Hashable, Sendable {
    var size: Int64
    var modNanos: Int64

    /** True when [path] is an offline / dataless cloud placeholder not downloaded locally. Must be called off `@MainActor`. */
    static func isOffline(atPath path: String) -> Bool {
        guard !path.isEmpty else { return false }
        #if canImport(Darwin)
        var st = stat()
        guard stat(path, &st) == 0 else { return false }
        if (st.st_flags & UInt32(SF_DATALESS)) != 0 { return true }
        let url = URL(fileURLWithPath: path)
        if let vals = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           vals.ubiquitousItemDownloadingStatus == .notDownloaded {
            return true
        }
        #endif
        return false
    }

    /**
     * Reads [path]'s size and exact nanosecond modification timestamp. Returns nil if the file is missing,
     * not a regular file, unreadable, or an offline/dataless cloud placeholder. Must be called off `@MainActor`.
     */
    static func read(atPath path: String) -> VideoFileStamp? {
        guard !path.isEmpty else { return nil }
        #if canImport(Darwin)
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        if isOffline(atPath: path) { return nil }
        let sec = Int64(st.st_mtimespec.tv_sec)
        let nsec = Int64(st.st_mtimespec.tv_nsec)
        let modNanos = sec &* 1_000_000_000 &+ nsec
        return VideoFileStamp(size: Int64(st.st_size), modNanos: modNanos)
        #else
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType, type == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let mod = attrs[.modificationDate] as? Date
        else { return nil }
        let nanos = Int64((mod.timeIntervalSince1970 * 1_000_000_000).rounded())
        return VideoFileStamp(size: size, modNanos: nanos)
        #endif
    }
}

/** Per-Mac random identifier persisted in preferences so a check saved on another Mac never counts here. */
enum VideoClaudeMacID {
    static let preferenceKey = AssistantPreferences.macIDKey
    private static let lock = NSLock()

    static func current(in store: UserDefaults = .standard) -> String {
        lock.withLock {
            if let existing = store.string(forKey: preferenceKey), !existing.isEmpty {
                return existing
            }
            let fresh = UUID().uuidString
            store.set(fresh, forKey: preferenceKey)
            return fresh
        }
    }
}

/**
 * Snapshot of everything that decides what a clip shows in one version when the owner marked it "OK for Claude".
 * A clip is OK in that version only when a check matches all of these fields (for this Mac, with matching file
 * size & nanosecond modification time) and the clip's source range lies inside the check's checked range.
 */
struct VideoClaudeCheck: Codable, Equatable, Sendable {
    /** Everything on a `VideoCover` that decides where and how it is drawn, without ids. */
    struct CoverSignature: Codable, Equatable, Sendable {
        var kind: VideoCoverKind
        var track: VideoTrack
        var size: Double
        var changes: [VideoCoverChange]
        var softness: Double
        var blur: Double
        var blades: Int
        var leak: VideoCoverLeak
        var flare: VideoCoverFlare

        init(_ cover: VideoCover) {
            kind = cover.kind
            track = cover.track
            size = cover.size
            changes = cover.changes
            softness = cover.softness
            blur = cover.blur
            blades = cover.blades
            leak = cover.leak
            flare = cover.flare
        }
    }

    /** Auto Cover's settings that affect what is searched and covered. */
    struct AutoCoverSignature: Codable, Equatable, Sendable {
        var parts: [VideoBodyPart]
        var bareOnly: Bool
        var detection: Int

        init?(_ autoCover: VideoAutoCover?) {
            guard let autoCover else { return nil }
            parts = VideoBodyPart.allCases.filter(autoCover.search.parts.contains)
            bareOnly = autoCover.bareOnly
            detection = VideoCoverDetection(autoCover.detection).level
        }
    }

    /** Tolerance for source range / held frame comparison (0.1 ms, well under 1 frame, absorbs JSON/split rounding). */
    static let timeTolerance = 1e-4

    var macID: String
    /** The version checked (`nil` = Main version, UUID = one of `project.versions`). */
    var versionID: UUID?
    /** Main-row clips are cropped to the version frame; overlays draw at their own aspect ratio. */
    var isOverlay: Bool
    var path: String
    var fileSize: Int64
    var fileModNanos: Int64
    var kind: VideoClipKind
    var sourceIn: Double
    var sourceOut: Double
    /** Non-nil (`clip.sourceIn`) when a freeze frame (`clip.hold != nil`) was checked. */
    var heldFrame: Double?
    var turns: Int
    var flip: Bool
    var stabilise: Bool
    var width: Int
    var height: Int
    var crop: VideoCrop
    var fill: VideoFill
    var background: String
    var motion: VideoMotion?
    var follow: VideoTrack?
    var followOn: Bool
    var covers: [CoverSignature]
    var coversShown: Bool
    var autoCover: AutoCoverSignature?
    var searched: VideoCoverSearch?

    static func normalizedTurns(_ turns: Int) -> Int {
        ((turns % 4) + 4) % 4
    }

    /** Creates a check for [clip] (in [project], with [versionID] applied) at [stamp] on [macID]. */
    static func make(
        for clip: VideoClip,
        in project: VideoProject,
        versionID: UUID?,
        isOverlay: Bool = false,
        stamp: VideoFileStamp,
        macID: String
    ) -> VideoClaudeCheck {
        let applied = project.applied(versionID)
        let effective = (!isOverlay ? applied.clips.first(where: { $0.id == clip.id }) : nil) ?? clip
        return VideoClaudeCheck(
            macID: macID,
            versionID: versionID,
            isOverlay: isOverlay,
            path: clip.path,
            fileSize: stamp.size,
            fileModNanos: stamp.modNanos,
            kind: clip.kind,
            sourceIn: clip.isPhoto ? 0 : clip.sourceIn,
            sourceOut: clip.isPhoto ? 0 : clip.sourceOut,
            heldFrame: clip.hold != nil ? clip.sourceIn : nil,
            turns: normalizedTurns(clip.turns),
            flip: clip.flip,
            stabilise: clip.stabilise,
            width: applied.width,
            height: applied.height,
            crop: effective.crop,
            fill: effective.fill,
            background: applied.background,
            motion: effective.motion,
            follow: effective.follow,
            followOn: effective.followOn,
            covers: clip.covers.map(CoverSignature.init),
            coversShown: applied.coversShown,
            autoCover: AutoCoverSignature(applied.autoCover),
            searched: clip.searched
        )
    }

    /** Returns true iff this check validates [clip] in [project] for [versionID] on [macID] with current [stamp]. */
    func matches(
        clip: VideoClip,
        in project: VideoProject,
        versionID: UUID?,
        stamp: VideoFileStamp?,
        macID: String,
        isOverlay: Bool = false
    ) -> Bool {
        guard let stamp else { return false }
        guard stamp.size == fileSize, stamp.modNanos == fileModNanos else { return false }
        return matchesIgnoringStamp(clip: clip, in: project, versionID: versionID, macID: macID, isOverlay: isOverlay)
    }

    /** Same check without comparing the on-disk file stamp (used to tell missing/offline apart from never marked). */
    func matchesIgnoringStamp(
        clip: VideoClip,
        in project: VideoProject,
        versionID: UUID?,
        macID: String,
        isOverlay: Bool = false
    ) -> Bool {
        guard !macID.isEmpty, self.macID == macID else { return false }
        guard self.versionID == versionID else { return false }
        guard self.isOverlay == isOverlay else { return false }
        guard self.path == clip.path else { return false }
        guard self.kind == clip.kind else { return false }
        guard self.turns == Self.normalizedTurns(clip.turns) else { return false }
        guard self.flip == clip.flip else { return false }
        guard self.stabilise == clip.stabilise else { return false }

        // Source range or held frame. Before the version is worked out: the pieces of one long file are told apart here, cheaply.
        if let held = heldFrame {
            guard clip.hold != nil, abs(clip.sourceIn - held) <= Self.timeTolerance else { return false }
        } else {
            guard clip.hold == nil else { return false }
            guard kind == .photo
                || (clip.sourceIn >= sourceIn - Self.timeTolerance && clip.sourceOut <= sourceOut + Self.timeTolerance)
            else { return false }
        }

        let applied = project.applied(versionID)
        let effective = (!isOverlay ? applied.clips.first(where: { $0.id == clip.id }) : nil) ?? clip
        guard applied.width == width, applied.height == height else { return false }
        guard applied.background == background else { return false }
        guard applied.coversShown == coversShown else { return false }
        guard AutoCoverSignature(applied.autoCover) == autoCover else { return false }
        guard effective.crop == crop, effective.fill == fill else { return false }
        guard effective.follow == follow, effective.followOn == followOn else { return false }
        guard Self.motionMatches(checked: motion, current: effective.motion) else { return false }
        guard clip.covers.map(CoverSignature.init) == covers else { return false }
        return clip.searched == searched
    }

    /** Whether this check is about footage that [clip] shows, whatever its covers and framing were then. */
    func sharesFootage(with clip: VideoClip, versionID: UUID?, macID: String, isOverlay: Bool) -> Bool {
        guard self.macID == macID, self.versionID == versionID, self.isOverlay == isOverlay, path == clip.path else { return false }
        if kind == .photo || clip.isPhoto { return true }
        let mine = heldFrame.map { ($0, $0) } ?? (sourceIn, sourceOut)
        let its = clip.hold != nil ? (clip.sourceIn, clip.sourceIn) : (clip.sourceIn, clip.sourceOut)
        let shared = min(mine.1, its.1) - max(mine.0, its.0)
        // The two halves of a split only touch; a held frame has no length at all.
        return mine.0 == mine.1 || its.0 == its.1 ? shared >= -Self.timeTolerance : shared > Self.timeTolerance
    }

    /**
     * A Ken Burns move matches if it is identical, or if [current] is a sub-segment of [checked]
     * (produced when splitting a photo clip). Any other move fails.
     */
    static func motionMatches(checked: VideoMotion?, current: VideoMotion?) -> Bool {
        if checked == current { return true }
        guard let checked, let current else { return false }
        let dx = checked.to.x - checked.from.x
        let dy = checked.to.y - checked.from.y
        let dw = checked.to.w - checked.from.w
        let dh = checked.to.h - checked.from.h
        let deltas: [(d: Double, from: Double, curFrom: Double, curTo: Double)] = [
            (dx, checked.from.x, current.from.x, current.to.x),
            (dy, checked.from.y, current.from.y, current.to.y),
            (dw, checked.from.w, current.from.w, current.to.w),
            (dh, checked.from.h, current.from.h, current.to.h),
        ]
        guard let best = deltas.max(by: { abs($0.d) < abs($1.d) }), abs(best.d) > 1e-9 else {
            // Stationary checked motion: must equal checked.from at both ends.
            return rectsClose(checked.from, current.from) && rectsClose(checked.from, current.to)
        }
        let p1 = (best.curFrom - best.from) / best.d
        let p2 = (best.curTo - best.from) / best.d
        guard p1 >= -1e-5, p2 <= 1 + 1e-5, p1 <= p2 + 1e-5 else { return false }
        let c1 = checked.at(min(1, max(0, p1)))
        let c2 = checked.at(min(1, max(0, p2)))
        return rectsClose(c1, current.from) && rectsClose(c2, current.to)
    }

    private static func rectsClose(_ a: VideoRect, _ b: VideoRect) -> Bool {
        abs(a.x - b.x) <= 1e-5 && abs(a.y - b.y) <= 1e-5 && abs(a.w - b.w) <= 1e-5 && abs(a.h - b.h) <= 1e-5
    }

    // MARK: Eligibility & solo preview

    /**
     * Explains why [clip] cannot be marked OK for Claude in [versionID] right now, or returns nil if it may be marked.
     * Refuses when covers are off in that version, Auto Cover Detection is 0%, Auto Cover still has to look through
     * the clip or failed, more than 16 covers appear at once, or (when [requireStamp]) the file is missing/offline.
     */
    static func ineligibilityReason(
        for clip: VideoClip,
        in project: VideoProject,
        versionID: UUID?,
        coverTrouble: [String: String] = [:],
        stamp: VideoFileStamp?,
        requireStamp: Bool = true
    ) -> String? {
        let applied = project.applied(versionID)
        let vName = versionID.flatMap { id in project.versions.first { $0.id == id }?.name } ?? "Main"
        if !applied.coversShown {
            return "Covers are switched off in \(vName). Switch them on before marking."
        }
        if let auto = applied.autoCover {
            if VideoCoverDetection(auto.detection).isOff {
                return "Auto Cover Detection is at 0%. Raise Detection or switch Auto Cover off before marking."
            }
            if let why = coverTrouble[clip.path] {
                return "Auto Cover couldn't look through this clip: \(why)"
            }
            if !clip.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection).isEmpty {
                return "Auto Cover is still looking through this clip."
            }
        }
        if clip.covers.count > VideoCover.most {
            let end = clip.hold != nil ? clip.sourceIn + 0.001 : clip.sourceOut
            if clip.crowded(from: clip.sourceIn, to: end) != nil {
                return "More than \(VideoCover.most) covers show at once in this clip."
            }
        }
        if requireStamp && stamp == nil {
            return "This clip's file isn't available on this Mac."
        }
        return nil
    }

    /**
     * Builds a standalone 1-clip project for the Check sheet: [clip] by itself in [versionID], with its covers,
     * framing and grade, at the file's own speed (1x, no ramp), with no titles, captions, overlays, lights,
     * transitions, fades or neighbours.
     */
    static func soloProject(
        for clip: VideoClip,
        in project: VideoProject,
        versionID: UUID?,
        isOverlay: Bool,
        mediaSize: (width: Double, height: Double)? = nil
    ) -> VideoProject {
        let applied = project.applied(versionID)
        let effective = (!isOverlay ? applied.clips.first(where: { $0.id == clip.id }) : nil) ?? clip
        var solo = VideoProject()
        solo.fps = applied.fps
        solo.automaticSize = false
        solo.background = applied.background
        solo.coversShown = applied.coversShown
        solo.autoCover = applied.autoCover
        solo.fadeIn = 0
        solo.fadeOut = 0
        solo.titles = []
        solo.overlays = []
        solo.audio = []
        solo.markers = []
        solo.captions.burnIn = false

        var c = effective
        c.hidden = false
        c.transition = nil
        c.fadeIn = 0
        c.fadeOut = 0
        c.speed = 1
        c.ramp = nil
        c.conformed = false
        c.useSourceFrames()

        if isOverlay {
            // Overlays are drawn at their own aspect ratio, uncropped to the sequence frame.
            if let s = mediaSize, s.width > 0, s.height > 0 {
                let maxSide = Double(max(applied.width, applied.height, 640))
                let scale = min(1, maxSide / max(s.width, s.height))
                solo.width = max(64, Int((s.width * scale / 2).rounded()) * 2)
                solo.height = max(64, Int((s.height * scale / 2).rounded()) * 2)
            } else {
                solo.width = applied.width
                solo.height = applied.height
            }
            c.fill = .crop
        } else {
            solo.width = applied.width
            solo.height = applied.height
        }
        solo.clips = [c]
        return solo
    }
}

/** Lossy array decoder: leaves out malformed entries without failing the enclosing `.rbvideo` file. */
struct LossyDecodableArray<Element: Decodable>: Decodable {
    let elements: [Element]

    /** Consumes any JSON value (object, array, primitive or null) so the unkeyed container always advances. */
    private struct AnyJSON: Decodable {
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if c.decodeNil() { return }
            if (try? c.decode(Bool.self)) != nil { return }
            if (try? c.decode(Int64.self)) != nil { return }
            if (try? c.decode(Double.self)) != nil { return }
            if (try? c.decode(String.self)) != nil { return }
            if (try? c.decode([AnyJSON].self)) != nil { return }
            if (try? c.decode([String: AnyJSON].self)) != nil { return }
        }
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var out: [Element] = []
        while !container.isAtEnd {
            let before = container.currentIndex
            if let item = try? container.decode(Element.self) {
                out.append(item)
            } else {
                _ = try? container.decode(AnyJSON.self)
                if container.currentIndex == before { break }
            }
        }
        elements = out
    }
}

extension VideoClip {
    /**
     * Shows the file's own frames instead of the copies made from it (frames in between, repaired drops): a copy may have been
     * made before the file was replaced, and would show what nobody checked.
     */
    mutating func useSourceFrames() {
        between = .recorded
        smooth = nil
        patched = nil
    }
}

extension VideoProject {
    /** True iff [clip] is marked OK for Claude in [versionID] on [macID] with current [stamp]. */
    func isOKForClaude(
        _ clip: VideoClip,
        in versionID: UUID?,
        stamp: VideoFileStamp?,
        macID: String,
        isOverlay: Bool = false
    ) -> Bool {
        checked.contains { $0.matches(clip: clip, in: self, versionID: versionID, stamp: stamp, macID: macID, isOverlay: isOverlay) }
    }

    /** True iff a check matches everything on [clip] in [versionID] except the on-disk file stamp. */
    func hasClaudeCheckIgnoringStamp(
        _ clip: VideoClip,
        in versionID: UUID?,
        macID: String,
        isOverlay: Bool = false
    ) -> Bool {
        checked.contains { $0.matchesIgnoringStamp(clip: clip, in: self, versionID: versionID, macID: macID, isOverlay: isOverlay) }
    }

    /** Records [check], avoiding exact duplicates. */
    mutating func addClaudeCheck(_ check: VideoClaudeCheck) {
        if !checked.contains(check) {
            checked.append(check)
        }
    }

    /**
     * Removes every check of footage [clip] shows in [versionID] on [macID], also those made with other covers or another
     * framing: else Undo could bring back a state with a mark of its own after the owner took it back.
     */
    @discardableResult
    mutating func revokeClaudeChecks(for clip: VideoClip, in versionID: UUID?, macID: String, isOverlay: Bool = false) -> Int {
        let before = checked.count
        checked.removeAll { $0.sharesFootage(with: clip, versionID: versionID, macID: macID, isOverlay: isOverlay) }
        return before - checked.count
    }
}
