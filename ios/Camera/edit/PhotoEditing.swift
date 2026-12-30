import Foundation
import ImageIO
import Photos
import RawBoyEngine
import UIKit
import os

/** Why a photo's original can't be read. */
enum OriginalError: Error {
    /** It is in iCloud and wasn't to be downloaded now. */
    case inCloud
    /** It is in iCloud and there is no connection. */
    case offline
    /** Photos doesn't have it any more. */
    case missing

    static var offlineText: String { tr("No connection. The original is in iCloud.") }
}

/** A photo ready to be edited: its working copy, how it was shot, and its edits if it has any. */
struct EditablePhoto {
    let key: EditKey
    let copy: WorkingCopy
    let shot: DevelopParams
    let edits: DevelopParams?
    /** How it was shot; nil for a JPEG or HEIC. */
    let recipe: CaptureRecipe?
    /**
     * The effects that are in the file's pixels already, for a JPEG or HEIC: locked in the editor. Empty: it has none, as every RAW.
     * nil: the file doesn't say (older shots, other apps), and nothing is locked.
     */
    let baked: Set<BakedEffect>?
    /** What a frame or stamp can say of the shot, if the camera kept that. */
    var facts: ImprintFacts? { recipe?.facts }
    /** The photo with other films. */
    let looks: LookBases

    init(key: EditKey, copy: WorkingCopy, shot: DevelopParams, edits: DevelopParams?, recipe: CaptureRecipe?, baked: Set<BakedEffect>? = nil,
         looks: LookBases? = nil) {
        self.key = key
        self.copy = copy
        self.shot = shot
        self.edits = edits
        self.recipe = recipe
        self.baked = recipe == nil ? baked : []
        self.looks = looks ?? LookBases(copy: copy, shot: shot, recipe: recipe, baked: self.baked ?? [])
    }

    /** What it looks like as shot, to even out a series. A few milliseconds. */
    var scene: SeriesMatch.Scene {
        SeriesMatch.scene(copy.snapshot.base, asShot: copy.defaults, shot: shot, iso: copy.snapshot.iso, raw: recipe != nil)
    }

    /** [parts] of the edits [p], to be pasted elsewhere. */
    func copied(_ p: DevelopParams, raw: Bool, parts: Set<EditPart>, face: Int? = nil) -> CopiedEdits {
        var out = CopiedEdits(p, shot: looks.base(p.lookPick), raw: raw, source: key, parts: parts, frame: MaskFrame(copy.lensFor(p)), face: face)
        out.scene = SeriesMatch.Source(scene: scene, edited: p)
        out.extras = CopiedExtras(p, shot: shot)
        return out
    }

    /** [copied] on this photo with the params [p]. */
    func pasted(_ copied: CopiedEdits, on p: DevelopParams, raw: Bool) -> CopiedEdits.Result {
        var out = copied.pasted(on: p, looks: looks, raw: raw, baked: baked ?? []) { MaskFrame(copy.lensFor($0)) }
        if let extras = copied.pastedExtras { put(extras, on: &out.params) }
        return out
    }

    private func put(_ e: CopiedExtras, on p: inout DevelopParams) {
        let baked = baked ?? []
        if !baked.contains(.leak) {
            if !e.leakChanged {
                p.filmLeaks = shot.filmLeaks
            } else if let leak = e.leak {
                p.filmLeaks = [CopiedExtras.placed(leak, p.crop)]
            } else {
                p.setLeak(on: false)
            }
        }
        guard baked.isDisjoint(with: [.frame, .date]) else { return }
        if !e.frameChanged {
            p.imprint = shot.imprint
        } else if e.frame == .none || p.imprint?.kind == e.frame {
            p.setImprint(on: e.frame != .none)
        } else if let new = shot.imprint?.kind == e.frame ? shot.imprint : CameraSettingsStore.load().imprintStyle.imprint(e.frame, facts ?? ImprintFacts()) {
            // A stamp needs the photo's date: without one the photo stays as it is.
            p.imprint = new
            p.setImprint(on: true)
        }
    }

