import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
@testable import RawBoyEngine
import UniformTypeIdentifiers
import XCTest

@MainActor
private final class PhotoTestHost: AssistantHost, AssistantPhotoHosting {
    var instanceID = "photo-test-1"
    var modeName = "pro"
    let videoModel: VideoEditorModel
    let photoEditor: EditorViewModel
    let photoChecks: PhotoClaudeCheckStore
    let photoMacID: String
    var isProBatchExporting = false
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
    var describeModelInstalled: Bool { false }
    var photoHost: (any AssistantPhotoHosting)? { self }
    var switchToVideoCount = 0

    init(
        videoModel: VideoEditorModel,
        photoEditor: EditorViewModel,
        checksURL: URL,
        store: UserDefaults,
        macID: String = "mac-photo-test-1"
    ) {
        self.videoModel = videoModel
        self.photoEditor = photoEditor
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
}

@MainActor
private final class RecordingPersistence: EditsPersistence {
    var savedEvents: [(url: URL, params: DevelopParams)] = []
    var flushCount = 0

    func restore(_ url: URL, defaults: DevelopParams) -> DevelopParams? { nil }
    func changed(_ url: URL, params: DevelopParams, defaults: DevelopParams) {
        savedEvents.append((url, params))
    }
    func flush() { flushCount += 1 }
}

final class AssistantPhotoTests: XCTestCase {
    private var tempDir: URL!
    private var storeName: String!
    private var store: UserDefaults!

