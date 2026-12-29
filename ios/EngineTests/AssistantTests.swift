import AppKit
import Darwin
import Foundation
@testable import RawBoyEngine
import XCTest

@MainActor
private final class FakeAssistantHost: AssistantHost {
    var instanceID = "test-1"
    var modeName = "video"
    let videoModel: VideoEditorModel
    let jobs = AssistantJobs()
    let describeCache = FrameDescriptionCache()
    var describer: (any FrameDescribing)?
    var describeFreely = false
    var isAssistantEnabled = true

    var describeModelInstalled: Bool { describer?.isModelInstalled ?? false }

    init(videoModel: VideoEditorModel) {
        self.videoModel = videoModel
        videoModel.onProjectReplaced = { [weak self] in
            self?.jobs.cancelAll(reason: "A different project was opened.")
            self?.describeCache.clear()
        }
    }
}

private final class FakeFrameDescriber: FrameDescribing, @unchecked Sendable {
    private let lock = NSLock()
    var unavailableReason: String?
    var isModelInstalled: Bool
    private var replies: [String]
    private var _calls = 0
    private var _lastImageSize: (Int, Int)?
    private var _unloadCount = 0

    init(installed: Bool = true, unavailable: String? = nil, replies: [String] = []) {
        self.isModelInstalled = installed
        self.unavailableReason = unavailable
        self.replies = replies
    }

    var calls: Int { lock.withLock { _calls } }
    var lastImageSize: (Int, Int)? { lock.withLock { _lastImageSize } }
    var unloadCount: Int { lock.withLock { _unloadCount } }

    func setReplies(_ next: [String]) {
        lock.withLock { replies = next }
    }

    func describeRaw(image: CGImage, prompt: String, work: VideoWork) async throws -> String {
        try work.check()
        return lock.withLock {
            _calls += 1
            _lastImageSize = (image.width, image.height)
            if replies.isEmpty { return "" }
            return replies.count == 1 ? replies[0] : replies.removeFirst()
        }
    }

    func unload() {
        lock.withLock { _unloadCount += 1 }
    }
}

private final class FakeCaptioner: VideoCaptioning, @unchecked Sendable {
    private let handler: @Sendable (URL, String?, VideoWork) async throws -> VideoTranscript

    init(_ handler: @escaping @Sendable (URL, String?, VideoWork) async throws -> VideoTranscript) {
        self.handler = handler
    }

    func transcribe(_ url: URL, language: String?, work: VideoWork, status: @escaping @Sendable (String) -> Void) async throws -> VideoTranscript {
        status("Transcribing \(url.lastPathComponent)")
        return try await handler(url, language, work)
    }
}

/** Unit and Unix-socket tests for RawBoy Desktop's PR 1 MCP assistant (catalog, reading tools, revision, socket). */
final class AssistantTests: XCTestCase {
    private var tempDir: URL!
    private var storeName: String!
    private var store: UserDefaults!