    /** Whether [p] has [copied] already. */
    func isOn(_ copied: CopiedEdits, _ p: DevelopParams, raw: Bool) -> Bool {
        !copied.hasOtherLook(p, looks: looks) && pasted(copied, on: p, raw: raw).params == p
    }

    /** What [copied] does to this photo, and what evens it out with the photo it came from; nil for a preset. */
    func matched(_ copied: CopiedEdits, pasted: DevelopParams, item: String, raw: Bool) -> MatchedPhoto? {
        guard let source = copied.source, let from = copied.scene, source != key else { return nil }
        let light = copied.parts.contains(.light), color = copied.parts.contains(.color)
        guard light || color else { return nil }
        return MatchedPhoto(source: source, item: item, raw: raw, pasted: pasted,
                            change: SeriesMatch.change(scene, to: from, pasted: pasted, exposure: light, white: color), revision: nil)
    }

    /**
     * What a file made of it with [p] says of itself (ExportSettings.comment), so that it isn't given the same effects again: those of [p]
     * and those the photo had in its pixels.
     */
    func comment(_ p: DevelopParams) -> String { BakedEffect.comment(BakedEffect.of(p).union(baked ?? [])) }

    /** The same with the edits it has by now. */
    func now(_ store: PhotoEditStore) -> EditablePhoto {
        EditablePhoto(key: key, copy: copy, shot: shot, edits: store.params(key, defaults: copy.defaults), recipe: recipe, baked: baked, looks: looks)
    }
}

/**
 * Opens gallery photos for the editor and renders their edits: the working copy (from disk, else decoded from the
 * original), the look at capture, the edited picture the gallery shows and the full-size one it shares. The editor's screen
 * isn't needed for any of it. One per app, owned by the gallery's store.
 */
@MainActor
final class PhotoEditing {
    private nonisolated static let log = Logger(subsystem: "app.rawboy", category: "PhotoEdit")
    /** The long side of the edited picture kept for the gallery. */
    private static let previewSide = 2048

    nonisolated let store: PhotoEditStore
    nonisolated let copies: WorkingCopyCache
    let renderer = ThumbnailRenderer(keepsPreview: true)
    /** Whoever opens a photo at full size ([session]) waits here first. */
    let fullPhotos = FullPhotoGate()
    /** The camera's develop queue: a decode here waits for its shots, so that two never hold a full raw at once. */
    var decodeQueue = DispatchQueue(label: "RawBoy-edit-decode", qos: .userInitiated)
    /** An edited picture was made or an edit dropped: the gallery shows that photo again. */
    var onChange: () -> Void = {}

    /** Reads a photo's own file: which one (its RAW?), into which folder, whether iCloud may be asked, and how far that is. */
    typealias Source = (GalleryItemGroup, _ raw: Bool, _ folder: URL, _ network: Bool, _ progress: ((Double) -> Void)?) async throws -> URL
    var source: Source = { _, _, _, _, _ in throw OriginalError.missing }
    /** The editor is on screen: the gallery behind it doesn't open photos for its own pictures. */
    var editorOpen = false

    /** An opening that is going on; whoever wants the same photo waits for the same one. */
    private struct Opening {
        let id = UUID()
        let task: Task<EditablePhoto, Error>
        let network: Bool
        var waiting = 1
        var progress: [(Double) -> Void]
    }

    private var openings: [EditKey: Opening] = [:]
    /** LUTs and film stocks kept at once; a series rarely has more looks. */
    private static let maxLooks = 3
    private var luts: [String: LutData] = [:]
    private var films: [String: FilmData] = [:]
    private var making: Set<EditKey> = []
    /// Pictures being made now (`makePreview`), and of them the ones the gallery asked for by itself.
    private var rendering = 0
    private var missing = 0
    private var pruned = false

