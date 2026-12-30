import Foundation
import Photos
import RawBoyEngine
import UIKit
import os

/**
 * Saves finished copies of gallery photos into Photos, one after another, from a queue that is kept on disk: it goes on from the
 * same photo after the app was left or ended. Works while the gallery is on screen (the camera needs the phone for itself); the
 * photo being made when it closes is finished. No screen is needed for any of it. One per app, owned by the gallery's store.
 */
@MainActor
final class PhotoExporter: ObservableObject {
    /** A photo to export: which of its files, RAW or finished. */
    struct Photo: Equatable {
        let item: GalleryItemGroup
        let raw: Bool
    }

    /** What the export screen is open for: what was open, or picked in the grid. */
    struct Request {
        let photos: [Photo]
        /** Picked with them. They have no edits, and go along as they are when the photos are shared. */
        var videos: [GalleryItemGroup] = []

        /** The photo that is opened to work out the file's size. */
        var first: Photo { photos[0] }
    }

    enum Sheet: Identifiable {
        case settings(ExportForm)
        case progress
        case share([URL])
        case files([URL])

        /** The settings and the progress are one screen. */
        var id: Int {
            switch self {
            case .settings, .progress: 0
            case .share: 1
            case .files: 2
            }
        }
    }

    /** Files being made for another app or for Files. */
    private struct Gathering {
        let id = UUID()
        let count: Int
        let detail: String
        /** The one being made, from 1. */
        var position = 1
    }

    /** What the exports are doing, for the screen. */
    struct Running: Equatable {
        let title: String
        let detail: String
        /** Of all of it, 0 to 1. */
        let done: Double
        /** What is finished stays when it is stopped. */
        let keeps: Bool
    }

    /** The message about a finished export. */
    struct Card: Equatable {
        let id = UUID()
        let title: String
        let detail: String
    }

    enum Trouble { case space, access }

    private nonisolated static let log = Logger(subsystem: "app.rawboy", category: "PhotoExport")

    @Published private(set) var queue: ExportQueueState
    /** Of the photo being made, 0 to 1. */
    @Published private(set) var progress: Float = 0
    @Published private(set) var card: Card?
    /** The queue stands still until this is over. */
    @Published private(set) var trouble: Trouble?
    @Published private var gathering: Gathering?
    @Published var sheet: Sheet? {
        didSet {
            guard case let .settings(old) = oldValue else { return }
            if case let .settings(new) = sheet, new === old { return }
            old.close()
        }
    }
    @Published var notices: [Notice] = []

    /** The photos saved last: their card leads back to the settings. */
    private(set) var lastPhotos: [Photo] = []

    private unowned let gallery: GalleryStore
    private var editing: PhotoEditing { gallery.editing }
    private let disk: ExportQueueStore
    private var shown = false
    private var active = true
    private var task: Task<Void, Never>?
    private var gatherTask: Task<Void, Never>?
    /** How often the app was left: what was being made then has to be made again. */
    private var leaves = 0
    /** The job Photos is taking now: too late to stop it. */
    private var committing: UUID?
    private var runBytes = 0
    /** What failed last was an original in iCloud without a connection. */
    private var offline = false
    /** The photo the export screen had open when its button was tapped: the next [make] is of it and needn't open it again. */
    private var handed: OpenPhoto?
    /** Copies this run made; the others were in Photos already. */
    private var made = 0

