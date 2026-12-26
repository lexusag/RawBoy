import Foundation

/** What was decided about a photo while going through a series. A rejected photo is shown dimmed, and deleted only when the user asks for it. */
enum PhotoMark: String, Codable {
    case keep, reject
}

/**
 * The photos kept and rejected, by their Photos ids, in one small file in the app: the photos themselves know nothing of it.
 * Both files of a RAW+JPEG shot get the mark, so that it stays when one of them is deleted. A value, so that whoever shows
 * it is told of every change.
 */
struct PhotoMarks: Equatable {
    /** How long the mark of a deleted photo is kept: Photos keeps the photo itself in Recently Deleted as long. */
    static let keepMissing: TimeInterval = 30 * 24 * 3600

    private struct File: Codable {
        var marks: [String: PhotoMark] = [:]
        /** Since when Photos doesn't have the photo. */
        var missing: [String: Date]? = nil
    }

    private(set) var marks: [String: PhotoMark] = [:]
    private var missing: [String: Date] = [:]
    /** Goes up with every change: cheap to compare. */
    private(set) var revision = 0

    init() {}

    init(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: data) else { return }
        marks = f.marks
        missing = f.missing ?? [:]
    }

    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(File(marks: marks, missing: missing)).write(to: url, options: .atomic)
    }

    static func == (a: PhotoMarks, b: PhotoMarks) -> Bool { a.revision == b.revision && a.marks == b.marks }

    subscript(_ item: GalleryItemGroup) -> PhotoMark? { item.allIds.lazy.compactMap { marks[$0] }.first }

    mutating func set(_ mark: PhotoMark?, on item: GalleryItemGroup) {
        for id in item.allIds { marks[id] = mark }
        revision += 1
    }

    /** What the gallery shows with [filter]. */
    func filter(_ items: [GalleryItemGroup], by filter: GalleryFilter) -> [GalleryItemGroup] {
        filter == .kept ? items.filter { self[$0] == .keep } : GalleryPairing.filter(items, by: filter)
    }

    /**
     * Drops the marks of photos gone for [keepMissing]. [existing] are the ids Photos still has; call only with access to the
     * whole library. True when there is something to write.
     */
    mutating func prune(now: Date = Date(), existing: Set<String>) -> Bool {
        let was = missing
        missing = missing.filter { marks[$0.key] != nil && !existing.contains($0.key) }
        // Photos knows none of its own: a restored or a new phone, where every photo has another id (PhotoEditStore.prune).
        let inPhotos = marks.keys.filter { !InAppLibrary.owns($0) }
        if inPhotos.count >= PhotoEditStore.restoredAtLeast, !inPhotos.contains(where: existing.contains) {
            for id in inPhotos { missing[id] = .distantFuture }
        }
        for id in marks.keys where !existing.contains(id) {
            guard let since = missing[id] else {
                missing[id] = now
                continue
            }
            if now.timeIntervalSince(since) > Self.keepMissing {
                marks[id] = nil
                missing[id] = nil
                revision += 1
            }
        }
        return missing != was
    }
}
