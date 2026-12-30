import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
@testable import RawBoyEngine
import UniformTypeIdentifiers
import ViewerFiles
import enum RawBoyBrowseKit.Flag
import struct RawBoyBrowseKit.PhotoSidecar
import struct RawBoyBrowseKit.Rating
import enum RawBoyBrowseKit.XmpSidecar
import XCTest

@MainActor
private final class BatchPhotoTestHost: AssistantHost, AssistantPhotoHosting {
    var instanceID = "photo-batch-test-1"
    var modeName = "browse"
    let videoModel: VideoEditorModel
    let photoEditor: EditorViewModel
    let autoModel: AutoViewModel
    var autoBatch: AutoViewModel? { autoModel }
    let photoChecks: PhotoClaudeCheckStore
    let photoMacID: String
    var isProBatchExporting = false
    var unsavedProPhoto: URL?
    var customPresets: [Preset]?
    var photoPresets: [Preset] { customPresets ?? photoEditor.presets }

    let jobs = AssistantJobs()
    let approvals: AssistantFolderApprovals
    var mediaFinder: any AssistantMediaFinding = DefaultAssistantMediaFinder()
    let describeCache = FrameDescriptionCache()
    var describer: (any FrameDescribing)?
    var describeFreely = false
    var picturesAllowed = true
    var isAssistantEnabled = true
    let activity: AssistantActivity
    var isStopped: Bool { activity.isStopped }
    var describeModelInstalled: Bool { describer?.isModelInstalled ?? false }
    var photoHost: (any AssistantPhotoHosting)? { self }

    var switchToVideoCount = 0
    var flushPendingSidecarsCount = 0
    var flushProSidecarCount = 0
    var openedProURLs: [URL] = []
    var autoMarkRefreshCount = 0

    init(
        videoModel: VideoEditorModel,
        photoEditor: EditorViewModel,
        autoModel: AutoViewModel,
        checksURL: URL,
        store: UserDefaults,
        macID: String = "mac-batch-test-1"
    ) {
        self.videoModel = videoModel
        self.photoEditor = photoEditor
        self.autoModel = autoModel
        self.photoChecks = PhotoClaudeCheckStore(fileURL: checksURL)
        self.photoMacID = macID
        self.approvals = AssistantFolderApprovals(store: store, homeDirectory: NSHomeDirectory())
        self.activity = AssistantActivity(
            video: videoModel,
            jobs: jobs,
            linger: 0.1,
            isDragging: { [weak videoModel, weak photoEditor] in
                (videoModel?.isDragging == true) || (photoEditor?.isDragging == true)
            }
        )
        activity.onStop = { [weak self] in self?.approvals.clearPending() }
    }

    func beginCall(label: String, work: VideoWork?) -> UUID { activity.begin(label: label, work: work) }
    func endCall(_ token: UUID) { activity.end(token) }
    func switchToVideoMode() {
        switchToVideoCount += 1
        modeName = "video"
    }

    func flushPendingSidecars() {
        flushPendingSidecarsCount += 1
        photoEditor.persistence?.flush()
    }

    func flushProSidecar() {
        flushProSidecarCount += 1
        photoEditor.persistence?.flush()
    }

    func openPhotoInPro(_ url: URL) {
        openedProURLs.append(url)
        modeName = "pro"
        photoEditor.open(url)
    }

    @discardableResult
    func addPhotosToAutoWithoutSwitching(_ urls: [URL], as mode: ImportMode) async -> [URL] {
        await autoModel.addNow(urls, as: mode, sidecarOnly: mode == .plain)
    }

    func noteAutoMarksChanged() {
        autoMarkRefreshCount += 1
    }
}

private final class RecordingAutoPersistence: AutoPersistence, @unchecked Sendable {
    private let lock = NSLock()
    private var savedURLs: [URL] = []
    private let sidecarDelegate = SidecarAuto()

    var changedPaths: [String] { lock.withLock { savedURLs.map(\.path) } }
    func reset() { lock.withLock { savedURLs.removeAll() } }

    func restore(_ url: URL) -> SavedAuto? { nil }
    func sidecarEdits(_ url: URL) -> SidecarDevelop? {
        sidecarDelegate.sidecarEdits(url)
    }

    @MainActor func changed(_ photo: AutoPhoto) {
        lock.withLock { savedURLs.append(photo.url) }
    }
}

private final class StubPhotoDescriber: FrameDescribing, @unchecked Sendable {
    var unavailableReason: String?
    var isModelInstalled: Bool = true
    private let lock = NSLock()
    private var callCount = 0
    private let handler: @Sendable (CGImage, String, Int, VideoWork) async throws -> String

    init(
        unavailableReason: String? = nil,
        isModelInstalled: Bool = true,
        handler: @escaping @Sendable (CGImage, String, Int, VideoWork) async throws -> String
    ) {
        self.unavailableReason = unavailableReason
        self.isModelInstalled = isModelInstalled
        self.handler = handler
    }

    func describeRaw(image: CGImage, prompt: String, work: VideoWork) async throws -> String {
        let idx: Int = lock.withLock {
            callCount += 1
            return callCount
        }
        try work.check()
        return try await handler(image, prompt, idx, work)
    }

    func unload() {}
}

final class AssistantPhotoBatchTests: XCTestCase {
    private var tempDir: URL!
    private var storeName: String!
    private var store: UserDefaults!