    override func setUpWithError() throws {
        let id = String(UUID().uuidString.prefix(8))
        tempDir = URL(fileURLWithPath: "/tmp/rb-photo-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        storeName = "rb-photo-test-\(id)"
        store = UserDefaults(suiteName: storeName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        store?.removePersistentDomain(forName: storeName)
    }

    // MARK: - Generated test images (distinct sizes/lengths, no real user photos)

    private func makePNG(
        named name: String,
        width: Int = 320,
        height: Int = 200,
        bg: (UInt8, UInt8, UInt8) = (40, 80, 200),
        center: (UInt8, UInt8, UInt8)? = nil,
        centerFraction: Double = 0.25,
        gradient: Bool = false
    ) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let cx = Double(width) / 2
        let cy = Double(height) / 2
        let halfW = Double(width) * centerFraction / 2
        let halfH = Double(height) * centerFraction / 2
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 4
                if let center, abs(Double(x) - cx) <= halfW && abs(Double(y) - cy) <= halfH {
                    pixels[off] = center.0
                    pixels[off + 1] = center.1
                    pixels[off + 2] = center.2
                } else if gradient {
                    let fx = Double(x) / Double(max(1, width - 1))
                    let fy = Double(y) / Double(max(1, height - 1))
                    pixels[off] = UInt8((Double(bg.0) * (0.5 + 0.5 * fx)).clamped(0, 255))
                    pixels[off + 1] = UInt8((Double(bg.1) * (0.5 + 0.5 * fy)).clamped(0, 255))
                    pixels[off + 2] = UInt8((Double(bg.2) * (0.5 + 0.5 * (1 - fx))).clamped(0, 255))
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
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    @MainActor
    private func makeHarness(
        dragWait: TimeInterval = 0.5,
        lookTimeout: TimeInterval = 15.0
    ) -> (EditorViewModel, PhotoTestHost, AssistantHandler) {
        let video = VideoEditorModel(store: store, recovery: tempDir.appendingPathComponent("autosave", isDirectory: true))
        let photo = EditorViewModel()
        let checksURL = tempDir.appendingPathComponent("photo-checks.json")
        let host = PhotoTestHost(videoModel: video, photoEditor: photo, checksURL: checksURL, store: store)
        let handler = AssistantHandler(host: host, dragWaitSeconds: dragWait, lookTimeoutSeconds: lookTimeout)
        return (photo, host, handler)
    }

    @MainActor
    private func openPhotoAndWait(_ vm: EditorViewModel, url: URL, initial: DevelopParams? = nil) async throws {
        let prevToken = vm.photoToken
        vm.open(url, initial: initial)
        let deadline = Date().addingTimeInterval(10.0)
        while (vm.state.loading || !vm.state.hasImage || vm.photoToken == prevToken) && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.state.hasImage, "Photo \(url.lastPathComponent) should finish opening")
        XCTAssertEqual(vm.currentURL, url)
    }

    @MainActor
    private func markCurrentPhotoOK(_ host: PhotoTestHost) throws {
        let vm = host.photoEditor
        let url = try XCTUnwrap(vm.currentURL)
        let stamp = try XCTUnwrap(VideoFileStamp.read(atPath: url.path))
        let check = PhotoClaudeCheck.make(
            url: url,
            params: vm.paramsSnapshotWithAutoDenoise(),
            defaults: vm.state.defaults,
            lensfunLabel: vm.session.lensInfo.lensfunLabel,
            stamp: stamp,
            macID: host.photoMacID
        )
        try host.photoChecks.set(check)
    }

    private func bumpModNanos(at path: String, addNanos: Int = 234_567) throws {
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

    // MARK: - 1. Schema, Engine Constants Parity, and Exhaustive DevelopParams Partition

    func testSchemaMatchesEngineConstantsAndDefaults() throws {
        // Verify constants against RawBoyEngine's own definitions (never drifted by hand).
        XCTAssertEqual(AssistantPhotoSchema.minKelvin, WhiteBalance.minKelvin)
        XCTAssertEqual(AssistantPhotoSchema.maxKelvin, WhiteBalance.maxKelvin)
        XCTAssertEqual(AssistantPhotoSchema.maxTint, WhiteBalance.maxTint)
        XCTAssertEqual(AssistantPhotoSchema.toneMappers, ToneMapper.allCases.map(\.key))
        XCTAssertEqual(AssistantPhotoSchema.bwFilters, BwFilter.allCases.map(\.key))
        XCTAssertEqual(AssistantPhotoSchema.channelOrders, ChannelOrder.allCases.map(\.key))
        XCTAssertEqual(AssistantPhotoSchema.anamorphicColors, AnamorphicColor.allCases.map(\.key))
        XCTAssertEqual(AssistantPhotoSchema.curveMaxPoints, ToneCurves.maxPoints)
        XCTAssertEqual(Double(ToneCurves.minGap), AssistantPhotoSchema.curveMinGap, accuracy: 1e-6)
        XCTAssertEqual(AssistantPhotoSchema.curveChannels, CurveChannel.allCases.map(\.key))
        XCTAssertEqual(AssistantPhotoSchema.cropAspects, CropAspect.allCases.map(AssistantPhotoEdits.cropAspectKey))
        XCTAssertEqual(AssistantPhotoSchema.photoExportFormats, ExportFormat.standard.map { $0.rawValue.lowercased() })
        XCTAssertEqual(AssistantPhotoSchema.photoExportLongSideMin, ExportSettings.longSideRange.lowerBound)
        XCTAssertEqual(AssistantPhotoSchema.photoExportLongSideMax, ExportSettings.longSideRange.upperBound)
        XCTAssertEqual(AssistantPhotoSchema.photoLookMaxSide, AssistantLookSheet.maxSize)

        // Verify unique setting names and defaults match `DevelopParams()`.
        let d = DevelopParams()
        let names = AssistantPhotoSchema.settings.map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["exposure"]?.range?.min, -5)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["exposure"]?.range?.max, 5)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["temperature"]?.range?.min, WhiteBalance.minKelvin)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["temperature"]?.range?.max, WhiteBalance.maxKelvin)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["tint"]?.range?.min, -WhiteBalance.maxTint)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["tint"]?.range?.max, WhiteBalance.maxTint)
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["grain_size"]?.defaultJSON, .double(Double(d.grainSize)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["grain_color"]?.defaultJSON, .double(Double(d.grainColor)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["film_amount"]?.defaultJSON, .double(Double(d.filmAmount)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["film_grain"]?.defaultJSON, .double(Double(d.filmGrain)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["halation"]?.defaultJSON, .double(Double(d.halation)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["lut_amount"]?.defaultJSON, .double(Double(d.lutAmount)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["vignette_midpoint"]?.defaultJSON, .double(Double(d.vignetteMidpoint)))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["tone_mapper"]?.defaultJSON, .string(d.toneMapper.key))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["bw_filter"]?.defaultJSON, .string(d.bwFilter.key))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["anamorphic_color"]?.defaultJSON, .string(d.anamorphicColor.key))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["anamorphic_ghosts"]?.defaultJSON, .bool(d.anamorphicGhosts))
        XCTAssertEqual(AssistantPhotoSchema.settingsByName["color_denoise"]?.defaultJSON, .null)

        // Verify PresetGroup partition covers every PresetGroup.
        let allGroups = Set(PresetGroup.allCases)
        XCTAssertTrue(AssistantPhotoEdits.allowedPresetGroups.isDisjoint(with: AssistantPhotoEdits.omittedPresetGroups))
        XCTAssertEqual(AssistantPhotoEdits.allowedPresetGroups.union(AssistantPhotoEdits.omittedPresetGroups), allGroups)
    }

    func testDevelopParamsExhaustiveFieldPartition() throws {
        let reflected = Set(Mirror(reflecting: DevelopParams()).children.compactMap(\.label))
        let changeable = AssistantPhotoEdits.changeableDevelopFields
        let protected = AssistantPhotoEdits.protectedDevelopFields

        // Must be completely disjoint.
        let overlap = changeable.intersection(protected)
        XCTAssertTrue(overlap.isEmpty, "DevelopParams fields cannot be in both changeable and protected lists: \(overlap.sorted())")

        // Every stored property of DevelopParams must appear in one list (fails automatically if a new field is added).
        let unclassified = reflected.subtracting(changeable.union(protected))
        XCTAssertTrue(unclassified.isEmpty, "New DevelopParams fields must be explicitly classified: \(unclassified.sorted())")

        // No stale entries referencing removed fields.
        let stale = changeable.union(protected).subtracting(reflected)
        XCTAssertTrue(stale.isEmpty, "Classified fields no longer exist on DevelopParams: \(stale.sorted())")
    }

    // MARK: - 2. photo_state, rawboy_status & photo_catalog

    @MainActor
    func testPhotoStateCatalogAndStatus() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        // No photo open -> clear error on photo_state, photo_open == false in rawboy_status.
        let noPhoto = await handler.handle(AssistantRequest(id: "s0", tool: "photo_state"))
        XCTAssertEqual(noPhoto.error?.code, .not_found)
        let statusEmpty = await handler.handle(AssistantRequest(id: "st0", tool: "rawboy_status"))
        XCTAssertEqual(statusEmpty.result?.objectValue?["photo_open"]?.boolValue, false)
        XCTAssertNil(statusEmpty.result?.objectValue?["photo"])

        // Open a generated photo while window is in Video mode: photo_state works without switching mode!
        host.modeName = "video"
        let url = try makePNG(named: "portrait_test.png", width: 320, height: 200, gradient: true)
        var initial = DevelopParams()
        initial.exposure = 0.75
        initial.masks = [Masks.newLinear(name: "Sky")]
        initial.censor = [CensorLayer(.blur)]
        initial.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.02)]
        initial.leaks = [LightLeaks.newLeak(.glow)]
        initial.filmLeaks = [FilmLeaks.random(type: .edge, aspect: 1.6, seed: 42)]
        initial.flares = [LensFlares.random(type: .star, aspect: 1.6, seed: 0.5)]
        initial.fx = [LightEffects.newEffect(.sparks, aspect: 1.6)]
        initial.retouchBlemishes = 35
        initial.depthBlur = 20
        initial.imprint = Imprint(.date(text: "30 12 '26", style: .classic))
        try await openPhotoAndWait(vm, url: url, initial: initial)

        let stateResp = await handler.handle(AssistantRequest(id: "s1", tool: "photo_state"))
        XCTAssertNil(stateResp.error)
        XCTAssertEqual(host.modeName, "video", "photo_state must never switch window mode")
        let obj = try XCTUnwrap(stateResp.result?.objectValue)
        XCTAssertEqual(obj["photo"]?.stringValue, vm.photoToken?.uuidString)
        XCTAssertEqual(obj["name"]?.stringValue, "portrait_test.png")
        XCTAssertEqual(obj["size"]?.arrayValue, [.int(320), .int(200)])
        XCTAssertEqual(obj["is_raw"]?.boolValue, false)
        XCTAssertEqual(obj["revision"]?.intValue, vm.revision)
        XCTAssertEqual(obj["can_undo_claude"]?.boolValue, false)
        XCTAssertEqual(obj["ok_for_claude"]?.boolValue, false)

        // White balance always present with as-shot values.
        let wb = try XCTUnwrap(obj["white_balance"]?.objectValue)
        XCTAssertNotNil(wb["temperature"]?.doubleValue)
        XCTAssertNotNil(wb["tint"]?.doubleValue)
        XCTAssertNotNil(wb["as_shot_temperature"]?.doubleValue)
        XCTAssertNotNil(wb["as_shot_tint"]?.doubleValue)

        // Only changed settings appear.
        let settings = try XCTUnwrap(obj["settings"]?.objectValue)
        XCTAssertEqual(settings["exposure"]?.doubleValue, 0.75)
        XCTAssertNil(settings["contrast"], "Unchanged defaults must be omitted")

        // Protected items appear ONLY as counts, never their contents or paths.
        let counts = try XCTUnwrap(obj["counts"]?.objectValue)
        XCTAssertEqual(counts["masks"]?.intValue, 1)
        XCTAssertEqual(counts["censor"]?.intValue, 1)
        XCTAssertEqual(counts["healing"]?.intValue, 1)
        XCTAssertEqual(counts["retouch"]?.intValue, 1)
        XCTAssertEqual(counts["leaks"]?.intValue, 1)
        XCTAssertEqual(counts["film_leaks"]?.intValue, 1)
        XCTAssertEqual(counts["flares"]?.intValue, 1)
        XCTAssertEqual(counts["effects"]?.intValue, 1)
        XCTAssertEqual(counts["imprint"]?.intValue, 1)
        XCTAssertEqual(counts["depth_blur"]?.intValue, 1)

        let serialized = AssistantMCPFormat.encodeJSONString(stateResp.result!)
        XCTAssertFalse(serialized.contains(tempDir.path), "photo_state must never leak full path")
        XCTAssertFalse(serialized.contains("Sky"), "photo_state must never leak mask names/contents")

        // rawboy_status reports mode and open photo.
        let statusOpen = await handler.handle(AssistantRequest(id: "st1", tool: "rawboy_status"))
        let stObj = try XCTUnwrap(statusOpen.result?.objectValue)
        XCTAssertEqual(stObj["mode"]?.stringValue, "video")
        XCTAssertEqual(stObj["photo_open"]?.boolValue, true)
        XCTAssertEqual(stObj["photo"]?.objectValue?["name"]?.stringValue, "portrait_test.png")

        // photo_catalog lists settings, tone_mappers, film_stocks, bundled_looks, crop_aspects, presets.
        var presetParams = DevelopParams()
        presetParams.contrast = 20
        presetParams.masks = [Masks.newLinear(name: "SecretMask")]
        let testPreset = Presets.capture("Warm Look", presetParams, [.light, .color, .masks, .retouch])
        host.customPresets = [testPreset]

        let catResp = await handler.handle(AssistantRequest(id: "c1", tool: "photo_catalog"))
        XCTAssertNil(catResp.error)
        let cat = try XCTUnwrap(catResp.result?.objectValue)
        XCTAssertEqual(cat["settings"]?.arrayValue?.count, AssistantPhotoSchema.settings.count)
        XCTAssertEqual(cat["tone_mappers"]?.arrayValue?.count, ToneMapper.allCases.count)
        XCTAssertGreaterThanOrEqual(cat["film_stocks"]?.arrayValue?.count ?? 0, 10)
        XCTAssertGreaterThanOrEqual(cat["bundled_looks"]?.arrayValue?.count ?? 0, 10)
        XCTAssertEqual(cat["crop_aspects"]?.arrayValue?.count, CropAspect.allCases.count)
        let catPresets = try XCTUnwrap(cat["presets"]?.arrayValue)
        XCTAssertEqual(catPresets.count, 1)
        XCTAssertEqual(catPresets[0].objectValue?["id"]?.stringValue, testPreset.id)
        XCTAssertEqual(catPresets[0].objectValue?["groups"]?.arrayValue, [.string("light"), .string("color")])
        XCTAssertEqual(catPresets[0].objectValue?["omitted_groups"]?.arrayValue, [.string("retouch"), .string("masks")])

        // Invalid kind & unknown args rejected.
        let badKind = await handler.handle(AssistantRequest(id: "c2", tool: "photo_catalog", arguments: ["kind": .string("bogus")]))
        XCTAssertEqual(badKind.error?.code, .invalid)
        let badArg = await handler.handle(AssistantRequest(id: "s2", tool: "photo_state", arguments: ["extra": .bool(true)]))
        XCTAssertEqual(badArg.error?.code, .invalid)
    }

    // MARK: - 3. Every photo_edit Operation, Pairs, Atomicity, Persistence & Single-Step Undo

    @MainActor
    func testEveryOperationPairsAtomicityAndSingleUndo() async throws {
        let (vm, host, handler) = makeHarness()
        let persistence = RecordingPersistence()
        vm.persistence = persistence
        defer { _ = host }

        let url = try makePNG(named: "edit_ops.png", width: 320, height: 200, bg: (130, 125, 118), gradient: true)
        try await openPhotoAndWait(vm, url: url)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)

        // 1. `set` absolute + `by` relative, curves, bundled LUT, film stock.
        let before1 = vm.state.params
        let rev1 = vm.revision
        let bundledLutID = try XCTUnwrap(Looks.portra400.lutId)
        let edit1 = await handler.handle(AssistantRequest(id: "e1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(rev1),
            "label": .string("warmer look"),
            "operations": .array([
                .object([
                    "op": .string("set"),
                    "values": .object([
                        "tone_mapper": .string("filmic"),
                        "exposure": .double(0.5),
                        "contrast": .double(15),
                        "luma_contrast": .double(10),
                        "highlights": .double(-20),
                        "shadows": .double(25),
                        "whites": .double(8),
                        "blacks": .double(-5),
                        "saturation": .double(12),
                        "red_hue": .double(5),
                        "red_purity": .double(10),
                        "bw_filter": .string("yellow"),
                        "denoise": .double(20),
                        "color_denoise": .double(30),
                        "sharpening": .double(15),
                        "local_contrast": .double(10),
                        "highpass_contrast": .double(5),
                        "grain": .double(15),
                        "grain_size": .double(30),
                        "grain_roughness": .double(20),
                        "grain_color": .double(10),
                        "bloom": .double(12),
                        "anamorphic": .double(8),
                        "anamorphic_color": .string("golden"),
                        "anamorphic_ghosts": .bool(true),
                        "lut": .string(bundledLutID),
                        "lut_amount": .double(80),
                        "vignette_amount": .double(-15),
                        "vignette_midpoint": .double(60),
                        "curves": .object([
                            "rgb": .array([.array([.double(0), .double(0.05)]), .array([.double(0.5), .double(0.55)]), .array([.double(1), .double(0.98)])]),
                        ]),
                    ]),
                    "by": .object([
                        "temperature": .double(300),
                        "tint": .double(5),
                    ]),
                ]),
            ]),
        ]))
        XCTAssertNil(edit1.error, "edit1 failed: \(String(describing: edit1.error))")
        XCTAssertEqual(vm.undoLabel, "Claude: warmer look")
        XCTAssertEqual(vm.state.params.toneMapper, .filmic)
        XCTAssertEqual(vm.state.params.exposure, 0.5)
        XCTAssertEqual(vm.state.params.temperature, before1.temperature + 300, accuracy: 0.01)
        XCTAssertEqual(vm.state.params.tint, before1.tint + 5, accuracy: 0.01)
        XCTAssertEqual(vm.state.params.lut, bundledLutID)
        XCTAssertEqual(vm.state.params.anamorphicColor, .golden)
        XCTAssertEqual(vm.state.params.anamorphicGhosts, true)
        XCTAssertEqual(vm.state.params.bwFilter, .yellow)
        XCTAssertFalse(vm.state.params.curves.isIdentity)
        XCTAssertGreaterThanOrEqual(persistence.savedEvents.count, 1, "Edits must persist via EditsPersistence")

        // Single undo restores exact params.
        let undo1 = await handler.handle(AssistantRequest(id: "u1", tool: "photo_undo", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
        ]))
        XCTAssertNil(undo1.error)
        XCTAssertEqual(vm.state.params, before1, "One photo_undo must restore exact params")

        // 2. Film stock verified & loaded cleanly; unloadable LUT / unknown film rejected without changing anything.
        let badLut = await handler.handle(AssistantRequest(id: "bl", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("bad lut"),
            "operations": .array([
                .object(["op": .string("set"), "values": .object(["exposure": .double(1.0), "lut": .string("asset:luts/DoesNotExist.cube")])]),
            ]),
        ]))
        XCTAssertNotNil(badLut.error)
        XCTAssertEqual(vm.state.params, before1, "Unloadable LUT must change nothing")

        let badFilm = await handler.handle(AssistantRequest(id: "bf", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("bad film"),
            "operations": .array([
                .object(["op": .string("set"), "values": .object(["film": .string("nonexistent_stock")])]),
            ]),
        ]))
        XCTAssertNotNil(badFilm.error)
        XCTAssertEqual(vm.state.params, before1, "Unknown film stock must change nothing")

        let goodFilm = await handler.handle(AssistantRequest(id: "gf", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("portra film"),
            "operations": .array([
                .object(["op": .string("set"), "values": .object(["film": .string("portra400"), "film_amount": .double(85), "film_grain": .double(60), "halation": .double(120)])]),
            ]),
        ]))
        XCTAssertNil(goodFilm.error)
        XCTAssertEqual(vm.state.params.film, "portra400")
        XCTAssertEqual(vm.state.params.filmAmount, 85)
        vm.undo()
        XCTAssertEqual(vm.state.params, before1)

        // 3. Invalid operation in the middle of a batch changes NOTHING.
        let revMid = vm.revision
        let badMid = await handler.handle(AssistantRequest(id: "bm", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(revMid),
            "label": .string("atomic fail"),
            "operations": .array([
                .object(["op": .string("set"), "values": .object(["exposure": .double(1.2)])]),
                .object(["op": .string("set"), "values": .object(["exposure": .double(99.0)])]), // out of range, no silent clamp!
                .object(["op": .string("rotate"), "quarter_turns": .int(1)]),
            ]),
        ]))
        XCTAssertEqual(badMid.error?.code, .invalid)
        XCTAssertTrue(badMid.error?.message.contains("operations[1]") == true)
        XCTAssertEqual(vm.revision, revMid)
        XCTAssertEqual(vm.state.params, before1, "Invalid op in middle must change nothing")

        // 4. Geometry operations in pairs: crop + rotate + flip + straighten, then single undo!
        let geomResp = await handler.handle(AssistantRequest(id: "g1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("reframe"),
            "operations": .array([
                .object(["op": .string("crop"), "rect": .array([.double(0.1), .double(0.1), .double(0.9), .double(0.9)])]),
                .object(["op": .string("rotate"), "quarter_turns": .int(1)]),
                .object(["op": .string("flip"), "direction": .string("horizontal")]),
                .object(["op": .string("straighten"), "degrees": .double(2.5)]),
                .object(["op": .string("straighten"), "by": .double(-1.0)]),
            ]),
        ]))
        XCTAssertNil(geomResp.error)
        XCTAssertEqual(vm.state.params.rotation, 1)
        XCTAssertEqual(vm.state.params.straighten, 1.5, accuracy: 0.01)
        // Verify exact CropMath parity
        var expectedGeom = before1.withCrop(CropRect(0.1, 0.1, 0.9, 0.9))
        expectedGeom = CropMath.rotatePerspective(expectedGeom, quarterTurns: 1)
        expectedGeom.rotation = 1
        expectedGeom = expectedGeom.withCrop(CropMath.rotate(expectedGeom.crop, quarterTurns: 1))
        expectedGeom = CropMath.flip(expectedGeom, vertical: false)
        expectedGeom.straighten = 1.5
        XCTAssertEqual(vm.state.params, expectedGeom)
        vm.undo()
        XCTAssertEqual(vm.state.params, before1)

        // 5. Crop by aspect & crop reset
        let aspectResp = await handler.handle(AssistantRequest(id: "g2", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("square crop"),
            "operations": .array([
                .object(["op": .string("crop"), "aspect": .string("1:1")]),
            ]),
        ]))
        XCTAssertNil(aspectResp.error)
        let lensSq = vm.lensFor(vm.state.params)
        XCTAssertEqual(lensSq.outputWidth, lensSq.outputHeight, accuracy: 2)
        vm.undo()
        XCTAssertEqual(vm.state.params, before1)

        // 6. white_balance_auto
        let wbResp = await handler.handle(AssistantRequest(id: "wb1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("auto wb"),
            "operations": .array([
                .object(["op": .string("white_balance_auto"), "rect": .array([.double(0.2), .double(0.2), .double(0.8), .double(0.8)])]),
            ]),
        ]))
        XCTAssertNil(wbResp.error)
        vm.undo()
        XCTAssertEqual(vm.state.params, before1)

        // 7. `auto` + `set` in one call -> ONE undo step, AND verify autoDenoise causes NO second step or late change!
        let autoResp = await handler.handle(AssistantRequest(id: "a1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("auto + warmer"),
            "operations": .array([
                .object(["op": .string("auto")]),
                .object(["op": .string("set"), "by": .object(["exposure": .double(0.25), "temperature": .double(200)])]),
            ]),
        ]))
        XCTAssertNil(autoResp.error)
        let afterAutoParams = vm.state.params
        let afterAutoRev = vm.revision
        // Wait longer than EditorViewModel's 120ms autoDenoise debounce to prove no late mutation occurs.
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(vm.state.params, afterAutoParams, "No late autoDenoise change may occur after photo_edit returns")
        XCTAssertEqual(vm.revision, afterAutoRev)
        vm.undo()
        XCTAssertEqual(vm.state.params, before1, "One undo after auto + set must restore exact before params")
        XCTAssertFalse(vm.state.canUndo, "Must be strictly ONE undo step")

        // 8. `preset`: applies allowed groups, omits masks/retouch/healing/leaks AND depthBlur, names omitted in answer!
        var pSrc = DevelopParams()
        pSrc.exposure = 0.8
        pSrc.saturation = 18
        pSrc.lensDistortion = 12
        pSrc.depthBlur = 45
        pSrc.retouchBlemishes = 50
        pSrc.blemishRemoval = 40
        pSrc.masks = [Masks.newLinear(name: "Mask1")]
        pSrc.filmLeaks = [FilmLeaks.random(type: .blob, aspect: 1.6, seed: 7)]
        let mixedPreset = Presets.capture("Mixed Preset", pSrc, [.light, .color, .detail, .lens, .masks, .retouch, .healing, .leaks])
        host.customPresets = [mixedPreset]

        let presetResp = await handler.handle(AssistantRequest(id: "pr1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("apply preset"),
            "operations": .array([
                .object(["op": .string("preset"), "id": .string(mixedPreset.id)]),
            ]),
        ]))
        XCTAssertNil(presetResp.error)
        let prObj = try XCTUnwrap(presetResp.result?.objectValue)
        XCTAssertEqual(vm.state.params.exposure, 0.8)
        XCTAssertEqual(vm.state.params.saturation, 18)
        XCTAssertEqual(vm.state.params.lensDistortion, 12)
        // Protected fields from preset MUST NOT be applied!
        XCTAssertEqual(vm.state.params.depthBlur, 0)
        XCTAssertEqual(vm.state.params.retouchBlemishes, 0)
        XCTAssertEqual(vm.state.params.blemishRemoval, 0)
        XCTAssertTrue(vm.state.params.masks.isEmpty)
        XCTAssertTrue(vm.state.params.filmLeaks.isEmpty)
        let omittedGroups = Set(prObj["omitted_groups"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        XCTAssertEqual(omittedGroups, ["masks", "retouch", "healing", "leaks"])
        let warnings = prObj["warnings"]?.arrayValue?.compactMap(\.stringValue) ?? []
        XCTAssertTrue(warnings.contains { $0.contains("depthBlur") })
        vm.undo()
        XCTAssertEqual(vm.state.params, before1)

        // 9. `reset` resets ONLY whitelisted fields, preserving masks/Censor/healing/retouch/geometry/disabledSections.
        var rich = before1
        rich.exposure = 1.5
        rich.saturation = 30
        rich.censor = [CensorLayer(.blur)]
        rich.masks = [Masks.newRadial(name: "KeepMe")]
        rich.healSpots = [HealSpot(x: 0.4, y: 0.4, radius: 0.03)]
        rich.retouchSkinEven = 40
        rich.disabledSections = ["effects"]
        rich.rotation = 1
        vm.update(rich)
        let resetResp = await handler.handle(AssistantRequest(id: "rs1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("reset look"),
            "operations": .array([.object(["op": .string("reset")])]),
        ]))
        XCTAssertNil(resetResp.error)
        XCTAssertEqual(vm.state.params.exposure, vm.state.defaults.exposure)
        XCTAssertEqual(vm.state.params.saturation, vm.state.defaults.saturation)
        XCTAssertEqual(vm.state.params.censor, rich.censor)
        XCTAssertEqual(vm.state.params.masks, rich.masks)
        XCTAssertEqual(vm.state.params.healSpots, rich.healSpots)
        XCTAssertEqual(vm.state.params.retouchSkinEven, 40)
        XCTAssertEqual(vm.state.params.disabledSections, ["effects"])
        XCTAssertEqual(vm.state.params.rotation, 1)
    }

    // MARK: - 4. Protected-Field Attack Table

    @MainActor
    func testProtectedFieldsAttackTableAndPureGuard() async throws {
        // A. Pure guard rejects mutation of EVERY SINGLE protected field individually.
        let base = DevelopParams()
        let protectedMutations: [(String, (inout DevelopParams) -> Void)] = [
            ("censor", { $0.censor = [CensorLayer(.blur)] }),
            ("healSpots", { $0.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.02)] }),
            ("blemishRemoval", { $0.blemishRemoval = 25 }),
            ("bumpRemoval", { $0.bumpRemoval = 25 }),
            ("masks", { $0.masks = [Masks.newLinear(name: "M")] }),
            ("skinRetouch", { $0.skinRetouch = 10 }),
            ("portraitRetouch", { $0.portraitRetouch = 30 }),
            ("retouchBlemishes", { $0.retouchBlemishes = 30 }),
            ("retouchSkinEven", { $0.retouchSkinEven = 30 }),
            ("retouchRedness", { $0.retouchRedness = 30 }),
            ("retouchUnderEye", { $0.retouchUnderEye = 30 }),
            ("retouchLines", { $0.retouchLines = 30 }),
            ("retouchShine", { $0.retouchShine = 30 }),
            ("faces", {
                var v = FaceValues()
                v[.blemishes] = 20
                $0.faces = FaceRetouch(all: v)
            }),
            ("leaks", { $0.leaks = [LightLeaks.newLeak(.streak)] }),
            ("filmLeaks", { $0.filmLeaks = [FilmLeaks.random(type: .edge, aspect: 1.5, seed: 1)] }),
            ("flares", { $0.flares = [LensFlares.random(type: .hoop, aspect: 1.5, seed: 0.2)] }),
            ("fx", { $0.fx = [LightEffects.newEffect(.lightning, aspect: 1.5)] }),
            ("imprint", { $0.imprint = Imprint(.date(text: "01 01 '26", style: .classic)) }),
            ("depthBlur", { $0.depthBlur = 40 }),
            ("depthFocus", { $0.depthFocus = 60 }),
            ("depthFalloff", { $0.depthFalloff = 70 }),
            ("depthEdge", { $0.depthEdge = 50 }),
            ("disabledSections", { $0.disabledSections = ["light"] }),
            ("scale", { $0.scale = 120 }),
            ("monoFx", { $0.monoFx = true }),
            ("filmHalo", { $0.filmHalo = 50 }),
            ("extremeHalation", { $0.extremeHalation = true }),
            ("tone", {
                var t = Tone.none
                t[levels: .rgb] = LevelsSetting(black: 10)
                $0.tone = t
            }),
            ("finish", {
                var f = Finish.none
                f.exposure = 0.5
                $0.finish = f
            }),
            ("lookPick", { $0.lookPick = "custom" }),
            ("displaySource", { $0.displaySource = true }),
            ("clipLevel", { $0.clipLevel = 0.9 }),
            ("wideColor", { $0.wideColor = true }),
            ("wideFilm", { $0.wideFilm = true }),
            ("labSaturation", { $0.labSaturation = true }),
            ("perspectiveVertical without rotate/flip", { $0.perspectiveVertical = 15 }),
            ("perspectiveHorizontal without rotate/flip", { $0.perspectiveHorizontal = -15 }),
        ]
        for (name, mutate) in protectedMutations {
            var mutated = base
            mutate(&mutated)
            XCTAssertThrowsError(
                try AssistantPhotoEdits.verifyProtectedUnchanged(before: base, after: mutated, allowPerspectiveTransform: false),
                "Guard must reject mutation of protected field '\(name)'"
            )
        }

        // B. Handler refuses attempts to set protected fields via `set.values` and `set.by`.
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let url = try makePNG(named: "protected_table.png", width: 280, height: 200)
        var initial = DevelopParams()
        initial.censor = [CensorLayer(.blur)]
        initial.masks = [Masks.newLinear(name: "Keep")]
        initial.healSpots = [HealSpot(x: 0.3, y: 0.3, radius: 0.02)]
        initial.blemishRemoval = 30
        initial.portraitRetouch = 40
        initial.depthBlur = 25
        initial.disabledSections = ["portrait"]
        initial.scale = 110
        try await openPhotoAndWait(vm, url: url, initial: initial)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)
        let protectedBefore = vm.state.params

        let forbiddenKeys = [
            "censor", "heal_spots", "healSpots", "blemish_removal", "blemishRemoval", "bump_removal",
            "masks", "skin_retouch", "portrait_retouch", "retouch_blemishes", "retouch_skin_even",
            "retouch_redness", "retouch_under_eye", "retouch_lines", "retouch_shine", "faces",
            "leaks", "film_leaks", "flares", "fx", "effects", "imprint",
            "depth_blur", "depth_focus", "depth_falloff", "depth_edge",
            "disabled_sections", "disabledSections", "scale",
            "perspective_vertical", "perspective_horizontal", "lens_distortion", "lens_profile", "ai_denoise",
        ]
        for key in forbiddenKeys {
            let resp = await handler.handle(AssistantRequest(id: "atk-\(key)", tool: "photo_edit", arguments: [
                "photo": .string(token),
                "expected_revision": .int(vm.revision),
                "label": .string("attack \(key)"),
                "operations": .array([.object(["op": .string("set"), "values": .object([key: .double(10)])])]),
            ]))
            XCTAssertEqual(resp.error?.code, .invalid, "Attempt to set '\(key)' must be refused")
            XCTAssertTrue(resp.error?.message.contains(key) == true, "Error must name rejected key '\(key)'")
            XCTAssertEqual(vm.state.params, protectedBefore)
        }

        // C. Valid edits + undo never alter any protected field.
        let okEdit = await handler.handle(AssistantRequest(id: "ok-prot", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("brighter + rotate"),
            "operations": .array([
                .object(["op": .string("set"), "values": .object(["exposure": .double(0.6)])]),
                .object(["op": .string("rotate"), "quarter_turns": .int(1)]),
                .object(["op": .string("flip"), "direction": .string("vertical")]),
            ]),
        ]))
        XCTAssertNil(okEdit.error)
        XCTAssertNoThrow(try AssistantPhotoEdits.verifyProtectedUnchanged(before: protectedBefore, after: vm.state.params, allowPerspectiveTransform: true))
        let undoResp = await handler.handle(AssistantRequest(id: "u-prot", tool: "photo_undo", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
        ]))
        XCTAssertNil(undoResp.error)
        XCTAssertEqual(vm.state.params, protectedBefore)
    }

    /** Healing and skin runs end: a photo that had one can be marked OK for Claude again and isn't "busy" for good. */
    @MainActor
    func testPhotoIsNotBusyForeverAfterHealing() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let url = try makePNG(named: "healed.png", width: 300, height: 210, gradient: true)
        try await openPhotoAndWait(vm, url: url)
        XCTAssertFalse(vm.session.isHealingOrRetouching)

        vm.update { $0.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.04)] }
        XCTAssertTrue(vm.session.isHealingOrRetouching, "A scheduled heal counts as busy before it starts")
        var deadline = Date().addingTimeInterval(20)
        while vm.session.isHealingOrRetouching && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(vm.session.isHealingOrRetouching)

        // Auto develop looks for skin, which schedules a heal run with nothing to heal.
        _ = await vm.computeAutoDevelop()
        deadline = Date().addingTimeInterval(20)
        while vm.session.isHealingOrRetouching && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertFalse(vm.session.isHealingOrRetouching)

        let state = await handler.handle(AssistantRequest(id: "h1", tool: "photo_state", arguments: [:]))
        XCTAssertEqual(state.result?.objectValue?["busy"]?.boolValue, false)
    }

    // MARK: - 5. Slider Drag Before, During and After Calls

    @MainActor
    func testSliderDragBeforeDuringAndAfterCall() async throws {
        let (vm, host, handler) = makeHarness(dragWait: 0.25)
        defer { _ = host }
        let url = try makePNG(named: "drag_test.png", width: 260, height: 180)
        try await openPhotoAndWait(vm, url: url)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)
        let startParams = vm.state.params

        // 1. User drags slider BEFORE Claude edits -> separate undo steps (no coalescing into user's drag!).
        vm.beginUserDrag()
        vm.update { $0.contrast = 20 }
        vm.endUserDrag()
        let afterUserDrag = vm.state.params

        let claudeEdit = await handler.handle(AssistantRequest(id: "d1", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("add exposure"),
            "operations": .array([.object(["op": .string("set"), "values": .object(["exposure": .double(0.5)])])]),
        ]))
        XCTAssertNil(claudeEdit.error)
        let afterClaude = vm.state.params
        XCTAssertEqual(afterClaude.contrast, 20)
        XCTAssertEqual(afterClaude.exposure, 0.5)

        // 2. User drags slider IMMEDIATELY AFTER Claude edits -> MUST NOT merge into Claude's step!
        vm.beginUserDrag()
        vm.update { $0.saturation = 15 }
        vm.endUserDrag()
        XCTAssertFalse(vm.canUndoAssistant, "User drag after Claude must be its own newest step")
        let refuseUndo = await handler.handle(AssistantRequest(id: "du1", tool: "photo_undo", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
        ]))
        XCTAssertEqual(refuseUndo.error?.code, .not_allowed, "photo_undo must never undo user's own slider drag")

        // Undoing user's drag restores Claude's state; then photo_undo undoes Claude's step back to user's earlier drag!
        vm.undo()
        XCTAssertEqual(vm.state.params, afterClaude)
        XCTAssertTrue(vm.canUndoAssistant)
        let undoClaude = await handler.handle(AssistantRequest(id: "du2", tool: "photo_undo", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
        ]))
        XCTAssertNil(undoClaude.error)
        XCTAssertEqual(vm.state.params, afterUserDrag)
        vm.undo()
        XCTAssertEqual(vm.state.params, startParams)

        // 3. Drag DURING call exceeding wait -> app_busy, nothing changes.
        vm.beginUserDrag()
        let busyResp = await handler.handle(AssistantRequest(id: "d-busy", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("while dragging"),
            "operations": .array([.object(["op": .string("set"), "values": .object(["exposure": .double(1.0)])])]),
        ]))
        vm.endUserDrag()
        XCTAssertEqual(busyResp.error?.code, .app_busy)
        XCTAssertEqual(vm.state.params, startParams)

        // 4. Drag DURING call where user moves slider and releases -> call sees revision moved and returns `stale` (user edit preserved!).
        let revBeforeDrag = vm.revision
        vm.beginUserDrag()
        let releaseTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            vm.update { $0.shadows = 35 }
            vm.endUserDrag()
        }
        let staleDuringDrag = await handler.handle(AssistantRequest(id: "d-stale", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(revBeforeDrag),
            "label": .string("race drag"),
            "operations": .array([.object(["op": .string("set"), "values": .object(["exposure": .double(1.0)])])]),
        ]))
        await releaseTask.value
        XCTAssertEqual(staleDuringDrag.error?.code, .stale)
        XCTAssertEqual(vm.state.params.shadows, 35, "User's slider edit during drag must never be lost")
        XCTAssertEqual(vm.state.params.exposure, startParams.exposure)
    }

    // MARK: - 6. OK for Claude Mark Invalidation, Preservation, Crops, Turns, Flips & Persistence

    func testPhotoClaudeCheckRulesAndPersistence() throws {
        let urlA = try makePNG(named: "check_a.png", width: 320, height: 200)
        let urlB = try makePNG(named: "check_b.png", width: 340, height: 210)
        let stampA = try XCTUnwrap(VideoFileStamp.read(atPath: urlA.path))
        let stampB = try XCTUnwrap(VideoFileStamp.read(atPath: urlB.path))
        let macA = "mac-AAA"
        let macB = "mac-BBB"
        let defaults = DevelopParams()

        var base = DevelopParams()
        base.censor = [CensorLayer(.blur)]
        base.masks = [Masks.newLinear(name: "M")]
        base.cropLeft = 0.1
        base.cropTop = 0.1
        base.cropRight = 0.9
        base.cropBottom = 0.9

        let storeURL = tempDir.appendingPathComponent("checks-store.json")
        let checkStore = PhotoClaudeCheckStore(fileURL: storeURL, limit: 2)
        let check = PhotoClaudeCheck.make(url: urlA, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macA)
        try checkStore.set(check)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: urlA.deletingPathExtension().appendingPathExtension("xmp").path),
                       "OK for Claude mark must NEVER be written to the sidecar")

        // A. Changes that MUST KEEP the mark valid:
        let keepCases: [(String, (inout DevelopParams) -> Void)] = [
            ("identical", { _ in }),
            ("light/colour/detail/grain/bloom/anamorphic/vignette", {
                $0.toneMapper = .sigmoid
                $0.exposure = 1.2
                $0.contrast = 25
                $0.lumaContrast = -10
                $0.highlights = -30
                $0.shadows = 40
                $0.whites = 10
                $0.blacks = -15
                $0.temperature = 6400
                $0.tint = 12
                $0.saturation = 20
                $0.redHue = 10
                $0.bwFilter = .orange
                $0.denoise = 30
                $0.colorDenoise = 40
                $0.sharpening = 25
                $0.localContrast = 15
                $0.highpassContrast = 10
                $0.grain = 30
                $0.bloom = 20
                $0.anamorphic = 15
                $0.film = "portra400"
                $0.lut = Looks.gold200.lutId
                $0.vignetteAmount = -20
            }),
            ("tighter crop inside marked region", {
                $0.cropLeft = 0.2
                $0.cropTop = 0.2
                $0.cropRight = 0.8
                $0.cropBottom = 0.8
            }),
            ("rotate 90 CW with CropMath.rotate", {
                $0.rotation = 1
                $0 = $0.withCrop(CropMath.rotate($0.crop, quarterTurns: 1))
            }),
            ("rotate 180 + tighter crop", {
                $0.rotation = 2
                let r = CropMath.rotate($0.crop, quarterTurns: 2)
                $0 = $0.withCrop(CropRect(r.left + 0.05, r.top + 0.05, r.right - 0.05, r.bottom - 0.05))
            }),
            ("flip horizontal via CropMath.flip", {
                $0 = CropMath.flip($0, vertical: false)
            }),
            ("rotate 90 CW then flip vertical via CropMath.flip", {
                $0.rotation = 1
                $0 = $0.withCrop(CropMath.rotate($0.crop, quarterTurns: 1))
                $0 = CropMath.flip($0, vertical: true)
            }),
        ]
        for (label, mutate) in keepCases {
            var p = base
            mutate(&p)
            XCTAssertTrue(
                checkStore.isValid(url: urlA, params: p, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macA),
                "Mark MUST stay valid after: \(label)"
            )
        }

        // B. Changes that MUST INVALIDATE the mark (and changing back MUST restore validity!):
        let invalidateCases: [(String, (inout DevelopParams) -> Void)] = [
            ("wider crop outside marked region", { $0.cropLeft = 0.05 }),
            ("rotated crop extending outside marked region", {
                $0.rotation = 1
                $0 = $0.withCrop(CropRect(0.0, 0.1, 0.9, 0.9))
            }),
            ("crop extending past frame", { $0.cropLeft = -0.1 }),
            ("straighten changed", { $0.straighten = 2.0 }),
            ("perspectiveVertical changed", { $0.perspectiveVertical = 10 }),
            ("perspectiveHorizontal changed", { $0.perspectiveHorizontal = -10 }),
            ("scale changed", { $0.scale = 115 }),
            ("lensProfile toggled", { $0.lensProfile = false }),
            ("lensDistortion changed", { $0.lensDistortion = 5 }),
            ("lensAnamorphic changed", { $0.lensAnamorphic = -5 }),
            ("lensFisheye changed", { $0.lensFisheye = 10 }),
            ("lensCrop changed", { $0.lensCrop = -5 }),
            ("caRed changed", { $0.caRed = 10 }),
            ("caBlue changed", { $0.caBlue = -10 }),
            ("Censor removed", { $0.censor = [] }),
            ("Censor added (even for the better)", { $0.censor.append(CensorLayer(.mosaic)) }),
            ("healing stroke added", { $0.healSpots = [HealSpot(x: 0.5, y: 0.5, radius: 0.02)] }),
            ("blemishRemoval changed", { $0.blemishRemoval = 20 }),
            ("mask removed", { $0.masks = [] }),
            ("portrait retouch changed", { $0.retouchBlemishes = 10 }),
            ("light leak added", { $0.leaks = [LightLeaks.newLeak(.glow)] }),
            ("film leak added", { $0.filmLeaks = [FilmLeaks.random(type: .edge, aspect: 1.6, seed: 3)] }),
            ("flare added", { $0.flares = [LensFlares.random(type: .star, aspect: 1.6, seed: 0.3)] }),
            ("light effect added", { $0.fx = [LightEffects.newEffect(.sparks, aspect: 1.6)] }),
            ("depth blur changed", { $0.depthBlur = 15 }),
            ("imprint added", { $0.imprint = Imprint(.date(text: "30 12 '26", style: .classic)) }),
            ("section switched off (disabledSections)", { $0.disabledSections = ["light"] }),
        ]
        for (label, mutate) in invalidateCases {
            var p = base
            mutate(&p)
            XCTAssertFalse(
                checkStore.isValid(url: urlA, params: p, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macA),
                "Mark MUST be invalid after: \(label)"
            )
        }

        // Lensfun profile change invalidates mark; returning to nil restores it.
        XCTAssertFalse(checkStore.isValid(url: urlA, params: base, defaults: defaults, lensfunLabel: "SomeLens", stamp: stampA, macID: macA))
        // Different Mac ID invalidates mark.
        XCTAssertFalse(checkStore.isValid(url: urlA, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macB))
        // Different file stamp (mtime changed by nanoseconds) invalidates mark.
        try bumpModNanos(at: urlA.path)
        let bumpedStamp = try XCTUnwrap(VideoFileStamp.read(atPath: urlA.path))
        XCTAssertNotEqual(bumpedStamp, stampA)
        XCTAssertFalse(checkStore.isValid(url: urlA, params: base, defaults: defaults, lensfunLabel: nil, stamp: bumpedStamp, macID: macA))
        // Changing back to exact marked values + original stamp is valid again!
        XCTAssertTrue(checkStore.isValid(url: urlA, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macA))

        // Entry cap (limit == 2) evicts oldest entry.
        let urlC = try makePNG(named: "check_c.png", width: 360, height: 220)
        let stampC = try XCTUnwrap(VideoFileStamp.read(atPath: urlC.path))
        try checkStore.set(PhotoClaudeCheck.make(url: urlB, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampB, macID: macA, now: Date().addingTimeInterval(1)))
        try checkStore.set(PhotoClaudeCheck.make(url: urlC, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampC, macID: macA, now: Date().addingTimeInterval(2)))
        XCTAssertEqual(checkStore.allChecks().count, 2)
        XCTAssertFalse(checkStore.isValid(url: urlA, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampA, macID: macA))

        // Revoke removes entry permanently.
        XCTAssertTrue(try checkStore.revoke(url: urlC, macID: macA))
        XCTAssertFalse(checkStore.isValid(url: urlC, params: base, defaults: defaults, lensfunLabel: nil, stamp: stampC, macID: macA))
    }

    // MARK: - 7. photo_look Refusals, Covered Area Pixel Proof, Region & Metadata-Free JPEG

    @MainActor
    func testPhotoLookRefusalsCoveredAreaAndCleanJPEG() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        // Bright red dot (240, 20, 20) in centre on solid blue background (20, 50, 220).
        // Censor wash layer over the centre with a painted blue stroke averages & covers the red spot completely.
        let url = try makePNG(named: "secret_subject_name.png", width: 320, height: 200, bg: (20, 50, 220), center: (240, 20, 20), centerFraction: 0.12)
        var initial = DevelopParams()
        var censorLayer = CensorLayer(.wash)
        censorLayer.size = 0.08
        censorLayer.strength = 100
        censorLayer.softness = 0
        censorLayer.shapes = [CensorShape(kind: .rect, cx: 0.5, cy: 0.5, rx: 0.25, ry: 0.25)]
        censorLayer.strokes = [CensorStroke(radius: 0.25, hardness: 100, points: [0.5, 0.5], colour: "#1432DC", colourMix: 100)]
        initial.censor = [censorLayer]
        try await openPhotoAndWait(vm, url: url, initial: initial)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)

        // 1. Refused when unmarked.
        let rUnmarked = await handler.handle(AssistantRequest(id: "l1", tool: "photo_look", arguments: ["photo": .string(token)]))
        XCTAssertEqual(rUnmarked.error?.code, .not_allowed)
        XCTAssertNil(rUnmarked.image)

        // Mark OK for Claude.
        try markCurrentPhotoOK(host)

        // 2. Refused when Pictures == Never.
        host.picturesAllowed = false
        let rNever = await handler.handle(AssistantRequest(id: "l2", tool: "photo_look", arguments: ["photo": .string(token)]))
        XCTAssertEqual(rNever.error?.code, .not_allowed)
        XCTAssertNil(rNever.image)
        host.picturesAllowed = true

        // 3. Refused when switch off.
        host.isAssistantEnabled = false
        let rOff = await handler.handle(AssistantRequest(id: "l3", tool: "photo_look", arguments: ["photo": .string(token)]))
        XCTAssertEqual(rOff.error?.code, .off)
        XCTAssertNil(rOff.image)
        host.isAssistantEnabled = true

        // 4. Refused when Stopped.
        host.activity.stop()
        let rStop = await handler.handle(AssistantRequest(id: "l4", tool: "photo_look", arguments: ["photo": .string(token)]))
        XCTAssertEqual(rStop.error?.code, .not_allowed)
        XCTAssertNil(rStop.image)
        host.activity.allowAgain()

        // 5. Refused on stale revision & invalid long_side.
        let rStale = await handler.handle(AssistantRequest(id: "l5", tool: "photo_look", arguments: [
            "photo": .string(token), "expected_revision": .int(vm.revision + 99),
        ]))
        XCTAssertEqual(rStale.error?.code, .stale)
        let rTooBig = await handler.handle(AssistantRequest(id: "l6", tool: "photo_look", arguments: [
            "photo": .string(token), "long_side": .int(2000),
        ]))
        XCTAssertEqual(rTooBig.error?.code, .invalid)

        // 6. Succeeds when marked: verify revision, JPEG has zero metadata/file name, AND covered centre is NOT red!
        let okLook = await handler.handle(AssistantRequest(id: "l-ok", tool: "photo_look", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "long_side": .int(320),
        ]))
        XCTAssertNil(okLook.error, "photo_look failed: \(String(describing: okLook.error))")
        XCTAssertEqual(okLook.result?.objectValue?["revision"]?.intValue, vm.revision)
        let payload = try XCTUnwrap(okLook.image)
        XCTAssertEqual(payload.mimeType, "image/jpeg")
        let jpegData = try XCTUnwrap(Data(base64Encoded: payload.data))
        XCTAssertGreaterThan(jpegData.count, 100)

        // Helper formatting keeps image and never puts base64 or file name in text.
        let formatted = AssistantMCPFormat.format(tool: "photo_look", response: okLook)
        XCTAssertNotNil(formatted.image)
        XCTAssertFalse(formatted.text.contains(payload.data))
        XCTAssertFalse(formatted.text.contains("secret_subject_name"))

        // Verify zero EXIF/XMP/IPTC/TIFF metadata and no filename in JPEG bytes.
        XCTAssertNil(jpegData.range(of: Data("secret_subject_name".utf8)))
        let imgSrc = try XCTUnwrap(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let props = (CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [CFString: Any]) ?? [:]
        XCTAssertNil(props[kCGImagePropertyExifDictionary], "JPEG must carry no EXIF dictionary")
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "JPEG must carry no GPS dictionary")
        XCTAssertNil(props[kCGImagePropertyIPTCDictionary], "JPEG must carry no IPTC dictionary")
        XCTAssertNil(props[kCGImagePropertyTIFFDictionary], "JPEG must carry no TIFF dictionary")

        // Pixel proof: centre was bright red (240, 20, 20) in source PNG, covered with blue Censor -> MUST be blue, NOT red!
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(imgSrc, 0, nil))
        let centerRGB = averageRGB(in: decoded, normRect: CGRect(x: 0.42, y: 0.42, width: 0.16, height: 0.16))
        XCTAssertGreaterThan(centerRGB.b, centerRGB.r + 80, "Covered centre must be blue (covered), not red: got \(centerRGB)")

        // 7. `region` look zooms into part of the marked picture and still covers centre!
        let regLook = await handler.handle(AssistantRequest(id: "l-reg", tool: "photo_look", arguments: [
            "photo": .string(token),
            "long_side": .int(200),
            "region": .array([.double(0.25), .double(0.25), .double(0.75), .double(0.75)]),
        ]))
        XCTAssertNil(regLook.error, "region photo_look failed: \(String(describing: regLook.error))")
        let regJPEG = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(regLook.image).data))
        let regImg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(try XCTUnwrap(CGImageSourceCreateWithData(regJPEG as CFData, nil)), 0, nil))
        let regCenter = averageRGB(in: regImg, normRect: CGRect(x: 0.35, y: 0.35, width: 0.3, height: 0.3))
        XCTAssertGreaterThan(regCenter.b, regCenter.r + 80, "Covered centre in region crop must remain covered")

        // 8. File modified on disk invalidates mark -> photo_look refuses!
        try bumpModNanos(at: url.path)
        let rChangedFile = await handler.handle(AssistantRequest(id: "l-chg", tool: "photo_look", arguments: ["photo": .string(token)]))
        XCTAssertEqual(rChangedFile.error?.code, .not_allowed)
        XCTAssertNil(rChangedFile.image)
    }

    // MARK: - 8. Opening Another Photo During Auto, Export and Look

    @MainActor
    func testAnotherPhotoOpenedInvalidatesOldTokenAndStopsLook() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        let url1 = try makePNG(named: "photo_one.png", width: 320, height: 200, bg: (200, 60, 60))
        let url2 = try makePNG(named: "photo_two.png", width: 360, height: 220, bg: (40, 180, 70))
        try await openPhotoAndWait(vm, url: url1)
        let token1 = try XCTUnwrap(vm.photoToken?.uuidString)
        let rev1 = vm.revision
        try markCurrentPhotoOK(host)

        // Open photo 2 -> any call with token1 returns `stale` and changes nothing!
        try await openPhotoAndWait(vm, url: url2)
        let params2Before = vm.state.params

        let staleEdit = await handler.handle(AssistantRequest(id: "o1", tool: "photo_edit", arguments: [
            "photo": .string(token1),
            "expected_revision": .int(rev1),
            "label": .string("stale edit"),
            "operations": .array([.object(["op": .string("auto")])]),
        ]))
        XCTAssertEqual(staleEdit.error?.code, .stale)
        XCTAssertEqual(vm.state.params, params2Before)

        let staleLook = await handler.handle(AssistantRequest(id: "o2", tool: "photo_look", arguments: ["photo": .string(token1)]))
        XCTAssertEqual(staleLook.error?.code, .stale)
        XCTAssertNil(staleLook.image)

        let staleUndo = await handler.handle(AssistantRequest(id: "o3", tool: "photo_undo", arguments: [
            "photo": .string(token1), "expected_revision": .int(rev1),
        ]))
        XCTAssertEqual(staleUndo.error?.code, .stale)

        // Open photo 1 while photo_look on photo 2 is in flight -> photo_look must return `stale` and send NO image!
        let token2 = try XCTUnwrap(vm.photoToken?.uuidString)
        try markCurrentPhotoOK(host)
        let lookTask = Task { @MainActor in
            await handler.handle(AssistantRequest(id: "race-look", tool: "photo_look", arguments: [
                "photo": .string(token2), "long_side": .int(360),
            ]))
        }
        // Switch immediately to photo 1 on the next hop while photo_look renders off-main.
        await Task.yield()
        try await openPhotoAndWait(vm, url: url1)
        let raceResp = await lookTask.value
        if raceResp.image != nil {
            // Only valid if photo_look completed BEFORE openPhotoAndWait replaced photoToken.
            XCTAssertEqual(raceResp.result?.objectValue?["photo"]?.stringValue, token2)
        } else {
            XCTAssertEqual(raceResp.error?.code, .stale)
        }
    }

    // MARK: - 9. photo_export: Non-Overwriting Free Names, Unmarked Reporting, Isolation & Cancel/Stop

    @MainActor
    func testPhotoExportFreeNamesIsolationAndCancel() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        let exportDir = tempDir.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)

        let url = try makePNG(named: "sunset.png", width: 320, height: 200, bg: (220, 120, 40), gradient: true)
        let url2 = try makePNG(named: "other.png", width: 340, height: 210, bg: (60, 120, 220))
        try await openPhotoAndWait(vm, url: url)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)

        let rememberedBefore = vm.exportSettings
        XCTAssertNil(vm.lastExport)

        // 1. Unapproved folder -> needs_approval + queues pending request.
        let unapproved = await handler.handle(AssistantRequest(id: "ex0", tool: "photo_export", arguments: [
            "photo": .string(token),
            "folder": .string(exportDir.path),
        ]))
        XCTAssertEqual(unapproved.error?.code, .needs_approval)
        XCTAssertEqual(host.approvals.pendingRequests.count, 1)

        // Approve the folder!
        host.approvals.answer(id: host.approvals.pendingRequests[0].id, allow: true)

        // 2. Colliding with user batch export -> app_busy.
        host.isProBatchExporting = true
        let busyExp = await handler.handle(AssistantRequest(id: "ex-busy", tool: "photo_export", arguments: [
            "photo": .string(token),
            "folder": .string(exportDir.path),
        ]))
        XCTAssertEqual(busyExp.error?.code, .app_busy)
        host.isProBatchExporting = false

        // 3. Pre-create existing file `sunset-rawboy.jpg` with sentinel bytes -> export MUST pick `sunset-rawboy 2.jpg` and never replace!
        let existing = exportDir.appendingPathComponent("sunset-rawboy.jpg")
        let sentinel = Data("DO-NOT-OVERWRITE".utf8)
        try sentinel.write(to: existing)

        let startExp = await handler.handle(AssistantRequest(id: "ex1", tool: "photo_export", arguments: [
            "photo": .string(token),
            "folder": .string(exportDir.path),
            "format": .string("jpeg"),
            "quality": .int(85),
            "long_side": .int(200),
        ]))
        XCTAssertNil(startExp.error, "photo_export start failed: \(String(describing: startExp.error))")
        let jobID = try XCTUnwrap(startExp.result?.objectValue?["job"]?.stringValue)

        // Open another photo while the export job runs -> export finishes its snapshot cleanly without disturbing photo 2!
        try await openPhotoAndWait(vm, url: url2)

        let waitResp = await handler.handle(AssistantRequest(id: "ex1-w", tool: "rawboy_jobs", arguments: [
            "action": .string("wait"), "job": .string(jobID), "seconds": .double(15),
        ]))
        XCTAssertNil(waitResp.error)
        let jobObj = try XCTUnwrap(waitResp.result?.objectValue)
        XCTAssertEqual(jobObj["state"]?.stringValue, "done")
        let res = try XCTUnwrap(jobObj["result"]?.objectValue)
        XCTAssertEqual(res["file"]?.stringValue, "sunset-rawboy 2.jpg")
        XCTAssertEqual(res["format"]?.stringValue, "jpeg")
        XCTAssertEqual(res["ok_for_claude"]?.boolValue, false)
        XCTAssertEqual(res["unmarked_for_claude"]?.boolValue, true)
        XCTAssertNotNil(res["warning"]?.stringValue)

        // Original file MUST still contain sentinel bytes; new file MUST be valid JPEG!
        XCTAssertEqual(try Data(contentsOf: existing), sentinel)
        let writtenURL = exportDir.appendingPathComponent("sunset-rawboy 2.jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: writtenURL.path))
        // User's remembered export settings & lastExport MUST be untouched!
        XCTAssertEqual(vm.exportSettings, rememberedBefore)
        XCTAssertNil(vm.lastExport)
        XCTAssertFalse(vm.state.exporting)

        // No stray temp files left in exportDir.
        let contents = try FileManager.default.contentsOfDirectory(atPath: exportDir.path)
        XCTAssertFalse(contents.contains { $0.hasPrefix(".rawboy-tmp-") })

        // 4. Marked photo exported as 8-bit TIFF with custom name -> ok_for_claude == true, no unmarked warning.
        let token2 = try XCTUnwrap(vm.photoToken?.uuidString)
        try markCurrentPhotoOK(host)
        let startTiff = await handler.handle(AssistantRequest(id: "ex2", tool: "photo_export", arguments: [
            "photo": .string(token2),
            "folder": .string(exportDir.path),
            "format": .string("tiff"),
            "bit_depth": .int(8),
            "name": .string("my_print"),
        ]))
        XCTAssertNil(startTiff.error)
        let tiffJobID = try XCTUnwrap(startTiff.result?.objectValue?["job"]?.stringValue)
        let waitTiff = await handler.handle(AssistantRequest(id: "ex2-w", tool: "rawboy_jobs", arguments: [
            "action": .string("wait"), "job": .string(tiffJobID), "seconds": .double(15),
        ]))
        let tiffRes = try XCTUnwrap(waitTiff.result?.objectValue?["result"]?.objectValue)
        XCTAssertEqual(tiffRes["file"]?.stringValue, "my_print.tif")
        XCTAssertEqual(tiffRes["ok_for_claude"]?.boolValue, true)
        XCTAssertNil(tiffRes["unmarked_for_claude"])

        // 5. Validation errors: quality on tiff, bit_depth on jpeg, bad name.
        let badQual = await handler.handle(AssistantRequest(id: "ex-bad1", tool: "photo_export", arguments: [
            "photo": .string(token2), "folder": .string(exportDir.path), "format": .string("tiff"), "quality": .int(90),
        ]))
        XCTAssertEqual(badQual.error?.code, .invalid)
        let badBits = await handler.handle(AssistantRequest(id: "ex-bad2", tool: "photo_export", arguments: [
            "photo": .string(token2), "folder": .string(exportDir.path), "format": .string("jpeg"), "bit_depth": .int(16),
        ]))
        XCTAssertEqual(badBits.error?.code, .invalid)
        let badName = await handler.handle(AssistantRequest(id: "ex-bad3", tool: "photo_export", arguments: [
            "photo": .string(token2), "folder": .string(exportDir.path), "name": .string("../escape"),
        ]))
        XCTAssertEqual(badName.error?.code, .invalid)

        // 6. Explicit rawboy_jobs cancel on a photo_export job leaves no temp files behind.
        let startCancel = await handler.handle(AssistantRequest(id: "ex-can", tool: "photo_export", arguments: [
            "photo": .string(token2), "folder": .string(exportDir.path), "name": .string("will_cancel"),
        ]))
        let cancelJobID = try XCTUnwrap(startCancel.result?.objectValue?["job"]?.stringValue)
        let cancelResp = await handler.handle(AssistantRequest(id: "ex-can-do", tool: "rawboy_jobs", arguments: [
            "action": .string("cancel"), "job": .string(cancelJobID),
        ]))
        XCTAssertNil(cancelResp.error)
        let cancelSnap = await host.jobs.wait(id: cancelJobID, seconds: 5)
        XCTAssertTrue(cancelSnap?.state == .cancelled || cancelSnap?.state == .done)
        let contentsAfterCancel = try FileManager.default.contentsOfDirectory(atPath: exportDir.path)
        XCTAssertFalse(contentsAfterCancel.contains { $0.hasPrefix(".rawboy-tmp-") })

        // 7. Stop cancels an active photo_export job and refuses further calls.
        let startStop = await handler.handle(AssistantRequest(id: "ex3", tool: "photo_export", arguments: [
            "photo": .string(token2), "folder": .string(exportDir.path), "name": .string("will_stop"),
        ]))
        let stopJobID = try XCTUnwrap(startStop.result?.objectValue?["job"]?.stringValue)
        host.activity.stop()
        let afterStop = await handler.handle(AssistantRequest(id: "ex3-after", tool: "photo_state"))
        XCTAssertEqual(afterStop.error?.code, .not_allowed)
        let snap = await host.jobs.wait(id: stopJobID, seconds: 5)
        XCTAssertTrue(snap?.state == .cancelled || snap?.state == .done)
        host.activity.allowAgain()
    }

    // MARK: - 10. Synthetic RAW DNG: autoDenoise One-Step Undo, EXIF/GPS Export Preservation vs Look Stripping

    private func makeLinearDng(named name: String, width: Int, height: Int, metadata: LinearDngWriter.Metadata) throws -> URL {
        var pixels = [UInt16](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let i = (y * width + x) * 3
                let fx = Float(x) / Float(max(1, width - 1))
                let fy = Float(y) / Float(max(1, height - 1))
                // Deterministic pseudo-random high-ISO sensor noise so measured autoDenoise lifts both luma & chroma denoise.
                var h = UInt32(truncatingIfNeeded: (y &* 73856093) ^ (x &* 19349663))
                h ^= h >> 13
                h &*= 0x5bd1e995
                h ^= h >> 15
                let jitter = (Float(h & 0xFFFF) / 65535.0 - 0.5) * 0.14
                let r = max(0.005, min(0.5, 0.08 + 0.09 * fx + jitter))
                let g = max(0.005, min(0.5, 0.085 + 0.07 * fy - jitter * 0.9))
                let b = max(0.005, min(0.5, 0.09 + 0.06 * (1 - fx) + jitter * 0.8))
                pixels[i] = UInt16(r * 65535.0)
                pixels[i + 1] = UInt16(g * 65535.0)
                pixels[i + 2] = UInt16(b * 65535.0)
            }
        }
        let dngData = try pixels.withUnsafeBufferPointer { buf in
            try LinearDngWriter.write(
                pixels: buf.baseAddress!,
                width: width,
                height: height,
                baselineExposure: 0,
                orientation: 1,
                metadata: metadata
            )
        }
        let url = tempDir.appendingPathComponent(name)
        try dngData.write(to: url)
        return url
    }

    @MainActor
    func testSyntheticRawAutoDenoiseExifGpsAndSidecarPersistence() async throws {
        guard RawImage.hasDngSdk else { return }
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        var meta = LinearDngWriter.Metadata()
        meta.make = "TestCam"
        meta.model = "ModelX"
        meta.lensModel = "Test 35mm f/2"
        meta.artist = "Secret Owner Name"
        meta.copyright = "Private Copyright 2026"
        meta.iso = 1600
        meta.setGps(latitude: 50.4501, longitude: 30.5234)
        let dngURL = try makeLinearDng(named: "raw_gps_test.dng", width: 256, height: 192, metadata: meta)

        // Hook up real SidecarEdits persistence so we verify Claude edits save via the app's own path.
        let sidecars = SidecarEdits()
        vm.persistence = sidecars
        try await openPhotoAndWait(vm, url: dngURL)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)

        // 1. photo_state reports is_raw, ISO, lens — NEVER GPS, artist, copyright or full path!
        vm.session.setLensfun((nil, nil, "Test 35mm f/2"))
        host.modeName = "video" // Verify photo_state also works when Pro is not in front!
        let stResp = await handler.handle(AssistantRequest(id: "raw-st", tool: "photo_state"))
        XCTAssertNil(stResp.error)
        let stObj = try XCTUnwrap(stResp.result?.objectValue)
        XCTAssertEqual(stObj["is_raw"]?.boolValue, true)
        XCTAssertEqual(stObj["iso"]?.intValue, 1600)
        XCTAssertEqual(stObj["lens"]?.stringValue, "Test 35mm f/2")
        let stJSON = String(data: try AssistantWire.encodeLine(stResp), encoding: .utf8) ?? ""
        XCTAssertFalse(stJSON.contains("Secret Owner"))
        XCTAssertFalse(stJSON.contains("Private Copyright"))
        XCTAssertFalse(stJSON.contains("50.45"))
        XCTAssertFalse(stJSON.contains("30.52"))
        XCTAssertFalse(stJSON.contains(tempDir.path))

        // 2. Turn autoDenoise ON in Pro and let its initial noise measurement settle, then run `auto` + `set(exposure)`.
        vm.toggleAutoDenoise()
        let noiseDeadline = Date().addingTimeInterval(5)
        while (vm.session.cachedNoise == nil || vm.revision < 2) && Date() < noiseDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.state.autoDenoise)
        let beforeRaw = vm.state.params
        let autoRawResp = await handler.handle(AssistantRequest(id: "raw-auto", tool: "photo_edit", arguments: [
            "photo": .string(token),
            "expected_revision": .int(vm.revision),
            "label": .string("raw auto boost"),
            "operations": .array([
                .object(["op": .string("auto")]),
                .object(["op": .string("set"), "by": .object(["exposure": .double(1.2)])]),
            ]),
        ]))
        XCTAssertNil(autoRawResp.error)
        let afterRaw = vm.state.params
        let afterRawRev = vm.revision
        XCTAssertTrue(vm.state.autoDenoise)
        let expectedAutoNoise = AutoTone.autoNoiseSettings(
            vm.session.cachedNoise ?? .none,
            iso: vm.session.iso,
            exposure: afterRaw.exposure,
            shadows: afterRaw.shadows,
            displaySource: false
        )
        XCTAssertEqual(afterRaw.denoise, expectedAutoNoise.0, accuracy: 0.01)
        XCTAssertEqual(afterRaw.colorDenoise ?? -1, expectedAutoNoise.1 ?? -1, accuracy: 0.01)
        XCTAssertEqual(afterRaw.sharpening, expectedAutoNoise.2, accuracy: 0.01)
        XCTAssertTrue(afterRaw.denoise > 0 || (afterRaw.colorDenoise ?? 0) > 0, "autoDenoise on noisy ISO 1600 RAW must populate denoise synchronously")
        XCTAssertNotNil(afterRaw.colorDenoise, "autoDenoise on RAW must populate colorDenoise synchronously")
        // Wait past debounce to prove ZERO late autoDenoise changes occur after photo_edit answers.
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(vm.state.params, afterRaw)
        XCTAssertEqual(vm.revision, afterRawRev)

        // Sidecar .xmp written by app's own SidecarEdits path and restores cleanly; contains no Claude mark.
        sidecars.flush()
        let xmpURL = dngURL.deletingPathExtension().appendingPathExtension("xmp")
        XCTAssertTrue(FileManager.default.fileExists(atPath: xmpURL.path), "Sidecar .xmp should be written via EditsPersistence")
        let xmpText = try String(contentsOf: xmpURL, encoding: .utf8)
        XCTAssertFalse(xmpText.lowercased().contains("claude"))

        // ONE photo_undo restores exact before params!
        let undoRaw = await handler.handle(AssistantRequest(id: "raw-undo", tool: "photo_undo", arguments: [
            "photo": .string(token), "expected_revision": .int(vm.revision),
        ]))
        XCTAssertNil(undoRaw.error)
        XCTAssertEqual(vm.state.params, beforeRaw)

        // 3. photo_export preserves EXIF/GPS in the exported JPEG, while the JSON answer exposes NONE of it!
        let exportDir = tempDir.appendingPathComponent("raw-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        if case .queued(let req) = host.approvals.requestApproval(for: exportDir.path) {
            host.approvals.answer(id: req.id, allow: true)
        }

        let expStart = await handler.handle(AssistantRequest(id: "raw-exp", tool: "photo_export", arguments: [
            "photo": .string(token), "folder": .string(exportDir.path), "format": .string("jpeg"), "quality": .int(90),
        ]))
        XCTAssertNil(expStart.error)
        let expJobID = try XCTUnwrap(expStart.result?.objectValue?["job"]?.stringValue)
        let expWait = await handler.handle(AssistantRequest(id: "raw-exp-w", tool: "rawboy_jobs", arguments: [
            "action": .string("wait"), "job": .string(expJobID), "seconds": .double(15),
        ]))
        XCTAssertNil(expWait.error)
        let expJSON = String(data: try AssistantWire.encodeLine(expWait), encoding: .utf8) ?? ""
        XCTAssertFalse(expJSON.contains("Secret Owner"))
        XCTAssertFalse(expJSON.contains("Private Copyright"))
        XCTAssertFalse(expJSON.contains("50.45"))
        XCTAssertFalse(expJSON.contains(exportDir.path))
        let expFileName = try XCTUnwrap(expWait.result?.objectValue?["result"]?.objectValue?["file"]?.stringValue)
        let exportedURL = exportDir.appendingPathComponent(expFileName)
        let expSrc = try XCTUnwrap(CGImageSourceCreateWithURL(exportedURL as CFURL, nil))
        let expProps = (CGImageSourceCopyPropertiesAtIndex(expSrc, 0, nil) as? [CFString: Any]) ?? [:]
        XCTAssertNotNil(expProps[kCGImagePropertyGPSDictionary], "Exported JPEG must preserve GPS metadata as Pro's own export does")
        XCTAssertNotNil(expProps[kCGImagePropertyExifDictionary], "Exported JPEG must preserve EXIF metadata as Pro's own export does")

        // 4. photo_look on the same GPS-tagged RAW (once marked) strips ALL GPS/EXIF/artist/copyright metadata!
        try markCurrentPhotoOK(host)
        let rawLook = await handler.handle(AssistantRequest(id: "raw-look", tool: "photo_look", arguments: [
            "photo": .string(token), "long_side": .int(256),
        ]))
        XCTAssertNil(rawLook.error)
        let lookJPEG = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(rawLook.image).data))
        XCTAssertNil(lookJPEG.range(of: Data("Secret Owner".utf8)))
        XCTAssertNil(lookJPEG.range(of: Data("Private Copyright".utf8)))
        let lookSrc = try XCTUnwrap(CGImageSourceCreateWithData(lookJPEG as CFData, nil))
        let lookProps = (CGImageSourceCopyPropertiesAtIndex(lookSrc, 0, nil) as? [CFString: Any]) ?? [:]
        XCTAssertNil(lookProps[kCGImagePropertyGPSDictionary], "photo_look JPEG must strip GPS")
        XCTAssertNil(lookProps[kCGImagePropertyExifDictionary], "photo_look JPEG must strip EXIF")
        XCTAssertNil(lookProps[kCGImagePropertyTIFFDictionary], "photo_look JPEG must strip TIFF")
        XCTAssertNil(lookProps[kCGImagePropertyIPTCDictionary], "photo_look JPEG must strip IPTC")
    }

    // MARK: - 11. Validation Matrix: Missing, Unknown, Wrong Type, Stale, Stop & Switch Off Across All 6 Tools

    @MainActor
    func testValidationMatrixAcrossAllPhotoTools() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let url = try makePNG(named: "matrix.png", width: 240, height: 180)
        try await openPhotoAndWait(vm, url: url)
        let token = try XCTUnwrap(vm.photoToken?.uuidString)
        let rev = vm.revision

        // Unknown fields rejected on every tool.
        let unknownCalls: [(String, [String: AssistantJSON])] = [
            ("photo_state", ["extra": .bool(true)]),
            ("photo_catalog", ["extra": .string("x")]),
            ("photo_edit", ["photo": .string(token), "expected_revision": .int(rev), "label": .string("a"), "operations": .array([]), "extra": .int(1)]),
            ("photo_undo", ["photo": .string(token), "expected_revision": .int(rev), "extra": .int(1)]),
            ("photo_export", ["photo": .string(token), "folder": .string(tempDir.path), "extra": .int(1)]),
            ("photo_look", ["photo": .string(token), "extra": .int(1)]),
        ]
        for (tool, args) in unknownCalls {
            let r = await handler.handle(AssistantRequest(id: "unk-\(tool)", tool: tool, arguments: args))
            XCTAssertEqual(r.error?.code, .invalid, "\(tool) must reject unknown argument")
        }

        // Missing required fields & wrong types rejected.
        let invalidCalls: [(String, [String: AssistantJSON])] = [
            ("photo_catalog", ["kind": .int(42)]),
            ("photo_catalog", ["kind": .string("not_a_kind")]),
            ("photo_edit", ["expected_revision": .int(rev), "label": .string("a"), "operations": .array([.object(["op": .string("auto")])])]), // missing photo
            ("photo_edit", ["photo": .string(token), "label": .string("a"), "operations": .array([.object(["op": .string("auto")])])]), // missing expected_revision
            ("photo_edit", ["photo": .string(token), "expected_revision": .string("1"), "label": .string("a"), "operations": .array([.object(["op": .string("auto")])])]), // wrong type
            ("photo_edit", ["photo": .string(token), "expected_revision": .int(rev), "label": .string(""), "operations": .array([.object(["op": .string("auto")])])]), // empty label
            ("photo_edit", ["photo": .string(token), "expected_revision": .int(rev), "label": .string("a"), "operations": .array([])]), // empty operations
            ("photo_undo", ["photo": .string(token)]), // missing expected_revision
            ("photo_undo", ["photo": .int(123), "expected_revision": .int(rev)]), // wrong type
            ("photo_export", ["photo": .string(token)]), // missing folder
            ("photo_export", ["photo": .string(token), "folder": .int(5)]), // wrong type
            ("photo_export", ["photo": .string(token), "folder": .string(tempDir.path), "format": .string("png")]), // invalid format
            ("photo_look", [:]), // missing photo
            ("photo_look", ["photo": .string(token), "expected_revision": .string("bad")]), // wrong type
            ("photo_look", ["photo": .string(token), "region": .array([.double(0.8), .double(0.1), .double(0.2), .double(0.9)])]), // inverted rect
        ]
        for (i, (tool, args)) in invalidCalls.enumerated() {
            let r = await handler.handle(AssistantRequest(id: "inv-\(i)-\(tool)", tool: tool, arguments: args))
            XCTAssertEqual(r.error?.code, .invalid, "Case \(i) on \(tool) must return invalid, got \(String(describing: r.error))")
        }

        // Switch off refuses all 6 tools with `.off`.
        host.isAssistantEnabled = false
        for tool in ["photo_state", "photo_catalog", "photo_edit", "photo_undo", "photo_export", "photo_look"] {
            let r = await handler.handle(AssistantRequest(id: "off-\(tool)", tool: tool))
            XCTAssertEqual(r.error?.code, .off, "\(tool) must refuse with .off when switch is off")
        }
        host.isAssistantEnabled = true

        // Stopped refuses all 6 tools with `.not_allowed`.
        host.activity.stop()
        for tool in ["photo_state", "photo_catalog", "photo_edit", "photo_undo", "photo_export", "photo_look"] {
            let r = await handler.handle(AssistantRequest(id: "stp-\(tool)", tool: tool))
            XCTAssertEqual(r.error?.code, .not_allowed, "\(tool) must refuse with .not_allowed when stopped")
        }
        host.activity.allowAgain()
    }
}
