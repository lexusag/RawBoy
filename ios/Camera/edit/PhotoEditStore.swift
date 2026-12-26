import CryptoKit
import Foundation
import RawBoyEngine

/**
 * Which picture an edit belongs to. A RAW+JPEG pair is one Photos asset, so the id alone isn't enough: the raw and the
 * photo have edits of their own. `package` is for frames kept in the app instead of Photos (a RAW timelapse).
 */
enum EditKey: Hashable {
    case asset(id: String, raw: Bool)
    case package(id: String, frame: Int)
    /** A shot that stays in RawBoy (InAppLibrary). */
    case inApp(id: String, raw: Bool)

    var text: String {
        switch self {
        case let .asset(id, raw): "asset|\(raw ? "raw" : "photo")|\(id)"
        case let .package(id, frame): "package|\(frame)|\(id)"
        case let .inApp(id, raw): "inapp|\(raw ? "raw" : "photo")|\(id)"
        }
    }

    /** One of the files of a gallery's photo, by the id it has there. */
    static func photo(_ id: String, raw: Bool) -> EditKey { InAppLibrary.owns(id) ? .inApp(id: id, raw: raw) : .asset(id: id, raw: raw) }

    /** The gallery's id of the photo; nil for a frame of a package. */
    var photoId: String? {
        switch self {
        case let .asset(id, _), let .inApp(id, _): id
        case .package: nil
        }
    }

    /** The Photos asset, if it is one: whether a shot in the app is still there is not for Photos to say (`prune`). */
    static func assetId(_ text: String) -> String? {
        let parts = text.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        return parts.count == 3 && parts[0] == "asset" ? String(parts[2]) : nil
    }

    var file: String { SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
}

/** The photo being edited, so that the editor comes back after the system ended the app. */
struct EditSession: Codable, Equatable {
    /** The gallery item (its asset id). */
    var item: String
    var dial: String
    var date: Date
    /** The part of Levels and Curve (LightSection) and its channel (ToneChannel) that were open. */
    var section: String?
    var channel: String?

    /** Away for longer, the phone was picked up to take a photo: the camera comes first. */
    static let maxAge: TimeInterval = 600

    func isFresh(_ now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        return age >= 0 && age <= Self.maxAge
    }
}

extension EditSession {
    /** The editor always comes back on Adjust, so only what was open there is kept: the curve of the effects' Tone isn't the photo's. */
    init(item: String, tab: EditTab, dial: EditDial, section: String, channel: String, date: Date = Date()) {
        let here = tab == .adjust
        self.init(item: item, dial: (dial.isEffect ? .exposure : dial).rawValue, date: date, section: here ? section : nil, channel: here ? channel : nil)
    }

    /** What the ruler turns first; a session of an earlier version may name an effect. */
    var start: EditDial { EditDial(rawValue: dial).flatMap { $0.isEffect ? nil : $0 } ?? .exposure }
}

/**
 * Edits and capture records on disk, one small JSON each, written whole or not at all. The originals in Photos are never
 * touched. Edited previews are kept beside them for the gallery and can always be made again. Thread-safe.
 */
final class PhotoEditStore: @unchecked Sendable {
    static let format = "rawboy-photo-edit"
    /** How long the edits of a deleted photo are kept: Photos keeps the photo itself in Recently Deleted as long. */
    static let keepMissing: TimeInterval = 30 * 24 * 3600
    /** This many edited photos missing all at once, with none left, is a restored phone and not a clean-up (`prune`). */
    static let restoredAtLeast = 2

    private let edits: URL
    private let recipes: URL
    private let previews: URL
    private let sessionFile: URL
    private let missingFile: URL
    private let lock = NSLock()
    /** The edited photos, by their files' names, and when each was last changed. */
    private var edited: [String: Date]
    /**
     * Edits are put into words and written here, one after another: a photo with painted masks has megabytes of them, too much
     * for the main thread at every finger-up. Only the newest of a photo waits ([pending]). Everybody who reads or removes a
     * photo's edits goes through [written] first.
     */
    private let writer = DispatchQueue(label: "RawBoy-edits", qos: .userInitiated)
    private struct Pending {
        let params: DevelopParams
        let now: Date
        /** When the photo was edited before: what it goes back to if this can't be written. */
        let before: Date?
        let done: @Sendable (Error?) -> Void
    }
    private var pending: [String: Pending] = [:]
    /** The edits read last, and what they came to over each file's defaults: opening a photo asks for them several times. */
    private struct Reading {
        let file: String
        let root: [String: Any]
        var found: [(defaults: DevelopParams, params: DevelopParams?)] = []
    }
    private var reading: Reading?