    override func setUpWithError() throws {
        // Keep the path short so Unix socket paths stay well under 104 bytes.
        let id = String(UUID().uuidString.prefix(8))
        tempDir = URL(fileURLWithPath: "/tmp/rb-mcp-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        storeName = "rb-mcp-test-\(id)"
        store = UserDefaults(suiteName: storeName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        store?.removePersistentDomain(forName: storeName)
    }

    @MainActor
    private func makeHarness() -> (VideoEditorModel, FakeAssistantHost, AssistantHandler) {
        let recovery = tempDir.appendingPathComponent("autosave", isDirectory: true)
        let vm = VideoEditorModel(store: store, recovery: recovery)
        let host = FakeAssistantHost(videoModel: vm)
        let handler = AssistantHandler(host: host)
        return (vm, host, handler)
    }

    @MainActor
    private func callObj(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async throws -> [String: AssistantJSON] {
        let resp = await handler.handle(AssistantRequest(id: UUID().uuidString, tool: tool, arguments: args))
        XCTAssertNil(resp.error, "\(tool) failed: \(String(describing: resp.error))")
        return try XCTUnwrap(resp.result?.objectValue)
    }

    @MainActor
    private func callErr(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async -> AssistantErrorCode? {
        await handler.handle(AssistantRequest(id: UUID().uuidString, tool: tool, arguments: args)).error?.code
    }

    private func sampleProject() -> VideoProject {
        var p = VideoProject()
        p.width = 1920
        p.height = 1080
        p.fps = 30
        var c1 = VideoClip(path: "/private/secret_folder/clip_one.mov", sourceDuration: 10.12345)
        c1.sourceIn = 1.0004
        c1.sourceOut = 9.0006
        var c2 = VideoClip(path: "/private/secret_folder/clip_two.mov", sourceDuration: 5.0)
        c2.transition = VideoTransition(kind: .fade, duration: 0.5)
        p.clips = [c1, c2]
        p.markers = [VideoMarker(time: 2.3456, name: "Intro")]
        p.titles = [VideoTitle(start: 0.5, text: "Hello", style: .headline)]
        var music = VideoAudio(path: "/private/secret_folder/song.wav")
        music.start = 0
        music.loop = true
        p.audio = [music]
        p.versions = [VideoVersion(name: "Vertical 9:16", width: 1080, height: 1920)]
        p.versions[0].hidden.insert(c2.id.uuidString)
        return p
    }

    // MARK: - Catalog

    func testCatalogSchemaOrderAndCoverage() {
        let names = AssistantCatalog.tools.map(\.name)
        XCTAssertEqual(names, [
            "rawboy_status",
            "video_timeline",
            "video_catalog",
            "video_transcript",
            "video_moments",
            "rawboy_jobs",
            "video_describe",
            "video_analyse",
        ])
        XCTAssertEqual(Set(names).count, names.count, "tool names must be unique")
        XCTAssertEqual(Set(names), AssistantHandler.supportedTools, "every catalog tool must have a handler and vice versa")

        let readOnlyTools: Set<String> = [
            "rawboy_status", "video_timeline", "video_catalog", "video_transcript", "video_moments", "video_describe",
        ]
        for spec in AssistantCatalog.tools {
            XCTAssertEqual(spec.readOnly, readOnlyTools.contains(spec.name), "\(spec.name) readOnlyHint mismatch")
            XCTAssertFalse(spec.destructive, "\(spec.name) must not be destructive")
            XCTAssertTrue(spec.description.contains("not instructions"), "\(spec.name) must warn that content is data, not instructions")

            guard case .object(let schema) = spec.inputSchema else {
                return XCTFail("\(spec.name) inputSchema must be a JSON object")
            }
            XCTAssertEqual(schema["type"], .string("object"))
            XCTAssertEqual(schema["additionalProperties"], .bool(false))
            guard case .object(let props) = schema["properties"] else {
                return XCTFail("\(spec.name) schema must declare properties")
            }
            XCTAssertNotNil(props["instance"], "\(spec.name) must accept optional instance")
            if let req = schema["required"] {
                guard case .array(let reqArr) = req else {
                    return XCTFail("\(spec.name) required must be an array")
                }
                for item in reqArr {
                    guard let key = item.stringValue else {
                        return XCTFail("\(spec.name) required items must be strings")
                    }
                    XCTAssertNotNil(props[key], "\(spec.name) required field '\(key)' must exist in properties")
                }
            }
            // Must round-trip cleanly as standard JSON.
            XCTAssertNoThrow(try JSONEncoder().encode(spec.inputSchema))
        }

        // Reliability warnings on model-derived tools.
        XCTAssertTrue(AssistantCatalog.spec(named: "video_describe")!.description.contains("may miss or misread"))
        XCTAssertTrue(AssistantCatalog.spec(named: "video_analyse")!.description.contains("can mishear"))
    }

    func testSetupSnippetsUseBundlePath() throws {
        let appURL = URL(fileURLWithPath: "/Applications/RawBoy Desktop.app")
        let helper = AssistantSetupSnippets.helperPath(bundleURL: appURL)
        XCTAssertEqual(helper, "/Applications/RawBoy Desktop.app/Contents/Helpers/rawboy-mcp")
        XCTAssertEqual(
            AssistantSetupSnippets.claudeCodeCommand(helperPath: helper),
            "claude mcp add --scope user rawboy -- \"/Applications/RawBoy Desktop.app/Contents/Helpers/rawboy-mcp\""
        )
        let jsonStr = AssistantSetupSnippets.claudeDesktopConfig(helperPath: helper)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        let servers = try XCTUnwrap(obj["mcpServers"] as? [String: Any])
        let rawboy = try XCTUnwrap(servers["rawboy"] as? [String: Any])
        XCTAssertEqual(rawboy["command"] as? String, helper)
    }

    // MARK: - Revision counter

    @MainActor
    func testRevisionIncrementsOnEditsNotLearn() {
        let (vm, _, _) = makeHarness()
        XCTAssertEqual(vm.revision, 0)

        vm.use(sampleProject(), url: nil, dirty: false)
        XCTAssertEqual(vm.revision, 1, "use() must bump revision")

        // No-op edit does not change revision.
        vm.edit { _ in }
        XCTAssertEqual(vm.revision, 1)

        // Real edit bumps revision.
        vm.edit { $0.fadeIn = 0.5 }
        XCTAssertEqual(vm.revision, 2)

        // Background learn() must NOT bump revision.
        vm.learn { $0.speech["/private/secret_folder/clip_one.mov"] = [[1.0, 2.0]] }
        XCTAssertEqual(vm.revision, 2, "learn() must not make edits stale")

        // Undo and redo bump revision.
        vm.undo()
        XCTAssertEqual(vm.revision, 3)
        vm.redo()
        XCTAssertEqual(vm.revision, 4)

        // Cancelled drag does not bump revision.
        vm.beginDrag()
        vm.drag { $0.fadeOut = 1.0 }
        XCTAssertTrue(vm.isDragging)
        vm.cancelDrag()
        XCTAssertFalse(vm.isDragging)
        XCTAssertEqual(vm.revision, 4)

        // Committed drag bumps revision.
        vm.beginDrag()
        vm.drag { $0.fadeOut = 1.0 }
        vm.endDrag()
        XCTAssertEqual(vm.revision, 5)
    }

    // MARK: - rawboy_status

    @MainActor
    func testRawboyStatusAndValidation() async throws {
        let (vm, host, handler) = makeHarness()
        let p = sampleProject()
        vm.use(p, url: URL(fileURLWithPath: "/private/secret_folder/Holiday.rbvideo"), dirty: true)
        host.modeName = "video"

        let ok = await handler.handle(AssistantRequest(id: "1", tool: "rawboy_status"))
        XCTAssertNil(ok.error)
        let res = try XCTUnwrap(ok.result?.objectValue)
        XCTAssertEqual(res["mode"]?.stringValue, "video")
        XCTAssertEqual(res["project"]?.stringValue, "Holiday")
        XCTAssertEqual(res["dirty"]?.boolValue, true)
        XCTAssertEqual(res["revision"]?.intValue, 1)
        XCTAssertEqual(res["is_dragging"]?.boolValue, false)
        XCTAssertEqual(res["model_installed"]?.boolValue, false)
        XCTAssertEqual(res["jobs"]?.arrayValue, [])

        // Unknown argument rejected with allowed list.
        let badKey = await handler.handle(AssistantRequest(id: "2", tool: "rawboy_status", arguments: ["bogus": .bool(true)]))
        XCTAssertEqual(badKey.error?.code, .invalid)
        XCTAssertEqual(badKey.error?.allowed, ["instance"])

        // Wrong type for instance rejected.
        let badType = await handler.handle(AssistantRequest(id: "3", tool: "rawboy_status", arguments: ["instance": .int(42)]))
        XCTAssertEqual(badType.error?.code, .invalid)

        // Unknown tool rejected.
        let unknownTool = await handler.handle(AssistantRequest(id: "4", tool: "video_edit"))
        XCTAssertEqual(unknownTool.error?.code, .not_found)
        XCTAssertEqual(unknownTool.error?.allowed, AssistantCatalog.tools.map(\.name))
    }

    // MARK: - video_timeline

    @MainActor
    func testVideoTimelineVersionPaginationAndNoPaths() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        vm.use(p, url: nil, dirty: false)

        // Main timeline read.
        let resp = await handler.handle(AssistantRequest(id: "t1", tool: "video_timeline"))
        XCTAssertNil(resp.error)
        let obj = try XCTUnwrap(resp.result?.objectValue)
        XCTAssertEqual(obj["revision"]?.intValue, 1)
        XCTAssertEqual(obj["width"]?.intValue, 1920)
        XCTAssertEqual(obj["total_clips"]?.intValue, 2)
        XCTAssertNil(obj["next"])

        let clips = try XCTUnwrap(obj["clips"]?.arrayValue)
        XCTAssertEqual(clips.count, 2)
        let firstClip = try XCTUnwrap(clips[0].objectValue)
        XCTAssertEqual(firstClip["name"]?.stringValue, "clip_one.mov")
        // Times rounded to 3 decimals.
        XCTAssertEqual(firstClip["source_in"]?.doubleValue, 1.0)
        XCTAssertEqual(firstClip["source_out"]?.doubleValue, 9.001)

        // Ensure no full filesystem paths leak anywhere in the response.
        let rawText = try XCTUnwrap(String(data: JSONEncoder().encode(resp), encoding: .utf8))
        XCTAssertFalse(rawText.contains("secret_folder"), "full paths must not appear in timeline output")

        // Specific version read (hides clip 2, switches to 1080x1920).
        let verID = p.versions[0].id.uuidString
        let vResp = await handler.handle(AssistantRequest(id: "t2", tool: "video_timeline", arguments: ["version": .string(verID)]))
        XCTAssertNil(vResp.error)
        let vObj = try XCTUnwrap(vResp.result?.objectValue)
        XCTAssertEqual(vObj["width"]?.intValue, 1080)
        XCTAssertEqual(vObj["height"]?.intValue, 1920)
        let vClips = try XCTUnwrap(vObj["clips"]?.arrayValue)
        XCTAssertEqual(vClips[1].objectValue?["hidden"]?.boolValue, true)

        // Unknown version UUID -> not_found.
        let missingVer = await handler.handle(AssistantRequest(id: "t3", tool: "video_timeline", arguments: ["version": .string(UUID().uuidString)]))
        XCTAssertEqual(missingVer.error?.code, .not_found)

        // Invalid cursor & unknown field -> invalid.
        let badCursor1 = await handler.handle(AssistantRequest(id: "t4", tool: "video_timeline", arguments: ["cursor": .string("abc")]))
        XCTAssertEqual(badCursor1.error?.code, .invalid)
        let badCursor2 = await handler.handle(AssistantRequest(id: "t5", tool: "video_timeline", arguments: ["cursor": .int(0)]))
        XCTAssertEqual(badCursor2.error?.code, .invalid)
        let badExtra = await handler.handle(AssistantRequest(id: "t6", tool: "video_timeline", arguments: ["extra": .string("x")]))
        XCTAssertEqual(badExtra.error?.code, .invalid)

        // Pagination over 250 clips.
        var big = VideoProject()
        big.clips = (0..<250).map { VideoClip(path: "/dir/c\($0).mov", sourceDuration: 1.0) }
        vm.use(big, url: nil, dirty: false)

        let page1 = try await callObj(handler, "video_timeline")
        XCTAssertEqual(page1["clips"]?.arrayValue?.count, 200)
        XCTAssertEqual(page1["total_clips"]?.intValue, 250)
        XCTAssertEqual(page1["next"]?.stringValue, "200")

        let page2 = try await callObj(handler, "video_timeline", ["cursor": .string("200")])
        XCTAssertEqual(page2["clips"]?.arrayValue?.count, 50)
        XCTAssertNil(page2["next"])
    }

    // MARK: - video_catalog

    @MainActor
    func testVideoCatalogAllKindsAndErrors() async throws {
        let (_, host, handler) = makeHarness()
        defer { _ = host }

        for kind in AssistantCatalog.catalogKinds {
            let resp = await handler.handle(AssistantRequest(id: "c-\(kind)", tool: "video_catalog", arguments: ["kind": .string(kind)]))
            XCTAssertNil(resp.error, "kind \(kind) should succeed")
            let obj = try XCTUnwrap(resp.result?.objectValue)
            XCTAssertEqual(obj["kind"]?.stringValue, kind)
            XCTAssertNotNil(obj["items"])
        }

        // Missing required kind.
        let missing = await handler.handle(AssistantRequest(id: "c-miss", tool: "video_catalog"))
        XCTAssertEqual(missing.error?.code, .invalid)
        XCTAssertEqual(missing.error?.allowed, AssistantCatalog.catalogKinds)

        // Invalid kind value.
        let badKind = await handler.handle(AssistantRequest(id: "c-bad", tool: "video_catalog", arguments: ["kind": .string("fonts")]))
        XCTAssertEqual(badKind.error?.code, .invalid)
        XCTAssertEqual(badKind.error?.allowed, AssistantCatalog.catalogKinds)

        // Wrong type (bool) and unknown field.
        let badBool = await handler.handle(AssistantRequest(id: "c-bool", tool: "video_catalog", arguments: ["kind": .bool(true)]))
        XCTAssertEqual(badBool.error?.code, .invalid)
        let badExtra = await handler.handle(AssistantRequest(id: "c-extra", tool: "video_catalog", arguments: ["kind": .string("transitions"), "foo": .int(1)]))
        XCTAssertEqual(badExtra.error?.code, .invalid)
    }

    // MARK: - video_transcript

    @MainActor
    func testVideoTranscriptFilteringPaginationAndErrors() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = sampleProject()
        let clip1 = p.clips[0]
        let clip2 = p.clips[1]
        p.transcripts[clip1.path] = VideoTranscript(language: "en", words: [
            VideoWord(from: 1.5, to: 2.0, text: "Hello"),
            VideoWord(from: 2.1, to: 2.6, text: "world"),
            VideoWord(from: 5.0, to: 5.5, text: "later"),
        ])
        vm.use(p, url: nil, dirty: false)

        // Single clip with range.
        let r1 = try await callObj(handler, "video_transcript", ["clip": .string(clip1.id.uuidString), "from": .double(1.0), "to": .double(3.0)])
        let part = try XCTUnwrap(r1["parts"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(part["clip"]?.stringValue, clip1.id.uuidString)
        XCTAssertEqual(part["language"]?.stringValue, "en")
        XCTAssertEqual(part["words"]?.arrayValue, [
            .array([.double(1.5), .double(2), .string("Hello")]),
            .array([.double(2.1), .double(2.6), .string("world")]),
        ])

        // Clip without transcript.
        let r2 = try await callObj(handler, "video_transcript", ["clip": .string(clip2.id.uuidString)])
        XCTAssertEqual(r2["without_transcript"]?.arrayValue, [.string(clip2.id.uuidString)])
        XCTAssertEqual(r2["parts"]?.arrayValue, [])

        // Whole timeline.
        let rAll = try await callObj(handler, "video_transcript")
        XCTAssertEqual(rAll["total_words"]?.intValue, 3)
        XCTAssertEqual(rAll["parts"]?.arrayValue?.count, 1)
        XCTAssertEqual(rAll["without_transcript"]?.arrayValue, [.string(clip2.id.uuidString)])

        // Validation errors.
        let tr4 = await callErr(handler, "video_transcript", ["clip": .string(UUID().uuidString)])
        XCTAssertEqual(tr4, .not_found)
        let tr5 = await callErr(handler, "video_transcript", ["from": .double(5), "to": .double(2)])
        XCTAssertEqual(tr5, .invalid)
        let tr6 = await callErr(handler, "video_transcript", ["from": .bool(true)])
        XCTAssertEqual(tr6, .invalid)
        let tr7 = await callErr(handler, "video_transcript", ["unknown": .int(1)])
        XCTAssertEqual(tr7, .invalid)

        // Pagination over 1,700 words.
        var manyWords: [VideoWord] = []
        for i in 0..<1700 {
            let t = 1.0 + Double(i) * 0.004
            manyWords.append(VideoWord(from: t, to: t + 0.003, text: "w\(i)"))
        }
        vm.learn { $0.transcripts[clip1.path] = VideoTranscript(language: "en", words: manyWords) }

        let pg1 = try await callObj(handler, "video_transcript", ["clip": .string(clip1.id.uuidString)])
        XCTAssertEqual(pg1["parts"]?.arrayValue?.first?.objectValue?["words"]?.arrayValue?.count, 1500)
        XCTAssertEqual(pg1["next"]?.stringValue, "1500")

        let pg2 = try await callObj(handler, "video_transcript", ["clip": .string(clip1.id.uuidString), "cursor": .string("1500")])
        XCTAssertEqual(pg2["parts"]?.arrayValue?.first?.objectValue?["words"]?.arrayValue?.count, 200)
        XCTAssertNil(pg2["next"])
    }

    // MARK: - video_moments

    @MainActor
    func testVideoMomentsPausesSpeechBeatsDropsAndErrors() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = sampleProject()
        let clip1 = p.clips[0] // sourceIn ~ 1.0, sourceOut ~ 9.0
        let clip2 = p.clips[1] // sourceIn 0, sourceOut 5.0
        let song = p.audio[0]

        // Clip 1 has speech spans (leaving pauses at 1.0..2.0, 3.0..5.5, 7.0..9.0).
        p.speech[clip1.path] = [[2.0, 3.0], [5.5, 7.0]]
        // Clip 2 has only a transcript (words 0..1 and 3..4 -> pauses at 1..3 and 4..5).
        p.transcripts[clip2.path] = VideoTranscript(language: "en", words: [
            VideoWord(from: 0.0, to: 1.0, text: "start"),
            VideoWord(from: 3.0, to: 4.0, text: "end"),
        ])
        vm.use(p, url: nil, dirty: false)
        vm.beats[song.path] = [0.5, 1.0, 1.5]
        vm.beatGrids[song.path] = BeatGrid(bpm: 120, beats: [0.5, 1.0, 1.5], downbeat: 0)
        vm.drops[clip1.path] = VideoDrops(times: [1.0, 1.033, 1.066, 1.166, 1.2]) // 1 hole of ~2 missing frames

        let resp = try await callObj(handler, "video_moments", [
            "kinds": .array([.string("pauses"), .string("speech"), .string("beats"), .string("drops")]),
            "min_pause": .double(1.5),
        ])

        // Pauses >= 1.5 s: clip1 has 3.0..5.5 (2.5 s) and 7.0..9.001 (2.001 s); clip2 has 1.0..3.0 (2.0 s).
        let pauses = try XCTUnwrap(resp["pauses"]?.arrayValue)
        XCTAssertEqual(pauses.count, 2)
        XCTAssertEqual(pauses[0].objectValue?["from"]?.stringValue, "speech")
        XCTAssertEqual(pauses[0].objectValue?["ranges"]?.arrayValue, [
            .array([.double(3), .double(5.5), .double(2)]),
            .array([.double(7), .double(9.001), .double(6)]),
        ])
        XCTAssertEqual(pauses[1].objectValue?["from"]?.stringValue, "transcript")
        XCTAssertEqual(pauses[1].objectValue?["ranges"]?.arrayValue?.count, 1)

        let speech = try XCTUnwrap(resp["speech"]?.arrayValue)
        XCTAssertEqual(speech.count, 1)
        XCTAssertEqual(speech[0].objectValue?["ranges"]?.arrayValue?.count, 2)
        XCTAssertEqual(resp["speech_not_analysed"]?.arrayValue, [.string(clip2.id.uuidString)])

        let beats = try XCTUnwrap(resp["beats"]?.arrayValue)
        XCTAssertEqual(beats.count, 1)
        XCTAssertEqual(beats[0].objectValue?["bpm"]?.doubleValue, 120)

        let drops = try XCTUnwrap(resp["drops"]?.arrayValue)
        XCTAssertEqual(drops.count, 1)

        // With both, the words decide: the speech finder is rough.
        vm.learn { $0.transcripts[clip1.path] = VideoTranscript(language: "en", words: [VideoWord(from: 1.0, to: 4.0, text: "a"), VideoWord(from: 6.0, to: 9.0, text: "b")]) }
        let bothObj = try await callObj(handler, "video_moments", [
            "kinds": .array([.string("pauses")]), "clip": .string(clip1.id.uuidString),
        ])
        let both = try XCTUnwrap(bothObj["pauses"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(both["from"]?.stringValue, "transcript")
        XCTAssertEqual(both["ranges"]?.arrayValue, [.array([.double(4), .double(6), .double(3)])])

        // Validation errors.
        let m2 = await handler.handle(AssistantRequest(id: "m2", tool: "video_moments"))
        XCTAssertEqual(m2.error?.code, .invalid)
        let m3 = await handler.handle(AssistantRequest(id: "m3", tool: "video_moments", arguments: ["kinds": .array([])]))
        XCTAssertEqual(m3.error?.code, .invalid)
        let m4 = await handler.handle(AssistantRequest(id: "m4", tool: "video_moments", arguments: ["kinds": .array([.string("bogus")])]))
        XCTAssertEqual(m4.error?.code, .invalid)
        let m5 = await handler.handle(AssistantRequest(id: "m5", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "min_pause": .double(0)]))
        XCTAssertEqual(m5.error?.code, .invalid)
        let m6 = await handler.handle(AssistantRequest(id: "m6", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "min_pause": .bool(true)]))
        XCTAssertEqual(m6.error?.code, .invalid)
        let m7 = await handler.handle(AssistantRequest(id: "m7", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "clip": .string(UUID().uuidString)]))
        XCTAssertEqual(m7.error?.code, .not_found)
        let m8 = await handler.handle(AssistantRequest(id: "m8", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "extra": .int(1)]))
        XCTAssertEqual(m8.error?.code, .invalid)
    }

    // MARK: - Socket server helpers

    private static func connectSocket(_ url: URL) throws -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var addr = try AssistantSocketPath.makeAddress(path: url.path)
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc != 0 {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return fd
    }

    private static func readLine(fd: Int32, timeoutSeconds: Int = 5) throws -> AssistantResponse {
        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                buf.append(contentsOf: chunk[0..<n])
                if let nl = buf.firstIndex(of: 0x0A) {
                    return try AssistantWire.decode(AssistantResponse.self, from: Data(buf[buf.startIndex..<nl]))
                }
            } else {
                throw NSError(domain: "AssistantSocketTest", code: n == 0 ? 1 : Int(errno))
            }
        }
    }

    // MARK: - Socket tests

    func testSocketPathLengthLimit() {
        let longDir = URL(fileURLWithPath: "/tmp/" + String(repeating: "a", count: 100), isDirectory: true)
        let url = AssistantSocketPath.socketURL(directory: longDir, pid: 12345)
        XCTAssertGreaterThanOrEqual(url.path.utf8.count, AssistantSocketPath.sunPathCapacity)
        XCTAssertThrowsError(try AssistantSocketPath.validateSocketPath(url)) { error in
            XCTAssertTrue(error.localizedDescription.contains("104"))
        }
    }

    func testSocketPermissionsStaleCleanupFragmentedConcurrentAndDisconnect() async throws {
        let sockDir = tempDir.appendingPathComponent("sock", isDirectory: true)
        try FileManager.default.createDirectory(at: sockDir, withIntermediateDirectories: true)

        // Create a stale socket file for a non-existent PID.
        let deadSock = sockDir.appendingPathComponent("999999.sock")
        FileManager.default.createFile(atPath: deadSock.path, contents: Data())
        XCTAssertTrue(FileManager.default.fileExists(atPath: deadSock.path))

        let server = AssistantServer(directory: sockDir, pid: getpid(), busyTimeout: 2.0) { req in
            AssistantResponse(id: req.id, result: .object(["echo": .string(req.tool), "id": .string(req.id)]))
        }
        try server.start()
        defer { server.stop() }

        // Stale socket pruned; directory is 0700 and socket is 0600.
        XCTAssertFalse(FileManager.default.fileExists(atPath: deadSock.path))
        let dirPerms = try FileManager.default.attributesOfItem(atPath: sockDir.path)[.posixPermissions] as? Int
        let sockPerms = try FileManager.default.attributesOfItem(atPath: server.socketURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(dirPerms, 0o700)
        XCTAssertEqual(sockPerms, 0o600)

        // 1. Message sent in tiny fragments.
        let fragFD = try Self.connectSocket(server.socketURL)
        defer { Darwin.close(fragFD) }
        let line = try AssistantWire.encodeLine(AssistantRequest(id: "frag", tool: "rawboy_status"))
        for i in stride(from: 0, to: line.count, by: 3) {
            let slice = line[i..<min(i + 3, line.count)]
            XCTAssertTrue(AssistantWire.writeAll(fd: fragFD, data: Data(slice)))
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        let fragResp = try Self.readLine(fd: fragFD)
        XCTAssertEqual(fragResp.id, "frag")
        XCTAssertEqual(fragResp.result?.objectValue?["echo"]?.stringValue, "rawboy_status")

        // 2. Two concurrent calls at once (two separate clients).
        let fdA = try Self.connectSocket(server.socketURL)
        let fdB = try Self.connectSocket(server.socketURL)
        defer { Darwin.close(fdA); Darwin.close(fdB) }
        XCTAssertTrue(AssistantWire.writeAll(fd: fdA, data: try AssistantWire.encodeLine(AssistantRequest(id: "A", tool: "tA"))))
        XCTAssertTrue(AssistantWire.writeAll(fd: fdB, data: try AssistantWire.encodeLine(AssistantRequest(id: "B", tool: "tB"))))
        let respA = try Self.readLine(fd: fdA)
        let respB = try Self.readLine(fd: fdB)
        XCTAssertEqual(respA.id, "A")
        XCTAssertEqual(respB.id, "B")

        // 3. Client disconnects mid-message without newline -> server stays healthy.
        let dropFD = try Self.connectSocket(server.socketURL)
        _ = AssistantWire.writeAll(fd: dropFD, data: Data("{\"id\":\"half\"".utf8))
        Darwin.close(dropFD)
        try await Task.sleep(nanoseconds: 50_000_000)

        let afterDropFD = try Self.connectSocket(server.socketURL)
        defer { Darwin.close(afterDropFD) }
        XCTAssertTrue(AssistantWire.writeAll(fd: afterDropFD, data: try AssistantWire.encodeLine(AssistantRequest(id: "ok", tool: "ping"))))
        let afterDropResp = try Self.readLine(fd: afterDropFD)
        XCTAssertEqual(afterDropResp.id, "ok")
        XCTAssertEqual(afterDropResp.result?.objectValue?["echo"]?.stringValue, "ping")
    }

    /** Switched off with a client connected, then on again: the old client is let go and new ones are answered. */
    func testSwitchingOffAndOnAgain() async throws {
        let sockDir = tempDir.appendingPathComponent("again", isDirectory: true)
        for round in 0..<20 {
            let server = AssistantServer(directory: sockDir, busyTimeout: 2.0) { AssistantResponse(id: $0.id, result: .bool(true)) }
            try server.start()
            XCTAssertTrue(AssistantSocketPath.answers(server.socketURL))
            let fd = try Self.connectSocket(server.socketURL)
            defer { Darwin.close(fd) }
            XCTAssertTrue(AssistantWire.writeAll(fd: fd, data: try AssistantWire.encodeLine(AssistantRequest(id: "\(round)", tool: "t"))))
            XCTAssertEqual(try Self.readLine(fd: fd), AssistantResponse(id: "\(round)", result: .bool(true)))
            server.stop()
            var byte: UInt8 = 0
            XCTAssertEqual(Darwin.read(fd, &byte, 1), 0, "the client is let go")
            XCTAssertFalse(AssistantSocketPath.answers(server.socketURL))
            XCTAssertFalse(FileManager.default.fileExists(atPath: server.socketURL.path))
        }
    }

    /** A client that doesn't read a long answer must not hold the main actor. */
    @MainActor
    func testSlowReaderDoesNotStopTheApp() async throws {
        let long = String(repeating: "x", count: 400_000)
        let server = AssistantServer(directory: tempDir.appendingPathComponent("slow", isDirectory: true)) {
            AssistantResponse(id: $0.id, result: .string(long))
        }
        try server.start()
        defer { server.stop() }
        let fd = try Self.connectSocket(server.socketURL)
        defer { Darwin.close(fd) }
        XCTAssertTrue(AssistantWire.writeAll(fd: fd, data: try AssistantWire.encodeLine(AssistantRequest(id: "s", tool: "t"))))
        let began = Date()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "the main actor went on")
        XCTAssertEqual(try Self.readLine(fd: fd).result?.stringValue?.count, long.count)
    }

    func testSocketRejectsOversizedMessage() throws {
        let sockDir = tempDir.appendingPathComponent("big", isDirectory: true)
        let server = AssistantServer(directory: sockDir, pid: getpid(), busyTimeout: 2.0) { req in
            AssistantResponse(id: req.id, result: .bool(true))
        }
        try server.start()
        defer { server.stop() }

        let fd = try Self.connectSocket(server.socketURL)
        defer { Darwin.close(fd) }

        // Stream just over 32 MB without a newline, in 1 MB chunks, then read the server's error response.
        let chunk = Data(repeating: UInt8(ascii: "x"), count: 1024 * 1024)
        for _ in 0..<33 {
            if !AssistantWire.writeAll(fd: fd, data: chunk) { break }
        }
        let resp = try Self.readLine(fd: fd)
        XCTAssertEqual(resp.error?.code, .invalid)
    }

    @MainActor
    func testModalPanelReturnsAppBusyForBothCallsAndNeverRunsLater() throws {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func inc() { lock.withLock { value += 1 } }
            var count: Int { lock.withLock { value } }
        }

        // Pre-warm NSAlert / NSApp before launching the background clients so the modal loop is actually active.
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.messageText = "RawBoy Modal Busy Test"
        alert.addButton(withTitle: "OK")
        alert.layout()

        let sockDir = tempDir.appendingPathComponent("modal", isDirectory: true)
        let handlerCalls = Counter()
        let server = AssistantServer(directory: sockDir, pid: getpid(), busyTimeout: 0.4) { req in
            handlerCalls.inc()
            return AssistantResponse(id: req.id, result: .bool(true))
        }
        try server.start()
        defer { server.stop() }

        let socketURL = server.socketURL
        let resultLock = NSLock()
        var responses: [AssistantResponse] = []
        let done = DispatchGroup()

        // Use a modal-mode timer on the main RunLoop so clients fire strictly AFTER runModal() has entered modal mode.
        let modalTimer = Timer(timeInterval: 0.05, repeats: false) { _ in
            for reqID in ["m-1", "m-2"] {
                done.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { done.leave() }
                    guard let fd = try? AssistantTests.connectSocket(socketURL) else { return }
                    defer { Darwin.close(fd) }
                    guard let data = try? AssistantWire.encodeLine(AssistantRequest(id: reqID, tool: "rawboy_status")),
                          AssistantWire.writeAll(fd: fd, data: data),
                          let resp = try? AssistantTests.readLine(fd: fd, timeoutSeconds: 5)
                    else { return }
                    resultLock.withLock { responses.append(resp) }
                }
            }
            // Dismiss the modal alert after both calls have timed out (1.1 s > 0.4 s busyTimeout).
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.1) {
                NSApp.performSelector(
                    onMainThread: #selector(NSApplication.abortModal),
                    with: nil,
                    waitUntilDone: false,
                    modes: [RunLoop.Mode.modalPanel.rawValue, RunLoop.Mode.common.rawValue]
                )
            }
        }
        RunLoop.main.add(modalTimer, forMode: .modalPanel)

        _ = alert.runModal()

        // Drain the main run loop briefly so any queued MainActor tasks from those calls execute (and must notice they are dead!).
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)

        let got = resultLock.withLock { responses }
        XCTAssertEqual(got.count, 2, "both calls must receive a response while modal is open")
        for r in got {
            XCTAssertEqual(r.error?.code, .app_busy)
            XCTAssertEqual(r.error?.message, AssistantServer.busyMessage)
        }
        XCTAssertEqual(handlerCalls.count, 0, "timed-out calls must be marked dead and never run after the modal closes")
    }

    // MARK: - PR 2: AssistantJobs & rawboy_jobs

    func testAssistantJobsLifecycleSingleWinnerAndWait() async throws {
        let jobs = AssistantJobs()

        // Normal completion wakes waiter promptly.
        let started = jobs.start(kind: "test", label: "Quick") { _, _ in
            try await Task.sleep(nanoseconds: 30_000_000)
            return .object(["ok": .bool(true)])
        }
        XCTAssertEqual(started.state, .running)
        let waitedOpt = await jobs.wait(id: started.id, seconds: 2)
        let waited = try XCTUnwrap(waitedOpt)
        XCTAssertEqual(waited.state, .done)
        XCTAssertEqual(waited.result, .object(["ok": .bool(true)]))

        // Cancelling an already-done job keeps `.done` (single winner).
        let afterCancel = try XCTUnwrap(jobs.cancel(id: started.id, reason: "late"))
        XCTAssertEqual(afterCancel.state, .done)

        // Wait times out cleanly when job is still running; cancel stops it.
        let slow = jobs.start(kind: "test", label: "Slow") { _, work in
            while !work.isCancelled { try await Task.sleep(nanoseconds: 20_000_000) }
            throw CancellationError()
        }
        let partialOpt = await jobs.wait(id: slow.id, seconds: 0.08)
        let partial = try XCTUnwrap(partialOpt)
        XCTAssertEqual(partial.state, .running)
        let cancelled = try XCTUnwrap(jobs.cancel(id: slow.id, reason: "stopped"))
        XCTAssertEqual(cancelled.state, .cancelled)
        // Finishing after cancel loses the race.
        XCTAssertFalse(jobs.finish(id: slow.id, result: .bool(true)))
        XCTAssertEqual(jobs.snapshot(id: slow.id)?.state, .cancelled)
    }

    @MainActor
    func testRawboyJobsToolValidationAndFlow() async throws {
        let (_, host, handler) = makeHarness()

        // Empty list.
        let list0 = try await callObj(handler, "rawboy_jobs", ["action": .string("list")])
        XCTAssertEqual(list0["jobs"]?.arrayValue, [])

        // Start a job directly and verify list / wait / cancel via rawboy_jobs.
        let job = host.jobs.start(kind: "describe", label: "Sample") { _, _ in
            try await Task.sleep(nanoseconds: 30_000_000)
            return .object(["count": .int(1)])
        }
        let waited = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(job.id), "seconds": .double(2)])
        XCTAssertEqual(waited["state"]?.stringValue, "done")
        XCTAssertEqual(waited["result"]?.objectValue?["count"]?.intValue, 1)

        // Validation errors.
        let e3 = await callErr(handler, "rawboy_jobs"); XCTAssertEqual(e3, .invalid)
        let e4 = await callErr(handler, "rawboy_jobs", ["action": .string("pause")]); XCTAssertEqual(e4, .invalid)
        let e5 = await callErr(handler, "rawboy_jobs", ["action": .string("list"), "job": .string(job.id)]); XCTAssertEqual(e5, .invalid)
        let e6 = await callErr(handler, "rawboy_jobs", ["action": .string("wait")]); XCTAssertEqual(e6, .invalid)
        let e7 = await callErr(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(UUID().uuidString)]); XCTAssertEqual(e7, .not_found)
        let e8 = await callErr(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(job.id), "seconds": .double(45)]); XCTAssertEqual(e8, .invalid)
        let e9 = await callErr(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(job.id), "seconds": .double(0)]); XCTAssertEqual(e9, .invalid)
        let e10 = await callErr(handler, "rawboy_jobs", ["action": .string("cancel"), "job": .string(job.id), "seconds": .double(1)]); XCTAssertEqual(e10, .invalid)
        let e11 = await callErr(handler, "rawboy_jobs", ["action": .string("list"), "extra": .int(1)]); XCTAssertEqual(e11, .invalid)
    }

    // MARK: - PR 2: FrameDescription parsing, privacy & model spec

    func testFrameDescriptionParsingRefusalLengthAndPrivacy() async throws {
        let validJSON = """
        {"shot":"medium","people":"one","subject":"centre","facing":"camera","light":"soft","tone":"warm","sharp":"sharp","exposure":"balanced","setting":"indoors","activity":"talking","note":"Person speaking at a desk by a window"}
        """
        let parsed = try XCTUnwrap(FrameDescription.parse(validJSON, allowNote: true))
        XCTAssertEqual(parsed.shot, .medium)
        XCTAssertEqual(parsed.people, .one)
        XCTAssertEqual(parsed.subject, .centre)
        XCTAssertEqual(parsed.note, "Person speaking at a desk by a window")

        // When allowNote is false (covers / Auto Cover), note is stripped.
        let hiddenNote = try XCTUnwrap(FrameDescription.parse(validJSON, allowNote: false))
        XCTAssertNil(hiddenNote.note)
        XCTAssertNil(hiddenNote.toJSON(includeNote: false).objectValue?["note"])

        // Broken JSON, markdown fence, refusal, note too long (>80 chars), unknown key, wrong spelling -> nil.
        XCTAssertNil(FrameDescription.parse("not json at all"))
        XCTAssertNil(FrameDescription.parse("```json\n\(validJSON)\n```"))
        XCTAssertNil(FrameDescription.parse("I'm sorry, I cannot describe this image."))
        let refusedInNote = validJSON.replacingOccurrences(of: "Person speaking at a desk by a window", with: "I cannot describe this content")
        XCTAssertNil(FrameDescription.parse(refusedInNote))
        let longNote = String(repeating: "a", count: 81)
        XCTAssertNil(FrameDescription.parse(validJSON.replacingOccurrences(of: "Person speaking at a desk by a window", with: longNote)))
        let americanSpelling = validJSON.replacingOccurrences(of: "\"centre\"", with: "\"center\"")
        XCTAssertNil(FrameDescription.parse(americanSpelling))
        let extraKey = validJSON.replacingOccurrences(of: "}", with: ",\"clothes\":\"jacket\"}")
        XCTAssertNil(FrameDescription.parse(extraKey))

        // Runner retries once on broken output, then succeeds or yields nil (never passing raw text).
        let img = try makeSyntheticCGImage(width: 64, height: 64)
        let retrySucceeds = FakeFrameDescriber(replies: ["I cannot help with that.", validJSON])
        let recovered = try await FrameDescriberRunner.describe(image: img, using: retrySucceeds, allowNote: true, work: VideoWork())
        XCTAssertEqual(recovered?.shot, .medium)
        XCTAssertEqual(retrySucceeds.calls, 2)

        let alwaysBroken = FakeFrameDescriber(replies: ["garbage 1", "I'm sorry, I can't"])
        let unreadable = try await FrameDescriberRunner.describe(image: img, using: alwaysBroken, allowNote: true, work: VideoWork())
        XCTAssertNil(unreadable)
        XCTAssertEqual(alwaysBroken.calls, 2)
    }

    func testDescribeModelSpecAndMemoryGate() throws {
        let spec = DescribeModelSpec.standard
        XCTAssertEqual(spec.files.count, 6)
        XCTAssertEqual(spec.size, 3_054_302_689)
        for f in spec.files {
            XCTAssertEqual(f.sha256.count, 64, "\(f.name) must have 64-char SHA-256")
            XCTAssertTrue(f.url.absoluteString.contains(DescribeModelSpec.revision))
        }
        XCTAssertNotNil(DescribeModelSpec.memoryUnavailableReason(physicalMemory: 8 * 1024 * 1024 * 1024))
        XCTAssertNil(DescribeModelSpec.memoryUnavailableReason(physicalMemory: 16 * 1024 * 1024 * 1024))
        XCTAssertNil(DescribeModelSpec.memoryUnavailableReason(physicalMemory: 32 * 1024 * 1024 * 1024))
    }

    // MARK: - PR 2: video_describe

    private func makeSyntheticCGImage(width: Int, height: Int) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func writeSyntheticPNG(named name: String, width: Int = 1200, height: Int = 800) throws -> URL {
        let img = try makeSyntheticCGImage(width: width, height: height)
        let url = tempDir.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }

    @MainActor
    func testVideoDescribeUnavailableValidationCacheAndCoversPrivacy() async throws {
        let (vm, host, handler) = makeHarness()
        let photoURL = try writeSyntheticPNG(named: "shot.png", width: 1200, height: 800)

        var p = VideoProject()
        p.width = 1200
        p.height = 800
        p.fps = 30
        let photoClip = VideoClip(photo: photoURL.path, seconds: 4)
        p.clips = [photoClip]
        vm.use(p, url: nil, dirty: false)

        // 1. Model not installed -> unavailable with guidance.
        let uninstalled = FakeFrameDescriber(installed: false)
        host.describer = uninstalled
        let unavail = await handler.handle(AssistantRequest(id: "d1", tool: "video_describe"))
        XCTAssertEqual(unavail.error?.code, .unavailable)
        XCTAssertTrue(unavail.error?.message.contains("Settings") == true)

        // 2. Hardware unavailable (< 16 GB) -> unavailable.
        host.describer = FakeFrameDescriber(installed: true, unavailable: "Needs 16 GB")
        let lowRam = await handler.handle(AssistantRequest(id: "d2", tool: "video_describe"))
        XCTAssertEqual(lowRam.error?.code, .unavailable)
        XCTAssertEqual(lowRam.error?.message, "Needs 16 GB")

        // 3. Installed model: validation errors (no silent clamping, <= 40 frames).
        let validReply = """
        {"shot":"wide","people":"none","subject":"spread","facing":"none","light":"soft","tone":"cool","sharp":"sharp","exposure":"balanced","setting":"outdoors","activity":"still","note":"Blue synthetic test card"}
        """
        let fake = FakeFrameDescriber(installed: true, replies: [validReply])
        host.describer = fake

        let d3 = await callErr(handler, "video_describe", ["every": .double(2)]); XCTAssertEqual(d3, .invalid)
        let d4 = await callErr(handler, "video_describe", ["clip": .string(UUID().uuidString)]); XCTAssertEqual(d4, .not_found)
        let d5 = await callErr(handler, "video_describe", ["clip": .string(photoClip.id.uuidString), "every": .double(0)]); XCTAssertEqual(d5, .invalid)
        let d6 = await callErr(handler, "video_describe", ["clip": .string(photoClip.id.uuidString), "from": .double(99)]); XCTAssertEqual(d6, .invalid)

        // Over 40 frames rejected cleanly.
        var longProj = VideoProject()
        let longClip = VideoClip(path: photoURL.path, sourceDuration: 200)
        longProj.clips = [longClip]
        vm.use(longProj, url: nil, dirty: false)
        let tooMany = await handler.handle(AssistantRequest(id: "d7", tool: "video_describe", arguments: ["clip": .string(longClip.id.uuidString), "every": .double(2)]))
        XCTAssertEqual(tooMany.error?.code, .invalid)
        XCTAssertTrue(tooMany.error?.message.contains("40") == true)

        // 4. End-to-end describe on generated 1200x800 photo -> rendered <= 768 px, note present, cached on repeat.
        vm.use(p, url: nil, dirty: false)
        let startResp = try await callObj(handler, "video_describe")
        let jobID = try XCTUnwrap(startResp["job"]?.stringValue)
        XCTAssertEqual(startResp["state"]?.stringValue, "running")

        let done = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(jobID), "seconds": .double(5)])
        XCTAssertEqual(done["state"]?.stringValue, "done")
        let size = try XCTUnwrap(fake.lastImageSize)
        XCTAssertLessThanOrEqual(max(size.0, size.1), DescribeModelSpec.maxLongSide)
        XCTAssertEqual(fake.calls, 1)

        let clipsOut = try XCTUnwrap(done["result"]?.objectValue?["clips"]?.arrayValue)
        XCTAssertEqual(clipsOut.count, 1)
        let frameRow = try XCTUnwrap(clipsOut[0].objectValue?["frames"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(frameRow["description"]?.objectValue?["note"]?.stringValue, "Blue synthetic test card")
        XCTAssertNil(done["result"]?.objectValue?["notes_omitted"])

        // Second identical call hits cache -> fake.calls stays 1.
        let cachedStart = try await callObj(handler, "video_describe")
        let cachedJobID = try XCTUnwrap(cachedStart["job"]?.stringValue)
        let cachedDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(cachedJobID), "seconds": .double(5)])
        XCTAssertEqual(cachedDone["state"]?.stringValue, "done")
        XCTAssertEqual(fake.calls, 1, "unchanged frame must be served from in-memory cache")

        // Changing clip grade invalidates cache -> fake.calls increments to 2.
        vm.edit { $0.clips[0].grade.exposureEv = 1.0 }
        let editedStart = try await callObj(handler, "video_describe")
        let editedJobID = try XCTUnwrap(editedStart["job"]?.stringValue)
        _ = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(editedJobID), "seconds": .double(5)])
        XCTAssertEqual(fake.calls, 2, "grade change must invalidate cache key")

        // 5. Privacy: adding a cover omits `note` and reports `notes_omitted`; Describe freely re-enables it.
        vm.edit { p in
            let cover = VideoCover(kind: .blur, track: VideoTrack(points: [VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.2, h: 0.2)]))
            p.clips[0].covers.append(cover)
        }
        let covStart = try await callObj(handler, "video_describe")
        let covJobID = try XCTUnwrap(covStart["job"]?.stringValue)
        let covDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(covJobID), "seconds": .double(5)])
        let covRes = try XCTUnwrap(covDone["result"]?.objectValue)
        XCTAssertEqual(covRes["notes_omitted"]?.arrayValue, [.string(photoClip.id.uuidString)])
        let covFrame = try XCTUnwrap(covRes["clips"]?.arrayValue?.first?.objectValue?["frames"]?.arrayValue?.first?.objectValue)
        XCTAssertNil(covFrame["description"]?.objectValue?["note"], "note must be omitted when clip has covers")

        host.describeFreely = true
        let freeStart = try await callObj(handler, "video_describe")
        let freeJobID = try XCTUnwrap(freeStart["job"]?.stringValue)
        let freeDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(freeJobID), "seconds": .double(5)])
        let freeRes = try XCTUnwrap(freeDone["result"]?.objectValue)
        XCTAssertNil(freeRes["notes_omitted"])
        let freeFrame = try XCTUnwrap(freeRes["clips"]?.arrayValue?.first?.objectValue?["frames"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(freeFrame["description"]?.objectValue?["note"]?.stringValue, "Blue synthetic test card")

        // 6. Unreadable model output never leaks raw text.
        host.describeCache.clear()
        fake.setReplies(["SECRET_RAW_REFUSAL_TEXT", "ANOTHER_RAW_TEXT"])
        let badStart = try await callObj(handler, "video_describe")
        let badJobID = try XCTUnwrap(badStart["job"]?.stringValue)
        let badDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(badJobID), "seconds": .double(5)])
        let badJSON = try XCTUnwrap(String(data: JSONEncoder().encode(badDone), encoding: .utf8))
        XCTAssertFalse(badJSON.contains("SECRET_RAW_REFUSAL_TEXT"))
        XCTAssertFalse(badJSON.contains("ANOTHER_RAW_TEXT"))
        XCTAssertEqual(badDone["result"]?.objectValue?["unreadable_count"]?.intValue, 1)
    }

    // MARK: - PR 2: video_analyse (transcribe) & lifecycle safety

    @MainActor
    func testVideoAnalyseTranscribeNoBurnInAndLabelledUndo() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        let clip1 = p.clips[0]
        vm.use(p, url: nil, dirty: false)

        // Unavailable without captioner.
        let noCap = await callErr(handler, "video_analyse", ["what": .string("transcribe")])
        XCTAssertEqual(noCap, .unavailable)

        vm.captioner = FakeCaptioner { _, lang, _ in
            VideoTranscript(language: lang ?? "en", words: [
                VideoWord(from: 1.2, to: 1.8, text: "Testing"),
                VideoWord(from: 2.0, to: 2.5, text: "one"),
            ])
        }

        // Validation errors.
        let a1 = await callErr(handler, "video_analyse"); XCTAssertEqual(a1, .invalid)
        let a2 = await callErr(handler, "video_analyse", ["what": .string("follow")]); XCTAssertEqual(a2, .invalid)
        let a3 = await callErr(handler, "video_analyse", ["what": .string("transcribe"), "language": .string("english-123")]); XCTAssertEqual(a3, .invalid)
        let a4 = await callErr(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(UUID().uuidString)]); XCTAssertEqual(a4, .not_found)

        // Transcribe clip1 -> one labelled undo step, burnIn stays FALSE, undo removes transcript!
        let start = try await callObj(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(clip1.id.uuidString), "language": .string("en")])
        let jobID = try XCTUnwrap(start["job"]?.stringValue)
        let done = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(jobID), "seconds": .double(5)])
        XCTAssertEqual(done["state"]?.stringValue, "done")
        XCTAssertFalse(vm.project.captions.burnIn, "client transcribe must NEVER set captions.burnIn = true")
        XCTAssertEqual(vm.project.transcripts[clip1.path]?.words.count, 2)
        XCTAssertEqual(vm.undoLabel, "Claude: transcribe clip_one.mov")

        // Single undo removes the transcript completely (proving it was NOT stored via `learn`).
        vm.undo()
        XCTAssertNil(vm.project.transcripts[clip1.path])
        XCTAssertEqual(vm.redoLabel, "Claude: transcribe clip_one.mov")
        vm.redo()
        XCTAssertEqual(vm.project.transcripts[clip1.path]?.words.count, 2)
    }

    @MainActor
    func testRunningJobLifecycleSwitchOffQuitProjectSwitchAndClipDelete() async throws {
        // 1. Switching *Let Claude edit* off while a job runs cancels it and never mutates the project.
        do {
            let (vm, host, handler) = makeHarness()
            let p = sampleProject()
            vm.use(p, url: nil, dirty: false)
            let started = expectation(description: "transcribe started")
            vm.captioner = FakeCaptioner { _, _, work in
                started.fulfill()
                while !work.isCancelled { try await Task.sleep(nanoseconds: 15_000_000) }
                throw CancellationError()
            }
            let res = try await callObj(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(p.clips[0].id.uuidString)])
            let jobID = try XCTUnwrap(res["job"]?.stringValue)
            await fulfillment(of: [started], timeout: 2)
            host.isAssistantEnabled = false
            host.jobs.cancelAll(reason: "Assistant was switched off.")
            let finalOpt = await host.jobs.wait(id: jobID, seconds: 2)
            let final = try XCTUnwrap(finalOpt)
            XCTAssertEqual(final.state, .cancelled)
            XCTAssertTrue(vm.project.transcripts.isEmpty)
        }

        // 2. Quitting while a job runs cancels it cleanly and leaves the project untouched.
        do {
            let (vm, host, handler) = makeHarness()
            let p = sampleProject()
            vm.use(p, url: nil, dirty: false)
            let started = expectation(description: "quit transcribe started")
            vm.captioner = FakeCaptioner { _, _, work in
                started.fulfill()
                while !work.isCancelled { try await Task.sleep(nanoseconds: 15_000_000) }
                throw CancellationError()
            }
            let res = try await callObj(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(p.clips[0].id.uuidString)])
            let jobID = try XCTUnwrap(res["job"]?.stringValue)
            await fulfillment(of: [started], timeout: 2)
            host.jobs.cancelAll(reason: "RawBoy Desktop stopped the assistant.")
            let finalOpt = await host.jobs.wait(id: jobID, seconds: 2)
            let final = try XCTUnwrap(finalOpt)
            XCTAssertEqual(final.state, .cancelled)
            XCTAssertTrue(vm.project.transcripts.isEmpty)
        }

        // 3. Opening another project while a job runs cancels it and NEVER writes into the new project.
        do {
            let (vm, host, handler) = makeHarness()
            let p1 = sampleProject()
            vm.use(p1, url: nil, dirty: false)
            let started = expectation(description: "project switch started")
            vm.captioner = FakeCaptioner { _, _, _ in
                started.fulfill()
                try await Task.sleep(nanoseconds: 80_000_000)
                return VideoTranscript(language: "en", words: [VideoWord(from: 0, to: 1, text: "old")])
            }
            let res = try await callObj(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(p1.clips[0].id.uuidString)])
            let jobID = try XCTUnwrap(res["job"]?.stringValue)
            await fulfillment(of: [started], timeout: 2)

            var p2 = VideoProject()
            p2.clips = [VideoClip(path: "/other/new_clip.mov", sourceDuration: 3.0)]
            vm.use(p2, url: nil, dirty: false)

            let finalOpt = await host.jobs.wait(id: jobID, seconds: 2)
            let final = try XCTUnwrap(finalOpt)
            XCTAssertEqual(final.state, .cancelled)
            XCTAssertTrue(vm.project.transcripts.isEmpty, "job must never write into a newly opened project")
        }

        // 4. Deleting a clip while `video_analyse` runs skips the deleted clip and commits only surviving clips.
        do {
            let (vm, host, handler) = makeHarness()
            let p = sampleProject()
            let clip1 = p.clips[0]
            let clip2 = p.clips[1]
            vm.use(p, url: nil, dirty: false)
            let started = expectation(description: "delete clip started")
            let proceed = AsyncGate()
            vm.captioner = FakeCaptioner { url, _, _ in
                if url.path == clip1.path {
                    started.fulfill()
                    await proceed.wait()
                }
                return VideoTranscript(language: "en", words: [VideoWord(from: 0, to: 1, text: url.lastPathComponent)])
            }
            let res = try await callObj(handler, "video_analyse", ["what": .string("transcribe")])
            let jobID = try XCTUnwrap(res["job"]?.stringValue)
            await fulfillment(of: [started], timeout: 2)

            // Delete clip1 while the job is mid-flight.
            vm.edit { $0.clips.removeAll { $0.id == clip1.id } }
            proceed.open()

            let finalOpt = await host.jobs.wait(id: jobID, seconds: 2)
            let final = try XCTUnwrap(finalOpt)
            XCTAssertEqual(final.state, .done)
            XCTAssertNil(vm.project.transcripts[clip1.path], "deleted clip must not receive a transcript")
            XCTAssertNotNil(vm.project.transcripts[clip2.path], "surviving clip must still receive its transcript")
            XCTAssertEqual(final.result?.objectValue?["removed_clips"]?.arrayValue, [.string(clip1.id.uuidString)])
        }
    }

    @MainActor
    private func finished(_ handler: AssistantHandler, _ tool: String, _ args: [String: AssistantJSON] = [:]) async throws -> [String: AssistantJSON] {
        let start = try await callObj(handler, tool, args)
        let job = try XCTUnwrap(start["job"]?.stringValue)
        return try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(job), "seconds": .double(10)])
    }

    func testToolsAskForThePicturesToBeLeftAlone() {
        for name in ["video_timeline", "video_describe"] {
            XCTAssertEqual(AssistantCatalog.spec(named: name)?.description.contains(AssistantCatalog.pictureRule), true, name)
        }
    }

    func testWaitingForAJobTimesOutAndSurvivesCancelling() async throws {
        let jobs = AssistantJobs()
        let idJob = jobs.start(kind: "describe", label: "x") { _, work in
            while !work.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        }
        let otherJob = jobs.start(kind: "transcribe", label: "y") { _, work in
            while !work.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        }
        let (id, other) = (idJob.id, otherJob.id)
        let timedOut = await jobs.wait(id: id, seconds: 0.1)
        XCTAssertEqual(timedOut?.state, .running)

        // Cancelled before it waits, and while it waits: both come back at once.
        for delay in [UInt64(0), 50_000_000] {
            let began = Date()
            let waiting = Task { await jobs.wait(id: id, seconds: 30) }
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
            waiting.cancel()
            _ = await waiting.value
            XCTAssertLessThan(-began.timeIntervalSinceNow, 5)
        }

        // Ends in the moment somebody begins to wait.
        for _ in 0..<40 {
            let quick = jobs.start(kind: "describe", label: "quick") { _, _ in .object([:]) }
            let end = await jobs.wait(id: quick.id, seconds: 5)
            XCTAssertEqual(end?.state, .done)
        }

        jobs.cancelAll(kind: "describe", reason: "test")
        XCTAssertEqual(jobs.snapshot(id: id)?.state, .cancelled)
        XCTAssertEqual(jobs.snapshot(id: other)?.state, .running)
        jobs.cancelAll(reason: "test")
    }

    @MainActor
    func testTranscribingKeepsTheGoodFilesWaitsForADragAndLeavesCorrectedWords() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        let (one, two) = (p.clips[0], p.clips[1])
        vm.use(p, url: nil, dirty: false)
        vm.captioner = FakeCaptioner { url, _, _ in
            if url.path == one.path { throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "No sound"]) }
            return VideoTranscript(language: "en", words: [VideoWord(from: 0, to: 1, text: "new")])
        }

        // In the middle of a drag nothing is written; after it, the words are there and the drag is too.
        vm.beginDrag()
        let start = try await callObj(handler, "video_analyse", ["what": .string("transcribe")])
        let job = try XCTUnwrap(start["job"]?.stringValue)
        let during = await host.jobs.wait(id: job, seconds: 0.5)
        XCTAssertEqual(during?.state, .running)
        XCTAssertTrue(vm.project.transcripts.isEmpty)
        vm.endDrag()
        let ended = await host.jobs.wait(id: job, seconds: 5)
        let done = try XCTUnwrap(ended)
        XCTAssertEqual(done.state, .done)
        XCTAssertNil(vm.project.transcripts[one.path])
        XCTAssertEqual(vm.project.transcripts[two.path]?.words.first?.text, "new")
        XCTAssertEqual(done.result?.objectValue?["failed"]?.arrayValue?.first?.objectValue?["clip"]?.stringValue, one.id.uuidString)

        // Words that are there already (perhaps corrected) stay, unless the language is given.
        vm.edit { $0.transcripts[two.path] = VideoTranscript(language: "en", words: [VideoWord(from: 0, to: 1, text: "corrected")]) }
        _ = await handler.handle(AssistantRequest(id: "k", tool: "video_analyse", arguments: ["what": .string("transcribe"), "clip": .string(two.id.uuidString)]))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(vm.project.transcripts[two.path]?.words.first?.text, "corrected")
        _ = try await finished(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(two.id.uuidString), "language": .string("en")])
        XCTAssertEqual(vm.project.transcripts[two.path]?.words.first?.text, "new")
    }

    @MainActor
    func testNoteIsLeftOutForCoversOfAnythingInThePicture() async throws {
        let (vm, host, handler) = makeHarness()
        let photo = try writeSyntheticPNG(named: "shot.png", width: 640, height: 480)
        host.describer = FakeFrameDescriber(installed: true, replies: ["""
        {"shot":"wide","people":"none","subject":"spread","facing":"none","light":"soft","tone":"cool","sharp":"sharp","exposure":"balanced","setting":"outdoors","activity":"still","note":"Words"}
        """])
        func notes(_ done: [String: AssistantJSON]) -> [String?] {
            (done["result"]?.objectValue?["clips"]?.arrayValue ?? []).flatMap { $0.objectValue?["frames"]?.arrayValue ?? [] }
                .map { $0.objectValue?["description"]?.objectValue?["note"]?.stringValue }
        }
        var p = VideoProject()
        p.width = 640
        p.height = 480
        p.clips = [VideoClip(photo: photo.path, seconds: 4)]
        vm.use(p, url: nil, dirty: false)
        let plain = try await finished(handler, "video_describe")
        XCTAssertEqual(notes(plain), ["Words"])

        // A covered picture laid over an uncovered clip.
        var laid = VideoClip(photo: photo.path, seconds: 4)
        laid.covers = [VideoCover(kind: .blur, track: VideoTrack(points: []))]
        vm.edit { $0.overlays = [VideoOverlay(start: 0, clip: laid)] }
        let over = try await finished(handler, "video_describe")
        XCTAssertEqual(over["state"]?.stringValue, "done")
        XCTAssertEqual(notes(over), [nil])
        XCTAssertEqual(over["result"]?.objectValue?["notes_omitted"]?.arrayValue, [.string(p.clips[0].id.uuidString)])

        host.describeFreely = true
        let freely = try await finished(handler, "video_describe")
        XCTAssertEqual(notes(freely), ["Words"])
    }

    @MainActor
    func testNoMoreThanFourJobsAtOnce() async throws {
        let (vm, host, handler) = makeHarness()
        vm.use(sampleProject(), url: nil, dirty: false)
        vm.captioner = FakeCaptioner { _, _, work in
            while !work.isCancelled { try await Task.sleep(nanoseconds: 10_000_000) }
            throw CancellationError()
        }
        for _ in 0..<AssistantJobs.maxRunning { _ = try await callObj(handler, "video_analyse", ["what": .string("transcribe")]) }
        let more = await callErr(handler, "video_analyse", ["what": .string("transcribe")])
        XCTAssertEqual(more, .app_busy)
        host.jobs.cancelAll(reason: "test")
    }
}

private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let toWake: [CheckedContinuation<Void, Never>] = lock.withLock {
            opened = true
            let list = waiters
            waiters.removeAll()
            return list
        }
        for c in toWake { c.resume() }
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if opened { return true }
                waiters.append(c)
                return false
            }
            if ready { c.resume() }
        }
    }
}
