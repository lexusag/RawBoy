import Combine
import Foundation
import RawBoyEngine
import SwiftUI
import UIKit
import Photos

/**
 * The photo open in the editor, and the way from it to its neighbours. Works on the working copy; the full-resolution photo is opened only
 * for the 100% view and let go with it. Every finger-up is saved; closing makes the gallery's picture.
 */
@MainActor
final class PhotoEditorModel: ObservableObject {
    /** What there is to show of the photo. */
    enum Stage: Equatable {
        case opening
        /** Its original is coming from iCloud: 0...1. */
        case downloading(Double)
        case ready
        case offline
        case deleted
        case failed
    }

    @Published private(set) var item: GalleryItemGroup
    @Published private(set) var stage = Stage.opening
    /** The photos to go through, as the gallery shows them. */
    @Published private(set) var photos: [GalleryItemGroup]
    /** The gallery's pictures of this photo and the two beside it: there at once, until the editor has its own. */
    @Published private(set) var pictures: [String: UIImage] = [:]
    /** Opening takes long enough to say so. */
    @Published private(set) var slow = false
    private let gallery: GalleryStore
    private var editing: PhotoEditing { gallery.editing }

    @Published private(set) var photo: EditablePhoto?
    /** How the photo was shot; from its record already while it is being opened. */
    @Published private(set) var shot: DevelopParams?
    @Published private(set) var params = DevelopParams()
    /** What the preview draws: the edits, or the photo as shot while a finger rests on it. */
    @Published private(set) var shader: ShaderParams?
    /** The picture [shader] is for: the working copy's, or the same with its spots healed. Always set before it. */
    private(set) var preview: PreviewImage?
    @Published private(set) var histogram: Histogram?
    @Published private(set) var histogramShown = false
    /** Blown light red and crushed shadows blue on the photo: a tap on the histogram. Stays on from photo to photo. */
    @Published private(set) var clipping = false
    /** The white and black of the photo's look, which they are lost against. */
    @Published private(set) var clipLevels: ClipLevels?
    private lazy var clipRenderer = ThumbnailRenderer()
    /** Only where the histogram is there to switch it off. */
    var clippingShown: Bool { clipping && histogramShown && !tone.active && !color.isOpen && tab != .crop && !comparing }
    /** The editor always opens on Adjust, whatever tab was used last. */
    @Published private(set) var tab = EditTab.adjust
    /** The value on the ruler of Adjust or of an effect; in the other tabs, the one that was there last. The row of Adjust is the one it is in. */
    @Published var dial: EditDial {
        didSet {
            guard dial != oldValue else { return }
            if !dial.isRest, !dial.isEffect, !pickingWhite { mainDial = dial }
            keepSession()
        }
    }
    @Published private(set) var dragging = false
    @Published private(set) var comparing = false
    /** The first photo ever opened here says how to see it as shot; gone for good once that was done, or closed. */
    /** The match whose card was closed on this photo. */
    @Published private var closedMatch: EditKey?
    /** What the layers' button is for, the first time Adjust is open. */
    @Published private(set) var partsTip = !UserDefaults.standard.bool(forKey: PhotoEditorModel.partsTipKey)
    private static let partsTipKey = "editor.partsTipSeen"
    @Published private(set) var compareHint = !UserDefaults.standard.bool(forKey: PhotoEditorModel.hintKey)
    private static let hintKey = "editor.compareHintSeen"
    @Published private(set) var restored: Bool
    @Published var notices: [Notice] = []
    @Published private(set) var zoomCenter: (Float, Float)?
    @Published private(set) var zoomScale: Float = 1
    @Published private(set) var detail: DetailTile?
    /** The real pixels, but for a healed photo held to see it as shot: they are healed themselves, the preview has both. */
    var shownDetail: DetailTile? { comparing && !params.healSpots.isEmpty ? nil : detail }
    @Published private(set) var copied: CopiedEdits?
    /** Paste edits lies on the photo until it is used or the photo is edited by hand. */
    @Published private var pasteOffered = true
    /** The user's presets. */
    var presetShelf: PresetShelf { gallery.presets }
    /** The preset tapped last on this photo. */
    @Published var pickedPreset: String?
    @Published var savingPreset = false
    /** Levels and Curve. */
    let tone = ToneEditor()
    /** The Color Editor. */
    let color = ColorEditor()
    /** The mask layers. */
    let layers = LayerEditor()
    /** The film and the effects of the Look tab; the frame of the Crop tab. */
    let film = LookEditor()
    let crop = CropEditor()
    /** The faces and healed spots of the Retouch tab, and what the photo is drawn with because of them. */
    let retouch = RetouchEditor()
    private var partChanges: [AnyCancellable] = []

    /** Every photo keeps its own undo while the editor is open; the files of a pair are two. */
    private var histories: [EditKey: EditHistory<DevelopParams>] = [:]
    private var key: EditKey
    private var history: EditHistory<DevelopParams> {
        get { histories[key] ?? EditHistory() }
        set { histories[key] = newValue }
    }
    /** The photos just left and to come, open already. */
    private var near: [EditKey: EditablePhoto] = [:]
    private var nearTask: Task<Void, Never>?
    /** Their pictures are being made with the last edits. */
    private var pending: Set<String> = []
    private var pictureRequests: [String: PHImageRequestID] = [:]
    /** Which way the photos are being gone through: the one ahead is opened first. */
    private var step = 1
    /** Where in [photos] this one is, or was before it was deleted. */
    private var place = 0
    /** Which photo's opening is the current one. */
    private var run = 0
    private var wentAt = -TimeInterval.infinity
    /** Values turned before the photo was open. */
    private var early: Set<EditDial> = []
    /** The same of a photo that was left before it was open: put on it behind the scenes, or taken up again on coming back. */
    private var leftEarly: [EditKey: (values: [(EditDial, Float)], task: Task<Void, Never>)] = [:]
    /** The viewer behind goes to the photo that is open here. */
    var onItem: (GalleryItemGroup) -> Void = { _ in }
    /** Which file of the photo is open; the original's bytes come from it. */
    @Published private(set) var raw: Bool
    /** The LUTs and films of this photo's looks so far, by [lookId]. */
    private var loaded: [String: (lut: LutData?, film: FilmData?)] = [:]
    private var lookTask: Task<Void, Never>?
    /** What [shader] was made of. */
    private var drawn: DevelopParams?
    /** The layer whose mask it shows. */
    private var drawnMask: String?
    /** The colour whose range it shows. */
    private var drawnColorView: ColorView?
    private struct ColorView: Equatable {
        let layer: String?
        let index: Int
    }
    /** Where to go back to from Crop, which belongs to one photo. */
    private var tabBeforeCrop: EditTab = .look
    /** The params before the drag that is going on. */
    private var before: DevelopParams?
    /** What the picture shows while a finger turns the ruler: the value between two steps. [params] holds the step. */
    private var underFinger: DevelopParams?
    @Published private var viewSize = (width: 0, height: 0)
    private var histogramTask: Task<Void, Never>?
    /** The shot, tiny: what lies under a mask. */
    private var tintPixels: Pixels?
    private var tintKey: EditKey?
    private var openTask: Task<Void, Never>?
    private var full: PhotoSession?
    private var fullTask: Task<Void, Never>?
    /// The same task once the full-size photo is open and it only passes its tiles on: `dropFull` ends it. The tiles'
    /// stream never ends by itself (closing the session sends nothing), and the task would hold the photo for good.
    private var detailTask: Task<Void, Never>?
    /// The full-size photo could not be opened: not tried again at every move of the finger, only at the next zoom in.
    private var fullFailed = false
    private var fullFolder: URL?
    /** The spots healed in it (HealSpots.key). */
    private var fullSpots = ""
    private var fullPlace: FullPhotoGate.Place?
    /** Which opening of the full photo is the current one: a cancelled one still ends later, after its decode. */
    private var fullRun = 0
    private var closed = false
    /** What the first row of Adjust comes back with. */
    private var mainDial = EditDial.exposure