    private nonisolated static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("photo-editor", isDirectory: true)

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        store = PhotoEditStore(dir: support.appendingPathComponent("PhotoEdits", isDirectory: true))
        copies = WorkingCopyCache(dir: caches.appendingPathComponent("WorkingCopies", isDirectory: true))
        try? fm.removeItem(at: Self.folder)
    }

    // MARK: - Which file

    /** RAW and JPEG of one shot. The RAW is the one that is edited; a JPEG edited when either could be keeps its edits. */
    static func isPair(_ item: GalleryItemGroup) -> Bool { item.kind == .rawPlusPhoto }

    static func key(_ item: GalleryItemGroup, raw: Bool) -> EditKey {
        .photo(raw ? (item.raw ?? item.primary).id : item.primary.id, raw: raw)
    }

    /** Whether [item] is shown and opened as its RAW; a pair's side is PhotoEditStore.pairIsRaw. */
    func isRaw(_ item: GalleryItemGroup) -> Bool {
        Self.isPair(item) ? store.pairIsRaw(raw: Self.key(item, raw: true), photo: Self.key(item, raw: false)) : item.kind == .raw
    }

    func key(_ item: GalleryItemGroup) -> EditKey { Self.key(item, raw: isRaw(item)) }

    private static func rawName(_ item: GalleryItemGroup) -> String {
        guard let raw = item.raw else { return item.primary.displayName }
        return raw.id == item.primary.id ? item.primary.rawAlternate ?? raw.displayName : raw.displayName
    }

    private static func copyId(_ item: GalleryItemGroup, raw: Bool) -> String {
        raw ? PhotoEditStore.copyId(rawFile: rawName(item)) : key(item, raw: false).text
    }

    func isEdited(_ item: GalleryItemGroup) -> Bool { item.kind != .video && store.isEdited(key(item)) }

    /** The files of [item], the one that the gallery shows first: a pair without edits is seen as the camera's JPEG. */
    func badge(_ item: GalleryItemGroup) -> [String] { GalleryPairing.files(of: item, raw: isRaw(item) && isEdited(item)) }

    /** How the item's raw was shot, if the camera kept that. */
    func record(_ item: GalleryItemGroup) -> CaptureRecipe? { store.recipe(Self.key(item, raw: true), rawFile: Self.rawName(item)) }

    // MARK: - Opening

    /**
     * [raw]: which file of the photo. One opening per photo, however many ask for it; it ends early once everybody who asked was
     * cancelled. Without [network] a photo whose original is in iCloud throws OriginalError.inCloud.
     */
    func open(_ item: GalleryItemGroup, raw: Bool, network: Bool = true, progress: ((Double) -> Void)? = nil) async throws -> EditablePhoto {
        let key = Self.key(item, raw: raw)
        while true {
            try Task.checkCancellation()
            let opening: Opening
            if var going = openings[key] {
                going.waiting += 1
                if let progress { going.progress.append(progress) }
                openings[key] = going
                opening = going
            } else {
                opening = Opening(task: Task { [weak self] in
                    guard let self else { throw CancellationError() }
                    return try await self.opened(item, raw: raw, network: network) { [weak self] done in
                        Task { @MainActor in self?.openings[key]?.progress.forEach { $0(done) } }
                    }
                }, network: network, progress: progress.map { [$0] } ?? [])
                openings[key] = opening
            }
            let id = opening.id
            let result = await withTaskCancellationHandler { await opening.task.result } onCancel: {
                Task { @MainActor [weak self] in self?.leave(key, id) }
            }
            if openings[key]?.id == id { openings[key] = nil }
            do { return try result.get() } catch OriginalError.inCloud where network && !opening.network {
                continue  // it was only being prepared: now it is wanted
            } catch is CancellationError where !Task.isCancelled {
                continue  // the others gave up just as this one came
            }
        }
    }

    private func leave(_ key: EditKey, _ id: UUID) {
        guard openings[key]?.id == id else { return }
        openings[key]?.waiting -= 1
        if openings[key]?.waiting == 0 {
            openings[key]?.task.cancel()
            openings[key] = nil
        }
    }

    #if DEBUG
    /** For a test on a phone: the photo itself in Documents/debug, to be looked at on the Mac. Any other run deletes those again. */
    private static func keepOriginal(_ file: URL) {
        let folder = URL.documentsDirectory.appendingPathComponent("debug"), files = FileManager.default
        guard ProcessInfo.processInfo.environment["RAWBOY_KEEP_ORIGINAL"] == "1" else {
            for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("original-") {
                try? files.removeItem(at: folder.appendingPathComponent(name))
            }
            return
        }
        let kept = folder.appendingPathComponent("original-\(file.lastPathComponent)")
        try? files.removeItem(at: kept)
        try? files.copyItem(at: file, to: kept)
    }
    #endif

    private func opened(_ item: GalleryItemGroup, raw: Bool, network: Bool, progress: @escaping (Double) -> Void) async throws -> EditablePhoto {
        let key = Self.key(item, raw: raw)
        let id = Self.copyId(item, raw: raw)
        var recipe = raw ? store.recipe(key, rawFile: Self.rawName(item)) : nil
        if raw {
            Self.log.notice("open \(Self.rawName(item), privacy: .public): capture record \(recipe == nil ? "none, the default look" : recipe?.state == nil ? "without a develop" : "found", privacy: .public)")
        }
        var copy: WorkingCopy?
        if let context = recipe?.context ?? (raw ? nil : RenderContext()) {
            let copies = copies
            copy = await Task.detached(priority: .userInitiated) { copies.get(id, context: context) }.value
            #if DEBUG
            if PretendCloud.on { copy = nil }
            if ProcessInfo.processInfo.environment["RAWBOY_KEEP_ORIGINAL"] == "1" { copy = nil }
            #endif
        }
        try Task.checkCancellation()
        if copy == nil {
            let (file, folder) = try await self.file(item, raw: raw, network: network, progress: progress)
            defer { try? FileManager.default.removeItem(at: folder) }
            #if DEBUG
            Self.keepOriginal(file)
            #endif
            if raw, recipe == nil, let copy = await Task.detached(operation: { CaptureRecipe.read(from: file) }).value {
                Self.log.notice("\(Self.rawName(item), privacy: .public): the capture record of the file itself")
                recipe = copy
                try? store.saveRecipe(copy, key: key)
            }
            if !raw, let baked = await Task.detached(operation: { BakedEffect.read(file) }).value { store.saveBaked(baked, key: key) }
            let known = recipe?.context
            // The look's own skin smoothing (portrait looks) needs the mask the shot was developed with.
            let state = recipe?.params(DevelopParams())
            let smooths = (state?.skinRetouch ?? 0) > 0
            // The skin model is let go of afterwards (over 100 MB loaded), unless somebody else holds it.
            if smooths { PhotoRetouch.holdModels() }
            defer { if smooths { PhotoRetouch.releaseModels() } }
            // One full-size photo in memory at a time: not decoded beside an export's, or the 100% view's. Nobody
            // who holds a turn may open a photo (PhotoExporter.open opens first).
            let place = await fullPhotos.enter()
            defer { place.leave() }
            try Task.checkCancellation()
            copy = try await decode {
                let context = try known ?? (raw ? Self.rawContext(file) : RenderContext())
                let image = try context.open(file)
                defer { image.close() }
                let base = smooths ? image.createPreview(maxDimension: PhotoSession.baseMaxDimension) : nil
                let skin = base.flatMap { try? SkinSegmenter.segment($0, fullWidth: image.width, fullHeight: image.height) }
                return WorkingCopy(image, context: context, skin: skin)
            }
            keep(copy!, id: id)
        }
        guard let copy else { throw CameraController.Failure(message: tr("Couldn't open the photo")) }
        var shot = copy.defaults
        if raw {
            if let known = recipe?.params(copy.defaults) {
                shot = known
            } else {
                // Never developed by the camera (Pure RAW), or shot before it kept records: worked out once, then kept, so
                // that "as shot" doesn't move with the camera's settings.
                var made = recipe ?? .unrecorded(pick: CameraSettings().capturePick, context: copy.context)
                shot = ShotLook.develop(copy, made)
                if let more = made.undeveloped {
                    shot = more.applied(to: shot, width: copy.snapshot.lens.width, height: copy.snapshot.lens.height)
                    if let imprint = shot.imprint { shot.imprint = await settled(imprint, copy, shot) }
                    made.undeveloped = nil
                }
                made.state = Edits.encodeFull(shot)
                made.context = copy.context
                recipe = made
                try? store.saveRecipe(made, key: key)
            }
        }
        let store = store, defaults = copy.defaults
        let edits = await Task.detached(priority: .userInitiated) { store.params(key, defaults: defaults) }.value
        // A JPEG or HEIC has no record: wide, unless it was edited before there was wide colour.
        if !raw {
            shot = shot.marked(wide: edits?.wideColor ?? true, film: edits?.wideFilm ?? CaptureRecipe.wideFilmDefault,
                               lab: edits?.labSaturation ?? CaptureRecipe.labSaturationDefault)
        }
        // A pair's JPEG that doesn't say is the picture its RAW was developed to.
        let baked = raw ? nil : store.baked(key) ?? (Self.isPair(item) ? record(item)?.params(DevelopParams()).map(BakedEffect.of) : nil)
        let photo = EditablePhoto(key: key, copy: copy, shot: shot, edits: edits, recipe: recipe, baked: baked)
        // The dials of a photo with another film stand on that film's develop.
        if let pick = edits?.lookPick { _ = await Task.detached(priority: .userInitiated) { photo.looks.base(pick) }.value }
        return photo
    }

    /** How a raw nobody recorded is rendered: as the camera develops its own. */
    private nonisolated static func rawContext(_ file: URL) throws -> RenderContext {
        let linear = DngTags.isLinearRaw(try Data(contentsOf: file, options: .mappedIfSafe))
        return CameraViewModel.renderContext(proRaw: linear, settings: CameraSettings())
    }

    /** The original in a folder of its own, for the caller to remove. */
    func file(_ item: GalleryItemGroup, raw: Bool, network: Bool = true, progress: ((Double) -> Void)? = nil) async throws -> (file: URL, folder: URL) {
        let folder = Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { return (try await source(item, raw, folder, network, progress), folder) } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /** Waits for its turn; cancelled before that, it never starts. */
    private func decode<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { c in
                decodeQueue.async {
                    c.resume(with: Result {
                        if cancelled.withLock({ $0 }) { throw CancellationError() }
                        return try work()
                    })
                }
            }
        } onCancel: { cancelled.withLock { $0 = true } }
    }

    /** Returns when the shots being developed now are done. */
    func developsDone() async { try? await decode {} }

    private nonisolated static let writeQueue = DispatchQueue(label: "RawBoy-working-copy", qos: .utility)
    private nonisolated static let waiting = OSAllocatedUnfairLock<(id: String, copy: WorkingCopy)?>(initialState: nil)

    /** Writes [copy] to disk in the background. Only the newest one waits: a run of shots writes few of its photos. */
    nonisolated func keep(_ copy: WorkingCopy, id: String) {
        Self.waiting.withLock { $0 = (id, copy) }
        let copies = copies
        Self.writeQueue.async {
            guard let next = Self.waiting.withLock({ w in
                defer { w = nil }
                return w
            }) else { return }
            copies.put(next.id, next.copy)
        }
    }

    // MARK: - Looks

    private nonisolated static func film(_ id: String) async throws -> FilmData {
        try await Task.detached(priority: .userInitiated) {
            guard let stock = try FilmStocks.byId(id) else { throw LutError(message: "Unknown film stock \(id)") }
            return try FilmStocks.load(stock).withPrintP3()
        }.value
    }

    private nonisolated static func lut(_ id: String) async throws -> LutData {
        try await Task.detached(priority: .userInitiated) { try LutLoader.load(id) }.value
    }

    /** As [looks], for a picture made once: a strip of films would push the photo's own out of what is kept. */
    func passingLooks(for p: DevelopParams) async throws -> (lut: LutData?, film: FilmData?) {
        if let id = p.film {
            if let known = films[id] { return (nil, known) }
            return (nil, try await Self.film(id))
        }
        guard let id = p.lut else { return (nil, nil) }
        if let known = luts[id] { return (known, nil) }
        return (try await Self.lut(id), nil)
    }

    /** The LUT or film stock [p] is developed with. */
    func looks(for p: DevelopParams) async throws -> (lut: LutData?, film: FilmData?) {
        if let id = p.film {
            if films[id] == nil {
                if films.count >= Self.maxLooks { films = [:] }
                films[id] = try await Self.film(id)
            }
            return (nil, films[id])
        }
        guard let id = p.lut else { return (nil, nil) }
        if luts[id] == nil {
            if luts.count >= Self.maxLooks { luts = [:] }
            luts[id] = try await Self.lut(id)
        }
        return (luts[id], nil)
    }

    /** The editor closed: the next one loads its own look. */
    func releaseLooks() {
        luts = [:]
        films = [:]
        renderer.release()
    }

    // MARK: - Rendering

    /** Makes the picture the gallery shows for an edited photo; [ready]: its retouch, if the editor has just drawn it. */
    func makePreview(_ key: EditKey, _ copy: WorkingCopy, _ p: DevelopParams, ready: PhotoRetouch.Ready? = nil) async {
        // Edited again meanwhile, this picture isn't of the photo any more.
        let revision = store.revision(key)
        // Being made: the gallery, which finds no picture yet, doesn't start a second develop of the same photo.
        let mine = making.insert(key).inserted
        rendering += 1
        defer {
            if mine { making.remove(key) }
            rendering -= 1
        }
        do {
            let looks = try await looks(for: p)
            var retouch = ready
            if retouch == nil { retouch = try await PhotoRetouch.ready(copy, p) }
            guard let retouch else { return }
            let image = try await retouch.copy.image(p, lut: looks.lut, film: looks.film, faces: retouch.faces, maxDimension: Self.previewSide, renderer: renderer)
            let jpeg = await Task.detached(priority: .userInitiated) { UIImage(cgImage: image).jpegData(compressionQuality: 0.9) }.value
            if let jpeg { store.savePreview(key, jpeg, revision: revision) }
            #if DEBUG
            DebugSnapshots.log("editor gallery picture made")
            #endif
        } catch {
            Self.log.error("edited preview: \(error.localizedDescription, privacy: .public)")
        }
        onChange()
    }

    /** Makes a missing gallery picture again (the app was ended in the editor, the phone was restored from a backup). */
    func makeMissingPreview(_ item: GalleryItemGroup, raw: Bool) {
        let key = Self.key(item, raw: raw)
        guard !editorOpen, !making.contains(key), ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return }
        making.insert(key)
        missing += 1
        Task {
            // A photo that can't be opened isn't tried again until the next start.
            if let photo = try? await open(item, raw: raw), let p = photo.edits {
                await makePreview(key, photo.copy, p)
                making.remove(key)
            }
            missing -= 1
            // The last of them: the developer's textures and the films go, as when the editor closes. Nobody else
            // let go of them, and they stayed for as long as the app ran.
            if missing == 0, rendering == 0, !editorOpen { releaseLooks() }
        }
    }

    /** The photo with its edits at full size, as a JPEG with the original's EXIF in [directory]. */
    func export(_ item: GalleryItemGroup, raw: Bool, _ photo: EditablePhoto, params: DevelopParams, directory: URL) async throws -> URL {
        let place = await fullPhotos.enter()
        defer { place.leave() }
        let (file, folder) = try await file(item, raw: raw)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await session(file, photo, params: params)
        defer { session.close() }
        var settings = ExportSettings(format: .jpeg, jpegQuality: 95, jpegEncoder: .jpegli)
        settings.comment = photo.comment(params)
        return try await session.export(params, defaults: photo.copy.defaults, sourceName: item.primary.displayName,
                                        settings: settings, naming: OutputNaming(suffix: "edited"), directory: directory) { _ in }
    }

    /** The full-resolution photo: for a full-size export and the 100% view. [faces]: the map of its faces' retouch if the editor has it. */
    func session(_ file: URL, _ photo: EditablePhoto, params: DevelopParams, faces: RetouchMap? = nil) async throws -> PhotoSession {
        let looks = try await looks(for: params)
        var faces = faces
        if faces == nil, params.faces.isActive { faces = try await PhotoRetouch.ready(photo.copy, params).faces }
        await developsDone()
        try Task.checkCancellation()
        let session = PhotoSession(lutLoader: { [weak self] id in
            guard let lut = try await self?.looks(for: Self.only(lut: id)).lut else { throw LutError(message: "No LUT \(id)") }
            return lut
        }, filmLoader: { [weak self] id in
            var film = looks.film
            if film == nil { film = try await self?.looks(for: Self.only(film: id)).film }
            guard let film else { throw LutError(message: "No film \(id)") }
            return film
        }, onMessage: { Self.log.notice("\($0, privacy: .public)") })
        _ = try await session.open(file, context: photo.copy.context, stops: true) { _ in params }
        session.faceMap = faces
        if params.skinRetouch > 0 {
            PhotoRetouch.holdModels()
            _ = await session.skinMask()
            PhotoRetouch.releaseModels()
        }
        return session
    }

    private static func only(lut: String? = nil, film: String? = nil) -> DevelopParams {
        var p = DevelopParams()
        p.lut = lut
        p.film = film
        return p
    }

    // MARK: - Reverting and housekeeping

    /**
     * Reverts a photo from the gallery; the result puts the edits back. Of a pair only the file that the gallery shows: edits of
     * the other one, which nobody saw, are not thrown away with it.
     */
    func takeBack(_ item: GalleryItemGroup) -> (() -> Void)? {
        let undo = store.takeBack(key(item))
        onChange()
        guard let undo else { return nil }
        return { [weak self] in
            undo()
            self?.onChange()
        }
    }

    /** Once per start, with access to the whole library: drops the edits of photos deleted over a month ago. */
    func pruneDeleted() {
        guard !pruned, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
        pruned = true
        let store = store
        Task.detached(priority: .background) {
            store.prune { GalleryStore.inPhotos($0) }
        }
    }
}

