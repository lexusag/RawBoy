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
    var describeModelInstalled = false

    init(videoModel: VideoEditorModel) {
        self.videoModel = videoModel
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
        ])
        XCTAssertEqual(Set(names).count, names.count, "tool names must be unique")
        XCTAssertEqual(Set(names), AssistantHandler.supportedTools, "every catalog tool must have a handler and vice versa")

        for spec in AssistantCatalog.tools {
            XCTAssertTrue(spec.readOnly, "\(spec.name) is a PR 1 reading tool")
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
    func testRawboyStatusAndValidation() throws {
        let (vm, host, handler) = makeHarness()
        let p = sampleProject()
        vm.use(p, url: URL(fileURLWithPath: "/private/secret_folder/Holiday.rbvideo"), dirty: true)
        host.modeName = "video"

        let ok = handler.handle(AssistantRequest(id: "1", tool: "rawboy_status"))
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
        let badKey = handler.handle(AssistantRequest(id: "2", tool: "rawboy_status", arguments: ["bogus": .bool(true)]))
        XCTAssertEqual(badKey.error?.code, .invalid)
        XCTAssertEqual(badKey.error?.allowed, ["instance"])

        // Wrong type for instance rejected.
        let badType = handler.handle(AssistantRequest(id: "3", tool: "rawboy_status", arguments: ["instance": .int(42)]))
        XCTAssertEqual(badType.error?.code, .invalid)

        // Unknown tool rejected.
        let unknownTool = handler.handle(AssistantRequest(id: "4", tool: "video_edit"))
        XCTAssertEqual(unknownTool.error?.code, .not_found)
        XCTAssertEqual(unknownTool.error?.allowed, AssistantCatalog.tools.map(\.name))
    }

    // MARK: - video_timeline

    @MainActor
    func testVideoTimelineVersionPaginationAndNoPaths() throws {
        let (vm, host, handler) = makeHarness()
        defer { _ = host }
        let p = sampleProject()
        vm.use(p, url: nil, dirty: false)

        // Main timeline read.
        let resp = handler.handle(AssistantRequest(id: "t1", tool: "video_timeline"))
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
        let vResp = handler.handle(AssistantRequest(id: "t2", tool: "video_timeline", arguments: ["version": .string(verID)]))
        XCTAssertNil(vResp.error)
        let vObj = try XCTUnwrap(vResp.result?.objectValue)
        XCTAssertEqual(vObj["width"]?.intValue, 1080)
        XCTAssertEqual(vObj["height"]?.intValue, 1920)
        let vClips = try XCTUnwrap(vObj["clips"]?.arrayValue)
        XCTAssertEqual(vClips[1].objectValue?["hidden"]?.boolValue, true)

        // Unknown version UUID -> not_found.
        let missingVer = handler.handle(AssistantRequest(id: "t3", tool: "video_timeline", arguments: ["version": .string(UUID().uuidString)]))
        XCTAssertEqual(missingVer.error?.code, .not_found)

        // Invalid cursor & unknown field -> invalid.
        XCTAssertEqual(handler.handle(AssistantRequest(id: "t4", tool: "video_timeline", arguments: ["cursor": .string("abc")])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "t5", tool: "video_timeline", arguments: ["cursor": .int(0)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "t6", tool: "video_timeline", arguments: ["extra": .string("x")])).error?.code, .invalid)

        // Pagination over 250 clips.
        var big = VideoProject()
        big.clips = (0..<250).map { VideoClip(path: "/dir/c\($0).mov", sourceDuration: 1.0) }
        vm.use(big, url: nil, dirty: false)

        let page1 = try XCTUnwrap(handler.handle(AssistantRequest(id: "p1", tool: "video_timeline")).result?.objectValue)
        XCTAssertEqual(page1["clips"]?.arrayValue?.count, 200)
        XCTAssertEqual(page1["total_clips"]?.intValue, 250)
        XCTAssertEqual(page1["next"]?.stringValue, "200")

        let page2 = try XCTUnwrap(handler.handle(AssistantRequest(id: "p2", tool: "video_timeline", arguments: ["cursor": .string("200")])).result?.objectValue)
        XCTAssertEqual(page2["clips"]?.arrayValue?.count, 50)
        XCTAssertNil(page2["next"])
    }

    // MARK: - video_catalog

    @MainActor
    func testVideoCatalogAllKindsAndErrors() throws {
        let (_, host, handler) = makeHarness()
        defer { _ = host }

        for kind in AssistantCatalog.catalogKinds {
            let resp = handler.handle(AssistantRequest(id: "c-\(kind)", tool: "video_catalog", arguments: ["kind": .string(kind)]))
            XCTAssertNil(resp.error, "kind \(kind) should succeed")
            let obj = try XCTUnwrap(resp.result?.objectValue)
            XCTAssertEqual(obj["kind"]?.stringValue, kind)
            XCTAssertNotNil(obj["items"])
        }

        // Missing required kind.
        let missing = handler.handle(AssistantRequest(id: "c-miss", tool: "video_catalog"))
        XCTAssertEqual(missing.error?.code, .invalid)
        XCTAssertEqual(missing.error?.allowed, AssistantCatalog.catalogKinds)

        // Invalid kind value.
        let badKind = handler.handle(AssistantRequest(id: "c-bad", tool: "video_catalog", arguments: ["kind": .string("fonts")]))
        XCTAssertEqual(badKind.error?.code, .invalid)
        XCTAssertEqual(badKind.error?.allowed, AssistantCatalog.catalogKinds)

        // Wrong type (bool) and unknown field.
        XCTAssertEqual(handler.handle(AssistantRequest(id: "c-bool", tool: "video_catalog", arguments: ["kind": .bool(true)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "c-extra", tool: "video_catalog", arguments: ["kind": .string("transitions"), "foo": .int(1)])).error?.code, .invalid)
    }

    // MARK: - video_transcript

    @MainActor
    func testVideoTranscriptFilteringPaginationAndErrors() throws {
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
        let r1 = try XCTUnwrap(handler.handle(AssistantRequest(
            id: "tr1",
            tool: "video_transcript",
            arguments: ["clip": .string(clip1.id.uuidString), "from": .double(1.0), "to": .double(3.0)]
        )).result?.objectValue)
        let part = try XCTUnwrap(r1["parts"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(part["clip"]?.stringValue, clip1.id.uuidString)
        XCTAssertEqual(part["language"]?.stringValue, "en")
        XCTAssertEqual(part["words"]?.arrayValue, [
            .array([.double(1.5), .double(2), .string("Hello")]),
            .array([.double(2.1), .double(2.6), .string("world")]),
        ])

        // Clip without transcript.
        let r2 = try XCTUnwrap(handler.handle(AssistantRequest(
            id: "tr2",
            tool: "video_transcript",
            arguments: ["clip": .string(clip2.id.uuidString)]
        )).result?.objectValue)
        XCTAssertEqual(r2["without_transcript"]?.arrayValue, [.string(clip2.id.uuidString)])
        XCTAssertEqual(r2["parts"]?.arrayValue, [])

        // Whole timeline.
        let rAll = try XCTUnwrap(handler.handle(AssistantRequest(id: "tr3", tool: "video_transcript")).result?.objectValue)
        XCTAssertEqual(rAll["total_words"]?.intValue, 3)
        XCTAssertEqual(rAll["parts"]?.arrayValue?.count, 1)
        XCTAssertEqual(rAll["without_transcript"]?.arrayValue, [.string(clip2.id.uuidString)])

        // Validation errors.
        XCTAssertEqual(handler.handle(AssistantRequest(id: "tr4", tool: "video_transcript", arguments: ["clip": .string(UUID().uuidString)])).error?.code, .not_found)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "tr5", tool: "video_transcript", arguments: ["from": .double(5), "to": .double(2)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "tr6", tool: "video_transcript", arguments: ["from": .bool(true)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "tr7", tool: "video_transcript", arguments: ["unknown": .int(1)])).error?.code, .invalid)

        // Pagination over 1,700 words.
        var manyWords: [VideoWord] = []
        for i in 0..<1700 {
            let t = 1.0 + Double(i) * 0.004
            manyWords.append(VideoWord(from: t, to: t + 0.003, text: "w\(i)"))
        }
        vm.learn { $0.transcripts[clip1.path] = VideoTranscript(language: "en", words: manyWords) }

        let pg1 = try XCTUnwrap(handler.handle(AssistantRequest(
            id: "tr-p1",
            tool: "video_transcript",
            arguments: ["clip": .string(clip1.id.uuidString)]
        )).result?.objectValue)
        XCTAssertEqual(pg1["parts"]?.arrayValue?.first?.objectValue?["words"]?.arrayValue?.count, 1500)
        XCTAssertEqual(pg1["next"]?.stringValue, "1500")

        let pg2 = try XCTUnwrap(handler.handle(AssistantRequest(
            id: "tr-p2",
            tool: "video_transcript",
            arguments: ["clip": .string(clip1.id.uuidString), "cursor": .string("1500")]
        )).result?.objectValue)
        XCTAssertEqual(pg2["parts"]?.arrayValue?.first?.objectValue?["words"]?.arrayValue?.count, 200)
        XCTAssertNil(pg2["next"])
    }

    // MARK: - video_moments

    @MainActor
    func testVideoMomentsPausesSpeechBeatsDropsAndErrors() throws {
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

        let resp = try XCTUnwrap(handler.handle(AssistantRequest(
            id: "m1",
            tool: "video_moments",
            arguments: [
                "kinds": .array([.string("pauses"), .string("speech"), .string("beats"), .string("drops")]),
                "min_pause": .double(1.5),
            ]
        )).result?.objectValue)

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
        let both = try XCTUnwrap(handler.handle(AssistantRequest(id: "both", tool: "video_moments", arguments: [
            "kinds": .array([.string("pauses")]), "clip": .string(clip1.id.uuidString),
        ])).result?.objectValue?["pauses"]?.arrayValue?.first?.objectValue)
        XCTAssertEqual(both["from"]?.stringValue, "transcript")
        XCTAssertEqual(both["ranges"]?.arrayValue, [.array([.double(4), .double(6), .double(3)])])

        // Validation errors.
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m2", tool: "video_moments")).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m3", tool: "video_moments", arguments: ["kinds": .array([])])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m4", tool: "video_moments", arguments: ["kinds": .array([.string("bogus")])])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m5", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "min_pause": .double(0)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m6", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "min_pause": .bool(true)])).error?.code, .invalid)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m7", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "clip": .string(UUID().uuidString)])).error?.code, .not_found)
        XCTAssertEqual(handler.handle(AssistantRequest(id: "m8", tool: "video_moments", arguments: ["kinds": .array([.string("pauses")]), "extra": .int(1)])).error?.code, .invalid)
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
}
