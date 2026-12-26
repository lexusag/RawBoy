import CryptoKit
import Foundation
import ImageIO
import RawBoyEngine

/** How the editor's finished photos are saved. The last one used is kept for the export in one tap. */
struct ExportChoice: Codable, Equatable {
    enum Format: String, Codable, CaseIterable {
        case jpeg, heic, png, tiff

        var engine: ExportFormat {
            switch self {
            case .jpeg: .jpeg
            case .heic: .heic
            case .png: .png
            case .tiff: .tiff
            }
        }
    }

    /** The picture's size by its long side; the longest is the whole photo. */
    enum Side: Int, Codable, CaseIterable {
        case full = 0, large = 3000, medium = 2048, small = 1280

        var title: String {
            switch self {
            case .full: "Full"
            case .large: "Large"
            case .medium: "Medium"
            case .small: "Small"
            }
        }

        /** The size of a [width] x [height] photo saved so. */
        func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
            let long = max(width, height)
            guard self != .full, long > rawValue else { return (width, height) }
            let scale = Double(rawValue) / Double(long)
            return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
        }

        /** The ones that make a [width] x [height] photo smaller, and the whole photo. */
        static func offered(_ width: Int, _ height: Int) -> [Side] { allCases.filter { $0 == .full || $0.rawValue < max(width, height) } }
    }

    static let qualities = 10...100

    var format = Format.jpeg
    var side = Side.full
    /** Display P3, else sRGB. */
    var p3 = true
    var quality = 90
    /** Where the photo was taken goes along. */
    var location = false

    var settings: ExportSettings {
        var s = ExportSettings(format: format.engine, jpegQuality: quality, jpegEncoder: .jpegli, maxLongSide: side == .full ? nil : side.rawValue,
                               downscaleSharpen: side == .full ? 0 : 0.5)
        s.color = p3 ? .displayP3 : .srgb
        s.includeLocation = location
        return s
    }

    /** "JPEG 90%", "PNG". */
    var formatText: String { format.engine.isLossy ? "\(format.engine.rawValue) \(quality)%" : format.engine.rawValue }

    /** "Full size", "Medium · 2048 px". */
    var sideText: String { side == .full ? tr("Full size") : "\(tr(side.title)) · \(side.rawValue) px" }

    /** Two that make the same file have the same text: a lossless one has no quality. */
    var identity: String { "\(format.rawValue)|\(side.rawValue)|\(p3)|\(format.engine.isLossy ? quality : 0)|\(location)" }

    private static let key = "editor.export"

    /** nil: nothing was saved yet, and the first tap asks. */
    static var last: ExportChoice? {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(ExportChoice.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }
}

/**
 * One picture to save: whose it is, its edits as they were when it was asked for, and what became of it. [key] is EditKey's text,
 * so a frame of a series kept in the app is a job like any other.
 */
struct ExportJob: Codable, Equatable, Identifiable {
    enum State: Codable, Equatable {
        case waiting
        case working
        case saved
        case failed
    }

    var id = UUID()
    let key: String
    /** The gallery's item, and which of its files. */
    let item: String
    let raw: Bool
    /** Edits.encodeFull as JSON; nil: as it was shot. */
    let edits: Data?
    let choice: ExportChoice
    var state = State.waiting

