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
    let approvals: AssistantFolderApprovals
    var mediaFinder: any AssistantMediaFinding = DefaultAssistantMediaFinder()
    let describeCache = FrameDescriptionCache()
    var describer: (any FrameDescribing)?
    var describeFreely = false
    var picturesAllowed = false
    var isAssistantEnabled = true
    var switchToVideoCount = 0
    /** The app's own line and Stop, as `AssistantBridge` uses them. */
    let activity: AssistantActivity
    var isStopped: Bool { activity.isStopped }

    var describeModelInstalled: Bool { describer?.isModelInstalled ?? false }

    init(videoModel: VideoEditorModel, store: UserDefaults = .standard, homeDirectory: String? = nil) {
        self.videoModel = videoModel
        self.approvals = AssistantFolderApprovals(
            store: store,
            homeDirectory: homeDirectory ?? FileManager.default.homeDirectoryForCurrentUser.path
        )
        activity = AssistantActivity(video: videoModel, jobs: jobs, linger: 0.15)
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
    private func makeHarness(
        findMediaMaxEntries: Int = AssistantHandler.defaultFindMediaMaxEntries,
        homeDirectory: String? = nil
    ) -> (VideoEditorModel, FakeAssistantHost, AssistantHandler) {
        let recovery = tempDir.appendingPathComponent("autosave", isDirectory: true)
        let vm = VideoEditorModel(store: store, recovery: recovery)
        let host = FakeAssistantHost(videoModel: vm, store: store, homeDirectory: homeDirectory)
        let handler = AssistantHandler(host: host, findMediaMaxEntries: findMediaMaxEntries)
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
            "video_edit",
            "video_undo",
            "video_show",
            "rawboy_find_media",
            "video_import",
            "video_project",
            "video_export",
            "video_look",
            "video_montage",
            "video_music",
            "photo_state",
            "photo_catalog",
            "photo_edit",
            "photo_undo",
            "photo_export",
            "photo_look",
            "photo_list",
            "photo_describe",
            "photo_rate",
            "photo_rate_undo",
            "photo_open",
            "photo_batch",
            "photo_batch_add",
            "photo_batch_edit",
            "photo_batch_export",
        ])
        XCTAssertEqual(Set(names).count, names.count, "tool names must be unique")
        XCTAssertEqual(Set(names), AssistantHandler.supportedTools, "every catalog tool must have a handler and vice versa")

        let readOnlyTools: Set<String> = [
            "rawboy_status", "video_timeline", "video_catalog", "video_transcript", "video_moments", "video_describe",
            "rawboy_find_media", "video_look",
            "photo_state", "photo_catalog", "photo_look",
            "photo_list", "photo_describe", "photo_batch",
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

        // Reliability warnings and PR 2 trial findings in tool descriptions.
        let describeDesc = AssistantCatalog.spec(named: "video_describe")!.description
        let jobsDesc = AssistantCatalog.spec(named: "rawboy_jobs")!.description
        XCTAssertTrue(describeDesc.contains("may miss or misread"))
        XCTAssertTrue(describeDesc.contains("at most 4"))
        XCTAssertTrue(describeDesc.contains("whole timeline"))
        XCTAssertTrue(jobsDesc.contains("At most 4"))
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
        let unknownTool = await handler.handle(AssistantRequest(id: "4", tool: "video_no_such_tool"))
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
        XCTAssertEqual(notes(plain), ["Words"], "\(plain)")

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

    // MARK: - PR 3: video_edit (all operations, named results, undo, UI invariants)

    @MainActor
    func testVideoEditAllOperationsNamedResultsUIInvariantsAndExactUndo() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        var p = VideoProject()
        p.width = 1920
        p.height = 1080
        p.fps = 30
        let c1 = VideoClip(path: "/clips/a.mov", sourceDuration: 10.0)
        let c2 = VideoClip(path: "/clips/b.mov", sourceDuration: 8.0)
        var photo = VideoClip(photo: "/clips/p.png", seconds: 4.0)
        photo.sourceOut = 4.0
        var holdClip = VideoClip(path: "/clips/a.mov", sourceDuration: 10.0)
        holdClip.sourceIn = 2.0
        holdClip.hold = 2.0
        var music = VideoAudio(path: "/clips/song.wav")
        music.volume = 1.0
        music.fadeIn = 0
        music.fadeOut = 2
        p.clips = [c1, c2, photo, holdClip]
        p.audio = [music]
        p.transcripts[c1.path] = VideoTranscript(language: "en", words: [VideoWord(from: 0, to: 2, text: "Hello")])
        vm.use(p, url: nil, dirty: false)

        // Pin UI state before edit to verify video_edit NEVER touches selected, also, playhead or versionID.
        vm.selected = c2.id
        vm.also = [photo.id]
        vm.seek(to: 3.5)
        let beforeProject = vm.project
        let rev0 = vm.revision

        let editRes = try await callObj(handler, "video_edit", [
            "expected_revision": .int(rev0),
            "label": .string("assemble rough cut"),
            "operations": .array([
                // 0: version ("as": "reel") — must NOT switch vm.versionID!
                .object(["op": .string("version"), "name": .string("Reels 9:16"), "width": .int(1080), "height": .int(1920), "as": .string("reel")]),
                // 1: split c1 at 4.0 ("as": "c1b")
                .object(["op": .string("split"), "clip": .string(c1.id.uuidString), "at": .double(4.0), "as": .string("c1b")]),
                // 2: trim $c1b to [5.0, 9.0]
                .object(["op": .string("trim"), "clip": .string("$c1b"), "from": .double(5.0), "to": .double(9.0)]),
                // 3: move c2 before $c1b
                .object(["op": .string("move"), "clip": .string(c2.id.uuidString), "before": .string("$c1b")]),
                // 4: hide photo in $reel
                .object(["op": .string("hide"), "clip": .string(photo.id.uuidString), "hidden": .bool(true), "version": .string("$reel")]),
                // 5: speed on $c1b (2x + ramp), photo (length 6), holdClip (length 3.5)
                .object(["op": .string("speed"), "clip": .string("$c1b"), "speed": .double(2.0), "ramp": .object(["shape": .string("slowMiddle"), "factor": .double(0.5)])]),
                .object(["op": .string("speed"), "clip": .string(photo.id.uuidString), "length": .double(6.0)]),
                .object(["op": .string("speed"), "clip": .string(holdClip.id.uuidString), "length": .double(3.5)]),
                // 8: transition on c2
                .object(["op": .string("transition"), "clip": .string(c2.id.uuidString), "kind": .string("fade"), "seconds": .double(0.6)]),
                // 9: grade named clip (with source) and all clips (without source)
                .object(["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "source": .string("appleLog"), "exposure_ev": .double(0.5), "contrast": .double(1.15)]),
                .object(["op": .string("grade"), "all": .bool(true), "saturation": .double(1.1), "grain": .double(0.2)]),
                // 11: captions on
                .object(["op": .string("captions"), "on": .bool(true), "style": .string("bold"), "y": .double(0.75), "scale": .double(1.2), "highlight": .bool(true)]),
                // 12: title create ("as": "intro") — gets freeWords & liftOverCaptions
                .object(["op": .string("title"), "text": .string("Welcome"), "style": .string("caption"), "start": .double(0.2), "seconds": .double(3.0), "as": .string("intro")]),
                // 13: title update ($intro)
                .object(["op": .string("title"), "id": .string("$intro"), "text": .string("Welcome!"), "colour": .string("#ffeeaa")]),
                // 14: sound on clip c1 and audio track music
                .object(["op": .string("sound"), "clip": .string(c1.id.uuidString), "volume": .double(0.8), "fade_in": .double(0.3), "fade_out": .double(0.4)]),
                .object(["op": .string("sound"), "id": .string(music.id.uuidString), "volume": .double(0.4), "fade_in": .double(1.0), "fade_out": .double(3.0)]),
                // 16: framing on c1 in $reel
                .object(["op": .string("framing"), "clip": .string(c1.id.uuidString), "version": .string("$reel"), "crop": .object(["zoom": .double(1.5), "center_x": .double(0.4), "center_y": .double(0.6)]), "fill": .string("blur")]),
                // 17: marker add, rename, add+remove
                .object(["op": .string("marker"), "at": .double(1.0), "name": .string("Intro")]),
                .object(["op": .string("marker"), "at": .double(1.0), "name": .string("Opening")]),
                .object(["op": .string("marker"), "at": .double(2.5), "name": .string("Temp")]),
                .object(["op": .string("marker"), "at": .double(2.5), "remove": .bool(true)]),
                // 21: remove holdClip
                .object(["op": .string("remove"), "ids": .array([.string(holdClip.id.uuidString)])]),
            ]),
        ])

        XCTAssertEqual(editRes["revision"]?.intValue, rev0 + 1)
        XCTAssertEqual(editRes["label"]?.stringValue, "Claude: assemble rough cut")
        XCTAssertEqual(editRes["changed"]?.boolValue, true)
        XCTAssertEqual(vm.undoLabel, "Claude: assemble rough cut")
        XCTAssertTrue(vm.canUndoAssistant)

        // UI state untouched by video_edit!
        XCTAssertEqual(vm.selected, c2.id)
        XCTAssertEqual(vm.also, [photo.id])
        XCTAssertEqual(vm.currentTime, 3.5, accuracy: 1e-6)
        XCTAssertNil(vm.versionID, "version op must NOT switch active versionID")

        // Verify named results and exact edited state.
        let named = try XCTUnwrap(editRes["named"]?.objectValue)
        let reelID = try XCTUnwrap(named["reel"]?.stringValue.flatMap(UUID.init))
        let c1bID = try XCTUnwrap(named["c1b"]?.stringValue.flatMap(UUID.init))
        let introID = try XCTUnwrap(named["intro"]?.stringValue.flatMap(UUID.init))

        XCTAssertEqual(vm.project.clips.map(\.id), [c1.id, c2.id, c1bID, photo.id])
        XCTAssertEqual(vm.project.clips[0].sourceIn, 0, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[0].sourceOut, 4, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[0].grade.source, .appleLog)
        XCTAssertEqual(vm.project.clips[0].grade.exposureEv, 0.5, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[0].grade.saturation, 1.1, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[0].volume, 0.8, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[1].transition, VideoTransition(kind: .fade, duration: 0.6))
        XCTAssertEqual(vm.project.clips[2].sourceIn, 5, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[2].sourceOut, 9, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[2].speed, 2.0, accuracy: 1e-6)
        XCTAssertEqual(vm.project.clips[2].ramp?.shape, .slowMiddle)
        XCTAssertEqual(vm.project.clips[3].duration, 6.0, accuracy: 1e-6)
        XCTAssertEqual(vm.project.audio[0].volume, 0.4, accuracy: 1e-6)
        XCTAssertEqual(vm.project.audio[0].fadeOut, 3.0, accuracy: 1e-6)
        XCTAssertEqual(vm.project.captions.burnIn, true)
        XCTAssertEqual(vm.project.captions.style, .bold)
        XCTAssertEqual(vm.project.captions.y, 0.75, accuracy: 1e-6)
        XCTAssertEqual(vm.project.markers, [VideoMarker(time: 1.0, name: "Opening")])
        let createdTitle = try XCTUnwrap(vm.project.titles.first { $0.id == introID })
        XCTAssertEqual(createdTitle.text, "Welcome!")
        XCTAssertEqual(createdTitle.colour, "#FFEEAA")
        // Title style `.caption` starts at y = 0.9, so liftOverCaptions/freeWords lifted it above captions in upright version.
        let reelProj = vm.project.applied(reelID)
        XCTAssertEqual(reelProj.width, 1080)
        XCTAssertEqual(reelProj.height, 1920)
        XCTAssertTrue(reelProj.clips[3].hidden)
        XCTAssertEqual(reelProj.clips[0].crop, VideoCrop(zoom: 1.5, centerX: 0.4, centerY: 0.6))
        XCTAssertEqual(reelProj.clips[0].fill, .blur)

        // One video_undo restores the ENTIRE project bit-for-bit!
        let undoRes = try await callObj(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(undoRes["undone"]?.stringValue, "Claude: assemble rough cut")
        XCTAssertEqual(undoRes["revision"]?.intValue, rev0 + 2)
        XCTAssertEqual(undoRes["can_undo_more"]?.boolValue, false)
        XCTAssertEqual(vm.project, beforeProject)
    }

    @MainActor
    func testKeepRangesSpeedRampCoversVersionTransitionAndCarry() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        var p = VideoProject()
        p.fps = 30
        var c1 = VideoClip(path: "/clips/talk.mov", sourceDuration: 12.0)
        c1.sourceIn = 1.0
        c1.sourceOut = 11.0
        c1.speed = 2.0
        c1.setRamp(.slowMiddle, factor: 0.5)
        let cover = VideoCover(kind: .blur, track: VideoTrack(points: [
            VideoTrackPoint(t: 0.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
            VideoTrackPoint(t: 12.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
        ]))
        c1.covers = [cover]
        c1.searched = VideoCoverSearch(parts: [.face], from: 0.0, to: 12.0)

        var c2 = VideoClip(path: "/clips/end.mov", sourceDuration: 4.0)
        c2.transition = VideoTransition(kind: .fade, duration: 0.5)

        p.clips = [c1, c2]
        let v = p.addVersion(name: "Square", width: 1080, height: 1080)
        p.setFraming(c1.id, in: v.id) { $0.crop = VideoCrop(zoom: 1.8, centerX: 0.3, centerY: 0.4) }
        let c2OriginalStart = p.starts[1]
        p.titles = [VideoTitle(start: c2OriginalStart + 1.0, text: "End card", style: .plain)]
        p.markers = [VideoMarker(time: c2OriginalStart + 0.5, name: "Outro")]
        vm.use(p, url: nil, dirty: false)
        let before = vm.project

        // Keep unsorted, overlapping/touching ranges: [7, 10] and [1, 3] + [3, 4.5] -> merged [[1, 4.5], [7, 10]].
        let res = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("cut pause"),
            "operations": .array([
                .object([
                    "op": .string("keep_ranges"),
                    "clip": .string(c1.id.uuidString),
                    "ranges": .array([
                        .array([.double(7.0), .double(10.0)]),
                        .array([.double(1.0), .double(3.0)]),
                        .array([.double(3.0), .double(4.5)]),
                    ]),
                ]),
            ]),
        ])

        let parts = try XCTUnwrap(res["results"]?.arrayValue?.first?.objectValue?["parts"]?.arrayValue)
        XCTAssertEqual(parts.count, 2)
        // First kept part starts at original sourceIn (1.0), so it keeps c1.id!
        XCTAssertEqual(parts[0].arrayValue?[0].stringValue, c1.id.uuidString)
        XCTAssertEqual(parts[0].arrayValue?[1].doubleValue ?? -1, 1.0, accuracy: 1e-3)
        XCTAssertEqual(parts[0].arrayValue?[2].doubleValue ?? -1, 4.5, accuracy: 1e-3)

        let secondID = try XCTUnwrap(parts[1].arrayValue?[0].stringValue.flatMap(UUID.init))
        XCTAssertNotEqual(secondID, c1.id)
        XCTAssertEqual(parts[1].arrayValue?[1].doubleValue ?? -1, 7.0, accuracy: 1e-3)
        XCTAssertEqual(parts[1].arrayValue?[2].doubleValue ?? -1, 10.0, accuracy: 1e-3)

        XCTAssertEqual(vm.project.clips.count, 3)
        // Both kept parts keep ramp, speed, covers, and version framing!
        for k in 0..<2 {
            XCTAssertEqual(vm.project.clips[k].speed, 2.0, accuracy: 1e-6)
            XCTAssertEqual(vm.project.clips[k].ramp, c1.ramp)
            XCTAssertEqual(vm.project.clips[k].covers, [cover])
            XCTAssertEqual(vm.project.applied(v.id).clips[k].crop, VideoCrop(zoom: 1.8, centerX: 0.3, centerY: 0.4))
        }
        // Neighbour c2 keeps its transition overlapping the last kept part.
        XCTAssertEqual(vm.project.clips[2].id, c2.id)
        XCTAssertEqual(vm.project.clips[2].transition, VideoTransition(kind: .fade, duration: 0.5))
        XCTAssertGreaterThan(vm.project.overlap(2), 0)

        // Title and marker on c2 were carried to c2's new timeline start!
        let c2NewStart = vm.project.starts[2]
        XCTAssertLessThan(c2NewStart, c2OriginalStart)
        XCTAssertEqual(vm.project.titles[0].start, c2NewStart + 1.0, accuracy: 1e-3)
        XCTAssertEqual(vm.project.markers[0].time, c2NewStart + 0.5, accuracy: 1e-3)

        // Undo restores everything exactly.
        vm.undo()
        XCTAssertEqual(vm.project, before)

        // When first kept range does NOT start at sourceIn, it gets a NEW id (original clip id is discarded).
        let res2 = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("keep middle"),
            "operations": .array([
                .object([
                    "op": .string("keep_ranges"),
                    "clip": .string(c1.id.uuidString),
                    "ranges": .array([.array([.double(2.0), .double(5.0)])]),
                    "as": .string("mid"),
                ]),
            ]),
        ])
        let midID = try XCTUnwrap(res2["named"]?.objectValue?["mid"]?.stringValue.flatMap(UUID.init))
        XCTAssertNotEqual(midID, c1.id)
        XCTAssertEqual(vm.project.clips[0].id, midID)
        XCTAssertEqual(vm.project.clips[0].sourceIn, 2.0, accuracy: 1e-3)
        XCTAssertEqual(vm.project.clips[0].sourceOut, 5.0, accuracy: 1e-3)

        // Error cases for keep_ranges: out-of-range (no clamping!), too short (< minimumClip), photo, freeze frame.
        vm.use(before, url: nil, dirty: false)
        var photoProj = before
        let ph = VideoClip(photo: "/p.png", seconds: 4)
        var hz = VideoClip(path: "/h.mov", sourceDuration: 5)
        hz.hold = 2
        photoProj.clips.append(contentsOf: [ph, hz])
        vm.use(photoProj, url: nil, dirty: false)

        let outOfRange = await handler.handle(AssistantRequest(id: "kr1", tool: "video_edit", arguments: [
            "expected_revision": .int(vm.revision), "label": .string("bad"),
            "operations": .array([.object(["op": .string("keep_ranges"), "clip": .string(c1.id.uuidString), "ranges": .array([.array([.double(0.5), .double(3.0)])])])]),
        ]))
        XCTAssertEqual(outOfRange.error?.code, .invalid)
        XCTAssertTrue(outOfRange.error?.message.contains("Operation 0") == true)

        // At 2x speed, 0.04s source = 0.02s timeline < 1/30s (0.033s) -> rejected!
        let tooShort = await handler.handle(AssistantRequest(id: "kr2", tool: "video_edit", arguments: [
            "expected_revision": .int(vm.revision), "label": .string("short"),
            "operations": .array([.object(["op": .string("keep_ranges"), "clip": .string(c1.id.uuidString), "ranges": .array([.array([.double(1.0), .double(1.04)])])])]),
        ]))
        XCTAssertEqual(tooShort.error?.code, .invalid)
        XCTAssertTrue(tooShort.error?.message.contains("Operation 0") == true)

        let onPhoto = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("photo"),
            "operations": .array([.object(["op": .string("keep_ranges"), "clip": .string(ph.id.uuidString), "ranges": .array([.array([.double(0), .double(2)])])])]),
        ])
        XCTAssertEqual(onPhoto, .invalid)

        let onHold = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("hold"),
            "operations": .array([.object(["op": .string("keep_ranges"), "clip": .string(hz.id.uuidString), "ranges": .array([.array([.double(0), .double(1)])])])]),
        ])
        XCTAssertEqual(onHold, .invalid)
    }

    @MainActor
    func testVideoEditInvalidMiddleOperationNamesIndexAndChangesNothing() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        let c1 = p.clips[0], c2 = p.clips[1]
        vm.use(p, url: nil, dirty: false)
        let before = vm.project
        let rev = vm.revision

        // 1. Unknown id in remove at operation 1 -> error names "Operation 1", nothing changes.
        let r1 = await handler.handle(AssistantRequest(id: "e1", tool: "video_edit", arguments: [
            "expected_revision": .int(rev),
            "label": .string("bad remove"),
            "operations": .array([
                .object(["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "exposure_ev": .double(0.5)]),
                .object(["op": .string("remove"), "ids": .array([.string(UUID().uuidString)])]),
            ]),
        ]))
        XCTAssertEqual(r1.error?.code, .not_found)
        XCTAssertTrue(r1.error?.message.contains("Operation 1") == true)
        XCTAssertEqual(vm.project, before)
        XCTAssertEqual(vm.revision, rev)

        // 2. Undefined $name at operation 1 -> error names "Operation 1", nothing changes.
        let r2 = await handler.handle(AssistantRequest(id: "e2", tool: "video_edit", arguments: [
            "expected_revision": .int(rev),
            "label": .string("undef ref"),
            "operations": .array([
                .object(["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "exposure_ev": .double(0.5)]),
                .object(["op": .string("move"), "clip": .string("$missing"), "to_end": .bool(true)]),
            ]),
        ]))
        XCTAssertEqual(r2.error?.code, .not_found)
        XCTAssertTrue(r2.error?.message.contains("Operation 1") == true)
        XCTAssertEqual(vm.project, before)

        // 3. Duplicate "as" name at operation 1 -> error names "Operation 1", nothing changes.
        let r3 = await handler.handle(AssistantRequest(id: "e3", tool: "video_edit", arguments: [
            "expected_revision": .int(rev),
            "label": .string("dup as"),
            "operations": .array([
                .object(["op": .string("version"), "name": .string("A"), "width": .int(1080), "height": .int(1920), "as": .string("v")]),
                .object(["op": .string("version"), "name": .string("B"), "width": .int(1080), "height": .int(1080), "as": .string("v")]),
            ]),
        ]))
        XCTAssertEqual(r3.error?.code, .invalid)
        XCTAssertTrue(r3.error?.message.contains("Operation 1") == true)
        XCTAssertEqual(vm.project, before)

        // 4. Referencing a clip removed by an earlier operation -> error names "Operation 1", nothing changes.
        let r4 = await handler.handle(AssistantRequest(id: "e4", tool: "video_edit", arguments: [
            "expected_revision": .int(rev),
            "label": .string("use removed"),
            "operations": .array([
                .object(["op": .string("remove"), "ids": .array([.string(c2.id.uuidString)])]),
                .object(["op": .string("grade"), "clips": .array([.string(c2.id.uuidString)]), "exposure_ev": .double(0.2)]),
            ]),
        ]))
        XCTAssertEqual(r4.error?.code, .not_found)
        XCTAssertTrue(r4.error?.message.contains("Operation 1") == true)
        XCTAssertEqual(vm.project, before)
    }

    @MainActor
    func testVideoEditRangesSourceRuleAndLabelSanitization() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        let c1 = p.clips[0], c2 = p.clips[1], music = p.audio[0]
        vm.use(p, url: nil, dirty: false)
        let rev = vm.revision

        let badOps: [[String: AssistantJSON]] = [
            ["op": .string("speed"), "clip": .string(c1.id.uuidString), "speed": .double(25.0)],
            ["op": .string("speed"), "clip": .string(c1.id.uuidString), "speed": .double(0.05)],
            ["op": .string("speed"), "clip": .string(c1.id.uuidString), "length": .double(0.01)],
            ["op": .string("speed"), "clip": .string(c1.id.uuidString), "ramp": .object(["shape": .string("slowMiddle"), "factor": .double(9.0)])],
            ["op": .string("sound"), "clip": .string(c1.id.uuidString), "volume": .double(2.0)],
            ["op": .string("sound"), "clip": .string(c1.id.uuidString), "fade_in": .double(6.0)],
            ["op": .string("sound"), "id": .string(music.id.uuidString), "fade_out": .double(12.0)],
            ["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "exposure_ev": .double(4.0)],
            ["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "contrast": .double(0.2)],
            ["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "saturation": .double(3.0)],
            ["op": .string("grade"), "all": .bool(true), "source": .string("appleLog")],
            ["op": .string("transition"), "clip": .string(c2.id.uuidString), "kind": .string("fade"), "seconds": .double(5.0)],
            ["op": .string("transition"), "clip": .string(c1.id.uuidString), "kind": .string("fade")],
            ["op": .string("framing"), "clip": .string(c1.id.uuidString), "crop": .object(["zoom": .double(5.0)])],
            ["op": .string("title"), "text": .string("Hi"), "style": .string("plain"), "start": .double(0), "seconds": .double(30.0)],
            ["op": .string("captions"), "on": .bool(true), "y": .double(0.01)],
            ["op": .string("version"), "name": .string("Odd"), "width": .int(1081), "height": .int(1920)],
        ]
        for (i, op) in badOps.enumerated() {
            let err = await callErr(handler, "video_edit", [
                "expected_revision": .int(rev),
                "label": .string("range test \(i)"),
                "operations": .array([.object(op)]),
            ])
            XCTAssertEqual(err, .invalid, "case \(i) (\(op["op"] ?? .null)) must be rejected")
        }
        XCTAssertEqual(vm.revision, rev)

        // Label with newlines and control characters is cleaned; overly long or empty labels are rejected.
        let badLong = await callErr(handler, "video_edit", [
            "expected_revision": .int(rev),
            "label": .string(String(repeating: "a", count: 81)),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(badLong, .invalid)

        let badEmpty = await callErr(handler, "video_edit", [
            "expected_revision": .int(rev),
            "label": .string("\n\t\u{0007}  "),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(badEmpty, .invalid)

        let cleaned = try await callObj(handler, "video_edit", [
            "expected_revision": .int(rev),
            "label": .string("cut\n14\r\tpauses\u{0007}!"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(cleaned["label"]?.stringValue, "Claude: cut 14 pauses!")
        XCTAssertEqual(vm.undoLabel, "Claude: cut 14 pauses!")
    }

    // MARK: - PR 3: Section 7 Cover Protection

    @MainActor
    func testCoverProtectionAcrossEveryOperationAndVersion() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }

        var p = VideoProject()
        p.fps = 30
        var c1 = VideoClip(path: "/clips/covered.mov", sourceDuration: 10.0)
        c1.sourceIn = 2.0
        c1.sourceOut = 8.0
        let cover = VideoCover(kind: .blur, track: VideoTrack(points: [
            VideoTrackPoint(t: 2.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
            VideoTrackPoint(t: 8.0, x: 0.5, y: 0.5, w: 0.2, h: 0.2),
        ]))
        c1.covers = [cover]
        c1.searched = VideoCoverSearch(parts: [.face], from: 2.0, to: 8.0)

        let c2 = VideoClip(path: "/clips/plain.mov", sourceDuration: 5.0)
        p.clips = [c1, c2]
        p.autoCover = VideoAutoCover(search: .faces, look: VideoCover(kind: .blur, track: VideoTrack(points: [])), bareOnly: false, detection: 70)
        let ver = p.addVersion(name: "Reels", width: 1080, height: 1920)
        vm.use(p, url: nil, dirty: false)
        let before = vm.project

        // 1. Unknown cover/Auto Cover/Detection/coversShown fields are rejected on every op.
        for op: [String: AssistantJSON] in [
            ["op": .string("grade"), "clips": .array([.string(c1.id.uuidString)]), "exposure_ev": .double(0.1), "covers_shown": .bool(false)],
            ["op": .string("version"), "name": .string("X"), "width": .int(1080), "height": .int(1920), "covers_shown": .bool(false)],
            ["op": .string("framing"), "clip": .string(c1.id.uuidString), "fill": .string("blur"), "auto_cover": .null],
            ["op": .string("captions"), "on": .bool(false), "detection": .int(0)],
            ["op": .string("hide"), "clip": .string(c1.id.uuidString), "hidden": .bool(true), "bare_only": .bool(true)],
        ] {
            let err = await callErr(handler, "video_edit", [
                "expected_revision": .int(vm.revision), "label": .string("try cover field"),
                "operations": .array([.object(op)]),
            ])
            XCTAssertEqual(err, .invalid)
        }

        // 2. Trying to remove a cover UUID directly is refused with not_allowed.
        let rmCov = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("remove cover"),
            "operations": .array([.object(["op": .string("remove"), "ids": .array([.string(cover.id.uuidString)])])]),
        ])
        XCTAssertEqual(rmCov, .not_allowed)

        // 3. Trimming a covered clip LONGER past its cover's [2, 8] span is refused with not_allowed.
        let extLeft = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("extend left"),
            "operations": .array([.object(["op": .string("trim"), "clip": .string(c1.id.uuidString), "from": .double(1.0)])]),
        ])
        XCTAssertEqual(extLeft, .not_allowed)

        let extRight = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("extend right"),
            "operations": .array([.object(["op": .string("trim"), "clip": .string(c1.id.uuidString), "to": .double(9.0)])]),
        ])
        XCTAssertEqual(extRight, .not_allowed)

        // 4. A transition lays the used parts of two clips over each other and shows nothing beyond them: a cover that follows
        // something for a part of its clip only is no reason to refuse one, and stays as it is.
        var partialProj = p
        partialProj.clips[0].sourceIn = 1.0
        partialProj.clips[0].sourceOut = 9.0
        vm.use(partialProj, url: nil, dirty: false)
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("transition"),
            "operations": .array([.object(["op": .string("transition"), "clip": .string(c2.id.uuidString), "kind": .string("fade"), "seconds": .double(0.5)])]),
        ])
        XCTAssertEqual(vm.project.clips[0].covers, [cover])
        XCTAssertEqual(vm.project.duration, partialProj.duration - 0.5, accuracy: 1e-9)

        // 5. Safe operations on covered footage (trim shorter, split, speed, move, hide, reframe, transition within cover range) ALL succeed and keep covers identical!
        vm.use(before, url: nil, dirty: false)
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("safe edits on covered clip"),
            "operations": .array([
                .object(["op": .string("trim"), "clip": .string(c1.id.uuidString), "from": .double(2.5), "to": .double(7.5)]),
                .object(["op": .string("split"), "clip": .string(c1.id.uuidString), "at": .double(5.0), "as": .string("half2")]),
                .object(["op": .string("speed"), "clip": .string("$half2"), "speed": .double(1.5)]),
                .object(["op": .string("framing"), "clip": .string(c1.id.uuidString), "version": .string(ver.id.uuidString), "crop": .object(["zoom": .double(2.0)])]),
                .object(["op": .string("hide"), "clip": .string("$half2"), "hidden": .bool(true), "version": .string(ver.id.uuidString)]),
                .object(["op": .string("transition"), "clip": .string(c2.id.uuidString), "kind": .string("fade"), "seconds": .double(0.5)]),
            ]),
        ])
        XCTAssertEqual(vm.project.clips[0].covers, [cover])
        XCTAssertEqual(vm.project.clips[1].covers, [cover])
        XCTAssertEqual(vm.project.autoCover, before.autoCover)
        XCTAssertTrue(vm.project.coversShown)
        XCTAssertTrue(vm.project.versions[0].coversShown)

        // 6. Cutting away a covered clip completely (remove) IS allowed.
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("remove covered clip"),
            "operations": .array([.object(["op": .string("remove"), "ids": .array([.string(c1.id.uuidString)])])]),
        ])
        XCTAssertFalse(vm.project.clips.contains { $0.id == c1.id })

        // 7. Direct unit tests on AssistantEdits.verifyCovers for every mutation kind.
        let lineage = Dictionary(uniqueKeysWithValues: before.clips.map { ($0.id, $0) })
        let mutations: [(String, (inout VideoProject) -> Void)] = [
            ("autoCover off", { $0.autoCover = nil }),
            ("lower detection", { $0.autoCover?.detection = 50 }),
            ("toggle bareOnly", { $0.autoCover?.bareOnly = true }),
            ("main coversShown off", { $0.coversShown = false }),
            ("version coversShown off", { $0.versions[0].coversShown = false }),
            ("new version coversShown off", { var nv = VideoVersion(name: "Sneaky", width: 1080, height: 1080); nv.coversShown = false; $0.versions.append(nv) }),
            ("remove cover", { $0.clips[0].covers.removeAll() }),
            ("shrink cover", { $0.clips[0].covers[0].size = 0.8 }),
            ("move cover", { $0.clips[0].covers[0].track.points[0].x = 0.1 }),
            ("change cover look", { $0.clips[0].covers[0].kind = .leak }),
            ("modify cover on hidden clip", { $0.clips[0].hidden = true; $0.clips[0].covers[0].size = 0.7 }),
        ]
        for (name, mutate) in mutations {
            var tampered = before
            mutate(&tampered)
            XCTAssertThrowsError(try AssistantEdits.verifyCovers(before: before, after: tampered, lineage: lineage, opIndex: 0), "\(name) must be refused") { err in
                XCTAssertEqual((err as? AssistantError)?.code, .not_allowed, name)
            }
        }
    }

    // MARK: - PR 3: video_undo, video_show, stale revision, dragging, visible status & Stop

    @MainActor
    func testVideoUndoOwnershipStaleAndDragWaiting() async throws {
        let recovery = tempDir.appendingPathComponent("drag-autosave", isDirectory: true)
        let vm = VideoEditorModel(store: store, recovery: recovery)
        let host = FakeAssistantHost(videoModel: vm)
        let handler = AssistantHandler(host: host, dragWaitSeconds: 0.25)

        vm.use(sampleProject(), url: nil, dirty: false)
        let c1 = vm.project.clips[0]

        // Nothing to undo -> invalid.
        let emptyUndo = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(emptyUndo, .invalid)

        // User edit -> video_undo refuses (not Claude's step).
        vm.edit { $0.fadeIn = 0.5 }
        XCTAssertFalse(vm.canUndoAssistant)
        let userStep = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(userStep, .not_allowed)

        // Claude edit -> video_undo succeeds; second video_undo refuses (back to user step).
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("trim start"),
            "operations": .array([.object(["op": .string("trim"), "clip": .string(c1.id.uuidString), "from": .double(2.0)])]),
        ])
        let staleEdit = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision - 1),
            "label": .string("stale"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(staleEdit, .stale)

        let staleUndo = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision - 1)])
        XCTAssertEqual(staleUndo, .stale)

        let undone = try await callObj(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(undone["can_undo_more"]?.boolValue, false)
        XCTAssertEqual(vm.project.clips[0].sourceIn, 1.0004, accuracy: 1e-4)

        let afterUndo = await callErr(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(afterUndo, .not_allowed)

        // While dragging: times out with app_busy if drag doesn't end within dragWaitSeconds.
        vm.beginDrag()
        let busyDrag = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("during drag"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(busyDrag, .app_busy)
        vm.cancelDrag()

        // Drag that finishes before timeout lets the edit proceed cleanly.
        vm.beginDrag()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            vm.cancelDrag()
        }
        let afterDrag = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("after drag"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.5), "name": .string("Beat")])]),
        ])
        XCTAssertEqual(afterDrag["changed"]?.boolValue, true)
    }

    @MainActor
    func testVideoShowSelectsAndSeeksWithoutChangingRevision() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = sampleProject()
        p.clips[0].speed = 2.0
        vm.use(p, url: nil, dirty: false)
        let c1 = p.clips[0], c2 = p.clips[1]
        let rev = vm.revision

        let shown1 = try await callObj(handler, "video_show", ["clip": .string(c1.id.uuidString), "at": .double(5.0)])
        XCTAssertEqual(vm.selected, c1.id)
        XCTAssertEqual(vm.currentTime, c1.offset(ofSource: 5.0), accuracy: 1e-3)
        XCTAssertEqual(shown1["timeline_time"]?.doubleValue ?? -1, c1.offset(ofSource: 5.0), accuracy: 1e-3)
        XCTAssertEqual(vm.revision, rev, "video_show must not bump revision")
        XCTAssertFalse(vm.canUndo)

        // Default `at` seeks to clip start.
        _ = try await callObj(handler, "video_show", ["clip": .string(c2.id.uuidString)])
        XCTAssertEqual(vm.selected, c2.id)
        XCTAssertEqual(vm.currentTime, vm.shown.starts[1], accuracy: 1e-3)

        // Invalid `at` outside source range and unknown clip id.
        let badAt = await callErr(handler, "video_show", ["clip": .string(c1.id.uuidString), "at": .double(99.0)])
        XCTAssertEqual(badAt, .invalid)
        let badClip = await callErr(handler, "video_show", ["clip": .string(UUID().uuidString)])
        XCTAssertEqual(badClip, .not_found)
        let badExtra = await callErr(handler, "video_show", ["clip": .string(c1.id.uuidString), "extra": .bool(true)])
        XCTAssertEqual(badExtra, .invalid)
    }

    @MainActor
    func testVisibleLineAndStopCancelsJobsAbortsWaitingEditAndRefusesUntilAllowed() async throws {
        let recovery = tempDir.appendingPathComponent("stop-autosave", isDirectory: true)
        let vm = VideoEditorModel(store: store, recovery: recovery)
        let host = FakeAssistantHost(videoModel: vm)
        let handler = AssistantHandler(host: host, dragWaitSeconds: 2.0)

        let p = sampleProject()
        vm.use(p, url: nil, dirty: false)
        let before = vm.project

        // 1. Running background job updates Video window's visible status line; Stop cancels it and sets .stopped.
        let started = expectation(description: "job started")
        vm.captioner = FakeCaptioner { _, _, work in
            started.fulfill()
            while !work.isCancelled { try await Task.sleep(nanoseconds: 15_000_000) }
            throw CancellationError()
        }
        let jobStart = try await callObj(handler, "video_analyse", ["what": .string("transcribe"), "clip": .string(p.clips[0].id.uuidString)])
        let jobID = try XCTUnwrap(jobStart["job"]?.stringValue)
        await fulfillment(of: [started], timeout: 2)
        // Let onChange task flush on MainActor.
        try await Task.sleep(nanoseconds: 30_000_000)
        if case .working(let line) = vm.assistantStatus {
            XCTAssertTrue(line.hasPrefix("Claude: "), "unexpected status line: \(line)")
        } else {
            XCTFail("expected .working status while job runs, got \(String(describing: vm.assistantStatus))")
        }

        // Click Stop in the Video window.
        vm.onStopAssistant?()
        XCTAssertEqual(vm.assistantStatus, .stopped)
        let jobFinal = await host.jobs.wait(id: jobID, seconds: 2)
        XCTAssertEqual(jobFinal?.state, .cancelled)
        XCTAssertTrue(vm.project.transcripts.isEmpty)

        // All further calls are refused while stopped.
        let refusedStatus = await callErr(handler, "rawboy_status")
        XCTAssertEqual(refusedStatus, .not_allowed)
        let refusedEdit = await callErr(handler, "video_edit", [
            "expected_revision": .int(vm.revision),
            "label": .string("blocked"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(refusedEdit, .not_allowed)

        // Click Allow Again -> status clears and calls work again.
        vm.onAllowAssistant?()
        XCTAssertNil(vm.assistantStatus)
        _ = try await callObj(handler, "rawboy_status")

        // 2. Stop during a waiting video_edit (held by drag): visible line shows label, Stop aborts cleanly with nothing changed.
        vm.beginDrag()
        let editTask = Task { @MainActor in
            await handler.handle(AssistantRequest(id: "s1", tool: "video_edit", arguments: [
                "expected_revision": .int(vm.revision),
                "label": .string("cutting 14 pauses"),
                "operations": .array([.object(["op": .string("marker"), "at": .double(1.0), "name": .string("ShouldNotApply")])]),
            ]))
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        // The line would push the timeline down under the mouse: it waits for the drag to end.
        XCTAssertNil(vm.assistantStatus)

        vm.onStopAssistant?()
        let resp = await editTask.value
        vm.cancelDrag()
        XCTAssertEqual(resp.error?.code, .not_allowed)
        XCTAssertTrue(resp.error?.message.contains("nothing changed") == true)
        XCTAssertEqual(vm.project, before, "stopped edit must not mutate the project")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(vm.assistantStatus, .stopped)

        // 3. After an edit the line stays for a moment, so that it can be read and Stop be pressed.
        vm.onAllowAssistant?()
        _ = try await callObj(handler, "video_edit", [
            "expected_revision": .int(vm.revision), "label": .string("mark the start"),
            "operations": .array([.object(["op": .string("marker"), "at": .double(1.0)])]),
        ])
        XCTAssertEqual(vm.assistantStatus, .working("Claude: mark the start"))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(vm.assistantStatus)
    }

    /** The preview and a described frame ask for it at the same moment on a Mac that hasn't made it yet. */
    @MainActor
    func testTheClipUnderPhotosIsThereForAllWhoAskAtOnce() async throws {
        let folder = tempDir.appendingPathComponent("filler", isDirectory: true)
        var asked: [Task<Bool, Never>] = []
        for _ in 0..<60 {
            asked.append(Task { await VideoFiller.media(in: folder) != nil })
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        for one in asked {
            let got = await one.value
            XCTAssertTrue(got)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["video-filler-v1.mov"])
    }

    func testTheClientIsToldEveryOperationsFieldsAndValues() throws {
        XCTAssertEqual(AssistantEditSchema.operations.count, AssistantEdits.allowedOps.count)
        for op in AssistantEdits.allowedOps {
            XCTAssertThrowsError(try AssistantEdits.apply([.object(["op": .string(op), "no_such_field": .int(1)])], to: sampleProject())) { e in
                XCTAssertEqual((e as? AssistantError)?.allowed, AssistantEditSchema.fields[op], op)
            }
        }
        func values(_ op: String, _ path: String...) -> [String] {
            var at: AssistantJSON? = AssistantEditSchema.operations.first {
                $0.objectValue?["properties"]?.objectValue?["op"]?.objectValue?["enum"] == .array([.string(op)])
            }
            for name in path { at = at?.objectValue?["properties"]?.objectValue?[name] }
            return at?.objectValue?["enum"]?.arrayValue?.compactMap(\.stringValue) ?? []
        }
        XCTAssertEqual(values("speed", "ramp", "shape"), ["none"] + VideoRampShape.allCases.map(\.rawValue))
        XCTAssertEqual(values("transition", "kind"), VideoTransitionKind.allCases.map(\.rawValue))
        XCTAssertEqual(values("grade", "source"), VideoSourceFormat.allCases.map(\.rawValue))
        XCTAssertEqual(values("grade", "kind"), VideoLookKind.allCases.map(\.rawValue))
        XCTAssertEqual(values("title", "style"), VideoTitleStyle.allCases.map(\.rawValue))
        XCTAssertEqual(values("title", "move"), VideoTitleMove.allCases.map(\.rawValue))
        XCTAssertEqual(values("framing", "fill"), VideoFill.allCases.map(\.rawValue))
        XCTAssertEqual(values("captions", "style"), VideoCaptionStyle.allCases.map(\.rawValue))
        XCTAssertEqual(values("auto_cover", "parts"), VideoAutoCover.searches.map(\.rawValue))
        XCTAssertEqual(values("auto_cover", "look"), VideoCoverKind.allCases.map(\.rawValue))
    }

    func testWhatLiesOverTheClipsMovesWithEachOperation() throws {
        var p = VideoProject()
        p.fps = 30
        let a = VideoClip(path: "/clips/a.mov", sourceDuration: 10), b = VideoClip(path: "/clips/b.mov", sourceDuration: 10)
        p.clips = [a, b]
        p.titles = [VideoTitle(start: 12, text: "Old", style: .plain)]
        p.markers = [VideoMarker(time: 15, name: "old")]
        let cut: AssistantJSON = .object(["op": .string("trim"), "clip": .string(a.id.uuidString), "to": .double(6)])
        func marker(_ at: Double) -> AssistantJSON { .object(["op": .string("marker"), "at": .double(at), "name": .string("new")]) }
        func title(_ at: Double) -> AssistantJSON {
            .object(["op": .string("title"), "text": .string("New"), "style": .string("plain"), "start": .double(at), "seconds": .double(1)])
        }

        // Before the cut a time means the timeline as it was, after it the shorter one; what was there moves either way.
        for ops in [[marker(13), title(13), cut], [cut, marker(9), title(9)]] {
            let q = try AssistantEdits.apply(ops, to: p).project
            XCTAssertEqual(q.markers.map(\.time), [9, 11])
            XCTAssertEqual(q.markers.map(\.name), ["new", "old"])
            XCTAssertEqual(q.titles.map(\.start), [8, 9])
        }
        // Past the end nobody would see them.
        for op in [marker(17), title(17)] {
            XCTAssertThrowsError(try AssistantEdits.apply([cut, op], to: p)) { XCTAssertEqual(($0 as? AssistantError)?.code, .invalid) }
        }
    }

    @MainActor
    func testAnEditThatIsOvertakenChangesNothingAndLosesNothing() async throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        var p = VideoProject()
        p.clips = (0..<60).map { VideoClip(path: "/clips/\($0).mov", sourceDuration: 20) }
        vm.use(p, url: nil, dirty: false)
        let ids = p.clips.map(\.id)
        func cutAll() -> Task<AssistantResponse, Never> {
            let args: [String: AssistantJSON] = [
                "expected_revision": .int(vm.revision), "label": .string("cut"),
                "operations": .array(ids.map { .object(["op": .string("trim"), "clip": .string($0.uuidString), "to": .double(5)]) }),
            ]
            return Task { await handler.handle(AssistantRequest(id: "x", tool: "video_edit", arguments: args)) }
        }

        // What the background finds out while the edit is worked out stays, and the edit still happens.
        var task = cutAll()
        await Task.yield()
        vm.learn { $0.clips[0].searched = VideoCoverSearch(parts: [.face], from: 0, to: 20) }
        var answer = await task.value
        XCTAssertNil(answer.error)
        XCTAssertNotNil(vm.project.clips[0].searched)
        XCTAssertEqual(vm.project.duration, 300, accuracy: 1e-6)

        // The user's own edit wins.
        vm.undo()
        task = cutAll()
        await Task.yield()
        vm.edit { $0.clips[1].volume = 0.5 }
        let mine = vm.project
        answer = await task.value
        XCTAssertEqual(answer.error?.code, .stale)
        XCTAssertEqual(vm.project, mine)
    }

    func testALongProjectIsEditedQuickly() throws {
        var p = VideoProject()
        p.fps = 30
        p.clips = (0..<200).map { VideoClip(path: "/clips/\($0).mov", sourceDuration: 20) }
        for i in p.clips.indices {
            p.clips[i].covers = [VideoCover(kind: .blur, track: VideoTrack(points: (0...200).map { VideoTrackPoint(t: Double($0) / 10, x: 0.5, y: 0.5, w: 0.2, h: 0.2) }))]
        }
        p.addVersion(name: "Reels", width: 1080, height: 1920)
        p.addVersion(name: "Square", width: 1080, height: 1080)
        let ops: [AssistantJSON] = p.clips.map {
            .object(["op": .string("keep_ranges"), "clip": .string($0.id.uuidString), "ranges": .array((0..<5).map { .array([.double(Double($0) * 4), .double(Double($0) * 4 + 3)]) })])
        }
        let from = Date()
        XCTAssertEqual(try AssistantEdits.apply(ops, to: p).project.clips.count, 1000)
        let took = Date().timeIntervalSince(from)
        print("EDIT 200 operations: \(took) s")
        XCTAssertLessThan(took, 3)
    }

    // MARK: - PR 4: Schemas, Paths, Approvals, Find Media, Import, Project, Export

    @MainActor
    func testPR4SchemasMatchHandlerAndTypes() async throws {
        let (_, host, handler) = makeHarness()
        defer { _ = host }

        func schemaKeys(_ tool: String, nested: String? = nil) throws -> [String] {
            let spec = try XCTUnwrap(AssistantCatalog.spec(named: tool))
            var props = try XCTUnwrap(spec.inputSchema.objectValue?["properties"]?.objectValue)
            if let nested {
                props = try XCTUnwrap(props[nested]?.objectValue?["properties"]?.objectValue)
            }
            return props.keys.sorted()
        }

        // Top-level unknown field check holds schema properties equal to handler's allowed keys.
        for tool in ["rawboy_find_media", "video_import", "video_project", "video_export"] {
            let resp = await handler.handle(AssistantRequest(id: "s-\(tool)", tool: tool, arguments: ["no_such_field": .int(1)]))
            XCTAssertEqual(resp.error?.code, .invalid, tool)
            XCTAssertEqual(resp.error?.allowed, try schemaKeys(tool), tool)
        }

        // Nested video_export.settings and video_export.extras fields match schema.
        let settingsResp = await handler.handle(AssistantRequest(id: "s-set", tool: "video_export", arguments: [
            "folder": .string(tempDir.path),
            "settings": .object(["no_such_field": .int(1)]),
        ]))
        XCTAssertEqual(settingsResp.error?.code, .invalid)
        XCTAssertEqual(settingsResp.error?.allowed, try schemaKeys("video_export", nested: "settings"))

        let extrasResp = await handler.handle(AssistantRequest(id: "s-ext", tool: "video_export", arguments: [
            "folder": .string(tempDir.path),
            "settings": .object([:]),
            "extras": .object(["no_such_field": .int(1)]),
        ]))
        XCTAssertEqual(extrasResp.error?.code, .invalid)
        XCTAssertEqual(extrasResp.error?.allowed, try schemaKeys("video_export", nested: "extras"))

        // Enum values in catalog match VideoDestination / VideoCodecChoice / VideoRateMode.
        XCTAssertEqual(AssistantCatalog.exportSites, VideoDestination.all.map(\.id))
        XCTAssertEqual(AssistantCatalog.exportCodecs, VideoCodecChoice.allCases.map(\.rawValue))
        XCTAssertEqual(AssistantCatalog.exportRateModes, VideoRateMode.allCases.map(\.rawValue))
    }

    func testAssistantPathsSecurityRules() throws {
        let fm = FileManager.default
        let fakeHome = tempDir.appendingPathComponent("Home", isDirectory: true)
        let movies = fakeHome.appendingPathComponent("Movies", isDirectory: true)
        let trip = movies.appendingPathComponent("Trip", isDirectory: true)
        let tripSibling = movies.appendingPathComponent("Trip2", isDirectory: true)
        let outside = tempDir.appendingPathComponent("Outside", isDirectory: true)
        let hidden = movies.appendingPathComponent(".secret", isDirectory: true)
        let hiddenSub = hidden.appendingPathComponent("sub", isDirectory: true)
        let lib = fakeHome.appendingPathComponent("Library", isDirectory: true)
        let libSub = lib.appendingPathComponent("Caches", isDirectory: true)
        for dir in [trip, tripSibling, outside, hiddenSub, libSub] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let insideFile = trip.appendingPathComponent("clip.mov")
        let siblingFile = tripSibling.appendingPathComponent("clip.mov")
        let outsideFile = outside.appendingPathComponent("private.mov")
        try Data("a".utf8).write(to: insideFile)
        try Data("b".utf8).write(to: siblingFile)
        try Data("c".utf8).write(to: outsideFile)

        // Symlinks pointing outside (existing target, relative escape, dangling target, loop).
        let linkOut = trip.appendingPathComponent("link_out.mov")
        try fm.createSymbolicLink(at: linkOut, withDestinationURL: outsideFile)
        let relLinkOut = trip.appendingPathComponent("rel_out.mov")
        try fm.createSymbolicLink(atPath: relLinkOut.path, withDestinationPath: "../../Outside/private.mov")
        let danglingOut = trip.appendingPathComponent("dangling_out.mp4")
        try fm.createSymbolicLink(atPath: danglingOut.path, withDestinationPath: outside.appendingPathComponent("future.mp4").path)
        let loopA = trip.appendingPathComponent("loopA")
        let loopB = trip.appendingPathComponent("loopB")
        try fm.createSymbolicLink(atPath: loopA.path, withDestinationPath: loopB.path)
        try fm.createSymbolicLink(atPath: loopB.path, withDestinationPath: loopA.path)
        let linkIn = trip.appendingPathComponent("link_in.mov")
        try fm.createSymbolicLink(at: linkIn, withDestinationURL: insideFile)

        let approved = [trip.path]

        // Relative, tilde, empty, NUL rejected.
        XCTAssertThrowsError(try AssistantPaths.resolve(""))
        XCTAssertThrowsError(try AssistantPaths.resolve("relative/path.mov"))
        XCTAssertThrowsError(try AssistantPaths.resolve("~/Movies/Trip"))
        XCTAssertThrowsError(try AssistantPaths.resolve("/tmp/\0bad"))
        XCTAssertThrowsError(try AssistantPaths.resolve(loopA.path))

        // Allowed inside approved folder (existing and non-existing children, symlink staying inside).
        XCTAssertTrue(AssistantPaths.isAllowed(insideFile.path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertTrue(AssistantPaths.isAllowed(trip.appendingPathComponent("new/future.mp4").path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertTrue(AssistantPaths.isAllowed(linkIn.path, approvedFolders: approved, homeDirectory: fakeHome.path))

        // Sibling with same prefix, `..` traversal (existing and non-existing), links leading outside rejected.
        XCTAssertFalse(AssistantPaths.isAllowed(siblingFile.path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(trip.path + "/../Trip2/clip.mov", approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(trip.path + "/missing/../../Trip2/clip.mov", approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(linkOut.path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(relLinkOut.path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(danglingOut.path, approvedFolders: approved, homeDirectory: fakeHome.path))
        XCTAssertFalse(AssistantPaths.isAllowed(loopA.path, approvedFolders: approved, homeDirectory: fakeHome.path))

        // Case-insensitive vs case-sensitive comparison on both existing (on case-insensitive macOS disk) and non-existing components.
        let lowerExisting = trip.path.replacingOccurrences(of: "/Trip", with: "/trip") + "/Future.mp4"
        XCTAssertTrue(AssistantPaths.isAllowed(lowerExisting, approvedFolders: approved, homeDirectory: fakeHome.path, caseSensitiveOverride: false))
        let futureApproved = [movies.appendingPathComponent("NewTrip").path]
        let lowerFuture = movies.appendingPathComponent("newtrip/Future.mp4").path
        XCTAssertTrue(AssistantPaths.isAllowed(lowerFuture, approvedFolders: futureApproved, homeDirectory: fakeHome.path, caseSensitiveOverride: false))
        XCTAssertFalse(AssistantPaths.isAllowed(lowerFuture, approvedFolders: futureApproved, homeDirectory: fakeHome.path, caseSensitiveOverride: true))

        // Forbidden folders can never be approved (and are ignored even if placed in approvedFolders).
        for forbidden in ["/", fakeHome.path, "/Users", "/Volumes", lib.path, libSub.path, hidden.path, hiddenSub.path] {
            let resolved = try AssistantPaths.resolve(forbidden)
            XCTAssertFalse(AssistantPaths.canApprove(resolved, homeDirectory: fakeHome.path), "\(forbidden) must not be approvable")
            XCTAssertFalse(AssistantPaths.isAllowed(forbidden, approvedFolders: [forbidden], homeDirectory: fakeHome.path))
        }
        // Subfolder of home (e.g. Movies/Trip) IS approvable.
        XCTAssertTrue(AssistantPaths.canApprove(try AssistantPaths.resolve(trip.path), homeDirectory: fakeHome.path))

        // Files already in the project are found again, whatever way they are named.
        let known = AssistantPaths.ProjectFiles([outsideFile.path])
        XCTAssertTrue(known.contains(outsideFile.path))
        XCTAssertTrue(known.contains(linkOut.path))
        XCTAssertFalse(known.contains(siblingFile.path))

        // Nor can a folder be allowed that holds the home folder, or the other way round to it.
        for path in [tempDir.path, "/System/Volumes/Data/Users", "/System"] {
            XCTAssertNotNil(AssistantPaths.approvalRefusalReason(for: try AssistantPaths.resolve(path), homeDirectory: fakeHome.path), path)
        }

        // Exclusive writes & free-name moves never overwrite existing files or dangling symlinks.
        let target = trip.appendingPathComponent("out.rbvideo")
        try AssistantPaths.writeExclusive(Data("first".utf8), to: target)
        XCTAssertThrowsError(try AssistantPaths.writeExclusive(Data("second".utf8), to: target)) { err in
            XCTAssertEqual((err as? POSIXError)?.code, .EEXIST)
        }
        XCTAssertEqual(try Data(contentsOf: target), Data("first".utf8))
        XCTAssertThrowsError(try AssistantPaths.writeExclusive(Data("x".utf8), to: danglingOut))

        let part1 = trip.appendingPathComponent(".part1")
        let part2 = trip.appendingPathComponent(".part2")
        try Data("v1".utf8).write(to: part1)
        try Data("v2".utf8).write(to: part2)
        let desired = trip.appendingPathComponent("Export.mp4")
        let final1 = try AssistantPaths.moveIntoFreeURL(from: part1, desired: desired)
        let final2 = try AssistantPaths.moveIntoFreeURL(from: part2, desired: desired)
        XCTAssertEqual(final1.lastPathComponent, "Export.mp4")
        XCTAssertEqual(final2.lastPathComponent, "Export 2.mp4")
        XCTAssertEqual(try Data(contentsOf: final1), Data("v1".utf8))
        XCTAssertEqual(try Data(contentsOf: final2), Data("v2".utf8))
        XCTAssertFalse(fm.fileExists(atPath: part1.path))
        XCTAssertFalse(fm.fileExists(atPath: part2.path))
    }

    @MainActor
    func testFolderApprovalLifecycleAndLimits() async throws {
        let fm = FileManager.default
        let movies = tempDir.appendingPathComponent("Movies", isDirectory: true)
        let folders = ["Trip", "Beach", "City", "Forest"].map { movies.appendingPathComponent($0, isDirectory: true) }
        for f in folders { try fm.createDirectory(at: f, withIntermediateDirectories: true) }
        let hidden = movies.appendingPathComponent(".hidden", isDirectory: true)
        try fm.createDirectory(at: hidden, withIntermediateDirectories: true)

        let (vm, host, handler) = makeHarness(homeDirectory: tempDir.path)

        // Forbidden folder returns not_allowed and creates no prompt.
        let hiddenResp = await handler.handle(AssistantRequest(id: "1", tool: "rawboy_find_media", arguments: ["folder": .string(hidden.path)]))
        XCTAssertEqual(hiddenResp.error?.code, .not_allowed)
        XCTAssertTrue(vm.assistantFolderRequests.isEmpty)

        // Unknown folder returns needs_approval and shows one line in the Video window.
        let r1 = await handler.handle(AssistantRequest(id: "2", tool: "rawboy_find_media", arguments: ["folder": .string(folders[0].path)]))
        XCTAssertEqual(r1.error?.code, .needs_approval)
        XCTAssertEqual(vm.assistantFolderRequests.count, 1)
        XCTAssertEqual(vm.assistantFolderRequests[0].promptText, "Claude asks to use the folder \u{201C}Trip\u{201D} (in Movies)")
        XCTAssertEqual(vm.assistantFolderRequests[0].folderPath, try AssistantPaths.resolve(folders[0].path).path)

        // Same folder asked again: still only one request.
        let r1Again = await handler.handle(AssistantRequest(id: "3", tool: "rawboy_find_media", arguments: ["folder": .string(folders[0].path)]))
        XCTAssertEqual(r1Again.error?.code, .needs_approval)
        XCTAssertEqual(vm.assistantFolderRequests.count, 1)

        // Up to 3 waiting requests; a 4th does not exceed 3.
        for i in 1...3 {
            let resp = await handler.handle(AssistantRequest(id: "q-\(i)", tool: "rawboy_find_media", arguments: ["folder": .string(folders[i].path)]))
            XCTAssertEqual(resp.error?.code, .needs_approval)
        }
        XCTAssertEqual(vm.assistantFolderRequests.count, 3)

        // Clicking Don't Allow removes the request and prevents re-asking until switch off/on.
        let beachReq = try XCTUnwrap(vm.assistantFolderRequests.first { $0.folderName == "Beach" })
        vm.onAnswerFolderRequest?(beachReq.id, false)
        XCTAssertEqual(vm.assistantFolderRequests.count, 2)
        let deniedAgain = await handler.handle(AssistantRequest(id: "d-1", tool: "rawboy_find_media", arguments: ["folder": .string(folders[1].path)]))
        XCTAssertEqual(deniedAgain.error?.code, .not_allowed)
        XCTAssertEqual(vm.assistantFolderRequests.count, 2)

        // Stop clears waiting requests, while previously denied folder stays denied until switch off/on.
        host.activity.stop()
        XCTAssertTrue(vm.assistantFolderRequests.isEmpty)
        host.activity.allowAgain()
        let stillDenied = await handler.handle(AssistantRequest(id: "d-2", tool: "rawboy_find_media", arguments: ["folder": .string(folders[1].path)]))
        XCTAssertEqual(stillDenied.error?.code, .not_allowed)

        // Switch off and on (resetSession) clears denials so Beach can be requested again.
        host.approvals.resetSession()
        let reAsked = await handler.handle(AssistantRequest(id: "d-3", tool: "rawboy_find_media", arguments: ["folder": .string(folders[1].path)]))
        XCTAssertEqual(reAsked.error?.code, .needs_approval)
        XCTAssertEqual(vm.assistantFolderRequests.count, 1)

        // Clicking Allow approves, persists in injected store, and allows calls immediately.
        vm.onAnswerFolderRequest?(vm.assistantFolderRequests[0].id, true)
        XCTAssertTrue(vm.assistantFolderRequests.isEmpty)
        let ok = try await callObj(handler, "rawboy_find_media", ["folder": .string(folders[1].path)])
        XCTAssertEqual(ok["total"]?.intValue, 0)

        // Persistence check with a fresh AssistantFolderApprovals instance on the same store.
        let reloaded = AssistantFolderApprovals(store: store, homeDirectory: tempDir.path)
        XCTAssertTrue(reloaded.isAllowed(folders[1].path))

        // Removing approval revokes access immediately.
        host.approvals.removeApproved(folders[1].path)
        let revoked = await handler.handle(AssistantRequest(id: "rev", tool: "rawboy_find_media", arguments: ["folder": .string(folders[1].path)]))
        XCTAssertEqual(revoked.error?.code, .needs_approval)
    }

    private func writeTinyPNG(to url: URL) throws {
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 16 * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let img = try XCTUnwrap(ctx.makeImage())
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func writeTinyWAV(to url: URL, seconds: Double = 0.5) throws {
        let sampleRate: UInt32 = 48_000
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let frameCount = Int(Double(sampleRate) * seconds)
        let dataBytes = UInt32(frameCount * Int(channels) * Int(bitsPerSample / 8))
        var data = Data()
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36 + dataBytes))
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1)) // PCM
        appendLE(channels)
        appendLE(sampleRate)
        appendLE(sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8))
        appendLE(channels * (bitsPerSample / 8))
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataBytes)
        for i in 0..<frameCount {
            let s = Int16(sin(2 * .pi * 440 * Double(i) / Double(sampleRate)) * 8000)
            appendLE(s)
            appendLE(s)
        }
        try data.write(to: url)
    }

    @MainActor
    private func approveFolder(_ folder: URL, host: FakeAssistantHost) {
        let outcome = host.approvals.requestApproval(for: folder.path)
        if case .queued(let req) = outcome {
            host.approvals.answer(id: req.id, allow: true)
        }
    }

    @MainActor
    func testFindMediaWalkSymlinksKindsPaginationAndCap() async throws {
        let fm = FileManager.default
        let mediaDir = tempDir.appendingPathComponent("Media", isDirectory: true)
        let subDir = mediaDir.appendingPathComponent("Day1", isDirectory: true)
        let hiddenDir = mediaDir.appendingPathComponent(".hidden", isDirectory: true)
        let outsideDir = tempDir.appendingPathComponent("OutsideMedia", isDirectory: true)
        for d in [subDir, hiddenDir, outsideDir] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }

        try Data("v".utf8).write(to: mediaDir.appendingPathComponent("a.mov"))
        try Data("p".utf8).write(to: subDir.appendingPathComponent("b.jpg"))
        try Data("s".utf8).write(to: subDir.appendingPathComponent("c.wav"))
        try Data("txt".utf8).write(to: mediaDir.appendingPathComponent("notes.txt"))
        try Data("hid".utf8).write(to: hiddenDir.appendingPathComponent("secret.mov"))
        try Data("out".utf8).write(to: outsideDir.appendingPathComponent("outside.mov"))

        // Symlink to outside file and symlink to outside directory must NOT be followed.
        try fm.createSymbolicLink(at: mediaDir.appendingPathComponent("escape.mov"), withDestinationURL: outsideDir.appendingPathComponent("outside.mov"))
        try fm.createSymbolicLink(at: mediaDir.appendingPathComponent("escape_dir"), withDestinationURL: outsideDir)

        let (_, host, handler) = makeHarness()
        approveFolder(mediaDir, host: host)

        let all = try await callObj(handler, "rawboy_find_media", ["folder": .string(mediaDir.path)])
        XCTAssertEqual(all["total"]?.intValue, 3)
        XCTAssertNil(all["stopped_counting"])
        let rows = try XCTUnwrap(all["files"]?.arrayValue)
        XCTAssertEqual(rows.map { $0.arrayValue?[0].stringValue }, ["Day1/b.jpg", "Day1/c.wav", "a.mov"])
        XCTAssertEqual(rows.map { $0.arrayValue?[1].stringValue }, ["photo", "audio", "video"])

        // Filter by kinds.
        let audioOnly = try await callObj(handler, "rawboy_find_media", [
            "folder": .string(mediaDir.path),
            "kinds": .array([.string("audio")]),
        ])
        XCTAssertEqual(audioOnly["total"]?.intValue, 1)
        XCTAssertEqual(audioOnly["files"]?.arrayValue?[0].arrayValue?[0].stringValue, "Day1/c.wav")

        // Cap test: maxEntries = 2 triggers stopped_counting = true.
        let (_, cappedHost, cappedHandler) = makeHarness(findMediaMaxEntries: 2)
        approveFolder(mediaDir, host: cappedHost)
        let capped = try await callObj(cappedHandler, "rawboy_find_media", ["folder": .string(mediaDir.path)])
        XCTAssertEqual(capped["stopped_counting"]?.boolValue, true)

        // Pagination test (> 200 items).
        let manyDir = tempDir.appendingPathComponent("Many", isDirectory: true)
        try fm.createDirectory(at: manyDir, withIntermediateDirectories: true)
        for i in 0..<205 {
            try Data("x".utf8).write(to: manyDir.appendingPathComponent(String(format: "f_%03d.wav", i)))
        }
        approveFolder(manyDir, host: host)
        let p1 = try await callObj(handler, "rawboy_find_media", ["folder": .string(manyDir.path)])
        XCTAssertEqual(p1["total"]?.intValue, 205)
        XCTAssertEqual(p1["files"]?.arrayValue?.count, 200)
        let cursor = try XCTUnwrap(p1["next"]?.stringValue)
        let p2 = try await callObj(handler, "rawboy_find_media", ["folder": .string(manyDir.path), "cursor": .string(cursor)])
        XCTAssertEqual(p2["files"]?.arrayValue?.count, 5)
        XCTAssertNil(p2["next"])
    }

    @MainActor
    func testVideoImportJobOrderAtUndoAutoCoverAndStale() async throws {
        let fm = FileManager.default
        let mediaDir = tempDir.appendingPathComponent("ImportMedia", isDirectory: true)
        let unapprovedDir = tempDir.appendingPathComponent("UnapprovedMedia", isDirectory: true)
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: unapprovedDir, withIntermediateDirectories: true)

        let clip1 = try await VideoTestClip.make(in: mediaDir, "01.mov", width: 320, height: 180, fps: 30, seconds: 0.6) { _, _, _ in SIMD3(0.5, 0.2, 0.2) }
        let clip2 = try await VideoTestClip.make(in: mediaDir, "02.mov", width: 320, height: 180, fps: 30, seconds: 0.6) { _, _, _ in SIMD3(0.2, 0.5, 0.2) }
        let photo = mediaDir.appendingPathComponent("03.png")
        try writeTinyPNG(to: photo)
        let sound = mediaDir.appendingPathComponent("04.wav")
        try writeTinyWAV(to: sound, seconds: 0.5)
        let badFile = mediaDir.appendingPathComponent("05_corrupt.png")
        try Data("not a png".utf8).write(to: badFile)
        let existingOutside = try await VideoTestClip.make(in: unapprovedDir, "existing.mov", width: 320, height: 180, fps: 30, seconds: 0.5) { _, _, _ in SIMD3(0.2, 0.2, 0.6) }

        let (vm, host, handler) = makeHarness()
        approveFolder(mediaDir, host: host)

        // Start with an empty automatic project; import clip1, photo, sound, and badFile in one job.
        let initialProject = vm.project
        let startRev = vm.revision
        let started = try await callObj(handler, "video_import", [
            "paths": .array([.string(clip1.path), .string(photo.path), .string(sound.path), .string(badFile.path)]),
            "expected_revision": .int(startRev),
        ])
        let jobID = try XCTUnwrap(started["job"]?.stringValue)
        let done = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(jobID), "seconds": .double(15)])
        XCTAssertEqual(done["state"]?.stringValue, "done")
        let res = try XCTUnwrap(done["result"]?.objectValue)
        XCTAssertEqual(res["label"]?.stringValue, "Claude: import 3 files")
        XCTAssertEqual(res["clips"]?.arrayValue?.count, 2)
        XCTAssertEqual(res["audio"]?.arrayValue?.count, 1)
        XCTAssertEqual(res["problems"]?.arrayValue?.count, 1)

        // Automatic project size was set from first clip, exact order preserved, UI state untouched.
        XCTAssertEqual(vm.project.width, 320)
        XCTAssertEqual(vm.project.height, 180)
        XCTAssertEqual(vm.project.clips.map(\.name), ["01.mov", "03.png"])
        XCTAssertEqual(vm.project.audio.map(\.name), ["04.wav"])
        XCTAssertNil(vm.selected)
        XCTAssertEqual(vm.currentTime, 0)
        XCTAssertNil(vm.message)
        XCTAssertNil(vm.busy)
        XCTAssertEqual(vm.undoLabel, "Claude: import 3 files")
        XCTAssertTrue(vm.canUndoAssistant)

        // One undo restores the empty project completely.
        _ = try await callObj(handler, "video_undo", ["expected_revision": .int(vm.revision)])
        XCTAssertEqual(vm.project, initialProject)

        // Redo and test `at` insertion before second clip.
        vm.redo()
        let secondID = vm.project.clips[1].id
        let atStart = try await callObj(handler, "video_import", [
            "paths": .array([.string(clip2.path)]),
            "at": .string(secondID.uuidString),
            "expected_revision": .int(vm.revision),
        ])
        let atDone = try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(try XCTUnwrap(atStart["job"]?.stringValue)),
            "seconds": .double(15),
        ])
        XCTAssertEqual(atDone["state"]?.stringValue, "done")
        XCTAssertEqual(vm.project.clips.map(\.name), ["01.mov", "02.mov", "03.png"])

        // Stale revision at start is refused.
        let staleStart = await callErr(handler, "video_import", [
            "paths": .array([.string(clip1.path)]),
            "expected_revision": .int(vm.revision - 1),
        ])
        XCTAssertEqual(staleStart, .stale)

        // File already in the project may be imported again WITHOUT folder approval.
        vm.edit { $0.clips.append(VideoClip(path: existingOutside.path, sourceDuration: 0.5)) }
        let reimport = try await callObj(handler, "video_import", [
            "paths": .array([.string(existingOutside.path)]),
            "expected_revision": .int(vm.revision),
        ])
        let reimportDone = try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(try XCTUnwrap(reimport["job"]?.stringValue)),
            "seconds": .double(15),
        ])
        XCTAssertEqual(reimportDone["state"]?.stringValue, "done")
        XCTAssertEqual(vm.project.clips.filter { $0.name == "existing.mov" }.count, 2)

        // Auto Cover applies to clips imported via video_import just like hand-added clips.
        let coverCalled = AsyncGate()
        vm.coverFinder = { clip, _ in
            if clip.name == "02.mov" { coverCalled.open() }
            return VideoCoverFinds(found: [], from: clip.sourceIn, to: clip.sourceOut)
        }
        vm.use(VideoProject(), url: nil, dirty: false)
        vm.setAutoCover(.faces)
        let acStart = try await callObj(handler, "video_import", [
            "paths": .array([.string(clip2.path)]),
            "expected_revision": .int(vm.revision),
        ])
        let acDone = try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(try XCTUnwrap(acStart["job"]?.stringValue)),
            "seconds": .double(15),
        ])
        XCTAssertEqual(acDone["state"]?.stringValue, "done")
        await coverCalled.wait()
        XCTAssertEqual(vm.project.clips.count, 1)
    }

    @MainActor
    func testVideoProjectNewOpenSaveAsAndUnsavedProtection() async throws {
        let fm = FileManager.default
        let projDir = tempDir.appendingPathComponent("Projects", isDirectory: true)
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)

        let (vm, host, handler) = makeHarness()
        host.modeName = "browse"
        approveFolder(projDir, host: host)

        // Dirty untitled project: `new` refuses with not_allowed without discarding work or setting alerts.
        vm.use(sampleProject(), url: nil, dirty: true)
        let original = vm.project
        let newRefused = await handler.handle(AssistantRequest(id: "p1", tool: "video_project", arguments: ["action": .string("new")]))
        XCTAssertEqual(newRefused.error?.code, .not_allowed)
        XCTAssertTrue(newRefused.error?.message.contains("save_as") == true)
        XCTAssertEqual(vm.project, original)
        XCTAssertNil(vm.saveFailure)
        XCTAssertNil(vm.message)

        // `save_as` adds missing `.rbvideo` extension, switches to Video mode, and clears dirty.
        let saveBase = projDir.appendingPathComponent("MyCut").path
        let saved = try await callObj(handler, "video_project", ["action": .string("save_as"), "path": .string(saveBase)])
        XCTAssertEqual(saved["file"]?.stringValue, "MyCut.rbvideo")
        XCTAssertEqual(host.modeName, "video")
        XCTAssertEqual(host.switchToVideoCount, 1)
        XCTAssertFalse(vm.dirty)
        let savedURL = projDir.appendingPathComponent("MyCut.rbvideo")
        XCTAssertTrue(fm.fileExists(atPath: savedURL.path))

        // `save_as` refuses existing file and refuses non-rbvideo extension.
        let overwriteErr = await callErr(handler, "video_project", ["action": .string("save_as"), "path": .string(savedURL.path)])
        XCTAssertEqual(overwriteErr, .not_allowed)
        let badExtErr = await callErr(handler, "video_project", ["action": .string("save_as"), "path": .string(projDir.appendingPathComponent("bad.txt").path)])
        XCTAssertEqual(badExtErr, .invalid)

        // Dirty saved project with autosave OFF: `new` refuses with not_allowed.
        vm.autosaves = false
        vm.edit { $0.fadeIn = 1.0 }
        XCTAssertTrue(vm.dirty)
        let noAutoErr = await callErr(handler, "video_project", ["action": .string("new")])
        XCTAssertEqual(noAutoErr, .not_allowed)
        XCTAssertEqual(vm.project.fadeIn, 1.0)
        // The copy kept for a crash is still on its way.
        XCTAssertNotNil(vm.saveTask)

        // With autosave ON, `new` flushes autosave first and succeeds without losing fadeIn!
        vm.autosaves = true
        let newOK = try await callObj(handler, "video_project", ["action": .string("new")])
        XCTAssertEqual(newOK["project"]?.stringValue, "Untitled")
        XCTAssertTrue(vm.project.clips.isEmpty)
        XCTAssertFalse(vm.dirty)

        // `open` refuses non-.rbvideo files.
        let fakeTxt = projDir.appendingPathComponent("readme.txt")
        try Data("hi".utf8).write(to: fakeTxt)
        let badOpenErr = await callErr(handler, "video_project", ["action": .string("open"), "path": .string(fakeTxt.path)])
        XCTAssertEqual(badOpenErr, .invalid)

        // `open` decodes saved project (including the autosaved fadeIn = 1.0) and switches to Video mode.
        host.modeName = "pro"
        let opened = try await callObj(handler, "video_project", ["action": .string("open"), "path": .string(savedURL.path)])
        XCTAssertEqual(opened["project"]?.stringValue, "MyCut")
        XCTAssertEqual(opened["clip_count"]?.intValue, 2)
        XCTAssertEqual(vm.project.fadeIn, 1.0)
        XCTAssertEqual(host.modeName, "video")
        XCTAssertFalse(vm.dirty)

        // Read-only saved file that cannot be written: `new` refuses with not_allowed without setting saveFailure.
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: savedURL.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: savedURL.path) }
        vm.edit { $0.fadeOut = 1.5 }
        let roErr = await callErr(handler, "video_project", ["action": .string("new")])
        XCTAssertEqual(roErr, .not_allowed)
        XCTAssertNil(vm.saveFailure)
    }

    @MainActor
    func testVideoExportSitesFreeNamesExtrasWarningsCancelAndMix() async throws {
        guard VideoGradeRenderer.shared != nil else { throw XCTSkip("No Metal device") }

        let fm = FileManager.default
        let workDir = tempDir.appendingPathComponent("ExportWork", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("ExportOut", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let clipURL = try await VideoTestClip.make(in: workDir, "scene.mov", width: 320, height: 180, fps: 30, seconds: 0.5, volume: 0.2) { x, y, _ in
            SIMD3(x, y, 0.4)
        }
        let musicURL = workDir.appendingPathComponent("bg.wav")
        try writeTinyWAV(to: musicURL, seconds: 0.5)

        let (vm, host, handler) = makeHarness()
        approveFolder(outDir, host: host)

        // Build project with Main 16:9 + Vertical 9:16 version, music, transcript, and coversShown off in Vertical to test warnings.
        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        let clip = VideoClip(path: clipURL.path, sourceDuration: 0.5)
        p.clips = [clip]
        var music = VideoAudio(path: musicURL.path)
        music.start = 0
        p.audio = [music]
        p.transcripts[clipURL.path] = VideoTranscript(language: "en", words: [VideoWord(from: 0.0, to: 0.4, text: "Hello")])
        p.markers = [VideoMarker(time: 0.0, name: "Intro")] // < 3 markers -> chapters fails cleanly while videos still succeed!
        var vertical = VideoVersion(name: "Vertical 9:16", width: 180, height: 320)
        vertical.coversShown = false
        p.versions = [vertical]
        p.autoCover = VideoAutoCover(search: .faces, look: .automatic(.blur), bareOnly: false, detection: 0)
        vm.use(p, url: workDir.appendingPathComponent("Trip.rbvideo"), dirty: false)
        _ = try await vm.load(clipURL)
        _ = try await vm.load(musicURL)

        // Track beforeExport / afterExports pairing.
        var holdCalls = 0
        var resumeCalls = 0
        vm.beforeExport = { holdCalls += 1 }
        vm.afterExports = { resumeCalls += 1 }

        // Mutual exclusion & validation checks.
        let bothErr = await callErr(handler, "video_export", [
            "folder": .string(outDir.path),
            "sites": .array([.string("reels")]),
            "settings": .object([:]),
        ])
        XCTAssertEqual(bothErr, .invalid)
        let h264TenBitErr = await callErr(handler, "video_export", [
            "folder": .string(outDir.path),
            "settings": .object(["codec": .string("h264"), "ten_bit": .bool(true)]),
        ])
        XCTAssertEqual(h264TenBitErr, .invalid)
        let lowQualErr = await callErr(handler, "video_export", [
            "folder": .string(outDir.path),
            "settings": .object(["quality": .double(0.1)]),
        ])
        XCTAssertEqual(lowQualErr, .invalid)

        let exportRev = vm.revision

        // 1. Export Reels + Shorts + extras (first run).
        let run1 = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("Trip"),
            "sites": .array([.string("reels"), .string("shorts")]),
            "extras": .object([
                "without_music": .bool(true),
                "chapters": .bool(true),
                "captions": .bool(true),
                "cover": .bool(true),
                "cover_at": .double(0.1),
            ]),
        ])
        let job1 = try XCTUnwrap(run1["job"]?.stringValue)

        // Edit the live timeline WHILE export runs — export must stay on its snapshot and report exportRev!
        vm.edit { $0.clips[0].grade.exposureEv = 2.0 }

        let done1 = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(job1), "seconds": .double(35)])
        XCTAssertEqual(done1["state"]?.stringValue, "done")
        let res1 = try XCTUnwrap(done1["result"]?.objectValue)
        XCTAssertEqual(res1["revision"]?.intValue, exportRev)

        let written1 = Set((res1["written"]?.arrayValue ?? []).compactMap { $0.objectValue?["file"]?.stringValue })
        XCTAssertEqual(written1, [
            "Trip - Reels.mp4",
            "Trip - Shorts.mp4",
            "Trip (no music).mp4",
            "Trip.srt",
            "Trip.vtt",
            "Trip cover.jpg",
        ])
        // Chapters failed (< 3 markers) without stopping any other file.
        let failed1 = res1["failed"]?.arrayValue ?? []
        XCTAssertEqual(failed1.count, 1)
        XCTAssertEqual(failed1[0].objectValue?["kind"]?.stringValue, "chapters")

        // Warnings report both coversSwitchedOff and Detection == 0.
        let warnings1 = (res1["warnings"]?.arrayValue ?? []).compactMap(\.stringValue)
        XCTAssertTrue(warnings1.contains { $0.contains("Covers are switched off") })
        XCTAssertTrue(warnings1.contains { $0.contains("Detection is 0%") })

        // 2. Second identical export writes free names ("... 2.ext") and never overwrites first run!
        let originalReelsBytes = try Data(contentsOf: outDir.appendingPathComponent("Trip - Reels.mp4"))
        let run2 = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("Trip"),
            "sites": .array([.string("reels"), .string("shorts")]),
            "extras": .object([
                "without_music": .bool(true),
                "captions": .bool(true),
                "cover": .bool(true),
            ]),
        ])
        let done2 = try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(try XCTUnwrap(run2["job"]?.stringValue)),
            "seconds": .double(35),
        ])
        XCTAssertEqual(done2["state"]?.stringValue, "done")
        let res2 = try XCTUnwrap(done2["result"]?.objectValue)
        let written2 = Set((res2["written"]?.arrayValue ?? []).compactMap { $0.objectValue?["file"]?.stringValue })
        XCTAssertEqual(written2, [
            "Trip - Reels 2.mp4",
            "Trip - Shorts 2.mp4",
            "Trip (no music) 2.mp4",
            "Trip 2.srt",
            "Trip 2.vtt",
            "Trip cover 2.jpg",
        ])
        XCTAssertEqual(try Data(contentsOf: outDir.appendingPathComponent("Trip - Reels.mp4")), originalReelsBytes)

        // beforeExport / afterExports were strictly balanced.
        XCTAssertEqual(holdCalls, resumeCalls)
        XCTAssertGreaterThanOrEqual(holdCalls, 1)

        // 3. Cancelling a client export does NOT cancel a user export and leaves no .part file behind.
        // Queue a user export first, then a client export; cancel client export immediately.
        let userOut = outDir.appendingPathComponent("UserExport.mp4")
        let userJob = VideoExportJob(
            url: userOut,
            project: vm.project,
            settings: VideoExportSettings(codec: .h264, rateMode: .quality, quality: 0.7),
            material: vm.material,
            range: vm.project.exportRange
        )
        vm.jobs.append(userJob)
        vm.runQueue()

        let clientRun = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("ClientCancelled"),
            "settings": .object(["codec": .string("h264"), "rate_mode": .string("quality"), "quality": .double(0.7)]),
        ])
        let clientJobID = try XCTUnwrap(clientRun["job"]?.stringValue)
        let cancelledSnap = try await callObj(handler, "rawboy_jobs", ["action": .string("cancel"), "job": .string(clientJobID)])
        XCTAssertEqual(cancelledSnap["state"]?.stringValue, "cancelled")

        // Wait for user export to finish — it must complete untouched!
        let deadline = Date().addingTimeInterval(20)
        while vm.exporting && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let finalUser = try XCTUnwrap(vm.jobs.first { $0.id == userJob.id })
        if case .done = finalUser.state {
            XCTAssertTrue(fm.fileExists(atPath: userOut.path))
        } else {
            XCTFail("User export should have completed untouched, got \(finalUser.state)")
        }
        XCTAssertFalse(fm.fileExists(atPath: outDir.appendingPathComponent("ClientCancelled.mp4").path))
        let leftovers = try fm.contentsOfDirectory(atPath: outDir.path).filter { $0.contains(".part") }
        XCTAssertTrue(leftovers.isEmpty, "No partial files left behind: \(leftovers)")
        XCTAssertEqual(holdCalls, resumeCalls)

        // 4. Replacing the open project while a client export is running lets the export finish (keeps its own copy),
        //    while cancelling non-export jobs!
        let keepRun = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("SurvivesSwitch"),
            "settings": .object(["codec": .string("h264"), "rate_mode": .string("quality"), "quality": .double(0.7)]),
        ])
        let keepJobID = try XCTUnwrap(keepRun["job"]?.stringValue)
        let fakeImportJob = host.jobs.start(kind: "import", label: "Import wait") { _, work in
            while !work.isCancelled { try await Task.sleep(nanoseconds: 50_000_000) }
            throw CancellationError()
        }
        vm.use(VideoProject(), url: nil, dirty: false)
        XCTAssertEqual(host.jobs.snapshot(id: fakeImportJob.id)?.state, .cancelled)
        let keepDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(keepJobID), "seconds": .double(25)])
        XCTAssertEqual(keepDone["state"]?.stringValue, "done")
        XCTAssertTrue(fm.fileExists(atPath: outDir.appendingPathComponent("SurvivesSwitch.mp4").path))
    }

    @MainActor
    func testVideoExportCrowdedCoversAndExportPanelCancel() async throws {
        guard VideoGradeRenderer.shared != nil else { throw XCTSkip("No Metal device") }

        let fm = FileManager.default
        let workDir = tempDir.appendingPathComponent("ExportEdgeWork", isDirectory: true)
        let outDir = tempDir.appendingPathComponent("ExportEdgeOut", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let clipURL = try await VideoTestClip.make(in: workDir, "crowded.mov", width: 320, height: 180, fps: 30, seconds: 0.5) { x, y, _ in
            SIMD3(x, y, 0.5)
        }
        let (vm, host, handler) = makeHarness()
        approveFolder(outDir, host: host)

        var p = VideoProject()
        p.width = 320
        p.height = 180
        p.fps = 30
        var c = VideoClip(path: clipURL.path, sourceDuration: 0.5)
        // 17 overlapping covers (> VideoCover.most = 16) triggers crowdedNote on both video and cover frame!
        c.covers = (0..<17).map { _ in
            VideoCover(kind: .blur, track: VideoTrack(points: [
                VideoTrackPoint(t: 0, x: 0.5, y: 0.5, w: 0.1, h: 0.1),
                VideoTrackPoint(t: 0.5, x: 0.5, y: 0.5, w: 0.1, h: 0.1),
            ]))
        }
        p.clips = [c]
        vm.use(p, url: nil, dirty: false)
        _ = try await vm.load(clipURL)

        let crowded = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("Crowded"),
            "settings": .object(["codec": .string("h264"), "rate_mode": .string("quality"), "quality": .double(0.7)]),
            "extras": .object(["cover": .bool(true), "cover_at": .double(0.1)]),
        ])
        let crowdedDone = try await callObj(handler, "rawboy_jobs", [
            "action": .string("wait"),
            "job": .string(try XCTUnwrap(crowded["job"]?.stringValue)),
            "seconds": .double(20),
        ])
        XCTAssertEqual(crowdedDone["state"]?.stringValue, "failed")
        XCTAssertTrue(crowdedDone["error"]?.objectValue?["message"]?.stringValue?.contains("16") == true)
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: outDir.path)).isEmpty)

        // User cancelling a client export via Export panel (`vm.cancelExport(id:)`) cancels the assistant job cleanly.
        var clean = p
        clean.clips[0].covers = []
        vm.use(clean, url: nil, dirty: false)
        // Hold beforeExport with a gate so the queued client export stays `.waiting` while user cancels it.
        let gate = AsyncGate()
        vm.beforeExport = { await gate.wait() }
        let run = try await callObj(handler, "video_export", [
            "folder": .string(outDir.path),
            "name": .string("PanelCancel"),
            "settings": .object(["codec": .string("h264"), "rate_mode": .string("quality"), "quality": .double(0.7)]),
        ])
        let jobID = try XCTUnwrap(run["job"]?.stringValue)
        let deadline = Date().addingTimeInterval(5)
        while !vm.jobs.contains(where: { $0.assistantJobID == jobID }) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let subJob = try XCTUnwrap(vm.jobs.first { $0.assistantJobID == jobID })
        vm.cancelExport(id: subJob.id)
        gate.open()
        let panelDone = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(jobID), "seconds": .double(10)])
        XCTAssertEqual(panelDone["state"]?.stringValue, "cancelled")
        XCTAssertTrue((try fm.contentsOfDirectory(atPath: outDir.path)).isEmpty)
    }

    @MainActor
    func testApprovalsHoldForTheFolderThatWasShown() async throws {
        let fm = FileManager.default
        let trip = tempDir.appendingPathComponent("Trip", isDirectory: true)
        let private1 = tempDir.appendingPathComponent("Private", isDirectory: true)
        let library = trip.appendingPathComponent("Mine.photoslibrary", isDirectory: true)
        let hidden = trip.appendingPathComponent(".hidden", isDirectory: true)
        for f in [trip, private1, library, hidden] { try fm.createDirectory(at: f, withIntermediateDirectories: true) }
        try writeTinyPNG(to: private1.appendingPathComponent("one.png"))
        let home = tempDir.appendingPathComponent("SomeHome").path
        let first = AssistantFolderApprovals(store: store, homeDirectory: home)
        let second = AssistantFolderApprovals(store: store, homeDirectory: home)
        guard case .queued(let request) = first.requestApproval(for: trip.path) else { return XCTFail("not asked") }
        first.answer(id: request.id, allow: true)
        XCTAssertTrue(first.isAllowed(trip.appendingPathComponent("a.mov").path))
        XCTAssertTrue(second.isAllowedOffMain(trip.appendingPathComponent("a.mov").path), "Allowed in one copy of the app, allowed in the other")

        // Hidden things and libraries inside it stay out.
        for f in [hidden.appendingPathComponent("a.mov"), trip.appendingPathComponent(".a.mov"), library.appendingPathComponent("originals/a.jpg")] {
            XCTAssertFalse(first.isAllowed(f.path), f.path)
        }
        XCTAssertNotNil(AssistantPaths.approvalRefusalReason(for: try AssistantPaths.resolve(library.path), homeDirectory: home))
        for path in ["/Library/Fonts", "/usr/local", "/private", "/etc", "/Applications"] {
            XCTAssertNotNil(AssistantPaths.approvalRefusalReason(for: try AssistantPaths.resolve(path), homeDirectory: home), path)
        }

        // The folder is swapped for a link to another one: neither place is allowed.
        try fm.moveItem(at: trip, to: tempDir.appendingPathComponent("Moved"))
        try fm.createSymbolicLink(at: trip, withDestinationURL: private1)
        XCTAssertFalse(first.isAllowed(trip.appendingPathComponent("one.png").path))
        XCTAssertFalse(first.isAllowedOffMain(private1.appendingPathComponent("one.png").path))

        // The same between the question and the answer.
        let beach = tempDir.appendingPathComponent("Beach", isDirectory: true)
        try fm.createDirectory(at: beach, withIntermediateDirectories: true)
        guard case .queued(let asked) = first.requestApproval(for: beach.path) else { return XCTFail("not asked") }
        try fm.moveItem(at: beach, to: tempDir.appendingPathComponent("Beach gone"))
        try fm.createSymbolicLink(at: beach, withDestinationURL: private1)
        first.answer(id: asked.id, allow: true)
        XCTAssertFalse(first.isAllowed(private1.path))

        // Removed in one, gone in the other.
        guard case .queued(let again) = second.requestApproval(for: private1.path) else { return XCTFail("not asked") }
        second.answer(id: again.id, allow: true)
        XCTAssertTrue(first.isAllowed(private1.path))
        second.removeApproved(private1.path)
        XCTAssertFalse(first.isAllowedOffMain(private1.path))
    }

    func testNumbersGoOnFromTheNameAskedFor() throws {
        let desired = tempDir.appendingPathComponent("Film.mp4"), temp = tempDir.appendingPathComponent(".film.part")
        for name in ["Film.mp4", "Film 2.mp4"] { try Data("old".utf8).write(to: tempDir.appendingPathComponent(name)) }
        try Data("new".utf8).write(to: temp)
        // "Film 2" was free when it was picked and has been taken since.
        let made = try AssistantPaths.moveIntoFreeURL(from: temp, desired: desired, startingAt: tempDir.appendingPathComponent("Film 2.mp4"))
        XCTAssertEqual(made.lastPathComponent, "Film 3.mp4")
    }

    /** Opened and exported at once: the clips' files aren't open yet, and still the picture isn't black. */
    @MainActor
    func testExportRightAfterOpenHasItsPicture() async throws {
        guard VideoGradeRenderer.shared != nil else { throw XCTSkip("No Metal device") }
        let folder = tempDir.appendingPathComponent("Quick", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try await VideoTestClip.make(in: folder, "white.mov", width: 160, height: 90, fps: 30, seconds: 0.5, volume: 0) { _, _, _ in SIMD3(0.8, 0.8, 0.8) }
        let (vm, host, handler) = makeHarness()
        approveFolder(folder, host: host)
        var p = VideoProject()
        p.width = 160; p.height = 90; p.fps = 30
        p.clips = [VideoClip(path: url.path, sourceDuration: 0.5)]
        let tall = VideoVersion(name: "Tall", width: 90, height: 160)
        p.versions = [tall]
        let file = folder.appendingPathComponent("Quick.rbvideo")
        try p.relativized(to: folder).encoded().write(to: file)
        _ = try await callObj(handler, "video_project", ["action": .string("open"), "path": .string(file.path)])
        XCTAssertTrue(vm.material.media.isEmpty, "nothing is open yet, or this tests nothing")

        // The version asked for is the one used: YouTube takes no upright one.
        let run = try await callObj(handler, "video_export", [
            "folder": .string(folder.path), "sites": .array([.string("youtube"), .string("reels")]), "version": .string(tall.id.uuidString),
            "extras": .object(["cover": .bool(true)]),
        ])
        let done = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(try XCTUnwrap(run["job"]?.stringValue)), "seconds": .double(35)])
        let result = try XCTUnwrap(done["result"]?.objectValue)
        let written = (result["written"]?.arrayValue ?? []).compactMap(\.objectValue)
        XCTAssertEqual(written.first?["version"]?.stringValue, "Tall")
        XCTAssertEqual((result["failed"]?.arrayValue ?? []).compactMap { $0.objectValue?["kind"]?.stringValue }, ["youtube"])
        let cover = try XCTUnwrap(written.first { $0["kind"]?.stringValue == "cover" }?["file"]?.stringValue)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(folder.appendingPathComponent(cover) as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[0], 30, "the cover picture is black")
    }

    @MainActor
    func testProjectStaysWhileTheUsersFilesAreComing() async throws {
        let (vm, host, handler) = makeHarness()
        defer { withExtendedLifetime(host) {} }
        vm.imports = [VideoTaskLine(name: "Developing a take…", work: VideoWork())]
        let refused = await callErr(handler, "video_project", ["action": .string("new")])
        XCTAssertEqual(refused, .app_busy)
        vm.imports = []
        // Markers alone are work too.
        vm.edit { $0.markers = [VideoMarker(time: 0, name: "Plan")] }
        let kept = await callErr(handler, "video_project", ["action": .string("new")])
        XCTAssertEqual(kept, .not_allowed)
        XCTAssertEqual(vm.project.markers.count, 1)
    }

    /** Where a file can't have two names (ExFAT, network drives): still nothing replaced, nothing copied, nothing left over. */
    func testNamesOnDrivesWithoutLinks() throws {
        let fm = FileManager.default
        let temp = tempDir.appendingPathComponent(".made.part"), target = tempDir.appendingPathComponent("Film.mp4")
        try Data("new".utf8).write(to: temp)
        try AssistantPaths.claimAndRename(temp, to: target)
        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
        XCTAssertFalse(fm.fileExists(atPath: temp.path))

        try Data("newer".utf8).write(to: temp)
        XCTAssertThrowsError(try AssistantPaths.claimAndRename(temp, to: target)) { XCTAssertEqual(($0 as? POSIXError)?.code, .EEXIST) }
        XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))

        let gone = tempDir.appendingPathComponent(".gone.part"), other = tempDir.appendingPathComponent("Other.mp4")
        XCTAssertThrowsError(try AssistantPaths.claimAndRename(gone, to: other))
        XCTAssertFalse(fm.fileExists(atPath: other.path))
    }

    @MainActor
    func testImportAsksForAllItsFoldersAndHasALimit() async throws {
        let fm = FileManager.default
        var paths: [AssistantJSON] = []
        for name in ["A", "B"] {
            let folder = tempDir.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try writeTinyPNG(to: folder.appendingPathComponent("one.png"))
            paths.append(.string(folder.appendingPathComponent("one.png").path))
        }
        let (vm, host, handler) = makeHarness()
        let refused = await callErr(handler, "video_import", ["paths": .array(paths), "expected_revision": .int(vm.revision)])
        XCTAssertEqual(refused, .needs_approval)
        XCTAssertEqual(host.approvals.pendingRequests.map(\.folderName), ["A", "B"])
        XCTAssertTrue(host.jobs.list().isEmpty)

        let many = Array(repeating: paths[0], count: AssistantCatalog.maxImportPaths + 1)
        let tooMany = await callErr(handler, "video_import", ["paths": .array(many), "expected_revision": .int(vm.revision)])
        XCTAssertEqual(tooMany, .invalid)
    }

    @MainActor
    func testFindMediaSaysWhatItCouldNotRead() async throws {
        let fm = FileManager.default
        let folder = tempDir.appendingPathComponent("Locked", isDirectory: true)
        let inner = folder.appendingPathComponent("inner", isDirectory: true)
        try fm.createDirectory(at: inner, withIntermediateDirectories: true)
        try writeTinyPNG(to: folder.appendingPathComponent("one.png"))
        let (_, host, handler) = makeHarness()
        approveFolder(folder, host: host)

        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: inner.path)
        defer { for f in [folder, inner] { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) } }
        let found = try await callObj(handler, "rawboy_find_media", ["folder": .string(folder.path)])
        XCTAssertEqual(found["total"]?.intValue, 1)
        XCTAssertEqual(found["unreadable_folders"]?.intValue, 1)

        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        let locked = await callErr(handler, "rawboy_find_media", ["folder": .string(folder.path)])
        XCTAssertEqual(locked, .failed)
    }

    @MainActor
    func testVideoImportStaleWhenAtClipDeletedMidImport() async throws {
        let fm = FileManager.default
        let mediaDir = tempDir.appendingPathComponent("StaleImport", isDirectory: true)
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let c1 = try await VideoTestClip.make(in: mediaDir, "a.mov", width: 320, height: 180, fps: 30, seconds: 0.5) { _, _, _ in SIMD3(0.4, 0.4, 0.4) }
        let c2 = try await VideoTestClip.make(in: mediaDir, "b.mov", width: 320, height: 180, fps: 30, seconds: 0.5) { _, _, _ in SIMD3(0.6, 0.4, 0.4) }

        let (vm, host, handler) = makeHarness()
        approveFolder(mediaDir, host: host)

        var p = VideoProject()
        let existing = VideoClip(path: c1.path, sourceDuration: 0.5)
        p.clips = [existing]
        vm.use(p, url: nil, dirty: false)

        // Start a drag so the import job waits on commit while we delete the `at` clip!
        vm.beginDrag()
        let started = try await callObj(handler, "video_import", [
            "paths": .array([.string(c2.path)]),
            "at": .string(existing.id.uuidString),
            "expected_revision": .int(vm.revision),
        ])
        let jobID = try XCTUnwrap(started["job"]?.stringValue)
        // Delete the target clip and finish the drag.
        vm.drag { $0.clips.removeAll() }
        vm.endDrag()

        let done = try await callObj(handler, "rawboy_jobs", ["action": .string("wait"), "job": .string(jobID), "seconds": .double(15)])
        XCTAssertEqual(done["state"]?.stringValue, "failed")
        XCTAssertEqual(done["error"]?.objectValue?["code"]?.stringValue, "stale")
        XCTAssertTrue(vm.project.clips.isEmpty)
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
