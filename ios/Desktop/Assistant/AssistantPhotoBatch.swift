import CoreGraphics
import Foundation
import RawBoyEngine
import UniformTypeIdentifiers
import ViewerFiles
import enum RawBoyBrowseKit.PhotoFileType

/**
 * Pure Auto batch safety checks, adjustment parsing/serialization, and user-initiated Auto
 * OK-for-Claude batch marking helpers (shared by `AssistantBridge` and unit tests).
 */
enum AssistantPhotoBatch {
    struct AutoAdjustPatch: Equatable, Sendable {
        var brightness: Float?
        var contrast: Float?
        var lumaContrast: Float?
        var warmth: Float?
        var tint: Float?
        var saturation: Float?
        var grain: Float?
        var denoise: Float?
        var aiDenoise: Float?

        var isEmpty: Bool {
            brightness == nil && contrast == nil && lumaContrast == nil
                && warmth == nil && tint == nil && saturation == nil
                && grain == nil && denoise == nil && aiDenoise == nil
        }

        func apply(to adjust: inout Adjustments) {
            if let v = brightness { adjust.brightness = v }
            if let v = contrast { adjust.contrast = v }
            if let v = lumaContrast { adjust.lumaContrast = v }
            if let v = warmth { adjust.warmth = v }
            if let v = tint { adjust.tint = v }
            if let v = saturation { adjust.saturation = v }
            if let v = grain { adjust.grain = v }
            if let v = denoise { adjust.denoise = v }
            if let v = aiDenoise { adjust.aiDenoise = v }
        }
    }

