import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import RawBoyEngine
import ViewerFiles
import ViewerImaging
import enum RawBoyBrowseKit.Flag
import enum RawBoyBrowseKit.PhotoFileType
import struct RawBoyBrowseKit.PhotoGroup
import enum RawBoyBrowseKit.PhotoGroups
import enum RawBoyBrowseKit.PhotoOrder
import struct RawBoyBrowseKit.PhotoSidecar
import struct RawBoyBrowseKit.Rating
import enum RawBoyBrowseKit.XmpSidecar

/**
 * Multi-photo folder listing (`photo_list`), local photo description (`photo_describe`),
 * opening a photo in Pro (`photo_open`), and shared path/approval/privacy helpers.
 */
@MainActor
extension AssistantHandler {
    nonisolated static let photoOpenTimeoutSeconds: TimeInterval = 40.0

    // MARK: - Shared path & batch-membership check

    /** Auto's batch by resolved path, made once per call: resolving every photo for every path asked for took seconds. */
    struct AutoBatchIndex: Sendable {
        private var exact: [String: String] = [:]
        private var folded: [String: String] = [:]

        /** [paths] are the photos' own paths, which are also their ids in Auto. */
        init(_ paths: [String]) {
            for path in paths {
                guard let resolved = try? AssistantPaths.resolve(path) else { continue }
                if exact[resolved.path] == nil { exact[resolved.path] = path }
                let key = resolved.path.lowercased()
                if !resolved.caseSensitive, folded[key] == nil { folded[key] = path }
            }
        }

        func id(for file: AssistantPaths.ResolvedPath) -> String? {
            exact[file.path] ?? (file.caseSensitive ? nil : folded[file.path.lowercased()])
        }
    }

    func autoBatchIndex(_ photoHost: AssistantPhotoHosting) async -> AutoBatchIndex {
        let paths = photoHost.autoBatch?.photos.map(\.id) ?? []
        return await Task.detached(priority: .userInitiated) { AutoBatchIndex(paths) }.value
    }

    /**
     * Resolves [rawPath] strictly via `AssistantPaths.resolve` (following symlinks and `..`) and verifies
     * it lies inside an approved folder OR is one of the photos in Auto's batch ([batch]).
     */
    func resolveAllowedPhotoPath(
        _ rawPath: String,
        host: AssistantHost,
        batch: AutoBatchIndex
    ) throws -> (resolved: AssistantPaths.ResolvedPath, inBatch: Bool) {
        let resolved: AssistantPaths.ResolvedPath
        do {
            resolved = try AssistantPaths.resolve(rawPath)
        } catch {
            throw AssistantError(code: .invalid, message: error.localizedDescription)
        }

        if batch.id(for: resolved) != nil {
            return (resolved, true)
        }

        if host.approvals.isAllowed(resolved) {
            return (resolved, false)
        }

        // Not allowed directly: request approval for its parent folder (unless hidden/package inside an approved folder).
        let parentPath = resolved.parent.path
        switch host.approvals.requestApproval(for: parentPath) {
        case .alreadyApproved:
            // Parent folder is approved, yet `isAllowed(resolved)` refused: hidden file or package component.
            throw AssistantError(
                code: .not_allowed,
                message: "Hidden files and files inside packages cannot be accessed by Claude."
            )
        case .queued(let req), .alreadyWaiting(let req):
            throw AssistantError(
                code: .needs_approval,
                message: "Folder '\(req.folderName)' is not approved yet. RawBoy Desktop is asking the user in the window; try again once they click Allow."
            )
        case .queueFull(let name):
            throw AssistantError(
                code: .needs_approval,
                message: "Too many folder approval requests are already waiting in RawBoy Desktop; ask the user to answer them before requesting '\(name)'."
            )
        case .deniedPreviously(let name):
            throw AssistantError(
                code: .not_allowed,
                message: "The user declined access to '\(name)' for this session."
            )
        case .forbidden(let reason):
            throw AssistantError(code: .not_allowed, message: reason)
        }
    }

    /** Returns the list of all canonical paths currently in Auto's batch. */
    func batchCanonicalPathStrings(photoHost: AssistantPhotoHosting) -> [String] {
        photoHost.autoBatch?.photos.map(\.url.path) ?? []
    }

    // MARK: - 1. photo_list

    private struct LivePhotoMarkSnapshot: Sendable {
        let rawPath: String
        let params: DevelopParams
        let defaults: DevelopParams
        let lensfunLabel: String?
        let editedPro: Bool
        let editedAuto: Bool
    }

