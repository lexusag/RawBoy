import Foundation

/**
 * Sanitises client-supplied labels and alias names before they are validated, stored or displayed
 * in menus or the Video window.
 */
enum AssistantSanitize {
    static let maxLabelLength = 80
    static let maxAliasLength = 64
    static let maxVersionNameLength = 80
    static let maxMarkerNameLength = 120
    static let maxTitleTextLength = 500

    /** Strips line breaks and control characters and collapses whitespace for single-line UI text. */
    static func cleanSingleLine(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            if scalar == "\r" || scalar == "\n" || scalar == "\t"
                || scalar.value == 0x2028 || scalar.value == 0x2029
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
            {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar)
                || scalar.properties.generalCategory == .format
                || scalar.properties.generalCategory == .control
            {
                continue
            }
            out.unicodeScalars.append(scalar)
            lastWasSpace = false
        }
        if out.last == " " { out.removeLast() }
        return out
    }

    /** Strips non-newline control characters from multi-line title text while preserving line breaks. */
    static func cleanMultiline(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = ""
        out.reserveCapacity(normalized.count)
        for scalar in normalized.unicodeScalars {
            if scalar == "\n" {
                out.unicodeScalars.append(scalar)
                continue
            }
            if CharacterSet.controlCharacters.contains(scalar)
                || scalar.properties.generalCategory == .control
            {
                continue
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /**
     * Validates and cleans a `video_edit` label: strips control characters and line breaks, removes a redundant
     * leading `Claude:` prefix, requires non-empty text and enforces `maxLabelLength`.
     */
    static func sanitizeLabel(_ raw: String) throws -> String {
        var clean = cleanSingleLine(raw)
        if clean.lowercased().hasPrefix("claude:") {
            clean = cleanSingleLine(String(clean.dropFirst("claude:".count)))
        }
        guard !clean.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'label' must be a non-empty description of the edit.")
        }
        guard clean.count <= maxLabelLength else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'label' must be at most \(maxLabelLength) characters after removing line breaks and control characters (got \(clean.count))."
            )
        }
        return clean
    }

    /** Formats a clean label for menus ("Undo Claude: ...") and the Video window ("Claude: ..."). */
    static func claudeLabel(_ clean: String) -> String {
        "Claude: \(clean)"
    }

    /** Validates an `"as"` alias name (no `$` prefix, 1...64 ASCII letters/digits/`_`/`-`, starting with letter or `_`). */
    static func validateAlias(_ raw: String, opIndex: Int) throws -> String {
        guard !raw.isEmpty, raw.count <= maxAliasLength else {
            throw AssistantError(
                code: .invalid,
                message: "Operation \(opIndex): 'as' must be 1 to \(maxAliasLength) characters (letters, digits, '_' or '-', starting with a letter or '_')."
            )
        }
        let scalars = Array(raw.unicodeScalars)
        func isStart(_ s: UnicodeScalar) -> Bool {
            (s >= "a" && s <= "z") || (s >= "A" && s <= "Z") || s == "_"
        }
        func isBody(_ s: UnicodeScalar) -> Bool {
            isStart(s) || (s >= "0" && s <= "9") || s == "-"
        }
        guard isStart(scalars[0]), scalars.dropFirst().allSatisfy(isBody) else {
            throw AssistantError(
                code: .invalid,
                message: "Operation \(opIndex): invalid 'as' name '\(cleanSingleLine(raw))'. Use 1 to \(maxAliasLength) ASCII letters, digits, '_' or '-', starting with a letter or '_' (without '$')."
            )
        }
        return raw
    }
}

/**
 * Pure, Foundation-only execution engine for `video_edit`.
 *
 * Applies an ordered list of operations to a copy of `VideoProject`, resolves `"as"` / `"$name"` bindings,
 * validates every range against the editor's own limits without silent clamping, and verifies cover preservation
 * before and after every operation across every version. Never touches UI state (`selected`, `also`, playhead, `versionID`).
 */
enum AssistantEdits {
    static let maxOperations = 500
    static let maxAllowedListed = 40

    static let allowedOps: [String] = [
        "keep_ranges",
        "split",
        "trim",
        "move",
        "remove",
        "hide",
        "speed",
        "transition",
        "grade",
        "title",
        "sound",
        "framing",
        "version",
        "captions",
        "marker",
        "auto_cover",
    ]

    // Ranges taken directly from VideoInspector.swift / VideoInspectorParts.swift / VideoPreview.swift / VideoTime.swift.
    static let photoLengthRange = 0.5...15.0
    static let holdLengthRange = 0.2...15.0
    static let speedRange = VideoClip.speeds // 0.1...20.0
    static let rampFactorRange = 0.1...5.0
    static let transitionRange = 0.1...3.0
    static let clipVolumeRange = 0.0...1.5
    static let clipFadeRange = 0.0...5.0
    static let audioFadeRange = 0.0...10.0
    static let cropZoomRange = 1.0...4.0
    static let unitRange = 0.0...1.0
    static let titleSecondsRange = 0.5...20.0
    static let titleScaleRange = 0.3...4.0
    static let titleWidthRange = 0.05...1.0
    static let captionYRange = 0.03...0.97
    static let captionScaleRange = 0.5...2.0
    static let versionDimensionRange = 16...7680
    static let maxTimelineTime = 86_400.0

    struct CatalogContext: Sendable {
        var lookIDs: [String]
        var filmStockIDs: [String]
        /** Remembered Auto Cover look kind (read-only; used when `auto_cover` turns Auto Cover on without `look`). */
        var defaultAutoCoverKind: VideoCoverKind
        /** Remembered Auto Cover detection level (read-only; `auto_cover` uses at least `VideoCoverDetection.standard`). */
        var defaultAutoCoverDetection: Int

        init(
            lookIDs: [String] = [],
            filmStockIDs: [String] = [],
            defaultAutoCoverKind: VideoCoverKind = .leak,
            defaultAutoCoverDetection: Int = VideoCoverDetection.standard
        ) {
            self.lookIDs = lookIDs
            self.filmStockIDs = filmStockIDs
            self.defaultAutoCoverKind = defaultAutoCoverKind
            self.defaultAutoCoverDetection = defaultAutoCoverDetection
        }
    }

    struct Outcome: Equatable, Sendable {
        var project: VideoProject
        var results: [AssistantJSON]
        var named: [String: UUID]
        var warnings: [String]
    }

    /**
     * Applies [operations] in order to a copy of [initialProject].
     * Throws an `AssistantError` naming the failing operation index if any operation is invalid or weakens any cover.
     */
    static func apply(
        _ operations: [AssistantJSON],
        to initialProject: VideoProject,
        catalog: CatalogContext = CatalogContext()
    ) throws -> Outcome {
        guard !operations.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'operations' must be a non-empty array of operations.")
        }
        guard operations.count <= maxOperations else {
            throw AssistantError(code: .invalid, message: "At most \(maxOperations) operations are allowed per video_edit call (got \(operations.count)).")
        }

        var project = initialProject
        var lineage: [UUID: VideoClip] = [:]
        for c in initialProject.clips { lineage[c.id] = c }
        for o in initialProject.overlays where o.light == nil { lineage[o.clip.id] = o.clip }

        var named: [String: UUID] = [:]
        var results: [AssistantJSON] = []
        results.reserveCapacity(operations.count)
        var warnings: [String] = []
        var hadAutoCover = false

        for (index, rawOp) in operations.enumerated() {
            guard let obj = rawOp.objectValue else {
                throw opError(index, .invalid, "Operation must be a JSON object.")
            }
            guard let rawOpName = obj["op"], rawOpName != .null, let opName = rawOpName.stringValue else {
                throw opError(index, .invalid, "Missing or invalid string field 'op'.", allowed: allowedOps)
            }
            guard allowedOps.contains(opName) else {
                throw opError(index, .invalid, "Unknown operation '\(opName)'.", allowed: allowedOps)
            }

            let stepBefore = project
            let stepResult: AssistantJSON
            switch opName {
            case "keep_ranges":
                stepResult = try applyKeepRanges(obj, index: index, project: &project, lineage: &lineage, named: &named)
            case "split":
                stepResult = try applySplit(obj, index: index, project: &project, lineage: &lineage, named: &named)
            case "trim":
                stepResult = try applyTrim(obj, index: index, project: &project, named: named)
            case "move":
                stepResult = try applyMove(obj, index: index, project: &project, named: named)
            case "remove":
                stepResult = try applyRemove(obj, index: index, project: &project, named: named)
            case "hide":
                stepResult = try applyHide(obj, index: index, project: &project, named: named)
            case "speed":
                stepResult = try applySpeed(obj, index: index, project: &project, named: named)
            case "transition":
                stepResult = try applyTransition(obj, index: index, project: &project, named: named)
            case "grade":
                stepResult = try applyGrade(obj, index: index, project: &project, named: named, catalog: catalog)
            case "title":
                stepResult = try applyTitle(obj, index: index, project: &project, named: &named)
            case "sound":
                stepResult = try applySound(obj, index: index, project: &project, named: named)
            case "framing":
                stepResult = try applyFraming(obj, index: index, project: &project, named: named)
            case "version":
                stepResult = try applyVersion(obj, index: index, project: &project, named: &named)
            case "captions":
                stepResult = try applyCaptions(obj, index: index, project: &project, named: named)
            case "marker":
                stepResult = try applyMarker(obj, index: index, project: &project)
            case "auto_cover":
                hadAutoCover = true
                stepResult = try applyAutoCover(obj, index: index, project: &project, catalog: catalog, warnings: &warnings)
            default:
                throw opError(index, .invalid, "Unknown operation '\(opName)'.", allowed: allowedOps)
            }

            // What lies over the clips moves with them after each operation, as after an edit by hand: a time in a later operation
            // means the timeline as it is by then.
            project.carry(from: stepBefore)

            // Covers after every operation, so that the one at fault can be named; at the end against the original once more.
            try verifyCovers(
                before: stepBefore,
                after: project,
                lineage: lineage,
                opIndex: index,
                allowAutoCoverAdd: opName == "auto_cover"
            )
            results.append(stepResult)
        }

