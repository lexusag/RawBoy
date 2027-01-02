import RawBoyEngine
import SwiftUI
import UIKit

/**
 * The Retouch tab of the open photo: which face is picked, what a finger does to it, and the healed spots. The values are the
 * photo's params (faces, healSpots) and stay with PhotoEditorModel, as ToneEditor's do. Also keeps what the photo is drawn with
 * (PhotoRetouch.Ready), which a photo with saved retouch needs without the tab. Faces are looked for only when either needs them.
 */
@MainActor
final class RetouchEditor: ObservableObject {
    weak var owner: PhotoEditorModel?

    enum Search { case none, looking, done, failed }

    @Published private(set) var section: RetouchSection = .skin
    /** The part Heal took the place of because the photo has no face. */
    private var sectionBefore: RetouchSection?
    @Published private var dials: [RetouchSection: RetouchDial] = [:]
    @Published private(set) var search = Search.none
    @Published private(set) var faces: [FaceRecord] = []
    /** The face whose values are on the ruler; nil: all. */
    @Published private(set) var face: Int?
    /** The next tap on the photo marks a face that wasn't found. */
    @Published private(set) var adding = false
    @Published private(set) var thumbs: [Int: UIImage] = [:]
    @Published private var showsPreparing = false

    /** The skin the retouch works on is tinted, and the face outlined. */
    @Published private(set) var showsArea = false
    @Published private(set) var areas: [Int: FaceArea] = [:]

    @Published private(set) var spot: String?
    @Published private(set) var mode: HealMode = .heal
    /** What the next spot gets. */
    @Published private var brush: [RetouchDial: Float] = [.size: RetouchEditor.sessionSize]
    /** The brush size last chosen, for as long as the app runs. */
    private static var sessionSize = RetouchDial.size.home
    /** The stroke under the finger, in fractions of the image. */
    @Published private(set) var stroke: [SIMD2<Float>] = []

    private var work: PhotoRetouch?
    private var roster = FaceRoster()
    /** Counts photos: what comes back from the work on another one is dropped. */
    private var run = 0
    /// A stroke just drawn is still getting its source: the photo is not left until it is on it, or it would be lost.
    private(set) var placing = false
    private var ready: (faces: FaceRetouch, spots: [HealSpot], with: PhotoRetouch.Ready)?
    private var wanted: DevelopParams?
    private var making: Task<Void, Never>?
    private var finding: Task<Void, Never>?
    private var preparing: Task<Void, Never>?
    private var holding = false

    var active: Bool { owner?.tab == .retouch }
    var healing: Bool { active && section == .heal }
    var dial: RetouchDial { dials[section] ?? section.dials[0] }
    /** The values can be turned. */
    var canTurn: Bool { owner?.photo != nil && owner?.canTurn == true && (section == .heal || !faces.isEmpty) }
    var noFaces: Bool { active && section != .heal && faces.isEmpty && !adding && (search == .done || search == .failed) }

    // MARK: - The photo

    /** The tab is open on this photo: now its faces are looked for. */
    func opened() {
        look()
        healIfNobody()
    }

    /** Without a face the tab has Heal alone to offer. A tap on the other parts still opens them: a face may have been missed. */
    private func healIfNobody() {
        guard active, section != .heal, search == .done, faces.isEmpty else { return }
        sectionBefore = section
        // Not animated: opened with the tab, an animation of its own draws the tab before this is set, and its new views miss it.
        section = .heal
    }

    private func look() {
        guard active, let photo = owner?.photo else { return }
        if !holding {
            holding = true
            PhotoRetouch.holdModels()
        }
        guard section != .heal else { return }
        find(photo)
        prepare()
    }

    /** The faces' skin is learned while the user looks at the tab, so that the first value shows at once. */
    private func prepare() {
        guard active, section != .heal, preparing == nil, !faces.isEmpty, let photo = owner?.photo else { return }
        let work = worker(photo), run = run
        let order = faces.sorted { a, b in
            if (a.id == face) != (b.id == face) { return a.id == face }
            return a.place.box.width * a.place.box.height > b.place.box.width * b.place.box.height
        }
        preparing = Task {
            // Known faces take no time, and need no words.
            let words = Task {
                try await Task.sleep(nanoseconds: 300_000_000)
                guard preparing?.isCancelled == false else { return }
                withAnimation(.easeOut(duration: 0.2)) { showsPreparing = true }
            }
            try? await work.prepare(order)
            words.cancel()
            guard run == self.run, !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { showsPreparing = false }
            preparing = nil
        }
    }

    private func stopPreparing() {
        preparing?.cancel()
        preparing = nil
        showsPreparing = false
    }