    private struct PhotoListRow: Sendable {
        let relative: String
        let url: URL
        let stars: Int
        let flag: String
        let editedPro: Bool
        let editedAuto: Bool
        let onlineOnly: Bool
        let live: LivePhotoMarkSnapshot?

        func toJSON(date: String?, dateSource: String?, okForClaude: Bool) -> AssistantJSON {
            .array([
                .string(relative),
                date.map { .string($0) } ?? .null,
                dateSource.map { .string($0) } ?? .null,
                .int(stars),
                .string(flag),
                .bool(editedPro),
                .bool(editedAuto),
                .bool(okForClaude),
                .bool(onlineOnly),
            ])
        }
    }

    private struct PhotoListScanResult: Sendable {
        let rows: [PhotoListRow]
        let stoppedCounting: Bool
        let unreadableFolders: Int
    }

    func handlePhotoList(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["folder", "subfolders", "min_stars", "flag", "edited", "offset", "limit"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)

        let rawFolder = try requiredPhotoString(args, "folder")
        let includeSubfolders = try optionalPhotoBool(args, "subfolders") ?? false
        let minStars = try optionalPhotoInt(args, "min_stars")
        if let minStars, !(0...5).contains(minStars) {
            throw AssistantError(code: .invalid, message: "Argument 'min_stars' must be an integer from 0 to 5.")
        }
        let flagFilter = try optionalPhotoString(args, "flag")
        if let flagFilter, !AssistantPhotoBatchSchema.flagValues.contains(flagFilter) {
            throw AssistantError(
                code: .invalid,
                message: "Invalid 'flag' filter '\(flagFilter)'.",
                allowed: AssistantPhotoBatchSchema.flagValues
            )
        }
        let editedFilter = try optionalPhotoBool(args, "edited")
        let offset = try optionalPhotoInt(args, "offset") ?? 0
        guard offset >= 0 else {
            throw AssistantError(code: .invalid, message: "Argument 'offset' must be >= 0.")
        }
        let limit = try optionalPhotoInt(args, "limit") ?? AssistantPhotoBatchSchema.maxListLimit
        guard limit >= 1 && limit <= AssistantPhotoBatchSchema.maxListLimit else {
            throw AssistantError(
                code: .invalid,
                message: "Argument 'limit' must be between 1 and \(AssistantPhotoBatchSchema.maxListLimit)."
            )
        }

        let folderResolved = try resolveAndApproveExportFolder(rawFolder, host: host)

        // Flush pending writes so sidecar ratings & edits reflect the latest state.
        photoHost.flushPendingSidecars()

        // Snapshot live Pro and Auto photos on @MainActor (raw paths only; canonicalization runs off-main).
        var livePro: LivePhotoMarkSnapshot?
        let vm = photoHost.photoEditor
        if vm.state.hasImage, let url = vm.currentURL {
            let p = vm.paramsSnapshotWithAutoDenoise()
            livePro = LivePhotoMarkSnapshot(
                rawPath: url.path,
                params: p,
                defaults: vm.state.defaults,
                lensfunLabel: vm.session.lensInfo.lensfunLabel,
                editedPro: p != vm.state.defaults,
                editedAuto: false
            )
        }
        var liveAutoList: [LivePhotoMarkSnapshot] = []
        if let auto = photoHost.autoBatch {
            liveAutoList.reserveCapacity(auto.photos.count)
            for p in auto.photos {
                if let a = p.analysis, let params = p.params {
                    liveAutoList.append(LivePhotoMarkSnapshot(
                        rawPath: p.url.path,
                        params: params,
                        defaults: a.defaults,
                        lensfunLabel: nil,
                        editedPro: p.edits != nil,
                        editedAuto: !p.isUnedited
                    ))
                }
            }
        }

        let approvals = host.approvals
        let checks = photoHost.photoChecks
        let macID = photoHost.photoMacID
        let maxEntries = self.photoListMaxEntries
        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: listing photos in \(folderResolved.lastComponent)", work: work)
        defer { host.endCall(callToken) }

        let scan: PhotoListScanResult = try await Task.detached(priority: .userInitiated) {
            try Self.scanPhotoFolder(
                folder: folderResolved,
                includeSubfolders: includeSubfolders,
                minStars: minStars,
                flagFilter: flagFilter,
                editedFilter: editedFilter,
                maxEntries: maxEntries,
                livePro: livePro,
                liveAutoList: liveAutoList,
                approvals: approvals,
                work: work
            )
        }.value

        try checkStillAllowed(host: host, work: work)

        let total = scan.rows.count
        let start = min(offset, total)
        let end = min(start + limit, total)
        // Only this page's photos are opened for their date: a folder of thousands would take longer than a call may.
        let page = Array(scan.rows[start..<end])
        let pageRows: [AssistantJSON] = try await Task.detached(priority: .userInitiated) {
            try page.map { row in
                try work.check()
                let date = Self.readSafeCaptureDate(url: row.url, onlineOnly: row.onlineOnly)
                return row.toJSON(date: date.date, dateSource: date.source,
                                  okForClaude: Self.isMarked(row, checks: checks, macID: macID))
            }
        }.value
        try checkStillAllowed(host: host, work: work)

        var out: [String: AssistantJSON] = [
            "folder": .string(folderResolved.lastComponent),
            "columns": .array([
                .string("relative"),
                .string("date"),
                .string("date_source"),
                .string("stars"),
                .string("flag"),
                .string("edited_pro"),
                .string("edited_auto"),
                .string("ok_for_claude"),
                .string("online_only"),
            ]),
            "photos": .array(pageRows),
            "total": .int(total),
            "offset": .int(start),
            "limit": .int(limit),
        ]
        if end < total { out["next_offset"] = .int(end) }
        if scan.stoppedCounting {
            out["stopped_counting"] = .bool(true)
            out["scan_limit"] = .int(maxEntries)
        }
        if scan.unreadableFolders > 0 {
            out["unreadable_folders"] = .int(scan.unreadableFolders)
        }
        return .object(out)
    }

