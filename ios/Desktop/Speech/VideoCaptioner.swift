import Foundation
import WhisperKit

/**
 * Writes down speech with Whisper (large-v3 turbo, compressed to about 0.6 GB) through WhisperKit, on this Mac's own
 * Neural Engine. Apple's speech recognition has no Ukrainian model that runs on the device. Generating captions never
 * sends sound or text over the network (only the model download on first use); transcripts stay on the Mac unless you
 * switch on *Let Claude edit* in Settings › Claude, in which case Claude can read them through the MCP helper.
 *
 * Kept in a folder of its own: everything else of Video mode builds without WhisperKit (the engine's tests do).
 */
final class VideoCaptioner: VideoCaptioning, @unchecked Sendable {
    /** The best model that still runs several times faster than real time on every Apple silicon Mac. */
    private static let model = "large-v3-v20240930_626MB"
    private static let folderKey = "desktop.video.speechModel"

    /** Application Support/RawBoy Desktop/Speech: not Caches, which the system empties. */
    private static var home: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RawBoy Desktop/Speech", isDirectory: true)
    }

    /** One at a time: the model takes over a gigabyte once it is loaded. */
    private let turn = Turn()

    func transcribe(_ url: URL, language: String?, work: VideoWork,
                    status: @escaping @Sendable (String) -> Void) async throws -> VideoTranscript {
        // Whisper stops when its callback says so; a download only when its task is cancelled.
        let job = Task { try await self.turn.take { try await self.run(url, language, work, status) } }
        let watch = Task {
            while !Task.isCancelled {
                if work.isCancelled { job.cancel(); return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watch.cancel() }
        do {
            return try await job.value
        } catch {
            try work.check()  // whatever a stopped download calls it, it was the person's Cancel
            throw error
        }
    }

    private func run(_ url: URL, _ language: String?, _ work: VideoWork,
                     _ status: @escaping @Sendable (String) -> Void) async throws -> VideoTranscript {
        let folder = try await modelFolder(work, status)
        try work.check()
        status("Getting the speech model ready (the first time takes a few minutes)")
        work.progress = 0
        let whisper = try await WhisperKit(WhisperKitConfig(
            model: Self.model, downloadBase: Self.home, modelFolder: folder.path, tokenizerFolder: Self.home,
            verbose: false, logLevel: .error, load: true, download: false))
        try work.check()

        status("Writing captions for \(url.lastPathComponent)")
        var samples: [Float] = []
        try await VideoSound.read(url, sampleRate: 16_000, channels: 1) { samples.append(contentsOf: $0) }
        try work.check()
        guard !samples.isEmpty else { return VideoTranscript(language: language ?? "en", words: []) }
        let options = DecodingOptions(task: .transcribe, language: language, detectLanguage: language == nil,
                                      skipSpecialTokens: true, wordTimestamps: true, chunkingStrategy: .vad)
        let ticker = Task {
            while !Task.isCancelled {
                work.progress = whisper.progress.fractionCompleted
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { ticker.cancel() }
        let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options) { _ in work.isCancelled ? false : nil }
        try work.check()
        let words = results.flatMap(\.segments).flatMap { $0.words ?? [] }.sorted { $0.start < $1.start }
        return VideoTranscript(language: language ?? results.first?.language ?? "en", words: words.compactMap { w in
            let text = w.word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return VideoWord(from: Double(w.start), to: Double(max(w.end, w.start + 0.05)), text: text)
        })
    }

    /** The model's folder, downloaded when it isn't there. */
    private func modelFolder(_ work: VideoWork, _ status: @escaping @Sendable (String) -> Void) async throws -> URL {
        // The path is kept only after a whole download, so half a model is never taken for one.
        if let path = UserDefaults.standard.string(forKey: Self.folderKey), FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        status("Downloading the speech model (0.6 GB, once)")
        try FileManager.default.createDirectory(at: Self.home, withIntermediateDirectories: true)
        let folder = try await WhisperKit.download(variant: Self.model, downloadBase: Self.home) { work.progress = $0.fractionCompleted }
        UserDefaults.standard.set(folder.path, forKey: Self.folderKey)
        return folder
    }

    /** Lets one job run at a time, in the order they came. */
    private actor Turn {
        private var last: Task<Void, Never>?

        func take<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
            let before = last
            let mine = Task { () -> Result<T, Error> in
                await before?.value
                do { return .success(try await body()) } catch { return .failure(error) }
            }
            last = Task { _ = await mine.value }
            return try await withTaskCancellationHandler { try await mine.value.get() } onCancel: { mine.cancel() }
        }
    }
}
