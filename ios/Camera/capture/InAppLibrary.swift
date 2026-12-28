import Foundation

/**
 * The shots that stay in RawBoy (Settings › Saving › Save to › Only in RawBoy): plain files in the app's Documents, where Files
 * shows them and the phone's backup takes them, since they may be the only copy. A shot is its photo, its RAW, or both, found
 * by their common name (GalleryPairing.stem); a video is a shot of its own.
 *
 * The folder is the truth: files may be deleted or renamed in Files. Beside it, outside Documents, an index keeps what the files
 * don't say: when a shot was taken, how long a video is, and its copies in Photos. Losing the index loses no shot.
 *
 * Nobody gets to move or change a file here but this type: whoever needs one takes a copy (`copy(of:into:)`).
 * No UIKit, so the engine tests compile it. Thread-safe.
 */
final class InAppLibrary: @unchecked Sendable {
    /** Tests point it at a temporary folder. */
    nonisolated(unsafe) static var shared: InAppLibrary = {
        let fm = FileManager.default
        return InAppLibrary(folder: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                            index: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("InApp.json"))
    }()

    struct Shot: Equatable, Sendable {
        let id: String
        let date: Date
        var photo: URL?
        var raw: URL?
        var video: URL?
        /** A video's length, once somebody has measured it (`setSeconds`). */
        var seconds: Double?
        /** The assets made of it in Photos; two when Photos didn't take the pair as one. */
        var copies: [String] = []
        /** Photos had them when it was last asked. Before that they may never have got there. */
        var copied = false
        /** [copies] are only some of the assets it takes: the saving stopped between them. */
        var partial = false

        /** Whether all of it is in Photos. [found]: the assets Photos has of those asked for, nil when it can't be asked. */
        func isInPhotos(_ found: Set<String>?) -> Bool {
            !copies.isEmpty && !partial && (found.map { copies.allSatisfy($0.contains) } ?? copied)
        }

