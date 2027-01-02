import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
@testable import RawBoyEngine
import UniformTypeIdentifiers
import XCTest

@MainActor
private final class CoversMusicTestHost: AssistantHost {
    var instanceID = "covers-music-test-1"
    var modeName = "video"
    let videoModel: VideoEditorModel
    let jobs = AssistantJobs()
    let approvals: AssistantFolderApprovals
    var mediaFinder: any AssistantMediaFinding = DefaultAssistantMediaFinder()
    let describeCache = FrameDescriptionCache()
    var describer: (any FrameDescribing)?
    var describeFreely = false
    var picturesAllowed = true
    var isAssistantEnabled = true
    var switchToVideoCount = 0
    let activity: AssistantActivity
    var isStopped: Bool { activity.isStopped }
    var describeModelInstalled: Bool { false }

    init(videoModel: VideoEditorModel, store: UserDefaults) {
        self.videoModel = videoModel
        self.approvals = AssistantFolderApprovals(store: store, homeDirectory: NSHomeDirectory())
        self.activity = AssistantActivity(video: videoModel, jobs: jobs, linger: 0.1)
        videoModel.onProjectReplaced = { [weak self] in
            self?.jobs.cancelAll(exceptKind: "export", reason: "A different project was opened.")
            self?.describeCache.clear()
        }
        videoModel.onAnswerFolderRequest = { [weak self] id, allow in
            self?.approvals.answer(id: id, allow: allow)
        }
        approvals.onPendingChange = { [weak videoModel] pending in
            videoModel?.assistantFolderRequests = pending
        }
        activity.onStop = { [weak self] in
            self?.approvals.clearPending()
        }
    }

    func beginCall(label: String, work: VideoWork?) -> UUID { activity.begin(label: label, work: work) }
    func endCall(_ token: UUID) { activity.end(token) }
    func switchToVideoMode() {
        switchToVideoCount += 1
        modeName = "video"
    }
}

private final class FakeMusicMaker: VideoMusicMaking, @unchecked Sendable {
    var unavailable: String?
    private let handler: @Sendable (VideoMusicRequest, URL, VideoWork) async throws -> VideoMusicAudio

    init(unavailable: String? = nil, _ handler: @escaping @Sendable (VideoMusicRequest, URL, VideoWork) async throws -> VideoMusicAudio) {
        self.unavailable = unavailable
        self.handler = handler
    }

    func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
        try await handler(request, models, work)
    }
}

/**
 * Adding covers (`find_covers`, `auto_cover`, `video_undo` cover protection, `video_look` invalidation),
 * subject following (`follow`), auto montage (`video_montage`), music (`video_music`: `add`, `generate`, `align`),
 * and schema / error / lifecycle coverage. Uses generated clips, photos and WAVs only.
 */
final class AssistantCoversMusicTests: XCTestCase {
    private var tempDir: URL!
    private var approvedDir: URL!
    private var unapprovedDir: URL!
    private var storeName: String!
    private var store: UserDefaults!
    private var retainedHosts: [AnyObject] = []

    override func setUpWithError() throws {
        let id = String(UUID().uuidString.prefix(8))
        tempDir = URL(fileURLWithPath: "/tmp/rb-acm-\(id)", isDirectory: true)
        approvedDir = tempDir.appendingPathComponent("approved", isDirectory: true)
        unapprovedDir = tempDir.appendingPathComponent("unapproved", isDirectory: true)
        try FileManager.default.createDirectory(at: approvedDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: unapprovedDir, withIntermediateDirectories: true)
        storeName = "rb-covers-music-test-\(id)"
        store = UserDefaults(suiteName: storeName)
    }

    override func tearDownWithError() throws {
        retainedHosts.removeAll()
        try? FileManager.default.removeItem(at: tempDir)
        store?.removePersistentDomain(forName: storeName)
    }

    // MARK: - Helpers & generated media (each file has a distinct length)

    @MainActor
    private func makeHarness() -> (VideoEditorModel, CoversMusicTestHost, AssistantHandler) {
        let vm = VideoEditorModel(store: store, recovery: tempDir.appendingPathComponent("autosave", isDirectory: true))
        let host = CoversMusicTestHost(videoModel: vm, store: store)
        retainedHosts.append(host)
        if case .queued(let req) = host.approvals.requestApproval(for: approvedDir.path) {
            host.approvals.answer(id: req.id, allow: true)
        }
        let handler = AssistantHandler(host: host)
        return (vm, host, handler)
    }

    @MainActor
    private func assertErr(
        _ handler: AssistantHandler,
        _ tool: String,
        _ args: [String: AssistantJSON] = [:],
        code expected: AssistantErrorCode,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        let err = await callErr(handler, tool, args)
        XCTAssertEqual(err?.code, expected, "\(tool) expected \(expected), got \(String(describing: err))", file: file, line: line)
    }

