import Foundation

/**
 * Formats this Mac's AVFoundation doesn't play (MKV, WebM, MPEG-1/2 program and transport streams, AVI, MXF, Ogg, FLV,
 * WMV…) become ProRes 422 proxies through an `ffmpeg` the person has installed themselves (Homebrew or MacPorts). It is
 * run as a separate program; RawBoy neither ships nor links it. Proxies go into a `RawBoy Proxies` folder next to the
 * source (or the caches folder when that one is read-only) and are reused on the next import.
 */
enum VideoConverter {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static let candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]

    /** The installed ffmpeg, if any. */
    static var ffmpeg: String? { candidates.first { FileManager.default.isExecutableFile(atPath: $0) } }

    /** Extensions that always go through ffmpeg (AVFoundation can't open them, or opens them without picture). */
    static let foreign: Set<String> = ["mkv", "webm", "avi", "mpg", "mpeg", "m2v", "vob", "ts", "m2ts", "mts", "mxf", "ogv",
                                       "ogg", "flv", "wmv", "asf", "divx", "rm", "rmvb", "3g2"]

    static func isForeign(_ url: URL) -> Bool { foreign.contains(url.pathExtension.lowercased()) }

    /** Where [source]'s proxy goes when its folder is writable: `RawBoy Proxies/<name> (proxy).mov` beside it. */
    static func localProxyURL(for source: URL) -> URL {
        source.deletingLastPathComponent().appendingPathComponent("RawBoy Proxies", isDirectory: true)
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent + " (proxy).mov")
    }

    /** Where [source]'s proxy goes: the scratch folder if one is set, else [localProxyURL] when its folder can be written, else the caches. */
    static func proxyURL(for source: URL, scratch: URL? = VideoScratch.chosen) -> URL {
        let local = localProxyURL(for: source)
        if let scratch, let folder = VideoScratch.folder(for: source, in: scratch) {
            return folder.appendingPathComponent(local.lastPathComponent)
        }
        let folder = local.deletingLastPathComponent()
        if (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
           FileManager.default.isWritableFile(atPath: folder.path) {
            return local
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RawBoy Desktop/Proxies", isDirectory: true)
        try? FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        return caches.appendingPathComponent(local.lastPathComponent)
    }

    /**
     * Converts [source] to a ProRes 422 proxy (10-bit, interlaced frames deinterlaced, PCM sound) and returns it; an
     * existing proxy newer than the source is reused.
     */
    static func convert(_ source: URL) async throws -> URL {
        guard let ffmpeg else {
            throw Failure(message: "\(source.lastPathComponent) needs ffmpeg to be converted. Install it (for example with "
                + "Homebrew: brew install ffmpeg) and add the file again.")
        }
        // One made before the scratch folder was chosen is still good.
        let beside = localProxyURL(for: source)
        if VideoCache.isFresh(beside, from: source) { return beside }
        let output = proxyURL(for: source)
        let fm = FileManager.default
        if let made = (try? fm.attributesOfItem(atPath: output.path))?[.modificationDate] as? Date,
           let original = (try? fm.attributesOfItem(atPath: source.path))?[.modificationDate] as? Date, made >= original {
            return output
        }
        let part = output.deletingPathExtension().appendingPathExtension("part.mov")
        try? fm.removeItem(at: part)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-nostdin", "-y", "-hide_banner", "-loglevel", "error", "-i", source.path,
                             "-map", "0:v:0", "-map", "0:a:0?", "-vf", "yadif=mode=0:deint=1",
                             "-c:v", "prores_ks", "-profile:v", "3", "-pix_fmt", "yuv422p10le",
                             "-c:a", "pcm_s16le", "-f", "mov", part.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        let readErrors = Task.detached(priority: .utility) {
            errors.fileHandleForReading.readDataToEndOfFile()
        }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                try? errors.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }
        let message = String(decoding: await readErrors.value, as: UTF8.self)
        guard status == 0 else {
            try? fm.removeItem(at: part)
            let line = message.split(separator: "\n").last.map(String.init) ?? "ffmpeg stopped (\(status))"
            throw Failure(message: "Cannot convert \(source.lastPathComponent): \(line)")
        }
        try? fm.removeItem(at: output)
        try fm.moveItem(at: part, to: output)
        return output
    }
}