    /**
     * Pure safety guard for `photo_batch_edit`: verifies that every protected field in
     * `AssistantPhotoEdits.verifyProtectedUnchanged` (Censor, healing, blemish/bump removal, masks,
     * portrait/face/skin retouch, leaks, film leaks, flares, light effects, imprint, depth blur,
     * disabled sections, perspective, scale, and any future unclassified field) AND every geometry
     * field (crop, rotation, flips, straighten) are identical between [before] and [after].
     *
     * Returns the sorted list of violated field names (empty when safe).
     */
    static func protectedDifferences(before: DevelopParams, after: DevelopParams) -> [String] {
        var violated: [String] = []
        do {
            try AssistantPhotoEdits.verifyProtectedUnchanged(
                before: before,
                after: after,
                allowPerspectiveTransform: false
            )
        } catch let err as AssistantError {
            // Extract field names from the error message if present, or fall back to checking explicitly below.
            if let open = err.message.lastIndex(of: "("), let close = err.message.lastIndex(of: ")"), open < close {
                let inner = err.message[err.message.index(after: open)..<close]
                violated.append(contentsOf: inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            } else {
                violated.append("protected")
            }
        } catch {
            violated.append("protected")
        }

        if before.crop != after.crop { violated.append("crop") }
        if PhotoClaudeCheck.normalizedTurns(before.rotation) != PhotoClaudeCheck.normalizedTurns(after.rotation) {
            violated.append("rotation")
        }
        if before.flipHorizontal != after.flipHorizontal { violated.append("flipHorizontal") }
        if before.flipVertical != after.flipVertical { violated.append("flipVertical") }
        if before.straighten != after.straighten { violated.append("straighten") }
        return Array(Set(violated)).sorted()
    }

    static func verifyBatchProtectedUnchanged(before: DevelopParams, after: DevelopParams) throws {
        let diff = protectedDifferences(before: before, after: after)
        if !diff.isEmpty {
            throw AssistantError(
                code: .not_allowed,
                message: "Refused: protected photo fields cannot be changed by photo_batch_edit (\(diff.joined(separator: ", ")))."
            )
        }
    }

    /** Strictly parses `photo_batch_edit`'s `adjust` object against Auto's own slider range constants (never Retouch). */
    static func parseAutoAdjust(_ raw: AssistantJSON) throws -> AutoAdjustPatch {
        guard let obj = raw.objectValue, !obj.isEmpty else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'adjust' must be a non-empty object of Auto slider adjustments.",
                allowed: AssistantPhotoBatchSchema.autoAdjustNames
            )
        }
        var patch = AutoAdjustPatch()
        for key in obj.keys.sorted() {
            guard let spec = AssistantPhotoBatchSchema.autoAdjustByName[key] else {
                throw AssistantError(
                    code: .invalid,
                    message: "Adjustment '\(key)' is not allowed in photo_batch_edit.",
                    allowed: AssistantPhotoBatchSchema.autoAdjustNames
                )
            }
            guard let val = obj[key]?.doubleValue, val.isFinite else {
                throw AssistantError(code: .invalid, message: "adjust.\(key) must be a finite number.")
            }
            guard val >= spec.min && val <= spec.max else {
                throw AssistantError(
                    code: .invalid,
                    message: "adjust.\(key) (\(val)) is outside allowed range \(spec.min)...\(spec.max)."
                )
            }
            let f = Float(val)
            switch key {
            case "brightness": patch.brightness = f
            case "contrast": patch.contrast = f
            case "luma_contrast": patch.lumaContrast = f
            case "warmth": patch.warmth = f
            case "tint": patch.tint = f
            case "saturation": patch.saturation = f
            case "grain": patch.grain = f
            case "denoise": patch.denoise = f
            case "ai_denoise": patch.aiDenoise = f
            default: break
            }
        }
        return patch
    }

    /** Compact dictionary of non-default adjustments for `photo_batch` rows (nil when all are at default). */
    static func changedAdjustmentsJSON(_ a: Adjustments) -> AssistantJSON? {
        var obj: [String: AssistantJSON] = [:]
        if a.brightness != 0 { obj["brightness"] = .double(AssistantJSON.round3(Double(a.brightness))) }
        if a.contrast != 0 { obj["contrast"] = .double(AssistantJSON.round3(Double(a.contrast))) }
        if a.lumaContrast != 0 { obj["luma_contrast"] = .double(AssistantJSON.round3(Double(a.lumaContrast))) }
        if a.warmth != 0 { obj["warmth"] = .double(AssistantJSON.round3(Double(a.warmth))) }
        if a.tint != 0 { obj["tint"] = .double(AssistantJSON.round3(Double(a.tint))) }
        if a.saturation != 0 { obj["saturation"] = .double(AssistantJSON.round3(Double(a.saturation))) }
        if a.grain != 0 { obj["grain"] = .double(AssistantJSON.round3(Double(a.grain))) }
        if a.denoise != 0 { obj["denoise"] = .double(AssistantJSON.round3(Double(a.denoise))) }
        if a.aiDenoise != 0 { obj["ai_denoise"] = .double(AssistantJSON.round3(Double(a.aiDenoise))) }
        if a.retouch != 0 { obj["retouch"] = .double(AssistantJSON.round3(Double(a.retouch))) }
        let rot = PhotoClaudeCheck.normalizedTurns(a.rotation)
        if rot != 0 { obj["rotation"] = .int(rot) }
        if a.straighten != 0 { obj["straighten"] = .double(AssistantJSON.round3(Double(a.straighten))) }
        if let c = a.crop, !c.isFull {
            obj["crop"] = .array([
                .double(AssistantJSON.round3(Double(c.left))),
                .double(AssistantJSON.round3(Double(c.top))),
                .double(AssistantJSON.round3(Double(c.right))),
                .double(AssistantJSON.round3(Double(c.bottom))),
            ])
        }
        return obj.isEmpty ? nil : .object(obj)
    }

    /** Strictly looks up a Looks-mode look by exact id (never falls back silently). */
    static func exactLook(id: String) -> Look? {
        Looks.all.first { $0.id == id }
    }

    /** Strictly looks up a Film-mode look by exact id (never falls back silently). */
    static func exactFilmLook(id: String) -> Look? {
        FilmLooks.all.first { $0.id == id }
    }

    // MARK: - User-initiated Auto "OK for Claude" batch toggle (off-main)

    struct AutoMarkCandidate: Sendable {
        let id: String
        let url: URL
        let name: String
        let params: DevelopParams
        let defaults: DevelopParams
        let analyzedStamp: VideoFileStamp?
    }

    struct AutoMarkToggleResult: Equatable, Sendable {
        enum Action: Equatable, Sendable { case marked, revoked }
        let action: Action
        let changedCount: Int
        let changedFileNames: [String]
        let missingFileNames: [String]
        let failedNames: [String]
    }

    /**
     * Marks all [candidates] OK for Claude, OR takes all their marks back if EVERY candidate already
     * has a valid mark on [macID]. Refuses to mark any photo whose file changed since it was analysed
     * (`analyzedStamp != currentStamp`) or is missing/online-only. Must run off `@MainActor`.
     */
    nonisolated static func toggleAutoMarks(
        _ candidates: [AutoMarkCandidate],
        store: PhotoClaudeCheckStore,
        macID: String
    ) -> AutoMarkToggleResult {
        guard !candidates.isEmpty else {
            return AutoMarkToggleResult(action: .marked, changedCount: 0, changedFileNames: [], missingFileNames: [], failedNames: [])
        }
        let stamps: [VideoFileStamp?] = candidates.map { c in
            guard !CloudStatus.isOnlineOnly(c.url) else { return nil }
            return VideoFileStamp.read(atPath: c.url.path)
        }
        let allCurrentlyMarked = zip(candidates, stamps).allSatisfy { c, stamp in
            store.isValid(
                url: c.url, params: c.params, defaults: c.defaults,
                lensfunLabel: nil, stamp: stamp, macID: macID
            )
        }

        if allCurrentlyMarked {
            var revoked = 0
            var failed: [String] = []
            for c in candidates {
                do {
                    if try store.revoke(url: c.url, macID: macID) {
                        revoked += 1
                    }
                } catch {
                    failed.append(c.name)
                }
            }
            return AutoMarkToggleResult(
                action: .revoked,
                changedCount: revoked,
                changedFileNames: [],
                missingFileNames: [],
                failedNames: failed
            )
        }

        var marked = 0
        var changedFiles: [String] = []
        var missingFiles: [String] = []
        var failed: [String] = []
        for (c, stamp) in zip(candidates, stamps) {
            guard let stamp else {
                missingFiles.append(c.name)
                continue
            }
            guard let analyzed = c.analyzedStamp, analyzed == stamp else {
                changedFiles.append(c.name)
                continue
            }
            let check = PhotoClaudeCheck.make(
                url: c.url,
                params: c.params,
                defaults: c.defaults,
                lensfunLabel: nil,
                stamp: stamp,
                macID: macID
            )
            do {
                try store.set(check)
                marked += 1
            } catch {
                failed.append(c.name)
            }
        }
        return AutoMarkToggleResult(
            action: .marked,
            changedCount: marked,
            changedFileNames: changedFiles,
            missingFileNames: missingFiles,
            failedNames: failed
        )
    }

    nonisolated static func statusString(_ status: PhotoStatus) -> String {
        switch status {
        case .queued: "queued"
        case .analyzing: "analyzing"
        case .ready: "ready"
        case .failed: "failed"
        case .exporting: "exporting"
        case .exported: "exported"
        }
    }
}