/** The camera's develop for a raw it hasn't developed itself, from the working copy. */
enum ShotLook {
    /** As CameraViewModel.developShot for a single frame metered in the middle; [recipe] has the look and what DR did. */
    static func develop(_ copy: WorkingCopy, _ recipe: CaptureRecipe) -> DevelopParams { develop(copy, recipe, analyze(copy, recipe)) }

    private static var noiseScale: Float { NoiseSelfTuning.defaultScale(front: false) }

    static func analyze(_ copy: WorkingCopy, _ recipe: CaptureRecipe) -> Analysis {
        copy.analyze(noiseIsoScale: noiseScale, meter: .centre(0.5), captureEv: recipe.exposure.captureEv)
    }

    /** With [a] made before: the look, its strength and the settings of [recipe] don't change it. */
    static func develop(_ copy: WorkingCopy, _ recipe: CaptureRecipe, _ a: Analysis) -> DevelopParams {
        let settings = CameraSettings(pick: recipe.pick)
        let captureEv = recipe.exposure.captureEv, drEv = recipe.exposure.drEv
        let scale = noiseScale
        var base = a.autoBase
        if let locked = recipe.exposure.lockedEv {
            base.exposure = locked - captureEv
        } else {
            base = SceneRecognition.apply(base, stats: a.stats, light: SceneLight(captureEv: captureEv))
        }
        var p = settings.develop(base, hasFace: a.stats.hasFace)
        p.denoise = max(p.denoise, CameraViewModel.highIsoDenoise(a.stats.iso * scale))
        p.colorDenoise = max(CameraViewModel.measuredColorDenoise(a.noise, exposure: p.exposure, denoise: p.denoise) ?? p.denoise,
                             p.colorDenoise ?? 0)
        if !recipe.exposure.byHand { p.shadows = max(p.shadows, CameraViewModel.backlightShadows(a.stats)) }
        if recipe.pick.drCurve { p = DrCurve.apply(p, drEv: drEv) }
        return p.withoutRetouchMap.marked(wide: recipe.isWide, film: recipe.isWideFilm, lab: recipe.isLabSaturation)
    }