    /** Another tab: the models go, what was found stays with the photo. */
    func left() {
        adding = false
        showsArea = false
        stroke = []
        stopPreparing()
        guard holding else { return }
        holding = false
        PhotoRetouch.releaseModels()
    }

    /** Another photo, or none. */
    func drop() {
        left()
        run += 1
        making?.cancel()
        finding?.cancel()
        making = nil
        finding = nil
        work = nil
        stroke = []
        wanted = nil
        ready = nil
        roster = FaceRoster()
        faces = []
        thumbs = [:]
        areas = [:]
        face = nil
        spot = nil
        search = .none
        // The next photo may have a face.
        if let was = sectionBefore { section = was }
        sectionBefore = nil
    }

    /** Little memory: what was learned of the faces is learned again when it is needed. */
    func memoryLow() {
        if let work { Task { await work.forget() } }
    }

    /** What the finger can do now; nil: nothing to say. */
    var message: String? {
        guard active, section != .heal else { return nil }
        return search == .looking ? tr("Looking for faces…") : adding ? tr("Tap the face that was missed") : showsPreparing ? tr("Getting the face ready…") : nil
    }

    private func worker(_ photo: EditablePhoto) -> PhotoRetouch {
        if let work { return work }
        roster = owner?.params.faces.roster ?? FaceRoster()
        let made = PhotoRetouch(photo.copy, roster: roster)
        work = made
        return made
    }

    private func find(_ photo: EditablePhoto) {
        guard search == .none || search == .failed else { return }
        search = .looking
        let work = worker(photo), run = run
        finding = Task {
            let found = try? await work.find()
            guard run == self.run else { return }
            finding = nil
            guard let found else { return search = .failed }
            took(found.faces, found.roster)
            withAnimation(.easeOut(duration: 0.2)) { search = .done }
            healIfNobody()
            if faces.count == 1 { face = faces[0].id }
        }
    }