    init(dir: URL) {
        edits = dir.appendingPathComponent("edits", isDirectory: true)
        recipes = dir.appendingPathComponent("recipes", isDirectory: true)
        previews = dir.appendingPathComponent("previews", isDirectory: true)
        sessionFile = dir.appendingPathComponent("session.json")
        missingFile = dir.appendingPathComponent("missing.json")
        let fm = FileManager.default
        for d in [edits, recipes, previews] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        // The previews are large and can be made again: not in the phone's backup. The edits are, like the photos.
        var backup = URLResourceValues()
        backup.isExcludedFromBackup = true
        var p = previews
        try? p.setResourceValues(backup)
        let files = (try? fm.contentsOfDirectory(at: edits, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        edited = [:]
        for f in files where f.pathExtension == "json" { edited[f.deletingPathExtension().lastPathComponent] = Self.changed(f) }
    }

    private static func changed(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    // MARK: - Edits

    /**
     * Whether a pair is edited as its RAW, as it always is unless its JPEG has edits from when either file could be opened: then it
     * is the file edited last, until those edits are reverted.
     */
    func pairIsRaw(raw: EditKey, photo: EditKey) -> Bool {
        lock.withLock { Self.pairIsRaw(raw: edited[raw.file], photo: edited[photo.file]) }
    }

    static func pairIsRaw(raw: Date?, photo: Date?) -> Bool {
        guard let photo else { return true }
        return raw.map { $0 >= photo } ?? false
    }

    func isEdited(_ key: EditKey) -> Bool { lock.withLock { edited[key.file] != nil } }

    /** The photo's edited develop over the opened file's own [defaults]. */
    func params(_ key: EditKey, defaults: DevelopParams) -> DevelopParams? {
        guard let now = read(key) else { return nil }
        if let known = now.found.first(where: { $0.defaults == defaults }) { return known.params }
        guard now.root["format"] as? String == Self.format, let state = now.root["state"] as? [String: Any] else { return nil }
        let found = Edits.decodeFull(state, defaults: defaults)
        lock.withLock {
            // Unless the photo was edited, or another one read, meanwhile.
            if reading?.file == key.file, reading?.found.count == now.found.count { reading?.found.append((defaults, found)) }
        }
        return found
    }

    /** The photo's file as it is now. */
    private func read(_ key: EditKey) -> Reading? {
        written()
        let (known, was) = lock.withLock { (reading?.file == key.file ? reading : nil, edited[key.file]) }
        if let known { return known }
        guard let data = try? Data(contentsOf: editURL(key)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let new = Reading(file: key.file, root: root)
        lock.withLock { if edited[key.file] == was, pending[key.file] == nil { reading = new } }
        return new
    }

    /** Lets go of the edits read last: with painted masks they are large. */
    func releaseReading() { lock.withLock { reading = nil } }

    /** The photo's edits have something in them that only a newer version of the app can show. */
    func isNewer(_ key: EditKey) -> Bool {
        guard let o = read(key)?.root else { return false }
        return (o["functions"] as? [String: Int]).map(CaptureRecipe.isNewer) ?? false
    }

    /** The photo's edits as Edits.encodeFull's JSON, to be developed later as they are now; nil without edits. */
    func state(_ key: EditKey) -> Data? {
        guard let o = read(key)?.root, o["format"] as? String == Self.format, let state = o["state"] as? [String: Any] else { return nil }
        return try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
    }

    /** Keeps [params] as the photo's edit; the same as [shot] means no edit at all. Throws when the disk refuses. */
    func save(_ key: EditKey, _ params: DevelopParams, shot: DevelopParams, now: Date = Date()) throws {
        if params == shot {
            remove(key)
            return
        }
        lock.withLock { pending[key.file] = nil }
        try writer.sync { try write(key, params, now: now) }
    }

    /**
     * As [save], but the file is written off the caller's thread; the photo counts as edited at once. [done] comes with what the
     * disk said, on any thread, and not at all for edits that newer ones have overtaken.
     */
    func saveSoon(_ key: EditKey, _ params: DevelopParams, shot: DevelopParams, now: Date = Date(), done: @escaping @Sendable (Error?) -> Void) {
        if params == shot {
            remove(key)
            return done(nil)
        }
        lock.withLock {
            let file = key.file
            pending[file] = Pending(params: params, now: now, before: pending[file].map(\.before) ?? edited[file], done: done)
            edited[file] = now
            if reading?.file == file { reading = nil }
        }
        writer.async { [self] in
            guard let next = lock.withLock({ pending.removeValue(forKey: key.file) }) else { return }
            do {
                try write(key, next.params, now: next.now)
                next.done(nil)
            } catch {
                lock.withLock { if pending[key.file] == nil { edited[key.file] = next.before } }
                next.done(error)
            }
        }
    }

    /** Returns when all that was saved is on disk. */
    func written() { writer.sync {} }

    /** On [writer]. */
    private func write(_ key: EditKey, _ params: DevelopParams, now: Date) throws {
        let o: [String: Any] = ["format": Self.format, "version": 1, "key": key.text, "modified": now.timeIntervalSince1970,
                                "functions": CaptureRecipe.functions(of: params), "state": Edits.encodeFull(params)]
        let data = try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
        try lock.withLock {
            try data.write(to: editURL(key), options: .atomic)
            // Unless newer ones are waiting already.
            if pending[key.file] == nil { edited[key.file] = now }
            if reading?.file == key.file { reading = nil }
        }
    }

    func remove(_ key: EditKey) {
        lock.withLock { pending[key.file] = nil }
        written()
        lock.withLock {
            if reading?.file == key.file { reading = nil }
            try? FileManager.default.removeItem(at: editURL(key))
            try? FileManager.default.removeItem(at: previewURL(key))
            edited[key.file] = nil
        }
    }

    /** When the photo's edit was last saved; nil without one. A picture made of it is only good while this stays. */
    func revision(_ key: EditKey) -> Date? { lock.withLock { edited[key.file] } }

    /** [remove] that can be undone: the result writes the files back. nil when there was no edit. */
    func takeBack(_ key: EditKey) -> (() -> Void)? {
        guard isEdited(key) else { return nil }
        let undo = snapshot(key)
        remove(key)
        return undo
    }

    /** The photo's edit as it is now, or that it has none: the result puts that back. */
    func snapshot(_ key: EditKey) -> () -> Void {
        written()
        return lock.withLock {
            guard let changed = edited[key.file], let edit = try? Data(contentsOf: editURL(key)) else { return { [self] in remove(key) } }
            let preview = try? Data(contentsOf: previewURL(key))
            return { [self] in
                lock.withLock { pending[key.file] = nil }
                written()
                lock.withLock {
                    if reading?.file == key.file { reading = nil }
                    guard (try? edit.write(to: editURL(key), options: .atomic)) != nil else { return }
                    // As old as it was: of a pair, the one edited last is still that one.
                    try? FileManager.default.setAttributes([.modificationDate: changed], ofItemAtPath: editURL(key).path)
                    edited[key.file] = changed
                    try? FileManager.default.removeItem(at: previewURL(key))
                    try? preview?.write(to: previewURL(key), options: .atomic)
                }
            }
        }
    }

    private func editURL(_ key: EditKey) -> URL { edits.appendingPathComponent(key.file + ".json") }

    /** The edited picture for the gallery (JPEG); it may not be there. */
    func previewURL(_ key: EditKey) -> URL { previews.appendingPathComponent(key.file + ".jpg") }

    func hasPreview(_ key: EditKey) -> Bool { FileManager.default.fileExists(atPath: previewURL(key).path) }

    /** [revision]: of the edits in the picture. Changed or reverted while it was being made, it is of no use. */
    func savePreview(_ key: EditKey, _ jpeg: Data, revision: Date?) {
        lock.withLock {
            guard let now = edited[key.file], now == revision else { return }
            try? jpeg.write(to: previewURL(key), options: .atomic)
        }
    }

    /** The kept picture is of older edits: a missing one is made again, a stale one would be shown. */
    func dropPreview(_ key: EditKey) {
        lock.withLock { try? FileManager.default.removeItem(at: previewURL(key)) }
    }

    /** All that is kept of a photo that is deleted for good. */
    func forget(_ key: EditKey) {
        remove(key)
        try? FileManager.default.removeItem(at: recipeURL(key))
    }

    // MARK: - Capture records

    /**
     * Written while the shot is saved, before Photos has given it an id: under its file's name, where it stays findable if the
     * app ends in between.
     */
    func saveRecipe(_ recipe: CaptureRecipe, rawFile: String) throws {
        try recipe.json().write(to: nameURL(rawFile), options: .atomic)
    }

    func saveRecipe(_ recipe: CaptureRecipe, key: EditKey) throws {
        var o = try JSONSerialization.jsonObject(with: recipe.json()) as? [String: Any] ?? [:]
        o["key"] = key.text
        try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]).write(to: recipeURL(key), options: .atomic)
    }

    /** Photos has the shot: its record moves from the file name to the asset. */
    func bindRecipe(rawFile: String, to key: EditKey) {
        guard let recipe = read(nameURL(rawFile)), (try? saveRecipe(recipe, key: key)) != nil else { return }
        try? FileManager.default.removeItem(at: nameURL(rawFile))
    }

    func recipe(_ key: EditKey, rawFile: String) -> CaptureRecipe? { read(recipeURL(key)) ?? read(nameURL(rawFile)) }

    /** What is in the pixels of a JPEG or HEIC, as its file said (BakedEffect). A photo has either this or a record. */
    private struct Baked: Codable {
        var key: String
        var effects: [BakedEffect]
    }

    func saveBaked(_ effects: Set<BakedEffect>, key: EditKey) {
        try? JSONEncoder().encode(Baked(key: key.text, effects: effects.sorted { $0.rawValue < $1.rawValue })).write(to: recipeURL(key), options: .atomic)
    }

    func baked(_ key: EditKey) -> Set<BakedEffect>? {
        (try? Data(contentsOf: recipeURL(key))).flatMap { try? JSONDecoder().decode(Baked.self, from: $0) }.map { Set($0.effects) }
    }

    private func read(_ url: URL) -> CaptureRecipe? { (try? Data(contentsOf: url)).flatMap(CaptureRecipe.parse) }
    private func recipeURL(_ key: EditKey) -> URL { recipes.appendingPathComponent(key.file + ".json") }
    private func nameURL(_ rawFile: String) -> URL {
        recipes.appendingPathComponent("name-" + EditKey.package(id: Self.copyId(rawFile: rawFile), frame: 0).file + ".json")
    }

    /**
     * What a raw file is known by before Photos has an id for it, for its record and its working copy. Everybody who writes or
     * looks for them goes through here with the file's name: the gallery's names are lower case, the camera's are not.
     */
    static func copyId(rawFile: String) -> String { "raw|" + GalleryPairing.stem(of: rawFile) }

    // MARK: - The open editor

    var session: EditSession? {
        get { (try? Data(contentsOf: sessionFile)).flatMap { try? JSONDecoder().decode(EditSession.self, from: $0) } }
        set {
            guard let newValue, let data = try? JSONEncoder().encode(newValue) else {
                try? FileManager.default.removeItem(at: sessionFile)
                return
            }
            try? data.write(to: sessionFile, options: .atomic)
        }
    }

    // MARK: - Deleted photos

    /**
     * Drops what belongs to photos gone for [keepMissing]. [existing] picks the ids Photos still has out of those asked; call
     * only with access to the whole library, or every photo outside the selection would look deleted.
     */
    func prune(now: Date = Date(), existing: (Set<String>) -> Set<String>) {
        written()
        let fm = FileManager.default
        var files: [String: [URL]] = [:]
        for dir in [edits, recipes] {
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                guard let data = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = (o["key"] as? String).flatMap(EditKey.assetId) else { continue }
                files[id, default: []].append(url)
            }
        }
        guard !files.isEmpty else { return }
        let alive = existing(Set(files.keys))
        var since = (try? Data(contentsOf: missingFile)).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        since = since.filter { files[$0.key] != nil && !alive.contains($0.key) }
        // Photos knows none of them: the phone was restored from a backup or is a new one, where every photo has another id.
        // Those edits belong to photos that may well be there, so they are never dropped for being missing.
        if alive.isEmpty, files.count >= Self.restoredAtLeast {
            for id in files.keys { since[id] = .distantFuture }
        }
        for id in files.keys where !alive.contains(id) {
            guard let first = since[id] else {
                since[id] = now
                continue
            }
            guard now.timeIntervalSince(first) > Self.keepMissing else { continue }
            for url in files[id] ?? [] { try? fm.removeItem(at: url) }
            for raw in [true, false] {
                let key = EditKey.asset(id: id, raw: raw)
                lock.withLock { edited[key.file] = nil }
                try? fm.removeItem(at: previewURL(key))
            }
            since[id] = nil
        }
        try? JSONEncoder().encode(since).write(to: missingFile, options: .atomic)
    }
}
