import CoreGraphics
import Foundation
import ImageIO
import RawBoyEngine
import UniformTypeIdentifiers

/**
 * Narrow interface to the open photo editor (Pro) and its OK-for-Claude store so `AssistantHandler`
 * stays decoupled from `DesktopModel` and compiles into `RawBoyEngineTestsMac`.
 */
@MainActor
protocol AssistantPhotoHosting: AnyObject {
    var photoEditor: EditorViewModel { get }
    var autoBatch: AutoViewModel? { get }
    var photoChecks: PhotoClaudeCheckStore { get }
    var photoMacID: String { get }
    var isProBatchExporting: Bool { get }
    var photoPresets: [Preset] { get }
    var unsavedProPhoto: URL? { get }
    func flushPendingSidecars()
    func flushProSidecar()
    func openPhotoInPro(_ url: URL)
    /** Puts Pro in front with the photo it already has. */
    func showPro()
    @discardableResult
    func addPhotosToAutoWithoutSwitching(_ urls: [URL], as mode: ImportMode) async -> [URL]
    func noteAutoMarksChanged()
}

extension AssistantPhotoHosting {
    var autoBatch: AutoViewModel? { nil }
    var isProBatchExporting: Bool { false }
    var photoPresets: [Preset] { photoEditor.presets }
    var unsavedProPhoto: URL? { nil }
    func flushPendingSidecars() { photoEditor.persistence?.flush() }
    func flushProSidecar() { photoEditor.persistence?.flush() }
    func openPhotoInPro(_ url: URL) { photoEditor.open(url) }
    func showPro() {}
    @discardableResult
    func addPhotosToAutoWithoutSwitching(_ urls: [URL], as mode: ImportMode) async -> [URL] {
        guard let auto = autoBatch else { return [] }
        return await auto.addNow(urls, as: mode, sidecarOnly: mode == .plain)
    }
    func noteAutoMarksChanged() {}
}

/**
 * Photo MCP tool handlers (`photo_state`, `photo_catalog`, `photo_edit`, `photo_undo`, `photo_export`, `photo_look`)
 * and shared helpers for `rawboy_status`. Kept separate from `AssistantHandler.swift`.
 */
@MainActor
extension AssistantHandler {
    nonisolated private static let photoLookQuality = 0.82
    nonisolated private static let photoLookMaxBytes = 4 * 1024 * 1024

    /** Compact photo summary appended to `rawboy_status` when a photo is open in Pro. */
    func photoStatusSummary(for host: AssistantHost) -> (open: Bool, summary: AssistantJSON?) {
        guard let photoHost = host.photoHost else { return (false, nil) }
        let vm = photoHost.photoEditor
        guard vm.state.hasImage, let token = vm.photoToken, let name = vm.state.fileName else {
            return (false, nil)
        }
        return (true, .object([
            "photo": .string(token.uuidString),
            "name": .string(name),
            "revision": .int(vm.revision),
            "busy": .bool(vm.state.busy || vm.session.isHealingOrRetouching),
            "is_dragging": .bool(vm.isDragging),
        ]))
    }

    // MARK: - 1. photo_state