@MainActor
extension AssistantHandler {
    private func requireAutoBatch(_ photoHost: AssistantPhotoHosting) throws -> AutoViewModel {
        guard let auto = photoHost.autoBatch else {
            throw AssistantError(code: .unavailable, message: "RawBoy Auto batch is unavailable in this host.")
        }
        return auto
    }

    // MARK: - 5a. photo_batch

    private struct BatchRowSnapshot: Sendable {
        let id: String
        let url: URL
        let status: String
        let mode: String
        let lookID: String
        let strength: Float
        let adjust: Adjustments
        let hasProEdits: Bool
        let params: DevelopParams?
        let defaults: DevelopParams?
    }

    func handlePhotoBatch(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["offset", "limit", "include_looks"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let auto = try requireAutoBatch(photoHost)

        let offset = try optionalPhotoInt(args, "offset") ?? 0
        guard offset >= 0 else {
            throw AssistantError(code: .invalid, message: "Argument 'offset' must be >= 0.")
        }
        let limit = try optionalPhotoInt(args, "limit") ?? AssistantPhotoBatchSchema.maxBatchPageLimit
        guard limit >= 1 && limit <= AssistantPhotoBatchSchema.maxBatchPageLimit else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'limit' must be between 1 and \(AssistantPhotoBatchSchema.maxBatchPageLimit)."
            )
        }
        let includeLooks = try optionalPhotoBool(args, "include_looks") ?? false

        let total = auto.photos.count
        let start = min(offset, total)
        let end = min(start + limit, total)
        let slice: [BatchRowSnapshot] = auto.photos[start..<end].map { p in
            BatchRowSnapshot(
                id: p.id,
                url: p.url,
                status: AssistantPhotoBatch.statusString(p.status),
                mode: p.mode == .film ? "film" : "looks",
                lookID: p.activeLook.id,
                strength: p.strength,
                adjust: p.adjust,
                hasProEdits: p.edits != nil,
                params: p.params,
                defaults: p.analysis?.defaults
            )
        }

        let checks = photoHost.photoChecks
        let macID = photoHost.photoMacID
        let validIDs: Set<String> = await Task.detached(priority: .userInitiated) {
            let checkable = slice.compactMap { row -> (id: String, url: URL, params: DevelopParams, defaults: DevelopParams, lensfunLabel: String?)? in
                guard let params = row.params, let defaults = row.defaults else { return nil }
                return (row.id, row.url, params, defaults, nil)
            }
            return checks.validIDs(for: checkable, macID: macID)
        }.value

        let rows: [AssistantJSON] = slice.map { r in
            .array([
                .string(r.url.path),
                .string(r.status),
                .string(r.mode),
                .string(r.lookID),
                .double(AssistantJSON.round3(Double(r.strength))),
                AssistantPhotoBatch.changedAdjustmentsJSON(r.adjust) ?? .null,
                .bool(r.hasProEdits),
                .bool(validIDs.contains(r.id)),
            ])
        }

