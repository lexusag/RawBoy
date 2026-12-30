import Darwin
import Foundation
import RawBoyEngine
import ViewerFiles
import enum RawBoyBrowseKit.Flag
import struct RawBoyBrowseKit.PhotoSidecar
import struct RawBoyBrowseKit.Rating
import enum RawBoyBrowseKit.XmpSidecar

/**
 * In-memory record of ratings written by `photo_rate` and the last `photo_rate` call's undo entries.
 *
 * Ownership: owned strictly by `@MainActor` (`AssistantHandler.photoRateState`).
 * Not persisted across restarts (after restart, previously written ratings count as the user's own).
 */
@MainActor
final class AssistantPhotoRateState {
    static let maxTrackedPhotos = 2_000

    struct UndoEntry: Equatable, Sendable {
        let requestedPath: String
        let canonicalPath: String
        let sidecarURL: URL
        let previousRating: Rating
        let previousWasClient: Bool
        let appliedRating: Rating
    }

    private var clientRatings: [String: Rating] = [:]
    private var order: [String] = []
    private(set) var lastBatch: [UndoEntry] = []

    func clientRating(for canonicalPath: String) -> Rating? {
        clientRatings[canonicalPath]
    }

    func recordClientRating(_ rating: Rating, for canonicalPath: String) {
        clientRatings[canonicalPath] = rating
        if let idx = order.firstIndex(of: canonicalPath) {
            order.remove(at: idx)
        }
        order.append(canonicalPath)
        while order.count > Self.maxTrackedPhotos {
            let oldest = order.removeFirst()
            clientRatings.removeValue(forKey: oldest)
        }
    }

    func removeClientRating(for canonicalPath: String) {
        clientRatings.removeValue(forKey: canonicalPath)
        order.removeAll { $0 == canonicalPath }
    }

    func setLastBatch(_ batch: [UndoEntry]) {
        lastBatch = batch
    }

    func takeLastBatch() -> [UndoEntry] {
        let batch = lastBatch
        lastBatch = []
        return batch
    }
}

/**
 * Pure/off-main sidecar validation, conflict detection, and atomic writing via RawBoy Viewer's
 * `XmpSidecar` and `Rating`. Never touches photo files and never deletes any file.
 */
enum AssistantPhotoRating {
    struct SidecarSnapshot: Equatable, Sendable {
        let url: URL
        let existed: Bool
        let bytes: Data?
        let text: String?
        let stamp: VideoFileStamp?
        let rating: Rating
    }