    init(item: GalleryItemGroup, photos: [GalleryItemGroup], gallery: GalleryStore, restore: EditSession? = nil, picture: UIImage? = nil) {
        self.item = item
        self.photos = photos
        self.gallery = gallery
        let dial = restore?.start ?? .exposure
        self.dial = dial
        if !dial.isRest { mainDial = dial }
        restored = false
        restoring = restore != nil
        let raw = gallery.editing.isRaw(item)
        self.raw = raw
        key = PhotoEditing.key(item, raw: raw)
        copied = gallery.clipboard
        pictures[item.id] = picture
        place = photos.firstIndex { $0.id == item.id } ?? 0
        tone.owner = self
        layers.owner = self
        tone.restore(restore)
        color.owner = self
        film.owner = self
        crop.owner = self
        retouch.owner = self
        partChanges = [tone.objectWillChange, color.objectWillChange, layers.objectWillChange, film.objectWillChange, crop.objectWillChange, retouch.objectWillChange].map { c in
            c.sink { [weak self] in self?.objectWillChange.send() }
        }
    }

    private var restoring: Bool

    private var isPair: Bool { PhotoEditing.isPair(item) }
    /** The file that is edited, as the label beside the counter names it. */
    var fileName: String { GalleryPairing.files(of: item, raw: raw)[0] }
    var isEdited: Bool { photo.map { params != $0.shot } ?? false }
    var canUndo: Bool { photo != nil && history.canUndo }
    var canRedo: Bool { photo != nil && history.canRedo }
    /** The ruler works: on the photo, or on what is known of it while it opens. */
    var canTurn: Bool { base != nil && (stage == .ready || stage == .opening) }
    /**
     * The photo with its film as it is before anything is turned by hand, which is where the dials stand at 0. As it was shot, unless
     * another film was picked; nil until that can be worked out.
     */
    var base: DevelopParams? { params.lookPick == nil ? shot : photo?.looks.base(params.lookPick) }
    var hot: Bool { ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue }

    // MARK: - Open and close

    func open() {
        guard openTask == nil else { return }
        Perf.mark("editor.open")
        editing.editorOpen = true
        #if DEBUG
        gallery.pretendDeleted()
        #endif
        loadPictures()
        load()
    }

