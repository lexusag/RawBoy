import CryptoKit
import Foundation

/**
 * A downloadable model pinned to one Hugging Face commit: each file's exact byte size, SHA-256 hash and URL.
 * RawBoy hosts and bundles none of these weights; they are downloaded on explicit user request only.
 */
struct DownloadableModel: Sendable {
    struct File: Equatable, Sendable {
        let name: String
        let size: Int64
        let sha256: String
        let url: URL
    }

    /** Human-readable name used in space/error messages (e.g. "the music model"). */
    let label: String
    let files: [File]
    var size: Int64 { files.reduce(0) { $0 + $1.size } }

    init(label: String = "the model", files: [File]) {
        self.label = label
        self.files = files
    }

    private static func length(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    /** A file is here only under its own name and at its full size; what is still coming is named "….part". */
    func has(_ file: File, in folder: URL) -> Bool { Self.length(folder.appendingPathComponent(file.name)) == file.size }

    func isInstalled(in folder: URL) -> Bool { files.allSatisfy { has($0, in: folder) } }

    /** Bytes still to fetch. */
    func missing(in folder: URL) -> Int64 {
        files.reduce(0) { sum, f in
            if has(f, in: folder) { return sum }
            let part = Self.length(folder.appendingPathComponent(f.name + ".part")) ?? 0
            return sum + f.size - min(part, f.size)
        }
    }

    /** Takes the model off the disk, and anything half fetched. */
    func remove(from folder: URL) throws {
        for f in files {
            for name in [f.name, f.name + ".part"] {
                let url = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try FileManager.default.removeItem(at: folder) }
    }
}

/**
 * Fetches what is missing of a `DownloadableModel`, resuming `.part` files left from earlier attempts,
 * verifying exact byte size and SHA-256 before moving each file into place.
 */
enum ModelDownload {
    /** Room left free on the disk after the download. */
    static let margin: Int64 = 500_000_000

    static func run(_ model: DownloadableModel, to folder: URL, work: VideoWork,
                    configuration: URLSessionConfiguration = .ephemeral) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let need = model.missing(in: folder)
        guard need > 0 || !model.isInstalled(in: folder) else { return }
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free < need + margin {
            throw VideoMusicFailure(message: "Not enough free space: \(model.label) needs \(text(need + margin)) and this disk has \(text(free)).")
        }
        let total = max(1, model.size)
        var before = model.size - need
        for file in model.files where !model.has(file, in: folder) {
            let part = folder.appendingPathComponent(file.name + ".part")
            var kept = (try? FileManager.default.attributesOfItem(atPath: part.path))?[.size] as? Int64 ?? 0
            if kept > file.size {
                try FileManager.default.removeItem(at: part)
                kept = 0
            }
            before -= kept
            if kept < file.size {
                let base = before
                try await fetch(file, into: part, from: kept, work: work, configuration: configuration) { have in
                    work.progress = Double(base + have) / Double(total)
                }
            }
            try work.check()
            guard try hash(of: part, work: work) == file.sha256,
                  (try FileManager.default.attributesOfItem(atPath: part.path))[.size] as? Int64 == file.size else {
                try FileManager.default.removeItem(at: part)
                throw VideoMusicFailure(message: "\(file.name) arrived damaged and was thrown away. Try the download again.")
            }
            let done = folder.appendingPathComponent(file.name)
            if FileManager.default.fileExists(atPath: done.path) { try FileManager.default.removeItem(at: done) }
            try FileManager.default.moveItem(at: part, to: done)
            before += file.size
        }
        work.progress = 1
    }

    static func text(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    static func hash(of url: URL, work: VideoWork) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha = SHA256()
        while true {
            try work.check()
            let more = try autoreleasepool { () -> Bool in
                guard let block = try handle.read(upToCount: 4 << 20), !block.isEmpty else { return false }
                sha.update(data: block)
                return true
            }
            if !more { break }
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func fetch(_ file: DownloadableModel.File, into part: URL, from: Int64, work: VideoWork,
                              configuration: URLSessionConfiguration, progress: @escaping @Sendable (Int64) -> Void) async throws {
        var request = URLRequest(url: file.url)
        if from > 0 { request.setValue("bytes=\(from)-", forHTTPHeaderField: "Range") }
        let receiver = Receiver(part: part, from: from, limit: file.size, work: work, progress: progress)
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        // Cancel also while nothing arrives.
        let watch = Task {
            while !Task.isCancelled {
                if work.isCancelled { task.cancel(); return }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watch.cancel() }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            receiver.done = done
            task.resume()
        }
    }

    /** Writes a download to its part file as it arrives. The session calls it on one queue. */
    private final class Receiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let part: URL
        let limit: Int64
        let work: VideoWork
        let progress: @Sendable (Int64) -> Void
        var done: CheckedContinuation<Void, Error>?
        private var have: Int64
        private var handle: FileHandle?
        private var failure: Error?

        init(part: URL, from: Int64, limit: Int64, work: VideoWork, progress: @escaping @Sendable (Int64) -> Void) {
            self.part = part
            have = from
            self.limit = limit
            self.work = work
            self.progress = progress
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            // The part wanted must still be asked for at the address the file really is.
            var next = request
            if let range = task.originalRequest?.value(forHTTPHeaderField: "Range") { next.setValue(range, forHTTPHeaderField: "Range") }
            completionHandler(next)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            do {
                switch status {
                case 206 where have > 0:
                    handle = try FileHandle(forWritingTo: part)
                    try handle?.seekToEnd()
                case 200:
                    // The whole file again: a part kept from before is started over.
                    have = 0
                    guard FileManager.default.createFile(atPath: part.path, contents: nil) else {
                        throw VideoMusicFailure(message: "Cannot write to \(part.deletingLastPathComponent().path).")
                    }
                    handle = try FileHandle(forWritingTo: part)
                case 401, 403:
                    throw VideoMusicFailure(message: "Hugging Face refused the download (HTTP \(status)): it now asks for an account or a licence to be accepted, and RawBoy sends neither.")
                default:
                    throw VideoMusicFailure(message: "Hugging Face answered HTTP \(status).")
                }
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil else { return }
            if work.isCancelled { dataTask.cancel(); return }
            do {
                guard have + Int64(data.count) <= limit else {
                    try? handle?.truncate(atOffset: 0)
                    throw VideoMusicFailure(message: "The download is longer than the file should be.")
                }
                try handle?.write(contentsOf: data)
                have += Int64(data.count)
                progress(have)
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            try? handle?.close()
            handle = nil
            if work.isCancelled { done?.resume(throwing: CancellationError()) }
            else if let failure = failure ?? error { done?.resume(throwing: failure) }
            else if have < limit { done?.resume(throwing: VideoMusicFailure(message: "The download stopped early. Try again: it goes on from here.")) }
            else { done?.resume() }
            done = nil
        }
    }
}

/**
 * The music model's files: where they come from (Stability's own repository on Hugging Face, at one commit), how big they
 * are and what they must hash to. RawBoy hosts and bundles none of them.
 */
typealias VideoMusicModel = DownloadableModel

extension DownloadableModel {
    static let revision = "30cb2644da54bfa63275d1bc7f1fa67fc718680f"

    static let standard: DownloadableModel = {
        func file(_ name: String, _ size: Int64, _ sha: String) -> File {
            File(name: name, size: size, sha256: sha,
                 url: URL(string: "https://huggingface.co/stabilityai/stable-audio-3-optimized/resolve/\(revision)/MLX/\(name)")!)
        }
        return DownloadableModel(label: "the music model", files: [
            file("t5gemma_f16.npz", 567_443_068, "8deb20489f36d9aec539f26c9c67321f99bc5fe300d470435ed6e76be4f16bbd"),
            file("dit_sm-music_f16.npz", 919_193_814, "8ed3f38e2597f361ee675051f1265d9aa2ae2fffce1c61acd2e9fe31e1db1cbc"),
            file("same_s_decoder_f32.npz", 218_090_820, "909928a8e6937c1ebe6ac4b729f0462bd3773704a11ea18278e42671dc69bfe4"),
        ])
    }()

    /** Where the app keeps the music model. */
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RawBoy Desktop/Music", isDirectory: true)
}

extension DownloadableModel {
    static let aceStepRevision = "666ac70204440867d8c01ba4b119cc79c95b370a"

    /** ACE-Step 1.5 as GGUF files, from acestep.cpp's author's repository on Hugging Face, at one commit. */
    static let aceStep: DownloadableModel = {
        func file(_ name: String, _ size: Int64, _ sha: String) -> File {
            File(name: name, size: size, sha256: sha,
                 url: URL(string: "https://huggingface.co/Serveurperso/ACE-Step-1.5-GGUF/resolve/\(aceStepRevision)/\(name)")!)
        }
        return DownloadableModel(label: "the ACE-Step model", files: [
            file("Qwen3-Embedding-0.6B-Q8_0.gguf", 784_144_960, "972f23255e46adfe744a0eb9a0039f3c63988f65753b0968d776e8b27168c321"),
            file(AceStepMaker.lm, 1_975_837_568, "726f99a82f050b32ebc5c5e36acaa9d7acd06bfe5e579a62b00e0d0d6d0b7ec6"),
            file(AceStepMaker.synth, 2_549_528_000, "288f708a61cfc241013a98a62f98ba331f83fe34d0d3559acdd9b0f6a2f7cd6b"),
            file("vae-BF16.gguf", 337_420_928, "0599862ac5d15cd308e1d2e368373aea6c02e25ebd1737ad4a4562a0901b0ef8"),
        ])
    }()

    /** Where the app keeps ACE-Step: a folder of its own beside the other model's files. */
    static let aceStepFolder = folder.appendingPathComponent("ACE-Step", isDirectory: true)
}

/** Music model download entry point delegating to the generalised `ModelDownload`. */
enum VideoMusicDownload {
    static var margin: Int64 { ModelDownload.margin }

    static func run(_ model: VideoMusicModel, to folder: URL, work: VideoWork,
                    configuration: URLSessionConfiguration = .ephemeral) async throws {
        try await ModelDownload.run(model, to: folder, work: work, configuration: configuration)
    }

    static func text(_ bytes: Int64) -> String { ModelDownload.text(bytes) }

    static func hash(of url: URL, work: VideoWork) throws -> String {
        try ModelDownload.hash(of: url, work: work)
    }
}