    /**
     * AUTO: [p] with the light and the white balance the camera would give this photo by itself, without what was set by hand
     * at the shot. Only for a raw: a JPEG comes toned already, and the auto develop leaves it as it is.
     */
    static func auto(_ photo: EditablePhoto, _ p: DevelopParams) -> DevelopParams? {
        guard var recipe = photo.recipe else { return nil }
        if let look = LookPick(p.lookPick) { recipe.pick = look.applied(to: recipe.pick) }
        recipe.pick.exposureEv = 0
        recipe.exposure.lockedEv = nil
        recipe.exposure.byHand = false
        recipe.pick.warmth = 0
        let auto = develop(photo.copy, recipe)
        var out = p
        for d in EditDial.light { out[keyPath: d.path] = auto[keyPath: d.path] }
        out.temperature = auto.temperature
        out.tint = auto.tint
        return out
    }
}

extension DevelopParams {
    /** With or without the marks of the newer functions; [film] and [lab] are what new photos get unless told. */
    func marked(wide: Bool, film: Bool = CaptureRecipe.wideFilmDefault, lab: Bool = CaptureRecipe.labSaturationDefault) -> DevelopParams {
        var p = self
        p.wideColor = wide
        p.wideFilm = wide && film
        p.labSaturation = lab
        return p
    }