    init(gallery: GalleryStore) {
        self.gallery = gallery
        disk = ExportQueueStore(dir: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PhotoEdits", isDirectory: true))
        var state = disk.load()
        if !state.jobs.isEmpty { state.recover(disk.commit, exists: Self.exists) }
        queue = state
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(back), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    private static func exists(_ asset: String) -> Bool { !GalleryStore.inPhotos([asset]).isEmpty }

    // MARK: - From the screens

    /** What the gallery shows of it: a pair without edits is its finished file here, though it opens as its RAW. */
    func shownFile(_ item: GalleryItemGroup) -> Photo {
        Photo(item: item, raw: editing.isEdited(item) ? editing.isRaw(item) : item.kind == .raw)
    }

    /** The Export button, everywhere. */
    func openSheet(_ photos: [Photo], videos: [GalleryItemGroup] = []) {
        guard !photos.isEmpty else { return }
        card = nil
        sheet = .settings(ExportForm(Request(photos: photos, videos: videos), gallery: gallery))
    }

    /** Puts copies of [photos] into the queue, with their edits as they are now. */
    func save(_ photos: [Photo], _ choice: ExportChoice, open: OpenPhoto? = nil) {
        hand(open)
        ExportChoice.last = choice
        lastPhotos = photos
        card = nil
        notices.clear(key: "export")
        if queue.isDone {
            runBytes = 0
            made = 0
        }
        queue.add(photos.map {
            let key = PhotoEditing.key($0.item, raw: $0.raw)
            return ExportJob(key: key.text, item: $0.item.id, raw: $0.raw, edits: editing.store.state(key), choice: choice)
        })
        disk.save(queue)
        trouble = nil
        sheet = .progress
        let busy = task != nil
        go()
        // Its turn isn't now: whatever comes before it would wait for the photo to be let go.
        if busy || task == nil { hand(nil) }
    }

    /** Keeps [open] for the next [make]; the one that was kept is let go. */
    private func hand(_ open: OpenPhoto?) {
        handed?.close()
        handed = open
    }

    /** A photo is being made now; a queue that stands still doesn't count. */
    var atWork: Bool { task != nil || gathering != nil }

    /** What is being done now; the files somebody waits for come before the copies for Photos. */
    var running: Running? {
        func part(_ position: Int, _ count: Int) -> Double { min(1, (Double(position - 1) + Double(progress)) / Double(max(1, count))) }
        func title(_ position: Int, _ count: Int) -> String { count > 1 ? tr("Exporting %s of %s", position, count) : tr("Exporting…") }
        if let g = gathering { return Running(title: title(g.position, g.count), detail: g.detail, done: part(g.position, g.count), keeps: false) }
        guard !queue.isDone else { return nil }
        let choice = queue.jobs.first { $0.state == .working || $0.state == .waiting }?.choice ?? ExportChoice()
        return Running(title: trouble == nil ? title(queue.position, queue.count) : tr("Paused"), detail: Self.detail(choice, tr("to Photos")),
                       done: part(queue.position, queue.count), keeps: queue.count > 1)
    }

    /** "JPEG · Full size · to Photos". */
    private static func detail(_ choice: ExportChoice, _ to: String?) -> String {
        [choice.format.engine.rawValue, choice.sideText, to].compactMap { $0 }.joined(separator: " · ")
    }

    private func progressDone() { if case .progress = sheet, running == nil { sheet = nil } }

    func stop() {
        // Stopped before the first photo was begun, nobody else would let go of the one handed over.
        hand(nil)
        if gathering != nil {
            gathering = nil
            gatherTask?.cancel()
            return progressDone()
        }
        queue.stop(keeping: committing)
        // The photo being developed is given up at once, not finished for nothing (one already on its way into
        // Photos is kept, and goes on).
        if committing == nil { task?.cancel() }
        disk.save(queue)
        trouble = nil
        notices.clear(key: "export")
        if queue.isDone { finished() }
        progressDone()
    }

    private func retry() {
        if trouble == nil { queue.retry() }
        trouble = nil
        disk.save(queue)
        go()
    }

    func dismissCard() { card = nil }

    func galleryShown(_ on: Bool) {
        shown = on
        if on { go() } else { card = nil }
    }

    /** The gallery's list was read again: what waits for it can go on. */
    func galleryLoaded() { go() }

    @objc private func left() {
        active = false
        leaves += 1
        // The GPU isn't ours in the background: the photo is made again. One that Photos is taking gets there.
        if let job = queue.jobs.first(where: { $0.state == .working }), job.id != committing { queue.interrupt(job.id) }
        disk.save(queue)
    }

    @objc private func back() {
        active = true
        if trouble != nil {
            trouble = nil
            notices.clear(key: "export")
        }
        go()
    }

    // MARK: - The queue at work

    private func go() {
        guard task == nil, shown, active, trouble == nil, queue.next != nil, !gallery.items.isEmpty else { return }
        task = Task {
            while !Task.isCancelled, shown, active, trouble == nil, let job = queue.next { await run(job) }
            task = nil
            // The gallery was closed before the first photo was begun.
            hand(nil)
            // Stopped in the middle of a photo, and others were asked for before it had let go: they start now.
            if queue.isDone { finished() } else { go() }
        }
    }

    private func isWorking(_ job: ExportJob) -> Bool { queue.jobs.contains { $0.id == job.id && $0.state == .working } }

    private func run(_ job: ExportJob) async {
        progress = 0
        queue.begin(job.id)
        disk.save(queue)
        defer {
            disk.save(queue)
            hand(nil)
        }
        do {
            if let old = queue.copy(of: job), Self.exists(old) {
                queue.save(job.id, asset: old)
                return
            }
            guard let item = gallery.items.first(where: { $0.id == job.item }) else { throw Failure.gone }
            let folder = try gallery.newCopyFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = try await make(Photo(item: item, raw: job.raw), edits: job.edits, job.choice, in: folder) { [weak self] p in
                Task { @MainActor in if let self, self.isWorking(job), p > self.progress { self.progress = p } }
            }
            // Stopped, or the app left the screen meanwhile.
            guard isWorking(job) else { return }
            committing = job.id
            let grace = BackgroundGrace("RawBoy export")
            defer {
                committing = nil
                grace.end()
            }
            let bytes = Self.bytes(file)
            let disk = disk
            let asset = try await PhotoLibraryOutput.save(file, naming: CameraViewModel.jpegNaming, created: gallery.facts(item, raw: job.raw)?.created) {
                disk.save(commit: ExportCommit(job: job.id, asset: $0))
            }
            queue.save(job.id, asset: asset)
            runBytes += bytes
            made += 1
            Self.log.notice("saved \(job.choice.identity, privacy: .public): \(bytes) bytes")
        } catch {
            guard isWorking(job) else { return }
            Self.log.error("export: \(error.localizedDescription, privacy: .public)")
            if let trouble = Self.trouble(error) {
                queue.interrupt(job.id)
                self.trouble = trouble
                post(trouble)
            } else {
                offline = error as? OriginalError == .offline
                queue.fail(job.id)
            }
        }
    }

    enum Failure: Error { case gone, noFile, place }

    /** What stops every photo and not only this one. */
    private static func trouble(_ error: Error) -> Trouble? {
        if error is PhotoLibraryOutput.Failure { return .access }
        var next: NSError? = error as NSError
        while let e = next {
            if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError { return .space }
            if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOSPC) { return .space }
            if e.domain == PHPhotosErrorDomain {
                switch PHPhotosError.Code(rawValue: e.code) {
                case .notEnoughSpace: return .space
                case .accessUserDenied, .accessRestricted: return .access
                default: break
                }
            }
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return nil
    }

    private func post(_ trouble: Trouble) {
        // The notice is under it.
        if case .progress = sheet { sheet = nil }
        switch trouble {
        case .space:
            notices.post(Notice(tr("Not enough space on the phone to save the copy."), level: .critical, key: "export",
                                action: NoticeAction(tr("Retry")) { [weak self] in self?.retry() }))
        case .access:
            notices.post(Notice(tr("Allow Photos access in Settings to save copies."), level: .critical, key: "export",
                                action: NoticeAction(tr("Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }))
        }
    }

    private func finished() {
        let saved = queue.saved, failed = queue.failed.count
        if saved > 0, let choice = queue.jobs.last(where: { $0.state == .saved })?.choice {
            var parts = [choice.formatText]
            if !choice.location { parts.append(tr("no location")) }
            if made > 0 { parts.append(Self.text(bytes: runBytes)) }
            card = Card(title: made == 0 ? tr("Already in Photos") : saved == 1 ? tr("Saved to Photos") : tr("Saved to Photos: %s", saved),
                        detail: parts.joined(separator: " · "))
        }
        if failed > 0 {
            notices.post(Notice(queue.count == 1 ? offline ? OriginalError.offlineText : tr("Couldn't save the copy to Photos.") : tr("Not saved: %s of %s.", failed, queue.count),
                                level: .critical, key: "export", action: NoticeAction(tr("Retry")) { [weak self] in self?.retry() }))
        } else {
            queue.clear()
            disk.save(queue)
        }
        progressDone()
    }

    // MARK: - Making a file

    /** A photo opened at full size with its edits. [close] it: nobody else can open one until then. */
    final class Full {
        let photo: EditablePhoto
        let params: DevelopParams
        let session: PhotoSession
        private let folder: URL
        private let place: FullPhotoGate.Place

        fileprivate init(photo: EditablePhoto, params: DevelopParams, session: PhotoSession, folder: URL, place: FullPhotoGate.Place) {
            self.photo = photo
            self.params = params
            self.session = session
            self.folder = folder
            self.place = place
        }

        @MainActor func close() {
            session.close()
            try? FileManager.default.removeItem(at: folder)
            place.leave()
        }
    }

    /** A photo that is being opened, or is open, for whoever takes it over: only one of them may close it. */
    final class OpenPhoto {
        let photo: Photo
        let edits: Data?
        let opening: Task<Full, Error>

        @MainActor init(_ photo: Photo, edits: Data?, exports: PhotoExporter) {
            self.photo = photo
            self.edits = edits
            opening = Task { try await exports.open(photo, edits: edits) }
        }

        /** Let go, once it is open if it still is being opened. */
        @MainActor func close() {
            opening.cancel()
            Task { [opening] in (try? await opening.value)?.close() }
        }
    }

    /** The photo as the export screen left it, else opened now. */
    private func opened(_ photo: Photo, edits: Data?) async throws -> Full {
        guard let ready = handed else { return try await open(photo, edits: edits) }
        handed = nil
        guard ready.photo == photo, ready.edits == edits else {
            ready.close()
            return try await open(photo, edits: edits)
        }
        let full = try? await withTaskCancellationHandler { try await ready.opening.value } onCancel: { ready.opening.cancel() }
        if Task.isCancelled {
            full?.close()
            throw CancellationError()
        }
        // It may have failed for want of a connection that is there by now.
        if let full { return full }
        return try await open(photo, edits: edits)
    }

    /** The one place where the exports open photos through the editor's engine. [edits]: ExportJob.edits. */
    func open(_ photo: Photo, edits: Data?) async throws -> Full {
        // Before its turn: opening takes a turn of its own for the decode (PhotoEditing.opened), and would wait for
        // the one held here for good.
        let editable = try await editing.open(photo.item, raw: photo.raw)
        let place = await editing.fullPhotos.enter()
        do {
            try Task.checkCancellation()
            let params = try Self.params(edits, editable)
            let (file, folder) = try await editing.file(photo.item, raw: photo.raw)
            do {
                let session = try await editing.session(file, editable, params: params)
                return Full(photo: editable, params: params, session: session, folder: folder, place: place)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        } catch {
            place.leave()
            throw error
        }
    }

    private func original(_ photo: Photo, into folder: URL) async throws -> URL {
        try await gallery.originalFile(photo.item, raw: photo.raw, into: folder)
    }

    private static func params(_ edits: Data?, _ photo: EditablePhoto) throws -> DevelopParams {
        guard let edits else { return photo.shot }
        guard let json = try JSONSerialization.jsonObject(with: edits) as? [String: Any],
              let p = Edits.decodeFull(json, defaults: photo.copy.defaults) else { throw Failure.noFile }
        return p
    }

    private func make(_ photo: Photo, edits: Data?, _ choice: ExportChoice, in folder: URL,
                      onProgress: @escaping @Sendable (Float) -> Void = { _ in }) async throws -> URL {
        if edits == nil, !photo.raw {
            // Nobody edited it: the file itself, when that is what was asked for.
            let file = try await original(photo, into: folder)
            if await Task.detached(priority: .userInitiated, operation: { UntouchedCopy.prepare(file, choice) }).value {
                return try GalleryStore.renamedCopy(file)
            }
            try? FileManager.default.removeItem(at: file)
        }
        let full = try await opened(photo, edits: edits)
        defer { full.close() }
        var settings = choice.settings
        settings.comment = full.photo.comment(full.params)
        return try await full.session.export(full.params, defaults: full.photo.copy.defaults, sourceName: photo.item.primary.displayName,
                                             settings: settings, naming: OutputNaming(suffix: edits == nil ? "copy" : "edited"),
                                             directory: folder, stops: true, onProgress: onProgress)
    }

    nonisolated static func bytes(_ file: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    static func text(bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    // MARK: - Files for other apps

    /** The finished photos to another app, and the videos picked with them. */
    func share(_ request: Request, _ choice: ExportChoice, open: OpenPhoto? = nil) {
        ExportChoice.last = choice
        guard gathering == nil else { return open?.close() ?? () }
        // A copy that is being saved has the photos' turn, and would wait for this one.
        if task == nil { hand(open) } else { open?.close() }
        let photos = request.photos.map { (photo: $0, edits: editing.store.state(PhotoEditing.key($0.item, raw: $0.raw))) }
        gather(photos.count + request.videos.count, Self.detail(choice, nil), then: Sheet.share) { [self] i, folder in
            guard i < photos.count else {
                let file = try await gallery.originalFile(request.videos[i - photos.count], raw: false, into: folder)
                if !choice.location {
                    guard await Task.detached(priority: .userInitiated, operation: { VideoLocationEraser.clear(file) }).value else { throw Failure.place }
                }
                return [file]
            }
            defer { if i == 0 { hand(nil) } }
            return [try await make(photos[i].photo, edits: photos[i].edits, choice, in: folder) { [weak self] p in
                Task { @MainActor in if let self, self.gathering?.position == i + 1, p > self.progress { self.progress = p } }
            }]
        }
    }

    /**
     * The RAW file of what the gallery shows, if it has one. Not of a pair whose finished file was edited: those edits aren't
     * the RAW's, and would be missing beside it.
     */
    func rawFile(_ photo: Photo) -> Photo? {
        if photo.raw { return photo }
        return photo.item.kind == .rawPlusPhoto && !editing.isEdited(photo.item) ? Photo(item: photo.item, raw: true) : nil
    }

    /** The untouched RAWs, each with its edits in an XMP file beside it, for RawBoy on a computer. */
    func gatherRaws(_ photos: [Photo], _ choice: ExportChoice, toFiles: Bool) {
        let raws = photos.compactMap(rawFile)
        guard gathering == nil, !raws.isEmpty else { return }
        gather(raws.count, tr("RAW + edits"), then: toFiles ? Sheet.files : Sheet.share) { [self] i, folder in
            let photo = raws[i]
            let editable = try await editing.open(photo.item, raw: true)
            let params = try Self.params(editing.store.state(editable.key), editable)
            let file = try await original(photo, into: folder)
            return try await Task.detached(priority: .userInitiated) {
                if !choice.location, !LocationEraser.clear(file) { throw Failure.place }
                let sidecar = try DevelopSidecar.write(beside: file, params: params, defaults: editable.copy.defaults)
                return [file] + (sidecar.map { [$0] } ?? [])
            }.value
        }
    }

    /** Makes the files one after another, [make] each in a folder of its own, and hands over those that could be made. */
    private func gather(_ count: Int, _ detail: String, then hand: @escaping ([URL]) -> Sheet, _ make: @escaping (Int, URL) async throws -> [URL]) {
        let run = Gathering(count: count, detail: detail)
        gathering = run
        card = nil
        notices.clear(key: "share")
        sheet = .progress
        gatherTask = Task {
            var isMine: Bool { gathering?.id == run.id && !Task.isCancelled }
            let root = gallery.newShareFolder()
            var urls: [URL] = [], failed = 0, error: Error?, i = 0
            while i < count {
                // The GPU isn't ours in the background.
                while !active, isMine { try? await Task.sleep(nanoseconds: 300_000_000) }
                guard isMine else { return }
                gathering?.position = i + 1
                progress = 0
                let left = leaves
                do {
                    let folder = root.appendingPathComponent("\(i)", isDirectory: true)
                    try? FileManager.default.removeItem(at: folder)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    urls += try await make(i, folder)
                } catch let e {
                    guard isMine else { return }
                    if leaves != left { continue }
                    Self.log.error("share: \(e.localizedDescription, privacy: .public)")
                    failed += 1
                    error = e
                    if Self.trouble(e) == .space { break }
                }
                i += 1
            }
            guard isMine else { return }
            gathering = nil
            progressDone()
            if let error { notices.post(Notice(Self.text(of: error, failed, count), level: .critical, key: "share")) }
            guard !urls.isEmpty, error.map({ Self.trouble($0) != .space }) ?? true else { return }
            // The progress goes down first; the settings of another export may be open by now.
            repeat { try? await Task.sleep(nanoseconds: 600_000_000) } while sheet != nil && shown
            if shown, gathering == nil { sheet = hand(urls) }
        }
    }

    private static func text(of error: Error, _ failed: Int, _ count: Int) -> String {
        if trouble(error) == .space { return tr("Not enough space on the phone for the files.") }
        if count > 1 { return tr("%s of %s could not be prepared for sharing", failed, count) }
        return switch error {
        case Failure.place: tr("The location can't be taken out of this file. Turn on Include location to share it.")
        case OriginalError.offline: OriginalError.offlineText
        default: tr("Could not prepare the file for sharing.")
        }
    }

    /** The files were put where the user wanted them. */
    func savedToFiles() {
        lastPhotos = []
        card = Card(title: tr("Saved to Files"), detail: tr("RAW + edits"))
    }
}

/** What is set on the Export screen. Not the view's own: held sideways another view shows it. */
@MainActor
final class ExportForm: ObservableObject {
    let request: PhotoExporter.Request
    let estimate: ExportEstimate
    @Published var choice = ExportChoice.last ?? ExportChoice() {
        didSet { if choice != oldValue { estimate.update(choice) } }
    }
    /** The RAW files with their edits, instead of finished photos. Not remembered. */
    @Published var raws = false

    init(_ request: PhotoExporter.Request, gallery: GalleryStore) {
        self.request = request
        estimate = ExportEstimate(request.first, gallery: gallery)
        estimate.update(choice)
    }

    func close() { estimate.close() }
}

/**
 * What the export screen promises: how much the file will weigh with the settings picked. Part of the photo is written with the
 * real encoders (ExportSample); the photo stays open at full size until the screen goes.
 */
@MainActor
final class ExportEstimate: ObservableObject {
    /** nil: not known yet, or it can't be. */
    @Published private(set) var bytes: Int?
    @Published private(set) var working = false
    /** The whole photo's size as it is turned and cut; from Photos' word for it until the photo is open. */
    @Published private(set) var size: (width: Int, height: Int)

    private let exports: PhotoExporter
    private let gallery: GalleryStore
    private let photo: PhotoExporter.Photo
    private let edits: Data?
    private var opening: PhotoExporter.OpenPhoto?
    private var samples: [(key: String, sample: ExportSample)] = []
    /** The photo's own file, when nobody edited it. */
    private var original: Task<URL?, Never>?
    private let folder: URL?
    private var task: Task<Void, Never>?

    /** The RAW files of the photos, for RAW + edits; nil until they are known. */
    @Published private(set) var rawBytes: Int?

    init(_ photo: PhotoExporter.Photo, gallery: GalleryStore) {
        self.photo = photo
        self.gallery = gallery
        exports = gallery.exports
        edits = gallery.editing.store.state(PhotoEditing.key(photo.item, raw: photo.raw))
        folder = try? gallery.newCopyFolder()
        size = Self.size(photo, gallery)
    }

    static func size(_ photo: PhotoExporter.Photo, _ gallery: GalleryStore) -> (width: Int, height: Int) {
        guard let a = gallery.facts(photo.item, raw: photo.raw) else { return (0, 0) }
        let edits = gallery.editing.store.params(PhotoEditing.key(photo.item, raw: photo.raw), defaults: DevelopParams())
        return CropDial.size(a.width, a.height, edits)
    }

    func weighRaws(_ photos: [PhotoExporter.Photo]) async {
        guard rawBytes == nil else { return }
        let sizes = await gallery.fileSizes(photos.map(\.item))
        // One that isn't known makes the sum wrong.
        rawBytes = sizes.contains(nil) ? 0 : sizes.reduce(0) { $0 + ($1 ?? 0) }
    }

    func update(_ choice: ExportChoice) {
        task?.cancel()
        working = true
        task = Task {
            // A finger on the slider: not for every step of it.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let found = try? await weigh(choice)
            guard !Task.isCancelled else { return }
            bytes = found
            working = false
        }
    }

    private func weigh(_ choice: ExportChoice) async throws -> Int? {
        if edits == nil, !photo.raw, let bytes = await untouched(choice) { return bytes }
        try Task.checkCancellation()
        let key = "\(choice.side)|\(choice.p3)"
        var sample = samples.first { $0.key == key }?.sample
        if sample == nil {
            if opening == nil { opening = PhotoExporter.OpenPhoto(photo, edits: edits, exports: exports) }
            guard let full = try await opening?.opening.value else { return nil }
            try Task.checkCancellation()
            let lens = full.photo.copy.lensFor(full.params)
            size = (lens.outputWidth, lens.outputHeight)
            let new = try await full.session.exportSample(full.params, defaults: full.photo.copy.defaults, settings: choice.settings)
            sample = new
            // About 25 MB each.
            samples = samples.suffix(1) + [(key, new)]
        }
        try Task.checkCancellation()
        guard let sample else { return nil }
        return try await Task.detached(priority: .userInitiated) { try sample.bytes(choice.settings) }.value
    }

    /** Its size when the file itself would go out. Tried on a copy: the place may have to be wiped. */
    private func untouched(_ choice: ExportChoice) async -> Int? {
        guard let folder else { return nil }
        if original == nil { original = Task { [gallery, photo] in try? await gallery.originalFile(photo.item, raw: false, into: folder) } }
        guard let file = await original?.value else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> Int? in
            let trial = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(file.pathExtension)
            defer { try? FileManager.default.removeItem(at: trial) }
            guard (try? FileManager.default.copyItem(at: file, to: trial)) != nil, UntouchedCopy.prepare(trial, choice) else { return nil }
            return PhotoExporter.bytes(trial)
        }.value
    }

    /** The open photo, for the export that was asked for; the estimate has done its work. */
    func handOver() -> PhotoExporter.OpenPhoto? {
        task?.cancel()
        defer { opening = nil }
        return opening
    }

    /** The screen goes: the photo is let go, once it is open if it still is being opened. */
    func close() {
        task?.cancel()
        samples = []
        opening?.close()
        opening = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}
