import AVFoundation
import CryptoKit
import XCTest

/** Generate Music's rules, without the model: prompts, lengths, finishing, the model files and the job on the video. */
final class VideoMusicTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-music-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testLengthsAndPrompt() {
        XCTAssertEqual(VideoMusicRules.length(forVideo: 0), 30)
        XCTAssertEqual(VideoMusicRules.length(forVideo: 2), 5)
        XCTAssertEqual(VideoMusicRules.length(forVideo: 47.3), 47.3)
        XCTAssertEqual(VideoMusicRules.length(forVideo: 600), 120)
        XCTAssertEqual(VideoMusicRules.prompt("calm piano", bpm: nil), "calm piano, instrumental")
        XCTAssertEqual(VideoMusicRules.prompt(" lofi, ", bpm: 85), "lofi, 85 BPM, instrumental")
        XCTAssertEqual(VideoMusicRules.prompt("Instrumental 90 bpm rock"), "Instrumental 90 bpm rock")
        XCTAssertEqual(VideoMusicRules.tempo(" 85 "), 85)
        XCTAssertNil(VideoMusicRules.tempo(""))
        XCTAssertEqual(VideoMusicRules.tempo("7"), 40)
        XCTAssertEqual(VideoMusicRules.tempo("500"), 220)
        XCTAssertNil(VideoMusicRules.tempo("fast"))
    }

    func testPlacement() {
        let whole = VideoMusicRules.placement(track: 30, video: 30)
        XCTAssertEqual(whole.at, 0)
        XCTAssertEqual(whole.loop, false)
        let long = VideoMusicRules.placement(track: 120, video: 300)
        XCTAssertEqual(long.at, 0)
        XCTAssertEqual(long.loop, true)
        let short = VideoMusicRules.placement(track: 10, video: 60)
        XCTAssertNil(short.at)
        XCTAssertNil(short.loop)
        XCTAssertNil(VideoMusicRules.placement(track: 30, video: 0).at)
    }

    func testFinishingKeepsTheLengthAndNeverClips() {
        let rate = VideoMusicRules.sampleRate
        let loud = (0..<rate * 3).map { Float(sin(Double($0) * 0.05)) * 1.5 }
        let audio = VideoMusicAudio(left: loud + [Float](repeating: 0, count: rate), right: loud + [Float](repeating: .nan, count: rate))
        let out = VideoMusicFinish.track(audio, seconds: 2)
        XCTAssertEqual(out.count, rate * 2)
        XCTAssertLessThanOrEqual(out.left.map(abs).max()!, VideoMusicFinish.ceiling + 1e-6)
        XCTAssertGreaterThan(out.left.map(abs).max()!, 0.85)
        XCTAssertEqual(out.left.last!, 0, accuracy: 1e-4)
        XCTAssertTrue(out.right.allSatisfy(\.isFinite))
        // Silence at the end is trimmed before the fade, then the length is made up with silence.
        let short = VideoMusicFinish.track(VideoMusicAudio(left: [0.5, 0.5] + [Float](repeating: 0, count: 100), right: [0.5, 0.5]), seconds: 1)
        XCTAssertEqual(short.count, rate)
        XCTAssertEqual(short.left[1000], 0)
    }

    func testWavReadsBack() throws {
        let rate = VideoMusicRules.sampleRate
        let audio = VideoMusicAudio(left: (0..<rate).map { Float($0 % 100) / 200 }, right: [Float](repeating: -0.25, count: rate))
        let url = folder.appendingPathComponent("a.wav")
        try VideoMusicFinish.wav(audio).write(to: url)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, Int64(rate))
        XCTAssertEqual(file.fileFormat.sampleRate, Double(rate))
        XCTAssertEqual(file.fileFormat.channelCount, 2)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
        try file.read(into: buffer)
        XCTAssertEqual(buffer.floatChannelData![0][55], 55.0 / 200, accuracy: 1e-6)
        XCTAssertEqual(buffer.floatChannelData![1][7], -0.25, accuracy: 1e-6)
    }

    func testNamesNeverOverwrite() throws {
        let first = VideoMusicFinish.free(in: folder)
        XCTAssertEqual(first.lastPathComponent, "Music 1.wav")
        try Data().write(to: first)
        XCTAssertEqual(VideoMusicFinish.free(in: folder).lastPathComponent, "Music 2.wav")
    }

    func testNpzReadsStoredAndDeflatedEntries() throws {
        // numpy's own zips, made here by the system's zip so that the reader isn't only checked against itself.
        let header = "{'descr': '<f4', 'fortran_order': False, 'shape': (2, 3), }"
        let text = header + String(repeating: " ", count: 64 - (10 + header.count + 1) % 64) + "\n"
        var npy = Data([0x93]) + Data("NUMPY".utf8) + Data([1, 0, UInt8(text.count & 255), UInt8(text.count >> 8)]) + Data(text.utf8)
        for v: Float in [1, 2, 3, 4, 5, 6] { withUnsafeBytes(of: v.bitPattern.littleEndian) { npy.append(contentsOf: $0) } }
        try npy.write(to: folder.appendingPathComponent("a.npy"))
        for (name, level) in [("stored.npz", "-0"), ("deflated.npz", "-9")] {
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.currentDirectoryURL = folder
            zip.arguments = ["-q", level, name, "a.npy"]
            try zip.run()
            zip.waitUntilExit()
            let array = try VideoMusicNpz(url: folder.appendingPathComponent(name)).array("a")
            XCTAssertEqual(array.type, "<f4", name)
            XCTAssertEqual(array.shape, [2, 3], name)
            XCTAssertEqual(array.data.count, 24, name)
            XCTAssertEqual(array.data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: Float.self) }, 6, name)
        }
        XCTAssertThrowsError(try VideoMusicNpz(data: Data("not a zip".utf8)))
    }

    /** The real tokenizer against SentencePiece's ids: needs the model, so only when `RAWBOY_MUSIC_MODELS` and `…_PARITY` are set. */
    func testTokensMatchSentencePiece() throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["RAWBOY_MUSIC_MODELS"], let parity = env["RAWBOY_MUSIC_PARITY"] else {
            throw XCTSkip("RAWBOY_MUSIC_MODELS and RAWBOY_MUSIC_PARITY aren't set")
        }
        struct Tokens: Decodable { let texts: [String]; let ids: [[Int]] }
        let t = try JSONDecoder().decode(Tokens.self, from: Data(contentsOf: URL(fileURLWithPath: parity).appendingPathComponent("tokens.json")))
        let npz = try VideoMusicNpz(url: URL(fileURLWithPath: models).appendingPathComponent("t5gemma_f16.npz"))
        let tokenizer = try VideoMusicTokenizer(model: try npz.array("TOKENIZER_MODEL").data)
        for (text, ids) in zip(t.texts, t.ids) { XCTAssertEqual(tokenizer.encode(text), ids, text.debugDescription) }
    }

    /** A tokenizer of our own, so that the rules run without the model. */
    func testTokenizerMergesByScoreAndFallsBackToBytes() throws {
        func field(_ number: Int, _ bytes: Data) -> Data { Data([UInt8(number << 3 | 2), UInt8(bytes.count)]) + bytes }
        func piece(_ text: String, _ score: Float, type: UInt8 = 1) -> Data {
            var body = field(1, Data(text.utf8)) + Data([0x15])
            withUnsafeBytes(of: score.bitPattern.littleEndian) { body.append(contentsOf: $0) }
            body += Data([0x18, type])
            return field(1, body)
        }
        var model = piece("<unk>", 0, type: 2)
        for (i, text) in ["a", "b", "c", "▁", "ab", "bc", "▁ab"].enumerated() { model += piece(text, -Float([9, 9, 9, 9, 3, 2, 4][i])) }
        for byte in 0..<256 { model += piece(String(format: "<0x%02X>", byte), 0, type: 6) }
        model += field(2, Data([0x18, 2]))                      // the trainer's model type: BPE
        let tokenizer = try VideoMusicTokenizer(model: model)
        XCTAssertEqual(tokenizer.encode("abc"), [1, 6])          // "bc" scores higher than "ab"
        XCTAssertEqual(tokenizer.encode(" ab"), [7])
        XCTAssertEqual(tokenizer.encode("é"), [8 + 0xC3, 8 + 0xA9])
        XCTAssertEqual(tokenizer.encode(""), [])
    }

    // MARK: Download

    private func model(_ bytes: Data, sha256: String? = nil) -> (VideoMusicModel, URL) {
        let source = folder.appendingPathComponent("source.bin")
        try? bytes.write(to: source)
        let hash = sha256 ?? SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let file = VideoMusicModel.File(name: "w.npz", size: Int64(bytes.count), sha256: hash, url: source)
        return (VideoMusicModel(files: [file]), folder.appendingPathComponent("Music", isDirectory: true))
    }

    func testInstalledOnlyWhenWholeAndRemovable() throws {
        let bytes = Data((0..<1000).map { UInt8($0 & 255) })
        let (m, to) = model(bytes)
        XCTAssertFalse(m.isInstalled(in: to))
        XCTAssertEqual(m.missing(in: to), 1000)
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        try bytes.prefix(400).write(to: to.appendingPathComponent("w.npz.part"))
        XCTAssertFalse(m.isInstalled(in: to))
        try bytes.prefix(400).write(to: to.appendingPathComponent("w.npz"))
        XCTAssertFalse(m.isInstalled(in: to))
        try bytes.write(to: to.appendingPathComponent("w.npz"))
        XCTAssertTrue(m.isInstalled(in: to))
        try m.remove(from: to)
        XCTAssertFalse(FileManager.default.fileExists(atPath: to.appendingPathComponent("w.npz").path))
    }

    // MARK: The job on the video

    private final class Tone: VideoMusicMaking, @unchecked Sendable {
        var unavailable: String? { nil }
        var asked: VideoMusicRequest?
        func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
            asked = request
            try work.check()
            let count = Int(request.seconds * Double(VideoMusicRules.sampleRate))
            let wave = (0..<count).map { Float(sin(Double($0) * 0.03)) * 0.4 }
            return VideoMusicAudio(left: wave, right: wave)
        }
    }

    func testTrackPeaksFollowTheLoudness() {
        let quiet = [Float](repeating: 0.1, count: 1000), loud = [Float](repeating: -0.5, count: 1000)
        let peaks = VideoMusicFinish.peaks(VideoMusicAudio(left: quiet + loud, right: quiet + quiet), count: 4)
        XCTAssertEqual(peaks, [0.2, 0.2, 1, 1])
        XCTAssertEqual(VideoMusicFinish.peaks(VideoMusicAudio(left: [0, 0], right: [0, 0]), count: 3), [0, 0, 0])
        XCTAssertEqual(VideoMusicFinish.peaks(VideoMusicAudio(left: [], right: [])), [])
    }

    /** The title bar's New Project: off on an empty, never-saved project; its action leaves an empty one. */
    @MainActor
    func testNewProjectButton() throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        defer { store.removePersistentDomain(forName: folder.lastPathComponent) }
        let model = VideoEditorModel(store: store, recovery: folder.appendingPathComponent("Autosave"))
        XCTAssertFalse(model.canStartNew)
        model.edit { $0.fadeIn = 1 }
        XCTAssertNotEqual(model.project, VideoProject())
        XCTAssertTrue(model.canStartNew)
        model.newProject()
        XCTAssertEqual(model.project, VideoProject())
        XCTAssertNil(model.projectURL)
        XCTAssertFalse(model.canStartNew)
    }

    @MainActor
    func testGenerateAddAndUndo() async throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        defer { store.removePersistentDomain(forName: folder.lastPathComponent) }
        let model = VideoEditorModel(store: store, recovery: folder.appendingPathComponent("Autosave"))
        let maker = Tone()
        model.musicMaker = maker
        model.musicModel = VideoMusicModel(files: [])
        model.musicFolder = folder
        model.projectURL = folder.appendingPathComponent("p.rbvideo")
        model.showMusic()
        XCTAssertTrue(model.showingMusic)
        XCTAssertEqual(model.music.seconds, 30)
        model.music.seconds = 6
        model.music.description = "calm piano"
        model.music.tempo = "70"
        model.generateMusic()
        for _ in 0..<200 where model.music.takes.isEmpty || model.music.work != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        let take = try XCTUnwrap(model.music.takes.first)
        XCTAssertEqual(take.seconds, 6)
        XCTAssertEqual(maker.asked?.prompt, "calm piano, 70 BPM, instrumental")
        XCTAssertEqual(maker.asked?.seconds, 6 + VideoMusicRules.spare)
        XCTAssertTrue(model.project.audio.isEmpty)
        model.addMusicTake()
        XCTAssertFalse(model.showingMusic)
        for _ in 0..<200 where model.project.audio.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.project.audio.count, 1)
        guard model.project.audio.count == 1 else { return }
        XCTAssertEqual(model.project.audio[0].path, folder.appendingPathComponent("Music 1.wav").path)
        XCTAssertFalse(model.project.audio[0].isVoice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.url.path))
        model.undo()
        XCTAssertTrue(model.project.audio.isEmpty)
    }
}