        /** The file it is shown by. */
        var main: URL { photo ?? raw ?? video! }
        var files: [URL] { [photo, raw, video].compactMap { $0 } }
        var bytes: Int64 { files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) } }
    }

    private struct Entry: Codable, Equatable {
        var date: Date
        var seconds: Double?
        var copies: [String]?
        var copied: Bool?
        var partial: Bool?
    }

    /** What a shot's id starts with; an id of Photos never does. */
    private static let prefix = "inapp/"
    static func owns(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /** What a shot can be made of; anything else in Documents isn't the gallery's. */
    private static let extensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "dng", "mov", "mp4", "m4v"]

    let folder: URL
    private let index: URL
    private let lock = NSLock()
    private var entries: [String: Entry]

    init(folder: URL, index: URL) {
        self.folder = folder
        self.index = index
        entries = (try? Data(contentsOf: index)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        for dir in [folder, index.deletingLastPathComponent()] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Reading

    /** Every shot in the folder as it is now, in no order. */
    func shots() -> [Shot] { lock.withLock { scan() } }

    func shot(_ id: String) -> Shot? { shots().first { $0.id == id } }

    /** Whether a file of this name is here. */
    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }

    /** The common names in use, for a new shot to stay clear of. */
    func stems() -> Set<String> { Set(files().map(Self.stem)) }

    /** A copy of one of the shot's files for whoever changes, moves or deletes it. Takes no space on the phone's disk. */
    static func copy(of file: URL, into dir: URL) throws -> URL {
        let to = dir.appendingPathComponent(file.lastPathComponent)
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.copyItem(at: file, to: to)
        return to
    }

    private static func stem(_ file: URL) -> String { GalleryPairing.stem(of: file.lastPathComponent, jpegSuffix: "camera") }

    private func files() -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                                options: .skipsHiddenFiles)) ?? []
        return all.filter {
            Self.extensions.contains($0.pathExtension.lowercased()) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func scan() -> [Shot] {
        var photos: [String: URL] = [:], raws: [String: URL] = [:]
        var alone: [URL] = []
        for file in files() {
            let stem = Self.stem(file)
            switch UnsavedStore.kind(of: file) {
            case .photo where photos[stem] == nil: photos[stem] = file
            case .raw where raws[stem] == nil: raws[stem] = file
            // A video, or a second file of a kind under one name (put there by hand).
            default: alone.append(file)
            }
        }
        let was = entries
        var out: [Shot] = []
        for stem in Set(photos.keys).union(raws.keys) {
            out.append(shot(Self.prefix + stem, photo: photos[stem], raw: raws[stem], video: nil))
        }
        for file in alone {
            let kind = UnsavedStore.kind(of: file)
            out.append(shot(Self.prefix + file.lastPathComponent.lowercased(), photo: kind == .photo ? file : nil, raw: kind == .raw ? file : nil,
                            video: kind == .video ? file : nil))
        }
        if entries != was { write() }
        return out
    }

    private func shot(_ id: String, photo: URL?, raw: URL?, video: URL?) -> Shot {
        let entry = entries[id] ?? Entry(date: Self.date(of: (photo ?? raw ?? video)!))
        entries[id] = entry
        return Shot(id: id, date: entry.date, photo: photo, raw: raw, video: video, seconds: entry.seconds, copies: entry.copies ?? [],
                    copied: entry.copied ?? false, partial: entry.partial ?? false)
    }

    /** When a file nobody has noted yet was shot: its name says it (IMG_20261225_101500), else the disk. */
    static func date(of file: URL) -> Date {
        let name = file.lastPathComponent
        if name.count >= 19, name.hasPrefix("IMG_") || name.hasPrefix("VID_") {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd_HHmmss"
            if let date = f.date(from: String(name.dropFirst(4).prefix(15))) { return date }
        }
        return (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
    }

    /** The index can be made again but for the copies: a full disk must not stop anything here. */
    private func write() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: index, options: .atomic)
    }

    // MARK: - Changing

    /**
     * Moves the files of one shot in: all of them, or none when one can't be moved. Nothing here is ever replaced: under a name
     * that is taken the files of the shot get a number, the same one for each, so that they stay together.
     */
    @discardableResult
    func add(_ new: [URL]) throws -> Shot {
        try lock.withLock {
            var taken: Set<String> = []
            for file in files() { taken.insert("\(UnsavedStore.kind(of: file))|\(Self.stem(file))") }
            var number = 0
            func target(_ file: URL) -> URL {
                let base = file.deletingPathExtension().lastPathComponent
                let name = number == 0 ? file.lastPathComponent : base + String(format: "-%03d", number) + "." + file.pathExtension
                return folder.appendingPathComponent(name)
            }
            while new.contains(where: {
                let to = target($0)
                return taken.contains("\(UnsavedStore.kind(of: to))|\(Self.stem(to))") || FileManager.default.fileExists(atPath: to.path)
            }) { number += 1 }
            var moved: [(from: URL, to: URL)] = []
            do {
                for file in new {
                    let to = target(file)
                    try FileManager.default.moveItem(at: file, to: to)
                    moved.append((file, to))
                }
            } catch {
                for m in moved.reversed() { try? FileManager.default.moveItem(at: m.to, to: m.from) }
                throw error
            }
            guard let first = moved.first?.to.lastPathComponent,
                  let shot = scan().first(where: { $0.files.contains { $0.lastPathComponent == first } }) else { throw CocoaError(.fileNoSuchFile) }
            return shot
        }
    }

    /** Deletes the shot's files for good. Throws when one stays. */
    func delete(_ shot: Shot) throws {
        try lock.withLock {
            for file in shot.files where FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            entries[shot.id] = nil
            write()
        }
    }

    func setSeconds(_ id: String, _ seconds: Double) { change(id) { $0.seconds = seconds } }

    /**
     * The assets being made of the shot in Photos; [done]: Photos has them. Noted before that, so that a crash can't lose them.
     * [partial]: more are to come, and without those the shot must never count as copied, whatever Photos has.
     */
    func setCopies(_ id: String, _ assets: [String], done: Bool, partial: Bool = false) {
        change(id) {
            $0.copies = assets
            $0.copied = done
            $0.partial = partial ? true : nil
        }
    }

    /** Whether Photos has the [assets] still; nothing when others were made meanwhile. */
    func setCopied(_ id: String, of assets: [String], _ there: Bool) {
        change(id) { if $0.copies == assets { $0.copied = there } }
    }

    private func change(_ id: String, _ edit: (inout Entry) -> Void) {
        lock.withLock {
            guard var entry = entries[id] else { return }
            edit(&entry)
            entries[id] = entry
            write()
        }
    }
}