    private nonisolated static func scanPhotoFolder(
        folder: AssistantPaths.ResolvedPath,
        includeSubfolders: Bool,
        minStars: Int?,
        flagFilter: String?,
        editedFilter: Bool?,
        maxEntries: Int,
        livePro: LivePhotoMarkSnapshot?,
        liveAutoList: [LivePhotoMarkSnapshot],
        approvals: AssistantFolderApprovals,
        work: VideoWork
    ) throws -> PhotoListScanResult {
        try work.check()
        guard AssistantPaths.statEntry(atPath: folder.path) == .directory else {
            throw AssistantError(code: .not_found, message: "Folder does not exist or is not a folder.")
        }

        let liveProCanon = livePro.map { PhotoClaudeCheck.canonicalPath(for: URL(fileURLWithPath: $0.rawPath)) }
        var liveAutoByPath: [String: LivePhotoMarkSnapshot] = [:]
        liveAutoByPath.reserveCapacity(liveAutoList.count)
        for item in liveAutoList {
            liveAutoByPath[PhotoClaudeCheck.canonicalPath(for: URL(fileURLWithPath: item.rawPath))] = item
        }

        let fm = FileManager.default
        let resourceKeys: [URLResourceKey] = [
            .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
            .isPackageKey, .isHiddenKey,
            .ubiquitousItemDownloadingStatusKey,
        ]
        var stack: [URL] = [folder.url]
        var visited = 0
        var stoppedCounting = false
        var unreadableFolders = 0
        var rows: [PhotoListRow] = []

        while let dir = stack.popLast() {
            try work.check()
            try Task.checkCancellation()
            guard approvals.isAllowedOffMain(folder.path) else {
                throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
            }

            let children: [URL]
            do {
                children = try fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: resourceKeys,
                    options: [.skipsHiddenFiles]
                )
            } catch {
                guard dir != folder.url else {
                    throw AssistantError(
                        code: .failed,
                        message: "RawBoy Desktop can't read the folder '\(folder.lastComponent)': \(error.localizedDescription)"
                    )
                }
                unreadableFolders += 1
                continue
            }

            var fileNamesForGrouping: [String] = []
            var fileURLByName: [String: URL] = [:]
            var valuesByName: [String: URLResourceValues] = [:]
            var subdirs: [URL] = []

            for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                try work.check()
                visited += 1
                if visited > maxEntries {
                    stoppedCounting = true
                    break
                }
                let values = try? child.resourceValues(forKeys: Set(resourceKeys))
                if values?.isHidden == true || values?.isPackage == true { continue }

                let name = child.lastPathComponent
                if values?.isSymbolicLink == true {
                    // Never follow symlinked directories or symlinks escaping [folder].
                    guard let resolved = try? AssistantPaths.resolve(child.path),
                          AssistantPaths.isWithin(resolved, folder: folder),
                          AssistantPaths.statEntry(atPath: resolved.path) == .regular
                    else { continue }
                    if isPhotoOrSidecarName(name) {
                        fileNamesForGrouping.append(name)
                        fileURLByName[name] = child
                        if let values { valuesByName[name] = values }
                    }
                } else if values?.isDirectory == true {
                    if includeSubfolders && name != FolderScanner.binFolderName {
                        subdirs.append(child)
                    }
                } else if values?.isRegularFile == true {
                    if isPhotoOrSidecarName(name) {
                        fileNamesForGrouping.append(name)
                        fileURLByName[name] = child
                        if let values { valuesByName[name] = values }
                    }
                }
            }