/** Generate Music with ACE-Step, and with both models. */
final class VideoAceStepTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /** The description goes as typed, never to be rewritten by the planner; the tempo is the field's before the text's. */
    func testRequestKeepsTheDescription() {
        let asked = AceStepMaker.request(VideoMusicRequest(prompt: "folk, ~110 BPM, 6/8 lilt", seconds: 32, seed: 42))
        XCTAssertEqual(asked["caption"] as? String, "folk, ~110 BPM, 6/8 lilt")
        XCTAssertEqual(asked["use_cot_caption"] as? Bool, false)
        XCTAssertEqual(asked["lyrics"] as? String, "[Instrumental]")
        XCTAssertEqual(asked["bpm"] as? Int, 110)
        XCTAssertEqual(asked["timesignature"] as? String, "6")
        XCTAssertEqual(AceStepMaker.request(VideoMusicRequest(prompt: "90 BPM, 70 BPM", seconds: 5, seed: 1, bpm: 120))["bpm"] as? Int, 120)
        XCTAssertEqual(AceStepMaker.tempo(in: "90 BPM, 70 BPM"), 70)
        XCTAssertNil(AceStepMaker.request(VideoMusicRequest(prompt: "calm piano", seconds: 5, seed: 1))["bpm"])
    }

    /** Stand-ins for the two programs: the first writes the second's request, the second a WAV; a failure says why. */
    func testRunsBothProgramsAndReadsTheirSound() async throws {
        let sound = folder.appendingPathComponent("sound.wav")
        let tone = [Float](repeating: 0.25, count: 4800)
        try VideoMusicFinish.wav(VideoMusicAudio(left: tone, right: tone, sampleRate: 48_000)).write(to: sound)
        func program(_ name: String, _ body: String) throws {
            let url = folder.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        let maker = AceStepMaker(helpers: folder)
        XCTAssertNotNil(maker.unavailable)
        try program("ace-lm", "cp \"$4\" \"${4%.json}0.json\"")
        try program("ace-synth", "cp '\(sound.path)' \"${4%.json}0.wav\"")
        XCTAssertNil(maker.unavailable)
        let audio = try await maker.make(VideoMusicRequest(prompt: "piano", seconds: 5, seed: 1), models: folder, work: VideoWork())
        XCTAssertEqual(audio.sampleRate, 48_000)
        XCTAssertEqual(audio.count, 4800)
        XCTAssertEqual(audio.left[100], 0.25, accuracy: 0.001)
        try program("ace-synth", "echo '[Ace-Synth] FATAL: no room' >&2; exit 1")
        do {
            _ = try await maker.make(VideoMusicRequest(prompt: "piano", seconds: 5, seed: 1), models: folder, work: VideoWork())
            XCTFail("the failure was lost")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no room"))
        }
    }

    private final class Silence: VideoMusicMaking, @unchecked Sendable {
        var unavailable: String? { nil }
        func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
            let wave = [Float](repeating: 0.1, count: Int(request.seconds) * VideoMusicRules.sampleRate)
            return VideoMusicAudio(left: wave, right: wave)
        }
    }

    /** The lighter model is offered first; Both makes a take with each, either of which can be added; the choice is kept. */
    @MainActor
    func testBothModelsMakeATakeEach() async throws {
        let store = try XCTUnwrap(UserDefaults(suiteName: folder.lastPathComponent))
        defer { store.removePersistentDomain(forName: folder.lastPathComponent) }
        let model = VideoEditorModel(store: store, recovery: folder.appendingPathComponent("Autosave"))
        model.musicMaker = Silence()
        model.aceMaker = Silence()
        model.musicModel = VideoMusicModel(files: [])
        model.aceModel = VideoMusicModel(files: [])
        model.musicFolder = folder
        model.aceFolder = folder
        model.projectURL = folder.appendingPathComponent("p.rbvideo")
        model.showMusic()
        XCTAssertEqual(model.chosenEngines, [.stableAudio])
        model.music.choice = .both
        model.music.seconds = 6
        model.music.description = "calm piano"
        model.generateMusic()
        for _ in 0..<200 where model.music.takes.count < 2 || model.music.work != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.music.takes.map(\.engine), [.stableAudio, .aceStep])
        let takes = model.music.takes
        guard takes.count == 2 else { return }
        model.addMusicTake(takes[1])
        XCTAssertTrue(takes.allSatisfy { !FileManager.default.fileExists(atPath: $0.url.path) })
        model.music.choice = .stableAudio
        model.showMusic()
        XCTAssertEqual(model.music.choice, .both)
    }
}