    @MainActor
    private func call(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async -> AssistantResponse {
        await handler.handle(AssistantRequest(id: UUID().uuidString, tool: tool, arguments: args))
    }

    @MainActor
    private func callObj(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async throws -> [String: AssistantJSON] {
        let resp = await call(handler, tool, args)
        XCTAssertNil(resp.error, "\(tool) failed: \(String(describing: resp.error))")
        return try XCTUnwrap(resp.result?.objectValue)
    }

    @MainActor
    private func callErr(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async -> AssistantError? {
        let resp = await call(handler, tool, args)
        return resp.error
    }

    @MainActor
    private func waitForJob(_ handler: AssistantHandler, id jobID: String, seconds: Double = 10) async throws -> [String: AssistantJSON] {
        try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(jobID),
            "seconds": .double(seconds),
        ])
    }

    private func makeClip(
        in folder: URL? = nil,
        named name: String,
        width: Int = 160,
        height: Int = 90,
        seconds: Double = 2.1,
        fps: Int = 30,
        rgb: (UInt8, UInt8, UInt8) = (180, 90, 60)
    ) async throws -> URL {
        let dir = folder ?? approvedDir!
        let url = dir.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let totalFrames = max(1, Int((seconds * Double(fps)).rounded()))
        for frame in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { break }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
                let bpr = CVPixelBufferGetBytesPerRow(pb)
                for y in 0..<height {
                    let row = base.advanced(by: y * bpr)
                    for x in 0..<width {
                        row[x * 4 + 0] = rgb.2
                        row[x * 4 + 1] = rgb.1
                        row[x * 4 + 2] = rgb.0
                        row[x * 4 + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            _ = adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func makePhoto(
        in folder: URL? = nil,
        named name: String,
        width: Int = 240,
        height: Int = 160,
        rgb: (UInt8, UInt8, UInt8) = (50, 140, 210)
    ) throws -> URL {
        let dir = folder ?? approvedDir!
        let url = dir.appendingPathComponent(name)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255, blue: CGFloat(rgb.2) / 255, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    /** Generates a stereo 24-bit WAV with crisp beat pulses at [bpm] for [seconds]. */
    private func makeBeatWAV(
        in folder: URL? = nil,
        named name: String,
        bpm: Double = 120,
        seconds: Double = 6.2
    ) throws -> URL {
        let dir = folder ?? approvedDir!
        let url = dir.appendingPathComponent(name)
        let sr = VideoMusicRules.sampleRate
        let count = Int((seconds * Double(sr)).rounded())
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)
        let period = 60.0 / bpm
        var beatTime = 0.0
        var beatIdx = 0
        while beatTime < seconds {
            let start = Int((beatTime * Double(sr)).rounded())
            let amp: Float = (beatIdx % 4 == 0) ? 0.85 : 0.45
            let burstLen = min(Int(0.03 * Double(sr)), count - start)
            for k in 0..<max(0, burstLen) {
                let env = Float(1.0 - Double(k) / Double(max(1, burstLen)))
                let v = amp * env * sin(Float(k) * 0.15)
                left[start + k] = v
                right[start + k] = v
            }
            beatTime += period
            beatIdx += 1
        }
        let data = VideoMusicFinish.wav(VideoMusicAudio(left: left, right: right, sampleRate: sr))
        try data.write(to: url)
        return url
    }

    /** Creates an installed fake music model folder matching a custom small `VideoMusicModel`. */
    @MainActor
    private func installFakeMusicModel(on vm: VideoEditorModel) throws {
        let modelDir = tempDir.appendingPathComponent("music-model", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        let payload = Data("fake-weights".utf8)
        let file = modelDir.appendingPathComponent("weights.bin")
        try payload.write(to: file)
        vm.musicFolder = modelDir
        vm.musicModel = DownloadableModel(
            label: "the music model",
            files: [DownloadableModel.File(name: "weights.bin", size: Int64(payload.count), sha256: "0", url: file)]
        )
    }

    private func sampleTrack(from: Double = 0, to: Double = 6, x: Double = 0.5, y: Double = 0.5, w: Double = 0.15, h: Double = 0.2) -> VideoTrack {
        VideoTrack(points: [
            VideoTrackPoint(t: from, x: x, y: y, w: w, h: h),
            VideoTrackPoint(t: (from + to) / 2, x: x, y: y, w: w, h: h),
            VideoTrackPoint(t: to, x: x, y: y, w: w, h: h),
        ])
    }

    private func makeCover(
        part: VideoBodyPart? = .face,
        kind: VideoCoverKind = .blur,
        own: Bool = true,
        from: Double = 0,
        to: Double = 6,
        x: Double = 0.5,
        y: Double = 0.5,
        w: Double = 0.15,
        h: Double = 0.2,
        size: Double? = nil
    ) -> VideoCover {
        var c = VideoCover.automatic(kind)
        c.track = sampleTrack(from: from, to: to, x: x, y: y, w: w, h: h)
        c.found = part
        c.own = own
        c.size = size ?? (part?.coverSize ?? 1.4)
        return c
    }

    // MARK: - 1. Catalog & schema parity

    @MainActor
    func testCatalogMontageAndSchemasMatchEditorTypes() async throws {
        let (_, _, handler) = makeHarness()
        let res = try await callObj(handler, "video_catalog", ["kind": .string("montage")])
        let items = try XCTUnwrap(res["items"]?.objectValue)

        let paces = try XCTUnwrap(items["paces"]?.arrayValue).compactMap { $0.objectValue?["id"]?.stringValue }
        XCTAssertEqual(paces, MontagePace.allCases.map(\.rawValue))
        XCTAssertEqual(paces, AssistantCatalog.montagePaces)

        let styles = try XCTUnwrap(items["transitions"]?.arrayValue).compactMap { $0.objectValue?["id"]?.stringValue }
        XCTAssertEqual(styles, MontageStyle.allCases.map(\.rawValue))
        XCTAssertEqual(styles, AssistantCatalog.montageTransitions)

        let presets = try XCTUnwrap(items["frame_presets"]?.arrayValue).compactMap { $0.objectValue?["name"]?.stringValue }
        XCTAssertEqual(presets, VideoFrameSize.presets.map(\.label))
        XCTAssertEqual(presets, AssistantCatalog.montageFramePresets)

        let fps = try XCTUnwrap(items["frame_rates"]?.arrayValue).compactMap(\.doubleValue)
        XCTAssertEqual(fps, VideoProject.frameRates)
        XCTAssertEqual(fps, AssistantCatalog.montageFrameRates)

        // Descriptions mention hand-covering signs/other things.
        XCTAssertTrue(AssistantCatalog.spec(named: "video_analyse")!.description.contains("by hand"))
        XCTAssertTrue(AssistantCatalog.spec(named: "video_edit")!.description.contains("by hand"))
    }

    // MARK: - 2. Pure VideoClip.addCovers & Find covers behavior

    func testAddCoversPreservesExistingAndLeavesSearchedHonest() {
        var clip = VideoClip(path: "/tmp/a.mov", sourceDuration: 10)
        // 1. Existing Find cover
        let existingFind = makeCover(part: .face, kind: .leak, own: true, from: 0, to: 10, x: 0.25, y: 0.3, w: 0.12, h: 0.15)
        // 2. Existing Auto Cover
        let existingAuto = makeCover(part: .chest, kind: .blur, own: false, from: 0, to: 10, x: 0.5, y: 0.5, w: 0.14, h: 0.14)
        // 3. Existing hand-enlarged cover
        var handBig = makeCover(part: .face, kind: .flare, own: true, from: 0, to: 10, x: 0.8, y: 0.3, w: 0.12, h: 0.15, size: 2.2)
        handBig.change(at: 5.0, dx: 0.01, dy: 0.0, scale: 1.2)
        // 4. Existing hand-shrunk cover (too small to cover the found face at standard 1.4x!)
        var handShrunk = makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.25, y: 0.75, w: 0.12, h: 0.15, size: 0.6)
        handShrunk.change(at: 5.0, dx: 0.0, dy: 0.0, scale: 0.8)
        // 5. Existing hand-moved cover (dragged away from the found face!)
        var handMoved = makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.75, y: 0.75, w: 0.12, h: 0.15)
        handMoved.change(at: 5.0, dx: 0.20, dy: 0.0, scale: 1.0)

        clip.covers = [existingFind, existingAuto, handBig, handShrunk, handMoved]
        let originalCovers = clip.covers
        XCTAssertNil(clip.searched)

        let candidates = [
            makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.25, y: 0.3, w: 0.12, h: 0.15),   // already covered by existingFind
            makeCover(part: .chest, kind: .blur, own: true, from: 0, to: 10, x: 0.5, y: 0.5, w: 0.14, h: 0.14),   // already covered by existingAuto
            makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.8, y: 0.3, w: 0.12, h: 0.15),    // already covered by handBig
            makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.25, y: 0.75, w: 0.12, h: 0.15),  // NOT covered by handShrunk
            makeCover(part: .face, kind: .blur, own: true, from: 0, to: 10, x: 0.75, y: 0.75, w: 0.12, h: 0.15),  // NOT covered at t=5 by handMoved
            makeCover(part: .groin, kind: .blur, own: true, from: 2, to: 8, x: 0.5, y: 0.8, w: 0.12, h: 0.12),    // brand new
        ]

        let added = clip.addCovers(candidates)
        XCTAssertEqual(added.count, 3)
        XCTAssertTrue(added.allSatisfy(\.own))
        // Every existing cover is preserved identically field-by-field!
        XCTAssertEqual(Array(clip.covers.prefix(5)), originalCovers)
        // `searched` stayed nil so Auto Cover will still look later.
        XCTAssertNil(clip.searched)
        XCTAssertEqual(clip.unsearched([.face, .chest, .groin]), [.face, .chest, .groin])

        // Second call with the same candidates adds nothing!
        let addedAgain = clip.addCovers(candidates)
        XCTAssertTrue(addedAgain.isEmpty)
        XCTAssertEqual(clip.covers.count, 8)

        // Auto Cover later runs, Detection changes to 0, and clearAutoCovers must NOT remove added `own` covers!
        let addedIDs = Set(added.map(\.id))
        clip.cover([], parts: [.face, .chest, .groin], from: 0, to: 10, automatic: true)
        XCTAssertTrue(addedIDs.isSubset(of: Set(clip.covers.map(\.id))))
        clip.clearAutoCovers([.face, .chest, .groin])
        XCTAssertTrue(addedIDs.isSubset(of: Set(clip.covers.map(\.id))))
        clip.uncover([.face, .chest, .groin])
        XCTAssertTrue(addedIDs.isSubset(of: Set(clip.covers.map(\.id))))
    }

    // MARK: - 3. find_covers tool: twice, coversShown false, crowding, photo/hold/overlay, empty, no coords, OK-for-Claude invalidation

    @MainActor
    func testFindCoversEndToEndAndSafety() async throws {
        let (vm, _, handler) = makeHarness()
        let clipURL = try await makeClip(named: "Morning.mov", seconds: 4.1)
        let photoURL = try makePhoto(named: "Still.png")
        let overlayURL = try makePhoto(named: "Overlay.png", rgb: (90, 200, 90))

        var p = VideoProject()
        p.width = 1920; p.height = 1080; p.fps = 30
        let vid = VideoClip(path: clipURL.path, sourceDuration: 4.1)
        let photo = VideoClip(photo: photoURL.path, seconds: 3.0)
        var hold = VideoClip(path: clipURL.path, sourceDuration: 4.1)
        hold.sourceIn = 1.0; hold.hold = 2.0
        p.clips = [vid, photo, hold]
        let footageOverlay = VideoOverlay(start: 0.5, clip: VideoClip(photo: overlayURL.path, seconds: 2.0))
        let lightOverlay = VideoOverlay(light: .leak, start: 0.5, seconds: 1.0, seed: 1)
        p.overlays = [footageOverlay, lightOverlay]
        let ver = VideoVersion(name: "Reels 9:16", width: 1080, height: 1920)
        p.versions = [ver]
        p.coversShown = false
        p.versions[0].coversShown = false
        vm.use(p, url: nil, dirty: false)

        // Mark `vid` OK for Claude in Main (temporarily flip coversShown on to test OK-for-Claude invalidation later).
        vm.coverFinder = { clip, parts in
            var found: [VideoFound] = []
            if parts.contains(.face) {
                found.append(VideoFound(part: .face, track: self.sampleTrack(from: clip.sourceIn, to: max(clip.sourceIn, clip.sourceOut), x: 0.5, y: 0.4, w: 0.14, h: 0.18)))
            }
            if parts.contains(.chest) {
                found.append(VideoFound(part: .chest, track: self.sampleTrack(from: clip.sourceIn, to: max(clip.sourceIn, clip.sourceOut), x: 0.5, y: 0.65, w: 0.16, h: 0.16)))
            }
            return VideoCoverFinds(found: found, from: clip.sourceIn, to: clip.hold != nil ? clip.sourceIn : clip.sourceOut)
        }

        // 1. Run find_covers with coversShown == false in Main and version: leaves coversShown false, adds covers, warns!
        let start = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(vid.id.uuidString),
            "parts": .string("both"),
            "look": .string("leak"),
        ])
        let jobID = try XCTUnwrap(start["job"]?.stringValue)
        let done = try await waitForJob(handler, id: jobID)
        XCTAssertEqual(done["state"], .string("done"))
        let res = try XCTUnwrap(done["result"]?.objectValue)
        XCTAssertEqual(res["added_count"], .int(2))
        let byPart = try XCTUnwrap(res["added_by_part"]?.objectValue)
        XCTAssertEqual(byPart["face"], .int(1))
        XCTAssertEqual(byPart["chest"], .int(1))

