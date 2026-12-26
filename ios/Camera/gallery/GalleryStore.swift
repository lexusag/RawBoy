import AVFoundation
import Combine
import CoreLocation
import Foundation
import ImageIO
import Photos
import RawBoyEngine
import UIKit

/** Structured EXIF and file details shown in the gallery's info sheet. */
struct GalleryExif: Sendable {
    let fileName: String
    let formatBadge: String
    let capturedAt: Date?
    let dimensions: String?
    let fileSize: String?
    let camera: String?
    let lens: String?
    let exposure: String?
    let duration: String?
    let location: String?
    /** Where the photo is, in words. */
    var storedIn: String = tr("Photos")
}

/**
 * Loads, pairs, caches, shares, and deletes RawBoy Camera's photos and videos from Photos
 * (`RawBoy Camera` and `RawBoy Camera RAW` albums), together with the shots that stay in the app (`InAppLibrary`,
 * GalleryInApp.swift). Falls back to an in-session preview list
 * when the user granted add-only Photos access.
 */
@MainActor
final class GalleryStore: NSObject, ObservableObject, PHPhotoLibraryChangeObserver {
    @Published private(set) var items: [GalleryItemGroup] = []
    @Published private(set) var hasLibraryReadAccess: Bool = false
    @Published private(set) var loading: Bool = false

    /** Goes up when a photo's edited picture changed: what shows it asks again. */
    @Published private(set) var editRevision = 0
    let editing = PhotoEditing()
    /** Photos kept and rejected while going through a series. Not `editRevision`: no picture changes with them. */
    @Published private(set) var marks = PhotoMarks(marksFile)
    private nonisolated static let marksFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("PhotoEdits/marks.json")
    private static let marksQueue = DispatchQueue(label: "RawBoy-marks", qos: .utility)
    private var marksPruned = false
    /** Edits saved under a name. */
    private(set) lazy var presets = PresetShelf(dir: Self.marksFile.deletingLastPathComponent().appendingPathComponent("presets", isDirectory: true))
    /** Saves finished copies, one after another. */
    private(set) lazy var exports = PhotoExporter(gallery: self)
    /** The pictures the open pages show (held by the pages): the editor opens from the one on screen. */
    let pagePictures = NSMapTable<NSString, UIImage>.strongToWeakObjects()