    override func setUpWithError() throws {
        let id = String(UUID().uuidString.prefix(8))
        tempDir = URL(fileURLWithPath: "/private/tmp/rb-pbatch-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        storeName = "rb-pbatch-test-\(id)"
        store = UserDefaults(suiteName: storeName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        store?.removePersistentDomain(forName: storeName)
    }

    // MARK: - Generated test image helpers (synthetic only)

    private func makeImage(
        at url: URL,
        utType: UTType = .png,
        width: Int = 240,
        height: Int = 160,
        bg: (UInt8, UInt8, UInt8) = (40, 90, 180),
        center: (UInt8, UInt8, UInt8)? = nil,
        properties: [CFString: Any]? = nil
    ) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let cx = Double(width) / 2
        let cy = Double(height) / 2
        let halfW = Double(width) * 0.2
        let halfH = Double(height) * 0.2
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                if let center, abs(Double(x) - cx) <= halfW && abs(Double(y) - cy) <= halfH {
                    pixels[off] = center.0
                    pixels[off + 1] = center.1
                    pixels[off + 2] = center.2
                } else {
                    pixels[off] = bg.0
                    pixels[off + 1] = bg.1
                    pixels[off + 2] = bg.2
                }
                pixels[off + 3] = 255
            }
        }
        let img: CGImage = try pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let out = ctx.makeImage() else {
                throw XCTSkip("Could not create test CGImage")
            }
            return out
        }
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, properties as CFDictionary?)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    @MainActor
    private func makeHarness(
        dragWait: TimeInterval = 0.2,
        lookTimeout: TimeInterval = 15.0
    ) -> (BatchPhotoTestHost, AssistantHandler) {
        let video = VideoEditorModel(store: store, recovery: tempDir.appendingPathComponent("autosave", isDirectory: true))
        let photo = EditorViewModel()
        let auto = AutoViewModel()
        let checksURL = tempDir.appendingPathComponent("photo-checks.json")
        let host = BatchPhotoTestHost(
            videoModel: video,
            photoEditor: photo,
            autoModel: auto,
            checksURL: checksURL,
            store: store
        )
        let handler = AssistantHandler(host: host, dragWaitSeconds: dragWait, lookTimeoutSeconds: lookTimeout)
        return (host, handler)
    }

    @MainActor
    private func approveFolder(_ folder: URL, on host: BatchPhotoTestHost) {
        switch host.approvals.requestApproval(for: folder.path) {
        case .alreadyApproved:
            return
        case .queued(let req), .alreadyWaiting(let req):
            host.approvals.answer(id: req.id, allow: true)
        case .queueFull, .deniedPreviously, .forbidden:
            XCTFail("Could not approve folder \(folder.path)")
        }
    }

    @MainActor
    private func callOK(
        _ handler: AssistantHandler,
        tool: String,
        arguments: [String: AssistantJSON] = [:],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> [String: AssistantJSON] {
        let resp = await handler.handle(AssistantRequest(id: UUID().uuidString, tool: tool, arguments: arguments))
        if let err = resp.error {
            XCTFail("Expected success for \(tool), got \(err.code.rawValue): \(err.message)", file: file, line: line)
        }
        return try XCTUnwrap(resp.result?.objectValue, "Expected object result for \(tool)", file: file, line: line)
    }

    @MainActor
    private func assertError(
        _ expected: AssistantErrorCode,
        _ handler: AssistantHandler,
        tool: String,
        arguments: [String: AssistantJSON] = [:],
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let resp = await handler.handle(AssistantRequest(id: UUID().uuidString, tool: tool, arguments: arguments))
        XCTAssertEqual(
            resp.error?.code,
            expected,
            "Expected \(expected.rawValue) for \(tool), got \(resp.error?.code.rawValue ?? "success") (\(resp.error?.message ?? ""))",
            file: file,
            line: line
        )
    }

    @MainActor
    private func waitForAutoAnalysis(_ auto: AutoViewModel, expectedFinished: Int? = nil, timeout: TimeInterval = 15.0) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let pending = auto.photos.contains { $0.status == .queued || $0.status == .analyzing }
            if !pending {
                if let expectedFinished {
                    if auto.photos.count >= expectedFinished { return }
                } else {
                    return
                }
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for Auto analysis to finish")
    }

    @MainActor
    private func waitForJob(_ handler: AssistantHandler, jobID: String, timeout: TimeInterval = 15.0) async throws -> [String: AssistantJSON] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let obj = try await callOK(handler, tool: "rawboy_jobs", arguments: [
                "action": .string("wait"),
                "job": .string(jobID),
                "seconds": .double(5),
            ])
            let state = obj["state"]?.stringValue ?? ""
            if state == "done" || state == "failed" || state == "cancelled" {
                return obj
            }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTFail("Timed out waiting for job \(jobID)")
        return [:]
    }

    private func bumpModNanos(at path: String, addNanos: Int = 345_678) throws {
        var st = stat()
        XCTAssertEqual(stat(path, &st), 0)
        var times = [st.st_atimespec, st.st_mtimespec]
        times[1].tv_nsec += addNanos
        if times[1].tv_nsec >= 1_000_000_000 {
            times[1].tv_sec += 1
            times[1].tv_nsec -= 1_000_000_000
        }
        let rc = times.withUnsafeBufferPointer { Darwin.utimensat(AT_FDCWD, path, $0.baseAddress, 0) }
        XCTAssertEqual(rc, 0)
    }

    private func averageRGB(in image: CGImage, normRect: CGRect) -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let x0 = max(0, Int(floor(normRect.minX * Double(w))))
        let x1 = min(w, Int(ceil(normRect.maxX * Double(w))))
        let y0 = max(0, Int(floor(normRect.minY * Double(h))))
        let y1 = min(h, Int(ceil(normRect.maxY * Double(h))))
        var sr = 0.0, sg = 0.0, sb = 0.0, n = 0.0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let off = (y * w + x) * 4
                sr += Double(pixels[off])
                sg += Double(pixels[off + 1])
                sb += Double(pixels[off + 2])
                n += 1
            }
        }
        guard n > 0 else { return (0, 0, 0) }
        return (sr / n, sg / n, sb / n)
    }

    // MARK: - 1. Schema Parity & Auto Adjustment Ranges

    func testSchemaAndAutoAdjustRangesMatchEngine() throws {
        let expected: [(String, ClosedRange<Float>)] = [
            ("brightness", Adjustments.brightnessRange),
            ("contrast", Adjustments.contrastRange),
            ("luma_contrast", Adjustments.lumaContrastRange),
            ("warmth", Adjustments.warmthRange),
            ("tint", Adjustments.tintRange),
            ("saturation", Adjustments.saturationRange),
            ("grain", Adjustments.grainRange),
            ("denoise", Adjustments.denoiseRange),
            ("ai_denoise", Adjustments.aiDenoiseRange),
        ]
        XCTAssertEqual(AssistantPhotoBatchSchema.autoAdjustSpecs.count, expected.count)
        for (name, range) in expected {
            let spec = try XCTUnwrap(AssistantPhotoBatchSchema.autoAdjustByName[name], "Missing spec for \(name)")
            XCTAssertEqual(spec.min, Double(range.lowerBound), accuracy: 1e-6)
            XCTAssertEqual(spec.max, Double(range.upperBound), accuracy: 1e-6)
        }
        XCTAssertNil(AssistantPhotoBatchSchema.autoAdjustByName["retouch"])
        XCTAssertNil(AssistantPhotoBatchSchema.autoAdjustByName["crop"])
        XCTAssertNil(AssistantPhotoBatchSchema.autoAdjustByName["rotation"])
        XCTAssertNil(AssistantPhotoBatchSchema.autoAdjustByName["straighten"])
        XCTAssertEqual(AssistantPhotoBatchSchema.strengthMin, Double(Adjustments.strengthRange.lowerBound), accuracy: 1e-6)
        XCTAssertEqual(AssistantPhotoBatchSchema.strengthMax, Double(Adjustments.strengthRange.upperBound), accuracy: 1e-6)
    }

    // MARK: - 2. photo_list: Grouping, Dates, Filters, Pagination, Scan Limit, Privacy

    @MainActor
    func testPhotoListGroupingDatesFiltersPaginationScanLimitAndPrivacy() async throws {
        let folder = tempDir.appendingPathComponent("shoot", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // 1) RAW+JPEG pair: PhotoGroups must group them into one photo (main = .raf).
        let pairRaw = folder.appendingPathComponent("IMG_001.raf")
        let pairJpg = folder.appendingPathComponent("IMG_001.jpg")
        try Data("synthetic-raf-pair-bytes".utf8).write(to: pairRaw)
        try makeImage(at: pairJpg, utType: .jpeg, width: 160, height: 120, bg: (120, 60, 40))

        // 2) JPEG with EXIF date + GPS + body serial number: date comes from EXIF, GPS/serial never leak.
        let exifPhoto = folder.appendingPathComponent("IMG_002.jpg")
        let gpsProps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 48.8566,
            kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 2.3522,
            kCGImagePropertyGPSLongitudeRef: "E",
        ]
        let exifProps: [CFString: Any] = [
            kCGImagePropertyExifDateTimeOriginal: "2025:06:15 14:30:05",
            kCGImagePropertyExifBodySerialNumber: "SECRET-SERIAL-998877",
        ]
        try makeImage(
            at: exifPhoto,
            utType: .jpeg,
            width: 200,
            height: 150,
            bg: (40, 150, 90),
            properties: [
                kCGImagePropertyExifDictionary: exifProps,
                kCGImagePropertyGPSDictionary: gpsProps,
            ]
        )
        let xmpBase = try XmpSidecar.write(nil, Rating(stars: 4, flag: .pick))
        try Data(xmpBase.utf8).write(to: PhotoSidecar(photo: exifPhoto).url)
        try PhotoSidecar(photo: exifPhoto).writeDevelop(#"{"exposure":0.25}"#)
        try PhotoSidecar(photo: exifPhoto).writeAuto(#"{"look":"natural"}"#)

        // 3) Plain PNG with no EXIF date (falls back to file date), rejected in sidecar.
        let plainPng = folder.appendingPathComponent("IMG_003.png")
        try makeImage(at: plainPng, utType: .png, width: 120, height: 100, bg: (20, 40, 180))
        let rejectXmp = try XmpSidecar.write(nil, Rating(stars: 0, flag: .reject))
        try Data(rejectXmp.utf8).write(to: PhotoSidecar(photo: plainPng).url)

        // 4) Subfolder photo + hidden file (hidden must always be excluded).
        let subPhoto = folder.appendingPathComponent("sub/IMG_004.png")
        try makeImage(at: subPhoto, utType: .png, width: 100, height: 80, bg: (90, 90, 90))
        let hiddenPhoto = folder.appendingPathComponent(".hidden.png")
        try makeImage(at: hiddenPhoto, utType: .png, width: 64, height: 64, bg: (200, 10, 10))

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        let stamp2 = try XCTUnwrap(VideoFileStamp.read(atPath: exifPhoto.path))
        let check2 = PhotoClaudeCheck.make(
            url: exifPhoto, params: DevelopParams(), defaults: DevelopParams(),
            lensfunLabel: nil, stamp: stamp2, macID: host.photoMacID
        )
        try host.photoChecks.set(check2)

        // Basic listing (subfolders: false)
        let obj = try await callOK(handler, tool: "photo_list", arguments: ["folder": .string(folder.path)])
        XCTAssertEqual(obj["total"]?.intValue, 3)
        XCTAssertNil(obj["next_offset"])
        XCTAssertNil(obj["stopped_counting"])
        XCTAssertEqual(host.modeName, "browse", "photo_list must never switch window mode")

        let serialized = AssistantMCPFormat.encodeJSONString(AssistantJSON.object(obj))
        XCTAssertFalse(serialized.contains("SECRET-SERIAL-998877"), "Camera serial number must never appear")
        XCTAssertFalse(serialized.contains("48.8566"), "GPS latitude must never appear")
        XCTAssertFalse(serialized.contains("2.3522"), "GPS longitude must never appear")
        XCTAssertFalse(serialized.contains(".hidden.png"), "Hidden files must never appear")

        let rows = try XCTUnwrap(obj["photos"]?.arrayValue)
        var byRel: [String: [AssistantJSON]] = [:]
        for row in rows {
            let arr = try XCTUnwrap(row.arrayValue)
            byRel[arr[0].stringValue ?? ""] = arr
        }
        XCTAssertNotNil(byRel["IMG_001.raf"])
        XCTAssertNil(byRel["IMG_001.jpg"])

        let r2 = try XCTUnwrap(byRel["IMG_002.jpg"])
        XCTAssertEqual(r2[1].stringValue, "2025:06:15 14:30:05")
        XCTAssertEqual(r2[2].stringValue, "exif")
        XCTAssertEqual(r2[3].intValue, 4)
        XCTAssertEqual(r2[4].stringValue, "pick")
        XCTAssertEqual(r2[5].boolValue, true)   // edited_pro
        XCTAssertEqual(r2[6].boolValue, true)   // edited_auto
        XCTAssertEqual(r2[7].boolValue, true)   // ok_for_claude
        XCTAssertEqual(r2[8].boolValue, false)  // online_only

        let r3 = try XCTUnwrap(byRel["IMG_003.png"])
        XCTAssertNotNil(r3[1].stringValue)
        XCTAssertEqual(r3[2].stringValue, "file")
        XCTAssertEqual(r3[3].intValue, 0)
        XCTAssertEqual(r3[4].stringValue, "reject")
        XCTAssertEqual(r3[5].boolValue, false)

        // Subfolders: true includes sub/IMG_004.png.
        let subRes = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "subfolders": .bool(true),
        ])
        XCTAssertEqual(subRes["total"]?.intValue, 4)

        // Filters: min_stars, flag, edited.
        let starRes = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "min_stars": .int(3),
        ])
        XCTAssertEqual(starRes["total"]?.intValue, 1)

        let rejRes = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "flag": .string("reject"),
        ])
        XCTAssertEqual(rejRes["total"]?.intValue, 1)

        let uneditedRes = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "edited": .bool(false),
        ])
        XCTAssertEqual(uneditedRes["total"]?.intValue, 2)

        // Pagination.
        let page1 = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "offset": .int(0),
            "limit": .int(2),
        ])
        XCTAssertEqual(page1["photos"]?.arrayValue?.count, 2)
        XCTAssertEqual(page1["next_offset"]?.intValue, 2)

        let page2 = try await callOK(handler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "offset": .int(2),
            "limit": .int(2),
        ])
        XCTAssertEqual(page2["photos"]?.arrayValue?.count, 1)
        XCTAssertNil(page2["next_offset"])

        // Scan limit sets stopped_counting.
        let cappedHandler = AssistantHandler(host: host, dragWaitSeconds: 0.2, findMediaMaxEntries: 2)
        let capped = try await callOK(cappedHandler, tool: "photo_list", arguments: [
            "folder": .string(folder.path),
            "subfolders": .bool(true),
        ])
        XCTAssertEqual(capped["stopped_counting"]?.boolValue, true)
    }

    // MARK: - 3. Path Security Across Multi-Photo Tools

    @MainActor
    func testPathSecurityAcrossAllMultiPhotoTools() async throws {
        let allowed = tempDir.appendingPathComponent("approved", isDirectory: true)
        let sibling = tempDir.appendingPathComponent("approved-evil", isDirectory: true)
        let outside = tempDir.appendingPathComponent("outside", isDirectory: true)
        let insidePhoto = allowed.appendingPathComponent("ok.png")
        let hiddenPhoto = allowed.appendingPathComponent(".secret.png")
        let siblingPhoto = sibling.appendingPathComponent("evil.png")
        let outsidePhoto = outside.appendingPathComponent("out.png")
        let symlinkEscape = allowed.appendingPathComponent("escape.png")

        try makeImage(at: insidePhoto)
        try makeImage(at: hiddenPhoto)
        try makeImage(at: siblingPhoto)
        try makeImage(at: outsidePhoto)
        try FileManager.default.createSymbolicLink(at: symlinkEscape, withDestinationURL: outsidePhoto)
        let traversalPath = allowed.path + "/../outside/out.png"

        let (host, handler) = makeHarness()
        host.describer = StubPhotoDescriber { _, _, _, _ in
            #"{"shot":"wide","people":"none","subject":"spread","facing":"none","light":"soft","tone":"neutral","sharp":"sharp","exposure":"balanced","setting":"outdoors","activity":"still"}"#
        }
        approveFolder(allowed, on: host)

        for badPath in [outsidePhoto.path, siblingPhoto.path, traversalPath, symlinkEscape.path] {
            host.approvals.clearPending()
            await assertError(.needs_approval, handler, tool: "photo_describe", arguments: [
                "photos": .array([.string(badPath)]),
            ])
            host.approvals.clearPending()
            await assertError(.needs_approval, handler, tool: "photo_rate", arguments: [
                "photos": .array([.object(["path": .string(badPath), "stars": .int(3)])]),
            ])
            host.approvals.clearPending()
            await assertError(.needs_approval, handler, tool: "photo_open", arguments: [
                "path": .string(badPath),
            ])
            host.approvals.clearPending()
            await assertError(.needs_approval, handler, tool: "photo_batch_add", arguments: [
                "photos": .array([.string(badPath)]),
                "as": .string("looks"),
            ])
        }

        host.approvals.clearPending()
        await assertError(.needs_approval, handler, tool: "photo_list", arguments: ["folder": .string(sibling.path)])
        host.approvals.clearPending()
        await assertError(.needs_approval, handler, tool: "photo_batch_export", arguments: [
            "all": .bool(true),
            "folder": .string(outside.path),
        ])

        await assertError(.not_allowed, handler, tool: "photo_open", arguments: ["path": .string(hiddenPhoto.path)])
        await assertError(.not_allowed, handler, tool: "photo_rate", arguments: [
            "photos": .array([.object(["path": .string(hiddenPhoto.path), "stars": .int(2)])]),
        ])
    }

    // MARK: - 4. photo_rate & photo_rate_undo

    @MainActor
    func testPhotoRateSidecarCreationPreservationConflictsAndUndo() async throws {
        let folder = tempDir.appendingPathComponent("rate", isDirectory: true)
        let freshPhoto = folder.appendingPathComponent("A_fresh.png")
        let richPhoto = folder.appendingPathComponent("B_rich.png")
        let brokenPhoto = folder.appendingPathComponent("C_broken.png")
        let userRatedPhoto = folder.appendingPathComponent("D_userrated.png")

        try makeImage(at: freshPhoto, width: 120, height: 80, bg: (50, 100, 150))
        try makeImage(at: richPhoto, width: 140, height: 90, bg: (100, 50, 150))
        try makeImage(at: brokenPhoto, width: 100, height: 70, bg: (150, 100, 50))
        try makeImage(at: userRatedPhoto, width: 130, height: 85, bg: (80, 160, 80))

        let freshBeforeData = try Data(contentsOf: freshPhoto)
        let freshBeforeStamp = try XCTUnwrap(VideoFileStamp.read(atPath: freshPhoto.path))

        let richXmp = """
        <?xml version="1.0" encoding="UTF-8"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            xmlns:dc="http://purl.org/dc/elements/1.1/"
            xmlns:darktable="http://darktable.sf.net/"
            xmlns:rawboy="https://rawboy.app/ns/1.0/"
            xmp:Label="Green"
            crs:Exposure2012="+0.45"
            darktable:xmp_version="5">
           <dc:subject><rdf:Bag><rdf:li>street</rdf:li></rdf:Bag></dc:subject>
           <rawboy:Develop>{"exposure":0.35}</rawboy:Develop>
           <rawboy:Auto>{"look":"kodachrome"}</rawboy:Auto>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        """
        try Data(richXmp.utf8).write(to: PhotoSidecar(photo: richPhoto).url)
        try Data("<x:xmpmeta><broken".utf8).write(to: PhotoSidecar(photo: brokenPhoto).url)
        try Data(XmpSidecar.write(nil, Rating(stars: 3, flag: .pick)).utf8).write(to: PhotoSidecar(photo: userRatedPhoto).url)

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        // Rate all 4 with default replace_existing: false.
        let obj1 = try await callOK(handler, tool: "photo_rate", arguments: [
            "photos": .array([
                .object(["path": .string(freshPhoto.path), "stars": .int(5), "flag": .string("pick")]),
                .object(["path": .string(richPhoto.path), "stars": .int(4)]),
                .object(["path": .string(brokenPhoto.path), "stars": .int(2)]),
                .object(["path": .string(userRatedPhoto.path), "stars": .int(1)]),
            ]),
        ])
        XCTAssertGreaterThanOrEqual(host.flushPendingSidecarsCount, 1)
        XCTAssertEqual(obj1["rated"]?.intValue, 2)
        XCTAssertEqual(obj1["skipped"]?.arrayValue?.count, 1)
        XCTAssertEqual(obj1["failed"]?.arrayValue?.count, 1)

        // Photo file itself was never touched.
        XCTAssertEqual(try Data(contentsOf: freshPhoto), freshBeforeData)
        XCTAssertEqual(VideoFileStamp.read(atPath: freshPhoto.path), freshBeforeStamp)
        let freshRead = XmpSidecar.read(try String(contentsOf: PhotoSidecar(photo: freshPhoto).url, encoding: .utf8))
        XCTAssertEqual(freshRead, Rating(stars: 5, flag: .pick))

        // Rich sidecar preserved every non-rating field verbatim.
        let richAfter = try String(contentsOf: PhotoSidecar(photo: richPhoto).url, encoding: .utf8)
        XCTAssertEqual(XmpSidecar.read(richAfter), Rating(stars: 4, flag: nil))
        XCTAssertTrue(richAfter.contains(#"xmp:Label="Green""#))
        XCTAssertTrue(richAfter.contains(#"crs:Exposure2012="+0.45""#))
        XCTAssertTrue(richAfter.contains(#"darktable:xmp_version="5""#))
        XCTAssertTrue(richAfter.contains("<rdf:li>street</rdf:li>"))
        XCTAssertTrue(richAfter.contains(#"<rawboy:Develop>{"exposure":0.35}</rawboy:Develop>"#))
        XCTAssertTrue(richAfter.contains(#"<rawboy:Auto>{"look":"kodachrome"}</rawboy:Auto>"#))

        // Broken & user-rated sidecars stayed untouched.
        XCTAssertEqual(try String(contentsOf: PhotoSidecar(photo: brokenPhoto).url, encoding: .utf8), "<x:xmpmeta><broken")
        XCTAssertEqual(
            XmpSidecar.read(try String(contentsOf: PhotoSidecar(photo: userRatedPhoto).url, encoding: .utf8)),
            Rating(stars: 3, flag: .pick)
        )

        // Conflict detection: mutate sidecar between read and write.
        let snap = try AssistantPhotoRating.readSidecarSnapshot(for: freshPhoto)
        try Data(XmpSidecar.write(snap.text, Rating(stars: 2, flag: nil)).utf8).write(to: snap.url)
        try bumpModNanos(at: snap.url.path)
        XCTAssertThrowsError(try AssistantPhotoRating.writeRatingIfUnchanged(snapshot: snap, newRating: Rating(stars: 1, flag: nil))) { err in
            XCTAssertEqual(err as? AssistantPhotoRating.SidecarProblem, .changedInBetween)
        }
        XCTAssertEqual(XmpSidecar.read(try String(contentsOf: snap.url, encoding: .utf8)), Rating(stars: 2, flag: nil))

        // photo_rate_undo reverts richPhoto (still has Claude's 4 stars), leaves freshPhoto (changed by user to 2 stars).
        let undoObj = try await callOK(handler, tool: "photo_rate_undo")
        XCTAssertEqual(undoObj["undone"]?.intValue, 1)
        XCTAssertEqual(undoObj["skipped"]?.arrayValue?.count, 1)
        XCTAssertEqual(XmpSidecar.read(try String(contentsOf: PhotoSidecar(photo: richPhoto).url, encoding: .utf8)), .none)
        XCTAssertEqual(XmpSidecar.read(try String(contentsOf: PhotoSidecar(photo: freshPhoto).url, encoding: .utf8)), Rating(stars: 2, flag: nil))

        // replace_existing: true replaces the user's rating.
        let obj2 = try await callOK(handler, tool: "photo_rate", arguments: [
            "photos": .array([.object(["path": .string(userRatedPhoto.path), "flag": .string("reject")])]),
            "replace_existing": .bool(true),
        ])
        XCTAssertEqual(obj2["rated"]?.intValue, 1)
        XCTAssertEqual(
            XmpSidecar.read(try String(contentsOf: PhotoSidecar(photo: userRatedPhoto).url, encoding: .utf8)),
            Rating(stars: 0, flag: .reject)
        )
    }

    @MainActor
    func testPhotoRateLeavesNoPointlessFilesAndUndoCanBeTriedAgain() async throws {
        let folder = tempDir.appendingPathComponent("rate2", isDirectory: true)
        let plain = folder.appendingPathComponent("A.png")
        let linked = folder.appendingPathComponent("B.png")
        let elsewhere = folder.appendingPathComponent("C.png")
        let broken = folder.appendingPathComponent("D.png")
        for url in [plain, linked, elsewhere, broken] { try makeImage(at: url) }
        let real = tempDir.appendingPathComponent("real.xmp")
        let realText = try XmpSidecar.write(nil, Rating(stars: 0, flag: nil))
        try Data(realText.utf8).write(to: real)
        let link = folder.appendingPathComponent("B.xmp")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        // The owner's stars are in darktable's sidecar, and NAME.xmp has none.
        try Data(realText.utf8).write(to: folder.appendingPathComponent("C.xmp"))
        try Data(XmpSidecar.write(nil, Rating(stars: 5, flag: nil)).utf8).write(to: folder.appendingPathComponent("C.png.xmp"))

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        let none = try await callOK(handler, tool: "photo_rate", arguments: [
            "photos": .array([.object(["path": .string(plain.path), "flag": .string("none")])]),
        ])
        XCTAssertEqual(none["unchanged"]?.intValue, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar(photo: plain).url.path))

        let rated = try await callOK(handler, tool: "photo_rate", arguments: [
            "photos": .array([plain, linked, elsewhere, broken].map { .object(["path": .string($0.path), "stars": .int(3)]) }),
        ])
        XCTAssertEqual(rated["rated"]?.intValue, 2)
        XCTAssertEqual(rated["failed"]?.arrayValue?.count, 1)
        XCTAssertEqual(rated["skipped"]?.arrayValue?.count, 1)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), real.path)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), realText)

        // What couldn't be taken back stays there for another try.
        let side = PhotoSidecar(photo: broken).url
        let good = try Data(contentsOf: side)
        try Data("<broken".utf8).write(to: side)
        let first = try await callOK(handler, tool: "photo_rate_undo")
        XCTAssertEqual(first["undone"]?.intValue, 1)
        XCTAssertEqual(first["failed"]?.arrayValue?.count, 1)
        try good.write(to: side)
        let second = try await callOK(handler, tool: "photo_rate_undo")
        XCTAssertEqual(second["undone"]?.intValue, 1)
        XCTAssertEqual(XmpSidecar.read(try String(contentsOf: side, encoding: .utf8)), .none)
        await assertError(.not_allowed, handler, tool: "photo_rate_undo", arguments: [:])
    }

    // MARK: - 5. photo_open

    @MainActor
    func testPhotoOpenSuccessBusyUnsavedAndError() async throws {
        let folder = tempDir.appendingPathComponent("open", isDirectory: true)
        let goodPhoto = folder.appendingPathComponent("good.png")
        let corruptPhoto = folder.appendingPathComponent("corrupt.jpg")
        try makeImage(at: goodPhoto, width: 180, height: 120, bg: (30, 120, 210))
        try Data("not-a-valid-jpeg-at-all".utf8).write(to: corruptPhoto)

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        // Unsaved Pro photo -> refused with not_allowed.
        host.unsavedProPhoto = goodPhoto
        await assertError(.not_allowed, handler, tool: "photo_open", arguments: ["path": .string(goodPhoto.path)])
        host.unsavedProPhoto = nil

        // Busy while exporting or dragging -> app_busy.
        host.isProBatchExporting = true
        await assertError(.app_busy, handler, tool: "photo_open", arguments: ["path": .string(goodPhoto.path)])
        host.isProBatchExporting = false

        host.photoEditor.beginUserDrag()
        await assertError(.app_busy, handler, tool: "photo_open", arguments: ["path": .string(goodPhoto.path)])
        host.photoEditor.endUserDrag()

        // Open valid photo -> switches to Pro and returns payload matching photo_state.
        let openObj = try await callOK(handler, tool: "photo_open", arguments: ["path": .string(goodPhoto.path)])
        XCTAssertEqual(host.modeName, "pro")
        let stateObj = try await callOK(handler, tool: "photo_state")
        XCTAssertEqual(openObj["photo"]?.stringValue, stateObj["photo"]?.stringValue)
        XCTAssertEqual(openObj["revision"]?.intValue, stateObj["revision"]?.intValue)
        XCTAssertEqual(openObj["name"]?.stringValue, "good.png")

        // Asked for again: it isn't opened a second time, which would drop the owner's undo steps.
        let opened = host.openedProURLs.count
        let again = try await callOK(handler, tool: "photo_open", arguments: ["path": .string(goodPhoto.path)])
        XCTAssertEqual(again["photo"]?.stringValue, openObj["photo"]?.stringValue)
        XCTAssertEqual(host.openedProURLs.count, opened)

        // Corrupt image -> clear failed error.
        await assertError(.failed, handler, tool: "photo_open", arguments: ["path": .string(corruptPhoto.path)])
    }

    // MARK: - 6. photo_describe: Fake Local Model, Privacy Guard, Unreadable Output, Cancel

    @MainActor
    func testPhotoDescribeLocalModelPrivacyAndCancel() async throws {
        let folder = tempDir.appendingPathComponent("desc", isDirectory: true)
        let normalPhoto = folder.appendingPathComponent("normal.jpg")
        let censoredPhoto = folder.appendingPathComponent("censored.jpg")
        let badSidecarPhoto = folder.appendingPathComponent("badsidecar.jpg")
        let refusePhoto = folder.appendingPathComponent("refuse.jpg")

        try makeImage(at: normalPhoto, utType: .jpeg, width: 160, height: 120, bg: (40, 120, 200))
        try makeImage(at: censoredPhoto, utType: .jpeg, width: 160, height: 120, bg: (200, 120, 40))
        try makeImage(at: badSidecarPhoto, utType: .jpeg, width: 160, height: 120, bg: (120, 200, 40))
        try makeImage(at: refusePhoto, utType: .jpeg, width: 160, height: 120, bg: (100, 100, 100))

        // Sidecar with Censor layer on censoredPhoto.
        var censoredParams = DevelopParams()
        censoredParams.censor = [CensorLayer(.blur)]
        let devJSON = try XCTUnwrap(Edits.encode(censoredParams, defaults: DevelopParams()))
        try PhotoSidecar(photo: censoredPhoto).writeDevelop(devJSON)

        // Unreadable sidecar on badSidecarPhoto.
        try Data("<broken".utf8).write(to: PhotoSidecar(photo: badSidecarPhoto).url)

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        let validJSON = #"{"shot":"wide","people":"none","subject":"spread","facing":"none","light":"soft","tone":"cool","sharp":"sharp","exposure":"balanced","setting":"outdoors","activity":"still","note":"extra private detail"}"#
        host.describer = StubPhotoDescriber { _, _, idx, _ in
            // FrameDescriberRunner retries once on unparseable replies, so refuse both attempts for photo #4.
            if idx >= 4 { return "I cannot describe this image." }
            return validJSON
        }

        let startObj = try await callOK(handler, tool: "photo_describe", arguments: [
            "photos": .array([
                .string(normalPhoto.path),
                .string(censoredPhoto.path),
                .string(badSidecarPhoto.path),
                .string(refusePhoto.path),
            ]),
        ])
        let jobID = try XCTUnwrap(startObj["job"]?.stringValue)
        let jobDone = try await waitForJob(handler, jobID: jobID)
        XCTAssertEqual(jobDone["state"]?.stringValue, "done")
        let resultObj = try XCTUnwrap(jobDone["result"]?.objectValue)
        XCTAssertEqual(resultObj["described"]?.intValue, 3)
        XCTAssertEqual(resultObj["unreadable"]?.intValue, 1)
        let rows = try XCTUnwrap(resultObj["results"]?.arrayValue)
        XCTAssertEqual(rows.count, 4)

        XCTAssertEqual(rows[0].objectValue?["status"]?.stringValue, "ok")
        XCTAssertEqual(rows[0].objectValue?["description"]?.objectValue?["note"]?.stringValue, "extra private detail")

        XCTAssertEqual(rows[1].objectValue?["status"]?.stringValue, "ok")
        XCTAssertNil(rows[1].objectValue?["description"]?.objectValue?["note"], "Censored photo must drop note when describeFreely is false")

        XCTAssertEqual(rows[2].objectValue?["status"]?.stringValue, "ok")
        XCTAssertNil(rows[2].objectValue?["description"]?.objectValue?["note"], "Unreadable sidecar must drop note when describeFreely is false")

        XCTAssertEqual(rows[3].objectValue?["status"]?.stringValue, "unreadable")

        // describeFreely == true allows note even with Censor or unreadable sidecar.
        host.describeFreely = true
        host.describer = StubPhotoDescriber { _, _, _, _ in
            #"{"shot":"medium","people":"one","subject":"centre","facing":"camera","light":"soft","tone":"warm","sharp":"sharp","exposure":"balanced","setting":"indoors","activity":"posing","note":"free note allowed"}"#
        }
        let start2 = try await callOK(handler, tool: "photo_describe", arguments: [
            "photos": .array([.string(censoredPhoto.path), .string(badSidecarPhoto.path)]),
        ])
        let done2 = try await waitForJob(handler, jobID: try XCTUnwrap(start2["job"]?.stringValue))
        let rows2 = try XCTUnwrap(done2["result"]?.objectValue?["results"]?.arrayValue)
        XCTAssertEqual(rows2[0].objectValue?["description"]?.objectValue?["note"]?.stringValue, "free note allowed")
        XCTAssertEqual(rows2[1].objectValue?["description"]?.objectValue?["note"]?.stringValue, "free note allowed")

        // Cancellation mid-job keeps partial results already completed.
        let p1 = folder.appendingPathComponent("c1.jpg")
        let p2 = folder.appendingPathComponent("c2.jpg")
        let p3 = folder.appendingPathComponent("c3.jpg")
        try makeImage(at: p1, utType: .jpeg, width: 100, height: 80, bg: (10, 20, 30))
        try makeImage(at: p2, utType: .jpeg, width: 100, height: 80, bg: (20, 30, 40))
        try makeImage(at: p3, utType: .jpeg, width: 100, height: 80, bg: (30, 40, 50))

        let firstDone = expectation(description: "first description finished")
        host.describer = StubPhotoDescriber { _, _, idx, work in
            if idx == 1 {
                firstDone.fulfill()
                return validJSON
            }
            for _ in 0..<80 {
                try work.check()
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            return validJSON
        }
        let start3 = try await callOK(handler, tool: "photo_describe", arguments: [
            "photos": .array([.string(p1.path), .string(p2.path), .string(p3.path)]),
        ])
        let cancelID = try XCTUnwrap(start3["job"]?.stringValue)
        await fulfillment(of: [firstDone], timeout: 5.0)
        let waitDeadline = Date().addingTimeInterval(3.0)
        while Date() < waitDeadline {
            if let snap = host.jobs.snapshot(id: cancelID),
               (snap.result?.objectValue?["completed"]?.intValue ?? 0) >= 1 {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let cancelObj = try await callOK(handler, tool: "rawboy_jobs", arguments: [
            "action": .string("cancel"),
            "job": .string(cancelID),
        ])
        XCTAssertEqual(cancelObj["state"]?.stringValue, "cancelled")
        let partial = try XCTUnwrap(cancelObj["result"]?.objectValue)
        XCTAssertGreaterThanOrEqual(partial["completed"]?.intValue ?? 0, 1)
        XCTAssertLessThan(partial["completed"]?.intValue ?? 3, 3)
    }

    // MARK: - 7. Auto Batch: Add, List, Edit, Undo, Persistence, Pro-Edits & Protected Fields

    @MainActor
    func testAutoBatchAddListEditUndoPersistenceAndProtection() async throws {
        let folder = tempDir.appendingPathComponent("batch", isDirectory: true)
        let p1 = folder.appendingPathComponent("B_001.png")
        let p2 = folder.appendingPathComponent("B_002.png")
        let p3 = folder.appendingPathComponent("B_003.png")
        let badPhoto = folder.appendingPathComponent("B_004_corrupt.jpg")
        try makeImage(at: p1, width: 160, height: 120, bg: (60, 110, 170))
        try makeImage(at: p2, width: 180, height: 120, bg: (170, 110, 60))
        try makeImage(at: p3, width: 200, height: 120, bg: (110, 170, 60))
        try Data("not-a-jpeg".utf8).write(to: badPhoto)

        // Write Pro edits sidecar next to p2 so when added as plain/sidecarOnly it keeps Pro edits.
        var proParams = DevelopParams()
        proParams.exposure = 0.8
        let proDevJSON = try XCTUnwrap(Edits.encode(proParams, defaults: DevelopParams()))
        try PhotoSidecar(photo: p2).writeDevelop(proDevJSON)

        let (host, handler) = makeHarness()
        let persistence = RecordingAutoPersistence()
        host.autoModel.persistence = persistence
        approveFolder(folder, on: host)

        // Add p1 as looks (mode must stay "browse").
        host.modeName = "browse"
        let add1 = try await callOK(handler, tool: "photo_batch_add", arguments: [
            "photos": .array([.string(p1.path)]),
            "as": .string("looks"),
        ])
        XCTAssertEqual(host.modeName, "browse", "photo_batch_add must never switch modes")
        XCTAssertEqual(add1["added"]?.intValue, 1)

        // Add p2 as plain (restores Pro edits from sidecar!).
        let add2 = try await callOK(handler, tool: "photo_batch_add", arguments: [
            "photos": .array([.string(p2.path)]),
            "as": .string("plain"),
        ])
        XCTAssertEqual(add2["added"]?.intValue, 1)
        try await waitForAutoAnalysis(host.autoModel, expectedFinished: 2)

        // Add whole folder: p1 & p2 stay untouched, only p3 & badPhoto are newly added.
        let p1Before = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p1.path })
        let add3 = try await callOK(handler, tool: "photo_batch_add", arguments: [
            "folder": .string(folder.path),
            "as": .string("film"),
        ])
        XCTAssertEqual(add3["added"]?.intValue, 2)
        XCTAssertEqual(add3["already_in_batch"]?.intValue, 2)
        try await waitForAutoAnalysis(host.autoModel, expectedFinished: 4)

        let p1AfterAdd = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p1.path })
        XCTAssertEqual(p1AfterAdd.mode, p1Before.mode)
        XCTAssertEqual(p1AfterAdd.look.id, p1Before.look.id)

        // photo_batch listing with pagination and include_looks: true.
        let blObj = try await callOK(handler, tool: "photo_batch", arguments: [
            "offset": .int(0),
            "limit": .int(2),
            "include_looks": .bool(true),
        ])
        XCTAssertEqual(blObj["total"]?.intValue, 4)
        XCTAssertEqual(blObj["next_offset"]?.intValue, 2)
        XCTAssertEqual(blObj["photos"]?.arrayValue?.count, 2)
        XCTAssertFalse((blObj["looks"]?.arrayValue ?? []).isEmpty)
        XCTAssertFalse((blObj["film_looks"]?.arrayValue ?? []).isEmpty)

        // Verify p2 restored Pro edits and badPhoto failed analysis.
        let p2Loaded = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p2.path })
        XCTAssertNotNil(p2Loaded.edits, "p2 should carry Pro edits from its sidecar")
        let badLoaded = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == badPhoto.path })
        XCTAssertEqual(badLoaded.status, .failed)

        let p1PrevLook = p1AfterAdd.look.id
        let p1PrevStrength = p1AfterAdd.strength
        let p1PrevAdjust = p1AfterAdd.adjust
        persistence.reset()

        // Pick a safe non-natural Looks look (portraitRetouch == 0).
        let targetLook = try XCTUnwrap(Looks.all.first { $0.id != Looks.natural.id && $0.portraitRetouch == 0 })

        // Edit p1 (multiple changes in one call), p2 (Pro edits: look skipped, adjust applies), badPhoto (failed: skipped).
        let editObj = try await callOK(handler, tool: "photo_batch_edit", arguments: [
            "photos": .array([.string(p1.path), .string(p2.path), .string(badPhoto.path)]),
            "label": .string("apply look and tone"),
            "look": .string(targetLook.id),
            "strength": .double(80),
            "adjust": .object([
                "brightness": .double(15),
                "contrast": .double(10),
                "warmth": .double(-12),
            ]),
        ])
        XCTAssertEqual(editObj["edited"]?.intValue, 2)
        XCTAssertEqual(editObj["skipped"]?.arrayValue?.count, 1)

        // Verify p1 changes + ONE undo step restoring exact previous state + persistence called.
        let p1Edited = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p1.path })
        XCTAssertEqual(p1Edited.look.id, targetLook.id)
        XCTAssertEqual(p1Edited.strength, 80, accuracy: 0.01)
        XCTAssertEqual(p1Edited.adjust.brightness, 15, accuracy: 0.01)
        XCTAssertEqual(p1Edited.adjust.contrast, 10, accuracy: 0.01)
        XCTAssertEqual(p1Edited.adjust.warmth, -12, accuracy: 0.01)
        XCTAssertEqual(host.autoModel.undoLabel(p1Edited.id)?.hasPrefix("Claude:"), true)
        XCTAssertTrue(persistence.changedPaths.contains(p1.path))

        host.autoModel.undo(p1Edited.id)
        let p1Undone = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p1.path })
        XCTAssertEqual(p1Undone.look.id, p1PrevLook)
        XCTAssertEqual(p1Undone.strength, p1PrevStrength, accuracy: 0.001)
        XCTAssertEqual(p1Undone.adjust, p1PrevAdjust)
        XCTAssertFalse(host.autoModel.canUndo(p1Edited.id), "Multiple edits in one photo_batch_edit call must be ONE undo step")

        // Verify p2 kept its Pro edits while safe adjustments applied.
        let p2After = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p2.path })
        XCTAssertEqual(p2After.edits?.exposure, 0.8)
        XCTAssertEqual(p2After.adjust.brightness, 15, accuracy: 0.01)
        let skippedLook = (editObj["pro_edits_kept"]?.arrayValue ?? []).compactMap { $0.stringValue }
        XCTAssertTrue(skippedLook.contains { $0.hasSuffix("B_002.png") })

        // Verify retouch is rejected by adjust parser.
        await assertError(.invalid, handler, tool: "photo_batch_edit", arguments: [
            "photos": .array([.string(p1.path)]),
            "label": .string("try retouch"),
            "adjust": .object(["retouch": .double(25)]),
        ])

        // Verify look with portraitRetouch > 0 (portra400) on a photo with a face triggers skinRetouch protection!
        let beforeFace = LookApplier.develop(
            DevelopParams(), look: Looks.natural, strength: 100, adjust: .none, hasFace: true, preset: nil, lensPreset: nil
        )
        let afterFace = LookApplier.develop(
            DevelopParams(), look: Looks.portra400, strength: 100, adjust: .none, hasFace: true, preset: nil, lensPreset: nil
        )
        let faceDiff = AssistantPhotoBatch.protectedDifferences(before: beforeFace, after: afterFace)
        XCTAssertTrue(faceDiff.contains("skinRetouch"), "Switching to a look with portraitRetouch on a face photo must be caught: \(faceDiff)")

        // Verify AssistantPhotoBatch.verifyBatchProtectedUnchanged catches every protected & geometry field.
        let base = DevelopParams()
        let mutations: [(String, (inout DevelopParams) -> Void)] = [
            ("censor", { $0.censor = [CensorLayer(.blur)] }),
            ("healSpots", { $0.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.02)] }),
            ("blemishRemoval", { $0.blemishRemoval = 20 }),
            ("bumpRemoval", { $0.bumpRemoval = 20 }),
            ("masks", { $0.masks = [Masks.newLinear(name: "Sky")] }),
            ("skinRetouch", { $0.skinRetouch = 15 }),
            ("retouchBlemishes", { $0.retouchBlemishes = 15 }),
            ("leaks", { $0.leaks = [LightLeaks.newLeak(.glow)] }),
            ("filmLeaks", { $0.filmLeaks = [FilmLeaks.random(type: .edge, aspect: 1.5, seed: 42)] }),
            ("flares", { $0.flares = [LensFlares.random(type: .star, aspect: 1.5, seed: 0.5)] }),
            ("fx", { $0.fx = [LightEffects.newEffect(.sparks, aspect: 1.5)] }),
            ("imprint", { $0.imprint = Imprint(.date(text: "30 12 '26", style: .classic)) }),
            ("depthBlur", { $0.depthBlur = 30 }),
            ("disabledSections", { $0.disabledSections = ["tone"] }),
            ("crop", { $0.cropLeft = 0.1; $0.cropTop = 0.1; $0.cropRight = 0.9; $0.cropBottom = 0.9 }),
            ("rotation", { $0.rotation = 1 }),
            ("flipHorizontal", { $0.flipHorizontal = true }),
            ("flipVertical", { $0.flipVertical = true }),
            ("straighten", { $0.straighten = 3.5 }),
            ("perspectiveVertical", { $0.perspectiveVertical = 10 }),
            ("scale", { $0.scale = 1.1 }),
        ]
        for (name, mutate) in mutations {
            var modified = base
            mutate(&modified)
            XCTAssertFalse(
                AssistantPhotoBatch.protectedDifferences(before: base, after: modified).isEmpty,
                "verifyBatchProtectedUnchanged must catch \(name)"
            )
        }
    }

    // MARK: - 8. Auto Batch Export: Snapshots, Free Names, Cancel, Busy Guard

    @MainActor
    func testAutoBatchExportSnapshotsFreeNamesCancelAndBusy() async throws {
        let srcFolder = tempDir.appendingPathComponent("exp-src", isDirectory: true)
        let outFolder = tempDir.appendingPathComponent("exp-out", isDirectory: true)
        try FileManager.default.createDirectory(at: outFolder, withIntermediateDirectories: true)

        let p1 = srcFolder.appendingPathComponent("Shot1.png")
        let p2 = srcFolder.appendingPathComponent("Shot2.png")
        let bad = srcFolder.appendingPathComponent("Shot3_bad.jpg")
        try makeImage(at: p1, width: 160, height: 120, bg: (80, 120, 200))
        try makeImage(at: p2, width: 160, height: 120, bg: (200, 120, 80))
        try Data("bad-jpeg-data".utf8).write(to: bad)

        let existingOut = outFolder.appendingPathComponent("Shot1-auto.jpg")
        try Data("DO-NOT-OVERWRITE".utf8).write(to: existingOut)

        let (host, handler) = makeHarness()
        approveFolder(srcFolder, on: host)
        approveFolder(outFolder, on: host)

        _ = await host.autoModel.addNow([p1, p2, bad], as: .looks)
        try await waitForAutoAnalysis(host.autoModel, expectedFinished: 3)

        // Busy guard while Pro batch export runs.
        host.isProBatchExporting = true
        await assertError(.app_busy, handler, tool: "photo_batch_export", arguments: [
            "all": .bool(true),
            "folder": .string(outFolder.path),
        ])
        host.isProBatchExporting = false

        let settingsBefore = host.autoModel.exportSettings
        let startObj = try await callOK(handler, tool: "photo_batch_export", arguments: [
            "all": .bool(true),
            "folder": .string(outFolder.path),
            "format": .string("jpeg"),
            "quality": .int(90),
        ])
        let jobID = try XCTUnwrap(startObj["job"]?.stringValue)
        let done = try await waitForJob(handler, jobID: jobID)
        XCTAssertEqual(done["state"]?.stringValue, "done")

        let resObj = try XCTUnwrap(done["result"]?.objectValue)
        XCTAssertEqual(resObj["exported_count"]?.intValue, 2)
        XCTAssertEqual(resObj["failed_count"]?.intValue, 1)
        XCTAssertEqual(resObj["unmarked_for_claude_count"]?.intValue, 2)
        XCTAssertEqual(try Data(contentsOf: existingOut), Data("DO-NOT-OVERWRITE".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFolder.appendingPathComponent("Shot1-auto 2.jpg").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outFolder.appendingPathComponent("Shot2-auto.jpg").path))
        XCTAssertEqual(host.autoModel.exportSettings, settingsBefore)
        XCTAssertNil(host.autoModel.export)

        // Mid-batch cancellation preserves any already-finished exports.
        let cancelOut = tempDir.appendingPathComponent("exp-cancel", isDirectory: true)
        try FileManager.default.createDirectory(at: cancelOut, withIntermediateDirectories: true)
        approveFolder(cancelOut, on: host)
        var extraURLs: [URL] = []
        for i in 1...6 {
            let u = srcFolder.appendingPathComponent("Big_\(i).png")
            try makeImage(at: u, width: 640, height: 480, bg: (UInt8(20 * i), 100, 180))
            extraURLs.append(u)
        }
        _ = await host.autoModel.addNow(extraURLs, as: .looks)
        try await waitForAutoAnalysis(host.autoModel, expectedFinished: 9)

        let startCancel = try await callOK(handler, tool: "photo_batch_export", arguments: [
            "photos": .array(extraURLs.map { .string($0.path) }),
            "folder": .string(cancelOut.path),
            "format": .string("tiff"),
            "bit_depth": .int(16),
        ])
        let cancelJobID = try XCTUnwrap(startCancel["job"]?.stringValue)
        let waitExp = Date().addingTimeInterval(5.0)
        while Date() < waitExp {
            if let snap = host.jobs.snapshot(id: cancelJobID),
               (snap.result?.objectValue?["exported_count"]?.intValue ?? 0) >= 1 {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let cancelObj = try await callOK(handler, tool: "rawboy_jobs", arguments: [
            "action": .string("cancel"),
            "job": .string(cancelJobID),
        ])
        let finishedBeforeCancel = cancelObj["result"]?.objectValue?["exported_count"]?.intValue ?? 0
        let exportedOnDisk = (try? FileManager.default.contentsOfDirectory(atPath: cancelOut.path))?.filter { !$0.hasPrefix(".") } ?? []
        XCTAssertGreaterThanOrEqual(exportedOnDisk.count, finishedBeforeCancel)
        XCTAssertGreaterThanOrEqual(exportedOnDisk.count, 1, "Exports finished before cancel must remain on disk")
    }

    // MARK: - 9. Auto OK for Claude Marks & photo_look(path:)

    @MainActor
    func testAutoOKForClaudeMarksAndPhotoLookByPath() async throws {
        let folder = tempDir.appendingPathComponent("look", isDirectory: true)
        let p1 = folder.appendingPathComponent("L_001.png")
        let p2 = folder.appendingPathComponent("L_002.png")
        let badPhoto = folder.appendingPathComponent("L_003_bad.jpg")
        let notInBatch = folder.appendingPathComponent("L_outside_batch.png")
        try makeImage(at: p1, width: 240, height: 160, bg: (20, 40, 220), center: (230, 30, 30))
        try makeImage(at: p2, width: 200, height: 140, bg: (40, 200, 60))
        try Data("not-an-image".utf8).write(to: badPhoto)
        try makeImage(at: notInBatch, width: 160, height: 120, bg: (120, 120, 120))

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)
        _ = await host.autoModel.addNow([p1, p2, badPhoto], as: .plain, sidecarOnly: true)
        try await waitForAutoAnalysis(host.autoModel, expectedFinished: 3)

        func makeCandidates(paths: [String]) -> [AssistantPhotoBatch.AutoMarkCandidate] {
            host.autoModel.photos.compactMap { p in
                guard paths.contains(p.url.path), let a = p.analysis, let params = p.params else { return nil }
                let stamp = p.analyzedFileStamp.map { VideoFileStamp(size: $0.size, modNanos: $0.modNanos) }
                return AssistantPhotoBatch.AutoMarkCandidate(
                    id: p.id, url: p.url, name: p.name, params: params, defaults: a.defaults, analyzedStamp: stamp
                )
            }
        }

        // photo_look mutual exclusivity: neither or both -> invalid.
        await assertError(.invalid, handler, tool: "photo_look")
        await assertError(.invalid, handler, tool: "photo_look", arguments: [
            "photo": .string(UUID().uuidString),
            "path": .string(p1.path),
        ])

        // Unmarked -> refused.
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p1.path)])

        // Mark both p1 & p2 at once via toggleAutoMarks.
        let toggle1 = AssistantPhotoBatch.toggleAutoMarks(
            makeCandidates(paths: [p1.path, p2.path]),
            store: host.photoChecks,
            macID: host.photoMacID
        )
        XCTAssertEqual(toggle1.action, .marked)
        XCTAssertEqual(toggle1.changedCount, 2)

        // Batch validIDs check matches both.
        let validSet = host.photoChecks.validIDs(
            for: makeCandidates(paths: [p1.path, p2.path]).map {
                (id: $0.id, url: $0.url, params: $0.params, defaults: $0.defaults, lensfunLabel: nil)
            },
            macID: host.photoMacID
        )
        XCTAssertEqual(validSet.count, 2)

        // photo_look(path:) succeeds for marked p1 with metadata-free sRGB JPEG and region crop!
        let lookResp = await handler.handle(AssistantRequest(id: "lk-ok", tool: "photo_look", arguments: [
            "path": .string(p1.path),
            "long_side": .int(320),
            "region": .array([.double(0.4), .double(0.4), .double(0.6), .double(0.6)]),
        ]))
        XCTAssertNil(lookResp.error, "Expected success, got \(lookResp.error?.message ?? "")")
        let lookObj = try XCTUnwrap(lookResp.result?.objectValue)
        XCTAssertNil(lookObj["path"], "photo_look result must not leak file path or metadata")
        let imgPayload = try XCTUnwrap(lookResp.image)
        XCTAssertEqual(imgPayload.mimeType, "image/jpeg")
        let jpegData = try XCTUnwrap(Data(base64Encoded: imgPayload.data))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let props = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]) ?? [:]
        XCTAssertNil(props[kCGImagePropertyExifDictionary])
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let rgb = averageRGB(in: cg, normRect: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        XCTAssertGreaterThan(rgb.r, rgb.b + 80, "Center region crop should show the red center square, got \(rgb)")

        // Refusal 1: Pictures == Never.
        host.picturesAllowed = false
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p1.path)])
        host.picturesAllowed = true

        // Refusal 2: Path not in Auto batch.
        await assertError(.not_found, handler, tool: "photo_look", arguments: ["path": .string(notInBatch.path)])

        // Tighter crop stays valid (subset of marked region), whereas changing a protected field (retouch/straighten)
        // or widening a cropped mark invalidates it.
        let p1ID = try XCTUnwrap(host.autoModel.photos.first { $0.url.path == p1.path }?.id)
        host.autoModel.setAdjust(p1ID, force: true) { $0.crop = CropRect(0.1, 0.1, 0.9, 0.9) }
        let tighterResp = await handler.handle(AssistantRequest(id: "lk-tighter", tool: "photo_look", arguments: ["path": .string(p1.path)]))
        XCTAssertNil(tighterResp.error, "Tighter crop within marked region must stay valid")

        // Mark at the tighter crop, then widen back to full frame -> invalidated!
        let _ = AssistantPhotoBatch.toggleAutoMarks(makeCandidates(paths: [p1.path]), store: host.photoChecks, macID: host.photoMacID) // revokes
        let _ = AssistantPhotoBatch.toggleAutoMarks(makeCandidates(paths: [p1.path]), store: host.photoChecks, macID: host.photoMacID) // marks cropped
        host.autoModel.setAdjust(p1ID, force: true) { $0.crop = nil }
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p1.path)])

        // Re-mark full frame, then alter protected retouch -> invalidated!
        let _ = AssistantPhotoBatch.toggleAutoMarks(makeCandidates(paths: [p1.path]), store: host.photoChecks, macID: host.photoMacID)
        host.autoModel.setAdjust(p1ID, force: true) { $0.retouch = 25 }
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p1.path)])
        host.autoModel.setAdjust(p1ID, force: true) { $0.retouch = 0 }

        // Refusal 4: Mark invalidated when file changes on disk AND toggleAutoMarks refuses changed file.
        try bumpModNanos(at: p1.path)
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p1.path)])
        let toggleChanged = AssistantPhotoBatch.toggleAutoMarks(
            makeCandidates(paths: [p1.path]),
            store: host.photoChecks,
            macID: host.photoMacID
        )
        XCTAssertEqual(toggleChanged.changedCount, 0)
        XCTAssertEqual(toggleChanged.changedFileNames, ["L_001.png"])

        // Refusal 5: Unanalysed/failed Auto photo.
        await assertError(.unavailable, handler, tool: "photo_look", arguments: ["path": .string(badPhoto.path)])

        // Toggle takes back mark on p2 when all selected (just p2) are marked.
        let toggleRevoke = AssistantPhotoBatch.toggleAutoMarks(
            makeCandidates(paths: [p2.path]),
            store: host.photoChecks,
            macID: host.photoMacID
        )
        XCTAssertEqual(toggleRevoke.action, .revoked)
        XCTAssertEqual(toggleRevoke.changedCount, 1)

        // Refusal 6: Stop and switch off.
        host.activity.stop()
        await assertError(.not_allowed, handler, tool: "photo_look", arguments: ["path": .string(p2.path)])
        host.activity.allowAgain()
        host.isAssistantEnabled = false
        await assertError(.off, handler, tool: "photo_look", arguments: ["path": .string(p2.path)])
    }

    // MARK: - 10. Validation Matrix, Off & Stop Across All Multi-Photo Tools

    @MainActor
    func testValidationMatrixAndOffStoppedAcrossMultiPhotoTools() async throws {
        let folder = tempDir.appendingPathComponent("val", isDirectory: true)
        let photo = folder.appendingPathComponent("V.png")
        try makeImage(at: photo)

        let (host, handler) = makeHarness()
        approveFolder(folder, on: host)

        let unknownCalls: [(String, [String: AssistantJSON])] = [
            ("photo_list", ["folder": .string(folder.path), "extra": .bool(true)]),
            ("photo_describe", ["photos": .array([.string(photo.path)]), "extra": .int(1)]),
            ("photo_rate", ["photos": .array([.object(["path": .string(photo.path), "stars": .int(3)])]), "extra": .int(1)]),
            ("photo_rate_undo", ["extra": .bool(true)]),
            ("photo_open", ["path": .string(photo.path), "extra": .string("x")]),
            ("photo_batch", ["extra": .int(1)]),
            ("photo_batch_add", ["folder": .string(folder.path), "extra": .int(1)]),
            ("photo_batch_edit", ["photos": .array([.string(photo.path)]), "strength": .double(50), "extra": .int(1)]),
            ("photo_batch_export", ["folder": .string(folder.path), "extra": .int(1)]),
        ]
        for (tool, args) in unknownCalls {
            await assertError(.invalid, handler, tool: tool, arguments: args)
        }

        await assertError(.invalid, handler, tool: "photo_rate", arguments: [
            "photos": .array([.object(["path": .string(photo.path), "stars": .int(3), "flag": .string("reject")])]),
        ])
        await assertError(.invalid, handler, tool: "photo_rate", arguments: [
            "photos": .array([.object(["path": .string(photo.path), "stars": .int(6)])]),
        ])
        await assertError(.invalid, handler, tool: "photo_batch_add", arguments: [
            "photos": .array([.string(photo.path)]),
            "folder": .string(folder.path),
            "as": .string("looks"),
        ])
        await assertError(.invalid, handler, tool: "photo_batch_add", arguments: ["as": .string("looks")])
        await assertError(.invalid, handler, tool: "photo_batch_edit", arguments: [
            "photos": .array([.string(photo.path)]),
            "label": .string("bad look"),
            "look": .string("no_such_look"),
        ])
        await assertError(.invalid, handler, tool: "photo_batch_edit", arguments: [
            "photos": .array([.string(photo.path)]),
            "label": .string("bad strength"),
            "strength": .double(150),
        ])

        // Stop blocks write tools and photo_open.
        host.activity.stop()
        for (tool, args) in [
            ("photo_rate", ["photos": .array([.object(["path": .string(photo.path), "stars": .int(3)])])]),
            ("photo_rate_undo", [:]),
            ("photo_open", ["path": .string(photo.path)]),
            ("photo_batch_add", ["folder": .string(folder.path)]),
            ("photo_batch_edit", ["photos": .array([.string(photo.path)]), "strength": .double(50)]),
            ("photo_batch_export", ["folder": .string(folder.path)]),
        ] as [(String, [String: AssistantJSON])] {
            await assertError(.not_allowed, handler, tool: tool, arguments: args)
        }

        // Switch off blocks every tool.
        host.activity.allowAgain()
        host.isAssistantEnabled = false
        for (tool, args) in [
            ("photo_list", ["folder": .string(folder.path)]),
            ("photo_describe", ["photos": .array([.string(photo.path)])]),
            ("photo_rate", ["photos": .array([.object(["path": .string(photo.path), "stars": .int(3)])])]),
            ("photo_rate_undo", [:]),
            ("photo_open", ["path": .string(photo.path)]),
            ("photo_batch", [:]),
            ("photo_batch_add", ["folder": .string(folder.path)]),
            ("photo_batch_edit", ["photos": .array([.string(photo.path)]), "strength": .double(50)]),
            ("photo_batch_export", ["folder": .string(folder.path)]),
        ] as [(String, [String: AssistantJSON])] {
            await assertError(.off, handler, tool: tool, arguments: args)
        }
    }
}