        // Verify no coordinates or pictures are ever returned!
        let encodedRes = String(data: try JSONEncoder().encode(AssistantJSON.object(res)), encoding: .utf8)!
        for forbidden in ["\"x\"", "\"y\"", "\"w\"", "\"h\"", "\"track\"", "\"box\"", "image/jpeg"] {
            XCTAssertFalse(encodedRes.contains(forbidden), "find_covers response must not leak \(forbidden)")
        }
        let addedItems = try XCTUnwrap(res["added"]?.arrayValue)
        XCTAssertEqual(addedItems.count, 2)
        for item in addedItems {
            let o = try XCTUnwrap(item.objectValue)
            XCTAssertNotNil(o["id"]?.stringValue)
            XCTAssertNotNil(o["part"]?.stringValue)
            XCTAssertEqual(o["kind"], .string("leak"))
            XCTAssertNotNil(o["first_seen"]?.doubleValue)
        }

        // coversShown stayed false in both Main and Reels 9:16, and warning named both!
        XCTAssertFalse(vm.project.coversShown)
        XCTAssertFalse(vm.project.versions[0].coversShown)
        let warnings = try XCTUnwrap(res["warnings"]?.arrayValue).compactMap(\.stringValue)
        XCTAssertTrue(warnings.contains { $0.contains("Main") && $0.contains("Reels 9:16") })
        XCTAssertTrue(vm.project.clips[0].covers.allSatisfy(\.own))
        XCTAssertNil(vm.project.clips[0].searched)
        XCTAssertEqual(vm.undoLabel, "Claude: find faces and private parts in Morning.mov")