    /** For a local edit around it: the faces are looked for without the tab. */
    func largestFace() async -> FacePlace? {
        guard let photo = owner?.photo else { return nil }
        if faces.isEmpty {
            PhotoRetouch.holdModels()
            defer { PhotoRetouch.releaseModels() }
            find(photo)
            await finding?.value
        }
        return faces.map(\.place).max { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }

    func toggleArea() {
        showsArea.toggle()
        findAreas()
    }

    /** One after the other, as they are made. */
    private func findAreas() {
        guard showsArea, let photo = owner?.photo else { return }
        let work = worker(photo), run = run
        Task {
            for f in faces where areas[f.id] == nil {
                let masks = try? await work.masks(f.id)
                guard run == self.run, showsArea else { return }
                if let masks { areas[f.id] = FaceArea(masks) }
            }
        }
    }

    private func took(_ found: [FaceRecord], _ now: FaceRoster) {
        // A new face takes its skin from its neighbours'.
        if found.count != faces.count { areas = [:] }
        faces = found
        roster = now
        findAreas()
        stopPreparing()
        prepare()
        guard let photo = owner?.photo, !found.isEmpty else { return }
        let run = run
        Task {
            // The whole picture, uncut: where the faces' places are.
            guard let image = await owner?.whole(photo, side: 1600), run == self.run else { return }
            thumbs = Dictionary(uniqueKeysWithValues: found.compactMap { f in
                Self.thumb(f.place.box, image).map { (f.id, UIImage(cgImage: $0)) }
            })
        }
    }

    private static func thumb(_ box: CGRect, _ image: CGImage) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let side = max(box.width * w, box.height * h) * 1.35
        let part = CGRect(x: box.midX * w - side / 2, y: box.midY * h - side * 0.55, width: side, height: side)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        // A copy: a cut would keep the whole picture.
        guard let cut = image.cropping(to: part), let c = CGContext(data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(cut, in: CGRect(x: 0, y: 0, width: 96, height: 96))
        return c.makeImage()
    }

    // MARK: - What the photo is drawn with

    /** For [p]: its own once that is made, until then what there was last. */
    func drawing(_ p: DevelopParams, _ photo: EditablePhoto) -> (copy: WorkingCopy, faces: RetouchMap?) {
        guard PhotoRetouch.needed(p), let ready else { return (photo.copy, nil) }
        return (ready.with.copy, p.faces.isActive ? ready.with.faces : nil)
    }

    /** Only if it is of just these params: for what is saved. */
    func made(for p: DevelopParams) -> PhotoRetouch.Ready? {
        guard let ready, ready.faces == p.faces, HealSpots.key(ready.spots) == HealSpots.key(p.healSpots) else { return nil }
        return ready.with
    }

    /** The params on screen changed. One picture is made at a time, always of the newest. */
    func follow(_ p: DevelopParams) {
        guard PhotoRetouch.needed(p) || ready != nil, let photo = owner?.photo, made(for: p) == nil else {
            wanted = nil
            return
        }
        wanted = p
        guard making == nil else { return }
        let work = worker(photo), run = run
        // Without the tab open the models are needed for this alone.
        PhotoRetouch.holdModels()
        making = Task {
            defer { PhotoRetouch.releaseModels() }
            while let p = wanted {
                wanted = nil
                let done = try? await work.ready(p)
                guard run == self.run else { return }
                guard let done else { break }
                ready = (p.faces, p.healSpots, done)
                owner?.retouched(p)
            }
            if run == self.run { making = nil }
        }
    }

    // MARK: - Picking

    func show(_ s: RetouchSection) {
        guard s != section, owner?.dragging != true else { return }
        section = s
        sectionBefore = nil
        adding = false
        look()
    }

    func pick(_ d: RetouchDial) { if owner?.dragging != true { dials[section] = d } }

    func pick(face id: Int?) {
        guard owner?.dragging != true else { return }
        adding = false
        face = id
        prepare()
    }

    /** The one that is picked already is looked at closely, and with one more tap from afar again. */
    func tapped(face id: Int) {
        guard face == id, let f = faces.first(where: { $0.id == id }) else { return pick(face: id) }
        if owner?.zoomCenter == nil { owner?.zoom(to: f.place.box) } else { owner?.wholePhoto() }
    }

    func add() {
        guard owner?.dragging != true else { return }
        adding.toggle()
        if adding { owner?.wholePhoto() }
    }

    /** A tap on the photo, [at] in fractions of the image. */
    func tapped(_ at: SIMD2<Float>, _ place: RetouchPlace) {
        if section == .heal { return tapped(spotAt: at, place) }
        // Where none was found, the words under the photo ask for a tap.
        if adding || noFaces { return mark(at) }
        let hit = faces.filter { Self.frame($0.place).contains(CGPoint(x: CGFloat(at.x), y: CGFloat(at.y))) }
            .min { $0.place.box.width * $0.place.box.height < $1.place.box.width * $1.place.box.height }
        // Close up, a tap on the face is no wish to leave it.
        if let hit, owner?.zoomCenter == nil || hit.id != face { tapped(face: hit.id) }
    }

    /** The detector's box ends at the brows; the frame goes around the face. */
    static func frame(_ p: FacePlace) -> CGRect {
        let b = p.box
        return b.insetBy(dx: -b.width * 0.08, dy: -b.height * 0.08)
            .offsetBy(dx: b.width * 0.08 * CGFloat(p.up.x), dy: b.height * 0.08 * CGFloat(p.up.y))
    }

    private func mark(_ at: SIMD2<Float>) {
        guard let photo = owner?.photo else { return }
        adding = false
        let work = worker(photo), run = run
        withAnimation { search = .looking }
        finding = Task {
            let found = try? await work.add(at: CGPoint(x: CGFloat(at.x), y: CGFloat(at.y)))
            guard run == self.run else { return }
            finding = nil
            withAnimation { search = .done }
            guard let found, let id = found.face else {
                owner?.notices.post(Notice(tr("No face could be made out there"), key: "face"))
                return
            }
            took(found.faces, found.roster)
            face = id
        }
    }

    // MARK: - Values

    private var retouch: FaceRetouch { owner?.params.faces ?? .none }
    private var ids: [Int] { faces.map(\.id) }
    func hasOwn(_ id: Int) -> Bool { faces.count > 1 ? retouch.own[id] != nil : retouch[id].isActive }
    /** Whether a section has anything set, for the dot on its name. */
    func isEdited(_ s: RetouchSection) -> Bool {
        if s == .heal { return !(owner?.params.healSpots.isEmpty ?? true) }
        let set = s.dials.compactMap(\.face)
        return ([retouch.all] + retouch.own.values).contains { v in set.contains { v[$0] > 0 } }
    }

    /** nil: the faces differ. */
    func shown(_ d: RetouchDial) -> Float? {
        if let v = d.face { return retouch.shown(v, face: face, of: ids) }
        return selected.map(d.value) ?? brush[d] ?? d.home
    }

    /** Where the ruler stands; between faces that differ, in their middle. */
    func value(_ d: RetouchDial) -> Float {
        if let v = shown(d) { return v }
        guard let v = d.face, !faces.isEmpty else { return 0 }
        return (ids.reduce(0) { $0 + retouch[$1][v] } / Float(ids.count)).rounded()
    }

    private func with(_ d: RetouchDial, _ v: Float) -> DevelopParams? {
        guard let owner, owner.photo != nil else { return nil }
        var p = owner.params
        if let value = d.face {
            p.faces.set(value, v, face: face, roster: roster)
        } else if let i = p.healSpots.firstIndex(where: { $0.id == spot }) {
            let size = owner.photo?.copy.preview, long = Float(max(size?.width ?? 1, size?.height ?? 1))
            d.set(v, on: &p.healSpots[i], sides: SIMD2(Float(size?.width ?? 1), Float(size?.height ?? 1)) / long)
        }
        return p
    }

    /** A spot's value, for the next one; the size also for the next photo's editor. */
    private func keep(_ d: RetouchDial, _ v: Float) {
        brush[d] = v
        if d == .size { Self.sessionSize = v }
    }

    func drag(to v: Float) {
        if dial.face == nil { keep(dial, dial.snapped(v)) }
        if let p = with(dial, dial.snapped(v)) { owner?.change(p) }
    }

    func set(_ d: RetouchDial, to v: Float) {
        let v = d.snapped(v)
        if d.face == nil { keep(d, v) }
        if let p = with(d, v) { owner?.apply(p) }
    }

    func nudge(up: Bool) { set(dial, to: value(dial) + (up ? RetouchDial.nudge : -RetouchDial.nudge)) }

    func auto() {
        guard let owner, canTurn else { return }
        var p = owner.params
        for (v, to) in FaceRetouch.natural(section) { p.faces.set(v, to, face: face, roster: roster) }
        guard p != owner.params else { return owner.notices.post(Notice(tr("The retouch is already automatic"), key: "auto")) }
        if section == .skin { dials[.skin] = .amount }
        owner.apply(p)
    }

    // MARK: - Healing

    var spots: [HealSpot] { owner?.params.healSpots ?? [] }
    var selected: HealSpot? { spots.first { $0.id == spot } }

    func setMode(_ m: HealMode) {
        guard owner?.dragging != true else { return }
        mode = m
        change(selected: { $0.mode = m })
    }

    private func change(selected edit: (inout HealSpot) -> Void) {
        guard let owner, let i = spots.firstIndex(where: { $0.id == spot }) else { return }
        var p = owner.params
        edit(&p.healSpots[i])
        owner.apply(p)
    }

    func pick(spot id: String?) {
        spot = id
        if let s = selected { mode = s.mode == .clone ? .clone : .heal }
    }

    func delete() {
        guard let owner, let id = selected?.id, !owner.dragging else { return }
        var p = owner.params
        p.healSpots.removeAll { $0.id == id }
        owner.apply(p)
        spot = p.healSpots.last?.id
    }

    var brushSize: Float { brush[.size] ?? RetouchDial.size.home }

    func paint(_ points: [SIMD2<Float>]) { stroke = points }

    /** On a spot, or its middle if it is large: that one is picked. Elsewhere a new one, as large as the brush. */
    private func tapped(spotAt at: SIMD2<Float>, _ place: RetouchPlace) {
        let p = place.screen(at)
        func away(_ s: HealSpot) -> CGFloat {
            let q = place.screen(SIMD2(s.x, s.y))
            return hypot(p.x - q.x, p.y - q.y)
        }
        let near = spots.filter { away($0) < min(max(place.radius($0.radius, at: at), 12), RetouchTouches.reach) }.min { away($0) < away($1) }
        if let near, near.id != spot { return pick(spot: near.id) }
        if near != nil { return pick(spot: nil) }
        stroke = [at]
        endPaint()
    }

    /** The finger is up: the stroke, or a tap's one point, becomes a spot with its source. */
    func endPaint() {
        let points = stroke
        guard let first = points.first, let owner, let photo = owner.photo else { return stroke = [] }
        guard spots.count < HealSpots.maxSpots else {
            stroke = []
            return owner.notices.post(Notice(tr("A photo can have %s spots", "\(HealSpots.maxSpots)"), key: "heal"))
        }
        let new = HealSpot(x: first.x, y: first.y, radius: HealSpots.sizeRadius(brush[.size] ?? RetouchDial.size.home),
                           feather: brush[.feather] ?? RetouchDial.feather.home, opacity: brush[.opacity] ?? RetouchDial.opacity.home,
                           mode: mode, path: points.dropFirst().prefix(HealSpots.maxPoints - 1).flatMap { [$0.x, $0.y] })
        let work = worker(photo), run = run, over = spots
        placing = true
        Task {
            let done = await work.sourced(new, over: over)
            placing = false
            guard run == self.run else { return }
            stroke = []
            var p = owner.params
            p.healSpots.append(done)
            owner.apply(p)
            spot = done.id
        }
    }

    /** The selected spot's source under the finger; a step of the drag that is going on. */
    func source(to at: SIMD2<Float>) {
        guard let owner, let i = spots.firstIndex(where: { $0.id == spot }) else { return }
        var p = owner.params
        p.healSpots[i].source = [min(max(at.x, 0), 1), min(max(at.y, 0), 1)]
        owner.change(p)
    }
}