            // Group photos in this directory by Viewer's own `PhotoGroups` rules (RAW+JPEG as one photo).
            let groups = PhotoGroups.group(fileNamesForGrouping)
            for group in groups {
                try work.check()
                guard let mainURL = fileURLByName[group.main] else { continue }
                let mainType = PhotoFileType(fileName: group.main)
                guard mainType == .raw || mainType == .display else { continue }

                let rel: String
                if let resolvedChild = try? AssistantPaths.resolve(mainURL.path),
                   let r = AssistantPaths.relativePath(of: resolvedChild, inside: folder) {
                    rel = r
                } else {
                    let prefix = folder.url.standardizedFileURL.path
                    let full = mainURL.standardizedFileURL.path
                    if full.hasPrefix(prefix + "/") {
                        rel = String(full.dropFirst(prefix.count + 1))
                    } else {
                        rel = group.main
                    }
                }

                let mainValues = valuesByName[group.main]
                let onlineOnly = CloudStatus.isOnlineOnly(mainURL, values: mainValues)

                // Sidecars (never download online-only sidecars).
                var rating = Rating.none
                var foundRated = false
                var editedPro = false
                var editedAuto = false
                for sideName in group.sidecars {
                    guard let sideURL = fileURLByName[sideName] else { continue }
                    let sideVals = valuesByName[sideName]
                    guard !CloudStatus.isOnlineOnly(sideURL, values: sideVals),
                          let text = try? String(contentsOf: sideURL, encoding: .utf8)
                    else { continue }
                    if !foundRated && XmpSidecar.hasRating(text) {
                        rating = XmpSidecar.read(text)
                        foundRated = true
                    } else if !foundRated {
                        let r = XmpSidecar.read(text)
                        if r.isRated { rating = r }
                    }
                    if XmpSidecar.readDevelop(text) != nil { editedPro = true }
                    if XmpSidecar.readAuto(text) != nil { editedAuto = true }
                }

                let canon = PhotoClaudeCheck.canonicalPath(for: mainURL)
                let live = liveProCanon == canon ? livePro : liveAutoByPath[canon]
                if live?.editedPro == true { editedPro = true }
                if live?.editedAuto == true { editedAuto = true }

                let flagStr: String = switch rating.flag {
                case .pick: "pick"
                case .reject: "reject"
                case nil: "none"
                }

                if let minStars, rating.stars < minStars { continue }
                if let flagFilter, flagStr != flagFilter { continue }
                if let editedFilter, (editedPro || editedAuto) != editedFilter { continue }

                rows.append(PhotoListRow(
                    relative: rel,
                    url: mainURL,
                    stars: rating.stars,
                    flag: flagStr,
                    editedPro: editedPro,
                    editedAuto: editedAuto,
                    onlineOnly: onlineOnly,
                    live: live
                ))
            }