        var resp: [String: AssistantJSON] = [
            "total": .int(total),
            "offset": .int(start),
            "limit": .int(limit),
            "exporting": .bool(auto.export != nil),
            "columns": .array([
                .string("path"),
                .string("status"),
                .string("mode"),
                .string("look"),
                .string("strength"),
                .string("adjust"),
                .string("has_pro_edits"),
                .string("ok_for_claude"),
            ]),
            "photos": .array(rows),
        ]
        if end < total {
            resp["next_offset"] = .int(end)
        }
        if includeLooks {
            resp["looks"] = .array(Looks.all.map { look in
                .object([
                    "id": .string(look.id),
                    "name": .string(look.name),
                    "group": .string(look.group.label),
                ])
            })
            resp["film_looks"] = .array(FilmLooks.all.map { look in
                .object([
                    "id": .string(look.id),
                    "name": .string(look.name),
                    "group": .string(FilmLooks.group(look).label),
                ])
            })
        }
        return .object(resp)
    }

    // MARK: - 5b. photo_batch_add

    func handlePhotoBatchAdd(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photos", "folder", "as"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let auto = try requireAutoBatch(photoHost)

        let rawAs = try requiredPhotoString(args, "as")
        guard let importMode = ImportMode(rawValue: rawAs) else {
            throw AssistantError(
                code: .invalid,
                message: "Invalid 'as' value '\(rawAs)'.",
                allowed: AssistantPhotoBatchSchema.importModes
            )
        }

        let hasPhotos = args["photos"] != nil && args["photos"] != .null
        let hasFolder = args["folder"] != nil && args["folder"] != .null
        guard hasPhotos != hasFolder else {
            throw AssistantError(code: .invalid, message: "Pass exactly one of 'photos' or 'folder'.")
        }

        guard auto.export == nil else {
            throw AssistantError(code: .app_busy, message: "Auto is currently exporting; wait until it finishes before adding photos.")
        }

        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: adding photos to Auto batch", work: work)
        defer { host.endCall(callToken) }

        let existingRawPaths = auto.photos.map(\.url.path)
        var toAdd: [URL] = []
        var alreadyInBatch: [String] = []
        var skippedOnlineOnly: [String] = []
        var failed: [AssistantJSON] = []

        if hasFolder {
            let rawFolder = try requiredPhotoString(args, "folder")
            let folderResolved = try resolveAndApproveExportFolder(rawFolder, host: host)
            let approvals = host.approvals
            let maxCount = AssistantPhotoBatchSchema.maxBatchAddPhotos

            let collected: (files: [URL], onlineOnly: [String], existing: [String]) = try await Task.detached(priority: .userInitiated) {
                try work.check()
                guard AssistantPaths.statEntry(atPath: folderResolved.path) == .directory else {
                    throw AssistantError(code: .not_found, message: "Folder does not exist or is not a folder.")
                }
                let known = AssistantPaths.ProjectFiles(existingRawPaths)
                let fm = FileManager.default
                let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .ubiquitousItemDownloadingStatusKey]
                var stack = [folderResolved.url]
                var found: [URL] = []
                var online: [String] = []
                var dup: [String] = []

                while let dir = stack.popLast() {
                    try work.check()
                    guard approvals.isAllowedOffMain(folderResolved.path) else {
                        throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                    }
                    let children = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
                    var subdirs: [URL] = []
                    for child in children.sorted(by: { $0.path < $1.path }) {
                        try work.check()
                        let vals = try? child.resourceValues(forKeys: Set(keys))
                        if vals?.isHidden == true || vals?.isPackage == true { continue }
                        if vals?.isSymbolicLink == true {
                            guard let r = try? AssistantPaths.resolve(child.path),
                                  AssistantPaths.isWithin(r, folder: folderResolved),
                                  AssistantPaths.statEntry(atPath: r.path) == .regular
                            else { continue }
                            guard Self.isAutoImportablePhotoFile(r.url) else { continue }
                            if CloudStatus.isOnlineOnly(r.url) {
                                online.append(r.path)
                            } else if known.contains(r) {
                                dup.append(r.path)
                            } else {
                                found.append(r.url)
                            }
                        } else if vals?.isDirectory == true {
                            if child.lastPathComponent != FolderScanner.binFolderName {
                                subdirs.append(child)
                            }
                        } else if vals?.isRegularFile == true {
                            guard Self.isAutoImportablePhotoFile(child) else { continue }
                            let r = (try? AssistantPaths.resolve(child.path))
                            let pathStr = r?.path ?? child.path
                            if CloudStatus.isOnlineOnly(child, values: vals) {
                                online.append(pathStr)
                            } else if known.contains(pathStr) {
                                dup.append(pathStr)
                            } else {
                                found.append(r?.url ?? child)
                            }
                        }
                    }
                    for sub in subdirs.reversed() { stack.append(sub) }
                }

                let totalCandidateCount = found.count + dup.count
                if totalCandidateCount > maxCount {
                    throw AssistantError(
                        code: .invalid,
                        message: "Folder contains \(totalCandidateCount) photos, exceeding the limit of \(maxCount) per call; pass smaller slices via 'photos'."
                    )
                }
                return (found, online, dup)
            }.value

            toAdd = collected.files
            alreadyInBatch = collected.existing
            skippedOnlineOnly = collected.onlineOnly
        } else {
            guard let rawPhotos = args["photos"]?.arrayValue, !rawPhotos.isEmpty else {
                throw AssistantError(code: .invalid, message: "Argument 'photos' must be a non-empty array of absolute file paths.")
            }
            guard rawPhotos.count <= AssistantPhotoBatchSchema.maxBatchAddPhotos else {
                throw AssistantError(
                    code: .invalid,
                    message: "At most \(AssistantPhotoBatchSchema.maxBatchAddPhotos) photos may be added per call (got \(rawPhotos.count))."
                )
            }

            let batch = await autoBatchIndex(photoHost)
            var resolvedInputs: [(requested: String, resolved: AssistantPaths.ResolvedPath, inBatch: Bool)] = []
            resolvedInputs.reserveCapacity(rawPhotos.count)
            for (idx, item) in rawPhotos.enumerated() {
                guard let pathStr = item.stringValue, !pathStr.isEmpty else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)] must be a non-empty file path string.")
                }
                let (resolved, inBatch) = try resolveAllowedPhotoPath(pathStr, host: host, batch: batch)
                resolvedInputs.append((pathStr, resolved, inBatch))
            }

            let checked = await Task.detached(priority: .userInitiated) {
                let known = AssistantPaths.ProjectFiles(existingRawPaths)
                var seen = Set<String>()
                var addList: [URL] = []
                var existing: [String] = []
                var online: [String] = []
                var bad: [(String, String)] = []

                for item in resolvedInputs {
                    let key = item.resolved.caseSensitive ? item.resolved.path : item.resolved.path.lowercased()
                    if item.inBatch || known.contains(item.resolved) {
                        if seen.insert(key).inserted { existing.append(item.requested) }
                        continue
                    }
                    guard seen.insert(key).inserted else { continue }
                    if CloudStatus.isOnlineOnly(item.resolved.url) {
                        online.append(item.requested)
                        continue
                    }
                    guard AssistantPaths.statEntry(atPath: item.resolved.path) == .regular else {
                        bad.append((item.requested, "Photo file does not exist or is not a regular file."))
                        continue
                    }
                    guard Self.isAutoImportablePhotoFile(item.resolved.url) else {
                        bad.append((item.requested, "Not a supported RAW, HEIC, JPEG, PNG or TIFF photo file."))
                        continue
                    }
                    addList.append(item.resolved.url)
                }
                return (addList, existing, online, bad)
            }.value

            toAdd = checked.0
            alreadyInBatch = checked.1
            skippedOnlineOnly = checked.2
            failed = checked.3.map { .object(["path": .string($0.0), "error": .string($0.1)]) }
        }

        try checkStillAllowed(host: host, work: work)
        guard auto.export == nil else {
            throw AssistantError(code: .app_busy, message: "Auto started exporting; try again when it finishes.")
        }

        let addedURLs: [URL]
        if toAdd.isEmpty {
            addedURLs = []
        } else {
            addedURLs = await photoHost.addPhotosToAutoWithoutSwitching(toAdd, as: importMode)
        }

        var resp: [String: AssistantJSON] = [
            "added": .int(addedURLs.count),
            "as": .string(rawAs),
            "batch_total": .int(auto.photos.count),
        ]
        if !alreadyInBatch.isEmpty {
            resp["already_in_batch"] = .int(alreadyInBatch.count)
        }
        if !skippedOnlineOnly.isEmpty {
            resp["skipped_online_only"] = .array(skippedOnlineOnly.prefix(Self.maxErrorListEntries).map { .string($0) })
            if skippedOnlineOnly.count > Self.maxErrorListEntries {
                resp["skipped_online_only_total"] = .int(skippedOnlineOnly.count)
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

    private nonisolated static func isAutoImportablePhotoFile(_ url: URL) -> Bool {
        guard let t = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return photoFileTypes.contains { $0 != .data && t.conforms(to: $0) }
    }

    // MARK: - 5c. photo_batch_edit

    func handlePhotoBatchEdit(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photos", "all", "look", "film_look", "strength", "adjust", "label"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let auto = try requireAutoBatch(photoHost)

        let rawLabel = try requiredPhotoString(args, "label")
        let cleanLabel = AssistantSanitize.cleanSingleLine(rawLabel)
        guard !cleanLabel.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'label' must not be empty.")
        }
        guard cleanLabel.count <= AssistantPhotoSchema.maxLabelLength else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'label' must be at most \(AssistantPhotoSchema.maxLabelLength) characters."
            )
        }

        let hasPhotos = args["photos"] != nil && args["photos"] != .null
        let hasAll = args["all"] != nil && args["all"] != .null
        guard hasPhotos != hasAll else {
            throw AssistantError(code: .invalid, message: "Pass exactly one of 'photos' or 'all': true.")
        }
        if hasAll {
            guard args["all"]?.boolValue == true else {
                throw AssistantError(code: .invalid, message: "Argument 'all' must be true (or omit it and pass 'photos').")
            }
        }

        let lookID = try optionalPhotoString(args, "look")
        let filmLookID = try optionalPhotoString(args, "film_look")
        if lookID != nil && filmLookID != nil {
            throw AssistantError(code: .invalid, message: "Pass at most one of 'look' or 'film_look', not both.")
        }

        let parsedLook: Look?
        if let lookID {
            guard let found = AssistantPhotoBatch.exactLook(id: lookID) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Unknown Auto look '\(lookID)'.",
                    allowed: Looks.all.map(\.id)
                )
            }
            parsedLook = found
        } else {
            parsedLook = nil
        }

        let parsedFilmLook: Look?
        if let filmLookID {
            guard let found = AssistantPhotoBatch.exactFilmLook(id: filmLookID) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Unknown Auto film look '\(filmLookID)'.",
                    allowed: FilmLooks.all.map(\.id)
                )
            }
            parsedFilmLook = found
        } else {
            parsedFilmLook = nil
        }

        var parsedStrength: Float?
        if let rawStrength = args["strength"], rawStrength != .null {
            guard let v = rawStrength.doubleValue, v.isFinite else {
                throw AssistantError(code: .invalid, message: "Argument 'strength' must be a finite number.")
            }
            guard v >= AssistantPhotoBatchSchema.strengthMin && v <= AssistantPhotoBatchSchema.strengthMax else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'strength' (\(v)) is outside allowed range \(AssistantPhotoBatchSchema.strengthMin)...\(AssistantPhotoBatchSchema.strengthMax)."
                )
            }
            parsedStrength = Float(v)
        }

        var parsedAdjust: AssistantPhotoBatch.AutoAdjustPatch?
        if let rawAdjust = args["adjust"], rawAdjust != .null {
            parsedAdjust = try AssistantPhotoBatch.parseAutoAdjust(rawAdjust)
        }

        guard parsedLook != nil || parsedFilmLook != nil || parsedStrength != nil || (parsedAdjust?.isEmpty == false) else {
            throw AssistantError(code: .invalid, message: "Provide at least one of 'look', 'film_look', 'strength' or 'adjust'.")
        }

        guard auto.export == nil else {
            throw AssistantError(code: .app_busy, message: "Auto is currently exporting; wait until it finishes before editing.")
        }

        // Resolve target list (all-or-nothing argument/approval validation first).
        let targetIDs: [(requested: String, id: String?)]
        if hasAll {
            targetIDs = auto.photos.map { ($0.url.path, $0.id) }
        } else {
            guard let rawPhotos = args["photos"]?.arrayValue, !rawPhotos.isEmpty else {
                throw AssistantError(code: .invalid, message: "Argument 'photos' must be a non-empty array of absolute file paths.")
            }
            guard rawPhotos.count <= AssistantPhotoBatchSchema.maxBatchEditPhotos else {
                throw AssistantError(
                    code: .invalid,
                    message: "At most \(AssistantPhotoBatchSchema.maxBatchEditPhotos) photos may be edited per call (got \(rawPhotos.count))."
                )
            }

            let batch = await autoBatchIndex(photoHost)
            var seen = Set<String>()
            var resolvedList: [(requested: String, resolved: AssistantPaths.ResolvedPath)] = []
            resolvedList.reserveCapacity(rawPhotos.count)
            for (idx, item) in rawPhotos.enumerated() {
                guard let pathStr = item.stringValue, !pathStr.isEmpty else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)] must be a non-empty file path string.")
                }
                let (resolved, _) = try resolveAllowedPhotoPath(pathStr, host: host, batch: batch)
                let key = resolved.caseSensitive ? resolved.path : resolved.path.lowercased()
                guard seen.insert(key).inserted else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)]: duplicate photo path '\(pathStr)'.")
                }
                resolvedList.append((pathStr, resolved))
            }

            targetIDs = resolvedList.map { ($0.requested, batch.id(for: $0.resolved)) }
        }

        let work = VideoWork()
        let displayLabel = "Claude: \(cleanLabel)"
        let callToken = host.beginCall(label: displayLabel, work: work)
        defer { host.endCall(callToken) }

        var editedCount = 0
        var unchangedCount = 0
        var proEditsKept: [String] = []
        var presetsReplaced = 0
        var skipped: [AssistantJSON] = []
        let wantsLookChange = (parsedLook != nil || parsedFilmLook != nil || parsedStrength != nil)

        for (index, target) in targetIDs.enumerated() {
            // Check switch, Stop and Auto export state between photos in the loop.
            try checkStillAllowed(host: host, work: work)
            guard auto.export == nil else {
                throw AssistantError(code: .app_busy, message: "Auto started exporting; stopped editing remaining photos.")
            }

            guard let id = target.id, let photo = auto.photo(id) else {
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Photo is not in Auto's batch."),
                ]))
                continue
            }

            switch photo.status {
            case .queued, .analyzing:
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Photo is not analysed yet."),
                ]))
                continue
            case .exporting:
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Photo is currently exporting."),
                ]))
                continue
            case .failed:
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Photo failed analysis: \(photo.error ?? "unknown error")."),
                ]))
                continue
            case .ready, .exported:
                break
            }

            guard photo.analysis != nil, let beforeParams = photo.params else {
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Photo is not analysed yet."),
                ]))
                continue
            }

            let hasProEdits = (photo.edits != nil)
            if hasProEdits && wantsLookChange {
                proEditsKept.append(target.requested)
            }
            if hasProEdits && parsedAdjust == nil {
                // Only look/strength was requested on a photo with Pro edits: leave untouched and named in pro_edits_kept.
                continue
            }

            // Build candidate mutation on a copy and verify EVERY protected & geometry field is unchanged.
            var candidate = photo
            if !hasProEdits {
                if let parsedLook {
                    candidate.mode = .looks
                    candidate.look = parsedLook
                    candidate.preset = nil
                    candidate.looksApplied = true
                } else if let parsedFilmLook {
                    candidate.mode = .film
                    candidate.filmLook = parsedFilmLook
                    candidate.preset = nil
                    candidate.looksApplied = true
                }
                if let parsedStrength {
                    candidate.strength = parsedStrength
                }
            }
            if let parsedAdjust {
                parsedAdjust.apply(to: &candidate.adjust)
            }

            guard let afterParams = candidate.params else {
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Could not compute updated develop settings."),
                ]))
                continue
            }

            let protectedDiffs = AssistantPhotoBatch.protectedDifferences(before: beforeParams, after: afterParams)
            if !protectedDiffs.isEmpty {
                skipped.append(.object([
                    "path": .string(target.requested),
                    "reason": .string("Refused: would change protected fields (\(protectedDiffs.joined(separator: ", ")))."),
                ]))
                continue
            }

            let didMutate = auto.commitAssistantEdit(id, label: displayLabel) { p in
                if !hasProEdits {
                    if let parsedLook {
                        p.mode = .looks
                        p.look = parsedLook
                        p.preset = nil
                        p.looksApplied = true
                    } else if let parsedFilmLook {
                        p.mode = .film
                        p.filmLook = parsedFilmLook
                        p.preset = nil
                        p.looksApplied = true
                    }
                    if let parsedStrength {
                        p.strength = parsedStrength
                    }
                }
                if let parsedAdjust {
                    parsedAdjust.apply(to: &p.adjust)
                }
            }

            if didMutate {
                editedCount += 1
                if photo.preset != nil, candidate.preset == nil { presetsReplaced += 1 }
            } else {
                unchangedCount += 1
            }

            // Yield periodically on multi-photo loops so Stop / UI events can interleave cleanly.
            if (index + 1) < targetIDs.count {
                await Task.yield()
            }
        }

        if editedCount > 0 {
            photoHost.noteAutoMarksChanged()
        }

        var resp: [String: AssistantJSON] = [
            "label": .string(displayLabel),
            "edited": .int(editedCount),
            "unchanged": .int(unchangedCount),
        ]
        if presetsReplaced > 0 { resp["presets_replaced"] = .int(presetsReplaced) }
        if !proEditsKept.isEmpty {
            resp["pro_edits_kept"] = .array(proEditsKept.prefix(Self.maxErrorListEntries).map { .string($0) })
            if proEditsKept.count > Self.maxErrorListEntries {
                resp["pro_edits_kept_total"] = .int(proEditsKept.count)
            }
        }
        if !skipped.isEmpty {
            resp["skipped"] = .array(Array(skipped.prefix(Self.maxErrorListEntries)))
            if skipped.count > Self.maxErrorListEntries {
                resp["skipped_total"] = .int(skipped.count)
            }
        }
        return .object(resp)
    }

    // MARK: - 5d. photo_batch_export

    func handlePhotoBatchExport(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photos", "all", "folder", "format", "quality", "bit_depth", "long_side"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let auto = try requireAutoBatch(photoHost)

        let hasPhotos = args["photos"] != nil && args["photos"] != .null
        let hasAll = args["all"] != nil && args["all"] != .null
        guard hasPhotos != hasAll else {
            throw AssistantError(code: .invalid, message: "Pass exactly one of 'photos' or 'all': true.")
        }
        if hasAll {
            guard args["all"]?.boolValue == true else {
                throw AssistantError(code: .invalid, message: "Argument 'all' must be true (or omit it and pass 'photos').")
            }
        }

        let rawFolder = try requiredPhotoString(args, "folder")
        let options = try parsePhotoExportOptions(args, allowName: false)

        // Refuse with app_busy while user's Auto or Pro batch export runs.
        guard auto.export == nil && !photoHost.isProBatchExporting && !photoHost.photoEditor.state.exporting else {
            throw AssistantError(code: .app_busy, message: "An export is already running; wait until it finishes.")
        }
        guard host.jobs.activeCount < AssistantJobs.maxRunning else {
            throw AssistantError(code: .app_busy, message: "At most \(AssistantJobs.maxRunning) assistant jobs may run at once.")
        }

        // Check destination folder approval & existence.
        let folderResolved = try resolveAndApproveExportFolder(rawFolder, host: host)
        let folderPath = folderResolved.path
        let folderKind = await Task.detached(priority: .userInitiated) {
            AssistantPaths.statEntry(atPath: folderPath)
        }.value
        guard folderKind == .directory else {
            throw AssistantError(code: .not_found, message: "Destination folder does not exist or is not a folder.")
        }

        // Resolve requested photos (all-or-nothing approval check before starting job).
        var preFailed: [AssistantJSON] = []
        var items: [(requested: String, snapshot: PhotoExportSnapshotItem)] = []

        if hasAll {
            for p in auto.photos {
                if let a = p.analysis, let params = p.params, p.status != .failed && p.status != .exporting {
                    let base = "\(OutputNaming.baseNameOf(p.name))-auto"
                    items.append((p.url.path, PhotoExportSnapshotItem(
                        photoURL: p.url,
                        sourceName: p.name,
                        rawParams: params,
                        defaults: a.defaults,
                        lensfunLabel: nil,
                        lensfunCopy: nil,
                        desiredBaseName: base,
                        captureDate: p.date
                    )))
                } else {
                    let reason = p.status == .failed ? "Photo failed analysis." : "Photo is not ready to export yet."
                    preFailed.append(.object(["path": .string(p.url.path), "error": .string(reason)]))
                }
            }
        } else {
            guard let rawPhotos = args["photos"]?.arrayValue, !rawPhotos.isEmpty else {
                throw AssistantError(code: .invalid, message: "Argument 'photos' must be a non-empty array of absolute file paths.")
            }
            guard rawPhotos.count <= AssistantPhotoBatchSchema.maxBatchExportPhotos else {
                throw AssistantError(
                    code: .invalid,
                    message: "At most \(AssistantPhotoBatchSchema.maxBatchExportPhotos) photos may be exported per call (got \(rawPhotos.count))."
                )
            }
            let batch = await autoBatchIndex(photoHost)
            var seen = Set<String>()
            for (idx, entry) in rawPhotos.enumerated() {
                guard let pathStr = entry.stringValue, !pathStr.isEmpty else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)] must be a non-empty file path string.")
                }
                let (resolved, _) = try resolveAllowedPhotoPath(pathStr, host: host, batch: batch)
                let key = resolved.caseSensitive ? resolved.path : resolved.path.lowercased()
                guard seen.insert(key).inserted else {
                    throw AssistantError(code: .invalid, message: "photos[\(idx)]: duplicate photo path '\(pathStr)'.")
                }
                guard let p = batch.id(for: resolved).flatMap(auto.photo) else {
                    preFailed.append(.object(["path": .string(pathStr), "error": .string("Photo is not in Auto's batch.")]))
                    continue
                }
                guard let a = p.analysis, let params = p.params, p.status != .failed && p.status != .exporting else {
                    let reason = p.status == .failed ? "Photo failed analysis." : "Photo is not analysed yet."
                    preFailed.append(.object(["path": .string(pathStr), "error": .string(reason)]))
                    continue
                }
                let base = "\(OutputNaming.baseNameOf(p.name))-auto"
                items.append((pathStr, PhotoExportSnapshotItem(
                    photoURL: p.url,
                    sourceName: p.name,
                    rawParams: params,
                    defaults: a.defaults,
                    lensfunLabel: nil,
                    lensfunCopy: nil,
                    desiredBaseName: base,
                    captureDate: p.date
                )))
            }
        }

        guard !items.isEmpty else {
            throw AssistantError(code: .not_found, message: "No analysed photos in Auto's batch are ready to export.")
        }

        let capturedItems = items
        let capturedPreFailed = preFailed
        let exportSettings = options.settings
        let formatStr = options.formatStr
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks
        let approvals = host.approvals
        let jobs = host.jobs
        let label = "exporting \(capturedItems.count) photo\(capturedItems.count == 1 ? "" : "s")"

        let job = jobs.start(kind: "photo_batch_export", label: label) { jobID, work in
            var exportedRows: [AssistantJSON] = []
            var failedRows: [AssistantJSON] = capturedPreFailed
            var unmarkedCount = 0

            func snapshotResult(completed: Int) -> AssistantJSON {
                var out: [String: AssistantJSON] = [
                    "format": .string(formatStr),
                    "exported": .array(exportedRows),
                    "exported_count": .int(exportedRows.count),
                    "failed_count": .int(failedRows.count),
                    "completed": .int(completed),
                    "total": .int(capturedItems.count),
                    "unmarked_for_claude_count": .int(unmarkedCount),
                ]
                if !failedRows.isEmpty {
                    out["failed"] = .array(Array(failedRows.prefix(Self.maxErrorListEntries)))
                }
                if unmarkedCount > 0 {
                    out["warning"] = .string("\(unmarkedCount) exported photo\(unmarkedCount == 1 ? "" : "s") had no OK for Claude mark.")
                }
                return .object(out)
            }

            if !failedRows.isEmpty {
                jobs.updatePartialResult(id: jobID, result: snapshotResult(completed: 0))
            }

            let total = capturedItems.count
            for (idx, pair) in capturedItems.enumerated() {
                try work.check()
                guard approvals.isAllowedOffMain(folderPath) else {
                    throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
                }
                let item = pair.snapshot
                jobs.updateProgress(
                    id: jobID,
                    progress: Double(idx) / Double(total),
                    detail: "exporting \(idx + 1)/\(total): \(item.sourceName)"
                )

                var itemSettings = exportSettings
                itemSettings.frameNumber = idx + 1

                do {
                    let outcome = try await Self.exportOnePhotoSnapshot(
                        item: item,
                        folderPath: folderPath,
                        exportSettings: itemSettings,
                        macID: macID,
                        checks: checks,
                        approvals: approvals,
                        work: work
                    ) { p in
                        if !work.isCancelled {
                            jobs.updateProgress(
                                id: jobID,
                                progress: (Double(idx) + p) / Double(total),
                                detail: "exporting \(idx + 1)/\(total): \(item.sourceName)"
                            )
                        }
                    }

                    if !outcome.okForClaude { unmarkedCount += 1 }
                    exportedRows.append(.object([
                        "file": .string(outcome.fileName),
                        "name": .string(item.sourceName),
                        "size": .array([.int(outcome.width), .int(outcome.height)]),
                        "bytes": .int(outcome.bytes),
                        "ok_for_claude": .bool(outcome.okForClaude),
                    ]))
                } catch is CancellationError {
                    throw CancellationError()
                } catch let err as AssistantError where err.code == .not_allowed && !approvals.isAllowedOffMain(folderPath) {
                    throw err
                } catch {
                    if work.isCancelled { throw CancellationError() }
                    failedRows.append(.object([
                        "path": .string(pair.requested),
                        "error": .string(error.localizedDescription),
                    ]))
                }

                jobs.updatePartialResult(id: jobID, result: snapshotResult(completed: idx + 1))
            }

            return snapshotResult(completed: total)
        }

        return .object([
            "job": .string(job.id),
            "state": .string(job.state.rawValue),
        ])
    }

    // MARK: - 6. photo_look by path (for Auto batch photos)

    func handleAutoPhotoLook(
        _ args: [String: AssistantJSON],
        host: AssistantHost,
        photoHost: AssistantPhotoHosting
    ) async throws -> (AssistantJSON, AssistantImagePayload) {
        let auto = try requireAutoBatch(photoHost)

        guard host.picturesAllowed else {
            throw AssistantError(code: .not_allowed, message: Self.picturesOffMessage)
        }

        let rawPath = try requiredPhotoString(args, "path")
        let (longSide, region) = try parsePhotoLookOptions(args)

        let batch = await autoBatchIndex(photoHost)
        let (resolved, inBatch) = try resolveAllowedPhotoPath(rawPath, host: host, batch: batch)
        guard inBatch, let autoPhoto = batch.id(for: resolved).flatMap(auto.photo) else {
            throw AssistantError(
                code: .not_found,
                message: "Photo is not in Auto's batch; photo_look with 'path' only works on photos in Auto's batch."
            )
        }

        guard let analysis = autoPhoto.analysis, let rawParams = autoPhoto.params else {
            throw AssistantError(code: .unavailable, message: "Photo '\(autoPhoto.name)' is not analysed in Auto yet.")
        }

        // Immutable snapshot of Auto photo state at call time.
        let photoID = autoPhoto.id
        let photoURL = autoPhoto.url
        let photoName = autoPhoto.name
        let defaults = analysis.defaults
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks
        let baseLens = LensTransform(info: analysis.lens, params: EditSections.effective(rawParams, defaults: defaults))
        let renderParams = try computeLookRenderParams(rawParams: rawParams, region: region, baseLens: baseLens)

        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: looking at \(photoName)", work: work)
        defer { host.endCall(callToken) }

        let renderOutcome = try await runPhotoLookWithTimeout(
            host: host,
            url: photoURL,
            rawParams: rawParams,
            renderParams: renderParams,
            defaults: defaults,
            lensfunLabel: nil,
            lensfunCopy: nil,
            longSide: longSide,
            macID: macID,
            checks: checks,
            work: work
        )

        // Re-check photo is still in Auto's batch and mark is still valid for BOTH snapshot & live params.
        guard let currentPhoto = auto.photo(photoID),
              let currentAnalysis = currentPhoto.analysis,
              let currentParams = currentPhoto.params
        else {
            throw AssistantError(code: .stale, message: "Photo was removed from Auto's batch while rendering; no picture was sent.")
        }
        let stampAfter = renderOutcome.stampAfter
        let stillMarked: Bool = await Task.detached(priority: .userInitiated) {
            let snapValid = checks.isValid(
                url: photoURL, params: rawParams, defaults: defaults,
                lensfunLabel: nil, stamp: stampAfter, macID: macID
            )
            let liveValid = checks.isValid(
                url: currentPhoto.url, params: currentParams, defaults: currentAnalysis.defaults,
                lensfunLabel: nil, stamp: stampAfter, macID: macID
            )
            return snapValid && liveValid
        }.value
        guard stillMarked else {
            throw AssistantError(code: .not_allowed, message: "OK for Claude was taken back or invalidated while rendering; no picture was sent.")
        }

        var meta: [String: AssistantJSON] = [
            "name": .string(photoName),
            "size": .array([.int(renderOutcome.width), .int(renderOutcome.height)]),
        ]
        if let region {
            meta["region"] = .array([
                .double(AssistantJSON.round3(Double(region.left))),
                .double(AssistantJSON.round3(Double(region.top))),
                .double(AssistantJSON.round3(Double(region.right))),
                .double(AssistantJSON.round3(Double(region.bottom))),
            ])
        }
        let imagePayload = AssistantImagePayload(
            mimeType: "image/jpeg",
            data: renderOutcome.jpeg.base64EncodedString()
        )
        return (.object(meta), imagePayload)
    }
}