    enum SidecarProblem: LocalizedError, Equatable, Sendable {
        case onlineOnly
        case unreadable(String)
        case invalidSidecar
        case notAFile
        case changedInBetween
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .onlineOnly:
                return "Sidecar file is in the cloud and not downloaded on this Mac."
            case .unreadable(let msg):
                return "Could not read sidecar: \(msg)"
            case .invalidSidecar:
                return "Sidecar file could not be parsed as valid XMP."
            case .notAFile:
                return "Sidecar is a link or not a regular file; left untouched."
            case .changedInBetween:
                return "Sidecar changed between read and write; left untouched to avoid losing changes."
            case .writeFailed(let msg):
                return "Could not write sidecar: \(msg)"
            }
        }
    }

    /**
     * Checks that [text] is well-formed XML AND contains a writable `<rdf:Description` element that
     * `XmpSidecar.write` accepts without error.
     */
    nonisolated static func isValidSidecarXML(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8), !data.isEmpty else { return false }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return false }
        do {
            _ = try XmpSidecar.write(text, XmpSidecar.read(text))
            return true
        } catch {
            return false
        }
    }

    /** Computes the resulting `Rating` from [current] given optional [stars] and/or [flag]. */
    nonisolated static func nextRating(current: Rating, stars: Int?, flag: String?) -> Rating {
        var nextStars = current.stars
        var nextFlag = current.flag

        if let flag {
            switch flag {
            case "pick":
                nextFlag = .pick
            case "reject":
                nextFlag = .reject
                nextStars = 0
            case "none":
                nextFlag = nil
            default:
                break
            }
        }

        if let stars {
            nextStars = stars
            // In XMP, stars > 0 clears a reject flag (matches Rating.withStars & Lightroom).
            if stars > 0 && nextFlag == .reject {
                nextFlag = nil
            }
        }

        return Rating(stars: nextFlag == .reject ? 0 : nextStars, flag: nextFlag)
    }

    /** Reads [photoURL]'s sidecar snapshot via `PhotoSidecar` off `@MainActor`. */
    nonisolated static func readSidecarSnapshot(for photoURL: URL) throws -> SidecarSnapshot {
        let sidecarURL = PhotoSidecar(photo: photoURL).url
        return try readSidecarSnapshot(at: sidecarURL)
    }

    nonisolated static func readSidecarSnapshot(at sidecarURL: URL) throws -> SidecarSnapshot {
        let exists = AssistantPaths.entryExists(atPath: sidecarURL.path)
        guard exists else {
            return SidecarSnapshot(url: sidecarURL, existed: false, bytes: nil, text: nil, stamp: nil, rating: .none)
        }
        // Writing would put a file in place of a link.
        var st = Darwin.stat()
        guard Darwin.lstat(sidecarURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw SidecarProblem.notAFile
        }
        if CloudStatus.isOnlineOnly(sidecarURL) {
            throw SidecarProblem.onlineOnly
        }
        let stamp = VideoFileStamp.read(atPath: sidecarURL.path)
        let data: Data
        do {
            data = try Data(contentsOf: sidecarURL)
        } catch {
            throw SidecarProblem.unreadable(error.localizedDescription)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SidecarProblem.invalidSidecar
        }
        guard isValidSidecarXML(text) else {
            throw SidecarProblem.invalidSidecar
        }
        return SidecarSnapshot(
            url: sidecarURL,
            existed: true,
            bytes: data,
            text: text,
            stamp: stamp,
            rating: XmpSidecar.read(text)
        )
    }

    /**
     * Re-reads [snapshot.url] right before writing, fails with `.changedInBetween` if it appeared,
     * disappeared, or changed since [snapshot] was read, writes the new rating via `XmpSidecar.write`
     * into a hidden sibling temp file, and atomically `rename`s it into place.
     *
     * Returns `true` if the sidecar on disk was written, `false` if bytes were already identical.
     */
    @discardableResult
    nonisolated static func writeRatingIfUnchanged(
        snapshot: SidecarSnapshot,
        newRating: Rating
    ) throws -> Bool {
        let url = snapshot.url
        let existsNow = AssistantPaths.entryExists(atPath: url.path)
        if snapshot.existed != existsNow {
            throw SidecarProblem.changedInBetween
        }
        if existsNow {
            if CloudStatus.isOnlineOnly(url) {
                throw SidecarProblem.onlineOnly
            }
            let stampNow = VideoFileStamp.read(atPath: url.path)
            let dataNow: Data
            do {
                dataNow = try Data(contentsOf: url)
            } catch {
                throw SidecarProblem.unreadable(error.localizedDescription)
            }
            if dataNow != snapshot.bytes || stampNow != snapshot.stamp {
                throw SidecarProblem.changedInBetween
            }
        }

        let newText: String
        do {
            newText = try XmpSidecar.write(snapshot.text, newRating)
        } catch {
            throw SidecarProblem.invalidSidecar
        }
        if newText == snapshot.text {
            return false
        }

        let outData = Data(newText.utf8)
        let dir = url.deletingLastPathComponent()
        // Preserve existing mode when updating an existing sidecar, default 0644 for new ones.
        var mode: mode_t = 0o644
        var st = stat()
        if snapshot.existed, stat(url.path, &st) == 0 {
            mode = st.st_mode & 0o777
        }
        let tempURL = dir.appendingPathComponent(".rawboy-xmp-\(UUID().uuidString).tmp")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw SidecarProblem.writeFailed(String(cString: strerror(errno)))
        }
        var committed = false
        defer {
            Darwin.close(fd)
            if !committed { _ = Darwin.unlink(tempURL.path) }
        }
        guard AssistantWire.writeAll(fd: fd, data: outData) else {
            throw SidecarProblem.writeFailed(String(cString: strerror(errno)))
        }
        guard Darwin.rename(tempURL.path, url.path) == 0 else {
            throw SidecarProblem.writeFailed(String(cString: strerror(errno)))
        }
        committed = true
        return true
    }

    nonisolated static func flagString(_ flag: Flag?) -> String {
        switch flag {
        case .pick: "pick"
        case .reject: "reject"
        case nil: "none"
        }
    }
}

@MainActor
extension AssistantHandler {
    private struct ParsedRateRow: Sendable {
        let requestedPath: String
        let resolved: AssistantPaths.ResolvedPath
        let inBatch: Bool
        let stars: Int?
        let flag: String?
        let trackedClientRating: Rating?
    }