    private var assetsById: [String: PHAsset] = [:]
    /** The shots kept in the app, by the ids the gallery's items have for them. */
    private(set) var inAppShots: [String: InAppLibrary.Shot] = [:]
    /** What the files kept in the app are: it is asked for many times over. */
    var inAppFacts: [URL: PhotoFacts] = [:]
    /** Copies going into Photos (`saveToPhotos`). */
    @Published var toPhotos: Batch?
    var toPhotosTask: Task<Void, Never>?
    private var sessionItems: [GalleryItemGroup] = []
    private var sessionImages: [String: UIImage] = [:]
    private var sessionImageOrder: [String] = []
    /** In-session pictures kept (add-only Photos access): about 24 x 12 MB at 2048 px. */
    private static let maxSessionImages = 24
    private let imageManager = PHCachingImageManager()
    /** RAW+JPEG pictures being read from their JPEG resource, by the (negative) id handed out for them. */
    private var pairRequests: [PHImageRequestID: Task<Void, Never>] = [:]
    private var nextPairRequest: PHImageRequestID = -1
    /** Decoded RAW+JPEG grid thumbnails by asset and size: reading the JPEG resource costs more than Photos' cache. */
    let pairPictures: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 120
        return cache
    }()
    private var observerRegistered = false
    private var refreshTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    /** Bumped by every refresh and startup load, so an older scan never overwrites newer results. */
    private var scanGeneration = 0
    /** True while the library changed (or a shot was saved) with nobody looking: refresh on becoming visible. */
    private var stale = false
    /** Original file names per asset: `PHAssetResource.assetResources` is slow, and names never change. */
    private var filenameCache: [String: AssetNames] = [:]

    /** An asset's file name, and its RAW alternate's when it holds a RAW+JPEG pair. */
    struct AssetNames: Sendable {
        let main: String
        let rawAlternate: String?
    }

    /** Set by the gallery screen. While false, saves and library changes only mark the list stale. */
    var isVisible = false {
        didSet {
            if isVisible != oldValue { exports.galleryShown(isVisible) }
            guard isVisible, !oldValue else { return }
            Connection.shared.start()
            if stale { refresh() }
        }
    }

    override init() {
        super.init()
        try? FileManager.default.removeItem(at: Self.shareDirectory)
        updateAccessAndRegister()
        editing.onChange = { [weak self] in self?.editRevision += 1 }
        editing.source = { [weak self] item, raw, folder, network, progress in
            guard let self else { throw OriginalError.missing }
            return try await self.originalFile(item, raw: raw, into: folder, network: network, progress: progress)
        }
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }

    /** Checks Photos read access and registers the change observer once authorized. */
    private func updateAccessAndRegister() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let readable = status == .authorized || status == .limited
        hasLibraryReadAccess = readable
        if readable && !observerRegistered {
            PHPhotoLibrary.shared().register(self)
            observerRegistered = true
        }
    }

    /** Re-queries RawBoy Camera's Photos albums and updates [items]. */
    func refresh() {
        updateAccessAndRegister()
        refreshTask?.cancel()
        debounceTask?.cancel()
        stale = false
        scanGeneration += 1
        let generation = scanGeneration
        loading = items.isEmpty
        let albumName = Edition.album
        let rawAlbumName = Edition.rawAlbum
        let suffix = Edition.jpegSuffix
        let names = filenameCache
        let session = hasLibraryReadAccess ? nil : sessionEntries
        refreshTask = Task {
            // The detached scan doesn't inherit cancellation: forward it so a superseded scan stops early.
            let scan = Task.detached(priority: .userInitiated) {
                await Self.fetchItems(albumName: albumName, rawAlbumName: rawAlbumName, jpegSuffix: suffix, knownNames: names, session: session)
            }
            let fetched = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            if Task.isCancelled || generation != self.scanGeneration { return }
            self.filenameCache.merge(fetched.names) { _, new in new }
            self.assetsById = fetched.assets
            self.inAppShots = fetched.shots
            // Saved meanwhile without access to Photos: only the app knows of it.
            self.items = session == nil || session == self.sessionEntries ? fetched.groups
                : GalleryPairing.merge(self.sessionEntries, Array(fetched.shots.values), found: nil, jpegSuffix: suffix)
            self.loading = false
            self.editing.pruneDeleted()
            self.pruneMarks()
            self.exports.galleryLoaded()
        }
    }

    // MARK: - Keep and Reject

    /** Only a note in the app: nothing in Photos changes, and nothing is ever deleted for it. */
    func mark(_ item: GalleryItemGroup, _ mark: PhotoMark?) {
        marks.set(mark, on: item)
        writeMarks()
    }

    private func writeMarks() {
        let marks = marks
        Self.marksQueue.async { try? marks.write(Self.marksFile) }
    }

    /** Of photos that were deleted here. */
    func dropMarks(_ items: [GalleryItemGroup]) {
        let marked = items.filter { marks[$0] != nil }
        guard !marked.isEmpty else { return }
        for item in marked { marks.set(nil, on: item) }
        writeMarks()
    }

    /** Once per start, with access to the whole library: drops the marks of photos deleted over a month ago. */
    private func pruneMarks() {
        guard !marksPruned, !marks.marks.isEmpty, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        marksPruned = true
        let ids = Array(marks.marks.keys)
        Task {
            let existing = await Task.detached(priority: .background) {
                // A shot in the app isn't Photos' to miss; its mark goes when it is deleted.
                Self.inPhotos(ids).union(ids.filter(InAppLibrary.owns))
            }.value
            // Marked meanwhile: that photo is there.
            if marks.prune(existing: existing.union(Set(marks.marks.keys).subtracting(ids))) { writeMarks() }
        }
    }

    #if DEBUG
    /** As if the newest photo were deleted in Photos, then recovered (RAWBOY_PRETEND_DELETED, seconds after the editor opened). */
    func pretendDeleted() {
        guard let after = ProcessInfo.processInfo.environment["RAWBOY_PRETEND_DELETED"].flatMap(Double.init) else { return }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(after * 1e9))
            guard let gone = items.first else { return }
            items.removeFirst()
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if items.first?.id != gone.id { items.insert(gone, at: 0) }
        }
    }
    #endif

    /** Coalesces bursts of library changes (a shot saves a JPEG and a DNG) into one refresh. */
    func scheduleRefresh() {
        guard isVisible else {
            stale = true
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled { return }
            self?.refresh()
        }
    }

    /** Loads the newest item's thumbnail at app launch so the shutter thumbnail isn't blank. */
    func loadStartupThumbnail() async -> UIImage? {
        updateAccessAndRegister()
        let session = hasLibraryReadAccess ? nil : sessionEntries
        let albumName = Edition.album
        let rawAlbumName = Edition.rawAlbum
        let suffix = Edition.jpegSuffix
        let generation = scanGeneration
        let names = filenameCache
        let fetched = await Task.detached(priority: .utility) {
            await Self.fetchItems(albumName: albumName, rawAlbumName: rawAlbumName, jpegSuffix: suffix, knownNames: names, session: session)
        }.value
        filenameCache.merge(fetched.names) { _, new in new }
        // A refresh that started meanwhile is newer: keep its results.
        if generation == scanGeneration {
            self.assetsById = fetched.assets
            self.inAppShots = fetched.shots
            self.items = fetched.groups
        }
        let size = CGSize(width: 160, height: 160)
        if let newest = fetched.groups.first, let shot = fetched.shots[newest.id] {
            return await Task.detached(priority: .utility, operation: { await Self.picture(of: shot, targetSize: size, fill: true) }).value
        }
        guard let newest = fetched.groups.first, let asset = fetched.assets[newest.primary.id] else { return nil }
        if newest.primary.rawAlternate != nil,
           let picture = await Task.detached(priority: .utility, operation: { await Self.pairPicture(of: asset, targetSize: size, fill: true, network: false) }).value {
            return picture
        }
        return await Self.requestSingleThumbnail(for: asset, targetSize: size)
    }

    /**
     * Records a newly saved photo or video. With full/limited Photos access this refreshes from Photos;
     * with add-only access it appends an in-session preview so the user can still review shots taken now.
     */
    func recordSaved(
        id: String?,
        displayName: String,
        preview: UIImage?,
        isRaw: Bool,
        isVideo: Bool,
        fileExtension: String,
        rawAlternate: String? = nil
    ) {
        updateAccessAndRegister()
        if hasLibraryReadAccess {
            scheduleRefresh()
            return
        }
        let key = id ?? UUID().uuidString
        if let preview {
            sessionImages[key] = preview
            sessionImageOrder.append(key)
            // Add-only access can't read Photos back, so these are the only pictures of the session: keep the newest
            // few (the saver hands over a 2048 px picture, not the full photo) and let the rest fall back to blank.
            while sessionImageOrder.count > Self.maxSessionImages {
                sessionImages[sessionImageOrder.removeFirst()] = nil
            }
        }
        let entry = GalleryRawEntry(
            id: key,
            displayName: displayName,
            dateAddedSeconds: Date().timeIntervalSince1970,
            isRaw: isRaw,
            isVideo: isVideo,
            fileExtension: fileExtension,
            rawAlternate: rawAlternate
        )
        sessionItems = GalleryPairing.pair(sessionEntries + [entry], jpegSuffix: Edition.jpegSuffix)
        // A RAW+JPEG pair shows its primary: the second picture of the same shot would halve what is kept.
        for group in sessionItems {
            if let raw = group.raw, raw.id != group.primary.id, sessionImages[group.primary.id] != nil {
                sessionImages[raw.id] = nil
                sessionImageOrder.removeAll { $0 == raw.id }
            }
        }
        showSession()
    }

    /** This session's shots as they were before pairing, for the gallery without read access. */
    private var sessionEntries: [GalleryRawEntry] {
        sessionItems.flatMap { group -> [GalleryRawEntry] in
            if let r = group.raw, r.id != group.primary.id { return [group.primary, r] }
            return [group.primary]
        }
    }

    private func showSession() {
        items = GalleryPairing.merge(sessionEntries, Array(inAppShots.values), found: nil, jpegSuffix: Edition.jpegSuffix)
    }

    /** Requests a cropped grid thumbnail for [item]. */
    @discardableResult
    func requestThumbnail(
        for item: GalleryItemGroup,
        targetSize: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) -> PHImageRequestID {
        if let shot = inAppShots[item.id] {
            if editing.isEdited(item), let id = requestEdited(item, targetSize: targetSize, fill: true, completion: completion) { return id }
            return requestInApp(shot, targetSize: targetSize, fill: true, completion: completion)
        }
        guard let asset = assetsById[item.primary.id] else {
            completion(sessionImages[item.primary.id])
            return PHInvalidImageRequestID
        }
        if editing.isEdited(item), let id = requestEdited(item, targetSize: targetSize, fill: true, completion: completion) { return id }
        if item.primary.rawAlternate != nil {
            return requestPairPicture(asset, targetSize: targetSize, fill: true, completion: completion)
        }
        return requestPhotosImage(asset, targetSize: targetSize, fill: true, completion: completion)
    }

    /** Requests a full-resolution (or screen-fitted) image for the single-photo pager. */
    @discardableResult
    func requestFullImage(
        for item: GalleryItemGroup,
        targetSize: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) -> PHImageRequestID {
        let shot = inAppShots[item.id]
        let asset = assetsById[item.primary.id]
        guard shot != nil || asset != nil else {
            completion(sessionImages[item.primary.id])
            return PHInvalidImageRequestID
        }
        if editing.isEdited(item) {
            if let id = requestEdited(item, targetSize: targetSize, fill: false, completion: completion) { return id }
            // The photo without its edits for a moment; `editRevision` brings the edited one.
            editing.makeMissingPreview(item, raw: editing.isRaw(item))
        }
        if let shot { return requestInApp(shot, targetSize: targetSize, fill: false, completion: completion) }
        guard let asset else { return PHInvalidImageRequestID }
        if item.primary.rawAlternate != nil {
            return requestPairPicture(asset, targetSize: targetSize, fill: false, completion: completion)
        }
        return requestPhotosImage(asset, targetSize: targetSize, fill: false, completion: completion)
    }

    /** The picture with the photo's edits, kept by the editor; nil when it isn't there. */
    private func requestEdited(_ item: GalleryItemGroup, targetSize: CGSize, fill: Bool,
                               completion: @escaping (UIImage?) -> Void) -> PHImageRequestID? {
        let url = editing.store.previewURL(editing.key(item))
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return requestPicture({ (try? Data(contentsOf: url)).flatMap { Self.downsample($0, targetSize: targetSize, fill: fill) } }, completion)
    }

    /** A picture that [make] reads from a file, off the main thread; the id cancels it through `cancelImageRequest`. */
    func requestPicture(_ make: @escaping @Sendable () async -> UIImage?, _ completion: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        let id = nextPairRequest
        nextPairRequest = nextPairRequest == Int32.min ? -1 : nextPairRequest - 1
        pairRequests[id] = Task { [weak self] in
            let read = Task.detached(priority: .userInitiated) { await make() }
            let image = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard let self, !Task.isCancelled, self.pairRequests.removeValue(forKey: id) != nil else { return }
            completion(image)
        }
        return id
    }

    // MARK: - Several photos at once

    /** A job over several photos that is going on. */
    struct Batch: Equatable {
        var done = 0
        let total: Int
    }

    /** What a paste did to the photos it was meant for. */
    struct PasteReport: Equatable {
        /** Photos that changed. */
        var pasted = 0
        /** JPEG and HEIC among them, or left as they were, that kept their own white balance. */
        var whiteSkipped = 0
        /** They couldn't be opened: in iCloud without a connection, or broken. */
        var failed = 0
    }

    /** Puts a whole paste back, but not a photo that was edited since. */
    struct PasteUndo {
        fileprivate var photos: [(key: EditKey, revision: Date?, undo: () -> Void)] = []
        /** Whether anything in it was evened out, or could be. */
        fileprivate(set) var matched: [EditKey] = []
    }

    /** What the last pastes did to each photo; a photo edited since isn't theirs any more ([matched]). */
    @Published private(set) var matches: [EditKey: MatchedPhoto] = [:]

    /** The photo's match, unless it was edited after the paste. */
    func matched(_ key: EditKey) -> MatchedPhoto? {
        guard let m = matches[key], let r = m.revision, r == editing.store.revision(key) else { return nil }
        return m
    }

    /** The editor pasted, or switched the match of its photo; nil: the photo has none. */
    func setMatch(_ key: EditKey, _ match: MatchedPhoto?) {
        var m = match
        m?.revision = editing.store.revision(key)
        if matches[key] != m { matches[key] = m }
    }

    /** "3" of "Matched to photo 3": where the photo the edits came from stands in the gallery. */
    static func number(of source: EditKey, in photos: [GalleryItemGroup]) -> Int? {
        guard let id = source.photoId else { return nil }
        return photos.firstIndex { $0.allIds.contains(id) }.map { $0 + 1 }
    }

    /** Photos that got layers in the grid and haven't been opened in the editor since: there the masks can be moved. */
    private var pastedLayers: [EditKey: PastedEdits] = [:]

    /** Once, and only while the photo is as the paste left it. */
    func takePasted(_ key: EditKey) -> PastedEdits? {
        guard let p = pastedLayers.removeValue(forKey: key), let r = p.revision, r == editing.store.revision(key) else { return nil }
        return p
    }

    @Published private(set) var batch: Batch?
    private var batchTask: Task<Void, Never>?
    /** What Copy edits took, for as long as the app runs. */
    @Published var clipboard: CopiedEdits?

    func stopBatch() { batchTask?.cancel() }

    /** Opens the photo to see how it was shot, then copies [parts] of its edits. */
    func copyEdits(_ item: GalleryItemGroup, parts: Set<EditPart> = EditPart.usual) async throws {
        let raw = editing.isRaw(item)
        let photo = try await editing.open(item, raw: raw)
        clipboard = photo.copied(photo.edits ?? photo.shot, raw: raw, parts: parts)
    }

    /** One photo after another, each with its gallery picture; stopped, the photos already done keep what they got. */
    private func forEach(_ targets: [GalleryItemGroup], _ work: @escaping (GalleryItemGroup) async -> Void) async {
        guard batch == nil else { return }
        batch = Batch(total: targets.count)
        let task = Task {
            for item in targets {
                if Task.isCancelled { break }
                await work(item)
                batch?.done += 1
            }
        }
        batchTask = task
        await task.value
        batchTask = nil
        batch = nil
    }

    /** Pastes [copied] on the file of each photo that the gallery shows. */
    func paste(_ copied: CopiedEdits, on targets: [GalleryItemGroup]) async -> (report: PasteReport, undo: PasteUndo) {
        var report = PasteReport()
        var undo = PasteUndo()
        let store = editing.store
        let choice = MatchChoice.load()
        await forEach(targets) { [editing] item in
            do {
                let raw = editing.isRaw(item)
                let photo = try await editing.open(item, raw: raw)
                let now = photo.edits ?? photo.shot
                if copied.parts.contains(.look) || now.lookPick != nil, !photo.looks.isWarm { await Task.detached(priority: .userInitiated) { photo.looks.warm() }.value }
                let result = photo.pasted(copied, on: now, raw: raw)
                if result.whiteSkipped { report.whiteSkipped += 1 }
                let match = photo.matched(copied, pasted: result.params, item: item.id, raw: raw)
                let to = match?.params(choice) ?? result.params
                guard to != now else { return }
                let back = store.snapshot(photo.key)
                try store.save(photo.key, to, shot: photo.shot)
                self.setMatch(photo.key, match)
                if match != nil { undo.matched.append(photo.key) }
                store.dropPreview(photo.key)
                self.pastedLayers[photo.key] = copied.layers?.layers.isEmpty == false
                    ? PastedEdits(key: photo.key, edits: copied, before: now, revision: store.revision(photo.key)) : nil
                report.pasted += 1
                undo.photos.append((photo.key, store.revision(photo.key), back))
                if store.isEdited(photo.key) { await editing.makePreview(photo.key, photo.copy, to) } else { editing.onChange() }
            } catch is CancellationError {
            } catch {
                report.failed += 1
            }
        }
        editing.releaseLooks()
        return (report, undo)
    }

    /** The photos of a paste that can be evened out and haven't been edited since. */
    func matched(_ paste: PasteUndo) -> [MatchedPhoto] { paste.matched.compactMap(matched) }

    /**
     * Switches the match of a whole paste: every photo gets its pasted values with or without it. Photos edited since stay. The
     * result undoes the paste as before.
     */
    func rematch(_ paste: PasteUndo, _ choice: MatchChoice) async -> PasteUndo {
        var undo = paste
        let store = editing.store
        let targets = paste.matched.compactMap { key in matched(key).flatMap { m in items.first { $0.id == m.item } } }
        await forEach(targets) { [editing] item in
            guard let at = undo.photos.firstIndex(where: { p in self.matches[p.key]?.item == item.id && undo.matched.contains(p.key) }) else { return }
            let key = undo.photos[at].key
            guard let match = self.matched(key), let photo = try? await editing.open(item, raw: match.raw), photo.key == key,
                  let now = photo.edits, case let to = match.params(choice), to != now,
                  (try? store.save(key, to, shot: photo.shot)) != nil else { return }
            store.dropPreview(key)
            self.setMatch(key, match)
            undo.photos[at].revision = store.revision(key)
            if store.isEdited(key) { await editing.makePreview(key, photo.copy, to) } else { editing.onChange() }
        }
        editing.releaseLooks()
        return undo
    }

    func undo(_ paste: PasteUndo) {
        for p in paste.photos where editing.store.revision(p.key) == p.revision { p.undo() }
        editing.onChange()
    }

    /** Whether the photo can be edited: a picture whose original Photos lets us read, or that is here. */
    func canEdit(_ item: GalleryItemGroup) -> Bool {
        item.kind != .video && (inAppShots[item.id] != nil || assetsById[(item.raw ?? item.primary).id] != nil)
    }

    /** What is known of the item's file without opening it. */
    func facts(_ item: GalleryItemGroup, raw: Bool) -> PhotoFacts? {
        if let shot = inAppShots[item.id] { return facts(shot, raw: raw) }
        return assetsById[(raw ? item.raw ?? item.primary : item.primary).id].map {
            PhotoFacts(width: $0.pixelWidth, height: $0.pixelHeight, hasPlace: $0.location != nil, created: $0.creationDate)
        }
    }

    /**
     * Writes the item's own file, its RAW or its photo, into [dir]. [progress] is told only when it has to come from iCloud, which
     * without [network] is an error. Always a copy: whoever asked may change it, move it or delete it.
     */
    func originalFile(_ item: GalleryItemGroup, raw: Bool, into dir: URL, network: Bool = true, progress: ((Double) -> Void)? = nil) async throws -> URL {
        if item.inApp {
            guard let file = InAppLibrary.shared.shot(item.id).flatMap({ raw ? $0.raw : $0.photo ?? $0.video }) else { throw OriginalError.missing }
            return try InAppLibrary.copy(of: file, into: dir)
        }
        #if DEBUG
        try await PretendCloud.wait(network: network, progress: progress)
        #endif
        let entry = raw ? item.raw ?? item.primary : item.primary
        guard let asset = assetsById[entry.id] else { throw OriginalError.missing }
        return try await Self.writeAsset(asset, fallbackName: entry.displayName, raw: raw && item.rawInsidePrimary, into: dir, network: network, progress: progress)
    }

    /** An empty folder for files to share; the last share's files go. Never the same one: a share that was stopped may still be writing. */
    func newShareFolder() -> URL {
        try? FileManager.default.removeItem(at: Self.shareDirectory)
        let dir = Self.shareDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func cancelImageRequest(_ id: PHImageRequestID) {
        if let task = pairRequests.removeValue(forKey: id) {
            task.cancel()
        } else if id != PHInvalidImageRequestID {
            imageManager.cancelImageRequest(id)
        }
    }

    /** Photos' own picture of [asset] (a JPEG-only, HEIC, DNG-only asset or a video's frame). */
    private func requestPhotosImage(_ asset: PHAsset, targetSize: CGSize, fill: Bool,
                                    completion: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .opportunistic
        opts.resizeMode = fill ? .fast : .exact
        opts.isNetworkAccessAllowed = true
        return imageManager.requestImage(
            for: asset,
            targetSize: targetSize,
            contentMode: fill ? .aspectFill : .aspectFit,
            options: opts
        ) { image, _ in
            DispatchQueue.main.async { completion(image) }
        }
    }

    /**
     * A RAW+JPEG pair's picture, decoded from its own .photo resource (the developed JPEG with the look). Not through
     * PHImageManager: for an asset with a RAW alternate it can hand back Photos' render of the DNG, which is flat. Falls
     * back to Photos' picture when the JPEG can't be read. The returned id (negative, so it never meets PHImageManager's)
     * cancels it through `cancelImageRequest`.
     */
    private func requestPairPicture(_ asset: PHAsset, targetSize: CGSize, fill: Bool,
                                    completion: @escaping (UIImage?) -> Void) -> PHImageRequestID {
        let key = "\(asset.localIdentifier)|\(Int(targetSize.width))x\(Int(targetSize.height))|\(fill)" as NSString
        if let cached = pairPictures.object(forKey: key) {
            completion(cached)
            return PHInvalidImageRequestID
        }
        let id = nextPairRequest
        nextPairRequest = nextPairRequest == Int32.min ? -1 : nextPairRequest - 1
        pairRequests[id] = Task { [weak self] in
            // Off the main actor (resource lookup and decode are slow); a cancelled cell cancels the read too.
            let read = Task.detached(priority: .userInitiated) {
                await Self.pairPicture(of: asset, targetSize: targetSize, fill: fill)
            }
            let image = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard let self, !Task.isCancelled, self.pairRequests.removeValue(forKey: id) != nil else { return }
            if let image {
                // Thumbnails only: a full-screen picture is ~15 MB, and the pager keeps its own.
                if fill { self.pairPictures.setObject(image, forKey: key) }
                completion(image)
            } else {
                _ = self.requestPhotosImage(asset, targetSize: targetSize, fill: fill, completion: completion)
            }
        }
        return id
    }

    /** Loads an AVPlayerItem for inline video playback. */
    func loadPlayerItem(for item: GalleryItemGroup) async -> AVPlayerItem? {
        if let video = inAppShots[item.id]?.video { return AVPlayerItem(url: video) }
        guard let asset = assetsById[item.primary.id], asset.mediaType == .video else { return nil }
        return await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let opts = PHVideoRequestOptions()
            opts.isNetworkAccessAllowed = true
            opts.deliveryMode = .automatic
            imageManager.requestPlayerItem(forVideo: asset, options: opts) { playerItem, _ in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: playerItem) }
            }
        }
    }

    /**
     * Exports one or more gallery items to temporary files for the system share sheet.
     * Edited photos are rendered with their edits at full size.
     * Passing `preferRaw: true` exports the paired DNG when available (so RawBoy Pro appears in Open In / Share).
     */
    func exportShareURLs(for targetItems: [GalleryItemGroup], preferRaw: Bool = false) async -> [URL] {
        // The last share's files go first. A folder per item, so two files of one name don't overwrite each other.
        try? FileManager.default.removeItem(at: Self.shareDirectory)
        var urls: [URL] = []
        for (index, item) in targetItems.enumerated() {
            let dir = Self.shareDirectory.appendingPathComponent("\(index)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // An edited photo goes out as it looks here; Share RAW still gives the untouched original.
            if !preferRaw, editing.isEdited(item) {
                if let url = try? await developed(item, into: dir) { urls.append(url) }
                continue
            }
            if item.inApp {
                let raw = item.kind == .raw || preferRaw && item.raw != nil
                if let url = try? await originalFile(item, raw: raw, into: dir) { urls.append(url) }
                continue
            }
            let entry = (preferRaw ? item.raw : nil) ?? item.primary
            if let asset = assetsById[entry.id],
               let url = await Self.exportAsset(asset, fallbackName: entry.displayName, raw: entry.isRaw && item.rawInsidePrimary, into: dir) {
                urls.append(url)
            } else if let img = sessionImages[item.primary.id], let data = img.jpegData(compressionQuality: 0.95) {
                // The in-session picture is a JPEG whatever the entry is (add-only access: a raw's entry has a .dng name).
                let stem = (item.primary.displayName as NSString).deletingPathExtension
                let url = dir.appendingPathComponent((stem.isEmpty ? "photo" : stem) + ".jpg")
                try? FileManager.default.removeItem(at: url)
                if (try? data.write(to: url)) != nil { urls.append(url) }
            }
        }
        return urls
    }

    /** The photo as the gallery shows it, at full size, developed with its edits or as it was shot. */
    func developed(_ item: GalleryItemGroup, into dir: URL) async throws -> URL {
        let raw = editing.isRaw(item)
        let photo = try await editing.open(item, raw: raw)
        return try await editing.export(item, raw: raw, photo, params: photo.edits ?? photo.shot, directory: dir)
    }

    /** An untouched file needs a name of its own (GalleryPairing.copyName) before it goes back into Photos. */
    static func renamedCopy(_ file: URL) throws -> URL {
        let to = file.deletingLastPathComponent().appendingPathComponent(GalleryPairing.copyName(file.lastPathComponent))
        try FileManager.default.moveItem(at: file, to: to)
        return to
    }

    func newCopyFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("photo-copy-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /** Where files for the share sheet are written; emptied at launch and before each share. */
    private static var shareDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gallery-share", isDirectory: true)
    }

    /**
     * Deletes one or more items (both JPEG and DNG when paired). For those in Photos iOS shows its native confirmation dialog;
     * those kept in the app are asked about before (GalleryView), and their copies in Photos stay. Photos goes first: what is
     * in the app is gone at once and for good, so it is deleted only after iOS's dialog was answered with yes. Cancelled there
     * (it throws), nothing at all is deleted.
     */
    func delete(items: [GalleryItemGroup]) async throws {
        let inApp = items.filter(\.inApp), targetItems = items.filter { !$0.inApp }
        if !targetItems.isEmpty {
            if hasLibraryReadAccess {
                let assets = targetItems.flatMap(\.allIds).compactMap { assetsById[$0] }
                if !assets.isEmpty {
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetChangeRequest.deleteAssets(assets as NSArray)
                    }
                }
            } else {
                let dropIds = Set(targetItems.map(\.id))
                sessionItems.removeAll { dropIds.contains($0.id) }
                let dropImages = Set(targetItems.flatMap(\.allIds))
                for id in dropImages { sessionImages.removeValue(forKey: id) }
                sessionImageOrder.removeAll { dropImages.contains($0) }
                showSession()
            }
        }
        // Also when one of them can't be deleted: those before it are gone by then.
        defer { if !inApp.isEmpty || hasLibraryReadAccess { refresh() } }
        if !inApp.isEmpty { try deleteInApp(inApp) }
    }

    /** Reads EXIF and file metadata for the info sheet. */
    func loadExif(for item: GalleryItemGroup) async -> GalleryExif {
        let badge = editing.badge(item).joined(separator: " + ")
        if let shot = inAppShots[item.id] {
            let storedIn = item.onlyInRawBoy ? tr("Only in RawBoy") : tr("RawBoy and Photos")
            return await Task.detached(priority: .userInitiated) { await Self.readExif(shot, badge: badge, storedIn: storedIn) }.value
        }
        guard let asset = assetsById[item.primary.id] else {
            return GalleryExif(
                fileName: item.primary.displayName,
                formatBadge: badge,
                capturedAt: Date(timeIntervalSince1970: item.dateAddedSeconds),
                dimensions: nil,
                fileSize: nil,
                camera: nil,
                lens: nil,
                exposure: nil,
                duration: item.kind == .video ? GalleryPairing.formatDuration(item.primary.durationSeconds) : nil,
                location: nil
            )
        }
        let rawAsset = item.raw.flatMap { assetsById[$0.id] }
        return await Task.detached(priority: .userInitiated) {
            Self.readExif(asset: asset, rawAsset: rawAsset, fileName: item.primary.displayName, badge: badge)
        }.value
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor [weak self] in
            self?.scheduleRefresh()
        }
    }

    // MARK: - Background PhotoKit helpers

    /** All that the gallery lists. [session]: what there is instead of Photos' albums, which may not be read. */
    private nonisolated static func fetchItems(
        albumName: String,
        rawAlbumName: String,
        jpegSuffix: String,
        knownNames: [String: AssetNames],
        session: [GalleryRawEntry]?
    ) async -> (groups: [GalleryItemGroup], assets: [String: PHAsset], names: [String: AssetNames], shots: [String: InAppLibrary.Shot]) {
        var shots = await inAppShots()
        var byId: [String: InAppLibrary.Shot] { Dictionary(shots.map { ($0.id, $0) }) { a, _ in a } }
        if let session { return (GalleryPairing.merge(session, shots, found: nil, jpegSuffix: jpegSuffix), [:], [:], byId) }
        let photos = fetchAlbumItems(albumName: albumName, rawAlbumName: rawAlbumName, knownNames: knownNames)
        // Not from the albums: a copy taken out of its album is still a copy.
        let found = inPhotos(shots.flatMap(\.copies))
        // Noted for when Photos can't be asked. The ids stay: a copy may come back from Recently Deleted.
        for i in shots.indices where !shots[i].copies.isEmpty {
            let there = shots[i].copies.allSatisfy(found.contains)
            guard there != shots[i].copied else { continue }
            shots[i].copied = there
            InAppLibrary.shared.setCopied(shots[i].id, of: shots[i].copies, there)
        }
        return (GalleryPairing.merge(photos.entries, shots, found: found, jpegSuffix: jpegSuffix), photos.assets, photos.names, byId)
    }

    /**
     * Those of [ids] that Photos has, hidden ones too: a photo in the Hidden album is not a deleted one, and what is kept for
     * it here (edits, marks, its being a copy) must not go as if it were.
     */
    nonisolated static func inPhotos(_ ids: some Collection<String>) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let all = PHFetchOptions()
        all.includeHiddenAssets = true
        var found: Set<String> = []
        PHAsset.fetchAssets(withLocalIdentifiers: Array(ids), options: all).enumerateObjects { a, _, _ in found.insert(a.localIdentifier) }
        return found
    }

    private nonisolated static func fetchAlbumItems(
        albumName: String,
        rawAlbumName: String,
        knownNames: [String: AssetNames]
    ) -> (entries: [GalleryRawEntry], assets: [String: PHAsset], names: [String: AssetNames]) {
        var entries: [GalleryRawEntry] = []
        var assets: [String: PHAsset] = [:]
        var names: [String: AssetNames] = [:]

        func collect(from title: String, assumeRaw: Bool) {
            let albumOpts = PHFetchOptions()
            albumOpts.predicate = NSPredicate(format: "title = %@", title)
            guard let collection = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: albumOpts).firstObject else {
                return
            }
            let fetchOpts = PHFetchOptions()
            fetchOpts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let result = PHAsset.fetchAssets(in: collection, options: fetchOpts)
            result.enumerateObjects { asset, _, stop in
                if Task.isCancelled { stop.pointee = true; return }
                if assets[asset.localIdentifier] != nil { return }
                assets[asset.localIdentifier] = asset
                let known: AssetNames
                if let cached = knownNames[asset.localIdentifier] {
                    known = cached
                } else {
                    let resources = PHAssetResource.assetResources(for: asset)
                    // The picture is the .photo resource whatever the list's order; a DNG alternate beside it makes the
                    // asset a RAW+JPEG pair (RawBoy's one-asset pair, or the system camera's).
                    let picked = GalleryResources.pick(resources.map(Self.galleryResource))
                    known = AssetNames(main: picked.main.map { resources[$0].originalFilename } ?? asset.localIdentifier,
                                       rawAlternate: picked.rawAlternate.map { resources[$0].originalFilename })
                }
                names[asset.localIdentifier] = known
                let filename = known.main
                let ext = (filename as NSString).pathExtension.lowercased()
                let isVideo = asset.mediaType == .video
                let isRaw = !isVideo && (assumeRaw || ext == "dng")
                let ts = (asset.creationDate ?? asset.modificationDate ?? Date.distantPast).timeIntervalSince1970
                entries.append(GalleryRawEntry(
                    id: asset.localIdentifier,
                    displayName: filename,
                    dateAddedSeconds: ts,
                    isRaw: isRaw,
                    isVideo: isVideo,
                    fileExtension: ext.isEmpty ? (isVideo ? "mov" : (isRaw ? "dng" : "jpg")) : ext,
                    durationSeconds: isVideo ? asset.duration : 0,
                    rawAlternate: isVideo || isRaw ? nil : known.rawAlternate
                ))
            }
        }

        collect(from: albumName, assumeRaw: false)
        collect(from: rawAlbumName, assumeRaw: true)
        return (entries, assets, names)
    }

    /** A PhotoKit resource as GalleryResources reads it. */
    nonisolated static func galleryResource(_ resource: PHAssetResource) -> GalleryResource {
        let kind: GalleryResourceKind
        switch resource.type {
        case .photo: kind = .photo
        case .video: kind = .video
        case .fullSizePhoto: kind = .fullSizePhoto
        case .alternatePhoto: kind = .alternatePhoto
        default: kind = .other
        }
        return GalleryResource(kind: kind, filename: resource.originalFilename)
    }

    /**
     * [asset]'s .photo resource (a RAW+JPEG pair's developed JPEG) decoded at [targetSize], upright; nil when the asset
     * has no .photo resource or it can't be read. [network]: may fetch it from iCloud.
     */
    nonisolated static func pairPicture(of asset: PHAsset, targetSize: CGSize, fill: Bool, network: Bool = true) async -> UIImage? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard let main = GalleryResources.pick(resources.map(galleryResource)).main, resources[main].type == .photo,
              let data = await resourceData(resources[main], network: network), !Task.isCancelled else { return nil }
        return downsample(data, targetSize: targetSize, fill: fill)
    }

    /** ImageIO's thumbnail of encoded [data], covering ([fill]) or fitting [targetSize], with its EXIF turn applied. */
    nonisolated static func downsample(_ data: Data, targetSize: CGSize, fill: Bool) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
        let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let longSide = GalleryResources.decodeLongSide(width: width, height: height, orientation: orientation,
                                                       target: targetSize, fill: fill)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    /** All of [resource]'s bytes, or nil on failure or cancellation (which cancels the PhotoKit request). */
    private nonisolated static func resourceData(_ resource: PHAssetResource, network: Bool) async -> Data? {
        let request = ResourceRequest()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                let opts = PHAssetResourceRequestOptions()
                opts.isNetworkAccessAllowed = network
                let id = PHAssetResourceManager.default().requestData(for: resource, options: opts) { chunk in
                    request.append(chunk)
                } completionHandler: { error in
                    continuation.resume(returning: error == nil ? request.data() : nil)
                }
                request.started(id)
            }
        } onCancel: {
            request.cancel()
        }
    }

    /** One PhotoKit data request: its bytes as they arrive and its id, for cancelling from any thread. */
    private final class ResourceRequest: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        private var id: PHAssetResourceDataRequestID?
        private var cancelled = false

        func append(_ chunk: Data) {
            lock.lock(); bytes.append(chunk); lock.unlock()
        }

        func data() -> Data {
            lock.lock(); defer { lock.unlock() }
            return bytes
        }

        func started(_ requestId: PHAssetResourceDataRequestID) {
            lock.lock()
            id = requestId
            let cancelNow = cancelled
            lock.unlock()
            if cancelNow { PHAssetResourceManager.default().cancelDataRequest(requestId) }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let requestId = id
            lock.unlock()
            if let requestId { PHAssetResourceManager.default().cancelDataRequest(requestId) }
        }
    }

    private nonisolated static func requestSingleThumbnail(for asset: PHAsset, targetSize: CGSize) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let lock = NSLock()
            var resumed = false
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: targetSize,
                contentMode: .aspectFill,
                options: opts
            ) { image, _ in
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: image) }
            }
        }
    }

    /** Writes [asset]'s original file into [dir]; [raw]: its RAW alternate (the DNG of a one-asset RAW+JPEG). */
    private nonisolated static func exportAsset(_ asset: PHAsset, fallbackName: String, raw: Bool = false, into dir: URL) async -> URL? {
        try? await writeAsset(asset, fallbackName: fallbackName, raw: raw, into: dir)
    }

    /**
     * From the phone first: only when Photos says that the file is in iCloud is it asked for from there, so [progress] never speaks
     * of a file that is here.
     */
    private nonisolated static func writeAsset(_ asset: PHAsset, fallbackName: String, raw: Bool, into dir: URL, network: Bool = true,
                                               progress: ((Double) -> Void)? = nil) async throws -> URL {
        let resources = PHAssetResource.assetResources(for: asset)
        let picked = GalleryResources.pick(resources.map(galleryResource))
        let wanted = raw ? (picked.rawAlternate ?? resources.firstIndex(where: { $0.type == .alternatePhoto })) : nil
        guard let index = wanted ?? picked.main else { throw OriginalError.missing }
        let resource = resources[index]
        let name = resource.originalFilename.isEmpty ? fallbackName : resource.originalFilename
        let target = dir.appendingPathComponent(name)
        do {
            try await ResourceWriter.write(resource, to: target, network: false, progress: nil)
        } catch let error as NSError where error.domain == PHPhotosErrorDomain && error.code == PHPhotosError.networkAccessRequired.rawValue {
            guard network else { throw OriginalError.inCloud }
            // Photos takes long to notice by itself.
            guard Connection.shared.isUp else { throw OriginalError.offline }
            progress?(0)
            do { try await ResourceWriter.write(resource, to: target, network: true, progress: progress) } catch let error as NSError {
                try Task.checkCancellation()
                let failed = error.domain == NSURLErrorDomain || error.domain == PHPhotosErrorDomain
                    && [PHPhotosError.networkError.rawValue, PHPhotosError.networkAccessRequired.rawValue].contains(error.code)
                throw failed || !Connection.shared.isUp ? OriginalError.offline : error
            }
        }
        return target
    }

    private nonisolated static func readExif(
        asset: PHAsset,
        rawAsset: PHAsset?,
        fileName: String,
        badge: String
    ) -> GalleryExif {
        let dims = asset.pixelWidth > 0 && asset.pixelHeight > 0 ? "\(asset.pixelWidth) × \(asset.pixelHeight)" : nil
        let sizeText = formatFileSize(primary: asset, raw: rawAsset)
        let locText = asset.location.map { loc in
            String(format: "%.5f, %.5f", loc.coordinate.latitude, loc.coordinate.longitude)
        }
        if asset.mediaType == .video {
            return GalleryExif(
                fileName: fileName,
                formatBadge: badge,
                capturedAt: asset.creationDate,
                dimensions: dims,
                fileSize: sizeText,
                camera: nil,
                lens: nil,
                exposure: nil,
                duration: GalleryPairing.formatDuration(asset.duration),
                location: locText
            )
        }

        let opts = PHImageRequestOptions()
        opts.isSynchronous = true
        opts.isNetworkAccessAllowed = false
        opts.deliveryMode = .fastFormat
        var props: [CFString: Any] = [:]
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
            guard let data, let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let dict = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return }
            props = dict
        }
        return exif(props, fileName: fileName, badge: badge, created: asset.creationDate, dims: dims, sizeText: sizeText, locText: locText)
    }

    /** The info sheet of a photo with the properties ImageIO read from it. */
    nonisolated static func exif(_ props: [CFString: Any], fileName: String, badge: String, created: Date?, dims: String?,
                                 sizeText: String?, locText: String?) -> GalleryExif {
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any]

        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let camera: String? = {
            if let model, !model.isEmpty {
                if let make, !make.isEmpty, !model.lowercased().hasPrefix(make.lowercased()) {
                    return "\(make) \(model)"
                }
                return model
            }
            return make
        }()
        let lens = (exif?[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        var expParts: [String] = []
        if let focal35 = exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? Double, focal35 > 0 {
            expParts.append("\(Int(focal35.rounded())) mm")
        } else if let focal = exif?[kCGImagePropertyExifFocalLength] as? Double, focal > 0 {
            expParts.append(String(format: "%.1f mm", focal))
        }
        if let fNumber = exif?[kCGImagePropertyExifFNumber] as? Double, fNumber > 0 {
            expParts.append(String(format: "f/%.1f", fNumber))
        }
        if let shutter = exif?[kCGImagePropertyExifExposureTime] as? Double, shutter > 0 {
            if shutter >= 1.0 {
                expParts.append(String(format: "%.1f s", shutter))
            } else {
                let denom = max(1, Int((1.0 / shutter).rounded()))
                expParts.append("1/\(denom) s")
            }
        }
        if let isoList = exif?[kCGImagePropertyExifISOSpeedRatings] as? [NSNumber], let iso = isoList.first?.intValue, iso > 0 {
            expParts.append("ISO \(iso)")
        }

        return GalleryExif(
            fileName: fileName,
            formatBadge: badge,
            capturedAt: created,
            dimensions: dims,
            fileSize: sizeText,
            camera: camera,
            lens: lens,
            exposure: expParts.isEmpty ? nil : expParts.joined(separator: " · "),
            duration: nil,
            location: locText
        )
    }

    private nonisolated static func bytes(of asset: PHAsset, alternate: Bool = false) -> Int64? {
        let resources = PHAssetResource.assetResources(for: asset)
        let picked = GalleryResources.pick(resources.map(galleryResource))
        let index = alternate
            ? (picked.rawAlternate ?? resources.firstIndex(where: { $0.type == .alternatePhoto }))
            : picked.main
        guard let index, let size = resources[index].value(forKey: "fileSize") as? Int64, size > 0 else { return nil }
        return size
    }

    /** How large the RAW file of each item is; nil: not known. */
    func fileSizes(_ items: [GalleryItemGroup]) async -> [Int?] {
        let files: [(url: URL?, asset: PHAsset?, alternate: Bool)] = items.map {
            ($0.inApp ? InAppLibrary.shared.shot($0.id)?.raw : nil, assetsById[($0.raw ?? $0.primary).id], $0.rawInsidePrimary)
        }
        return await Task.detached(priority: .userInitiated) {
            files.map { f in
                if let url = f.url { return PhotoExporter.bytes(url) }
                return f.asset.flatMap { Self.bytes(of: $0, alternate: f.alternate) }.map(Int.init)
            }
        }.value
    }

    private nonisolated static func formatFileSize(primary: PHAsset, raw: PHAsset?) -> String? {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        guard let primaryBytes = bytes(of: primary) else { return nil }
        let primaryText = formatter.string(fromByteCount: primaryBytes)
        if let raw, let rawBytes = bytes(of: raw, alternate: raw.localIdentifier == primary.localIdentifier) {
            return "\(primaryText) + \(formatter.string(fromByteCount: rawBytes)) RAW"
        }
        return primaryText
    }
}