    /** Opens [item]. Its ready picture stands there meanwhile, and the ruler turns already if its shot is on record. */
    private func load() {
        run += 1
        let run = run, item = item, raw = raw, key = key
        #if DEBUG
        EditorStats.start()
        #endif
        openTask?.cancel()
        nearTask?.cancel()
        stage = .opening
        slow = false
        early = []
        expect()
        keepSession()
        // Gone past quickly: a photo nobody stops at isn't opened.
        let now = ProcessInfo.processInfo.systemUptime
        let passing = now - wentAt < 0.5 && near[key] == nil
        wentAt = now
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if run == self.run, stage == .opening { slow = true }
        }
        openTask = Task {
            do {
                if passing { try await Task.sleep(nanoseconds: 200_000_000) }
                let photo: EditablePhoto
                if let ready = near[key] {
                    photo = ready.now(editing.store)
                } else {
                    photo = try await editing.open(item, raw: raw) { [weak self] done in
                        guard let self, run == self.run, stage != .ready else { return }
                        if stage == .opening { endDrag() }
                        stage = .downloading(done)
                    }
                }
                await Self.warm(photo)
                let looks = try await editing.looks(for: photo.edits ?? photo.shot)
                guard run == self.run, !closed else { return }
                arrive(photo.now(editing.store), looks)
            } catch is CancellationError {
            } catch {
                guard run == self.run, !closed else { return }
                endDrag()
                stage = error as? OriginalError == .offline ? .offline : .failed
            }
        }
    }

    /** A photo with a changed film needs its analysis for the values it starts from: made here, off the main thread. */
    private static func warm(_ photo: EditablePhoto) async {
        guard photo.edits?.lookPick != nil, !photo.looks.isWarm else { return }
        await Task.detached(priority: .userInitiated) { photo.looks.warm() }.value
    }

    /** What the photo's record says before its file is open. A raw without a record has to be opened first. */
    private func expect() {
        photo = nil
        preview = nil
        shader = nil
        drawn = nil
        let defaults = near[key]?.copy.defaults ?? DevelopParams()
        shot = near[key]?.shot ?? (raw ? editing.record(item)?.params(defaults) : defaults)
        params = editing.store.params(key, defaults: defaults) ?? shot ?? DevelopParams()
        if let left = leftEarly.removeValue(forKey: key), let shot = base {
            left.task.cancel()
            for (d, v) in left.values {
                d.set(v, on: &params, from: shot)
                early.insert(d)
            }
        }
        dial = dial.on(raw: raw, shot: shot)
    }

    private func arrive(_ photo: EditablePhoto, _ found: (lut: LutData?, film: FilmData?)) {
        let was = params, wasBase = base
        let real = photo.edits ?? photo.shot
        var p = real
        // What was turned while it was opening goes on it now.
        if let wasBase {
            let now = photo.looks.base(real.lookPick)
            for d in early { d.set(d.value(was, from: wasBase), on: &p, from: now) }
        }
        early = []
        loaded = [Self.lookId(real): found]
        self.photo = photo
        shot = photo.shot
        params = p
        near[photo.key] = photo
        layersChanged()
        dial = dial.on(raw: raw, shot: base)
        stage = .ready
        slow = false
        if before != nil {
            before = real
            underFinger = nil
        } else if p != real {
            history.record(real, force: true)
            saved()
        }
        // Layers that came from the grid, seen for the first time.
        if p == real, let last = gallery.takePasted(photo.key) {
            lastPaste = last
            layers.wasPasted(last.edits.layers?.layers.count ?? 0)
            layersChanged()
        }
        redraw()
        onItem(item)
        Perf.mark("editor.ready")
        #if DEBUG
        EditorStats.note("ready")
        EditorStats.look("opened", photo, p, picture: pictures[item.id], editing: editing)
        #endif
        refreshHistogram()
        if editing.store.isNewer(key) {
            notices.post(Notice(tr("Edited in a newer version of the app. Some of the changes don't show here"), key: "newer"))
        }
        // A pair whose two files were both edited, when that could still be done: the older edits are never lost without a word.
        if isPair, editing.store.isEdited(key), editing.store.isEdited(PhotoEditing.key(item, raw: !raw)) {
            notices.post(Notice(tr("This photo's %s has edits too. They show after Revert to original", GalleryPairing.files(of: item, raw: !raw)[0]), level: .warning, key: "otherFile"))
        }
        if restoring, photo.edits != nil {
            restored = true
            Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                withAnimation { restored = false }
            }
        }
        restoring = false
        retouch.opened()
        prepare()
    }

    func tryAgain() {
        if stage == .offline || stage == .failed { load() }
    }

    /** There is a connection again: a photo that waited for one goes on by itself. */
    func connectionChanged() {
        if stage == .offline, Connection.shared.isUp { load() }
    }

    // MARK: - From photo to photo

    var index: Int? { photos.firstIndex { $0.id == item.id } }

    /** The photo [by] places further, if there is one and this one can be left now. */
    func neighbour(_ by: Int) -> GalleryItemGroup? {
        guard !retouch.placing, let i = index, photos.indices.contains(i + by) else { return nil }
        return photos[i + by]
    }

    /** False when this photo can't be left now. */
    func go(to next: GalleryItemGroup) -> Bool {
        guard next.id != item.id, !retouch.placing, !closed else { return false }
        endDrag()
        setZoom(nil, scale: 1)
        histogramTask?.cancel()
        finishLeft()
        if let from = index, let to = photos.firstIndex(where: { $0.id == next.id }) {
            step = to >= from ? 1 : -1
            place = to
        }
        notices.clear(key: "otherFile")
        item = next
        raw = editing.isRaw(next)
        key = PhotoEditing.key(next, raw: raw)
        comparing = false
        restored = false
        pasteOffered = true
        pickedPreset = nil
        clipLevels = nil
        histogram = nil
        tone.drop()
        color.drop()
        loupe = nil
        layers.drop(keepsPresets: true)
        film.drop()
        crop.drop()
        retouch.drop()
        pickingWhite = false
        if tab == .crop { tab = tabBeforeCrop }
        loadPictures()
        load()
        return true
    }

    /**
     * The gallery's picture of the photo that is being left, with its last edits. Values turned on a photo that never got
     * open here are put on it as soon as it is.
     */
    @discardableResult
    private func finishLeft() -> Task<Void, Never>? {
        let editing = editing, key = key
        if let photo {
            near[key] = photo
            // Painted masks are drawn again when the photo is.
            photo.copy.rasters.onReady = nil
            photo.copy.rasters.drop()
            if !isEdited, photo.edits != nil, !closed {
                // Reverted here: the gallery still shows it edited.
                pictures[item.id] = nil
                editing.onChange()
            }
            guard isEdited, !editing.store.hasPreview(key) else { return nil }
            let p = params, id = item.id, ready = retouch.made(for: p)
            if closed { return Task { await editing.makePreview(key, photo.copy, p, ready: ready) } }
            // The picture there is shows the photo before these edits.
            pictures[id] = nil
            pending.insert(id)
            return Task { [weak self] in
                await editing.makePreview(key, photo.copy, p, ready: ready)
                self?.pending.remove(id)
                self?.loadPictures()
            }
        }
        guard let base, !early.isEmpty else { return nil }
        let values = early.map { ($0, $0.value(params, from: base)) }
        early = []
        let item = item, raw = raw
        let task = Task {
            guard let photo = try? await editing.open(item, raw: raw), !Task.isCancelled else { return }
            var p = photo.edits ?? photo.shot
            let base = photo.looks.base(p.lookPick)
            for (d, v) in values { d.set(v, on: &p, from: base) }
            guard (try? editing.store.save(key, p, shot: photo.shot)) != nil else { return }
            editing.store.dropPreview(key)
            await editing.makePreview(key, photo.copy, p)
        }
        leftEarly[key] = (values, task)
        return task
    }

    /** The gallery's pictures of this photo and its neighbours; the others go. */
    private func loadPictures() {
        let i = index ?? place
        let wanted = [i, i + step, i - step].filter(photos.indices.contains).map { photos[$0] } + [item]
        let ids = Set(wanted.map(\.id))
        for (id, request) in pictureRequests where !ids.contains(id) || pending.contains(id) {
            gallery.cancelImageRequest(request)
            pictureRequests[id] = nil
        }
        for id in pictures.keys where !ids.contains(id) { pictures[id] = nil }
        for p in wanted where pictures[p.id] == nil && pictureRequests[p.id] == nil && !pending.contains(p.id) { loadPicture(p) }
    }

    private func loadPicture(_ p: GalleryItemGroup) {
        let screen = UIScreen.main.bounds, scale = UIScreen.main.scale
        let id = p.id
        pictureRequests[id] = PHInvalidImageRequestID
        let request = gallery.requestFullImage(for: p, targetSize: CGSize(width: screen.width * scale, height: screen.height * scale)) { [weak self] image in
            guard let self, let image, pictureRequests[id] != nil else { return }
            pictures[id] = image
        }
        if pictureRequests[id] != nil { pictureRequests[id] = request }
    }

    /** Before going to a photo further away: its picture, so that the screen doesn't go black; not waited for long. */
    func bringPicture(of p: GalleryItemGroup) async {
        guard pictures[p.id] == nil, !pending.contains(p.id) else { return }
        if pictureRequests[p.id] == nil { loadPicture(p) }
        for _ in 0..<20 where pictures[p.id] == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /** The gallery made a picture again: that of a neighbour is shown as soon as it slides in. */
    func picturesChanged() {
        for p in photos where p.id != item.id && pictureRequests[p.id] != nil && !pending.contains(p.id) {
            if let request = pictureRequests[p.id] { gallery.cancelImageRequest(request) }
            loadPicture(p)
        }
    }

    /**
     * Opens the next photo ahead, once this one has rested for a moment: not on a hot phone or with little memory left, not beside
     * a photo open at full size or copies being saved, and never from iCloud.
     */
    private func prepare() {
        nearTask?.cancel()
        let ahead = neighbour(step), back = neighbour(-step)
        let keep = Set([item, ahead, back].compactMap { $0 }.map(editing.key) + [key])
        near = near.filter { keep.contains($0.key) }
        guard let ahead, !closed else { return }
        let next = editing.key(ahead)
        guard near[next] == nil else { return }
        nearTask = Task {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, stage == .ready, !dragging, zoomCenter == nil, !hot,
                  Self.hasRoom, gallery.exports.queue.isDone,
                  let photo = try? await editing.open(ahead, raw: editing.isRaw(ahead), network: false), !Task.isCancelled else { return }
            _ = try? await editing.looks(for: photo.edits ?? photo.shot)
            guard !Task.isCancelled else { return }
            near[next] = photo
            #if DEBUG
            EditorStats.note("next one prepared")
            #endif
        }
    }

    /** For a second photo beside this one. The simulator doesn't say how much there is. */
    private static var hasRoom: Bool {
        let free = CameraController.procAvailableMemoryMB()
        return free == 0 || free > 900
    }

    func memoryLow() {
        retouch.memoryLow()
        nearTask?.cancel()
        near = [:]
        // The off-screen developer's textures and the films too: made again by the next histogram or thumbnail.
        editing.releaseLooks()
        editing.store.releaseReading()
    }

    /** The library changed: photos came, or this one went. [all] is everything there is, whatever the gallery's filter shows. */
    func update(photos: [GalleryItemGroup], all: [GalleryItemGroup]) {
        guard !closed else { return }
        if self.photos != photos { self.photos = photos }
        let side = raw ? (item.raw ?? item.primary).id : item.primary.id
        if let now = all.first(where: { $0.allIds.contains(side) }) {
            // Of a pair, the other file may have come or gone.
            if now != item {
                item = now
                if !isPair { raw = now.kind == .raw }
            }
            if let index { place = index }
            if stage == .deleted { load() }
        } else if stage != .deleted {
            endDrag()
            setZoom(nil, scale: 1)
            run += 1
            openTask?.cancel()
            histogramTask?.cancel()
            near[key] = nil
            photo = nil
            color.drop()
            loupe = nil
            retouch.drop()
            stage = .deleted
        }
        loadPictures()
        if stage == .ready { prepare() }
    }

    /** From a photo that was deleted to the one now in its place; nil when there is none. */
    func afterDeleted() -> GalleryItemGroup? { photos.isEmpty ? nil : photos[min(place, photos.count - 1)] }

    /** Leaving the editor. The task ends when the gallery has its picture of the photo. */
    @discardableResult
    func close() -> Task<Void, Never>? {
        guard !closed else { return nil }
        endDrag()
        closed = true
        run += 1
        #if DEBUG
        EditorStats.note("closed")
        #endif
        openTask?.cancel()
        nearTask?.cancel()
        histogramTask?.cancel()
        tone.drop()
        color.drop()
        layers.drop()
        film.close()
        crop.drop()
        lookTask?.cancel()
        dropFull()
        for request in pictureRequests.values { gallery.cancelImageRequest(request) }
        pictureRequests = [:]
        editing.store.session = nil
        zoomCenter = nil
        zoomScale = 1
        onItem(item)
        let editing = editing
        editing.editorOpen = false
        let left = finishLeft()
        retouch.drop()
        near = [:]
        guard let left else {
            editing.releaseLooks()
            editing.store.releaseReading()
            editing.onChange()
            return nil
        }
        return Task {
            await left.value
            editing.releaseLooks()
            editing.store.releaseReading()
        }
    }

    /** The app is leaving the screen, maybe for good: what a finger is still changing is saved too. */
    func pause() {
        endDrag()
        keepSession()
        editing.store.written()
        dropFull()
    }

    /** Back on screen: the zoomed view gets its full-resolution pixels again. */
    func resume() {
        if let c = zoomCenter { setZoom(c, scale: zoomScale) }
    }

    private func keepSession() {
        guard !closed else { return }
        editing.store.session = EditSession(item: item.id, tab: tab, dial: dial, section: tone.kept.section, channel: tone.kept.channel)
    }

    /** Another part of the tab, or another channel, is on screen. */
    func sectionChanged() { keepSession() }

    // MARK: - Tabs

    /** The first dials of Adjust. */
    var mainDials: [EditDial] { EditDial.main(raw: raw, shot: base ?? shot) }
    /** The row under the photo is the one behind More. */
    var onMore: Bool { dial.isRest && !pickingWhite }
    /** A black and white photo has no saturation to turn. */
    var isMono: Bool { !EditDial.color(raw: raw, shot: base ?? shot).contains(.saturation) }

    /** What the top of the screen says is being edited. */
    var title: String { layers.layer?.name ?? tr(tab == .look && film.page != .looks ? "Effects" : "Whole photo") }

    /** While all the local edits are moved nothing else is there. */
    var tabsOff: Bool { layers.movingAll }

    /** Something was changed in the tab. */
    func isEdited(_ t: EditTab) -> Bool {
        guard let base, let shot, photo != nil else { return false }
        switch t {
        case .look: return params.lookPick != shot.lookPick || PhotoEffect.allCases.contains(where: film.isChanged)
        case .adjust: return mainDials.contains { !isHome($0) } || moreEdited || !params.masks.isEmpty
        case .retouch: return RetouchSection.allCases.contains(where: retouch.isEdited)
        case .crop: return !params.sameGeometry(as: shot)
        }
    }
    /** Behind More. */
    var moreEdited: Bool { EditDial.rest.contains { !isHome($0) } || !params.tone.isIdentity || !params.colorEdits.isEmpty && !ColorPick.isColorless(params) }

    /** Each tab comes back with the value that was picked in it. */
    func pick(_ t: EditTab) {
        guard !dragging, !layers.movingAll else { return }
        // A local edit is in Adjust alone: the other tabs are for the whole photo.
        if t != .adjust, !layers.onPhoto { layers.leave() }
        color.close()
        layers.open(nil)
        // Back to the tab's first row: also with a tap on the tab it is in.
        layers.show(mask: false)
        tone.show(.basic)
        guard t != tab else {
            film.show(.looks)
            return showMain()
        }
        if tab != .crop { tabBeforeCrop = tab }
        tab = t
        film.show(.looks)
        if t == .adjust { showMain() }
        if t == .crop { setZoom(nil, scale: 1) }
        pickingWhite = false
        // The whole picture in Crop, the piece kept elsewhere.
        redraw()
        tone.opened()
        if t == .retouch { retouch.opened() } else { retouch.left() }
    }

    /** The first row of Adjust, with the value picked in it last on the ruler. */
    func showMain() {
        guard tab == .adjust, !dragging else { return }
        layers.open(nil)
        pickingWhite = false
        dial = mainDial.on(raw: raw, shot: base ?? shot)
    }

    /** The rest of Adjust in the row's place, with the first value that was changed. */
    func showMore() {
        guard tab == .adjust, !dragging else { return }
        layers.open(nil)
        dial = EditDial.rest.first { !isHome($0) } ?? .whites
    }

    /** What Halation needs, before a finger is on it. */
    func prepareEffects() {
        if let copy = photo?.copy { Task.detached(priority: .userInitiated) { copy.prepareHalo() } }
    }

    // MARK: - Changing

    func value(_ d: EditDial) -> Float { base.map { d.value(params, from: $0) } ?? 0 }
    /** Where the value is on a photo nobody has touched, and whether it still is there. */
    func home(_ d: EditDial) -> Float { base.map { d.home($0) } ?? 0 }
    func isHome(_ d: EditDial) -> Bool { base.map { d.isHome(params, $0) } ?? true }
    func range(_ d: EditDial) -> ClosedRange<Float> { base.map { d.range(from: $0) } ?? 0...0 }

    func beginDrag() {
        guard canTurn, before == nil else { return }
        before = params
        #if DEBUG
        EditorStats.dragBegan()
        #endif
        withAnimation(.easeOut(duration: 0.15)) { dragging = true }
        // The colour's range may show from the moment a finger is on its ruler.
        colorViewChanged()
    }

    func drag(to offset: Float) {
        guard let base, before != nil else { return }
        var p = params
        dial.set(offset, on: &p, from: base, stepped: false)
        #if DEBUG
        EditorStats.touch(changed: p != (underFinger ?? params))
        #endif
        guard p != (underFinger ?? params) else { return }
        underFinger = p
        dial.set(offset, on: &p, from: base)
        if photo == nil { early.insert(dial) }
        if p != params { params = p }
        redraw()
    }

    /** A step of the drag that is going on, for values that aren't a dial's; [shown] is the picture under the finger, between two steps. */
    func change(_ p: DevelopParams, shown: DevelopParams? = nil) {
        guard photo != nil, before != nil else { return }
        let shown = shown ?? p
        #if DEBUG
        EditorStats.touch(changed: shown != (underFinger ?? params))
        #endif
        guard shown != (underFinger ?? params) else { return }
        underFinger = shown
        if p != params { params = p }
        redraw()
    }

    func endDrag() {
        let settled = layers.settle()
        guard let start = before else { return }
        before = nil
        if let settled { params = settled }
        // What is painted goes with its mask only now: under the finger nothing may have changed yet.
        if underFinger != nil || settled != nil {
            underFinger = nil
            redraw()  // the value kept, at most half a step away
        }
        withAnimation(.easeOut(duration: 0.2)) { dragging = false }
        colorViewChanged()
        #if DEBUG
        EditorStats.dragEnded()
        #endif
        guard photo != nil else { return }
        // The next photo was put off while the finger was on the ruler.
        prepare()
        guard start != params else { return }
        history.record(start, force: true)
        saved()
    }

    /** The drag leaves nothing behind. */
    func abandonDrag() {
        if let before { params = before }
        endDrag()
    }

    /** A change made at once (a reset, AUTO, Revert): a step of its own. */
    func apply(_ p: DevelopParams) {
        endDrag()
        guard p != params else { return }
        history.record(params, force: true)
        show(p)
    }

    private func show(_ p: DevelopParams) {
        // The place looked at is one of the picture as it was cut before.
        if zoomCenter != nil, !p.sameGeometry(as: params) { setZoom(nil, scale: 1) }
        let turned = !p.sameGeometry(as: params)
        params = p
        if turned { crop.geometryChanged() }
        dial = dial.on(raw: raw, shot: base)
        redraw()
        saved()
    }

    func nudge(_ d: EditDial, up: Bool) {
        set(d, to: value(d) + (up ? d.nudge : -d.nudge))
    }

    func say(_ text: String, key: String) { notices.post(Notice(tr(text), key: key)) }

    /** A new frame or stamp for the open photo. */
    func imprint(_ kind: PhotoFrame) async -> Imprint? {
        guard let photo else { return nil }
        return await editing.imprint(kind, item, raw: raw, photo, params: params)
    }

    func set(_ d: EditDial, to v: Float) {
        guard let base, canTurn else { return }
        var p = params
        d.set(v, on: &p, from: base)
        if photo != nil { return apply(p) }
        early.insert(d)
        params = p
    }

    func reset(_ d: EditDial) {
        set(d, to: home(d))
    }

    func auto() {
        guard let photo else { return }
        guard let p = ShotLook.auto(photo, params) else {
            notices.post(Notice(tr("AUTO works with RAW photos"), key: "auto"))
            return
        }
        // Not a dead button: the camera's own light is often what the photo has.
        if EditDial.light.allSatisfy({ $0.value(p, from: params) == 0 }), p.temperature == params.temperature, p.tint == params.tint {
            notices.post(Notice(tr("Light and color are already automatic"), key: "auto"))
            return
        }
        apply(p)
    }

    func revert() {
        guard let photo else { return }
        apply(photo.shot)
        #if DEBUG
        EditorStats.look("reverted", photo, params, picture: pictures[item.id], editing: editing)
        #endif
    }

    func undo() {
        endDrag()
        if let p = history.undo(params) { show(p) }
    }

    func redo() {
        endDrag()
        if let p = history.redo(params) { show(p) }
    }

    private func saved() {
        guard let photo else { return }
        pasteOffered = false
        layers.edited()
        photo.copy.rasters.keep(Set(params.masks.map(\.id)))
        editing.store.saveSoon(photo.key, params, shot: photo.shot) { [weak self] error in
            Task { @MainActor in
                guard let self else { return }
                if error == nil {
                    self.notices.clear(key: "editSave")
                } else {
                    self.notices.post(Notice(tr("Couldn't save the edits. Free up some space on the phone."), level: .critical, key: "editSave"))
                }
            }
        }
        // The gallery's picture is of the edits before this one.
        editing.store.dropPreview(photo.key)
        keepSession()
        color.photoChanged()
        refreshHistogram()
    }

    // MARK: - Copy and paste

    private var lastPaste: PastedEdits?

    /** All of them; a paste takes the usual ones, and the card after it lets others be chosen. */
    func copy() {
        guard let photo else { return }
        endDrag()
        let edits = photo.copied(params, raw: raw, parts: Set(EditPart.allCases), face: retouch.face).taking(EditPart.usual)
        copied = edits
        gallery.clipboard = edits
        notices.post(Notice(tr("Edits copied"), key: "copied"))
    }

    /** One layer, to be added to those of another photo. */
    func copy(layer: MaskLayer) {
        guard let photo else { return }
        let edits = CopiedEdits(layer: layer, frame: MaskFrame(photo.copy.lensFor(params)), source: photo.key)
        copied = edits
        gallery.clipboard = edits
        notices.post(Notice(tr("Local edit copied"), key: "copied"))
    }

    /** Paste edits lies ready on a photo they weren't copied from, while they would change it. */
    var offersPaste: Bool {
        guard pasteOffered, let copied, let photo, copied.source != photo.key, zoomCenter == nil, !dragging, !comparing,
              !layers.busy, !color.isOpen else { return false }
        // Asked for with every value: another film is told apart without working its develop out, which takes long.
        guard !photo.isOn(copied, params, raw: raw) else { return false }
        // With the match the photo has them too.
        guard let m = gallery.matched(photo.key), m.source == copied.source, photo.looks.isWarm else { return true }
        return m.pasted != photo.pasted(copied, on: params, raw: raw).params
    }

    func paste() { if let copied { paste(copied, over: params) } }

    /** Another choice of parts: over the photo as it was before the paste. */
    func paste(parts: Set<EditPart>) {
        guard let last = lastPaste, last.key == photo?.key else { return }
        let edits = last.edits.taking(parts)
        // The next photos of the series get the same.
        if copied?.source == edits.source, copied?.held == edits.held {
            copied = edits
            gallery.clipboard = edits
        }
        paste(edits, over: last.before)
    }

    /** What the card after a paste can choose from. */
    var pastedParts: CopiedEdits? {
        guard let last = lastPaste, last.key == photo?.key, last.edits.held.count > 1 else { return nil }
        return last.edits
    }

    private func paste(_ copied: CopiedEdits, over now: DevelopParams) {
        guard let photo else { return }
        guard !copied.parts.contains(.look) || photo.looks.isWarm else {
            Task {
                await Task.detached(priority: .userInitiated) { photo.looks.warm() }.value
                if self.photo?.key == photo.key { paste(copied, over: now) }
            }
            return
        }
        endDrag()
        let result = photo.pasted(copied, on: now, raw: raw)
        if result.layersFull {
            notices.post(Notice(tr("A photo can have %s local edits", "\(Masks.maxLayers)"), key: "layers"))
            return
        }
        let match = photo.matched(copied, pasted: result.params, item: item.id, raw: raw)
        let to = match?.params(MatchChoice.load()) ?? result.params
        if to == params {
            notices.post(Notice(result.whiteSkipped ? tr("The white balance of a JPEG stays as the camera set it") : tr("The photo already has these edits"), key: "copied"))
            return
        }
        apply(to)
        gallery.setMatch(photo.key, match)
        closedMatch = nil
        lastPaste = PastedEdits(key: photo.key, edits: copied, before: now)
        layers.wasPasted(copied.layers?.layers.count ?? 0)
        if result.whiteSkipped { notices.post(Notice(tr("Pasted without the white balance: a JPEG keeps its own"), key: "copied")) }
    }

    // MARK: - The series' match

    /** The card on a photo that was evened out with its series, until it is edited further; undone, it goes. */
    var match: MatchedPhoto? {
        guard let photo, zoomCenter == nil, !dragging, !comparing, !tone.active, !color.isOpen, !layers.busy,
              let m = gallery.matches[photo.key], m.changes, m.fits(params) else { return nil }
        return m
    }

    /** Whether the photo has its match now, or the values as they were pasted. */
    var matchOn: Bool { match.map { params != $0.pasted } ?? false }

    /** What the card on a photo says: after a paste, and while its match can still be switched. */
    var pastedWords: (title: String, text: String?)? {
        let match = match.flatMap { $0.source == closedMatch ? nil : $0 }, count = layers.pasted
        guard count != nil || match != nil else { return nil }
        let from = match.flatMap { GalleryStore.number(of: $0.source, in: photos) }
        let title = (count ?? 0) > 0 ? trPastedLayers(count ?? 0) : from.map { tr("Pasted from photo %s", $0) } ?? tr("Edits pasted")
        if let match {
            let change = [match.ev != 0 ? match.evText : nil, (match.kelvin ?? 0) != 0 ? MatchedPhoto.kelvinText(match.kelvin ?? 0) : nil].compactMap { $0 }.joined(separator: " · ")
            return (title, tr("Exposure matched to it: %s", change))
        }
        return (title, (count ?? 0) > 0 ? tr("Are they off the face? Move them all at once.") : nil)
    }

    func closePasted() {
        layers.edited()
        withAnimation(.easeOut(duration: 0.2)) { closedMatch = match?.source }
    }

    /** The choice stays for the next paste. */
    func setMatch(_ on: Bool) {
        guard let match, let photo else { return }
        var choice = MatchChoice.load()
        if on != choice.on {
            choice = MatchChoice(exposure: on, white: on)
            choice.save()
        }
        // Only the part that this photo doesn't need may be on.
        if on, match.params(choice) == match.pasted { choice = MatchChoice() }
        // The card that offers to move the pasted masks stays: the switch is part of the same paste.
        let card = layers.pasted
        apply(match.params(choice))
        if let card { layers.stillPasted(card) }
        gallery.setMatch(photo.key, match)
    }

    // MARK: - Drawing

    /** What the preview shows: the edits, or the photo as shot in the same frame while a finger rests on it; in Crop all of the picture. */
    private var onScreen: DevelopParams {
        var p = underFinger ?? params
        if comparing, let photo { p = photo.shot.withGeometry(of: p) }
        guard tab == .crop else { return p }
        // The frame belongs to the picture as it will be cut.
        p.imprint = nil
        return p.withoutCrop()
    }

    private func redraw() {
        guard photo != nil else { return }
        let p = onScreen
        // The frame alone moved: the picture under it is the same.
        let mask = layers.shownMask
        let colorView = color.view
        let shownColor = colorView.map { ColorView(layer: $0.layer, index: $0.index) }
        guard p != drawn || mask != drawnMask || shownColor != drawnColorView else { return }
        // Another film, not read yet: the picture stays until it is.
        guard let found = loaded[Self.lookId(p)] else { return loadLook(p) }
        drawn = p
        drawnMask = mask
        drawnColorView = shownColor
        if !comparing { retouch.follow(p) }
        guard let photo else { return }
        let with = retouch.drawing(p, photo)
        preview = with.copy.preview
        shader = with.copy.shaderParams(p, lut: found.lut, film: found.film, live: true, maskView: mask, faces: with.faces, colorView: colorView)
        // Past the last of them it is the same mask in blue (shaders/gen.sh).
        if layers.tintsBlue, let view = shader?.layers.view, view > 0 { shader?.layers.view = view + Masks.maxLayers }
        // The 100% view heals its own pixels.
        if let full, !comparing, HealSpots.key(p.healSpots) != fullSpots {
            fullSpots = HealSpots.key(p.healSpots)
            full.setParams(p)
        }
    }

    /** The retouch of [p] is made: the photo is drawn with it. */
    func retouched(_ p: DevelopParams) {
        drawn = nil
        redraw()
        if !dragging { refreshHistogram() }
    }

    /** The Color Editor shows its range, or no longer. */
    func colorViewChanged() {
        // Left with a finger on it: its loupe mustn't stay for the next dropper.
        if !color.isOpen, !pickingWhite { loupe = nil }
        redraw()
    }

    /** The photo as it was shot, uncut and unturned, [side] pixels long: a place in it is that place of the decoded picture. */
    func whole(_ photo: EditablePhoto, side: Int) async -> CGImage? {
        let p = photo.shot.withGeometry(of: DevelopParams())
        guard let found = try? await editing.passingLooks(for: p) else { return nil }
        return try? await photo.copy.image(p, lut: found.lut, film: found.film, maxDimension: side, imprint: false, renderer: editing.renderer)
    }

    /** The mean colour of the shot under [layer]'s mask, 0...1; nil where the mask covers nothing. */
    func colour(under layer: MaskLayer) async -> SIMD3<Double>? {
        guard let photo else { return nil }
        if tintKey != photo.key {
            guard let image = await whole(photo, side: 96), let pixels = Pixels(image) else { return nil }
            tintKey = photo.key
            tintPixels = pixels
        }
        guard let pixels = tintPixels else { return nil }
        let math = MaskMath(width: Double(photo.copy.preview.fullWidth), height: Double(photo.copy.preview.fullHeight))
        return pixels.mean { math.weight(layer, at: SIMD2($0 * math.width, $1 * math.height)) }
    }

    /** Where the photo's places are on the screen now. */
    var retouchPlace: RetouchPlace? {
        guard let photo else { return nil }
        return RetouchPlace(lens: photo.copy.lensFor(onScreen), view: viewSize, density: UIScreen.main.scale, center: zoomCenter, zoom: zoomScale)
    }

    /** Another layer or part of it is on screen: the red over the photo, and what the brush needs. */
    func layersChanged() {
        guard let photo else { return }
        photo.copy.rasters.onReady = { [weak self] in
            // The same params, now with what is painted.
            self?.drawn = nil
            self?.redraw()
        }
        photo.copy.rasters.paint(layers.paints ? layers.layer : nil)
        drawn = nil
        redraw()
    }

    /** Where the photo's image is in the view. */
    var maskPlace: MaskPlace? {
        photo.flatMap { MaskPlace(lens: $0.copy.lensFor(params), view: viewSize, center: zoomCenter, scale: zoomScale) }
    }

    private static func lookId(_ p: DevelopParams) -> String { p.film.map { "film:" + $0 } ?? p.lut ?? "" }

    private func loadLook(_ p: DevelopParams) {
        lookTask?.cancel()
        let of = key
        lookTask = Task {
            guard let found = try? await editing.looks(for: p), !Task.isCancelled, of == key, let photo, !closed else { return }
            // The photo's own stays, for looking at it as shot.
            if loaded.count > 4 { loaded = loaded.filter { $0.key == Self.lookId(photo.shot) } }
            loaded[Self.lookId(p)] = found
            redraw()
            refreshHistogram()
        }
    }

    /** The photo with the film of a card and nothing else changed, [side] pixels long. */
    func look(_ c: LookCard, of photo: EditablePhoto, side: Int) async throws -> CGImage {
        let p = await Task.detached(priority: .userInitiated) { photo.looks.base(c.pick?.text) }.value
        let found = try await editing.passingLooks(for: p)
        return try await photo.copy.image(p, lut: found.lut, film: found.film, maxDimension: side, imprint: false, renderer: editing.renderer)
    }

    func compare(_ on: Bool) {
        guard photo != nil, comparing != on else { return }
        if on { closeHint() }
        comparing = on
        redraw()
    }

    func closePartsTip() {
        guard partsTip else { return }
        UserDefaults.standard.set(true, forKey: Self.partsTipKey)
        withAnimation(.easeOut(duration: 0.2)) { partsTip = false }
    }

    func closeHint() {
        guard compareHint else { return }
        UserDefaults.standard.set(true, forKey: Self.hintKey)
        withAnimation(.easeOut(duration: 0.2)) { compareHint = false }
    }

    /** The photo developed with [p], small: what the graphs' histogram is made of. */
    func small(_ p: DevelopParams) async -> CGImage? {
        guard let photo else { return nil }
        guard let found = try? await editing.passingLooks(for: p) else { return nil }
        let with = retouch.drawing(p, photo)
        return try? await with.copy.image(p, lut: found.lut, film: found.film, faces: with.faces, maxDimension: 512, imprint: false, renderer: editing.renderer)
    }

    /** After a pause: the levels don't have to follow every step of a drag. */
    private func refreshHistogram() {
        tone.refresh()
        color.refresh()
        histogramTask?.cancel()
        histogramTask = Task {
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, histogramShown else { return }
            let image = await small(params)
            guard !Task.isCancelled, let image else { return }
            // Its dots and the marks go by the same white and black: the look's.
            let levels = await lookLevels()
            guard !Task.isCancelled else { return }
            clipLevels = levels
            histogram = Histogram(image: image, levels: levels ?? .file)
        }
    }

    func toggleHistogram() {
        histogramShown.toggle()
        clipping = false
        if histogramShown { refreshHistogram() }
    }

    /** The histogram, there to be tapped, came with the levels. */
    func toggleClipping() { clipping.toggle() }

    private func lookLevels() async -> ClipLevels? {
        guard let photo, let found = try? await editing.looks(for: params) else { return nil }
        return await ClipLevels.of(params, asShot: photo.copy.defaults, lut: found.lut, film: found.film, renderer: clipRenderer)
    }

    // MARK: - Zoom

    /** The size of the whole photo shown in [room]; zoomed in, it fills the room. */
    func fitSize(in room: CGSize) -> CGSize {
        guard let photo, zoomCenter == nil else { return room }
        let lens = photo.copy.lensFor(onScreen)
        return Self.fit(CGSize(width: lens.outputWidth, height: lens.outputHeight), in: room)
    }

    static func fit(_ size: CGSize, in room: CGSize) -> CGSize {
        guard room.width > 0, room.height > 0, size.width > 0, size.height > 0 else { return room }
        let scale = min(room.width / size.width, room.height / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func setViewSize(_ width: Int, _ height: Int) {
        guard viewSize != (width, height) else { return }
        viewSize = (width, height)
        full?.setViewSize(width, height)
        if let c = zoomCenter { setZoom(c, scale: zoomScale) }
    }

    /** Double tap: 100% at the tapped point (pixels), or back to the whole photo. */
    func toggleZoom(_ x: Float, _ y: Float) {
        guard let photo, tab != .crop else { return }
        if zoomCenter != nil { return setZoom(nil, scale: 1) }
        let lens = photo.copy.lensFor(onScreen)
        guard let p = ZoomMath.fitToImage(px: x, py: y, viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth,
                                          imgH: lens.outputHeight, frame: 0) else { return }
        setZoom(p, scale: 1)
    }

    /** A piece of the photo (fractions of the decoded picture) close up, with some room around it. */
    func zoom(to box: CGRect) {
        guard let photo, tab != .crop, viewSize.width > 0 else { return }
        let lens = photo.copy.lensFor(onScreen), w = Double(lens.width), h = Double(lens.height)
        let at = lens.output(Double(box.midX) * w, Double(box.midY) * h)
        let fit = ZoomMath.fitScale(viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, frame: 0)
        let side = max(Double(box.width) * w, Double(box.height) * h) * 1.7
        let scale = Float(Double(min(viewSize.width, viewSize.height)) / max(side, 1))
        // A large face fills the screen as it is: a little closer all the same. A small one isn't blown up into squares.
        setZoom((Float(at[0]), Float(at[1])), scale: max(min(scale, 2), fit * 1.25))
    }

    func wholePhoto() { if zoomCenter != nil { setZoom(nil, scale: 1) } }

    /** The place of the photo as it is cut (its pixels) at one of the view (pixels); outside the photo with [near] the closest, else nil. */
    private func spot(_ x: Float, _ y: Float, _ lens: LensTransform, near: Bool = false) -> (Float, Float)? {
        let w = Float(lens.outputWidth), h = Float(lens.outputHeight)
        let r = if let c = zoomCenter {
            ZoomMath.zoomedRect(cx: c.0, cy: c.1, viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, scale: zoomScale)
        } else {
            ZoomMath.fitRect(viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, frame: 0)
        }
        guard r[2] > 0, r[3] > 0 else { return nil }
        let fx = (x - r[0]) / r[2], fy = (y - r[1]) / r[3]
        guard near || ((0...1).contains(fx) && (0...1).contains(fy)) else { return nil }
        return (min(max(fx, 0), 1) * w, min(max(fy, 0), 1) * h)
    }

    /** The dropper: the tone at a place of the view (pixels). In Retouch, a face or a spot. */
    func pickTone(_ x: Float, _ y: Float) {
        guard let photo else { return }
        if retouch.active {
            let density = UIScreen.main.scale
            if let place = retouchPlace, let at = place.image(CGPoint(x: CGFloat(x) / density, y: CGFloat(y) / density)) { retouch.tapped(at, place) }
            return
        }
        let lens = photo.copy.lensFor(onScreen)
        guard let at = spot(x, y, lens) else { return }
        if color.picking {
            holdColor(x, y)
            letGoOfColor()
        } else if pickingWhite {
            holdDropper(x, y)
            letGoOfDropper()
        } else {
            tone.pickTone(x: at.0 / Float(lens.outputWidth), y: at.1 / Float(lens.outputHeight))
        }
    }

    /** The white balance's dropper, from More: what it stands on becomes grey, and its light the photo's white. */
    @Published private(set) var pickingWhite = false {
        didSet {
            guard pickingWhite != oldValue else { return }
            if !pickingWhite { loupe = nil }
            // Meanwhile the row has the two values it sets; then the one it was opened from, where Tint is its neighbour.
            dial = pickingWhite ? EditDial.white(raw: raw)[0] : .tint
        }
    }
    /** Under the finger that holds the dropper. */
    @Published private(set) var loupe: LoupeSpot?
    private var foundWhite: WhitePicker.Pick?

    func toggleWhitePicker() { if photo != nil, !dragging { pickingWhite.toggle() } }
    /** A layer was picked: the dropper is the whole photo's, and a tap is the layer's now. */
    func endWhitePicker() { if pickingWhite { pickingWhite = false } }

    /** The finger is down, or has moved: the photo gets the white of the place under it, or the one it had where there is none. */
    func holdDropper(_ x: Float, _ y: Float) {
        guard pickingWhite, let photo, canTurn, let base else { return }
        if loupe == nil { beginDrag() }
        guard let start = before else { return loupe = nil }
        let lens = photo.copy.lensFor(params)
        guard let at = spot(x, y, lens, near: true) else { return }
        let fit = ZoomMath.fitScale(viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, frame: 0)
        let place = LoupeSpot(finger: (x, y), at: at, photo: (lens.outputWidth, lens.outputHeight), scale: max(fit * 4, zoomCenter == nil ? 0 : zoomScale * 1.5))
        loupe = place
        let preview = photo.copy.preview, own = photo.copy.defaults
        foundWhite = WhitePicker.area(base: preview, imageWidth: preview.fullWidth, imageHeight: preview.fullHeight, lens: lens,
                                      rect: place.sample, asShotKelvin: own.temperature, asShotTint: own.tint)
        var p = start
        if case let .white(kelvin, tint) = foundWhite {
            p.temperature = kelvin
            // Never past the end of the ruler that shows it.
            let d: EditDial = raw ? .temperature : .warmth
            d.set(d.value(p, from: base), on: &p, from: base, stepped: false)
            p.tint = min(max(tint, EditDial.tint.limits.lowerBound), EditDial.tint.limits.upperBound)
        }
        guard p != params else { return }
        params = p
        redraw()
    }

    /** The finger is up: what it stood on is the white. [take] false: as if the photo was never touched (a second finger came to zoom). */
    func letGoOfDropper(take: Bool = true) {
        guard loupe != nil else { return }
        loupe = nil
        if !take, let before, before != params {
            params = before
            redraw()
        }
        endDrag()
        guard take else { return }
        if case .white = foundWhite {
            pickingWhite = false
        } else {
            // Stays on for another try.
            notices.post(Notice(tr(foundWhite == .clipped ? "Too bright, try another spot" : "Tap something grey or white"), key: "white"))
        }
    }

    /** Where that finger came down, pixels of the view. */
    private var colorFrom: (Float, Float) = (0, 0)

    /** The finger of the colour's dropper, or on the colour's ring, is down or has moved. */
    func holdColor(_ x: Float, _ y: Float) {
        guard color.isOpen, let photo, canTurn, !dragging else { return }
        let lens = photo.copy.lensFor(params)
        guard let at = spot(x, y, lens, near: true) else { return }
        if loupe == nil {
            color.began(ring: !color.picking)
            colorFrom = (x, y)
        }
        let fit = ZoomMath.fitScale(viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, frame: 0)
        loupe = LoupeSpot(finger: (x, y), at: at, photo: (lens.outputWidth, lens.outputHeight), scale: max(fit * 4, zoomCenter == nil ? 0 : zoomScale * 1.5))
        color.moved(to: SIMD2(at.0 / Float(lens.outputWidth), at.1 / Float(lens.outputHeight)))
    }

    /** The finger is up: the colour under it is taken. [take] false: a second finger came to zoom, nothing was picked. */
    func letGoOfColor(take: Bool = true) {
        guard let held = loupe, color.isOpen else { return }
        loupe = nil
        // A finger that only rested on the ring, beside its middle, isn't meant to move it.
        let way = hypot(held.finger.0 - colorFrom.0, held.finger.1 - colorFrom.1)
        let rested = color.repicking && way < 8 * Float(UIScreen.main.scale)
        guard take, !rested, let photo else { return color.cancelled() }
        let cut = SIMD2(held.at.0 / Float(held.photo.width), held.at.1 / Float(held.photo.height))
        color.take(at: cut, place: ColorPick.place(of: cut, photo.copy.lensFor(params)))
    }

    /** Where the ring of the colour in hand stands on the photo's view, points; nil when there is none to see. */
    var colorRing: CGPoint? {
        guard color.showsRing, let c = color.selected, let x = c.x, let y = c.y, let photo, let place = retouchPlace,
              ColorPick.onPicture(of: SIMD2(x, y), photo.copy.lensFor(onScreen)) != nil else { return nil }
        return place.screen(SIMD2(x, y))
    }

    func pinch(_ x: Float, _ y: Float, factor: Float) {
        guard let photo, viewSize.width > 0, tab != .crop else { return }
        let lens = photo.copy.lensFor(onScreen)
        guard let to = ZoomMath.pinched(zoomCenter, scale: zoomScale, viewX: x, viewY: y, factor: factor, viewW: viewSize.width,
                                        viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight) else { return }
        let fit = ZoomMath.fitScale(viewW: viewSize.width, viewH: viewSize.height, imgW: lens.outputWidth, imgH: lens.outputHeight, frame: 0)
        // Nothing to reach outside the photo here: never smaller than the whole of it.
        setZoom(to.scale < fit ? nil : to.center, scale: to.scale)
    }

    func pan(_ dx: Float, _ dy: Float) {
        guard let c = zoomCenter else { return }
        setZoom((c.0 - dx / zoomScale, c.1 - dy / zoomScale), scale: zoomScale)
    }

    private func setZoom(_ center: (Float, Float)?, scale: Float) {
        guard let photo, let center else {
            let was = zoomCenter != nil
            zoomCenter = nil
            zoomScale = 1
            dropFull()
            if was, stage == .ready { prepare() }
            return
        }
        let lens = photo.copy.lensFor(onScreen)
        zoomScale = scale
        zoomCenter = ZoomMath.clampCenter(cx: center.0, cy: center.1, viewW: viewSize.width, viewH: viewSize.height,
                                          imgW: lens.outputWidth, imgH: lens.outputHeight, scale: scale)
        let preview = photo.copy.preview
        if ZoomMath.previewSuffices(scale, previewWidth: preview.width, fullWidth: preview.fullWidth) { return }
        if let full { full.setZoom(zoomCenter, scale: scale) } else { loadFull(photo) }
    }

    /** The zoomed view is there at once from the preview; this brings the real pixels. */
    private func loadFull(_ photo: EditablePhoto) {
        guard fullTask == nil, !fullFailed else { return }
        fullRun += 1
        let run = fullRun, item = item, raw = raw
        nearTask?.cancel()
        fullTask = Task {
            let place = await editing.fullPhotos.enter()
            guard run == fullRun, !closed else { return place.leave() }
            fullPlace = place
            let file: URL, folder: URL
            do { (file, folder) = try await editing.file(item, raw: raw) } catch {
                place.leave()
                if run == fullRun {
                    fullTask = nil
                    fullFailed = true
                    if error as? OriginalError == .offline { notices.post(Notice(OriginalError.offlineText, key: "offline")) }
                }
                return
            }
            // Zoomed out while Photos was still handing the file over: not decoded for nothing.
            let session = run == fullRun ? try? await editing.session(file, photo, params: params, faces: retouch.made(for: params)?.faces) : nil
            guard run == fullRun, !closed, let session else {
                session?.close()
                try? FileManager.default.removeItem(at: folder)
                place.leave()
                if run == fullRun {
                    fullTask = nil
                    // Not when it was only closed meanwhile: then nothing failed.
                    if session == nil, !closed { fullFailed = true }
                }
                return
            }
            full = session
            fullSpots = HealSpots.key(params.healSpots)
            #if DEBUG
            EditorStats.note("full size open")
            #endif
            fullFolder = folder
            detailTask = fullTask
            fullTask = nil
            session.setViewSize(viewSize.width, viewSize.height)
            session.setZoom(zoomCenter, scale: zoomScale)
            for await tile in session.$detail.values {
                guard run == fullRun else { break }
                detail = tile
            }
        }
    }

    private func dropFull() {
        fullRun += 1
        fullTask?.cancel()
        fullTask = nil
        detailTask?.cancel()
        detailTask = nil
        fullFailed = false
        if let full {
            full.close()
            // One still being opened leaves by itself, once it is closed.
            fullPlace?.leave()
        }
        full = nil
        fullPlace = nil
        detail = nil
        if let fullFolder { try? FileManager.default.removeItem(at: fullFolder) }
        fullFolder = nil
    }

    // MARK: - Export

    /** Before the photo is exported: what a finger changes is saved, and the full-size photo of the 100% view is let go. */
    func readyToExport() -> PhotoExporter.Photo? {
        guard photo != nil else { return nil }
        endDrag()
        if zoomCenter != nil { setZoom(nil, scale: 1) }
        nearTask?.cancel()
        return PhotoExporter.Photo(item: item, raw: raw)
    }
}