    /**
     * Without the retouch that needs a map of the face: the camera's develop makes none, so a look that asks for it was saved
     * without it, while the full-size export here would apply it.
     */
    var withoutRetouchMap: DevelopParams {
        var p = self
        p.portraitRetouch = 0
        p.retouchBlemishes = 0
        p.retouchSkinEven = 0
        p.retouchRedness = 0
        p.retouchUnderEye = 0
        p.retouchLines = 0
        p.retouchShine = 0
        return p
    }
}

extension CameraSettings {
    /** The look as picked, for a shot's record. */
    var capturePick: CaptureRecipe.Pick {
        CaptureRecipe.Pick(lookId: look.id, strength: strength, exposureEv: exposureEv, warmth: warmth, film: film, mono: monoMode,
                           filter: filter.key, grain: grain, drCurve: drCurve, extremeHalation: extremeHalation)
    }

    /** Settings that develop with [pick]. */
    init(pick: CaptureRecipe.Pick) {
        self.init()
        strength = pick.strength
        exposureEv = pick.exposureEv
        warmth = pick.warmth
        film = pick.film
        mono = pick.mono
        filter = BwFilter.fromKey(pick.filter) ?? .off
        grain = pick.grain
        drCurve = pick.drCurve
        extremeHalation = pick.extremeHalation
        if pick.mono { monoLookId = pick.lookId } else if pick.film { filmLookId = pick.lookId } else { lookId = pick.lookId }
    }
}