            if stoppedCounting { break }
            for sub in subdirs.reversed() {
                stack.append(sub)
            }
        }

        rows.sort { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
        return PhotoListScanResult(rows: rows, stoppedCounting: stoppedCounting, unreadableFolders: unreadableFolders)
    }

    private nonisolated static func isMarked(_ row: PhotoListRow, checks: PhotoClaudeCheckStore, macID: String) -> Bool {
        guard !row.onlineOnly else { return false }
        let stamp = VideoFileStamp.read(atPath: row.url.path)
        guard let live = row.live else { return checks.hasMarkMatchingFile(url: row.url, stamp: stamp, macID: macID) }
        return checks.isValid(url: row.url, params: live.params, defaults: live.defaults,
                              lensfunLabel: live.lensfunLabel, stamp: stamp, macID: macID)
    }

    private nonisolated static func isPhotoOrSidecarName(_ name: String) -> Bool {
        if name.lowercased().hasSuffix(".xmp") { return true }
        guard let t = PhotoFileType(fileName: name) else { return false }
        return t == .raw || t == .display
    }

    /**
     * Reads ONLY capture date from EXIF/TIFF (never GPS/location or serial numbers), falling back to the
     * file's modification date, and never reads file contents when [onlineOnly] is true.
     */
    private nonisolated static func readSafeCaptureDate(
        url: URL,
        onlineOnly: Bool
    ) -> (date: String?, source: String?) {
        if !onlineOnly {
            let exifDate: String? = autoreleasepool {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                else { return nil }
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]
                let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                return PhotoOrder.validDate(exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                    ?? PhotoOrder.validDate(exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
                    ?? PhotoOrder.validDate(tiff?[kCGImagePropertyTIFFDateTime] as? String)
            }
            if let exifDate {
                return (exifDate, "exif")
            }
        }
        let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let fileDate = PhotoOrder.fileDate(modDate) {
            return (fileDate, "file")
        }
        return (nil, nil)
    }

    // MARK: - 2. photo_describe

    private struct PhotoDescribeTarget: Sendable {
        let requestedPath: String
        let resolved: AssistantPaths.ResolvedPath
        let inBatch: Bool
        let liveHasCensor: Bool
    }

    func handlePhotoDescribe(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photos"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)

        guard let describer = host.describer else {
            throw AssistantError(code: .unavailable, message: "Frame description is not available in this host.")
        }
        if let reason = describer.unavailableReason {
            throw AssistantError(code: .unavailable, message: reason)
        }
        guard describer.isModelInstalled else {
            throw AssistantError(code: .unavailable, message: DescribeModelSpec.downloadGuidance)
        }

        guard let rawPhotos = args["photos"]?.arrayValue, !rawPhotos.isEmpty else {
            throw AssistantError(code: .invalid, message: "Argument 'photos' must be a non-empty array of absolute file paths.")
        }
        guard rawPhotos.count <= AssistantPhotoBatchSchema.maxDescribePhotos else {
            throw AssistantError(
                code: .invalid,
                message: "At most \(AssistantPhotoBatchSchema.maxDescribePhotos) photos can be described per call (got \(rawPhotos.count))."
            )
        }

        // Snapshot live Censor state from Pro and Auto on @MainActor (raw paths; resolved off-main).
        var liveCensorRawPaths: [String] = []
        let vm = photoHost.photoEditor
        if vm.state.hasImage, let url = vm.currentURL, !vm.state.params.censor.isEmpty {
            liveCensorRawPaths.append(url.path)
        }
        if let auto = photoHost.autoBatch {
            for p in auto.photos {
                if let params = p.params, !params.censor.isEmpty {
                    liveCensorRawPaths.append(p.url.path)
                } else if let edits = p.edits, !edits.censor.isEmpty {
                    liveCensorRawPaths.append(p.url.path)
                }
            }
        }
        let liveCensorPaths: Set<String> = await Task.detached(priority: .userInitiated) {
            Set(liveCensorRawPaths.map { PhotoClaudeCheck.canonicalPath(for: URL(fileURLWithPath: $0)) })
        }.value

        let batch = await autoBatchIndex(photoHost)
        var targets: [PhotoDescribeTarget] = []
        targets.reserveCapacity(rawPhotos.count)
        for (idx, item) in rawPhotos.enumerated() {
            guard let pathStr = item.stringValue, !pathStr.isEmpty else {
                throw AssistantError(code: .invalid, message: "photos[\(idx)] must be a non-empty file path string.")
            }
            let (resolved, inBatch) = try resolveAllowedPhotoPath(pathStr, host: host, batch: batch)
            let liveHasCensor = liveCensorPaths.contains(resolved.path)
            targets.append(PhotoDescribeTarget(
                requestedPath: pathStr,
                resolved: resolved,
                inBatch: inBatch,
                liveHasCensor: liveHasCensor
            ))
        }

        let jobs = host.jobs
        guard jobs.activeCount < AssistantJobs.maxRunning else {
            throw AssistantError(code: .app_busy, message: "At most \(AssistantJobs.maxRunning) assistant jobs may run at once.")
        }

        photoHost.flushPendingSidecars()

        let approvals = host.approvals
        let cache = host.describeCache
        let describeFreely = host.describeFreely
        let capturedTargets = targets
        let label = "describing \(capturedTargets.count) photo\(capturedTargets.count == 1 ? "" : "s")"

        let snap = jobs.start(kind: "photo_describe", label: label) { jobID, work in
            var resultRows: [AssistantJSON] = []
            resultRows.reserveCapacity(capturedTargets.count)
            var describedCount = 0
            var unreadableCount = 0
            var failedCount = 0

            func snapshotJSON(completed: Int) -> AssistantJSON {
                .object([
                    "results": .array(resultRows),
                    "completed": .int(completed),
                    "total": .int(capturedTargets.count),
                    "described": .int(describedCount),
                    "unreadable": .int(unreadableCount),
                    "failed": .int(failedCount),
                ])
            }

            for (i, target) in capturedTargets.enumerated() {
                try work.check()
                if !target.inBatch && !approvals.isAllowedOffMain(target.resolved.path) {
                    failedCount += 1
                    resultRows.append(.object([
                        "path": .string(target.requestedPath),
                        "status": .string("failed"),
                        "error": .string("Folder is no longer approved for Claude."),
                    ]))
                    jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
                    continue
                }

                let url = target.resolved.url
                let fileName = target.resolved.lastComponent
                jobs.updateProgress(
                    id: jobID,
                    progress: Double(i) / Double(capturedTargets.count),
                    detail: "describing \(fileName) (\(i + 1)/\(capturedTargets.count))"
                )

                if CloudStatus.isOnlineOnly(url) {
                    failedCount += 1
                    resultRows.append(.object([
                        "path": .string(target.requestedPath),
                        "status": .string("failed"),
                        "error": .string("File is in the cloud and not downloaded on this Mac."),
                    ]))
                    jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
                    continue
                }

                guard AssistantPaths.statEntry(atPath: target.resolved.path) == .regular else {
                    failedCount += 1
                    resultRows.append(.object([
                        "path": .string(target.requestedPath),
                        "status": .string("failed"),
                        "error": .string("Photo file does not exist or is not a regular file."),
                    ]))
                    jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
                    continue
                }

                let inspection = Self.inspectPhotoPrivacyAndOrientation(
                    photoURL: url,
                    liveHasCensor: target.liveHasCensor,
                    describeFreely: describeFreely
                )
                let allowNote = inspection.allowNote
                let cacheKey = Self.photoDescribeCacheKey(
                    canonicalPath: target.resolved.path,
                    stamp: VideoFileStamp.read(atPath: target.resolved.path),
                    sidecarFingerprint: inspection.sidecarFingerprint,
                    allowNote: allowNote
                )

                if let cacheKey, let cached = cache.get(cacheKey) {
                    let finalDesc = allowNote ? cached : cached.withoutNote()
                    describedCount += 1
                    resultRows.append(.object([
                        "path": .string(target.requestedPath),
                        "status": .string("ok"),
                        "description": finalDesc.toJSON(includeNote: allowNote),
                    ]))
                    jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
                    continue
                }

                do {
                    guard let smallImage = try await Self.loadSmallPhotoForDescribe(
                        url: url,
                        orientation: inspection.orientation,
                        maxLongSide: DescribeModelSpec.maxLongSide,
                        work: work
                    ) else {
                        failedCount += 1
                        resultRows.append(.object([
                            "path": .string(target.requestedPath),
                            "status": .string("failed"),
                            "error": .string("Could not read a preview or develop this photo."),
                        ]))
                        jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
                        continue
                    }

                    try work.check()
                    if let desc = try await FrameDescriberRunner.describe(
                        image: smallImage,
                        using: describer,
                        allowNote: allowNote,
                        work: work
                    ) {
                        if let cacheKey { cache.set(cacheKey, value: desc) }
                        describedCount += 1
                        resultRows.append(.object([
                            "path": .string(target.requestedPath),
                            "status": .string("ok"),
                            "description": desc.toJSON(includeNote: allowNote),
                        ]))
                    } else {
                        unreadableCount += 1
                        resultRows.append(.object([
                            "path": .string(target.requestedPath),
                            "status": .string("unreadable"),
                        ]))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if work.isCancelled { throw CancellationError() }
                    failedCount += 1
                    resultRows.append(.object([
                        "path": .string(target.requestedPath),
                        "status": .string("failed"),
                        "error": .string(error.localizedDescription),
                    ]))
                }

                jobs.updatePartialResult(id: jobID, result: snapshotJSON(completed: i + 1))
            }

            return snapshotJSON(completed: capturedTargets.count)
        }

        return .object([
            "job": .string(snap.id),
            "state": .string(snap.state.rawValue),
        ])
    }

    private struct PhotoPrivacyInspection: Sendable {
        let allowNote: Bool
        let orientation: Int?
        let sidecarFingerprint: String
    }

    /**
     * Inspects a photo's sidecar(s) to determine:
     * - Whether free-text `note` is allowed (matching `video_describe` + `describeFreely`:
     *   if `!describeFreely`, `note` is left out whenever live or saved edits have Censor, OR
     *   whenever an existing sidecar is online-only, unreadable, malformed XML/XMP, or has unreadable edits).
     * - Optional `tiff:Orientation` for orienting the embedded preview.
     */
    private nonisolated static func inspectPhotoPrivacyAndOrientation(
        photoURL: URL,
        liveHasCensor: Bool,
        describeFreely: Bool
    ) -> PhotoPrivacyInspection {
        let dir = photoURL.deletingLastPathComponent()
        let fileName = photoURL.lastPathComponent
        let stem = PhotoGroups.stem(of: fileName)
        let dirEntries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let candidateNames = dirEntries.filter { name in
            let lower = name.lowercased()
            return lower == (stem + ".xmp").lowercased() || lower == (fileName + ".xmp").lowercased()
        }.sorted()

        var hasCensorOrUnreadable = liveHasCensor
        var orientation: Int?
        var fp = ""

        for name in candidateNames {
            let sideURL = dir.appendingPathComponent(name)
            let stamp = VideoFileStamp.read(atPath: sideURL.path)
            fp += "\(name):\(stamp?.size ?? -1):\(stamp?.modNanos ?? -1);"

            if CloudStatus.isOnlineOnly(sideURL) {
                hasCensorOrUnreadable = true
                continue
            }
            guard let data = try? Data(contentsOf: sideURL),
                  let text = String(data: data, encoding: .utf8),
                  AssistantPhotoRating.isValidSidecarXML(text)
            else {
                hasCensorOrUnreadable = true
                continue
            }
            if orientation == nil {
                orientation = XmpSidecar.readOrientation(text)
            }
            if let devJSON = XmpSidecar.readDevelop(text) {
                guard let decoded = Edits.decodeAll(devJSON, defaults: DevelopParams()) else {
                    hasCensorOrUnreadable = true
                    continue
                }
                if !decoded.params.censor.isEmpty {
                    hasCensorOrUnreadable = true
                }
            }
            if let autoJSON = XmpSidecar.readAuto(text) {
                guard let saved = AutoSidecar.decode(autoJSON) else {
                    hasCensorOrUnreadable = true
                    continue
                }
                if let editsDict = saved.edits {
                    guard let jsonData = try? JSONSerialization.data(withJSONObject: editsDict),
                          let decoded = Edits.decodeAll(String(decoding: jsonData, as: UTF8.self), defaults: DevelopParams())
                    else {
                        hasCensorOrUnreadable = true
                        continue
                    }
                    if !decoded.params.censor.isEmpty {
                        hasCensorOrUnreadable = true
                    }
                }
            }
        }

        let allowNote = describeFreely || !hasCensorOrUnreadable
        return PhotoPrivacyInspection(allowNote: allowNote, orientation: orientation, sidecarFingerprint: fp)
    }

    private nonisolated static func photoDescribeCacheKey(
        canonicalPath: String,
        stamp: VideoFileStamp?,
        sidecarFingerprint: String,
        allowNote: Bool
    ) -> String? {
        guard let stamp else { return nil }
        let raw = "photo|\(FrameDescriptionPrompt.version)|\(DescribeModelSpec.revision)|\(allowNote)|\(canonicalPath)|\(stamp.size)|\(stamp.modNanos)|\(sidecarFingerprint)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /**
     * Loads a small upright copy (`<= maxLongSide` px) for local description:
     * prefers the embedded preview / ImageIO thumbnail (`ImageLoader.preview`), falling back to a small
     * RawBoy develop (`RawImage.open` + `ThumbnailRenderer`) when ImageIO cannot decode the file.
     */
    private nonisolated static func loadSmallPhotoForDescribe(
        url: URL,
        orientation: Int?,
        maxLongSide: Int,
        work: VideoWork
    ) async throws -> CGImage? {
        try work.check()
        if let loaded = ImageLoader.preview(of: url, maxPixelSize: maxLongSide, orientation: orientation) {
            return downscaleIfNeeded(loaded.cgImage, maxLongSide: maxLongSide)
        }
        try work.check()
        // Fallback: small as-shot develop via RawBoy's own decoder & Metal renderer.
        let img = try RawImage.open(url: url)
        defer { img.close() }
        try work.check()
        let defaults = PhotoSession.asShotDefaults(img)
        let base = img.createPreview(maxDimension: min(maxLongSide, PhotoSession.baseMaxDimension))
        let bloom = PhotoSession.bloomSourcesOf(img)
        let shader = ShaderParams.from(
            defaults,
            asShot: defaults,
            lut: nil,
            lens: LensTransform(info: img.lens, params: defaults),
            base: base,
            bloomSources: bloom,
            skinMask: nil
        )
        let rendered = try await ThumbnailRenderer().render(shader, preview: base, maxDimension: maxLongSide)
        return downscaleIfNeeded(rendered, maxLongSide: maxLongSide)
    }

    private nonisolated static func downscaleIfNeeded(_ image: CGImage, maxLongSide: Int) -> CGImage {
        let w = image.width, h = image.height
        let longest = max(w, h)
        guard longest > maxLongSide, longest > 0 else { return image }
        let scale = Double(maxLongSide) / Double(longest)
        let nw = max(1, Int((Double(w) * scale).rounded()))
        let nh = max(1, Int((Double(h) * scale).rounded()))
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: nw,
                height: nh,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? image
    }

    // MARK: - 4. photo_open

    func handlePhotoOpen(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["path"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let vm = photoHost.photoEditor

        let rawPath = try requiredPhotoString(args, "path")
        let batch = await autoBatchIndex(photoHost)
        let (resolved, _) = try resolveAllowedPhotoPath(rawPath, host: host, batch: batch)

        // Already open: opening it again would throw away the owner's undo steps.
        if vm.state.hasImage, !vm.state.loading, let current = vm.currentURL,
           AssistantPaths.samePath(current.path, resolved.path) {
            photoHost.showPro()
            return try await buildPhotoStateResponse(photoHost: photoHost)
        }

        // Refuse while Pro is busy loading, exporting, batch exporting, running Auto, or dragging a slider.
        guard !vm.state.busy && !vm.state.loading && !vm.state.exporting && !photoHost.isProBatchExporting else {
            throw AssistantError(code: .app_busy, message: "RawBoy Pro is busy loading or exporting a photo; try again shortly.")
        }
        guard !vm.isDragging else {
            throw AssistantError(code: .app_busy, message: "The user is dragging a slider in RawBoy Pro; try again shortly.")
        }

        // Flush pending Pro edits and refuse if the currently open photo's edits could not be saved.
        photoHost.flushProSidecar()
        if let unsaved = photoHost.unsavedProPhoto {
            throw AssistantError(
                code: .not_allowed,
                message: "The open photo '\(unsaved.lastPathComponent)' has edits that could not be saved to its sidecar; save or resolve that before opening another photo."
            )
        }

        // Off-main check: regular local file (never download cloud placeholders).
        let targetURL = resolved.url
        let fileProblem: AssistantError? = await Task.detached(priority: .userInitiated) {
            if CloudStatus.isOnlineOnly(targetURL) {
                return AssistantError(code: .unavailable, message: "The photo file is in the cloud and not downloaded on this Mac.")
            }
            guard AssistantPaths.statEntry(atPath: resolved.path) == .regular else {
                return AssistantError(code: .not_found, message: "Photo file does not exist or is not a regular file.")
            }
            return nil
        }.value
        if let fileProblem { throw fileProblem }

        // Re-check busy/dragging/unsaved after off-main stat.
        try checkStillAllowed(host: host, work: VideoWork())
        guard !vm.state.busy && !vm.state.loading && !vm.state.exporting && !photoHost.isProBatchExporting && !vm.isDragging else {
            throw AssistantError(code: .app_busy, message: "RawBoy Pro became busy; try again shortly.")
        }
        photoHost.flushProSidecar()
        if let unsaved = photoHost.unsavedProPhoto {
            throw AssistantError(
                code: .not_allowed,
                message: "The open photo '\(unsaved.lastPathComponent)' has edits that could not be saved to its sidecar."
            )
        }

        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: opening \(resolved.lastComponent)", work: work)
        defer { host.endCall(callToken) }

        let prevToken = vm.photoToken
        let prevNoticeID = vm.notices.last?.id
        photoHost.openPhotoInPro(targetURL)

        // Wait until `vm.open` finishes loading (or fails), within the 45 s tool cap.
        let deadline = Date().addingTimeInterval(Self.photoOpenTimeoutSeconds)
        while vm.state.loading {
            try checkStillAllowed(host: host, work: work)
            if Date() >= deadline {
                throw AssistantError(code: .unavailable, message: "Timed out waiting for '\(resolved.lastComponent)' to open in Pro.")
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }

        try checkStillAllowed(host: host, work: work)

        if vm.state.hasImage,
           vm.photoToken != prevToken,
           let cur = vm.currentURL,
           AssistantPaths.samePath(cur.path, resolved.path) {
            return try await buildPhotoStateResponse(photoHost: photoHost)
        }

        let detail: String
        if let last = vm.notices.last, last.id != prevNoticeID, last.level == .critical {
            detail = last.text
        } else {
            detail = "The file could not be decoded as a photo."
        }
        throw AssistantError(code: .failed, message: "Could not open '\(resolved.lastComponent)': \(detail)")
    }
}