    func handlePhotoState(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: [])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        return try await buildPhotoStateResponse(photoHost: photoHost)
    }

    // MARK: - 2. photo_catalog

    func handlePhotoCatalog(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["kind"])
        let host = try requireHostForPhoto()
        let kind: String?
        if let raw = args["kind"], raw != .null {
            guard let s = raw.stringValue, AssistantPhotoSchema.photoCatalogKinds.contains(s) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Invalid 'kind' for photo_catalog.",
                    allowed: AssistantPhotoSchema.photoCatalogKinds
                )
            }
            kind = s
        } else {
            kind = nil
        }

        let needsLuts = (kind == nil || kind == "luts")
        let luts: LutLibrary
        if needsLuts {
            luts = await Task.detached(priority: .userInitiated) { LutRepository.library() }.value
        } else {
            luts = LutLibrary()
        }
        let presets = host.photoHost?.photoPresets ?? []
        return AssistantPhotoEdits.catalogJSON(kind: kind, luts: luts, presets: presets)
    }

    // MARK: - 3. photo_edit

    func handlePhotoEdit(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photo", "expected_revision", "label", "operations"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let vm = photoHost.photoEditor

        let requestedToken = try requiredPhotoToken(args)
        let expectedRevision = try requiredPhotoInt(args, "expected_revision")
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
        guard let rawOps = args["operations"]?.arrayValue else {
            throw AssistantError(code: .invalid, message: "Argument 'operations' must be an array of edit operations.")
        }

        // Strict syntax & schema validation first (before waiting for drags or running Auto analysis).
        let ops = try AssistantPhotoEdits.parseOperations(rawOps)

        let callWork = VideoWork()
        let displayLabel = "Claude: \(cleanLabel)"
        let callToken = host.beginCall(label: displayLabel, work: callWork)
        defer { host.endCall(callToken) }

        try await waitForPhotoQuiet(host: host, vm: vm, expectedToken: requestedToken, work: callWork)
        let open = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: expectedRevision)

        // Run Pro's Auto develop analysis off-main if any operation asks for `auto`.
        let needsAuto = ops.contains { if case .auto = $0 { return true }; return false }
        let autoDevelop: DevelopParams?
        if needsAuto {
            guard let computed = await vm.computeAutoDevelop() else {
                throw AssistantError(code: .unavailable, message: "Could not analyse the open photo for Auto develop.")
            }
            autoDevelop = computed
            try checkStillAllowed(host: host, work: callWork)
            try await waitForPhotoQuiet(host: host, vm: vm, expectedToken: requestedToken, work: callWork)
            _ = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: expectedRevision)
        } else {
            autoDevelop = nil
        }

        // Apply operations on a working copy (pure, off-main where WB sampling runs).
        let startParams = vm.paramsSnapshotWithAutoDenoise()
        let defaults = vm.state.defaults
        let presets = photoHost.photoPresets
        let baseCopy = vm.session.base
        let lensInfo = vm.session.lensInfo
        let imgW = open.imageWidth
        let imgH = open.imageHeight

        let execution: AssistantPhotoEdits.ExecutionResult = try await Task.detached(priority: .userInitiated) {
            let ctx = AssistantPhotoEdits.ExecutionContext(
                defaults: defaults,
                imageWidth: imgW,
                imageHeight: imgH,
                presets: presets,
                autoDevelop: autoDevelop,
                solveAutoWB: { working, rect in
                    guard let baseCopy else { return nil }
                    let lens = LensTransform(info: lensInfo, params: working)
                    return WhitePicker.area(
                        base: baseCopy, imageWidth: imgW, imageHeight: imgH,
                        lens: lens, rect: rect,
                        asShotKelvin: defaults.temperature, asShotTint: defaults.tint
                    )
                }
            )
            let result = try AssistantPhotoEdits.apply(ops, to: startParams, context: ctx)

            // Verify every requested LUT and film stock actually loads before committing anything.
            let known: Set<String> = result.lutsToVerify.isEmpty ? [] : {
                let library = LutRepository.library()
                return Set((library.bundled + library.user).map(\.id))
            }()
            for lutID in result.lutsToVerify {
                // Only LUTs that photo_catalog could list: an id with a path in it must not make RawBoy read another file.
                guard known.contains(lutID) || known.contains(RetiredLooks.lut(lutID)) else {
                    throw AssistantError(code: .not_found, message: "No LUT with id '\(lutID)'. See photo_catalog.")
                }
                do {
                    _ = try LutLoader.load(lutID)
                } catch {
                    throw AssistantError(code: .not_found, message: "Could not load LUT '\(lutID)': \(error.localizedDescription)")
                }
            }
            for filmID in result.filmsToVerify {
                do {
                    guard let stock = try FilmStocks.byId(filmID) else {
                        throw AssistantError(code: .not_found, message: "Unknown film stock '\(filmID)'.")
                    }
                    _ = try FilmStocks.load(stock)
                } catch let err as AssistantError {
                    throw err
                } catch {
                    throw AssistantError(code: .failed, message: "Could not load film stock '\(filmID)': \(error.localizedDescription)")
                }
            }
            return result
        }.value

        // Final re-check after off-main work before mutating live EditorViewModel.
        try checkStillAllowed(host: host, work: callWork)
        try await waitForPhotoQuiet(host: host, vm: vm, expectedToken: requestedToken, work: callWork)
        _ = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: expectedRevision)

        // Commit as ONE labelled undo step (synchronous autoDenoise, no late task).
        let beforeParams = vm.state.params
        try AssistantPhotoEdits.verifyProtectedUnchanged(
            before: beforeParams,
            after: execution.params,
            allowPerspectiveTransform: execution.allowPerspectiveTransform
        )
        vm.commitAssistant(execution.params, label: displayLabel, autoDenoiseOverride: execution.autoDenoiseOverride)

        // Re-check OK-for-Claude status after applying.
        let newParams = vm.state.params
        let url = open.url
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks
        let okForClaude: Bool = await Task.detached(priority: .userInitiated) {
            let stamp = VideoFileStamp.read(atPath: url.path)
            return checks.isValid(
                url: url, params: newParams, defaults: defaults,
                lensfunLabel: lensfunLabel, stamp: stamp, macID: macID
            )
        }.value

        var resp: [String: AssistantJSON] = [
            "photo": .string(open.token.uuidString),
            "revision": .int(vm.revision),
            "label": .string(displayLabel),
            "changed": .bool(newParams != beforeParams),
            "can_undo_claude": .bool(vm.canUndoAssistant),
            "ok_for_claude": .bool(okForClaude),
        ]
        if !execution.omittedPresetGroups.isEmpty {
            resp["omitted_groups"] = .array(execution.omittedPresetGroups.map { .string($0) })
        }
        if !execution.warnings.isEmpty {
            resp["warnings"] = .array(execution.warnings.map { .string($0) })
        }
        return .object(resp)
    }

    // MARK: - 4. photo_undo

    func handlePhotoUndo(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photo", "expected_revision"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let vm = photoHost.photoEditor

        let requestedToken = try requiredPhotoToken(args)
        let expectedRevision = try requiredPhotoInt(args, "expected_revision")

        let callWork = VideoWork()
        let callToken = host.beginCall(label: "Claude: undoing photo edit", work: callWork)
        defer { host.endCall(callToken) }

        try await waitForPhotoQuiet(host: host, vm: vm, expectedToken: requestedToken, work: callWork)
        let open = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: expectedRevision)

        guard vm.state.canUndo else {
            throw AssistantError(code: .not_allowed, message: "Nothing to undo on this photo.")
        }
        guard vm.canUndoAssistant else {
            throw AssistantError(
                code: .not_allowed,
                message: "The newest edit on this photo was not made by Claude; ask the user to undo with ⌘Z."
            )
        }
        // Belt-and-suspenders: verify undoing will not alter any protected field (Censor, healing, masks, etc.).
        if let targetParams = vm.peekUndoParams {
            try AssistantPhotoEdits.verifyProtectedUnchanged(
                before: vm.state.params,
                after: targetParams,
                allowPerspectiveTransform: true
            )
        }

        let undoneLabel = vm.undoLabel ?? "Claude edit"
        vm.undo()

        return .object([
            "photo": .string(open.token.uuidString),
            "revision": .int(vm.revision),
            "undone": .string(undoneLabel),
            "can_undo_claude": .bool(vm.canUndoAssistant),
        ])
    }

    // MARK: - 5. photo_export (shared export helpers reused by photo_batch_export)

    struct ParsedPhotoExportOptions: Sendable {
        let formatStr: String
        let format: ExportFormat
        let settings: ExportSettings
        let customName: String?
    }

    struct PhotoExportSnapshotItem: Sendable {
        let photoURL: URL
        let sourceName: String
        let rawParams: DevelopParams
        let defaults: DevelopParams
        let lensfunLabel: String?
        let lensfunCopy: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)?
        let desiredBaseName: String
        let captureDate: String?
    }

    struct PhotoExportOutcome: Sendable {
        let fileName: String
        let width: Int
        let height: Int
        let bytes: Int
        let okForClaude: Bool
    }

    func parsePhotoExportOptions(_ args: [String: AssistantJSON], allowName: Bool) throws -> ParsedPhotoExportOptions {
        let formatStr: String
        if let raw = args["format"], raw != .null {
            guard let s = raw.stringValue, AssistantPhotoSchema.photoExportFormats.contains(s) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Invalid 'format'.",
                    allowed: AssistantPhotoSchema.photoExportFormats
                )
            }
            formatStr = s
        } else {
            formatStr = "jpeg"
        }
        let format: ExportFormat = switch formatStr {
        case "heic": .heic
        case "tiff": .tiff
        default: .jpeg
        }

        var quality = 92
        if let rawQ = args["quality"], rawQ != .null {
            guard format.isLossy else {
                throw AssistantError(code: .invalid, message: "Argument 'quality' is only valid for 'jpeg' and 'heic' formats.")
            }
            guard let q = rawQ.intValue,
                  q >= AssistantPhotoSchema.photoExportQualityMin && q <= AssistantPhotoSchema.photoExportQualityMax
            else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'quality' must be an integer between \(AssistantPhotoSchema.photoExportQualityMin) and \(AssistantPhotoSchema.photoExportQualityMax)."
                )
            }
            quality = q
        }

        var bitDepth = 16
        if let rawBits = args["bit_depth"], rawBits != .null {
            guard format == .tiff else {
                throw AssistantError(code: .invalid, message: "Argument 'bit_depth' is only valid for 'tiff' format.")
            }
            guard let b = rawBits.intValue, AssistantPhotoSchema.photoExportTiffBits.contains(b) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'bit_depth' must be 8 or 16.",
                    allowed: AssistantPhotoSchema.photoExportTiffBits.map(String.init)
                )
            }
            bitDepth = b
        }

        var maxLongSide: Int?
        if let rawSide = args["long_side"], rawSide != .null {
            guard let side = rawSide.intValue, ExportSettings.longSideRange.contains(side) else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'long_side' must be an integer in \(ExportSettings.longSideRange.lowerBound)...\(ExportSettings.longSideRange.upperBound)."
                )
            }
            maxLongSide = side
        }

        var customName: String?
        if allowName, let rawName = args["name"], rawName != .null {
            guard let s = rawName.stringValue else {
                throw AssistantError(code: .invalid, message: "Argument 'name' must be a string.")
            }
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= AssistantPhotoSchema.maxExportNameLength else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'name' must be 1 to \(AssistantPhotoSchema.maxExportNameLength) characters."
                )
            }
            guard !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("\0"),
                  !trimmed.hasPrefix("."), trimmed != "..", trimmed != "."
            else {
                throw AssistantError(code: .invalid, message: "Argument 'name' must be a plain file name without path separators or leading dots.")
            }
            customName = trimmed
        }

        var mutableSettings = ExportSettings()
        mutableSettings.format = format
        mutableSettings.jpegQuality = quality
        mutableSettings.tiffBits = bitDepth
        mutableSettings.maxLongSide = maxLongSide
        mutableSettings.includeLocation = true
        return ParsedPhotoExportOptions(formatStr: formatStr, format: format, settings: mutableSettings, customName: customName)
    }

    /**
     * Shared off-main exporter used by both `photo_export` and `photo_batch_export`.
     * Opens an isolated `PhotoSession`, heals/retouches/renders the immutable snapshot, writes to a hidden
     * temp file in [folderPath] and atomically moves into a free name without ever overwriting.
     */
    nonisolated static func exportOnePhotoSnapshot(
        item: PhotoExportSnapshotItem,
        folderPath: String,
        exportSettings: ExportSettings,
        macID: String,
        checks: PhotoClaudeCheckStore,
        approvals: AssistantFolderApprovals,
        work: VideoWork,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> PhotoExportOutcome {
        try work.check()
        guard approvals.isAllowedOffMain(folderPath) else {
            throw AssistantError(code: .not_allowed, message: "Folder is no longer approved for Claude.")
        }
        guard !Self.isCloudPlaceholder(item.photoURL) else {
            throw AssistantError(code: .unavailable, message: "The photo file is in the cloud and not downloaded on this Mac.")
        }
        let stamp = VideoFileStamp.read(atPath: item.photoURL.path)
        guard stamp != nil else {
            throw AssistantError(code: .unavailable, message: "The photo file is missing or offline.")
        }
        let okForClaude = checks.isValid(
            url: item.photoURL, params: item.rawParams, defaults: item.defaults,
            lensfunLabel: item.lensfunLabel, stamp: stamp, macID: macID
        )

        var itemSettings = exportSettings
        if let captureDate = item.captureDate {
            itemSettings.captureDate = captureDate
        }
        let effectiveParams = EditSections.effective(item.rawParams, defaults: item.defaults)
        let session = await MainActor.run {
            PhotoSession(lutCacheSize: 2, filmLoader: { try await Self.loadPhotoFilm($0) }, onMessage: { _ in })
        }
        defer {
            Task { @MainActor in session.close() }
        }

        try work.check()
        onProgress(0.1)
        _ = try await session.open(item.photoURL, stops: true) { _ in effectiveParams }
        try work.check()
        if let lensfunCopy = item.lensfunCopy {
            await MainActor.run { session.setLensfun(lensfunCopy) }
        }

        onProgress(0.25)
        await session.healNow()
        try work.check()

        let tempStem = ".rawboy-tmp-\(UUID().uuidString)"
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        let desiredURL = folderURL.appendingPathComponent("\(item.desiredBaseName).\(itemSettings.format.fileExtension)")
        let tempFile = try await session.export(
            effectiveParams,
            defaults: item.defaults,
            sourceName: tempStem,
            settings: itemSettings,
            naming: OutputNaming(suffix: ""),
            directory: folderURL,
            stops: true
        ) { p in
            if !work.isCancelled {
                onProgress(0.3 + 0.65 * Double(p))
            }
        }

        var moved = false
        defer {
            if !moved { _ = Darwin.unlink(tempFile.path) }
        }
        try work.check()
        let finalURL = try AssistantPaths.moveIntoFreeURL(
            from: tempFile,
            desired: desiredURL,
            canProceed: { approvals.isAllowedOffMain(folderPath) && !work.isCancelled }
        )
        moved = true

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.intValue ?? 0
        let finalSettings = itemSettings
        let outSize: (Int, Int) = await MainActor.run {
            let lens = session.lensFor(effectiveParams)
            return finalSettings.outputSize(lens.outputWidth, lens.outputHeight)
        }
        onProgress(1.0)
        return PhotoExportOutcome(
            fileName: finalURL.lastPathComponent,
            width: outSize.0,
            height: outSize.1,
            bytes: fileSize,
            okForClaude: okForClaude
        )
    }

    func handlePhotoExport(_ args: [String: AssistantJSON]) async throws -> AssistantJSON {
        try validatePhotoKeys(args, allowed: ["photo", "folder", "format", "quality", "long_side", "bit_depth", "name"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)
        let vm = photoHost.photoEditor

        let requestedToken = try requiredPhotoToken(args)
        let rawFolder = try requiredPhotoString(args, "folder")
        let options = try parsePhotoExportOptions(args, allowName: true)

        let open = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: nil)
        guard !vm.state.exporting && !photoHost.isProBatchExporting else {
            throw AssistantError(code: .app_busy, message: "An export is already running in Pro; wait until it finishes.")
        }
        guard host.jobs.activeCount < AssistantJobs.maxRunning else {
            throw AssistantError(code: .app_busy, message: "At most \(AssistantJobs.maxRunning) assistant jobs may run at once.")
        }

        // Check folder approval (non-modal request in the window if unapproved).
        let folderResolved = try resolveAndApproveExportFolder(rawFolder, host: host)
        let folderPath = folderResolved.path
        let folderKind = await Task.detached(priority: .userInitiated) {
            AssistantPaths.statEntry(atPath: folderPath)
        }.value
        guard folderKind == .directory else {
            throw AssistantError(code: .not_found, message: "Destination folder does not exist or is not a folder.")
        }

        // Immutable snapshot of the open photo at call time (does not touch user's exportSettings, lastExport or UI).
        let sourceName = open.fileName
        let snapshotRevision = vm.revision
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let lensfunCopy: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)? =
            lensfunLabel.map { (vm.session.lensInfo.warp, vm.session.lensInfo.vignette, $0) }
        let desiredBaseName: String
        if let customName = options.customName {
            desiredBaseName = OutputNaming.baseNameOf(customName)
        } else {
            desiredBaseName = "\(OutputNaming.baseNameOf(sourceName))-rawboy"
        }
        let item = PhotoExportSnapshotItem(
            photoURL: open.url,
            sourceName: sourceName,
            rawParams: vm.paramsSnapshotWithAutoDenoise(),
            defaults: vm.state.defaults,
            lensfunLabel: lensfunLabel,
            lensfunCopy: lensfunCopy,
            desiredBaseName: desiredBaseName,
            captureDate: nil
        )
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks
        let approvals = host.approvals
        let jobs = host.jobs
        let exportSettings = options.settings
        let formatStr = options.formatStr

        let job = jobs.start(kind: "photo_export", label: "exporting \(sourceName)") { jobID, work in
            let outcome = try await Self.exportOnePhotoSnapshot(
                item: item,
                folderPath: folderPath,
                exportSettings: exportSettings,
                macID: macID,
                checks: checks,
                approvals: approvals,
                work: work
            ) { p in
                if !work.isCancelled {
                    jobs.updateProgress(id: jobID, progress: p, detail: "exporting \(sourceName)")
                }
            }

            var out: [String: AssistantJSON] = [
                "file": .string(outcome.fileName),
                "format": .string(formatStr),
                "size": .array([.int(outcome.width), .int(outcome.height)]),
                "bytes": .int(outcome.bytes),
                "revision": .int(snapshotRevision),
                "ok_for_claude": .bool(outcome.okForClaude),
            ]
            if !outcome.okForClaude {
                out["unmarked_for_claude"] = .bool(true)
                out["warning"] = .string("This photo is not marked OK for Claude.")
            }
            return .object(out)
        }

        return .object([
            "job": .string(job.id),
            "state": .string(job.state.rawValue),
        ])
    }

    // MARK: - 6. photo_look

    func handlePhotoLook(_ args: [String: AssistantJSON]) async throws -> (AssistantJSON, AssistantImagePayload) {
        try validatePhotoKeys(args, allowed: ["photo", "path", "expected_revision", "long_side", "region"])
        let host = try requireHostForPhoto()
        let photoHost = try requirePhotoHost(host)

        let hasPhoto = args["photo"] != nil && args["photo"] != .null
        let hasPath = args["path"] != nil && args["path"] != .null
        guard hasPhoto != hasPath else {
            throw AssistantError(
                code: .invalid,
                message: "Pass exactly one of 'photo' (open Pro photo token) or 'path' (photo in Auto's batch)."
            )
        }

        if hasPath {
            if let rawRev = args["expected_revision"], rawRev != .null {
                throw AssistantError(code: .invalid, message: "Argument 'expected_revision' is only valid with 'photo', not 'path'.")
            }
            return try await handleAutoPhotoLook(args, host: host, photoHost: photoHost)
        }

        let vm = photoHost.photoEditor

        guard host.picturesAllowed else {
            throw AssistantError(code: .not_allowed, message: Self.picturesOffMessage)
        }

        let requestedToken = try requiredPhotoToken(args)
        let expectedRevision: Int?
        if let rawRev = args["expected_revision"], rawRev != .null {
            guard let r = rawRev.intValue else {
                throw AssistantError(code: .invalid, message: "Argument 'expected_revision' must be an integer.")
            }
            expectedRevision = r
        } else {
            expectedRevision = nil
        }

        let (longSide, region) = try parsePhotoLookOptions(args)

        let open = try requireMatchingPhoto(vm, token: requestedToken, expectedRevision: expectedRevision)

        // Take ONE immutable snapshot of url, params, defaults, lensfun and revision.
        let url = open.url
        let startToken = open.token
        let startRevision = vm.revision
        let rawParams = vm.paramsSnapshotWithAutoDenoise()
        let defaults = vm.state.defaults
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let lensfunCopy: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)? =
            lensfunLabel.map { (vm.session.lensInfo.warp, vm.session.lensInfo.vignette, $0) }
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks

        let renderParams = try computeLookRenderParams(
            rawParams: rawParams,
            region: region,
            baseLens: vm.lensFor(EditSections.effective(rawParams, defaults: defaults))
        )

        let work = VideoWork()
        let callToken = host.beginCall(label: "Claude: looking at \(open.fileName)", work: work)
        defer { host.endCall(callToken) }

        let renderOutcome = try await runPhotoLookWithTimeout(
            host: host,
            url: url,
            rawParams: rawParams,
            renderParams: renderParams,
            defaults: defaults,
            lensfunLabel: lensfunLabel,
            lensfunCopy: lensfunCopy,
            longSide: longSide,
            macID: macID,
            checks: checks,
            work: work
        )

        guard vm.photoToken == startToken else {
            throw AssistantError(code: .stale, message: "Another photo was opened while rendering; no picture was sent.")
        }
        let stampAfter = renderOutcome.stampAfter
        let stillMarked: Bool = await Task.detached(priority: .userInitiated) {
            checks.isValid(
                url: url, params: rawParams, defaults: defaults,
                lensfunLabel: lensfunLabel, stamp: stampAfter, macID: macID
            )
        }.value
        guard stillMarked else {
            throw AssistantError(code: .not_allowed, message: "OK for Claude was taken back while rendering; no picture was sent.")
        }

        var meta: [String: AssistantJSON] = [
            "photo": .string(startToken.uuidString),
            "revision": .int(startRevision),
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

    func parsePhotoLookOptions(_ args: [String: AssistantJSON]) throws -> (longSide: Int, region: CropRect?) {
        let longSide: Int
        if let rawSide = args["long_side"], rawSide != .null {
            guard let s = rawSide.intValue,
                  s >= AssistantPhotoSchema.photoLookMinSide && s <= AssistantPhotoSchema.photoLookMaxSide
            else {
                throw AssistantError(
                    code: .invalid,
                    message: "Argument 'long_side' must be an integer between \(AssistantPhotoSchema.photoLookMinSide) and \(AssistantPhotoSchema.photoLookMaxSide)."
                )
            }
            longSide = s
        } else {
            longSide = AssistantPhotoSchema.photoLookMaxSide
        }

        let region: CropRect?
        if let rawRegion = args["region"], rawRegion != .null {
            region = try AssistantPhotoEdits.parseRect(rawRegion, field: "region", index: nil)
        } else {
            region = nil
        }
        return (longSide, region)
    }

    func computeLookRenderParams(
        rawParams: DevelopParams,
        region: CropRect?,
        baseLens: LensTransform
    ) throws -> DevelopParams {
        guard let region else { return rawParams }
        let baseCrop = rawParams.crop
        let subCrop = CropRect(
            baseCrop.left + region.left * baseCrop.width,
            baseCrop.top + region.top * baseCrop.height,
            baseCrop.left + region.right * baseCrop.width,
            baseCrop.top + region.bottom * baseCrop.height
        )
        let regW = Double(region.width) * Double(baseLens.outputWidth)
        let regH = Double(region.height) * Double(baseLens.outputHeight)
        guard regW >= 16 && regH >= 16 else {
            throw AssistantError(code: .invalid, message: "Requested 'region' is too small (\(Int(regW.rounded()))×\(Int(regH.rounded())) px; minimum 16×16 px).")
        }
        return rawParams.withCrop(subCrop)
    }

    func runPhotoLookWithTimeout(
        host: AssistantHost,
        url: URL,
        rawParams: DevelopParams,
        renderParams: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?,
        lensfunCopy: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)?,
        longSide: Int,
        macID: String,
        checks: PhotoClaudeCheckStore,
        work: VideoWork
    ) async throws -> (jpeg: Data, width: Int, height: Int, stampAfter: VideoFileStamp) {
        let timeoutSeconds = self.photoLookTimeoutSeconds
        let timedOut = PhotoLookCancelFlag()
        let timeoutTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, timeoutSeconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            timedOut.set()
            work.cancel()
        }
        defer { timeoutTask.cancel() }

        let renderOutcome: (jpeg: Data, width: Int, height: Int, stampAfter: VideoFileStamp)
        do {
            renderOutcome = try await withTaskCancellationHandler {
                try await Self.checkAndRenderPhotoLook(
                    url: url,
                    rawParams: rawParams,
                    renderParams: renderParams,
                    defaults: defaults,
                    lensfunLabel: lensfunLabel,
                    lensfunCopy: lensfunCopy,
                    longSide: longSide,
                    macID: macID,
                    checks: checks,
                    work: work
                )
            } onCancel: {
                work.cancel()
            }
        } catch let err as AssistantError {
            if timedOut.isSet {
                throw AssistantError(code: .unavailable, message: "photo_look timed out before finishing healing, retouch or rendering; no picture was sent.")
            }
            throw err
        } catch is CancellationError {
            if timedOut.isSet {
                throw AssistantError(code: .unavailable, message: "photo_look timed out before finishing healing, retouch or rendering; no picture was sent.")
            }
            if host.isStopped {
                throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
            }
            throw AssistantError(code: .failed, message: "photo_look was cancelled.")
        } catch {
            if timedOut.isSet {
                throw AssistantError(code: .unavailable, message: "photo_look timed out before finishing healing, retouch or rendering; no picture was sent.")
            }
            throw AssistantError(code: .unavailable, message: "Could not render photo_look: \(error.localizedDescription)")
        }

        if timedOut.isSet {
            throw AssistantError(code: .unavailable, message: "photo_look timed out before sending; no picture was sent.")
        }
        if work.isCancelled {
            if host.isStopped { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }
            throw AssistantError(code: .failed, message: "photo_look was cancelled.")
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
        return renderOutcome
    }

    // MARK: - Off-main photo_look render & metadata-free JPEG encoding

    private nonisolated static func checkAndRenderPhotoLook(
        url: URL,
        rawParams: DevelopParams,
        renderParams: DevelopParams,
        defaults: DevelopParams,
        lensfunLabel: String?,
        lensfunCopy: (warp: LensInfo.Warp?, vignette: LensInfo.RadialVignette?, label: String)?,
        longSide: Int,
        macID: String,
        checks: PhotoClaudeCheckStore,
        work: VideoWork
    ) async throws -> (jpeg: Data, width: Int, height: Int, stampAfter: VideoFileStamp) {
        try work.check()

        // 1. Fresh file stamp & OK-for-Claude verification BEFORE rendering.
        guard !Self.isCloudPlaceholder(url) else {
            throw AssistantError(code: .unavailable, message: "The photo file is in the cloud and not downloaded on this Mac.")
        }
        guard let stampBefore = VideoFileStamp.read(atPath: url.path) else {
            throw AssistantError(code: .unavailable, message: "The photo file is missing or offline on this Mac.")
        }
        guard checks.isValid(
            url: url, params: rawParams, defaults: defaults,
            lensfunLabel: lensfunLabel, stamp: stampBefore, macID: macID
        ) else {
            throw AssistantError(
                code: .not_allowed,
                message: "This photo is not marked OK for Claude (or its framing, lens, Censor, healing, masks or retouch changed since it was marked). Ask the user to mark it OK for Claude in Pro or Auto."
            )
        }

        // 2. Render exact immutable snapshot in a dedicated PhotoSession (waits for healing, retouch, AI denoise & Censor).
        let effectiveRender = EditSections.effective(renderParams, defaults: defaults)
        let session = await MainActor.run {
            PhotoSession(lutCacheSize: 1, filmLoader: { try await Self.loadPhotoFilm($0) }, onMessage: { _ in })
        }
        defer {
            Task { @MainActor in session.close() }
        }

        try work.check()
        _ = try await session.open(url, stops: true) { _ in effectiveRender }
        try work.check()
        if let lensfunCopy {
            await MainActor.run { session.setLensfun(lensfunCopy) }
        }
        let cgImage = try await session.renderLookCGImage(effectiveRender, defaults: defaults, maxLongSide: longSide, stops: true)
        try work.check()

        // 3. Encode sRGB JPEG in memory with ZERO metadata and ZERO file names.
        let jpeg = try encodeCleanLookJPEG(cgImage)
        try work.check()

        // 4. Re-read file stamp AFTER rendering: refuse if the file changed or vanished while rendering.
        guard let stampAfter = VideoFileStamp.read(atPath: url.path), stampAfter == stampBefore else {
            throw AssistantError(code: .not_allowed, message: "The photo file changed while rendering; no picture was sent.")
        }

        return (jpeg, cgImage.width, cgImage.height, stampAfter)
    }

    /** Encodes [image] into an sRGB JPEG in memory with zero EXIF/XMP/IPTC/comment metadata. */
    nonisolated static func encodeCleanLookJPEG(_ image: CGImage) throws -> Data {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else {
            throw AssistantError(code: .failed, message: "Could not create sRGB graphics context.")
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let srgbImage = ctx.makeImage() else {
            throw AssistantError(code: .failed, message: "Could not finalize sRGB image.")
        }

        var quality = photoLookQuality
        for _ in 0..<4 {
            guard let mutable = CFDataCreateMutable(nil, 0),
                  let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil)
            else {
                throw AssistantError(code: .failed, message: "Could not encode JPEG.")
            }
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
                kCGImageDestinationEmbedThumbnail: false,
            ]
            CGImageDestinationAddImage(dest, srgbImage, options as CFDictionary)
            guard CGImageDestinationFinalize(dest) else {
                throw AssistantError(code: .failed, message: "Could not finalize JPEG.")
            }
            let clean = AssistantLookSheet.stripMetadataSegments(from: mutable as Data)
            if clean.count <= photoLookMaxBytes || quality <= 0.55 {
                return clean
            }
            quality = max(0.55, quality - 0.1)
        }
        throw AssistantError(code: .failed, message: "Could not encode JPEG within size limit.")
    }

    // MARK: - Helpers

    private nonisolated static func loadPhotoFilm(_ id: String) async throws -> FilmData {
        try await Task.detached(priority: .userInitiated) {
            guard let stock = try FilmStocks.byId(id) else {
                throw RawImageError(message: "Unknown film stock \(id)")
            }
            return try FilmStocks.load(stock)
        }.value
    }

    private struct OpenPhotoSnapshot {
        let token: UUID
        let url: URL
        let fileName: String
        let imageWidth: Int
        let imageHeight: Int
    }

    func requirePhotoHost(_ host: AssistantHost) throws -> AssistantPhotoHosting {
        guard let photoHost = host.photoHost else {
            throw AssistantError(code: .unavailable, message: "Photo editing is unavailable in this host.")
        }
        return photoHost
    }

    func checkStillAllowed(host: AssistantHost, work: VideoWork) throws {
        if work.isCancelled {
            if host.isStopped { throw AssistantError(code: .not_allowed, message: Self.stoppedMessage) }
            throw AssistantError(code: .failed, message: "Call was cancelled.")
        }
        guard host.isAssistantEnabled else {
            throw AssistantError(code: .off, message: AssistantPreferences.offMessage)
        }
        guard !host.isStopped else {
            throw AssistantError(code: .not_allowed, message: Self.stoppedMessage)
        }
    }

    func resolveAndApproveExportFolder(_ rawFolder: String, host: AssistantHost) throws -> AssistantPaths.ResolvedPath {
        let resolved: AssistantPaths.ResolvedPath
        do {
            resolved = try AssistantPaths.resolve(rawFolder)
        } catch {
            throw AssistantError(code: .invalid, message: error.localizedDescription)
        }
        switch host.approvals.requestApproval(for: resolved.path) {
        case .alreadyApproved:
            return resolved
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

    func validatePhotoKeys(_ args: [String: AssistantJSON], allowed: [String]) throws {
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

    func requiredPhotoString(_ args: [String: AssistantJSON], _ key: String) throws -> String {
        guard let raw = args[key], raw != .null else {
            throw AssistantError(code: .invalid, message: "Missing required argument '\(key)'.")
        }
        guard let s = raw.stringValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a string.")
        }
        return s
    }

    func requiredPhotoInt(_ args: [String: AssistantJSON], _ key: String) throws -> Int {
        guard let raw = args[key], raw != .null else {
            throw AssistantError(code: .invalid, message: "Missing required integer argument '\(key)'.")
        }
        guard let i = raw.intValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be an integer.")
        }
        return i
    }

    func optionalPhotoBool(_ args: [String: AssistantJSON], _ key: String) throws -> Bool? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let b = raw.boolValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a boolean.")
        }
        return b
    }

    func optionalPhotoInt(_ args: [String: AssistantJSON], _ key: String) throws -> Int? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let i = raw.intValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be an integer.")
        }
        return i
    }

    func optionalPhotoString(_ args: [String: AssistantJSON], _ key: String) throws -> String? {
        guard let raw = args[key], raw != .null else { return nil }
        guard let s = raw.stringValue else {
            throw AssistantError(code: .invalid, message: "Argument '\(key)' must be a string.")
        }
        return s
    }

    /** True when [url] is an undownloaded cloud placeholder (never read or downloaded by any tool). */
    nonisolated static func isCloudPlaceholder(_ url: URL, values: URLResourceValues? = nil) -> Bool {
        let vals = values ?? (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))
        if let status = vals?.ubiquitousItemDownloadingStatus, status == .notDownloaded { return true }
        var st = Darwin.stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        return (st.st_flags & 0x4000_0000) != 0  // SF_DATALESS
    }

    /** Builds a live `photo_state` response for the photo currently open in Pro (shared by `photo_state` and `photo_open`). */
    func buildPhotoStateResponse(photoHost: AssistantPhotoHosting) async throws -> AssistantJSON {
        let vm = photoHost.photoEditor
        let open = try requireOpenPhoto(vm)
        let url = open.url
        let rawParams = vm.paramsSnapshotWithAutoDenoise()
        let defaults = vm.state.defaults
        let lensfunLabel = vm.session.lensInfo.lensfunLabel
        let macID = photoHost.photoMacID
        let checks = photoHost.photoChecks

        let okForClaude: Bool = await Task.detached(priority: .userInitiated) {
            let stamp = VideoFileStamp.read(atPath: url.path)
            return checks.isValid(
                url: url, params: rawParams, defaults: defaults,
                lensfunLabel: lensfunLabel, stamp: stamp, macID: macID
            )
        }.value

        let lens = vm.lensFor(EditSections.effective(rawParams, defaults: defaults))
        let lensName: String
        if !vm.session.lensInfo.lensName.isEmpty {
            lensName = vm.session.lensInfo.lensName
        } else if let model = vm.session.metadata?.lensModel, !model.isEmpty {
            lensName = model
        } else {
            lensName = vm.session.lensInfo.lensfunLabel ?? ""
        }
        return AssistantPhotoEdits.photoStateJSON(
            token: open.token,
            fileName: open.fileName,
            width: open.imageWidth,
            height: open.imageHeight,
            outputWidth: lens.outputWidth,
            outputHeight: lens.outputHeight,
            lensName: lensName,
            iso: vm.session.iso,
            busy: vm.state.busy || vm.session.isHealingOrRetouching,
            revision: vm.revision,
            canUndoClaude: vm.canUndoAssistant,
            undoLabel: vm.undoLabel,
            okForClaude: okForClaude,
            params: rawParams,
            defaults: defaults
        )
    }

    private func requireOpenPhoto(_ vm: EditorViewModel) throws -> OpenPhotoSnapshot {
        if vm.state.loading && !vm.state.hasImage {
            throw AssistantError(code: .app_busy, message: "A photo is currently opening in Pro; try again shortly.")
        }
        guard vm.state.hasImage,
              let token = vm.photoToken,
              let url = vm.currentURL,
              let name = vm.state.fileName,
              let raw = vm.session.rawImage
        else {
            throw AssistantError(code: .not_found, message: "No photo is open in RawBoy Pro.")
        }
        return OpenPhotoSnapshot(token: token, url: url, fileName: name, imageWidth: raw.width, imageHeight: raw.height)
    }

    private func requireMatchingPhoto(
        _ vm: EditorViewModel,
        token: UUID,
        expectedRevision: Int?
    ) throws -> OpenPhotoSnapshot {
        let open = try requireOpenPhoto(vm)
        guard open.token == token else {
            throw AssistantError(
                code: .stale,
                message: "A different photo is now open in RawBoy Pro; call photo_state again."
            )
        }
        if vm.state.busy {
            throw AssistantError(code: .app_busy, message: "RawBoy Pro is busy right now; try again shortly.")
        }
        if let expectedRevision, vm.revision != expectedRevision {
            throw AssistantError(
                code: .stale,
                message: "Photo revision mismatch (expected \(expectedRevision), current \(vm.revision)); call photo_state again."
            )
        }
        return open
    }

    private func waitForPhotoQuiet(
        host: AssistantHost,
        vm: EditorViewModel,
        expectedToken: UUID,
        work: VideoWork
    ) async throws {
        guard vm.isDragging else { return }
        let deadline = Date().addingTimeInterval(self.photoDragWaitSeconds)
        while vm.isDragging {
            try checkStillAllowed(host: host, work: work)
            if vm.photoToken != expectedToken {
                throw AssistantError(code: .stale, message: "A different photo was opened while waiting; call photo_state again.")
            }
            if Date() >= deadline {
                throw AssistantError(code: .app_busy, message: "The user is dragging a slider in RawBoy Pro; try again shortly.")
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    private func requiredPhotoToken(_ args: [String: AssistantJSON]) throws -> UUID {
        let s = try requiredPhotoString(args, "photo")
        guard let uuid = UUID(uuidString: s) else {
            throw AssistantError(code: .stale, message: "Invalid or stale photo token '\(s)'; call photo_state again.")
        }
        return uuid
    }
}

private final class PhotoLookCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var isSet: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
