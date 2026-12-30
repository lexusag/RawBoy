import AppKit
import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
@testable import RawBoyEngine
import UniformTypeIdentifiers
import XCTest

@MainActor
private final class LookTestHost: AssistantHost {
    var instanceID = "look-test-1"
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
    let activity: AssistantActivity
    var isStopped: Bool { activity.isStopped }
    var describeModelInstalled: Bool { false }

    init(videoModel: VideoEditorModel, store: UserDefaults) {
        self.videoModel = videoModel
        self.approvals = AssistantFolderApprovals(store: store, homeDirectory: NSHomeDirectory())
        self.activity = AssistantActivity(video: videoModel, jobs: jobs, linger: 0.1)
    }

    func beginCall(label: String, work: VideoWork?) -> UUID { activity.begin(label: label, work: work) }
    func endCall(_ token: UUID) { activity.end(token) }
    func switchToVideoMode() { modeName = "video" }
}

/**
 * PR 5 tests: "OK for Claude" checks (`VideoClaudeCheck`), timeline visibility against real compositor instructions,
 * `video_look` refusal & rendering safety, contact-sheet pixels/size/metadata, helper MCP conversion,
 * tool isolation, and client export unmarked-clip reporting. Uses generated clips & photos only.
 */
final class VideoLookTests: XCTestCase {
    private var tempDir: URL!
    private var storeName: String!
    private var store: UserDefaults!