        // 2. Run twice in a row -> adds nothing the second time, revision unchanged!
        let revBefore = vm.revision
        let start2 = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(vid.id.uuidString),
            "parts": .string("both"),
            "look": .string("blur"),
        ])
        let done2 = try await waitForJob(handler, id: try XCTUnwrap(start2["job"]?.stringValue))
        XCTAssertEqual(done2["state"], .string("done"))
        let res2 = try XCTUnwrap(done2["result"]?.objectValue)
        XCTAssertEqual(res2["added_count"], .int(0))
        XCTAssertEqual(res2["already_covered_count"], .int(2))
        XCTAssertEqual(vm.revision, revBefore)

        // 3. Works on photos, held frames, and footage overlays; refuses light overlays!
        for targetID in [photo.id, hold.id, footageOverlay.id] {
            let s = try await callObj(handler, "video_analyse", [
                "what": .string("find_covers"),
                "clip": .string(targetID.uuidString),
                "parts": .string("faces"),
            ])
            let d = try await waitForJob(handler, id: try XCTUnwrap(s["job"]?.stringValue))
            XCTAssertEqual(d["state"], .string("done"), "find_covers should succeed on \(targetID)")
            XCTAssertEqual(d["result"]?.objectValue?["added_count"], .int(1))
        }
        let lightErr = await callErr(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(lightOverlay.id.uuidString),
            "parts": .string("faces"),
        ])
        XCTAssertEqual(lightErr?.code, .invalid)

        // 4. Finding nothing is a success that says so and that RawBoy can miss things.
        vm.coverFinder = { clip, _ in VideoCoverFinds(found: [], from: clip.sourceIn, to: clip.sourceOut) }
        let revNothing = vm.revision
        let sNone = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(vid.id.uuidString),
            "parts": .string("groins"),
        ])
        let dNone = try await waitForJob(handler, id: try XCTUnwrap(sNone["job"]?.stringValue))
        XCTAssertEqual(dNone["state"], .string("done"))
        let rNone = try XCTUnwrap(dNone["result"]?.objectValue)
        XCTAssertEqual(rNone["added_count"], .int(0))
        let note = try XCTUnwrap(rNone["note"]?.stringValue)
        XCTAssertTrue(note.contains("can miss"))
        XCTAssertEqual(vm.revision, revNothing)

        // 5. Crowded covers (> 16 at once after adding) adds nothing and names clip & time!
        vm.edit { q in
            q.clips[0].covers = (0..<VideoCover.most).map { i in
                self.makeCover(part: .face, own: true, from: 0, to: 4, x: 0.05 + Double(i) * 0.055, y: 0.2, w: 0.04, h: 0.04)
            }
        }
        let coversBeforeCrowd = vm.project.clips[0].covers
        vm.coverFinder = { clip, _ in
            VideoCoverFinds(
                found: [VideoFound(part: .face, track: self.sampleTrack(from: 0, to: 4, x: 0.5, y: 0.85, w: 0.1, h: 0.1))],
                from: 0, to: 4
            )
        }
        let sCrowd = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(vid.id.uuidString),
            "parts": .string("faces"),
        ])
        let dCrowd = try await waitForJob(handler, id: try XCTUnwrap(sCrowd["job"]?.stringValue))
        XCTAssertEqual(dCrowd["state"], .string("failed"))
        XCTAssertEqual(dCrowd["error"]?.objectValue?["code"], .string("not_allowed"))
        XCTAssertTrue(dCrowd["error"]?.objectValue?["message"]?.stringValue?.contains("Morning.mov") == true)
        XCTAssertEqual(vm.project.clips[0].covers, coversBeforeCrowd)

        // Another clip that has too many already doesn't stand in the way of covers here.
        vm.edit { q in
            q.clips[0].covers.append(self.makeCover(part: .face, own: true, from: 0, to: 4, x: 0.5, y: 0.6, w: 0.04, h: 0.04))
        }
        let sOther = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(photo.id.uuidString),
            "parts": .string("faces"),
        ])
        let dOther = try await waitForJob(handler, id: try XCTUnwrap(sOther["job"]?.stringValue))
        XCTAssertEqual(dOther["state"], .string("done"))
        XCTAssertEqual(dOther["result"]?.objectValue?["added_count"], .int(1))

        // 6. OK for Claude mark goes away when find_covers adds a cover, and video_look refuses!
        vm.edit { q in
            q.coversShown = true
            q.clips[0].covers = []
        }
        let stamp = try XCTUnwrap(VideoFileStamp.read(atPath: clipURL.path))
        vm.updateFileStamp(stamp, for: clipURL.path)
        vm.addClaudeCheck(VideoClaudeCheck.make(for: vm.project.clips[0], in: vm.project, versionID: nil, stamp: stamp, macID: vm.macID))
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[0], in: nil))

        let sAdd = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(vid.id.uuidString),
            "parts": .string("faces"),
        ])
        let dAdd = try await waitForJob(handler, id: try XCTUnwrap(sAdd["job"]?.stringValue))
        XCTAssertEqual(dAdd["state"], .string("done"))
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        let lookErr = await callErr(handler, "video_look", ["times": .array([.double(1.0)])])
        XCTAssertEqual(lookErr?.code, .not_allowed)
    }

    // MARK: - 4. auto_cover & Cover-weakening table (alone and in pairs)

    @MainActor
    func testAutoCoverRulesAndCoverWeakeningTable() async throws {
        let (vm, _, handler) = makeHarness()
        let clipURL = try await makeClip(named: "SceneA.mov", seconds: 5.3)
        var p = VideoProject()
        p.width = 1920; p.height = 1080; p.fps = 30
        var c1 = VideoClip(path: clipURL.path, sourceDuration: 5.3)
        c1.sourceIn = 1.0; c1.sourceOut = 4.0
        c1.covers = [makeCover(part: .face, own: true, from: 1.0, to: 4.0)]
        p.clips = [c1]
        p.coversShown = false
        p.versions = [VideoVersion(name: "Square", width: 1080, height: 1080)]
        p.versions[0].coversShown = false
        vm.use(p, url: nil, dirty: false)

        // Remembered preference below standard (40%) + bareOnly true -> client switch-on MUST use 70% and bareOnly false, without writing prefs!
        store.set(40, forKey: "desktop.video.autoCoverDetection")
        store.set(true, forKey: "desktop.video.autoCoverBare")
        store.set("flare", forKey: "desktop.video.autoCoverKind")

        let onRes = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("enable auto cover"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("faces"), "look": .string("blur")])]),
        ])
        XCTAssertEqual(onRes["changed"], .bool(true))
        XCTAssertEqual(vm.project.autoCover?.search, .faces)
        XCTAssertEqual(vm.project.autoCover?.bareOnly, false)
        XCTAssertEqual(vm.project.autoCover?.detection, VideoCoverDetection.standard)
        XCTAssertEqual(vm.project.autoCover?.look.kind, .blur)
        XCTAssertTrue(vm.project.coversShown)
        XCTAssertTrue(vm.project.versions[0].coversShown)
        // Preferences were NOT overwritten!
        XCTAssertEqual(store.integer(forKey: "desktop.video.autoCoverDetection"), 40)
        XCTAssertEqual(store.bool(forKey: "desktop.video.autoCoverBare"), true)
        XCTAssertEqual(store.string(forKey: "desktop.video.autoCoverKind"), "flare")

        // Remembered preference HIGHER than standard (85%) -> used when turning on!
        var p2 = p
        p2.autoCover = nil
        vm.use(p2, url: nil, dirty: false)
        store.set(85, forKey: "desktop.video.autoCoverDetection")
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("enable auto cover high"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("intimate")])]),
        ])
        XCTAssertEqual(vm.project.autoCover?.detection, 85)
        XCTAssertEqual(vm.project.autoCover?.bareOnly, false)
        XCTAssertEqual(vm.project.autoCover?.look.kind, .flare) // remembered kind

        // Same parts again -> succeeds and says nothing changed!
        let revSame = vm.revision
        let sameRes = try await callObj(handler, "video_edit", [
            "expected_revision": .int(revSame),
            "label": .string("same auto cover"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("intimate")])]),
        ])
        XCTAssertEqual(sameRes["changed"], .bool(false))
        XCTAssertEqual(vm.revision, revSame)
        let sameWarnings = try XCTUnwrap(sameRes["warnings"]?.arrayValue).compactMap(\.stringValue)
        XCTAssertTrue(sameWarnings.contains { $0.contains("nothing changed") })

        // Widen intimate -> both -> succeeds, keeping look & detection!
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("widen auto cover"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("both")])]),
        ])
        XCTAssertEqual(vm.project.autoCover?.search, .both)
        XCTAssertEqual(vm.project.autoCover?.detection, 85)
        XCTAssertEqual(vm.project.autoCover?.look.kind, .flare)

        // Comprehensive table of attempts to weaken covers (alone and in pairs), ALL refused with project unchanged!
        let snapshot = vm.project
        let rev = vm.revision
        let coverID = vm.project.clips[0].covers[0].id.uuidString
        let clipID = vm.project.clips[0].id.uuidString

        let attempts: [(String, [AssistantJSON], AssistantErrorCode)] = [
            ("narrow both -> faces", [.object(["op": .string("auto_cover"), "parts": .string("faces")])], .not_allowed),
            ("narrow both -> intimate", [.object(["op": .string("auto_cover"), "parts": .string("intimate")])], .not_allowed),
            ("auto_cover parts off", [.object(["op": .string("auto_cover"), "parts": .string("off")])], .invalid),
            ("auto_cover parts chests", [.object(["op": .string("auto_cover"), "parts": .string("chests")])], .invalid),
            ("auto_cover change look while on", [.object(["op": .string("auto_cover"), "parts": .string("both"), "look": .string("blur")])], .not_allowed),
            ("auto_cover pass detection", [.object(["op": .string("auto_cover"), "parts": .string("both"), "detection": .int(50)])], .invalid),
            ("auto_cover pass bare_only", [.object(["op": .string("auto_cover"), "parts": .string("both"), "bare_only": .bool(true)])], .invalid),
            ("remove cover id", [.object(["op": .string("remove"), "ids": .array([.string(coverID)])])], .not_allowed),
            ("trim covered clip earlier past cover span", [.object(["op": .string("trim"), "clip": .string(clipID), "from": .double(0.0)])], .not_allowed),
            ("trim covered clip later past cover span", [.object(["op": .string("trim"), "clip": .string(clipID), "to": .double(5.0)])], .not_allowed),
            // Paired with auto_cover: auto_cover MUST NOT bypass checks on the other op!
            ("pair: auto_cover + trim past cover span", [
                .object(["op": .string("auto_cover"), "parts": .string("both")]),
                .object(["op": .string("trim"), "clip": .string(clipID), "to": .double(5.0)]),
            ], .not_allowed),
            ("pair: grade + narrow auto_cover", [
                .object(["op": .string("grade"), "all": .bool(true), "exposure_ev": .double(0.5)]),
                .object(["op": .string("auto_cover"), "parts": .string("faces")]),
            ], .not_allowed),
            ("pair: auto_cover + remove cover", [
                .object(["op": .string("auto_cover"), "parts": .string("both")]),
                .object(["op": .string("remove"), "ids": .array([.string(coverID)])]),
            ], .not_allowed),
        ]

        for (name, ops, expectedCode) in attempts {
            let err = await callErr(handler, "video_edit", [
                "expected_revision": .int(rev),
                "label": .string(name),
                "operations": .array(ops),
            ])
            XCTAssertEqual(err?.code, expectedCode, "Attempt '\(name)' should fail with \(expectedCode)")
            XCTAssertEqual(vm.project, snapshot, "Attempt '\(name)' must leave project unchanged")
            XCTAssertEqual(vm.revision, rev)
        }

        // Switching faces -> intimate (non-superset) is refused!
        vm.edit { $0.autoCover = VideoAutoCover(search: .faces, look: .automatic(.blur), bareOnly: false, detection: 70) }
        let switchErr = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("switch faces to intimate"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("intimate")])]),
        ])
        XCTAssertEqual(switchErr?.code, .not_allowed)

        // Detection at 0% -> refused, saying owner has to raise it!
        vm.setAutoCoverDetection(0)
        let det0Err = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("auto cover at det 0"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("both")])]),
        ])
        XCTAssertEqual(det0Err?.code, .not_allowed)
        XCTAssertTrue(det0Err?.message.contains("Detection") == true)
    }

    // MARK: - 5. video_undo refuses whenever going back weakens covers (including learned covers!)

    @MainActor
    func testVideoUndoCoverProtection() async throws {
        let (vm, _, handler) = makeHarness()
        let clipURL = try await makeClip(named: "UndoTest.mov", seconds: 5.1)
        var p = VideoProject()
        p.width = 1920; p.height = 1080; p.fps = 30
        let c = VideoClip(path: clipURL.path, sourceDuration: 5.1)
        p.clips = [c]
        vm.use(p, url: nil, dirty: false)

        // 1. Undo after find_covers -> refused (mentions ⌘Z), user's own vm.undo() still works!
        vm.coverFinder = { clip, _ in
            VideoCoverFinds(found: [VideoFound(part: .face, track: self.sampleTrack(from: 0, to: 5))], from: 0, to: 5)
        }
        let s = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(c.id.uuidString),
            "parts": .string("faces"),
        ])
        _ = try await waitForJob(handler, id: try XCTUnwrap(s["job"]?.stringValue))
        let errFind = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(errFind?.code, .not_allowed)
        XCTAssertTrue(errFind?.message.contains("⌘Z") == true)
        XCTAssertEqual(vm.project.clips[0].covers.count, 1)
        // Owner's ⌘Z is unchanged:
        vm.undo()
        XCTAssertEqual(vm.project.clips[0].covers.count, 0)

        // 2. Undo after auto_cover on -> refused!
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("auto cover on"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("faces")])]),
        ])
        let errAutoOn = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(errAutoOn?.code, .not_allowed)

        // 3. Undo after auto_cover widened -> refused!
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("widen"),
            "operations": .array([.object(["op": .string("auto_cover"), "parts": .string("both")])]),
        ])
        let errWiden = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(errWiden?.code, .not_allowed)

        // 4. Undo after a benign Claude edit (grade) when Auto Cover added a cover via `learn` meanwhile -> REFUSED!
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("brighten"),
            "operations": .array([.object(["op": .string("grade"), "all": .bool(true), "exposure_ev": .double(0.4)])]),
        ])
        // Simulate Auto Cover's background `learn` adding a cover after Claude's grade edit:
        vm.learn { q in
            q.clips[0].covers.append(self.makeCover(part: .face, own: false, from: 0, to: 5))
        }
        let errLearned = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(errLearned?.code, .not_allowed)
        XCTAssertEqual(vm.project.clips[0].covers.count, 1)

        // 5. Undo after a benign Claude edit (grade) with NO covers added meanwhile -> ALLOWED and restores exact project!
        let projectBeforeGrade = vm.project
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("warm up"),
            "operations": .array([.object(["op": .string("grade"), "all": .bool(true), "temperature": .double(0.25)])]),
        ])
        _ = try await callObj(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(vm.project, projectBeforeGrade)
    }

    // MARK: - 6. follow (off-screen version, subjects, photo/hold refusal, nothing found, lifecycle)

    @MainActor
    func testFollowWithOffScreenVersionAndRefusals() async throws {
        let (vm, _, handler) = makeHarness()
        let clipURL = try await makeClip(named: "Walk.mov", seconds: 3.7)
        let photoURL = try makePhoto(named: "Pic.png")

        var p = VideoProject()
        p.width = 1920; p.height = 1080; p.fps = 30
        let vid = VideoClip(path: clipURL.path, sourceDuration: 3.7)
        let photo = VideoClip(photo: photoURL.path, seconds: 3.0)
        var hold = VideoClip(path: clipURL.path, sourceDuration: 3.7)
        hold.sourceIn = 0.5; hold.hold = 1.5
        p.clips = [vid, photo, hold]
        let vVertical = VideoVersion(name: "9:16", width: 1080, height: 1920)
        let vSquare = VideoVersion(name: "1:1", width: 1080, height: 1080)
        p.versions = [vVertical, vSquare]
        vm.use(p, url: nil, dirty: false)
        vm.versionID = vSquare.id // 1:1 is on screen; we will follow in 9:16 (off-screen)!
        vm.selected = photo.id
        vm.seek(to: 0.2)

        // Refuse photos & held frames.
        await assertErr(handler, "video_analyse", ["what": .string("follow"), "clip": .string(photo.id.uuidString)], code: .invalid)
        await assertErr(handler, "video_analyse", ["what": .string("follow"), "clip": .string(hold.id.uuidString)], code: .invalid)
        // Out-of-range `at` refused.
        await assertErr(handler, "video_analyse", ["what": .string("follow"), "clip": .string(vid.id.uuidString), "at": .double(9.9)], code: .invalid)

        // Nothing found -> clear error, nothing changed.
        vm.subjectFollower = { _, _, _, _ in nil }
        let revBefore = vm.revision
        let sNone = try await callObj(handler, "video_analyse", [
            "what": .string("follow"),
            "clip": .string(vid.id.uuidString),
            "version": .string(vVertical.id.uuidString),
        ])
        let dNone = try await waitForJob(handler, id: try XCTUnwrap(sNone["job"]?.stringValue))
        XCTAssertEqual(dNone["state"], .string("failed"))
        XCTAssertEqual(vm.revision, revBefore)

        // Follow person in off-screen version `vVertical`!
        let track = sampleTrack(from: 0, to: 3.7, x: 0.6, y: 0.45, w: 0.2, h: 0.4)
        vm.subjectFollower = { _, _, _, _ in (.person, track) }
        let projectBefore = vm.project
        let sOK = try await callObj(handler, "video_analyse", [
            "what": .string("follow"),
            "clip": .string(vid.id.uuidString),
            "at": .double(1.5),
            "version": .string(vVertical.id.uuidString),
        ])
        let dOK = try await waitForJob(handler, id: try XCTUnwrap(sOK["job"]?.stringValue))
        XCTAssertEqual(dOK["state"], .string("done"))
        let res = try XCTUnwrap(dOK["result"]?.objectValue)
        XCTAssertEqual(res["followed"], .string("person"))
        XCTAssertEqual(res["version"], .string(vVertical.id.uuidString))
        XCTAssertEqual(res["at"], .double(1.5))

        // Screen state untouched!
        XCTAssertEqual(vm.versionID, vSquare.id)
        XCTAssertEqual(vm.selected, photo.id)
        XCTAssertEqual(vm.undoLabel, "Claude: follow in Walk.mov")

        // Main edit followOn stayed false; off-screen 9:16 version has follow_on: true in video_timeline!
        XCTAssertFalse(vm.project.clips[0].followOn)
        XCTAssertEqual(vm.project.applied(vVertical.id).clips[0].followOn, true)
        let tlVert = try await callObj(handler, "video_timeline", ["version": .string(vVertical.id.uuidString)])
        let tlClip0 = try XCTUnwrap(tlVert["clips"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(tlClip0["follow_on"], .bool(true))

        // Undo restores exact project!
        _ = try await callObj(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(vm.project, projectBefore)

        // Salient object wording:
        vm.subjectFollower = { _, _, _, _ in (.thing, track) }
        let sThing = try await callObj(handler, "video_analyse", ["what": .string("follow"), "clip": .string(vid.id.uuidString)])
        let dThing = try await waitForJob(handler, id: try XCTUnwrap(sThing["job"]?.stringValue))
        XCTAssertEqual(dThing["result"]?.objectValue?["followed"], .string("something that draws the eye"))
    }

    // MARK: - 7. video_montage (same seed parity, unsaved work, concurrent edits, unknown folder, folder in files, unreadable song, Auto Cover warning)

    @MainActor
    func testMontageSeedParityAndSafetyRules() async throws {
        let (vm, _, handler) = makeHarness()
        let p1 = try makePhoto(named: "01_a.png", width: 300, height: 200, rgb: (200, 60, 60))
        let p2 = try makePhoto(named: "02_b.png", width: 200, height: 300, rgb: (60, 200, 60))
        let c1 = try await makeClip(named: "03_c.mov", seconds: 3.3, rgb: (60, 60, 200))
        let song = try makeBeatWAV(named: "beat.wav", bpm: 120, seconds: 8.4)
        let corrupt = approvedDir.appendingPathComponent("04_broken.png")
        try Data("not-a-png".utf8).write(to: corrupt)
        let badSong = approvedDir.appendingPathComponent("broken_song.wav")
        try Data("not-audio".utf8).write(to: badSong)
        let unapprovedPhoto = try makePhoto(in: unapprovedDir, named: "secret.png")

        // 1. Unknown folder -> needs_approval!
        let unappErr = await callErr(handler, "video_montage", [
            "files": .array([.string(unapprovedPhoto.path)]),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertEqual(unappErr?.code, .needs_approval)

        // 2. Folder among files -> invalid pointing to rawboy_find_media!
        let folderErr = await callErr(handler, "video_montage", [
            "files": .array([.string(approvedDir.path)]),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertEqual(folderErr?.code, .invalid)
        XCTAssertTrue(folderErr?.message.contains("rawboy_find_media") == true)

        // 3. Unsaved work -> not_allowed!
        var dirtyProj = VideoProject()
        dirtyProj.clips = [VideoClip(photo: p1.path, seconds: 3)]
        vm.use(dirtyProj, url: nil, dirty: true)
        let unsavedErr = await callErr(handler, "video_montage", [
            "files": .array([.string(p1.path)]),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertEqual(unsavedErr?.code, .not_allowed)

        // 4. Clean project with Auto Cover ON -> montage succeeds, warns Auto Cover is off, and matches sheet core with same seed!
        var cleanAuto = VideoProject()
        cleanAuto.autoCover = VideoAutoCover(search: .faces, look: .automatic(.blur), bareOnly: false, detection: 70)
        let savedURL = approvedDir.appendingPathComponent("saved.rbvideo")
        try cleanAuto.encoded().write(to: savedURL)
        vm.use(cleanAuto, url: savedURL, dirty: false)

        // Unreadable song is an error for a client (not silent 120 BPM)!
        let badStart = try await callObj(handler, "video_montage", [
            "files": .array([.string(p1.path), .string(p2.path)]),
            "music": .string(badSong.path),
            "expected_revision": .int(vm.revision),
        ])
        let badDone = try await waitForJob(handler, id: try XCTUnwrap(badStart["job"]?.stringValue))
        XCTAssertEqual(badDone["state"], .string("failed"))
        XCTAssertEqual(vm.project, cleanAuto)

        // Run real montage with fixed seed 4242, corrupt photo included (skipped & named in problems)!
        let seed: UInt32 = 4242
        let mStart = try await callObj(handler, "video_montage", [
            "files": .array([.string(c1.path), .string(p1.path), .string(p2.path), .string(corrupt.path)]),
            "music": .string(song.path),
            "pace": .string("fast"),
            "transitions": .string("mixed"),
            "preset": .string("1080 × 1920 9:16"),
            "fps": .double(24),
            "clip_sound": .bool(true),
            "seed": .int(Int(seed)),
            "expected_revision": .int(vm.revision),
        ])
        let mDone = try await waitForJob(handler, id: try XCTUnwrap(mStart["job"]?.stringValue))
        XCTAssertEqual(mDone["state"], .string("done"))
        let mRes = try XCTUnwrap(mDone["result"]?.objectValue)
        XCTAssertEqual(mRes["clips"], .int(3))
        XCTAssertEqual(mRes["width"], .int(1080))
        XCTAssertEqual(mRes["height"], .int(1920))
        XCTAssertEqual(mRes["fps"], .double(24))
        XCTAssertEqual(mRes["auto_cover"], .bool(false))
        let warnings = try XCTUnwrap(mRes["warnings"]?.arrayValue).compactMap(\.stringValue)
        XCTAssertTrue(warnings.contains { $0.contains("Auto Cover is off") })
        let probs = try XCTUnwrap(mRes["problems"]?.arrayValue)
        XCTAssertEqual(probs.count, 1)
        XCTAssertEqual(probs[0].objectValue?["name"], .string("04_broken.png"))

        // Compare against `buildMontage` (the sheet's core) with the exact same seed: every clip, range, motion, transition & audio must match!
        let sheetBuilt = try await VideoEditorModel.buildMontage(
            files: [c1, p1, p2],
            music: song,
            pace: .fast,
            style: .mixed,
            size: VideoFrameSize(width: 1080, height: 1920, label: "1080 × 1920 9:16"),
            fps: 24,
            seed: seed,
            clipSound: true
        )
        let clientProj = vm.project
        XCTAssertEqual(clientProj.clips.count, sheetBuilt.project.clips.count)
        XCTAssertEqual(clientProj.width, sheetBuilt.project.width)
        XCTAssertEqual(clientProj.height, sheetBuilt.project.height)
        XCTAssertEqual(clientProj.fps, sheetBuilt.project.fps)
        XCTAssertEqual(clientProj.fadeIn, sheetBuilt.project.fadeIn, accuracy: 1e-6)
        XCTAssertEqual(clientProj.fadeOut, sheetBuilt.project.fadeOut, accuracy: 1e-6)
        for (a, b) in zip(clientProj.clips, sheetBuilt.project.clips) {
            XCTAssertEqual(URL(fileURLWithPath: a.path).resolvingSymlinksInPath().path,
                           URL(fileURLWithPath: b.path).resolvingSymlinksInPath().path)
            XCTAssertEqual(a.sourceIn, b.sourceIn, accuracy: 1e-6)
            XCTAssertEqual(a.sourceOut, b.sourceOut, accuracy: 1e-6)
            XCTAssertEqual(a.motion, b.motion)
            XCTAssertEqual(a.transition, b.transition)
            XCTAssertEqual(a.volume, b.volume)
        }
        XCTAssertEqual(
            clientProj.audio.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path },
            sheetBuilt.project.audio.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path }
        )

        // 5. Work begun while montage runs -> job fails with not_allowed, nothing replaced, material not polluted!
        let pFresh = try makePhoto(named: "05_fresh.png", width: 220, height: 180)
        vm.use(VideoProject(), url: nil, dirty: false)
        vm.material = VideoMaterial()
        let startRace = try await callObj(handler, "video_montage", [
            "files": .array([.string(pFresh.path), .string(c1.path)]),
            "music": .string(song.path),
            "expected_revision": .int(vm.revision),
        ])
        // Owner immediately starts editing (adds an unsaved clip) while montage job runs:
        vm.edit { $0.clips.append(VideoClip(photo: p1.path, seconds: 2.0)) }
        let editedSnapshot = vm.project
        let raceDone = try await waitForJob(handler, id: try XCTUnwrap(startRace["job"]?.stringValue))
        XCTAssertEqual(raceDone["state"], .string("failed"))
        XCTAssertEqual(raceDone["error"]?.objectValue?["code"], .string("not_allowed"))
        XCTAssertEqual(vm.project, editedSnapshot)
        XCTAssertNil(vm.material.stills[pFresh.path], "failed montage must not leave files in live material")
    }

    // MARK: - 8. video_music: add, generate, align

    @MainActor
    func testMusicAddAndGenerateAndSheetInteraction() async throws {
        let (vm, _, handler) = makeHarness()
        let clipURL = try await makeClip(named: "Clip1.mov", seconds: 4.5)
        let songURL = try makeBeatWAV(named: "Track1.wav", bpm: 120, seconds: 6.7)
        let projURL = approvedDir.appendingPathComponent("music_proj.rbvideo")

        var p = VideoProject()
        p.clips = [VideoClip(path: clipURL.path, sourceDuration: 4.5)]
        vm.use(p, url: projURL, dirty: false)
        vm.seek(to: 3.2) // playhead is NOT at 0 — fixed rule must ignore playhead!

        // 1. music add without `at`: starts at 0, loops when first music, one labelled undo step!
        let addRes = try await callObj(handler, "video_music", [
            "action": .string("add"),
            "path": .string(songURL.path),
            "volume": .double(0.8),
            "fade_in": .double(0.5),
            "fade_out": .double(1.5),
            "expected_revision": .int(vm.revision),
        ])
        let addedID = try XCTUnwrap(addRes["id"]?.stringValue)
        XCTAssertEqual(addRes["start"], .double(0))
        XCTAssertEqual(addRes["loop"], .bool(true))
        XCTAssertEqual(vm.project.audio.count, 1)
        XCTAssertEqual(vm.project.audio[0].id.uuidString, addedID)
        XCTAssertEqual(vm.project.audio[0].start, 0)
        XCTAssertEqual(vm.project.audio[0].loop, true)
        XCTAssertEqual(vm.undoLabel, "Claude: add music Track1.wav")

        // 2. generate when music model NOT installed -> unavailable, saying user downloads in Generate Music!
        vm.musicMaker = FakeMusicMaker { req, _, _ in
            let n = Int((req.seconds * Double(VideoMusicRules.sampleRate)).rounded())
            return VideoMusicAudio(left: [Float](repeating: 0.2, count: n), right: [Float](repeating: 0.2, count: n))
        }
        vm.musicFolder = tempDir.appendingPathComponent("missing-model", isDirectory: true)
        let notInstErr = await callErr(handler, "video_music", [
            "action": .string("generate"),
            "description": .string("warm piano"),
            "seconds": .double(6),
        ])
        XCTAssertEqual(notInstErr?.code, .unavailable)
        XCTAssertTrue(notInstErr?.message.contains("Generate Music") == true)

        // 3. Install fake model & pre-create Music 1.wav to verify atomic free-name Music 2.wav!
        try installFakeMusicModel(on: vm)
        try Data("existing".utf8).write(to: approvedDir.appendingPathComponent("Music 1.wav"))

        // While owner's Generate Music sheet is OPEN (idle) with user's own state & take -> client works without touching sheet!
        let userTakeURL = tempDir.appendingPathComponent("owner-take.wav")
        try Data("owner".utf8).write(to: userTakeURL)
        vm.showingMusic = true
        vm.music.description = "owner secret prompt"
        vm.music.takes = [VideoMusicTake(engine: .stableAudio, url: userTakeURL, seconds: 10, peaks: [])]

        let genStart = try await callObj(handler, "video_music", [
            "action": .string("generate"),
            "description": .string("soft ambient strings"),
            "seconds": .double(6),
            "tempo": .int(110),
            "seed": .int(77),
            "add": .bool(false),
        ])
        let genJobID = try XCTUnwrap(genStart["job"]?.stringValue)
        // Description must never appear in job label!
        let jobList = try await callObj(handler, "rawboy_jobs", ["action": .string("list")])
        let listedJob = try XCTUnwrap(jobList["jobs"]?.arrayValue?.first { $0.objectValue?["job"]?.stringValue == genJobID }?.objectValue)
        XCTAssertFalse(listedJob["label"]?.stringValue?.contains("ambient") == true)

        let genDone = try await waitForJob(handler, id: genJobID)
        XCTAssertEqual(genDone["state"], .string("done"))
        let genRes = try XCTUnwrap(genDone["result"]?.objectValue)
        XCTAssertEqual(genRes["name"], .string("Music 2.wav"))
        XCTAssertEqual(genRes["added"], .bool(false))
        let genPath = try XCTUnwrap(genRes["path"]?.stringValue)
        XCTAssertTrue(FileManager.default.fileExists(atPath: genPath))
        // Music 1.wav untouched!
        XCTAssertEqual(try Data(contentsOf: approvedDir.appendingPathComponent("Music 1.wav")), Data("existing".utf8))
        // Owner's sheet state & take untouched!
        XCTAssertTrue(vm.showingMusic)
        XCTAssertEqual(vm.music.description, "owner secret prompt")
        XCTAssertEqual(vm.music.takes.first?.url, userTakeURL)

        // Generated file counts as "in the project" even when recordingFolder is NOT in approvedFolders!
        let (_, hostUnapp, handlerUnapp) = makeHarness()
        hostUnapp.approvals.removeApproved(approvedDir.path)
        let vm2 = hostUnapp.videoModel
        try installFakeMusicModel(on: vm2)
        vm2.musicMaker = vm.musicMaker
        vm2.use(VideoProject(), url: unapprovedDir.appendingPathComponent("unapp.rbvideo"), dirty: false)
        let g2 = try await callObj(handlerUnapp, "video_music", [
            "action": .string("generate"),
            "description": .string("lofi drums"),
            "seconds": .double(5),
            "add": .bool(false),
        ])
        let g2Done = try await waitForJob(handlerUnapp, id: try XCTUnwrap(g2["job"]?.stringValue))
        let g2Path = try XCTUnwrap(g2Done["result"]?.objectValue?["path"]?.stringValue)
        // Adding it via video_music(add) succeeds WITHOUT approving unapprovedDir!
        let addGen = try await callObj(handlerUnapp, "video_music", [
            "action": .string("add"),
            "path": .string(g2Path),
            "expected_revision": .int(vm2.revision),
        ])
        XCTAssertNotNil(addGen["id"]?.stringValue)

        // 4. Sheet RUNNING (`music.work != nil`) -> refuses with `app_busy` without touching sheet!
        vm.music.work = VideoWork()
        let busyErr = await callErr(handler, "video_music", [
            "action": .string("generate"),
            "description": .string("jazz"),
            "seconds": .double(6),
        ])
        XCTAssertEqual(busyErr?.code, .app_busy)
        XCTAssertNotNil(vm.music.work)
        vm.music.work = nil

        // 5. Cancellation of music generate!
        let startedExp = expectation(description: "music started")
        vm.musicMaker = FakeMusicMaker { _, _, work in
            startedExp.fulfill()
            while !work.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        }
        let cStart = try await callObj(handler, "video_music", [
            "action": .string("generate"),
            "description": .string("piano"),
            "seconds": .double(6),
        ])
        let cID = try XCTUnwrap(cStart["job"]?.stringValue)
        await fulfillment(of: [startedExp], timeout: 3)
        let cancelled = try await callObj(handler, "rawboy_jobs", ["action": .string("cancel"), "job": .string(cID)])
        XCTAssertEqual(cancelled["state"], .string("cancelled"))
    }

    @MainActor
    func testMusicAlignKnownUnknownCoveredAndVersionOnScreen() async throws {
        let (vm, _, handler) = makeHarness()
        let c1URL = try await makeClip(named: "Shot1.mov", seconds: 5.2)
        let c2URL = try await makeClip(named: "Shot2.mov", seconds: 4.3)
        let songURL = try makeBeatWAV(named: "Beat120.wav", bpm: 120, seconds: 10.1)

        var p = VideoProject()
        p.width = 1920; p.height = 1080; p.fps = 30
        var c1 = VideoClip(path: c1URL.path, sourceDuration: 5.2)
        c1.sourceIn = 0; c1.sourceOut = 2.22 // off-beat (nearest 120 BPM beat is 2.0 or 2.5)
        var c2 = VideoClip(path: c2URL.path, sourceDuration: 4.3)
        c2.sourceIn = 0; c2.sourceOut = 3.0
        p.clips = [c1, c2]
        let song = VideoAudio(path: songURL.path)
        p.audio = [song]
        let vertical = VideoVersion(name: "9:16", width: 1080, height: 1920)
        p.versions = [vertical]
        vm.use(p, url: nil, dirty: false)
        vm.versionID = vertical.id // Non-Main version on screen!

        // 1. Unknown beats -> starts background job, detects beats, aligns MAIN edit without changing versionID!
        let startUnknown = try await callObj(handler, "video_music", [
            "action": .string("align"),
            "expected_revision": .int(vm.revision),
        ])
        let alignJobID = try XCTUnwrap(startUnknown["job"]?.stringValue)
        let alignDone = try await waitForJob(handler, id: alignJobID)
        XCTAssertEqual(alignDone["state"], .string("done"))
        let alignRes = try XCTUnwrap(alignDone["result"]?.objectValue)
        XCTAssertEqual(alignRes["moved"], .int(1))
        XCTAssertGreaterThan(alignRes["largest_move"]?.doubleValue ?? 0, 0)
        XCTAssertEqual(vm.versionID, vertical.id, "align must not touch versionID on screen")
        XCTAssertEqual(vm.undoLabel, "Claude: align cuts to the beat")

        // Beats are now cached and exposed by video_moments!
        let moments = try await callObj(handler, "video_moments", ["kinds": .array([.string("beats")])])
        let beatEntries = try XCTUnwrap(moments["beats"]?.arrayValue)
        XCTAssertEqual(beatEntries.count, 1)

        // 2. Known beats -> synchronous align (returns result directly, no job)!
        let syncRes = try await callObj(handler, "video_music", [
            "action": .string("align"),
            "song": .string(song.id.uuidString),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertNil(syncRes["job"])
        XCTAssertEqual(syncRes["moved"], .int(0))
        XCTAssertEqual(syncRes["already_aligned"], .int(1))
        let stayed = try XCTUnwrap(syncRes["stayed"]?.arrayValue)
        XCTAssertEqual(stayed.count, 1)
        XCTAssertEqual(stayed[0].objectValue?["reason"], .string("already_on_beat"))

        // 3. Cover protection on align: Auto Cover searched only [0, 1.85], align tries to extend clip 1 to bar line 2.0 -> REFUSED naming clip!
        var pCov = VideoProject()
        pCov.width = 1920; pCov.height = 1080; pCov.fps = 30
        pCov.autoCover = VideoAutoCover(search: .faces, look: .automatic(.blur), bareOnly: false, detection: 70)
        var covClip = VideoClip(path: c1URL.path, sourceDuration: 5.2)
        covClip.sourceIn = 0; covClip.sourceOut = 1.85
        covClip.searched = VideoCoverSearch(parts: [.face], from: 0, to: 1.85, bareOnly: false, detection: 70)
        pCov.clips = [covClip, c2]
        pCov.audio = [song]
        vm.use(pCov, url: nil, dirty: false)
        // Supply exact 120 BPM grid where bar line 2.0 s is 0.15 s away (requires extending 1.85 -> 2.0 past searched 1.85).
        vm.beatGrids[song.path] = MontageBeats.steady(bpm: 120, duration: 10.1)
        vm.beats[song.path] = vm.beatGrids[song.path]!.beats
        vm.material.media[song.path] = try await VideoMedia.load(songURL)
        let beforeAlign = vm.project

        let covAlignErr = await callErr(handler, "video_music", [
            "action": .string("align"),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertEqual(covAlignErr?.code, .not_allowed)
        XCTAssertTrue(covAlignErr?.message.contains("Shot1.mov") == true)
        XCTAssertEqual(vm.project, beforeAlign)

        // 4. Covered clip with Auto Cover OFF: cover tracked over [0, 1.85] — align must never extend past 1.85 and must keep cover intact!
        var pCovOnly = VideoProject()
        pCovOnly.width = 1920; pCovOnly.height = 1080; pCovOnly.fps = 30
        var cCovered = VideoClip(path: c1URL.path, sourceDuration: 5.2)
        cCovered.sourceIn = 0; cCovered.sourceOut = 1.85
        cCovered.covers = [makeCover(part: .face, own: true, from: 0, to: 1.85)]
        pCovOnly.clips = [cCovered, c2]
        pCovOnly.audio = [song]
        vm.use(pCovOnly, url: nil, dirty: false)
        vm.beatGrids[song.path] = MontageBeats.steady(bpm: 120, duration: 10.1)
        vm.beats[song.path] = vm.beatGrids[song.path]!.beats
        vm.material.media[song.path] = try await VideoMedia.load(songURL)
        let origCovers = cCovered.covers
        _ = try await callObj(handler, "video_music", [
            "action": .string("align"),
            "expected_revision": .int(vm.revision),
        ])
        XCTAssertLessThanOrEqual(vm.project.clips[0].sourceOut, 1.85 + 1e-6)
        XCTAssertGreaterThanOrEqual(vm.project.clips[0].sourceIn, 0 - 1e-6)
        XCTAssertEqual(vm.project.clips[0].covers, origCovers)
    }

    // MARK: - 9. Validation, stale revision, Stop, switch-off, deleted clip & project switch

    @MainActor
    func testValidationStaleStopAndLifecycle() async throws {
        let (vm, host, handler) = makeHarness()
        let clipURL = try await makeClip(named: "Life.mov", seconds: 3.1)
        var p = VideoProject()
        let c = VideoClip(path: clipURL.path, sourceDuration: 3.1)
        p.clips = [c]
        vm.use(p, url: nil, dirty: false)

        // Missing / unknown / wrong fields across the tools:
        await assertErr(handler, "video_analyse", ["what": .string("find_covers")], code: .invalid)
        await assertErr(handler, "video_analyse", ["what": .string("find_covers"), "clip": .string(c.id.uuidString)], code: .invalid)
        await assertErr(handler, "video_analyse", ["what": .string("find_covers"), "clip": .string(c.id.uuidString), "parts": .string("faces"), "language": .string("en")], code: .invalid)
        await assertErr(handler, "video_analyse", ["what": .string("follow"), "clip": .string(c.id.uuidString), "parts": .string("faces")], code: .invalid)
        await assertErr(handler, "video_montage", ["expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_montage", ["files": .array([.string(clipURL.path)]), "fps": .double(27), "expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_montage", ["files": .array([.string(clipURL.path)]), "preset": .string("1080p 16:9"), "width": .int(1920), "height": .int(1080), "expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_montage", ["files": .array([.string(clipURL.path)]), "unknown": .int(1), "expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_montage", ["files": .array([.string(clipURL.path)]), "expected_revision": .int(vm.revision + 99)], code: .stale)
        await assertErr(handler, "video_music", ["action": .string("unknown")], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("add"), "expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("add"), "path": .string(clipURL.path), "seconds": .double(10), "expected_revision": .int(vm.revision)], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("generate"), "description": .string(String(repeating: "a", count: 401)), "seconds": .double(10)], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("generate"), "description": .string("piano"), "seconds": .double(3)], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("generate"), "description": .string("piano"), "seconds": .double(10), "tempo": .int(300)], code: .invalid)
        await assertErr(handler, "video_music", ["action": .string("align"), "expected_revision": .int(vm.revision + 99)], code: .stale)

        // Deleting clip while find_covers runs -> fails `.stale`, adds nothing!
        let finderStarted = expectation(description: "finder started")
        let gate = AsyncGate()
        vm.coverFinder = { clip, _ in
            finderStarted.fulfill()
            await gate.wait()
            return VideoCoverFinds(found: [VideoFound(part: .face, track: self.sampleTrack(from: 0, to: 3))], from: 0, to: 3)
        }
        let fStart = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(c.id.uuidString),
            "parts": .string("faces"),
        ])
        await fulfillment(of: [finderStarted], timeout: 3)
        vm.edit { $0.clips.removeAll() }
        gate.open()
        let fDone = try await waitForJob(handler, id: try XCTUnwrap(fStart["job"]?.stringValue))
        XCTAssertEqual(fDone["state"], .string("failed"))
        XCTAssertEqual(fDone["error"]?.objectValue?["code"], .string("stale"))

        // Stop cancels a running job and refuses subsequent calls until Allow Again!
        vm.edit { $0.clips = [c] }
        let gate2 = AsyncGate()
        let started2 = expectation(description: "finder2 started")
        vm.coverFinder = { clip, _ in
            started2.fulfill()
            await gate2.wait()
            return VideoCoverFinds(found: [], from: 0, to: 3)
        }
        let f2 = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(c.id.uuidString),
            "parts": .string("faces"),
        ])
        await fulfillment(of: [started2], timeout: 3)
        host.activity.stop()
        gate2.open()
        let f2Snap = host.jobs.snapshot(id: try XCTUnwrap(f2["job"]?.stringValue))
        XCTAssertEqual(f2Snap?.state, .cancelled)
        await assertErr(handler, "video_music", ["action": .string("align"), "expected_revision": .int(vm.revision)], code: .not_allowed)
        host.activity.allowAgain()

        // Opening another project while `follow` runs cancels the job and never writes into the new project!
        let followSem = DispatchSemaphore(value: 0)
        let followStarted = expectation(description: "follow started")
        vm.subjectFollower = { _, _, _, work in
            followStarted.fulfill()
            _ = followSem.wait(timeout: .now() + 5)
            try work.check()
            return (.person, self.sampleTrack(from: 0, to: 3))
        }
        let followStart = try await callObj(handler, "video_analyse", [
            "what": .string("follow"),
            "clip": .string(c.id.uuidString),
        ])
        let followJobID = try XCTUnwrap(followStart["job"]?.stringValue)
        await fulfillment(of: [followStarted], timeout: 3)
        var otherProj = VideoProject()
        otherProj.clips = [c] // same clip id in a different project!
        vm.use(otherProj, url: nil, dirty: false)
        followSem.signal()
        let followDone = try await waitForJob(handler, id: followJobID)
        XCTAssertEqual(followDone["state"], .string("cancelled"))
        XCTAssertFalse(vm.project.clips[0].followOn, "job from previous project must never write into the newly opened project")

        // Switching Let Claude edit off while a job runs prevents writing into the project AND refuses new calls with `.off`!
        let offGate = AsyncGate()
        let offStarted = expectation(description: "off started")
        vm.coverFinder = { _, _ in
            offStarted.fulfill()
            await offGate.wait()
            return VideoCoverFinds(found: [VideoFound(part: .face, track: self.sampleTrack(from: 0, to: 3))], from: 0, to: 3)
        }
        let offStart = try await callObj(handler, "video_analyse", [
            "what": .string("find_covers"),
            "clip": .string(c.id.uuidString),
            "parts": .string("faces"),
        ])
        let offJobID = try XCTUnwrap(offStart["job"]?.stringValue)
        await fulfillment(of: [offStarted], timeout: 3)
        host.isAssistantEnabled = false
        offGate.open()
        let offSnap = await host.jobs.wait(id: offJobID, seconds: 5)
        XCTAssertEqual(offSnap?.state, .failed)
        XCTAssertEqual(offSnap?.error?.code, .off)
        XCTAssertTrue(vm.project.clips[0].covers.isEmpty)
        await assertErr(handler, "video_montage", ["files": .array([.string(clipURL.path)]), "expected_revision": .int(vm.revision)], code: .off)
    }
}

/** Thread-safe one-shot async gate for deterministic concurrency tests (no tight sleeps). */
private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { c in
            let immediate: Bool = lock.withLock {
                if opened { return true }
                waiters.append(c)
                return false
            }
            if immediate { c.resume() }
        }
    }

    func open() {
        let toWake: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let w = waiters
            waiters.removeAll()
            return w
        }
        for c in toWake { c.resume() }
    }
}