        try verifyCovers(
            before: initialProject,
            after: project,
            lineage: lineage,
            opIndex: nil,
            allowAutoCoverAdd: hadAutoCover
        )

        if project == initialProject {
            warnings.append("No changes were needed; the project already matched the requested operations.")
        }
        return Outcome(project: project, results: results, named: named, warnings: warnings)
    }

    // MARK: - Validation helpers

    private static func opError(_ index: Int, _ code: AssistantErrorCode, _ message: String, allowed: [String]? = nil) -> AssistantError {
        // A long list helps nobody: the tool that lists them all is named instead.
        guard let allowed, allowed.count > maxAllowedListed else {
            return AssistantError(code: code, message: "Operation \(index): \(message)", allowed: allowed)
        }
        return AssistantError(code: code, message: "Operation \(index): \(message) (\(allowed.count) are possible: see video_timeline or video_catalog.)")
    }

    private static func checkKeys(_ obj: [String: AssistantJSON], allowed: [String], index: Int) throws {
        let allowedSet = Set(allowed)
        for key in obj.keys.sorted() where !allowedSet.contains(key) {
            throw opError(index, .invalid, "Unknown field '\(key)'.", allowed: allowed.sorted())
        }
    }

    private static func optionalAlias(_ obj: [String: AssistantJSON], index: Int, named: [String: UUID]) throws -> String? {
        guard let raw = obj["as"], raw != .null else { return nil }
        guard let s = raw.stringValue else {
            throw opError(index, .invalid, "Field 'as' must be a string.")
        }
        let clean = try AssistantSanitize.validateAlias(s, opIndex: index)
        if named[clean] != nil {
            throw opError(index, .invalid, "Name '\(clean)' was already defined by an earlier operation in this call.")
        }
        return clean
    }

    private static func resolveID(
        _ raw: AssistantJSON?,
        field: String,
        index: Int,
        named: [String: UUID]
    ) throws -> UUID {
        guard let raw, raw != .null else {
            throw opError(index, .invalid, "Missing required field '\(field)'.")
        }
        guard let str = raw.stringValue else {
            throw opError(index, .invalid, "Field '\(field)' must be an id string (UUID or '$name').")
        }
        return try resolveIDString(str, field: field, index: index, named: named)
    }

    private static func resolveOptionalID(
        _ raw: AssistantJSON?,
        field: String,
        index: Int,
        named: [String: UUID]
    ) throws -> UUID? {
        guard let raw, raw != .null else { return nil }
        guard let str = raw.stringValue else {
            throw opError(index, .invalid, "Field '\(field)' must be an id string (UUID or '$name').")
        }
        return try resolveIDString(str, field: field, index: index, named: named)
    }

    private static func resolveIDString(
        _ str: String,
        field: String,
        index: Int,
        named: [String: UUID]
    ) throws -> UUID {
        if str.hasPrefix("$") {
            let key = String(str.dropFirst())
            guard !key.isEmpty, key.count <= AssistantSanitize.maxAliasLength else {
                throw opError(index, .invalid, "Invalid named reference '\(AssistantSanitize.cleanSingleLine(str))' in '\(field)'.")
            }
            guard let resolved = named[key] else {
                let known = named.keys.sorted().map { "$\($0)" }
                throw opError(
                    index,
                    .not_found,
                    "Named reference '$\(key)' in '\(field)' has not been defined by an earlier operation.",
                    allowed: known.isEmpty ? nil : known
                )
            }
            return resolved
        }
        guard let uuid = UUID(uuidString: str) else {
            throw opError(index, .not_found, "No item with id '\(AssistantSanitize.cleanSingleLine(str))' for '\(field)'.")
        }
        return uuid
    }

    private static func requireClipIndex(_ id: UUID, in project: VideoProject, field: String, index: Int) throws -> Int {
        guard let idx = project.clips.firstIndex(where: { $0.id == id }) else {
            throw opError(
                index,
                .not_found,
                "No clip with id '\(id.uuidString)' for '\(field)' (it may have been removed by an earlier operation).",
                allowed: project.clips.map { $0.id.uuidString }
            )
        }
        return idx
    }

    private static func requireVersionID(_ raw: AssistantJSON?, in project: VideoProject, index: Int, named: [String: UUID]) throws -> UUID? {
        guard let uuid = try resolveOptionalID(raw, field: "version", index: index, named: named) else { return nil }
        guard project.versions.contains(where: { $0.id == uuid }) else {
            throw opError(
                index,
                .not_found,
                "No version with id '\(uuid.uuidString)'.",
                allowed: project.versions.map { $0.id.uuidString }
            )
        }
        return uuid
    }

    private static func requireDouble(_ obj: [String: AssistantJSON], _ key: String, index: Int) throws -> Double {
        guard let raw = obj[key], raw != .null else {
            throw opError(index, .invalid, "Missing required number field '\(key)'.")
        }
        guard let v = raw.doubleValue, v.isFinite else {
            throw opError(index, .invalid, "Field '\(key)' must be a finite number.")
        }
        return v
    }

    private static func optionalDouble(_ obj: [String: AssistantJSON], _ key: String, index: Int) throws -> Double? {
        guard let raw = obj[key], raw != .null else { return nil }
        guard let v = raw.doubleValue, v.isFinite else {
            throw opError(index, .invalid, "Field '\(key)' must be a finite number.")
        }
        return v
    }

    private static func requireBool(_ obj: [String: AssistantJSON], _ key: String, index: Int) throws -> Bool {
        guard let raw = obj[key], raw != .null else {
            throw opError(index, .invalid, "Missing required boolean field '\(key)'.")
        }
        guard let b = raw.boolValue else {
            throw opError(index, .invalid, "Field '\(key)' must be a boolean.")
        }
        return b
    }

    private static func optionalBool(_ obj: [String: AssistantJSON], _ key: String, index: Int) throws -> Bool? {
        guard let raw = obj[key], raw != .null else { return nil }
        guard let b = raw.boolValue else {
            throw opError(index, .invalid, "Field '\(key)' must be a boolean.")
        }
        return b
    }

    private static func checkRange(_ value: Double, in range: ClosedRange<Double>, field: String, index: Int) throws {
        guard value.isFinite, value >= range.lowerBound - 1e-9, value <= range.upperBound + 1e-9 else {
            throw opError(
                index,
                .invalid,
                "Field '\(field)' (\(AssistantJSON.round3(value))) is outside the allowed range [\(AssistantJSON.round3(range.lowerBound)), \(AssistantJSON.round3(range.upperBound))]."
            )
        }
    }

    private static func clampedToRange(_ value: Double, in range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }

    private static func isValidHexColour(_ s: String) -> Bool {
        guard s.count == 7, s.first == "#" else { return false }
        return s.dropFirst().allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }
    }

    // MARK: - 1. keep_ranges

    private static func applyKeepRanges(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        lineage: inout [UUID: VideoClip],
        named: inout [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "ranges", "as"], index: index)
        let alias = try optionalAlias(obj, index: index, named: named)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let clipIdx = try requireClipIndex(clipID, in: project, field: "clip", index: index)
        let origClip = project.clips[clipIdx]

        if origClip.isPhoto {
            throw opError(index, .invalid, "Cannot use keep_ranges on photo '\(origClip.name)'; use trim or speed to adjust its length.")
        }
        if origClip.hold != nil {
            throw opError(index, .invalid, "Cannot use keep_ranges on freeze frame '\(origClip.name)'; use speed with 'length' to adjust how long it is held.")
        }

        guard let rawRanges = obj["ranges"]?.arrayValue, !rawRanges.isEmpty else {
            throw opError(index, .invalid, "Field 'ranges' must be a non-empty array of [from, to] source-second pairs.")
        }

        var parsed: [(from: Double, to: Double)] = []
        parsed.reserveCapacity(rawRanges.count)
        let loStr = AssistantJSON.round3(origClip.sourceIn)
        let hiStr = AssistantJSON.round3(origClip.sourceOut)
        for (ri, item) in rawRanges.enumerated() {
            guard let pair = item.arrayValue, pair.count == 2,
                  let a = pair[0].doubleValue, a.isFinite,
                  let b = pair[1].doubleValue, b.isFinite
            else {
                throw opError(index, .invalid, "ranges[\(ri)] must be a 2-element array [from, to] of finite numbers.")
            }
            guard a < b else {
                throw opError(index, .invalid, "ranges[\(ri)] has from (\(AssistantJSON.round3(a))) >= to (\(AssistantJSON.round3(b))); each range must have from < to.")
            }
            if a < origClip.sourceIn - 1e-6 || b > origClip.sourceOut + 1e-6 {
                throw opError(
                    index,
                    .invalid,
                    "ranges[\(ri)] [\(AssistantJSON.round3(a)), \(AssistantJSON.round3(b))] is outside clip source range [\(loStr), \(hiStr)]."
                )
            }
            let snappedA = a < origClip.sourceIn ? origClip.sourceIn : a
            let snappedB = b > origClip.sourceOut ? origClip.sourceOut : b
            parsed.append((snappedA, snappedB))
        }

        // Sort and merge overlapping or touching ranges.
        parsed.sort { $0.from == $1.from ? $0.to < $1.to : $0.from < $1.from }
        var merged: [(from: Double, to: Double)] = []
        for r in parsed {
            if let last = merged.last, r.from <= last.to + 1e-6 {
                merged[merged.count - 1].to = max(last.to, r.to)
            } else {
                merged.append(r)
            }
        }

        // Validate every kept part lasts at least minimumClip on the timeline.
        let minClip = project.minimumClip
        for r in merged {
            let dur = origClip.offset(ofSource: r.to) - origClip.offset(ofSource: r.from)
            if dur < minClip - 1e-9 {
                throw opError(
                    index,
                    .invalid,
                    "Kept range [\(AssistantJSON.round3(r.from)), \(AssistantJSON.round3(r.to))] lasts \(AssistantJSON.round3(dur)) s on the timeline, which is shorter than the minimum clip length of \(AssistantJSON.round3(minClip)) s (1 frame)."
                )
            }
        }

        if alias != nil && merged.count != 1 {
            throw opError(
                index,
                .invalid,
                "Field 'as' can only name a single kept clip, but keep_ranges produced \(merged.count) clips."
            )
        }

        let rootLineage = lineage[origClip.id] ?? origClip
        var curIdx = clipIdx

        // Cut leading discarded span before merged[0].from.
        if merged[0].from > origClip.sourceIn + 1e-6 {
            let within = project.clips[curIdx].offset(ofSource: merged[0].from)
            if project.split(curIdx, within: within) {
                project.clips.remove(at: curIdx)
            } else {
                // Leading discarded stretch is shorter than 1 frame: match split+remove semantics (new id, versions copied, no incoming transition/fadeIn).
                let oldID = project.clips[curIdx].id
                let newID = UUID()
                project.clips[curIdx].id = newID
                project.clips[curIdx].sourceIn = merged[0].from
                project.clips[curIdx].transition = nil
                project.clips[curIdx].fadeIn = 0
                for v in project.versions.indices { project.versions[v].copyClip(oldID, to: newID) }
            }
            lineage[project.clips[curIdx].id] = rootLineage
        }

        var keptIDs: [UUID] = []
        keptIDs.reserveCapacity(merged.count)

        for j in merged.indices {
            let r = merged[j]
            let keptID = project.clips[curIdx].id
            lineage[keptID] = rootLineage
            keptIDs.append(keptID)

            let currentOut = project.clips[curIdx].sourceOut
            if r.to < currentOut - 1e-6 {
                let within = project.clips[curIdx].offset(ofSource: r.to)
                if project.split(curIdx, within: within) {
                    let restIdx = curIdx + 1
                    lineage[project.clips[restIdx].id] = rootLineage
                    if j + 1 < merged.count {
                        let nextStart = merged[j + 1].from
                        let gapWithin = project.clips[restIdx].offset(ofSource: nextStart)
                        if project.split(restIdx, within: gapWithin) {
                            project.clips.remove(at: restIdx)
                        } else {
                            // Gap between kept ranges is shorter than 1 frame; restIdx already has a new UUID and cleared transition/fadeIn from split at r.to.
                            project.clips[restIdx].sourceIn = nextStart
                        }
                        lineage[project.clips[restIdx].id] = rootLineage
                        curIdx = restIdx
                    } else {
                        // Trailing discarded span.
                        project.clips.remove(at: restIdx)
                    }
                } else {
                    // Can only happen on the last range when the trailing discarded span is shorter than 1 frame.
                    project.clips[curIdx].sourceOut = r.to
                    project.clips[curIdx].fadeOut = 0
                }
            }
        }

        if let alias, let onlyID = keptIDs.first {
            named[alias] = onlyID
        }

        let partRows: [AssistantJSON] = keptIDs.compactMap { id in
            guard let c = project.clips.first(where: { $0.id == id }) else { return nil }
            return .array([.string(c.id.uuidString), .seconds(c.sourceIn), .seconds(c.sourceOut)])
        }
        return .object([
            "op": .string("keep_ranges"),
            "parts": .array(partRows),
        ])
    }

    // MARK: - 2. split

    private static func applySplit(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        lineage: inout [UUID: VideoClip],
        named: inout [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "at", "as"], index: index)
        let alias = try optionalAlias(obj, index: index, named: named)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let idx = try requireClipIndex(clipID, in: project, field: "clip", index: index)
        let clip = project.clips[idx]
        let at = try requireDouble(obj, "at", index: index)

        if clip.hold != nil {
            throw opError(index, .invalid, "Cannot split freeze frame '\(clip.name)' by source time.")
        }
        guard at > clip.sourceIn + 1e-6, at < clip.sourceOut - 1e-6 else {
            throw opError(
                index,
                .invalid,
                "Field 'at' (\(AssistantJSON.round3(at))) must lie strictly inside clip source range (\(AssistantJSON.round3(clip.sourceIn)), \(AssistantJSON.round3(clip.sourceOut)))."
            )
        }
        let within = clip.offset(ofSource: at)
        guard project.split(idx, within: within) else {
            throw opError(
                index,
                .invalid,
                "Splitting at \(AssistantJSON.round3(at)) s would leave a clip shorter than the minimum clip length of \(AssistantJSON.round3(project.minimumClip)) s (1 frame)."
            )
        }

        let secondID = project.clips[idx + 1].id
        lineage[secondID] = lineage[clipID] ?? clip
        if let alias { named[alias] = secondID }

        return .object([
            "op": .string("split"),
            "clip": .string(clipID.uuidString),
            "new_clip": .string(secondID.uuidString),
            "at": .seconds(at),
        ])
    }

    // MARK: - 3. trim

    private static func applyTrim(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "from", "to"], index: index)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let idx = try requireClipIndex(clipID, in: project, field: "clip", index: index)
        let clip = project.clips[idx]

        if clip.hold != nil {
            throw opError(index, .invalid, "Cannot trim freeze frame '\(clip.name)'; use speed with 'length' instead.")
        }

        let fromArg = try optionalDouble(obj, "from", index: index)
        let toArg = try optionalDouble(obj, "to", index: index)
        guard fromArg != nil || toArg != nil else {
            throw opError(index, .invalid, "Provide at least one of 'from' or 'to'.")
        }

        let maxAllowedTo = clip.sourceDuration > 0 ? clip.sourceDuration : maxTimelineTime
        let newFrom = fromArg ?? clip.sourceIn
        let newTo = toArg ?? clip.sourceOut

        if newFrom < -1e-6 || newFrom > maxAllowedTo + 1e-6 {
            throw opError(index, .invalid, "Field 'from' (\(AssistantJSON.round3(newFrom))) is outside allowed range [0, \(AssistantJSON.round3(maxAllowedTo))].")
        }
        if newTo < -1e-6 || newTo > maxAllowedTo + 1e-6 {
            throw opError(index, .invalid, "Field 'to' (\(AssistantJSON.round3(newTo))) is outside allowed range [0, \(AssistantJSON.round3(maxAllowedTo))].")
        }
        guard newFrom < newTo else {
            throw opError(index, .invalid, "Trim range must satisfy from (\(AssistantJSON.round3(newFrom))) < to (\(AssistantJSON.round3(newTo))).")
        }

        let cleanFrom = max(0, min(maxAllowedTo, newFrom))
        let cleanTo = max(0, min(maxAllowedTo, newTo))
        var preview = clip
        preview.sourceIn = cleanFrom
        preview.sourceOut = cleanTo
        if preview.duration < project.minimumClip - 1e-9 {
            throw opError(
                index,
                .invalid,
                "Trimmed clip would last \(AssistantJSON.round3(preview.duration)) s, shorter than the minimum clip length of \(AssistantJSON.round3(project.minimumClip)) s (1 frame)."
            )
        }

        // Apply end before start if expanding right, so trimStart never clamps against the old sourceOut.
        if cleanTo > clip.sourceOut {
            project.trimEnd(idx, to: cleanTo)
            project.trimStart(idx, to: cleanFrom)
        } else {
            project.trimStart(idx, to: cleanFrom)
            project.trimEnd(idx, to: cleanTo)
        }
        // Keep exact validated endpoints for ramped clips where VideoProject.trimStart/trimEnd uses steady speed.
        project.clips[idx].sourceIn = cleanFrom
        project.clips[idx].sourceOut = cleanTo

        return .object([
            "op": .string("trim"),
            "clip": .string(clipID.uuidString),
            "source_in": .seconds(project.clips[idx].sourceIn),
            "source_out": .seconds(project.clips[idx].sourceOut),
        ])
    }

    // MARK: - 4. move

    private static func applyMove(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "before", "to_end"], index: index)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let fromIdx = try requireClipIndex(clipID, in: project, field: "clip", index: index)

        let beforeID = try resolveOptionalID(obj["before"], field: "before", index: index, named: named)
        let toEnd = try optionalBool(obj, "to_end", index: index)

        if beforeID != nil && toEnd != nil {
            throw opError(index, .invalid, "Provide either 'before' or 'to_end', not both.")
        }
        if beforeID == nil && toEnd == nil {
            throw opError(index, .invalid, "Provide either 'before' (clip id) or 'to_end': true.")
        }
        if let toEnd {
            guard toEnd else {
                throw opError(index, .invalid, "Field 'to_end' must be true (or omit it and pass 'before').")
            }
            project.move(fromIdx, to: project.clips.count - 1)
        } else if let beforeID {
            let beforeIdx = try requireClipIndex(beforeID, in: project, field: "before", index: index)
            if fromIdx != beforeIdx {
                let targetIdx = fromIdx < beforeIdx ? beforeIdx - 1 : beforeIdx
                project.move(fromIdx, to: targetIdx)
            }
        }

        let finalIdx = project.clips.firstIndex { $0.id == clipID } ?? 0
        return .object([
            "op": .string("move"),
            "clip": .string(clipID.uuidString),
            "index": .int(finalIdx),
        ])
    }

    // MARK: - 5. remove

    private static func applyRemove(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "ids"], index: index)
        guard let rawIDs = obj["ids"]?.arrayValue, !rawIDs.isEmpty else {
            throw opError(index, .invalid, "Field 'ids' must be a non-empty array of timeline item ids.")
        }

        let coverIDs = Set(project.clips.flatMap { $0.covers.map(\.id) } + project.overlays.flatMap { $0.clip.covers.map(\.id) })
        let versionIDs = Set(project.versions.map(\.id))
        let timelineIDs = Set(
            project.clips.map(\.id)
                + project.titles.map(\.id)
                + project.overlays.map(\.id)
                + project.audio.map(\.id)
        )

        var toRemove: [UUID] = []
        var seen = Set<UUID>()
        for (i, entry) in rawIDs.enumerated() {
            let uuid = try resolveID(entry, field: "ids[\(i)]", index: index, named: named)
            if coverIDs.contains(uuid) {
                throw opError(index, .not_allowed, "Covers cannot be removed.")
            }
            if versionIDs.contains(uuid) {
                throw opError(index, .not_allowed, "Versions cannot be removed with 'remove'; only clips, titles, overlays and audio tracks can be removed.")
            }
            guard timelineIDs.contains(uuid) else {
                throw opError(index, .not_found, "No timeline item with id '\(uuid.uuidString)' at ids[\(i)] (it may have been removed already).")
            }
            guard seen.insert(uuid).inserted else {
                throw opError(index, .invalid, "Duplicate id '\(uuid.uuidString)' in 'ids'.")
            }
            toRemove.append(uuid)
        }

        project.removeItems(seen)
        return .object([
            "op": .string("remove"),
            "removed": .array(toRemove.map { .string($0.uuidString) }),
        ])
    }

    // MARK: - 6. hide

    private static func applyHide(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "hidden", "version"], index: index)
        let targetID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let hidden = try requireBool(obj, "hidden", index: index)
        let versionID = try requireVersionID(obj["version"], in: project, index: index, named: named)

        let exists = project.clips.contains { $0.id == targetID }
            || project.titles.contains { $0.id == targetID }
            || project.overlays.contains { $0.id == targetID }
        guard exists else {
            throw opError(
                index,
                .not_found,
                "No clip, title or overlay with id '\(targetID.uuidString)'.",
                allowed: project.clips.map { $0.id.uuidString }
            )
        }

        project.setHidden(targetID, in: versionID, hidden)
        var res: [String: AssistantJSON] = [
            "op": .string("hide"),
            "clip": .string(targetID.uuidString),
            "hidden": .bool(hidden),
        ]
        if let versionID { res["version"] = .string(versionID.uuidString) }
        return .object(res)
    }

    // MARK: - 7. speed

    private static func applySpeed(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "speed", "length", "ramp"], index: index)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let idx = try requireClipIndex(clipID, in: project, field: "clip", index: index)
        var clip = project.clips[idx]

        let speedArg = try optionalDouble(obj, "speed", index: index)
        let lengthArg = try optionalDouble(obj, "length", index: index)
        let hasRamp = obj["ramp"] != nil

        guard speedArg != nil || lengthArg != nil || hasRamp else {
            throw opError(index, .invalid, "Provide at least one of 'speed', 'length' or 'ramp'.")
        }
        if speedArg != nil && lengthArg != nil {
            throw opError(index, .invalid, "Provide either 'speed' or 'length', not both.")
        }

        if clip.isPhoto {
            if speedArg != nil || hasRamp {
                throw opError(index, .invalid, "Photo '\(clip.name)' does not support 'speed' or 'ramp'; use 'length' in [\(photoLengthRange.lowerBound), \(photoLengthRange.upperBound)] s.")
            }
            if let len = lengthArg {
                try checkRange(len, in: photoLengthRange, field: "length", index: index)
                clip.sourceOut = clip.sourceIn + clampedToRange(len, in: photoLengthRange)
            }
            project.clips[idx] = clip
            return .object([
                "op": .string("speed"),
                "clip": .string(clipID.uuidString),
                "speed": .seconds(clip.speed),
                "duration": .seconds(clip.duration),
            ])
        }

        if clip.hold != nil {
            if speedArg != nil || hasRamp {
                throw opError(index, .invalid, "Freeze frame '\(clip.name)' does not support 'speed' or 'ramp'; use 'length' in [\(holdLengthRange.lowerBound), \(holdLengthRange.upperBound)] s.")
            }
            if let len = lengthArg {
                try checkRange(len, in: holdLengthRange, field: "length", index: index)
                clip.hold = clampedToRange(len, in: holdLengthRange)
            }
            project.clips[idx] = clip
            return .object([
                "op": .string("speed"),
                "clip": .string(clipID.uuidString),
                "speed": .seconds(clip.speed),
                "duration": .seconds(clip.duration),
            ])
        }

        // Video clip: apply ramp first so `length` computes the exact speed with the new ramp.
        if let rawRamp = obj["ramp"] {
            if rawRamp == .null {
                clip.setRamp(nil, factor: 1)
            } else if let rampObj = rawRamp.objectValue {
                try checkKeys(rampObj, allowed: ["shape", "factor"], index: index)
                let shapeAllowed = ["none"] + VideoRampShape.allCases.map(\.rawValue)
                guard let shapeStr = rampObj["shape"]?.stringValue else {
                    throw opError(index, .invalid, "Field 'ramp.shape' must be a string.", allowed: shapeAllowed)
                }
                if shapeStr == "none" {
                    if let f = rampObj["factor"], f != .null {
                        throw opError(index, .invalid, "Field 'ramp.factor' is not allowed when 'ramp.shape' is 'none'.")
                    }
                    clip.setRamp(nil, factor: 1)
                } else if let shape = VideoRampShape(rawValue: shapeStr) {
                    let defaultFactor = shape == .fastMiddle ? 3.0 : 0.3
                    let factor = try optionalDouble(rampObj, "factor", index: index) ?? defaultFactor
                    try checkRange(factor, in: rampFactorRange, field: "ramp.factor", index: index)
                    clip.setRamp(shape, factor: clampedToRange(factor, in: rampFactorRange))
                } else {
                    throw opError(index, .invalid, "Invalid ramp shape '\(shapeStr)'.", allowed: shapeAllowed)
                }
            } else {
                throw opError(index, .invalid, "Field 'ramp' must be an object {\"shape\", \"factor\"?} or null.")
            }
        }

        if let s = speedArg {
            try checkRange(s, in: speedRange, field: "speed", index: index)
            clip.speed = clampedToRange(s, in: speedRange)
            clip.conformed = false
        } else if let len = lengthArg {
            let baseDur = clip.duration * clip.speed
            let minLen = max(project.minimumClip, baseDur / speedRange.upperBound)
            let maxLen = baseDur / speedRange.lowerBound
            guard len >= minLen - 1e-9, len <= maxLen + 1e-9 else {
                throw opError(
                    index,
                    .invalid,
                    "Field 'length' (\(AssistantJSON.round3(len)) s) is outside the achievable range [\(AssistantJSON.round3(minLen)), \(AssistantJSON.round3(maxLen))] s for this clip (speed range \(speedRange.lowerBound)...\(speedRange.upperBound)x)."
                )
            }
            clip.fit(len)
        }

        if clip.duration < project.minimumClip - 1e-9 {
            throw opError(
                index,
                .invalid,
                "Clip would last \(AssistantJSON.round3(clip.duration)) s, shorter than the minimum clip length of \(AssistantJSON.round3(project.minimumClip)) s (1 frame)."
            )
        }

        project.clips[idx] = clip
        return .object([
            "op": .string("speed"),
            "clip": .string(clipID.uuidString),
            "speed": .seconds(clip.speed),
            "duration": .seconds(clip.duration),
        ])
    }

    // MARK: - 8. transition

    private static func applyTransition(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "kind", "seconds"], index: index)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        let idx = try requireClipIndex(clipID, in: project, field: "clip", index: index)

        let allowedKinds = VideoTransitionKind.allCases.map(\.rawValue)
        guard let kindStr = obj["kind"]?.stringValue, let kind = VideoTransitionKind(rawValue: kindStr) else {
            throw opError(index, .invalid, "Field 'kind' must be a valid transition kind.", allowed: allowedKinds)
        }
        let seconds = try optionalDouble(obj, "seconds", index: index)
        if kind == .cut {
            if seconds != nil {
                throw opError(index, .invalid, "Field 'seconds' is not allowed when 'kind' is 'cut'.")
            }
            project.setTransition(clipID, kind: .cut)
            return .object([
                "op": .string("transition"),
                "clip": .string(clipID.uuidString),
                "kind": .string("cut"),
            ])
        }

        guard project.shownBefore(idx) != nil else {
            throw opError(index, .invalid, "The first visible clip has no clip before it for a transition; choose a later clip.")
        }
        if let seconds {
            try checkRange(seconds, in: transitionRange, field: "seconds", index: index)
        }
        project.setTransition(clipID, kind: kind, duration: seconds.map { clampedToRange($0, in: transitionRange) })
        let finalDur = project.clips[idx].transition?.duration ?? 0.5
        return .object([
            "op": .string("transition"),
            "clip": .string(clipID.uuidString),
            "kind": .string(kind.rawValue),
            "seconds": .seconds(finalDur),
        ])
    }

    // MARK: - 9. grade

    private static func applyGrade(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID],
        catalog: CatalogContext
    ) throws -> AssistantJSON {
        let allowed = [
            "op", "clips", "all",
            "source", "kind", "choice", "strength", "exposure_ev", "contrast",
            "highlights", "shadows", "temperature", "tint", "saturation", "grain",
        ]
        try checkKeys(obj, allowed: allowed, index: index)

        let hasClips = obj["clips"] != nil && obj["clips"] != .null
        let allFlag = try optionalBool(obj, "all", index: index)
        if hasClips && allFlag != nil {
            throw opError(index, .invalid, "Provide either 'clips' or 'all', not both.")
        }
        if !hasClips && allFlag == nil {
            throw opError(index, .invalid, "Provide either 'clips' (array of clip ids) or 'all': true.")
        }

        let targetIndices: [Int]
        let isAll: Bool
        if let allFlag {
            guard allFlag else {
                throw opError(index, .invalid, "Field 'all' must be true (or omit it and pass 'clips').")
            }
            guard !project.clips.isEmpty else {
                throw opError(index, .invalid, "The timeline has no clips to grade.")
            }
            targetIndices = Array(project.clips.indices)
            isAll = true
        } else {
            guard let arr = obj["clips"]?.arrayValue, !arr.isEmpty else {
                throw opError(index, .invalid, "Field 'clips' must be a non-empty array of clip ids.")
            }
            var idxs: [Int] = []
            var seen = Set<UUID>()
            for (ci, raw) in arr.enumerated() {
                let id = try resolveID(raw, field: "clips[\(ci)]", index: index, named: named)
                let idx = try requireClipIndex(id, in: project, field: "clips[\(ci)]", index: index)
                if seen.insert(id).inserted { idxs.append(idx) }
            }
            targetIndices = idxs
            isAll = false
        }

        // Parse & validate all grade fields before mutating anything.
        var parsedSource: VideoSourceFormat?
        if let rawSource = obj["source"], rawSource != .null {
            if isAll {
                throw opError(index, .invalid, "Field 'source' can only be set on named clips, never through 'all'.")
            }
            let allowedSources = VideoSourceFormat.allCases.map(\.rawValue)
            guard let s = rawSource.stringValue, let fmt = VideoSourceFormat(rawValue: s) else {
                throw opError(index, .invalid, "Invalid value for 'source'.", allowed: allowedSources)
            }
            for idx in targetIndices where project.clips[idx].isPhoto {
                throw opError(index, .invalid, "Cannot set 'source' on photo '\(project.clips[idx].name)'.")
            }
            parsedSource = fmt
        }

        var parsedKind: VideoLookKind?
        if let rawKind = obj["kind"], rawKind != .null {
            let allowedKinds = VideoLookKind.allCases.map(\.rawValue)
            guard let s = rawKind.stringValue, let k = VideoLookKind(rawValue: s) else {
                throw opError(index, .invalid, "Invalid value for 'kind'.", allowed: allowedKinds)
            }
            parsedKind = k
        }

        let hasChoice = obj["choice"] != nil
        var parsedChoice: String?
        if let rawChoice = obj["choice"], rawChoice != .null {
            guard let s = rawChoice.stringValue, !s.isEmpty else {
                throw opError(index, .invalid, "Field 'choice' must be a non-empty look or film stock id string (or null).")
            }
            parsedChoice = s
        }

        let strength = try optionalDouble(obj, "strength", index: index)
        let exposureEv = try optionalDouble(obj, "exposure_ev", index: index)
        let contrast = try optionalDouble(obj, "contrast", index: index)
        let highlights = try optionalDouble(obj, "highlights", index: index)
        let shadows = try optionalDouble(obj, "shadows", index: index)
        let temperature = try optionalDouble(obj, "temperature", index: index)
        let tint = try optionalDouble(obj, "tint", index: index)
        let saturation = try optionalDouble(obj, "saturation", index: index)
        let grain = try optionalDouble(obj, "grain", index: index)

        let anyField = parsedSource != nil || parsedKind != nil || hasChoice
            || strength != nil || exposureEv != nil || contrast != nil
            || highlights != nil || shadows != nil || temperature != nil
            || tint != nil || saturation != nil || grain != nil
        guard anyField else {
            throw opError(index, .invalid, "Provide at least one grade field to change.")
        }

        if let v = strength { try checkRange(v, in: 0.0...1.0, field: "strength", index: index) }
        if let v = exposureEv { try checkRange(v, in: -3.0...3.0, field: "exposure_ev", index: index) }
        if let v = contrast { try checkRange(v, in: 0.6...1.6, field: "contrast", index: index) }
        if let v = highlights { try checkRange(v, in: -1.0...1.0, field: "highlights", index: index) }
        if let v = shadows { try checkRange(v, in: -1.0...1.0, field: "shadows", index: index) }
        if let v = temperature { try checkRange(v, in: -1.0...1.0, field: "temperature", index: index) }
        if let v = tint { try checkRange(v, in: -1.0...1.0, field: "tint", index: index) }
        if let v = saturation { try checkRange(v, in: 0.0...2.0, field: "saturation", index: index) }
        if let v = grain { try checkRange(v, in: 0.0...1.0, field: "grain", index: index) }

        // Validate kind/choice consistency for every target clip.
        for idx in targetIndices {
            let effKind = parsedKind ?? project.clips[idx].grade.kind
            let effChoice = hasChoice ? parsedChoice : (parsedKind != nil && parsedKind != project.clips[idx].grade.kind ? nil : project.clips[idx].grade.choice)
            switch effKind {
            case .original, .plain:
                if parsedChoice != nil {
                    throw opError(index, .invalid, "Field 'choice' is only used when 'kind' is 'look' or 'film'.")
                }
            case .look:
                guard let choice = effChoice else {
                    throw opError(index, .invalid, "Field 'choice' (a look id from video_catalog) is required when 'kind' is 'look'.", allowed: catalog.lookIDs.isEmpty ? nil : catalog.lookIDs)
                }
                if !catalog.lookIDs.isEmpty && !catalog.lookIDs.contains(choice) {
                    throw opError(index, .invalid, "Unknown look id '\(choice)'. Call video_catalog with kind 'looks' for valid ids.", allowed: catalog.lookIDs)
                }
            case .film:
                guard let choice = effChoice else {
                    throw opError(index, .invalid, "Field 'choice' (a film stock id from video_catalog) is required when 'kind' is 'film'.", allowed: catalog.filmStockIDs.isEmpty ? nil : catalog.filmStockIDs)
                }
                if !catalog.filmStockIDs.isEmpty && !catalog.filmStockIDs.contains(choice) {
                    throw opError(index, .invalid, "Unknown film stock id '\(choice)'. Call video_catalog with kind 'film_stocks' for valid ids.", allowed: catalog.filmStockIDs)
                }
            }
        }

        // Apply cleanly.
        for idx in targetIndices {
            if let s = parsedSource { project.clips[idx].grade.source = s }
            if let k = parsedKind {
                project.clips[idx].grade.kind = k
                if k == .original || k == .plain {
                    project.clips[idx].grade.choice = nil
                }
            }
            if hasChoice {
                project.clips[idx].grade.choice = parsedChoice
            }
            if let v = strength { project.clips[idx].grade.strength = clampedToRange(v, in: 0.0...1.0) }
            if let v = exposureEv { project.clips[idx].grade.exposureEv = clampedToRange(v, in: -3.0...3.0) }
            if let v = contrast { project.clips[idx].grade.contrast = clampedToRange(v, in: 0.6...1.6) }
            if let v = highlights { project.clips[idx].grade.highlights = clampedToRange(v, in: -1.0...1.0) }
            if let v = shadows { project.clips[idx].grade.shadows = clampedToRange(v, in: -1.0...1.0) }
            if let v = temperature { project.clips[idx].grade.temperature = clampedToRange(v, in: -1.0...1.0) }
            if let v = tint { project.clips[idx].grade.tint = clampedToRange(v, in: -1.0...1.0) }
            if let v = saturation { project.clips[idx].grade.saturation = clampedToRange(v, in: 0.0...2.0) }
            if let v = grain { project.clips[idx].grade.grain = clampedToRange(v, in: 0.0...1.0) }
        }

        return .object([
            "op": .string("grade"),
            "clips": .int(targetIndices.count),
        ])
    }

    // MARK: - 10. title

    private static func applyTitle(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: inout [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(
            obj,
            allowed: ["op", "id", "text", "style", "start", "seconds", "place", "move", "scale", "colour", "version", "as"],
            index: index
        )

        let existingID = try resolveOptionalID(obj["id"], field: "id", index: index, named: named)
        let alias = try optionalAlias(obj, index: index, named: named)
        let versionID = try requireVersionID(obj["version"], in: project, index: index, named: named)

        if existingID != nil && alias != nil {
            throw opError(index, .invalid, "Field 'as' can only be used when creating a new title (without 'id').")
        }

        var parsedText: String?
        if let rawText = obj["text"], rawText != .null {
            guard let s = rawText.stringValue else {
                throw opError(index, .invalid, "Field 'text' must be a string.")
            }
            let clean = AssistantSanitize.cleanMultiline(s).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else {
                throw opError(index, .invalid, "Field 'text' must not be empty.")
            }
            guard clean.count <= AssistantSanitize.maxTitleTextLength else {
                throw opError(index, .invalid, "Field 'text' must be at most \(AssistantSanitize.maxTitleTextLength) characters (got \(clean.count)).")
            }
            parsedText = clean
        }

        var parsedStyle: VideoTitleStyle?
        if let rawStyle = obj["style"], rawStyle != .null {
            let allowed = VideoTitleStyle.allCases.map(\.rawValue)
            guard let s = rawStyle.stringValue, let st = VideoTitleStyle(rawValue: s) else {
                throw opError(index, .invalid, "Invalid title style.", allowed: allowed)
            }
            parsedStyle = st
        }

        let startArg = try optionalDouble(obj, "start", index: index)
        if let s = startArg {
            // Later than this nobody would ever see it.
            let last = max(0, project.duration - project.minimumClip)
            guard s >= 0, s <= last + 1e-9 else {
                throw opError(index, .invalid, "Field 'start' (\(AssistantJSON.round3(s))) is outside the timeline as it is after the operations before: [0, \(AssistantJSON.round3(last))].")
            }
        }
        let secondsArg = try optionalDouble(obj, "seconds", index: index)
        if let sec = secondsArg {
            try checkRange(sec, in: titleSecondsRange, field: "seconds", index: index)
        }

        var parsedMove: VideoTitleMove?
        if let rawMove = obj["move"], rawMove != .null {
            let allowed = VideoTitleMove.allCases.map(\.rawValue)
            guard let s = rawMove.stringValue, let m = VideoTitleMove(rawValue: s) else {
                throw opError(index, .invalid, "Invalid title move.", allowed: allowed)
            }
            parsedMove = m
        }

        let scaleArg = try optionalDouble(obj, "scale", index: index)
        if let sc = scaleArg {
            try checkRange(sc, in: titleScaleRange, field: "scale", index: index)
        }

        var parsedColour: String?
        if let rawCol = obj["colour"], rawCol != .null {
            guard let s = rawCol.stringValue, isValidHexColour(s) else {
                throw opError(index, .invalid, "Field 'colour' must be a hex RGB string like '#FFFFFF'.")
            }
            parsedColour = s.uppercased()
        }

        var parsedPlace: (x: Double?, y: Double?, width: Double?)?
        if let rawPlace = obj["place"], rawPlace != .null {
            guard let placeObj = rawPlace.objectValue else {
                throw opError(index, .invalid, "Field 'place' must be an object with 'x', 'y' and optional 'width'.")
            }
            try checkKeys(placeObj, allowed: ["x", "y", "width"], index: index)
            let x = try optionalDouble(placeObj, "x", index: index)
            let y = try optionalDouble(placeObj, "y", index: index)
            let w = try optionalDouble(placeObj, "width", index: index)
            guard x != nil || y != nil || w != nil else {
                throw opError(index, .invalid, "Field 'place' must specify at least one of 'x', 'y' or 'width'.")
            }
            if let x { try checkRange(x, in: unitRange, field: "place.x", index: index) }
            if let y { try checkRange(y, in: unitRange, field: "place.y", index: index) }
            if let w { try checkRange(w, in: titleWidthRange, field: "place.width", index: index) }
            parsedPlace = (x, y, w)
        }
        if versionID != nil && parsedPlace == nil {
            throw opError(index, .invalid, "Field 'version' on 'title' requires 'place'.")
        }

        if let existingID {
            guard let tIdx = project.titles.firstIndex(where: { $0.id == existingID }) else {
                throw opError(
                    index,
                    .not_found,
                    "No title with id '\(existingID.uuidString)'.",
                    allowed: project.titles.map { $0.id.uuidString }
                )
            }
            let anyUpdate = parsedText != nil || parsedStyle != nil || startArg != nil || secondsArg != nil
                || parsedPlace != nil || parsedMove != nil || scaleArg != nil || parsedColour != nil
            guard anyUpdate else {
                throw opError(index, .invalid, "Provide at least one field to update on title '\(existingID.uuidString)'.")
            }
            if let text = parsedText { project.titles[tIdx].text = text }
            if let style = parsedStyle { project.titles[tIdx].style = style }
            if let start = startArg { project.titles[tIdx].start = max(0, start) }
            if let sec = secondsArg { project.titles[tIdx].duration = clampedToRange(sec, in: titleSecondsRange) }
            if let move = parsedMove { project.titles[tIdx].move = move }
            if let sc = scaleArg { project.titles[tIdx].scale = clampedToRange(sc, in: titleScaleRange) }
            if let col = parsedColour { project.titles[tIdx].colour = col }
            if let p = parsedPlace {
                var current = project.applied(versionID).titles.first(where: { $0.id == existingID })?.place ?? project.titles[tIdx].place
                if let x = p.x { current.x = clampedToRange(x, in: unitRange) }
                if let y = p.y { current.y = clampedToRange(y, in: unitRange) }
                if let w = p.width { current.width = clampedToRange(w, in: titleWidthRange) }
                project.setPlace(existingID, in: versionID, current)
            }
            return .object([
                "op": .string("title"),
                "id": .string(existingID.uuidString),
                "created": .bool(false),
            ])
        } else {
            guard let text = parsedText else {
                throw opError(index, .invalid, "Missing required field 'text' for new title.")
            }
            guard let style = parsedStyle else {
                throw opError(index, .invalid, "Missing required field 'style' for new title.", allowed: VideoTitleStyle.allCases.map(\.rawValue))
            }
            guard let start = startArg else {
                throw opError(index, .invalid, "Missing required field 'start' for new title.")
            }
            guard let seconds = secondsArg else {
                throw opError(index, .invalid, "Missing required field 'seconds' for new title.")
            }
            var t = VideoTitle(start: max(0, start), text: text, style: style)
            t.duration = clampedToRange(seconds, in: titleSecondsRange)
            if style == .typewriter { t.move = .letters }
            if let move = parsedMove { t.move = move }
            if let sc = scaleArg { t.scale = clampedToRange(sc, in: titleScaleRange) }
            if let col = parsedColour { t.colour = col }
            if let p = parsedPlace, versionID == nil {
                if let x = p.x { t.place.x = clampedToRange(x, in: unitRange) }
                if let y = p.y { t.place.y = clampedToRange(y, in: unitRange) }
                if let w = p.width { t.place.width = clampedToRange(w, in: titleWidthRange) }
            }
            project.addTitle(t, autoPlace: parsedPlace == nil)
            if let p = parsedPlace, let versionID {
                var place = t.place
                if let x = p.x { place.x = clampedToRange(x, in: unitRange) }
                if let y = p.y { place.y = clampedToRange(y, in: unitRange) }
                if let w = p.width { place.width = clampedToRange(w, in: titleWidthRange) }
                project.setPlace(t.id, in: versionID, place)
            }
            if let alias { named[alias] = t.id }
            return .object([
                "op": .string("title"),
                "id": .string(t.id.uuidString),
                "created": .bool(true),
            ])
        }
    }

    // MARK: - 11. sound

    private static func applySound(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "id", "clip", "volume", "fade_in", "fade_out"], index: index)
        let audioID = try resolveOptionalID(obj["id"], field: "id", index: index, named: named)
        let clipID = try resolveOptionalID(obj["clip"], field: "clip", index: index, named: named)

        if audioID != nil && clipID != nil {
            throw opError(index, .invalid, "Provide either 'id' (audio track) or 'clip', not both.")
        }
        if audioID == nil && clipID == nil {
            throw opError(index, .invalid, "Provide either 'id' (audio track) or 'clip'.")
        }

        let volume = try optionalDouble(obj, "volume", index: index)
        let fadeIn = try optionalDouble(obj, "fade_in", index: index)
        let fadeOut = try optionalDouble(obj, "fade_out", index: index)
        guard volume != nil || fadeIn != nil || fadeOut != nil else {
            throw opError(index, .invalid, "Provide at least one of 'volume', 'fade_in' or 'fade_out'.")
        }

        if let clipID {
            let idx = try requireClipIndex(clipID, in: project, field: "clip", index: index)
            let clip = project.clips[idx]
            if clip.isPhoto || clip.hold != nil {
                throw opError(index, .invalid, "Clip '\(clip.name)' is a photo or freeze frame and has no sound.")
            }
            if let v = volume { try checkRange(v, in: clipVolumeRange, field: "volume", index: index) }
            if let f = fadeIn { try checkRange(f, in: clipFadeRange, field: "fade_in", index: index) }
            if let f = fadeOut { try checkRange(f, in: clipFadeRange, field: "fade_out", index: index) }
            if let v = volume { project.clips[idx].volume = clampedToRange(v, in: clipVolumeRange) }
            if let f = fadeIn { project.clips[idx].fadeIn = clampedToRange(f, in: clipFadeRange) }
            if let f = fadeOut { project.clips[idx].fadeOut = clampedToRange(f, in: clipFadeRange) }
            return .object([
                "op": .string("sound"),
                "clip": .string(clipID.uuidString),
            ])
        } else {
            let targetID = audioID!
            if let aIdx = project.audio.firstIndex(where: { $0.id == targetID }) {
                if let v = volume { try checkRange(v, in: clipVolumeRange, field: "volume", index: index) }
                if let f = fadeIn { try checkRange(f, in: audioFadeRange, field: "fade_in", index: index) }
                if let f = fadeOut { try checkRange(f, in: audioFadeRange, field: "fade_out", index: index) }
                if let v = volume { project.audio[aIdx].volume = clampedToRange(v, in: clipVolumeRange) }
                if let f = fadeIn { project.audio[aIdx].fadeIn = clampedToRange(f, in: audioFadeRange) }
                if let f = fadeOut { project.audio[aIdx].fadeOut = clampedToRange(f, in: audioFadeRange) }
                return .object([
                    "op": .string("sound"),
                    "id": .string(targetID.uuidString),
                ])
            }
            throw opError(
                index,
                .not_found,
                "No audio track with id '\(targetID.uuidString)'. (To adjust a clip's own sound, pass 'clip' instead of 'id'.)",
                allowed: project.audio.map { $0.id.uuidString }
            )
        }
    }

    // MARK: - 12. framing

    private static func applyFraming(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "clip", "version", "crop", "fill"], index: index)
        let clipID = try resolveID(obj["clip"], field: "clip", index: index, named: named)
        _ = try requireClipIndex(clipID, in: project, field: "clip", index: index)
        let versionID = try requireVersionID(obj["version"], in: project, index: index, named: named)

        var parsedCrop: (zoom: Double?, cx: Double?, cy: Double?)?
        if let rawCrop = obj["crop"], rawCrop != .null {
            guard let cropObj = rawCrop.objectValue else {
                throw opError(index, .invalid, "Field 'crop' must be an object with 'zoom', 'center_x' and/or 'center_y'.")
            }
            try checkKeys(cropObj, allowed: ["zoom", "center_x", "center_y"], index: index)
            let zoom = try optionalDouble(cropObj, "zoom", index: index)
            let cx = try optionalDouble(cropObj, "center_x", index: index)
            let cy = try optionalDouble(cropObj, "center_y", index: index)
            guard zoom != nil || cx != nil || cy != nil else {
                throw opError(index, .invalid, "Field 'crop' must specify at least one of 'zoom', 'center_x' or 'center_y'.")
            }
            if let z = zoom { try checkRange(z, in: cropZoomRange, field: "crop.zoom", index: index) }
            if let x = cx { try checkRange(x, in: unitRange, field: "crop.center_x", index: index) }
            if let y = cy { try checkRange(y, in: unitRange, field: "crop.center_y", index: index) }
            parsedCrop = (zoom, cx, cy)
        }

        var parsedFill: VideoFill?
        if let rawFill = obj["fill"], rawFill != .null {
            let allowed = VideoFill.allCases.map(\.rawValue)
            guard let s = rawFill.stringValue, let f = VideoFill(rawValue: s) else {
                throw opError(index, .invalid, "Invalid value for 'fill'.", allowed: allowed)
            }
            parsedFill = f
        }

        guard parsedCrop != nil || parsedFill != nil else {
            throw opError(index, .invalid, "Provide at least one of 'crop' or 'fill'.")
        }

        project.setFraming(clipID, in: versionID) { f in
            if let c = parsedCrop {
                if let z = c.zoom { f.crop.zoom = clampedToRange(z, in: cropZoomRange) }
                if let x = c.cx { f.crop.centerX = clampedToRange(x, in: unitRange) }
                if let y = c.cy { f.crop.centerY = clampedToRange(y, in: unitRange) }
            }
            if let fill = parsedFill { f.fill = fill }
        }

        var res: [String: AssistantJSON] = [
            "op": .string("framing"),
            "clip": .string(clipID.uuidString),
        ]
        if let versionID { res["version"] = .string(versionID.uuidString) }
        return .object(res)
    }

    // MARK: - 13. version

    private static func applyVersion(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: inout [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "name", "width", "height", "as"], index: index)
        let alias = try optionalAlias(obj, index: index, named: named)

        guard let rawName = obj["name"]?.stringValue else {
            throw opError(index, .invalid, "Missing required string field 'name'.")
        }
        let cleanName = AssistantSanitize.cleanSingleLine(rawName)
        guard !cleanName.isEmpty, cleanName.count <= AssistantSanitize.maxVersionNameLength else {
            throw opError(index, .invalid, "Field 'name' must be 1 to \(AssistantSanitize.maxVersionNameLength) characters.")
        }

        func requireEvenInt(_ key: String) throws -> Int {
            guard let raw = obj[key], raw != .null, let v = raw.intValue else {
                throw opError(index, .invalid, "Field '\(key)' must be an even integer in [\(versionDimensionRange.lowerBound), \(versionDimensionRange.upperBound)].")
            }
            guard versionDimensionRange.contains(v), v % 2 == 0 else {
                throw opError(index, .invalid, "Field '\(key)' (\(v)) must be an even integer in [\(versionDimensionRange.lowerBound), \(versionDimensionRange.upperBound)].")
            }
            return v
        }

        let width = try requireEvenInt("width")
        let height = try requireEvenInt("height")

        let v = project.addVersion(name: cleanName, width: width, height: height)
        if let alias { named[alias] = v.id }

        return .object([
            "op": .string("version"),
            "id": .string(v.id.uuidString),
            "name": .string(v.name),
            "width": .int(v.width),
            "height": .int(v.height),
        ])
    }

    // MARK: - 14. captions

    private static func applyCaptions(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        named: [String: UUID]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "on", "style", "y", "highlight", "scale", "version"], index: index)
        let on = try requireBool(obj, "on", index: index)
        let versionID = try requireVersionID(obj["version"], in: project, index: index, named: named)

        var parsedStyle: VideoCaptionStyle?
        if let rawStyle = obj["style"], rawStyle != .null {
            let allowed = VideoCaptionStyle.allCases.map(\.rawValue)
            guard let s = rawStyle.stringValue, let st = VideoCaptionStyle(rawValue: s) else {
                throw opError(index, .invalid, "Invalid caption style.", allowed: allowed)
            }
            parsedStyle = st
        }
        let yArg = try optionalDouble(obj, "y", index: index)
        if let y = yArg { try checkRange(y, in: captionYRange, field: "y", index: index) }
        if versionID != nil && yArg == nil {
            throw opError(index, .invalid, "Field 'version' on 'captions' requires 'y'.")
        }
        let highlightArg = try optionalBool(obj, "highlight", index: index)
        let scaleArg = try optionalDouble(obj, "scale", index: index)
        if let sc = scaleArg { try checkRange(sc, in: captionScaleRange, field: "scale", index: index) }

        project.captions.burnIn = on
        if let style = parsedStyle { project.captions.style = style }
        if let y = yArg { project.setCaptionY(clampedToRange(y, in: captionYRange), in: versionID) }
        if let h = highlightArg { project.captions.highlight = h }
        if let sc = scaleArg { project.captions.scale = clampedToRange(sc, in: captionScaleRange) }

        return .object([
            "op": .string("captions"),
            "on": .bool(on),
        ])
    }

    // MARK: - 15. marker

    private static func applyMarker(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "at", "name", "remove"], index: index)
        let at = try requireDouble(obj, "at", index: index)
        let remove = try optionalBool(obj, "remove", index: index) ?? false

        let tol = max(0.001, 0.5 * project.minimumClip)
        if remove {
            if let rawName = obj["name"], rawName != .null {
                throw opError(index, .invalid, "Field 'name' is not allowed when 'remove' is true.")
            }
            guard let mIdx = project.markers.firstIndex(where: { abs($0.time - at) <= tol }) else {
                throw opError(index, .not_found, "No marker found near \(AssistantJSON.round3(at)) s.")
            }
            let removedAt = project.markers[mIdx].time
            project.markers.remove(at: mIdx)
            return .object([
                "op": .string("marker"),
                "at": .seconds(removedAt),
                "removed": .bool(true),
            ])
        }

        try checkRange(at, in: 0.0...project.duration, field: "at", index: index)
        var cleanName: String?
        if let rawName = obj["name"], rawName != .null {
            guard let s = rawName.stringValue else {
                throw opError(index, .invalid, "Field 'name' must be a string.")
            }
            let c = AssistantSanitize.cleanSingleLine(s)
            guard c.count <= AssistantSanitize.maxMarkerNameLength else {
                throw opError(index, .invalid, "Marker 'name' must be at most \(AssistantSanitize.maxMarkerNameLength) characters (got \(c.count)).")
            }
            cleanName = c
        }

        if let mIdx = project.markers.firstIndex(where: { abs($0.time - at) <= tol }) {
            if let cleanName { project.markers[mIdx].name = cleanName }
            return .object([
                "op": .string("marker"),
                "at": .seconds(project.markers[mIdx].time),
            ])
        } else {
            let t = max(0, at)
            project.markers.append(VideoMarker(time: t, name: cleanName ?? ""))
            project.markers.sort { $0.time < $1.time }
            return .object([
                "op": .string("marker"),
                "at": .seconds(t),
            ])
        }
    }

    // MARK: - 16. auto_cover

    private static func applyAutoCover(
        _ obj: [String: AssistantJSON],
        index: Int,
        project: inout VideoProject,
        catalog: CatalogContext,
        warnings: inout [String]
    ) throws -> AssistantJSON {
        try checkKeys(obj, allowed: ["op", "parts", "look"], index: index)
        let allowedParts = VideoAutoCover.searches.map(\.rawValue)
        guard let rawParts = obj["parts"], rawParts != .null, let partsStr = rawParts.stringValue else {
            throw opError(index, .invalid, "Missing or invalid string field 'parts'.", allowed: allowedParts)
        }
        guard let wanted = VideoBodySearch(rawValue: partsStr), VideoAutoCover.searches.contains(wanted) else {
            throw opError(index, .invalid, "Invalid value '\(partsStr)' for 'parts'.", allowed: allowedParts)
        }

        var parsedLook: VideoCoverKind?
        if let rawLook = obj["look"], rawLook != .null {
            let allowedLooks = VideoCoverKind.allCases.map(\.rawValue)
            guard let lookStr = rawLook.stringValue, let kind = VideoCoverKind(rawValue: lookStr) else {
                throw opError(index, .invalid, "Invalid value for 'look'.", allowed: allowedLooks)
            }
            parsedLook = kind
        }

        if let existing = project.autoCover {
            if VideoCoverDetection(existing.detection).isOff {
                throw opError(
                    index,
                    .not_allowed,
                    "Auto Cover is on with Detection at 0%, so nothing is covered automatically. Ask the user to raise Detection in RawBoy Desktop."
                )
            }
            if parsedLook != nil {
                throw opError(
                    index,
                    .not_allowed,
                    "Auto Cover is already on; 'look' can only be set when switching Auto Cover on."
                )
            }
            guard wanted.parts.isSuperset(of: existing.search.parts) else {
                throw opError(
                    index,
                    .not_allowed,
                    "Auto Cover is already on for '\(existing.search.rawValue)'; 'parts' must contain today's parts and cannot narrow or switch them."
                )
            }
            if existing.search == wanted {
                let note = "Auto Cover is already on for '\(wanted.rawValue)'; nothing changed."
                if !warnings.contains(note) { warnings.append(note) }
                return .object([
                    "op": .string("auto_cover"),
                    "parts": .string(wanted.rawValue),
                    "changed": .bool(false),
                    "detection": .int(existing.detection),
                    "kind": .string(existing.look.kind.rawValue),
                ])
            }
            project.setAutoCover(wanted, look: existing.look, bareOnly: existing.bareOnly, detection: existing.detection)
            return .object([
                "op": .string("auto_cover"),
                "parts": .string(wanted.rawValue),
                "changed": .bool(true),
                "detection": .int(existing.detection),
                "kind": .string(existing.look.kind.rawValue),
            ])
        }

        let kind = parsedLook ?? catalog.defaultAutoCoverKind
        let detection = max(VideoCoverDetection.standard, VideoCoverDetection(catalog.defaultAutoCoverDetection).level)
        project.setAutoCover(wanted, look: .automatic(kind), bareOnly: false, detection: detection)
        return .object([
            "op": .string("auto_cover"),
            "parts": .string(wanted.rawValue),
            "changed": .bool(true),
            "detection": .int(detection),
            "kind": .string(kind.rawValue),
        ])
    }

    // MARK: - Section 7 Cover Integrity Verification

    /**
     * Compares covers before and after an edit across the main edit and every version.
     *
     * Rules enforced:
     * 1. Auto Cover (search, look, bareOnly, detection) and `coversShown` (main & every version) cannot be weakened or changed,
     *    except when [allowAutoCoverAdd] is true (strictly for the `auto_cover` operation: turning Auto Cover on with
     *    `bareOnly == false` and `detection >= standard`, or widening its parts to a superset without changing look, bareOnly
     *    or detection, and turning `coversShown` from false to true). Any newly added version must have `coversShown == true`.
     * 2. Every cover on footage that stays (whether a clip is split, sped up, moved, hidden or reframed) must remain identical
     *    (`VideoCover` equality), along with `searched`, `turns` and `flip`.
     * 3. No clip with covers or Auto Cover search may be extended past its covered/searched source span.
     * 4. No edit may put more covers on screen at once than are drawn (`crowdedCovers`).
     */
    static func verifyCovers(
        before: VideoProject,
        after: VideoProject,
        lineage: [UUID: VideoClip],
        opIndex: Int?,
        allowAutoCoverAdd: Bool = false
    ) throws {
        func fail(_ reason: String) -> AssistantError {
            if let opIndex {
                return AssistantError(code: .not_allowed, message: "Operation \(opIndex): \(reason)")
            }
            return AssistantError(code: .not_allowed, message: reason)
        }

        // 1. Project-level and version-level cover switches, Auto Cover & OK for Claude marks.
        guard after.checked == before.checked else {
            throw fail("OK for Claude marks cannot be set, extended, copied or removed by video_edit.")
        }
        let beforeVersionsByID = Dictionary(before.versions.map { ($0.id, $0) }) { first, _ in first }
        if allowAutoCoverAdd {
            if let bAuto = before.autoCover {
                guard let aAuto = after.autoCover else {
                    throw fail("Auto Cover cannot be switched off.")
                }
                guard aAuto.search.parts.isSuperset(of: bAuto.search.parts) else {
                    throw fail("Auto Cover cannot be narrowed or switched to different parts.")
                }
                guard aAuto.look == bAuto.look else {
                    throw fail("Auto Cover's look cannot be changed once it is on.")
                }
                guard aAuto.bareOnly == bAuto.bareOnly else {
                    throw fail("Auto Cover's Bare skin only setting cannot be changed.")
                }
                guard aAuto.detection == bAuto.detection else {
                    throw fail("Auto Cover's Detection cannot be changed.")
                }
                if aAuto != bAuto, VideoCoverDetection(bAuto.detection).isOff {
                    throw fail("Auto Cover cannot be changed while Detection is 0%.")
                }
            } else if let aAuto = after.autoCover {
                guard !aAuto.bareOnly else {
                    throw fail("Auto Cover switched on by Claude must have Bare skin only off.")
                }
                guard VideoCoverDetection(aAuto.detection).level >= VideoCoverDetection.standard else {
                    throw fail("Auto Cover Detection cannot be lower than standard (\(VideoCoverDetection.standard)%).")
                }
            }
            if before.coversShown && !after.coversShown {
                throw fail("coversShown cannot be switched off.")
            }
            for afterV in after.versions {
                if let beforeV = beforeVersionsByID[afterV.id] {
                    if beforeV.coversShown && !afterV.coversShown {
                        throw fail("coversShown cannot be switched off in version '\(afterV.name)'.")
                    }
                } else {
                    guard afterV.coversShown else {
                        throw fail("New version '\(afterV.name)' must have covers shown.")
                    }
                }
            }
        } else {
            guard after.autoCover == before.autoCover else {
                throw fail("Auto Cover, Detection and Bare skin only cannot be changed.")
            }
            guard after.coversShown == before.coversShown else {
                throw fail("coversShown cannot be changed.")
            }
            for afterV in after.versions {
                if let beforeV = beforeVersionsByID[afterV.id] {
                    guard afterV.coversShown == beforeV.coversShown else {
                        throw fail("coversShown cannot be changed in version '\(afterV.name)'.")
                    }
                } else {
                    guard afterV.coversShown else {
                        throw fail("New version '\(afterV.name)' must have covers shown.")
                    }
                }
            }
        }

        // 2. Per-clip & per-overlay cover preservation and source-span extension checks.
        let beforeClipsByID: [UUID: VideoClip] = {
            var map: [UUID: VideoClip] = [:]
            for c in before.clips { map[c.id] = c }
            for o in before.overlays where o.light == nil { map[o.clip.id] = o.clip }
            return map
        }()

        func checkClip(_ afterClip: VideoClip) throws {
            guard let orig = lineage[afterClip.id] ?? beforeClipsByID[afterClip.id] else {
                // Every clip in PR 3 comes from `before`; a brand-new clip with altered covers cannot appear.
                return
            }
            guard afterClip.covers == orig.covers else {
                throw fail("Covers on clip '\(afterClip.name)' cannot be removed, moved, resized or changed.")
            }
            guard afterClip.searched == orig.searched else {
                throw fail("Cover search state on clip '\(afterClip.name)' cannot be changed.")
            }
            guard afterClip.turns == orig.turns && afterClip.flip == orig.flip else {
                throw fail("Orientation of covered clip '\(afterClip.name)' cannot be changed.")
            }

            // Check whether footage was extended beyond `orig`'s span.
            let extendedEarlier = afterClip.sourceIn < orig.sourceIn - 1e-6
            let extendedLater = afterClip.sourceOut > orig.sourceOut + 1e-6
            if extendedEarlier || extendedLater {
                if let span = orig.coveredSourceSpan() {
                    if extendedEarlier && afterClip.sourceIn < span.from - 1e-6 {
                        throw fail("Cannot extend clip '\(afterClip.name)' before \(AssistantJSON.round3(span.from)) s: footage before that time is outside its cover's range.")
                    }
                    if extendedLater && afterClip.sourceOut > span.to + 1e-6 {
                        throw fail("Cannot extend clip '\(afterClip.name)' past \(AssistantJSON.round3(span.to)) s: footage past that time is outside its cover's range.")
                    }
                }
                if let auto = before.autoCover, before.coversShown, !VideoCoverDetection(auto.detection).isOff {
                    let beforeUnsearched = orig.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection)
                    let afterUnsearched = afterClip.unsearched(auto.search.parts, bareOnly: auto.bareOnly, detection: auto.detection)
                    if !afterUnsearched.isSubset(of: beforeUnsearched) {
                        throw fail("Cannot extend clip '\(afterClip.name)' into footage not yet searched by Auto Cover.")
                    }
                }
            }
        }

        for clip in after.clips { try checkClip(clip) }
        for overlay in after.overlays where overlay.light == nil { try checkClip(overlay.clip) }

        // 3. Per-version check (main edit + every version): covers on shown clips, transitions & crowded covers.
        // A version has no covers of its own, so between operations only a crowd can be new in one, and only on a clip with more
        // covers than are drawn. The check at the end always looks at every version.
        let mayCrowd = (after.clips + after.overlays.map(\.clip)).contains { $0.covers.count > VideoCover.most }
        guard opIndex == nil || mayCrowd else { return }
        let versionIDs: [UUID?] = [nil] + after.versions.map { Optional($0.id) }
        for vID in versionIDs {
            let pAfter = after.applied(vID)
            let pBefore = before.applied(vID)

            // Confirm every clip in this version retains its covers identically.
            for clip in pAfter.clips {
                if let orig = lineage[clip.id] ?? beforeClipsByID[clip.id] {
                    guard clip.covers == orig.covers else {
                        throw fail("Covers on clip '\(clip.name)' changed in version.")
                    }
                }
            }

            // Do not allow an edit to introduce > 16 simultaneous covers where none existed before.
            let beforeCrowded = pBefore.crowdedCovers()
            if beforeCrowded.isEmpty {
                let afterCrowded = pAfter.crowdedCovers()
                if let first = afterCrowded.first {
                    throw fail("Edit would put more than \(VideoCover.most) covers on screen at once on '\(first.clip.name)' at \(AssistantJSON.round3(first.at)) s.")
                }
            }
        }
    }

    /**
     * Checks whether undoing from [current] back to [target] would weaken covering in any way:
     * - Auto Cover switched off, narrowed, Detection lowered, Bare skin only turned on, or look changed;
     * - `coversShown` turned false in the main edit or any version where it is true now;
     * - any cover missing or changed on any clip or footage overlay present in both states (including covers Auto Cover
     *   added meanwhile via `learn`, since `VideoEditorModel.restore` does not merge covers back);
     * - any cover on a clip/overlay in [current] whose footage still appears in [target] (e.g. a split half that gained
     *   learned covers) missing from [target].
     *
     * Refuses with `.not_allowed` in plain words telling the user they can undo with ⌘Z.
     */
    static func verifyUndoCovers(current: VideoProject, target: VideoProject) throws {
        func refuse(_ why: String) -> AssistantError {
            AssistantError(
                code: .not_allowed,
                message: "Cannot undo with video_undo because \(why) The user can undo this step with ⌘Z in RawBoy Desktop."
            )
        }

        // 1. Auto Cover.
        if let curAuto = current.autoCover {
            guard let tgtAuto = target.autoCover else {
                throw refuse("going back would switch Auto Cover off.")
            }
            guard tgtAuto.search.parts.isSuperset(of: curAuto.search.parts) else {
                throw refuse("going back would narrow Auto Cover from '\(curAuto.search.rawValue)' to '\(tgtAuto.search.rawValue)'.")
            }
            guard VideoCoverDetection(tgtAuto.detection).level >= VideoCoverDetection(curAuto.detection).level else {
                throw refuse("going back would lower Auto Cover Detection from \(curAuto.detection)% to \(tgtAuto.detection)%.")
            }
            if tgtAuto.bareOnly && !curAuto.bareOnly {
                throw refuse("going back would switch Bare skin only on.")
            }
            if tgtAuto.look != curAuto.look {
                throw refuse("going back would change Auto Cover's look.")
            }
        }

        // 2. coversShown in main edit and every version.
        if current.coversShown && !target.coversShown {
            throw refuse("going back would switch covers off in the Main edit.")
        }
        let targetVersions = Dictionary(target.versions.map { ($0.id, $0) }) { first, _ in first }
        for curV in current.versions where curV.coversShown {
            if let tgtV = targetVersions[curV.id], !tgtV.coversShown {
                throw refuse("going back would switch covers off in version '\(curV.name)'.")
            }
        }

        // 3. Clips and footage overlays in both states.
        var curItems: [UUID: VideoClip] = [:]
        var tgtItems: [UUID: VideoClip] = [:]
        for c in current.clips { curItems[c.id] = c }
        for o in current.overlays where o.light == nil { curItems[o.clip.id] = o.clip }
        for c in target.clips { tgtItems[c.id] = c }
        for o in target.overlays where o.light == nil { tgtItems[o.clip.id] = o.clip }

        for (id, curClip) in curItems {
            if let tgtClip = tgtItems[id] {
                for cover in curClip.covers where !tgtClip.covers.contains(cover) {
                    throw refuse("going back would remove or change a cover on '\(curClip.name)'.")
                }
                if !curClip.covers.isEmpty, (tgtClip.turns != curClip.turns || tgtClip.flip != curClip.flip) {
                    throw refuse("going back would change the orientation of covered clip '\(curClip.name)'.")
                }
            } else if !curClip.covers.isEmpty {
                // Clip id isn't in target (e.g. a split half that gained covers via Auto Cover's `learn`): if its footage
                // still appears in target without those covers, refuse rather than uncover it.
                let overlapping = tgtItems.values.filter { tgt in
                    guard tgt.path == curClip.path else { return false }
                    if curClip.isPhoto || tgt.isPhoto { return true }
                    return min(curClip.sourceOut, tgt.sourceOut) - max(curClip.sourceIn, tgt.sourceIn) > 1e-4
                }
                for tgt in overlapping {
                    for cover in curClip.covers where !tgt.covers.contains(cover) {
                        throw refuse("going back would remove or change a cover on '\(curClip.name)'.")
                    }
                }
            }
        }
    }
}