    override func setUpWithError() throws {
        let id = String(UUID().uuidString.prefix(8))
        tempDir = URL(fileURLWithPath: "/tmp/rb-look-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        storeName = "rb-look-test-\(id)"
        store = UserDefaults(suiteName: storeName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        store?.removePersistentDomain(forName: storeName)
    }

    // MARK: - Generated test media (no real user footage)

    /** Writes a solid-colour or split-colour H.264 MOV with exact dimensions and duration. */
    private func makeClip(
        named name: String,
        width: Int = 320,
        height: Int = 180,
        seconds: Double = 2.0,
        fps: Int = 30,
        rgb: (UInt8, UInt8, UInt8) = (220, 40, 40),
        centerRGB: (UInt8, UInt8, UInt8)? = nil
    ) async throws -> URL {
        let url = tempDir.appendingPathComponent(name)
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
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { break }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let pb else { break }
            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
                let bpr = CVPixelBufferGetBytesPerRow(pb)
                let halfBox = min(width, height) / 14 // ~12px half-width -> 24x24 box smaller than blur radius
                let cx = width / 2
                let cy = height / 2
                for y in 0..<height {
                    let row = base.advanced(by: y * bpr)
                    let inCenterY = abs(y - cy) < halfBox
                    for x in 0..<width {
                        let c: (UInt8, UInt8, UInt8)
                        if let centerRGB, inCenterY && abs(x - cx) < halfBox {
                            c = centerRGB
                        } else {
                            c = rgb
                        }
                        row[x * 4 + 0] = c.2 // B
                        row[x * 4 + 1] = c.1 // G
                        row[x * 4 + 2] = c.0 // R
                        row[x * 4 + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])
            _ = adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "Failed to write clip \(name): \(String(describing: writer.error))")
        return url
    }

    /** Writes a solid-colour PNG photo. */
    private func makePhoto(named name: String, width: Int = 320, height: Int = 180, rgb: (UInt8, UInt8, UInt8) = (40, 200, 80)) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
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

    @MainActor
    private func makeHarness(lookTimeout: TimeInterval = AssistantHandler.defaultLookTimeoutSeconds) -> (VideoEditorModel, LookTestHost, AssistantHandler) {
        let vm = VideoEditorModel(store: store, recovery: tempDir.appendingPathComponent("autosave", isDirectory: true))
        let host = LookTestHost(videoModel: vm, store: store)
        let handler = AssistantHandler(host: host, lookTimeoutSeconds: lookTimeout)
        return (vm, host, handler)
    }

    @MainActor
    private func markClip(_ vm: VideoEditorModel, _ clip: VideoClip, in versionID: UUID? = nil, isOverlay: Bool = false) throws {
        let stamp = try XCTUnwrap(VideoFileStamp.read(atPath: clip.path))
        vm.updateFileStamp(stamp, for: clip.path)
        let check = VideoClaudeCheck.make(for: clip, in: vm.project, versionID: versionID, isOverlay: isOverlay, stamp: stamp, macID: vm.macID)
        vm.addClaudeCheck(check)
    }

    /** Modifies a file's mtime by +123456 nanoseconds while keeping its exact size and bytes. */
    private func bumpModNanos(at path: String, addNanos: Int = 123_456) throws {
        var st = stat()
        XCTAssertEqual(stat(path, &st), 0)
        var times = [st.st_atimespec, st.st_mtimespec]
        times[1].tv_nsec += addNanos
        if times[1].tv_nsec >= 1_000_000_000 {
            times[1].tv_sec += 1
            times[1].tv_nsec -= 1_000_000_000
        }
        let rc = times.withUnsafeBufferPointer { ptr in
            Darwin.utimensat(AT_FDCWD, path, ptr.baseAddress, 0)
        }
        XCTAssertEqual(rc, 0)
    }

    // MARK: - 1. Complete table of what KEEPS vs LOSES the OK for Claude mark

    func testCheckPreservationAndInvalidationTable() throws {
        let fileA = try makePhoto(named: "a.png")
        let fileB = try makePhoto(named: "b.png")
        let stampA = try XCTUnwrap(VideoFileStamp.read(atPath: fileA.path))
        let stampB = try XCTUnwrap(VideoFileStamp.read(atPath: fileB.path))
        let macA = "mac-AAA"
        let macB = "mac-BBB"

        func baseProject() -> (VideoProject, VideoClip) {
            var p = VideoProject()
            p.width = 1920
            p.height = 1080
            p.fps = 30
            p.background = "#112233"
            p.coversShown = true
            p.autoCover = VideoAutoCover(search: .intimate, look: .automatic(.blur), bareOnly: true, detection: 70)
            var c = VideoClip(path: fileA.path, sourceDuration: 10)
            c.sourceIn = 1.0
            c.sourceOut = 8.0
            c.crop = VideoCrop(zoom: 1.2, centerX: 0.45, centerY: 0.55)
            c.fill = .colour
            c.turns = 1
            c.flip = false
            c.stabilise = true
            c.follow = VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)])
            c.followOn = true
            var cov = VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)]))
            cov.size = 1.5
            cov.blur = 0.03
            cov.blades = 6
            cov.edge = 40
            cov.changes = [VideoCoverChange(t: 2.0, dx: 0.05, dy: -0.02, scale: 1.1)]
            c.covers = [cov]
            c.searched = VideoCoverSearch(parts: [.chest, .groin], from: 0, to: 10, bareOnly: true, detection: 70)
            p.clips = [c]
            let check = VideoClaudeCheck.make(for: c, in: p, versionID: nil, isOverlay: false, stamp: stampA, macID: macA)
            p.addClaudeCheck(check)
            return (p, c)
        }

        // --- A. Things that MUST KEEP the mark ---
        let keepCases: [(String, (inout VideoProject) -> Void)] = [
            ("identical state", { _ in }),
            ("shorter trim start", { $0.clips[0].sourceIn = 2.0 }),
            ("shorter trim end", { $0.clips[0].sourceOut = 6.5 }),
            ("split (both halves)", { _ = $0.split(0, within: 3.0) }),
            ("duplicate with new clip id and cover id", {
                var dup = $0.clips[0]
                dup.id = UUID()
                dup.covers[0].id = UUID()
                $0.clips.append(dup)
            }),
            ("grade exposure/contrast/look/grain/wb/source", {
                $0.clips[0].grade.exposureEv = 1.2
                $0.clips[0].grade.contrast = 1.3
                $0.clips[0].grade.temperature = 0.4
                $0.clips[0].grade.tint = -0.3
                $0.clips[0].grade.saturation = 1.5
                $0.clips[0].grade.grain = 0.5
                $0.clips[0].grade.source = .appleLog
                $0.clips[0].grade.kind = .plain
            }),
            ("speed and speed ramp", {
                $0.clips[0].speed = 2.0
                $0.clips[0].ramp = VideoSpeedRamp(shape: .slowMiddle, factor: 0.5, from: 2.0, to: 5.0)
            }),
            ("title, marker, captions, sound and transition", {
                $0.titles.append(VideoTitle(start: 0, text: "Hello", style: .headline))
                $0.markers.append(VideoMarker(time: 1.0, name: "M"))
                $0.captions.burnIn = true
                $0.clips[0].volume = 0.2
                $0.clips[0].fadeIn = 0.5
                $0.clips[0].fadeOut = 0.5
                $0.clips[0].transition = VideoTransition(kind: .fade, duration: 0.5)
                $0.fadeIn = 0.5
                $0.fadeOut = 0.5
            }),
            ("turns normalized modulo 4", { $0.clips[0].turns = 5 }),
        ]

        for (label, mutate) in keepCases {
            var (p, _) = baseProject()
            mutate(&p)
            for clip in p.clips {
                XCTAssertTrue(
                    p.isOKForClaude(clip, in: nil, stamp: stampA, macID: macA),
                    "Expected mark to STAY for: \(label)"
                )
            }
        }

        // Photo with Ken Burns motion: split keeps mark, different motion loses it.
        do {
            var p = VideoProject()
            var photo = VideoClip(photo: fileA.path, seconds: 4.0)
            photo.motion = VideoMotion(
                from: VideoRect(x: 0.0, y: 0.0, w: 0.8, h: 0.8),
                to: VideoRect(x: 0.2, y: 0.2, w: 0.8, h: 0.8)
            )
            p.clips = [photo]
            p.addClaudeCheck(VideoClaudeCheck.make(for: photo, in: p, versionID: nil, stamp: stampA, macID: macA))
            XCTAssertTrue(p.split(0, within: 2.0))
            XCTAssertTrue(p.isOKForClaude(p.clips[0], in: nil, stamp: stampA, macID: macA), "photo split first half keeps OK")
            XCTAssertTrue(p.isOKForClaude(p.clips[1], in: nil, stamp: stampA, macID: macA), "photo split second half keeps OK")
            p.clips[0].motion = VideoMotion(from: VideoRect(x: 0.05, y: 0.15, w: 0.7, h: 0.7), to: VideoRect(x: 0.1, y: 0.1, w: 0.7, h: 0.7))
            XCTAssertFalse(p.isOKForClaude(p.clips[0], in: nil, stamp: stampA, macID: macA), "changed photo motion loses OK")
        }

        // Held frame (freeze frame): split/duration change keeps mark; moving sourceIn or un-holding loses it.
        do {
            var p = VideoProject()
            var held = VideoClip(path: fileA.path, sourceDuration: 10)
            held.sourceIn = 3.5
            held.sourceOut = 10
            held.hold = 4.0
            p.clips = [held]
            p.addClaudeCheck(VideoClaudeCheck.make(for: held, in: p, versionID: nil, stamp: stampA, macID: macA))
            XCTAssertTrue(p.split(0, within: 1.5))
            XCTAssertTrue(p.isOKForClaude(p.clips[0], in: nil, stamp: stampA, macID: macA), "held frame split 1 keeps OK")
            XCTAssertTrue(p.isOKForClaude(p.clips[1], in: nil, stamp: stampA, macID: macA), "held frame split 2 keeps OK")
            p.clips[0].sourceIn = 3.6
            XCTAssertFalse(p.isOKForClaude(p.clips[0], in: nil, stamp: stampA, macID: macA), "held frame at another time loses OK")
            p.clips[1].hold = nil
            XCTAssertFalse(p.isOKForClaude(p.clips[1], in: nil, stamp: stampA, macID: macA), "un-held clip loses held-frame OK")
        }

        // --- B. Things that MUST LOSE the mark ---
        let loseCases: [(String, (inout VideoProject, inout VideoFileStamp?, inout UUID?, inout String, inout Bool) -> Void)] = [
            ("file size changed", { _, s, _, _, _ in s = VideoFileStamp(size: stampA.size + 1, modNanos: stampA.modNanos) }),
            ("file mtime changed by 1 ns", { _, s, _, _, _ in s = VideoFileStamp(size: stampA.size, modNanos: stampA.modNanos + 1) }),
            ("file missing (nil stamp)", { _, s, _, _, _ in s = nil }),
            ("replaced file (different path + stamp)", { p, s, _, _, _ in p.clips[0].path = fileB.path; s = stampB }),
            ("longer sourceOut", { p, _, _, _, _ in p.clips[0].sourceOut = 8.1 }),
            ("earlier sourceIn", { p, _, _, _, _ in p.clips[0].sourceIn = 0.9 }),
            ("slipped range", { p, _, _, _, _ in p.clips[0].sourceIn = 1.5; p.clips[0].sourceOut = 8.5 }),
            ("converted to held frame", { p, _, _, _, _ in p.clips[0].hold = 2.0 }),
            ("kind changed to photo", { p, _, _, _, _ in p.clips[0].kind = .photo }),
            ("turns changed", { p, _, _, _, _ in p.clips[0].turns = 2 }),
            ("flip changed", { p, _, _, _, _ in p.clips[0].flip = true }),
            ("stabilise changed", { p, _, _, _, _ in p.clips[0].stabilise = false }),
            ("project width changed", { p, _, _, _, _ in p.width = 1280 }),
            ("project height changed", { p, _, _, _, _ in p.height = 720 }),
            ("crop zoom changed", { p, _, _, _, _ in p.clips[0].crop.zoom = 1.3 }),
            ("crop centerX changed", { p, _, _, _, _ in p.clips[0].crop.centerX = 0.5 }),
            ("crop centerY changed", { p, _, _, _, _ in p.clips[0].crop.centerY = 0.5 }),
            ("fill changed", { p, _, _, _, _ in p.clips[0].fill = .blur }),
            ("background changed", { p, _, _, _, _ in p.background = "#000000" }),
            ("motion added", { p, _, _, _, _ in p.clips[0].motion = VideoMotion(from: .full, to: .full) }),
            ("follow track changed", { p, _, _, _, _ in p.clips[0].follow?.points[0].x = 0.6 }),
            ("followOn changed", { p, _, _, _, _ in p.clips[0].followOn = false }),
            ("cover removed", { p, _, _, _, _ in p.clips[0].covers.removeAll() }),
            ("cover added", { p, _, _, _, _ in
                p.clips[0].covers.append(VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.2, y: 0.2, w: 0.1, h: 0.1)])))
            }),
            ("cover track moved", { p, _, _, _, _ in p.clips[0].covers[0].track.points[0].x = 0.55 }),
            ("cover resized", { p, _, _, _, _ in p.clips[0].covers[0].size = 1.4 }),
            ("cover hand change edited", { p, _, _, _, _ in p.clips[0].covers[0].changes[0].dx = 0.01 }),
            ("cover hand change removed", { p, _, _, _, _ in p.clips[0].covers[0].changes.removeAll() }),
            ("cover kind changed", { p, _, _, _, _ in p.clips[0].covers[0].kind = .leak }),
            ("cover blur changed", { p, _, _, _, _ in p.clips[0].covers[0].blur = 0.05 }),
            ("cover blades changed", { p, _, _, _, _ in p.clips[0].covers[0].blades = 0 }),
            ("cover softness/edge changed", { p, _, _, _, _ in p.clips[0].covers[0].edge = 60 }),
            ("cover leak changed", { p, _, _, _, _ in p.clips[0].covers[0].leak.brightness = 50 }),
            ("cover flare changed", { p, _, _, _, _ in p.clips[0].covers[0].flare.brightness = 20 }),
            ("coversShown switched off", { p, _, _, _, _ in p.coversShown = false }),
            ("Auto Cover switched off", { p, _, _, _, _ in p.autoCover = nil }),
            ("Auto Cover search parts changed", { p, _, _, _, _ in p.autoCover?.search = .both }),
            ("Auto Cover bareOnly changed", { p, _, _, _, _ in p.autoCover?.bareOnly = false }),
            ("Auto Cover detection changed", { p, _, _, _, _ in p.autoCover?.detection = 80 }),
            ("clip searched changed", { p, _, _, _, _ in p.clips[0].searched?.to = 9.0 }),
            ("new version even with same width/height", { p, _, vID, _, _ in
                let v = p.addVersion(name: "Copy", width: 1920, height: 1080)
                vID = v.id
            }),
            ("overlay vs main-row clip", { _, _, _, _, isOv in isOv = true }),
            ("check from another Mac", { _, _, _, mac, _ in mac = macB }),
        ]

        for (label, mutate) in loseCases {
            var (p, _) = baseProject()
            var stamp: VideoFileStamp? = stampA
            var vID: UUID? = nil
            var mac = macA
            var isOv = false
            mutate(&p, &stamp, &vID, &mac, &isOv)
            XCTAssertFalse(
                p.isOKForClaude(p.clips[0], in: vID, stamp: stamp, macID: mac, isOverlay: isOv),
                "Expected mark to be LOST for: \(label)"
            )
        }
    }

    // MARK: - 2. Undo, Redo, Save, Open, Other Mac & Corrupt Entries

    @MainActor
    func testUndoRedoSaveOpenAndCorruptEntries() async throws {
        let clipURL = try await makeClip(named: "undo.mov", seconds: 2.0)
        let (vm, _, _) = makeHarness()
        var p = VideoProject()
        p.clips = [VideoClip(path: clipURL.path, sourceDuration: 2.0)]
        vm.use(p, url: nil, dirty: false)
        XCTAssertFalse(vm.dirty)

        // Setting a mark makes the project unsaved and is NOT an undo step.
        try markClip(vm, vm.project.clips[0])
        XCTAssertTrue(vm.dirty)
        XCTAssertFalse(vm.canUndo, "Setting OK for Claude must not create an undo step")
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[0], in: nil))

        // Edit grade, undo & redo: mark stays intact across undo and redo.
        vm.edit { $0.clips[0].grade.exposureEv = 1.0 }
        XCTAssertTrue(vm.canUndo)
        vm.undo()
        XCTAssertEqual(vm.project.clips[0].grade.exposureEv, 0)
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        vm.redo()
        XCTAssertEqual(vm.project.clips[0].grade.exposureEv, 1.0)
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[0], in: nil))

        // Save to .rbvideo (version stays 3) and reopen on same Mac vs another Mac.
        let projURL = tempDir.appendingPathComponent("checked.rbvideo")
        XCTAssertTrue(vm.write(to: projURL))
        let rawData = try Data(contentsOf: projURL)
        let rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        XCTAssertEqual(rawObj["version"] as? Int, 3, ".rbvideo format version must stay 3")
        XCTAssertEqual((rawObj["checked"] as? [[String: Any]])?.count, 1)

        // Reopen on same Mac -> mark still counts.
        let vm2 = VideoEditorModel(store: store, recovery: tempDir.appendingPathComponent("autosave2", isDirectory: true))
        vm2.open(projURL)
        let stamp = try XCTUnwrap(VideoFileStamp.read(atPath: clipURL.path))
        vm2.updateFileStamp(stamp, for: clipURL.path)
        XCTAssertTrue(vm2.isClipOKForClaude(vm2.project.clips[0], in: nil))

        // Reopen on another Mac (different store -> different macID) -> mark does NOT count.
        let otherStoreName = "rb-look-other-\(UUID().uuidString.prefix(8))"
        let otherStore = try XCTUnwrap(UserDefaults(suiteName: otherStoreName))
        defer { otherStore.removePersistentDomain(forName: otherStoreName) }
        let vmOther = VideoEditorModel(store: otherStore, recovery: tempDir.appendingPathComponent("autosave3", isDirectory: true))
        vmOther.open(projURL)
        vmOther.updateFileStamp(stamp, for: clipURL.path)
        XCTAssertFalse(vmOther.isClipOKForClaude(vmOther.project.clips[0], in: nil), "Check from another Mac must not count")

        // Take Back removes every matching check, and undo does NOT bring it back.
        vm.edit { $0.clips[0].grade.contrast = 1.2 }
        vm.revokeClaudeChecks(for: vm.project.clips[0], in: nil)
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        XCTAssertTrue(vm.project.checked.isEmpty)
        vm.undo()
        XCTAssertTrue(vm.project.checked.isEmpty, "Undo must NOT bring back a revoked OK mark")
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))

        // Broken entries in `checked` are skipped cleanly and do not stop the .rbvideo from opening.
        var mutatedObj = rawObj
        let validEntry = try XCTUnwrap((rawObj["checked"] as? [Any])?.first)
        mutatedObj["checked"] = [
            "broken string",
            42,
            NSNull(),
            ["macID": "incomplete"],
            validEntry,
            ["versionID": "not-a-uuid", "width": "bad"],
        ]
        let corruptData = try JSONSerialization.data(withJSONObject: mutatedObj)
        let decoded = try VideoProject.decode(corruptData).resolved(from: tempDir)
        XCTAssertEqual(decoded.clips.count, 1)
        XCTAssertEqual(decoded.checked.count, 1, "Broken checked entries must be dropped while valid entries survive")

        // Older .rbvideo without `checked` opens cleanly.
        var olderObj = rawObj
        olderObj.removeValue(forKey: "checked")
        let olderDecoded = try VideoProject.decode(try JSONSerialization.data(withJSONObject: olderObj))
        XCTAssertTrue(olderDecoded.checked.isEmpty)
    }

    // MARK: - 3. Pure Visibility Function vs Real Compositor Instructions

    func testVisibleItemsMatchesCompositorInstructionsAtCutsTransitionsAndOverlays() async throws {
        let urlA = try await makeClip(named: "visA.mov", seconds: 2.0, rgb: (220, 40, 40))
        let urlB = try await makeClip(named: "visB.mov", seconds: 2.0, rgb: (40, 220, 40))
        let urlC = try await makeClip(named: "visC.mov", seconds: 2.0, rgb: (40, 40, 220))
        let urlOv = try makePhoto(named: "visOv.png", rgb: (240, 240, 40))

        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        var cA = VideoClip(path: urlA.path, sourceDuration: 2.0)
        cA.fill = .blur
        var cB = VideoClip(path: urlB.path, sourceDuration: 2.0)
        cB.transition = VideoTransition(kind: .fade, duration: 0.6) // overlap [1.4, 2.0]
        let cC = VideoClip(path: urlC.path, sourceDuration: 2.0)     // plain cut at 3.4
        p.clips = [cA, cB, cC]
        var ov = VideoOverlay(start: 2.2, clip: VideoClip(photo: urlOv.path, seconds: 1.0))
        ov.opacity = 0.0 // zero opacity must STILL count as visible!
        let lightOv = VideoOverlay(light: .leak, start: 0.5, seconds: 1.0, seed: 3)
        p.overlays = [ov, lightOv]

        var mat = VideoMaterial()
        mat.media[urlA.path] = try await VideoMedia.load(urlA)
        mat.media[urlB.path] = try await VideoMedia.load(urlB)
        mat.media[urlC.path] = try await VideoMedia.load(urlC)
        mat.stills[urlOv.path] = try XCTUnwrap(VideoStill.load(urlOv))
        mat.filler = await VideoFiller.media()

        let built = try VideoTimeline.build(p, mat)
        let vc = try XCTUnwrap(built.videoComposition)
        let instructions = try XCTUnwrap(vc.instructions as? [VideoGradeInstruction])

        // Check every timestamp: visibleItems must be a superset of what the compositor's instruction reads.
        let probeTimes = [0.0, 0.5, 1.39, 1.4, 1.7, 2.0, 2.01, 2.5, 3.39, 3.4, 3.41, 4.5, p.duration]
        for t in probeTimes {
            let cmT = VideoTimeline.time(min(max(0, t), max(0, built.duration.seconds - 0.001)))
            let visible = VideoTimeline.visibleItems(in: p, at: t)
            let visibleIDs = Set(visible.map(\.clip.id))
            if let inst = instructions.first(where: { CMTimeRangeContainsTime($0.timeRange, time: cmT) }) {
                for layer in inst.layers {
                    XCTAssertTrue(visibleIDs.contains(layer.clip.id), "At t=\(t) compositor layer \(layer.clip.name) must be in visibleItems")
                }
            }
        }

        // Transition midpoint (1.7 s): BOTH cA and cB must be visible.
        let transIDs = Set(VideoTimeline.visibleItems(in: p, at: 1.7).map(\.clip.id))
        XCTAssertEqual(transIDs, [cA.id, cB.id])

        // Overlay at 2.5 s (even with opacity 0): BOTH cB and ov.clip must be visible; light overlay excluded.
        let ovItems = VideoTimeline.visibleItems(in: p, at: 2.5)
        XCTAssertTrue(ovItems.contains { $0.clip.id == cB.id && !$0.isOverlay })
        XCTAssertTrue(ovItems.contains { $0.clip.id == ov.clip.id && $0.isOverlay && $0.itemID == ov.id })
        XCTAssertFalse(ovItems.contains { $0.itemID == lightOv.id })

        // Near plain cut at 3.4 s (3.39 s is within 1 frame of 3.4 s): BOTH cB and cC counted for frame rounding.
        let nearCutIDs = Set(VideoTimeline.visibleItems(in: p, at: 3.39).map(\.clip.id))
        XCTAssertTrue(nearCutIDs.contains(cB.id))
        XCTAssertTrue(nearCutIDs.contains(cC.id))
    }

    // MARK: - 4. video_look Refused for Every Reason, Plus Success & Pixel Measurement

    @MainActor
    func testVideoLookRefusalsAndSuccessWithCoverPixels() async throws {
        // Red background with bright green centre so a cover over the centre clearly alters the pixels.
        let clipAURL = try await makeClip(named: "secret_clip_A.mov", width: 320, height: 180, seconds: 2.0, rgb: (220, 30, 30), centerRGB: (30, 230, 40))
        let clipBURL = try await makeClip(named: "secret_clip_B.mov", width: 320, height: 180, seconds: 2.0, rgb: (30, 50, 220))
        let overlayURL = try makePhoto(named: "secret_overlay.png", width: 160, height: 160, rgb: (240, 220, 30))

        let (vm, host, handler) = makeHarness()
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        var cA = VideoClip(path: clipAURL.path, sourceDuration: 2.0)
        var cover = VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.5, h: 0.5)]))
        cover.size = 1.6
        cover.blur = 0.08
        cA.covers = [cover]
        var cB = VideoClip(path: clipBURL.path, sourceDuration: 2.0)
        cB.transition = VideoTransition(kind: .fade, duration: 0.6) // overlap [1.4, 2.0]
        p.clips = [cA, cB]
        let ov = VideoOverlay(start: 2.5, clip: VideoClip(photo: overlayURL.path, seconds: 0.8))
        p.overlays = [ov]
        let vertical = p.addVersion(name: "Vertical 9:16", width: 180, height: 320)
        vm.use(p, url: nil, dirty: false)

        // 1. Settings › Claude › Pictures = Never -> refused without rendering, names Settings.
        host.picturesAllowed = false
        var resp = await handler.handle(AssistantRequest(id: "1", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("Settings › Claude") == true)
        XCTAssertNil(resp.image)

        // Status & timeline with Pictures = Never.
        let statusOffResp = await handler.handle(AssistantRequest(id: "st0", tool: "rawboy_status"))
        let statusOff = try XCTUnwrap(statusOffResp.result?.objectValue)
        XCTAssertEqual(statusOff["pictures_allowed"], .bool(false))
        try markClip(vm, vm.project.clips[0])
        let tlOffResp = await handler.handle(AssistantRequest(id: "tl0", tool: "video_timeline"))
        let tlOff = try XCTUnwrap(tlOffResp.result?.objectValue)
        let tlOffClip0 = try XCTUnwrap(tlOff["clips"]?.arrayValue?.first?.objectValue)
        XCTAssertNil(tlOffClip0["ok_for_claude"], "video_timeline must omit ok_for_claude when Pictures is Never")

        // Enable Pictures -> status & timeline show ok_for_claude only on marked clip in Main.
        host.picturesAllowed = true
        let statusOnResp = await handler.handle(AssistantRequest(id: "st1", tool: "rawboy_status"))
        let statusOn = try XCTUnwrap(statusOnResp.result?.objectValue)
        XCTAssertEqual(statusOn["pictures_allowed"], .bool(true))
        let tlMainResp = await handler.handle(AssistantRequest(id: "tl1", tool: "video_timeline"))
        let tlMain = try XCTUnwrap(tlMainResp.result?.objectValue)
        XCTAssertEqual(tlMain["clips"]?.arrayValue?[0].objectValue?["ok_for_claude"], .bool(true))
        XCTAssertNil(tlMain["clips"]?.arrayValue?[1].objectValue?["ok_for_claude"])
        XCTAssertNil(tlMain["overlays"]?.arrayValue?[0].objectValue?["ok_for_claude"])
        let tlVertResp = await handler.handle(AssistantRequest(id: "tl2", tool: "video_timeline", arguments: ["version": .string(vertical.id.uuidString)]))
        let tlVert = try XCTUnwrap(tlVertResp.result?.objectValue)
        XCTAssertNil(tlVert["clips"]?.arrayValue?[0].objectValue?["ok_for_claude"], "Main mark must not show OK in Vertical version")

        // 2. Unmarked clip B -> refused naming clip B once even with multiple times.
        resp = await handler.handle(AssistantRequest(id: "2", tool: "video_look", arguments: ["times": .array([.double(2.1), .double(2.2)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        let msgB = try XCTUnwrap(resp.error?.message)
        XCTAssertTrue(msgB.contains("secret_clip_B.mov"))
        XCTAssertEqual(msgB.components(separatedBy: "secret_clip_B.mov").count - 1, 1, "Unmarked clip must be named only once")

        // 3. Transition between marked A and unmarked B -> refused naming B.
        resp = await handler.handle(AssistantRequest(id: "3", tool: "video_look", arguments: ["times": .array([.double(1.7)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("secret_clip_B.mov") == true)

        // 4. Mark B, leave overlay unmarked -> time 2.8 (where overlay shows) refused naming overlay.
        try markClip(vm, vm.project.clips[1])
        resp = await handler.handle(AssistantRequest(id: "4", tool: "video_look", arguments: ["times": .array([.double(2.8)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("secret_overlay.png") == true)

        // 5. Version check: A is marked in Main, NOT in Vertical -> Vertical refused.
        resp = await handler.handle(AssistantRequest(id: "5", tool: "video_look", arguments: [
            "version": .string(vertical.id.uuidString),
            "times": .array([.double(0.5)]),
        ]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("secret_clip_A.mov") == true)

        // 6. Success in Main for marked clip A (single frame at size 600, verifying JPEG size, sRGB, zero metadata, no filename, and cover pixels!).
        resp = await handler.handle(AssistantRequest(id: "6", tool: "video_look", arguments: [
            "times": .array([.double(0.5)]),
            "size": .int(600),
        ]))
        XCTAssertNil(resp.error, "video_look should succeed: \(String(describing: resp.error))")
        let imgPayload = try XCTUnwrap(resp.image)
        XCTAssertEqual(imgPayload.mimeType, "image/jpeg")
        let resultObj = try XCTUnwrap(resp.result?.objectValue)
        let sizeArr = try XCTUnwrap(resultObj["size"]?.arrayValue)
        let outW = try XCTUnwrap(sizeArr[0].intValue)
        let outH = try XCTUnwrap(sizeArr[1].intValue)
        XCTAssertLessThanOrEqual(max(outW, outH), 600)
        XCTAssertGreaterThanOrEqual(max(outW, outH), 590)

        let jpegData = try XCTUnwrap(Data(base64Encoded: imgPayload.data))
        // Must contain NO file names anywhere in raw bytes.
        XCTAssertNil(jpegData.range(of: Data("secret_clip_A".utf8)), "JPEG must not contain file names")
        // Verify sRGB and NO EXIF/TIFF/GPS/IPTC/XMP metadata.
        let src = try XCTUnwrap(CGImageSourceCreateWithData(jpegData as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])
        XCTAssertEqual((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, outW)
        XCTAssertEqual((props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, outH)
        XCTAssertEqual(props[kCGImagePropertyColorModel] as? String, kCGImagePropertyColorModelRGB as String)
        XCTAssertNil(props[kCGImagePropertyExifDictionary], "JPEG must have no EXIF metadata")
        XCTAssertNil(props[kCGImagePropertyTIFFDictionary], "JPEG must have no TIFF metadata")
        XCTAssertNil(props[kCGImagePropertyGPSDictionary], "JPEG must have no GPS metadata")
        XCTAssertNil(props[kCGImagePropertyIPTCDictionary], "JPEG must have no IPTC metadata")
        if let meta = CGImageSourceCopyMetadataAtIndex(src, 0, nil) {
            let tags = (CGImageMetadataCopyTags(meta) as? [Any]) ?? []
            XCTAssertTrue(tags.isEmpty, "JPEG must have zero XMP/EXIF metadata tags, got: \(tags)")
        }
        // Also verify raw JPEG header segments contain zero APP1 (EXIF/XMP), APP13 (IPTC), or COM markers.
        do {
            let b = [UInt8](jpegData)
            var idx = 2
            while idx + 1 < b.count && b[idx] == 0xFF {
                let m = b[idx + 1]
                if m == 0xDA || m == 0xD9 { break }
                XCTAssertFalse([0xE1, 0xED, 0xFE].contains(m), "Unexpected metadata marker 0xFF\(String(m, radix: 16)) in JPEG")
                guard idx + 3 < b.count else { break }
                let segLen = (Int(b[idx + 2]) << 8) | Int(b[idx + 3])
                idx += 2 + segLen
            }
        }

        // Measure pixels right over the 24x24 bright-green center square: covered blur averages surrounding red into it!
        // Note: in a single-frame contact sheet, the frame sits above the 22px label strip, so frame vertical center is ~0.465.
        let centerRect = CGRect(x: 0.48, y: 0.44, width: 0.04, height: 0.05)
        let coveredCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let coveredCenter = averageRGB(in: coveredCG, normRect: centerRect)
        // Render uncovered clip A at the same time & compose the same sheet for direct apples-to-apples pixel comparison.
        var uncoveredProj = vm.project
        uncoveredProj.clips[0].covers = []
        let uncoveredFrame = try await VideoEditorModel.renderFrame(project: uncoveredProj, material: vm.material, at: 0.5, maxLongSide: 600)
        let uncoveredSheet = try AssistantLookSheet.compose(frames: [uncoveredFrame], times: [0.5], targetLongSide: 600)
        let uncovSrc = try XCTUnwrap(CGImageSourceCreateWithData(uncoveredSheet.jpegData as CFData, nil))
        let uncoveredCG = try XCTUnwrap(CGImageSourceCreateImageAtIndex(uncovSrc, 0, nil))
        let uncoveredCenter = averageRGB(in: uncoveredCG, normRect: centerRect)
        // Uncovered centre is pure bright green (G >> R); covered blur averages surrounding red into the centre (R rises, G drops).
        let diff = abs(coveredCenter.r - uncoveredCenter.r) + abs(coveredCenter.g - uncoveredCenter.g)
        XCTAssertGreaterThan(diff, 40.0, "Covered centre pixels (\(coveredCenter)) must differ clearly from uncovered source (\(uncoveredCenter))")

        // 7. `clip` + `count` mode succeeds for marked clip A (and returns 4 evenly spaced times).
        resp = await handler.handle(AssistantRequest(id: "7", tool: "video_look", arguments: [
            "clip": .string(cA.id.uuidString),
            "count": .int(4),
            "size": .int(500),
        ]))
        XCTAssertNil(resp.error)
        XCTAssertEqual(resp.result?.objectValue?["times"]?.arrayValue?.count, 4)
        XCTAssertNotNil(resp.image)

        // 8. Mark overlay and verify time 2.8 now succeeds and lists both B and overlay.
        try markClip(vm, vm.project.overlays[0].clip, in: nil, isOverlay: true)
        resp = await handler.handle(AssistantRequest(id: "8", tool: "video_look", arguments: ["times": .array([.double(2.8)])]))
        XCTAssertNil(resp.error)
        let clipList = try XCTUnwrap(resp.result?.objectValue?["clips"]?.arrayValue)
        XCTAssertEqual(clipList.count, 2)

        // 9. Mark clip A in Vertical version and verify Vertical version succeeds.
        try markClip(vm, vm.project.applied(vertical.id).clips[0], in: vertical.id)
        resp = await handler.handle(AssistantRequest(id: "9", tool: "video_look", arguments: [
            "version": .string(vertical.id.uuidString),
            "times": .array([.double(0.5)]),
            "size": .int(500),
        ]))
        XCTAssertNil(resp.error)
        XCTAssertEqual(resp.result?.objectValue?["version"], .string(vertical.id.uuidString))

        // 10. coversShown == false -> refused (even with a forged check matching coversShown: false).
        vm.edit { $0.coversShown = false }
        try markClip(vm, vm.project.clips[0]) // forged check with coversShown == false
        resp = await handler.handle(AssistantRequest(id: "10", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("Covers are switched off") == true)
        vm.edit { $0.coversShown = true }

        // 11. Auto Cover with Detection == 0 -> refused (even with a forged check).
        vm.edit { $0.autoCover = VideoAutoCover(search: .intimate, look: .automatic(.blur), bareOnly: false, detection: 0) }
        try markClip(vm, vm.project.clips[0])
        resp = await handler.handle(AssistantRequest(id: "11", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("0%") == true)

        // 12. Auto Cover with unsearched clip -> refuses AT ONCE without waiting.
        vm.edit {
            $0.autoCover = VideoAutoCover(search: .intimate, look: .automatic(.blur), bareOnly: false, detection: 70)
            $0.clips[0].searched = nil
        }
        try markClip(vm, vm.project.clips[0])
        let tStart = Date()
        resp = await handler.handle(AssistantRequest(id: "12", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertLessThan(Date().timeIntervalSince(tStart), 2.0, "Must refuse at once instead of waiting for Auto Cover")
        XCTAssertEqual(resp.error?.code, .unavailable)
        XCTAssertTrue(resp.error?.message.contains("still looking through") == true)

        // 13. Auto Cover failed (`coverTrouble`) -> refused.
        vm.edit { $0.clips[0].searched = VideoCoverSearch(parts: [.chest, .groin], from: 0, to: 10, bareOnly: false, detection: 70) }
        vm.coverTrouble[clipAURL.path] = "Vision error"
        try markClip(vm, vm.project.clips[0])
        resp = await handler.handle(AssistantRequest(id: "13", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .unavailable)
        XCTAssertTrue(resp.error?.message.contains("Auto Cover failed") == true)
        vm.coverTrouble = [:]
        vm.edit { $0.autoCover = nil }

        // 14. Crowded covers (> 16 simultaneous covers) -> refused.
        vm.edit { p in
            p.clips[0].covers = (0..<17).map { i in
                VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: Double(i) * 0.05, y: 0.5, w: 0.04, h: 0.04)]))
            }
        }
        try markClip(vm, vm.project.clips[0])
        resp = await handler.handle(AssistantRequest(id: "14", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("more than 16 covers") == true)
        vm.edit { $0.clips[0].covers = [cover] }

        // 15. Missing file on disk -> refused naming the clip.
        try markClip(vm, vm.project.clips[0])
        try FileManager.default.removeItem(at: clipAURL)
        resp = await handler.handle(AssistantRequest(id: "15", tool: "video_look", arguments: ["times": .array([.double(0.5)])]))
        XCTAssertEqual(resp.error?.code, .unavailable)
        XCTAssertTrue(resp.error?.message.contains("secret_clip_A.mov") == true)
    }

    // MARK: - 5. Concurrent Events While Rendering (Edit, File Change, Stop, Setting, Take Back, Timeout, Export)

    @MainActor
    func testEventsDuringVideoLookRender() async throws {
        let clipURL = try await makeClip(named: "render_race.mov", width: 640, height: 360, seconds: 4.0, rgb: (180, 90, 50))
        let (vm, host, handler) = makeHarness()
        var p = VideoProject()
        p.width = 640
        p.height = 360
        p.fps = 30
        var c = VideoClip(path: clipURL.path, sourceDuration: 4.0)
        // Temporal denoise makes 12 frames take a few hundred ms so mid-render events reliably land during render.
        c.denoise.mode = .manual
        c.denoise.luma = 0.5
        c.denoise.color = 0.5
        c.denoise.temporal = 0.5
        p.clips = [c]
        vm.use(p, url: nil, dirty: false)
        _ = await vm.openAll()
        try markClip(vm, vm.project.clips[0])

        let twelveTimes: [AssistantJSON] = (0..<12).map { .double(0.2 + Double($0) * 0.3) }

        func runLookWithMidRenderAction(delayMs: UInt64 = 0, _ action: @escaping @MainActor () throws -> Void) async throws -> AssistantResponse {
            let task = Task { @MainActor in
                await handler.handle(AssistantRequest(id: UUID().uuidString, tool: "video_look", arguments: [
                    "times": .array(twelveTimes),
                    "size": .int(1568),
                ]))
            }
            // Wait until handleLook has registered its status line ("Claude: looking at 12 frames") and started off-main work.
            let deadline = Date().addingTimeInterval(3.0)
            while vm.assistantStatus == nil && Date() < deadline {
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            XCTAssertEqual(vm.assistantStatus, .working("Claude: looking at 12 frames"))
            if delayMs > 0 {
                try await Task.sleep(nanoseconds: delayMs * 1_000_000)
            }
            try action()
            return await task.value
        }

        // A. Edit on live project during render: rendered from immutable snapshot, still succeeds safely!
        let editResp = try await runLookWithMidRenderAction {
            vm.edit { $0.clips[0].grade.exposureEv = 2.0 }
        }
        XCTAssertNil(editResp.error, "Live edit during render should not break immutable snapshot render: \(String(describing: editResp.error))")
        XCTAssertNotNil(editResp.image)

        // B. Stop pressed during render -> cancelled/refused, NO image sent.
        let stopResp = try await runLookWithMidRenderAction {
            host.activity.stop()
        }
        XCTAssertNotNil(stopResp.error)
        XCTAssertNil(stopResp.image)
        host.activity.allowAgain()

        // C. Pictures switched to Never during render -> refused, NO image sent.
        let settingResp = try await runLookWithMidRenderAction {
            host.picturesAllowed = false
        }
        XCTAssertEqual(settingResp.error?.code, .not_allowed)
        XCTAssertNil(settingResp.image)
        host.picturesAllowed = true

        // D. Take Back during render -> refused, NO image sent.
        let takeBackResp = try await runLookWithMidRenderAction {
            vm.revokeClaudeChecks(for: vm.project.clips[0], in: nil)
        }
        XCTAssertEqual(takeBackResp.error?.code, .not_allowed)
        XCTAssertNil(takeBackResp.image)
        try markClip(vm, vm.project.clips[0])

        // E. File modified on disk during render -> refused as stale (post-render stamp mismatch), NO image sent.
        let fileChangedResp = try await runLookWithMidRenderAction(delayMs: 50) {
            try self.bumpModNanos(at: clipURL.path, addNanos: 500_000)
        }
        XCTAssertEqual(fileChangedResp.error?.code, .stale)
        XCTAssertNil(fileChangedResp.image)
        // Re-mark with the new mtime for subsequent checks.
        try markClip(vm, vm.project.clips[0])

        // F. Timeout produces a clear failure message and no image.
        let fastTimeoutHandler = AssistantHandler(host: host, lookTimeoutSeconds: 0.05)
        let timeoutResp = await fastTimeoutHandler.handle(AssistantRequest(id: "to", tool: "video_look", arguments: [
            "times": .array(twelveTimes),
            "size": .int(1568),
        ]))
        XCTAssertEqual(timeoutResp.error?.code, .failed)
        XCTAssertTrue(timeoutResp.error?.message.contains("45 seconds") == true)
        XCTAssertNil(timeoutResp.image)

        // G. Client disconnects mid-render over real Unix socket -> render work is cancelled and status clears.
        let sockDir = tempDir.appendingPathComponent("sock", isDirectory: true)
        let server = AssistantServer(directory: sockDir, pid: getpid(), handler: { req in
            await handler.handle(req)
        })
        try server.start()
        defer { server.stop() }
        let sockPath = server.socketURL.path

        let clientFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(clientFD, 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: 104) { buf in
                _ = strlcpy(buf, sockPath, 104)
            }
        }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(clientFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(connected, 0)
        let reqData = try AssistantWire.encodeLine(AssistantRequest(id: "disc", tool: "video_look", arguments: [
            "times": .array(twelveTimes),
            "size": .int(1568),
        ]))
        reqData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = Darwin.write(clientFD, base, raw.count)
        }
        // Wait for render to start, then hang up immediately.
        let startDeadline = Date().addingTimeInterval(3.0)
        while vm.assistantStatus == nil && Date() < startDeadline {
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertEqual(vm.assistantStatus, .working("Claude: looking at 12 frames"))
        Darwin.close(clientFD)
        // Server should notice peer hangup, cancel the in-flight task, and clear assistantStatus promptly.
        let clearDeadline = Date().addingTimeInterval(3.0)
        while vm.assistantStatus != nil && Date() < clearDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(vm.assistantStatus, "Peer disconnect should cancel in-flight video_look and clear status")
    }

    // MARK: - 6. Helper Conversion, No Other Tool Returns an Image, No Tool Reaches `checked`

    @MainActor
    func testHelperConversionAndToolIsolation() async throws {
        // 1. Helper format for video_look returns image + text WITHOUT base64 in text.
        let fakeB64 = Data("fake-jpeg-bytes".utf8).base64EncodedString()
        let lookResp = AssistantResponse(
            id: "1",
            result: .object(["revision": .int(3), "size": .array([.int(600), .int(400)]), "times": .array([.double(0.5)])]),
            image: AssistantImagePayload(mimeType: "image/jpeg", data: fakeB64)
        )
        let formattedLook = AssistantMCPFormat.format(tool: "video_look", response: lookResp)
        XCTAssertFalse(formattedLook.isError)
        XCTAssertEqual(formattedLook.image?.mimeType, "image/jpeg")
        XCTAssertEqual(formattedLook.image?.data, fakeB64)
        XCTAssertFalse(formattedLook.text.contains(fakeB64), "Text payload must NEVER hold base64 image data")
        XCTAssertTrue(formattedLook.text.contains("\"revision\":3"))

        // 2. NO other tool (beyond video_look and photo_look) can ever carry an image through the helper even if a rogue response attaches one.
        for spec in AssistantCatalog.tools where !AssistantMCPFormat.imageToolNames.contains(spec.name) {
            let rogue = AssistantResponse(
                id: "r-\(spec.name)",
                result: .object(["ok": .bool(true)]),
                image: AssistantImagePayload(mimeType: "image/jpeg", data: fakeB64)
            )
            let formatted = AssistantMCPFormat.format(tool: spec.name, response: rogue)
            XCTAssertNil(formatted.image, "Tool \(spec.name) must NEVER emit an image")
            XCTAssertFalse(formatted.text.contains(fakeB64))
        }

        // 3. No `video_edit` operation can set, extend, copy or remove `project.checked`.
        let clipURL = try await makeClip(named: "iso.mov", seconds: 3.0)
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        let c1 = VideoClip(path: clipURL.path, sourceDuration: 3.0)
        p.clips = [c1]
        vm.use(p, url: nil, dirty: false)
        try markClip(vm, vm.project.clips[0])
        let checksBefore = vm.project.checked
        XCTAssertEqual(checksBefore.count, 1)

        // Attempt a batch of valid edits (grade, title, marker, speed, trim shorter, split, version) -> `checked` stays identical!
        let editResp = await handler.handle(AssistantRequest(id: "e1", tool: "video_edit", arguments: [
            "expected_revision": .int(vm.revision),
            "label": .string("test edits"),
            "operations": .array([
                .object(["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "exposure_ev": .double(0.5)]),
                .object(["op": .string("speed"), "clip": .string(c1.id.uuidString), "speed": .double(1.5)]),
                .object(["op": .string("title"), "text": .string("Hi"), "style": .string("plain"), "start": .double(0), "seconds": .double(1)]),
                .object(["op": .string("marker"), "at": .double(0.5), "name": .string("M")]),
                .object(["op": .string("version"), "name": .string("Vert"), "width": .int(180), "height": .int(320)]),
                .object(["op": .string("split"), "clip": .string(c1.id.uuidString), "at": .double(1.5)]),
            ]),
        ]))
        XCTAssertNil(editResp.error)
        XCTAssertEqual(vm.project.checked, checksBefore, "video_edit must never alter project.checked")

        // Unknown operation targeting `checked` is refused.
        let badOp = await handler.handle(AssistantRequest(id: "e2", tool: "video_edit", arguments: [
            "expected_revision": .int(vm.revision),
            "label": .string("try checked"),
            "operations": .array([
                .object(["op": .string("checked"), "clip": .string(c1.id.uuidString)]),
            ]),
        ]))
        XCTAssertEqual(badOp.error?.code, .invalid)
        XCTAssertEqual(vm.project.checked, checksBefore)

        // Direct `AssistantEdits.verifyCovers` rejects any mutation to `checked`.
        var mutated = vm.project
        mutated.checked = []
        XCTAssertThrowsError(try AssistantEdits.verifyCovers(before: vm.project, after: mutated, lineage: [:], opIndex: 0))
    }

    // MARK: - 7. Client Export Lists Unmarked Clips (Result + App Row) & Works While Exporting

    @MainActor
    func testClientExportListsUnmarkedClipsAndVideoLookWorksWhileExporting() async throws {
        let clip1URL = try await makeClip(named: "exp_ok.mov", seconds: 1.5, rgb: (60, 180, 60))
        let clip2URL = try await makeClip(named: "exp_unmarked.mov", seconds: 1.5, rgb: (180, 60, 60))
        let outDir = tempDir.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let (vm, host, handler) = makeHarness()
        if case .queued(let req) = host.approvals.requestApproval(for: outDir.path) {
            host.approvals.answer(id: req.id, allow: true)
        }
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        let c1 = VideoClip(path: clip1URL.path, sourceDuration: 1.5)
        let c2 = VideoClip(path: clip2URL.path, sourceDuration: 1.5)
        p.clips = [c1, c2]
        vm.use(p, url: nil, dirty: false)
        _ = await vm.openAll()
        // Mark ONLY clip 1; clip 2 stays unmarked.
        try markClip(vm, vm.project.clips[0])

        let expStart = await handler.handle(AssistantRequest(id: "ex1", tool: "video_export", arguments: [
            "folder": .string(outDir.path),
            "name": .string("trial_out"),
            "settings": .object(["codec": .string("h264"), "quality": .double(0.7)]),
        ]))
        XCTAssertNil(expStart.error, "Export failed to start: \(String(describing: expStart.error))")
        let jobID = try XCTUnwrap(expStart.result?.objectValue?["job"]?.stringValue)

        // While export is running, `video_look` on marked clip 1 still works!
        let lookDuringExport = await handler.handle(AssistantRequest(id: "lk-exp", tool: "video_look", arguments: [
            "times": .array([.double(0.5)]),
            "size": .int(480),
        ]))
        XCTAssertNil(lookDuringExport.error, "video_look must work while an export runs: \(String(describing: lookDuringExport.error))")
        XCTAssertNotNil(lookDuringExport.image)

        // Wait for export to finish and verify unmarked clips list in both result and app's VideoExportJob row.
        let waited = await handler.handle(AssistantRequest(id: "ex-wait", tool: "rawboy_jobs", arguments: [
            "action": .string("wait"),
            "job": .string(jobID),
            "seconds": .double(30),
        ]))
        XCTAssertNil(waited.error)
        let snapObj = try XCTUnwrap(waited.result?.objectValue)
        XCTAssertEqual(snapObj["state"], .string("done"))
        let resObj = try XCTUnwrap(snapObj["result"]?.objectValue)
        XCTAssertEqual(resObj["unmarked_clips_count"], .int(1))
        let unmarkedArr = try XCTUnwrap(resObj["unmarked_clips"]?.arrayValue)
        XCTAssertEqual(unmarkedArr.count, 1)
        XCTAssertEqual(unmarkedArr[0].objectValue?["name"], .string("exp_unmarked.mov"))
        XCTAssertEqual(unmarkedArr[0].objectValue?["clip"], .string(c2.id.uuidString))

        // App's export row also records the unmarked clip list.
        let appJob = try XCTUnwrap(vm.jobs.first(where: { $0.assistantJobID == jobID }))
        XCTAssertEqual(appJob.unmarkedForClaudeCount, 1)
        XCTAssertEqual(appJob.unmarkedForClaude, ["exp_unmarked.mov"])
    }

    // MARK: - 8. Solo Check Sheet Session & Mark Every Clip

    @MainActor
    func testCheckSheetSessionAndMarkAll() async throws {
        let clipURL = try await makeClip(named: "check_vid.mov", width: 320, height: 180, seconds: 1.0, rgb: (90, 120, 200))
        let photoURL = try makePhoto(named: "check_pic.png", width: 200, height: 200, rgb: (120, 200, 90))
        let (vm, _, _) = makeHarness()
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        let c1 = VideoClip(path: clipURL.path, sourceDuration: 1.0)
        // Another length than the clip beside it, or the editor finds that one in its place.
        let cMissing = VideoClip(path: tempDir.appendingPathComponent("missing.mov").path, sourceDuration: 7.0)
        p.clips = [c1, cMissing]
        let ov = VideoOverlay(start: 0.2, clip: VideoClip(photo: photoURL.path, seconds: 0.6))
        p.overlays = [ov]
        let vertical = p.addVersion(name: "Vertical", width: 180, height: 320)
        vm.use(p, url: nil, dirty: false)
        _ = await vm.openAll()

        // 1. Photo overlay Check session: becomes ready once shown, marks OK without disturbing main editor state.
        vm.selected = c1.id
        vm.versionID = nil
        let photoTarget = VideoClaudeCheckTarget(clipID: ov.clip.id, isOverlay: true, versionID: nil)
        let photoSession = VideoClaudeCheckSession()
        photoSession.start(model: vm, target: photoTarget)
        let photoDeadline = Date().addingTimeInterval(5.0)
        while !photoSession.photoShown && Date() < photoDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(photoSession.phase, .photo)
        XCTAssertTrue(photoSession.canApprove, "Photo check session should allow OK once shown")
        let approved = await photoSession.approve(model: vm)
        XCTAssertTrue(approved)
        XCTAssertTrue(vm.isClipOKForClaude(ov.clip, in: nil, isOverlay: true))
        XCTAssertEqual(vm.selected, c1.id, "Check sheet must not alter editor selection")
        XCTAssertNil(vm.versionID, "Check sheet must not alter active version")

        // 2. Video clip Check session with an unsure cover stretch: starts in .doubt(0), not approvable immediately, detects edit while open.
        let unsureTrack = VideoTrack(points: [
            VideoTrackPoint(t: 0.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2, sure: 1.0),
            VideoTrackPoint(t: 0.2, x: 0.5, y: 0.5, w: 0.2, h: 0.2, sure: 0.2),
            VideoTrackPoint(t: 0.6, x: 0.5, y: 0.5, w: 0.2, h: 0.2, sure: 1.0),
            VideoTrackPoint(t: 1.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2, sure: 1.0),
        ])
        vm.edit { $0.clips[0].covers = [VideoCover(kind: .blur, track: unsureTrack)] }
        let vidTarget = VideoClaudeCheckTarget(clipID: c1.id, isOverlay: false, versionID: nil)
        let vidSession = VideoClaudeCheckSession()
        vidSession.start(model: vm, target: vidTarget)
        let vidDeadline = Date().addingTimeInterval(5.0)
        while vidSession.phase == .loading && Date() < vidDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(vidSession.canApprove, "Video check session must require watching unsure stretches + whole clip")
        XCTAssertEqual(vidSession.phase, .doubt(0), "Expected unsure stretch first when clip has coverDoubts")
        // Mutating a meaningful field while the sheet is open flags changedMessage and prevents approval.
        vm.edit { $0.clips[0].turns = 1 }
        vidSession.checkForProjectChange(model: vm)
        XCTAssertNotNil(vidSession.changedMessage, "Editing the clip while Check sheet is open must flag changedMessage")
        XCTAssertFalse(vidSession.canApprove)
        let rejected = await vidSession.approve(model: vm)
        XCTAssertFalse(rejected)
        vidSession.stop()
        vm.edit {
            $0.clips[0].turns = 0
            $0.clips[0].covers = []
        }

        // 3. Mark Every Clip… counts eligible clips, lists skipped missing file, and marks ONLY the current version.
        vm.prepareMarkAllClaudeChecks()
        let promptDeadline = Date().addingTimeInterval(3.0)
        while vm.claudeMarkAllPrompt == nil && Date() < promptDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let prompt = try XCTUnwrap(vm.claudeMarkAllPrompt)
        XCTAssertEqual(prompt.uncheckedCount, 1, "Only c1 is unchecked and eligible (overlay already OK, cMissing skipped)")
        XCTAssertEqual(prompt.skipped.count, 1)
        XCTAssertEqual(prompt.skipped.first?.name, "missing.mov")
        // Changed behind the question (as Claude could): not what was asked about, so not marked.
        vm.edit { $0.clips[0].turns = 1 }
        vm.confirmMarkAllClaudeChecks(prompt)
        let refusedDeadline = Date().addingTimeInterval(3.0)
        while vm.message == nil && Date() < refusedDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.message?.contains("check_vid.mov") == true)
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        vm.message = nil
        vm.edit { $0.clips[0].turns = 0 }
        vm.confirmMarkAllClaudeChecks(prompt)
        let markDeadline = Date().addingTimeInterval(3.0)
        while !vm.isClipOKForClaude(vm.project.clips[0], in: nil) && Date() < markDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.applied(vertical.id).clips[0], in: vertical.id),
                       "Mark Every Clip must not mark clips in other versions")
    }

    /** A file replaced while the project is open: the picture sent is the one the new mark was given for, not one from memory. */
    @MainActor
    func testReplacedFilesAreReadAgain() async throws {
        let clipURL = try await makeClip(named: "swap.mov", seconds: 1.0, rgb: (220, 40, 40))
        let photoURL = try makePhoto(named: "swap.png", rgb: (220, 40, 40))
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        p.clips = [VideoClip(path: clipURL.path, sourceDuration: 1.0), VideoClip(photo: photoURL.path, seconds: 1.0)]
        vm.use(p, url: nil, dirty: false)
        _ = await vm.openAll()

        func colour(at t: Double) async throws -> (r: Double, g: Double, b: Double) {
            let resp = await handler.handle(AssistantRequest(id: "c", tool: "video_look", arguments: ["times": .array([.double(t)]), "size": .int(500)]))
            XCTAssertNil(resp.error)
            let data = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(resp.image).data))
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            return averageRGB(in: try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)), normRect: CGRect(x: 0.4, y: 0.4, width: 0.1, height: 0.1))
        }
        for clip in vm.project.clips { try markClip(vm, clip) }
        for t in [0.5, 1.5] {
            let before = try await colour(at: t)
            XCTAssertGreaterThan(before.r, before.b + 60)
        }

        let newClip = try await makeClip(named: "new.mov", seconds: 1.0, rgb: (40, 40, 220))
        let newPhoto = try makePhoto(named: "new.png", rgb: (40, 40, 220))
        XCTAssertEqual(rename(newClip.path, clipURL.path), 0)
        XCTAssertEqual(rename(newPhoto.path, photoURL.path), 0)
        for t in [0.5, 1.5] {
            let resp = await handler.handle(AssistantRequest(id: "o", tool: "video_look", arguments: ["times": .array([.double(t)])]))
            XCTAssertEqual(resp.error?.code, .not_allowed, "The mark was for the file that is gone")
            XCTAssertNil(resp.image)
        }
        for clip in vm.project.clips { try markClip(vm, clip) }
        for t in [0.5, 1.5] {
            let after = try await colour(at: t)
            XCTAssertGreaterThan(after.b, after.r + 60, "The new file has to be shown at \(t) s")
        }
    }

    /** Take Back clears every mark of the footage, so Undo can't bring back a state with an older mark of its own. */
    @MainActor
    func testTakeBackReachesOlderMarksOfTheSameFootage() async throws {
        let clipURL = try await makeClip(named: "take.mov", seconds: 2.0)
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = VideoProject()
        p.clips = [VideoClip(path: clipURL.path, sourceDuration: 2.0)]
        vm.use(p, url: nil, dirty: false)
        try markClip(vm, vm.project.clips[0])
        vm.edit { $0.clips[0].crop.zoom = 1.5 }
        try markClip(vm, vm.project.clips[0])
        vm.revokeClaudeChecks(for: vm.project.clips[0], in: nil)
        vm.undo()
        XCTAssertEqual(vm.project.clips[0].crop.zoom, 1)
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))

        // The other half of a split keeps its own mark.
        vm.edit { _ = $0.split(0, within: 1.0) }
        for clip in vm.project.clips { try markClip(vm, clip) }
        vm.revokeClaudeChecks(for: vm.project.clips[0], in: nil)
        XCTAssertFalse(vm.isClipOKForClaude(vm.project.clips[0], in: nil))
        XCTAssertTrue(vm.isClipOKForClaude(vm.project.clips[1], in: nil))

        // Movement not known yet: nothing is sent.
        vm.edit { $0.clips[1].stabilise = true }
        vm.material.steady = [:]
        try markClip(vm, vm.project.clips[1])
        let resp = await handler.handle(AssistantRequest(id: "s", tool: "video_look", arguments: ["times": .array([.double(1.5)])]))
        XCTAssertNil(resp.image)
        XCTAssertEqual(resp.error?.code, .unavailable)
    }

    // MARK: - Helper: Average RGB measurement

    private func averageRGB(in image: CGImage, normRect: CGRect) -> (r: Double, g: Double, b: Double) {
        let w = image.width, h = image.height
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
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
}