    private struct RateExecutionOutcome: Sendable {
        let requestedPath: String
        let canonicalPath: String
        let status: String // "rated", "unchanged", "skipped", "failed"
        let reason: String?
        let applied: Rating?
        let undoEntry: AssistantPhotoRateState.UndoEntry?
    }

    // MARK: - 3. photo_rate

    func handlePhotoRate(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photos", "replace_existing"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)

        let replaceExisting = try optionalPhotoBool(args, "replace_existing") ?? false
        guard let rawRows = args["photos"]?.arrayValue, !rawRows.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'photos' must be a non-empty array of rating objects.")
        }
        guard rawRows.count <= AssistantPhotoBatchSchema.maxRatePhotos else {
            throw AssistantError(
                code: .invalid,
                message: "At most \(AssistantPhotoBatchSchema.maxRatePhotos) photos may be rated per call (got \(rawRows.count))."
            )
        }

        // All-or-nothing strict validation + path approval BEFORE flushing or writing anything.
        let allowedRowKeys: Set<String> = ["path", "stars", "flag"]
        let batch = await autoBatchIndex(photoHost)
        var seenCanonical = Set<String>()
        var parsedRows: [ParsedRateRow] = []
        parsedRows.reserveCapacity(rawRows.count)

        for (idx, item) in rawRows.enumerated() {
            guard let obj = item.objectValue else {
                throw AssistantError(code: .invalid, message: "photos[\(idx)] must be a JSON object.")
            }
            for key in obj.keys.sorted() where !allowedRowKeys.contains(key) {
                throw AssistantError(
                    code: .invalid,
                    message: "photos[\(idx)]: unknown field '\(key)'.",
                    allowed: allowedRowKeys.sorted()
                )
            }
            guard let pathStr = obj["path"]?.stringValue, !pathStr.isEmpty else {
                throw AssistantError(code: .invalid, message: "photos[\(idx)]: missing non-empty string 'path'.")
            }

            var stars: Int?
            if let rawStars = obj["stars"], rawStars != .null {
                guard let s = rawStars.intValue, (0...5).contains(s) else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)]: 'stars' must be an integer from 0 to 5.")
                }
                stars = s
            }
            var flag: String?
            if let rawFlag = obj["flag"], rawFlag != .null {
                guard let f = rawFlag.stringValue, AssistantPhotoBatchSchema.flagValues.contains(f) else {
                    throw AssistantError(
                        code: .invalid,
                        message: "photos[\(idx)]: invalid 'flag'.",
                        allowed: AssistantPhotoBatchSchema.flagValues
                    )
                }
                flag = f
            }
            guard stars != nil || flag != nil else {
                throw AssistantError(code: .invalid, message: "photos[\(idx)]: must provide at least one of 'stars' or 'flag'.")
            }
            if flag == "reject", let stars, stars > 0 {
                throw AssistantError(code: .invalid, message: "photos[\(idx)]: a rejected photo cannot also have stars > 0.")
            }

            let (resolved, inBatch) = try resolveAllowedPhotoPath(pathStr, host: host, batch: batch)
            let dedupeKey = resolved.caseSensitive ? resolved.path : resolved.path.lowercased()
            guard seenCanonical.insert(dedupeKey).inserted else {
                throw AssistantError(code: .invalid, message: "photos[\(idx)]: duplicate photo path '\(pathStr)'.")
            }

            parsedRows.append(ParsedRateRow(
                requestedPath: pathStr,
                resolved: resolved,
                inBatch: inBatch,
                stars: stars,
                flag: flag,
                trackedClientRating: photoRateState.clientRating(for: resolved.path)
            ))
        }

        // Flush Browse's, Pro's and Auto's pending sidecar writes before reading/writing.
        photoHost.flushPendingSidecars()

        let work = VideoWork()
        let callToken = host.beginCall(
            label: "Claude: rating \(parsedRows.count) photo\(parsedRows.count == 1 ? "" : "s")",
            work: work
        )
        defer { host.endCall(callToken) }

        let approvals = host.approvals
        var outcomes: [RateExecutionOutcome] = []
        outcomes.reserveCapacity(parsedRows.count)
        var undoEntries: [AssistantPhotoRateState.UndoEntry] = []

        for row in parsedRows {
            // Check switch and Stop between photos in the loop.
            try checkStillAllowed(host: host, work: work)

            let outcome: RateExecutionOutcome = await Task.detached(priority: .userInitiated) {
                Self.rateOnePhotoOffMain(row: row, replaceExisting: replaceExisting, approvals: approvals)
            }.value

            outcomes.append(outcome)
            if let entry = outcome.undoEntry {
                photoRateState.recordClientRating(entry.appliedRating, for: entry.canonicalPath)
                undoEntries.append(entry)
                // At once, so that what was rated before a Stop can be taken back too.
                photoRateState.setLastBatch(undoEntries)
            }
        }

        var ratedCount = 0
        var unchangedCount = 0
        var skipped: [AssistantJSON] = []
        var failed: [AssistantJSON] = []

        for o in outcomes {
            switch o.status {
            case "rated":
                ratedCount += 1
            case "unchanged":
                unchangedCount += 1
            case "skipped":
                skipped.append(.object([
                    "path": .string(o.requestedPath),
                    "reason": .string(o.reason ?? "already rated by user"),
                ]))
            default:
                failed.append(.object([
                    "path": .string(o.requestedPath),
                    "error": .string(o.reason ?? "Could not write rating."),
                ]))
            }
        }

        var resp: [String: AssistantJSON] = [
            "rated": .int(ratedCount),
            "unchanged": .int(unchangedCount),
            "can_undo": .bool(!photoRateState.lastBatch.isEmpty),
        ]
        if !skipped.isEmpty {
            resp["skipped"] = .array(Array(skipped.prefix(Self.maxErrorListEntries)))
            if skipped.count > Self.maxErrorListEntries {
                resp["skipped_total"] = .int(skipped.count)
            }
        }
        if !failed.isEmpty {
            resp["failed"] = .array(Array(failed.prefix(Self.maxErrorListEntries)))
            if failed.count > Self.maxErrorListEntries {
                resp["failed_total"] = .int(failed.count)
            }
        }
        return .object(resp)
    }

    private nonisolated static func rateOnePhotoOffMain(
        row: ParsedRateRow,
        replaceExisting: Bool,
        approvals: AssistantFolderApprovals
    ) -> RateExecutionOutcome {
        if !row.inBatch && !approvals.isAllowedOffMain(row.resolved.path) {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "failed",
                reason: "Folder is no longer approved for Claude.",
                applied: nil,
                undoEntry: nil
            )
        }
        let photoURL = row.resolved.url
        if CloudStatus.isOnlineOnly(photoURL) {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "failed",
                reason: "Photo file is in the cloud and not downloaded on this Mac.",
                applied: nil,
                undoEntry: nil
            )
        }
        guard AssistantPaths.statEntry(atPath: row.resolved.path) == .regular else {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "failed",
                reason: "Photo file does not exist or is not a regular file.",
                applied: nil,
                undoEntry: nil
            )
        }

        let snapshot: AssistantPhotoRating.SidecarSnapshot
        do {
            snapshot = try AssistantPhotoRating.readSidecarSnapshot(for: photoURL)
        } catch {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "failed",
                reason: error.localizedDescription,
                applied: nil,
                undoEntry: nil
            )
        }

        let current = snapshot.rating
        let previousWasClient = (row.trackedClientRating != nil && row.trackedClientRating == current)
        // A rating may also be in the photo's other sidecar (darktable's NAME.EXT.xmp beside NAME.xmp).
        let ratedElsewhere = !current.isRated && otherSidecarIsRated(photoURL: photoURL, written: snapshot.url)
        if (current.isRated && !previousWasClient || ratedElsewhere) && !replaceExisting {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "skipped",
                reason: "Photo already has a rating or flag set by the user (pass replace_existing: true only if the user asked to change it).",
                applied: nil,
                undoEntry: nil
            )
        }

        let target = AssistantPhotoRating.nextRating(current: current, stars: row.stars, flag: row.flag)
        if target == current {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "unchanged",
                reason: nil,
                applied: target,
                undoEntry: nil
            )
        }

        do {
            let wrote = try AssistantPhotoRating.writeRatingIfUnchanged(snapshot: snapshot, newRating: target)
            if !wrote {
                return RateExecutionOutcome(
                    requestedPath: row.requestedPath,
                    canonicalPath: row.resolved.path,
                    status: "unchanged",
                    reason: nil,
                    applied: target,
                    undoEntry: nil
                )
            }
            let entry = AssistantPhotoRateState.UndoEntry(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                sidecarURL: snapshot.url,
                previousRating: current,
                previousWasClient: previousWasClient,
                appliedRating: target
            )
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "rated",
                reason: nil,
                applied: target,
                undoEntry: entry
            )
        } catch {
            return RateExecutionOutcome(
                requestedPath: row.requestedPath,
                canonicalPath: row.resolved.path,
                status: "failed",
                reason: error.localizedDescription,
                applied: nil,
                undoEntry: nil
            )
        }
    }

    /** An unreadable sidecar counts as rated: better to leave a photo out than to rate over its owner. */
    private nonisolated static func otherSidecarIsRated(photoURL: URL, written: URL) -> Bool {
        let other = photoURL.deletingLastPathComponent().appendingPathComponent(photoURL.lastPathComponent + ".xmp")
        guard other.lastPathComponent.caseInsensitiveCompare(written.lastPathComponent) != .orderedSame,
              AssistantPaths.entryExists(atPath: other.path) else { return false }
        guard !CloudStatus.isOnlineOnly(other), let text = try? String(contentsOf: other, encoding: .utf8) else { return true }
        return XmpSidecar.read(text).isRated
    }

    // MARK: - photo_rate_undo

    func handlePhotoRateUndo(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: [])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)

        let batch = photoRateState.lastBatch
        guard !batch.isEmpty else {
            throw AssistantError(code: .not_allowed, message: "There is no recent Claude rating call to undo.")
        }

        // Flush Browse's, Pro's and Auto's pending sidecar writes first.
        photoHost.flushPendingSidecars()

        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: undoing photo ratings", work: work)
        defer { host.endCall(callToken) }

        let approvals = host.approvals
        let rawBatchPaths = batchCanonicalPathStrings(photoHost: photoHost)
        let batchPaths: AssistantPaths.ProjectFiles = await Task.detached(priority: .userInitiated) {
            AssistantPaths.ProjectFiles(rawBatchPaths)
        }.value

        var undonePaths: [String] = []
        var skipped: [AssistantJSON] = []
        var failed: [AssistantJSON] = []

        // Taken at once, so that a second undo can't run over the same photos; what a Stop or a failure leaves goes back.
        _ = photoRateState.takeLastBatch()
        var remaining = batch
        defer {
            if !remaining.isEmpty, photoRateState.lastBatch.isEmpty { photoRateState.setLastBatch(remaining) }
        }

        for entry in batch {
            try checkStillAllowed(host: host, work: work)

            let outcome: (status: String, reason: String?) = await Task.detached(priority: .userInitiated) {
                let allowed = approvals.isAllowedOffMain(entry.canonicalPath) || batchPaths.contains(entry.canonicalPath)
                guard allowed else {
                    return ("failed", "Folder is no longer approved for Claude.")
                }
                let snapshot: AssistantPhotoRating.SidecarSnapshot
                do {
                    snapshot = try AssistantPhotoRating.readSidecarSnapshot(at: entry.sidecarURL)
                } catch {
                    return ("failed", error.localizedDescription)
                }
                guard snapshot.rating == entry.appliedRating else {
                    return ("skipped", "Rating or flag was changed since Claude set it; left untouched.")
                }
                do {
                    _ = try AssistantPhotoRating.writeRatingIfUnchanged(snapshot: snapshot, newRating: entry.previousRating)
                    return ("undone", nil)
                } catch {
                    return ("failed", error.localizedDescription)
                }
            }.value

            switch outcome.status {
            case "undone":
                remaining.removeAll { $0 == entry }
                undonePaths.append(entry.requestedPath)
                if entry.previousWasClient {
                    photoRateState.recordClientRating(entry.previousRating, for: entry.canonicalPath)
                } else {
                    photoRateState.removeClientRating(for: entry.canonicalPath)
                }
            case "skipped":
                remaining.removeAll { $0 == entry }
                photoRateState.removeClientRating(for: entry.canonicalPath)
                skipped.append(.object([
                    "path": .string(entry.requestedPath),
                    "reason": .string(outcome.reason ?? "changed since Claude set it"),
                ]))
            default:
                failed.append(.object([
                    "path": .string(entry.requestedPath),
                    "error": .string(outcome.reason ?? "Could not undo rating."),
                ]))
            }
        }

        var resp: [String: AssistantJSON] = [
            "undone": .int(undonePaths.count),
        ]
        if !skipped.isEmpty {
            resp["skipped"] = .array(Array(skipped.prefix(Self.maxErrorListEntries)))
            if skipped.count > Self.maxErrorListEntries {
                resp["skipped_total"] = .int(skipped.count)
            }
        }
        if !failed.isEmpty {
            resp["failed"] = .array(Array(failed.prefix(Self.maxErrorListEntries)))
            if failed.count > Self.maxErrorListEntries {
                resp["failed_total"] = .int(failed.count)
            }
        }
        return .object(resp)
    }
}