    /** The same picture in the same file again has the same one. */
    var signature: String {
        let text = Data("\(key)|\(choice.identity)|".utf8) + (edits ?? Data())
        return SHA256.hash(data: text).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/**
 * The queue of pictures to save, without what does the work: pure, and kept on disk after every step (ExportQueueStore), so that
 * it goes on from the same picture after the app was left or ended.
 */
struct ExportQueueState: Codable, Equatable {
    /** Copies remembered, so that the same one isn't saved twice. */
    static let maxCopies = 500

    struct Copy: Codable, Equatable {
        let signature: String
        /** Its asset in Photos. */
        let asset: String
    }

    private(set) var jobs: [ExportJob] = []
    private(set) var copies: [Copy] = []

    var next: ExportJob? { jobs.first { $0.state == .waiting } }
    var isWorking: Bool { jobs.contains { $0.state == .working } }
    /** Pictures of this run, and which one is being made (from 1). */
    var count: Int { jobs.count }
    var position: Int { min(count, jobs.filter { $0.state == .saved || $0.state == .failed }.count + 1) }
    var saved: Int { jobs.filter { $0.state == .saved }.count }
    var failed: [ExportJob] { jobs.filter { $0.state == .failed } }
    var isDone: Bool { !jobs.contains { $0.state == .waiting || $0.state == .working } }

    func copy(of job: ExportJob) -> String? { copies.last { $0.signature == job.signature }?.asset }

    /** Leaves out the ones that are waiting or being made already. A run that is over makes room for the new one. */
    mutating func add(_ new: [ExportJob]) {
        if isDone { jobs = [] }
        for job in new where !jobs.contains(where: { $0.signature == job.signature && ($0.state == .waiting || $0.state == .working) }) {
            jobs.append(job)
        }
    }

    mutating func begin(_ id: UUID) { set(id, .working) }
    mutating func fail(_ id: UUID) { set(id, .failed) }

    /** Its turn comes again: the app left the screen, or was ended, in the middle of it. */
    mutating func interrupt(_ id: UUID) { if jobs.contains(where: { $0.id == id && $0.state == .working }) { set(id, .waiting) } }

    mutating func save(_ id: UUID, asset: String?) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        set(id, .saved)
        guard let asset else { return }
        copies.removeAll { $0.signature == job.signature }
        copies.append(Copy(signature: job.signature, asset: asset))
        copies.removeFirst(max(0, copies.count - Self.maxCopies))
    }

    /** Stop: what is saved stays, the rest is dropped, the one being made too; not [kept], which Photos is taking already. */
    mutating func stop(keeping kept: UUID? = nil) { jobs.removeAll { $0.id != kept && ($0.state == .waiting || $0.state == .working) } }

    /** The failed ones once more. */
    mutating func retry() { for job in failed { set(job.id, .waiting) } }

    mutating func clear() { if isDone { jobs = [] } }

    /**
     * After the app was ended: [commit] is what the last job was being saved as when it happened, [exists] whether Photos has it.
     * A copy that made it there isn't made again.
     */
    mutating func recover(_ commit: ExportCommit?, exists: (String) -> Bool) {
        for job in jobs where job.state == .working {
            if let commit, commit.job == job.id, exists(commit.asset) { save(job.id, asset: commit.asset) } else { set(job.id, .waiting) }
        }
        clear()
    }

    private mutating func set(_ id: UUID, _ state: ExportJob.State) {
        if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].state = state }
    }
}

/** Written while Photos is taking a copy, before the queue can hear that it has it. */
struct ExportCommit: Codable, Equatable {
    let job: UUID
    let asset: String
}

/** The queue on disk, two small files. */
struct ExportQueueStore: Sendable {
    private let file: URL
    private let commitFile: URL

    init(dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("exports.json")
        commitFile = dir.appendingPathComponent("exports-commit.json")
    }

    func load() -> ExportQueueState { read(file) ?? ExportQueueState() }
    func save(_ state: ExportQueueState) { write(state, file) }

    var commit: ExportCommit? { read(commitFile) }
    /** From Photos' own thread, in the change that adds the copy. */
    func save(commit: ExportCommit) { write(commit, commitFile) }

    private func read<T: Decodable>(_ url: URL) -> T? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(T.self, from: $0) } }
    private func write<T: Encodable>(_ value: T, _ url: URL) { try? JSONEncoder().encode(value).write(to: url, options: .atomic) }
}

/**
 * A photo nobody edited goes out as the file it is when that is what was asked for: compressing it again would only cost quality.
 */
enum UntouchedCopy {
    /** Below it a JPEG or HEIC is compressed again, to be smaller. */
    static let quality = 90

    /** Whether [file], [width] x [height], may stay as it is for [choice]; its place aside. */
    static func suits(_ file: URL, _ choice: ExportChoice, width: Int, height: Int, p3: Bool) -> Bool {
        let ext = file.pathExtension.lowercased()
        let same: Bool = switch choice.format {
        case .jpeg: ext == "jpg" || ext == "jpeg"
        case .heic: ext == "heic" || ext == "heif"
        case .png: ext == "png"
        case .tiff: ext == "tif" || ext == "tiff"
        }
        guard same, choice.side == .full || max(width, height) <= choice.side.rawValue, choice.p3 || !p3 else { return false }
        return !choice.format.engine.isLossy || choice.quality >= quality
    }

    /** Whether [file] can go out for [choice] as it is; its place is wiped in the file when it isn't wanted. */
    static func prepare(_ file: URL, _ choice: ExportChoice) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        let profile = props[kCGImagePropertyProfileName] as? String
        guard suits(file, choice, width: width, height: height, p3: profile.map { !$0.contains("sRGB") } ?? false) else { return false }
        return choice.location || LocationEraser.clear(file)
    }
}
