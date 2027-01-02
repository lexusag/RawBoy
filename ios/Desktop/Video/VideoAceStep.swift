import AVFoundation
import Foundation

/*
 * Generate Music's second model: ACE-Step 1.5 (2B turbo, 8-bit), run by acestep.cpp's two programs in the app's
 * Contents/Helpers (ios/native/acestep.sh): `ace-lm` plans the music, `ace-synth` makes the sound. Programs of their own,
 * never linked: their memory is gone when they end, and Cancel ends them.
 */
final class AceStepMaker: VideoMusicMaking, @unchecked Sendable {
    static let lm = "acestep-5Hz-lm-1.7B-Q8_0.gguf"
    static let synth = "acestep-v15-turbo-Q8_0.gguf"

    private let helpers: URL

    init(helpers: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true)) {
        self.helpers = helpers
    }

    var unavailable: String? {
        #if arch(arm64)
        let there = ["ace-lm", "ace-synth"].allSatisfy { FileManager.default.isExecutableFile(atPath: helpers.appendingPathComponent($0).path) }
        return there ? nil : "This build of RawBoy has no ACE-Step."
        #else
        return "Making music needs a Mac with Apple silicon."
        #endif
    }

    /**
     * What `ace-lm` is asked. The description stays as typed: left to itself the planner writes a new one, about other
     * music. A tempo and a 6/8 time named in it are passed on as settings, or it picks its own.
     */
    static func request(_ request: VideoMusicRequest) -> [String: Any] {
        var out: [String: Any] = [
            "lm_model": lm, "synth_model": synth, "caption": request.prompt, "lyrics": "[Instrumental]", "use_cot_caption": false,
            "duration": request.seconds, "seed": Int(request.seed % (1 << 31)), "lm_seed": Int(request.seed % (1 << 31)),
            "inference_steps": 8, "guidance_scale": 1.0, "shift": 3.0, "output_format": "wav24",
        ]
        if let bpm = request.bpm ?? tempo(in: request.prompt) { out["bpm"] = bpm }
        if request.prompt.contains("6/8") { out["timesignature"] = "6" }
        return out
    }

    /** The last "… BPM" of [text]: the tempo field's comes after any in the description. */
    static func tempo(in text: String) -> Int? {
        guard let pattern = try? NSRegularExpression(pattern: "(\\d{2,3})\\s*BPM", options: .caseInsensitive),
              let match = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let range = Range(match.range(at: 1), in: text), let bpm = Int(text[range]),
              VideoMusicRules.tempos.contains(bpm) else { return nil }
        return bpm
    }

    func make(_ request: VideoMusicRequest, models: URL, work: VideoWork) async throws -> VideoMusicAudio {
        if let unavailable { throw VideoMusicFailure(message: unavailable) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rawboy-ace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = folder.appendingPathComponent("music.json")
        try JSONSerialization.data(withJSONObject: Self.request(request)).write(to: asked)

        work.progress = 0.05
        try await run("ace-lm", request: asked, models: models, in: folder, work: work)
        work.progress = 0.65
        try await run("ace-synth", request: folder.appendingPathComponent("music0.json"), models: models, in: folder, work: work)

        let made = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        guard let wav = made.first(where: { $0.pathExtension == "wav" }) else {
            throw VideoMusicFailure(message: "ACE-Step made no sound.")
        }
        let audio = try Self.read(wav)
        work.progress = 1
        return audio
    }

    private func run(_ program: String, request: URL, models: URL, in folder: URL, work: VideoWork) async throws {
        try work.check()
        // To a file: a pipe nobody empties would stop the program.
        let log = folder.appendingPathComponent(program + ".log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        let process = Process()
        process.executableURL = helpers.appendingPathComponent(program)
        process.arguments = ["--models", models.path, "--request", request.path]
        process.currentDirectoryURL = folder
        process.standardOutput = output
        process.standardError = output
        try process.run()
        while process.isRunning {
            if work.isCancelled || Task.isCancelled {
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let said = (try? String(decoding: Data(contentsOf: log), as: UTF8.self)) ?? ""
            let line = said.split(separator: "\n").last { $0.contains("FATAL") || $0.contains("ERROR") }
            throw VideoMusicFailure(message: "ACE-Step failed: \(line.map(String.init) ?? "it stopped, perhaps for lack of memory.")")
        }
    }

    private static func read(_ url: URL) throws -> VideoMusicAudio {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw VideoMusicFailure(message: "ACE-Step made no sound.")
        }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { throw VideoMusicFailure(message: "ACE-Step made no sound.") }
        let frames = Int(buffer.frameLength), channels = Int(file.processingFormat.channelCount)
        let left = Array(UnsafeBufferPointer(start: data[0], count: frames))
        let right = channels > 1 ? Array(UnsafeBufferPointer(start: data[1], count: frames)) : left
        return VideoMusicAudio(left: left, right: right, sampleRate: Int(file.processingFormat.sampleRate.rounded()))
    }
}
