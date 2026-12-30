import RawBoyEngine
import SwiftUI
import UIKit

/**
 * The local edits: what is being edited (the whole photo or a part of it), a mask under the fingers, the brush, the panels, and moving all the masks at
 * once. The layers themselves are the photo's params (DevelopParams.masks), which stay with PhotoEditorModel; the newest is last.
 */
@MainActor
final class LayerEditor: ObservableObject {
    /** What has risen over the controls. Presets stay above the ruler. */
    enum Panel {
        case list, add, presets
        var aboveRuler: Bool { self == .presets }
    }

    /** What the controls change. */
    enum Target: Equatable {
        /** The base layer: always there, however many lie over it. */
        case photo
        case layer(String)
    }

    weak var owner: PhotoEditorModel?

    @Published private(set) var target = Target.photo
    @Published private(set) var panel: Panel?
    /** The switch in the row: the part's mask is open, not its values. */
    @Published private(set) var maskPart = false
    /** The mask of a part just picked shows for a moment: a painted one has no handles to be seen by. */
    @Published private var flashing = false
    private var flash: Task<Void, Never>?
    /** The mask is tinted blue: on something red or orange, red wouldn't show. */
    private(set) var tintsBlue = false
    /** A radial, a gradient or the whole photo is being painted on. */
    @Published private(set) var brushing = false
    @Published private(set) var tip = BrushTip()
    @Published private var maskDial = MaskDial.feather
    @Published private var layerDial = LayerDial.exposure
    @Published private(set) var movingAll = false
    /** How many layers a paste just brought: the card that offers to move them. */
    @Published private(set) var pasted: Int?
    /** Pasted with something painted, and not looked at yet: paint rarely fits another photo. */
    @Published private(set) var unchecked: Set<String> = []
    /** What a finger holds; the canvas shows it alone. */
    @Published private(set) var held: MaskGrip?
    /** The brush on the screen, in the view's pixels. */
    @Published private(set) var brushAt: SIMD2<Double>?

    /** The masks as they were when Move all masks began. */
    private var before: [MaskLayer] = []

    var layers: [MaskLayer] { owner?.params.masks ?? [] }
    private var index: Int? { if case let .layer(id) = target { layers.firstIndex { $0.id == id } } else { nil } }
    /** The layer being edited; nil: the whole photo. Undo may take it away and bring it back. */
    var layer: MaskLayer? { index.map { layers[$0] } }
    /** Nothing but the whole photo's own values is being changed. */
    var onPhoto: Bool { layer == nil }
    var isFull: Bool { layers.count >= Masks.maxLayers }

    /** The part is in hand, whichever side of the switch is open: its handles are on the photo. */
    var hasHandles: Bool { layer != nil && owner?.tab == .adjust && owner?.tone.active == false && owner?.color.isOpen != true && panel == nil && !paints }
    /** The other parts are marked on the photo: in the list, and while one of them is in hand. */
    var showsPins: Bool {
        !movingAll && !paints && held == nil && owner?.comparing != true && owner?.dragging != true && owner?.color.isOpen != true
            && (panel == .list || layer != nil && panel == nil && owner?.tone.active == false)
    }
    /** The mask's values are open. */
    var onMask: Bool { layer != nil && maskPart && owner?.tab == .adjust && panel == nil }
    var paints: Bool { onMask && (brushing || layer.map { LayerKind($0) == .brush } == true) }
    /** Fingers on the photo belong to the masks. */
    var takesFingers: Bool { (hasHandles || paints || movingAll) && owner?.photo != nil }

    /** A layer, the panel or all the masks have the editor: nothing is offered for the photo as a whole. */
    var busy: Bool { !onPhoto || panel != nil || movingAll }

    /** The layer whose mask is tinted on the photo: while a finger is on it, and for a moment when it was picked. */
    var shownMask: String? {
        guard !movingAll, owner?.comparing != true, owner?.tab == .adjust, let layer else { return nil }
        // Paint that changes nothing yet would be invisible.
        return flashing || held != nil || paints && layer.adjust.isZero ? layer.id : nil
    }

    private func showForAMoment() {
        flash?.cancel()
        flash = Task {
            await findTint()
            guard !Task.isCancelled else { return }
            flashing = true
            changed()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            stopFlash()
        }
    }

    func stopFlash() {
        flash?.cancel()
        guard flashing else { return }
        flashing = false
        changed()
    }

    /** By what is under the mask now. */
    private func findTint() async {
        guard let layer, let mean = await owner?.colour(under: layer), !Task.isCancelled else { return }
        tintsBlue = MaskTint.isWarm(mean)
    }

    // MARK: - Choosing

    static let rise = Animation.spring(response: 0.32, dampingFraction: 0.86)

    func tapButton() {
        guard owner?.photo != nil, owner?.dragging != true else { return }
        owner?.closePartsTip()
        if movingAll { doneMoving() }
        // With nothing to choose from yet it asks at once what to change.
        open(panel == nil || panel?.aboveRuler == true ? layers.isEmpty ? .add : .list : nil)
    }

    func open(_ panel: Panel?) {
        guard panel != self.panel else { return }
        // A panel takes the photo: the colours' chips and dropper mustn't stay on it.
        if panel != nil { owner?.color.close() }
        withAnimation(Self.rise) { self.panel = panel }
        changed()
    }

    /** The values of a part, or its mask. */
    func edit(_ id: String, mask: Bool = false) {
        guard turn(to: .layer(id)) else { return }
        unchecked.remove(id)
        showForAMoment()
        maskPart = mask
        if let layer, !maskDials.contains(maskDial) { maskDial = MaskDial.of(layer, brushing: false)[0] }
        changed()
    }

    /** Back to the whole photo. */
    func leave() { _ = turn(to: .photo) }

    private func turn(to: Target) -> Bool {
        guard let owner, !owner.dragging else { return false }
        // What only the whole photo has can't stay open under a part.
        if to != .photo { owner.pick(.adjust) }
        if to != target {
            owner.tone.show(.basic)
            owner.color.close()
        }
        if to != .photo { owner.endWhitePicker() }
        target = to
        pasted = nil
        brushing = false
        maskPart = false
        stopFlash()
        open(nil)
        changed()
        owner.tone.turned()
        owner.sectionChanged()
        return true
    }

    /** The user's presets, which belong to the whole photo. */
    func openPresets() {
        guard let owner, owner.photo != nil, turn(to: .photo) else { return }
        owner.color.close()
        // They go on the photo from Adjust too; the other tabs have no ruler for them.
        if owner.tab == .adjust { owner.tone.show(.basic) } else { owner.pick(.look) }
        open(.presets)
    }

    /** Into the mask of the layer, or back to its values. */
    func show(mask: Bool) {
        guard owner?.dragging != true, mask != maskPart else { return }
        if mask { owner?.color.close() }
        maskPart = mask
        brushing = false
        if mask, let layer { maskDial = MaskDial.of(layer, brushing: false)[0] }
        owner?.tone.turned()
        changed()
    }

    func brush(_ on: Bool) {
        brushing = on
        tip.erase = false
        if let layer { maskDial = MaskDial.of(layer, brushing: on)[0] }
        changed()
    }

    func set(erase: Bool) { tip.erase = erase }
    func toggleAuto() { tip.auto.toggle() }

    /** What is on screen changed, not the photo. */
    private func changed() { owner?.layersChanged() }

    // MARK: - Layers

    private func apply(_ change: (inout [MaskLayer]) -> Void) {
        guard let owner, owner.photo != nil else { return }
        var p = owner.params
        change(&p.masks)
        owner.apply(p)
    }

    private func apply(_ id: String, _ change: (inout MaskLayer) -> Void) {
        apply { all in if let i = all.firstIndex(where: { $0.id == id }) { change(&all[i]) } }
    }

    /** "Spot", then "Spot 2": two of one kind are told apart. */
    private func name(_ wanted: String) -> String {
        let taken = Set(layers.map(\.name))
        return ([wanted] + (2...99).map { "\(wanted) \($0)" }).first { !taken.contains($0) } ?? wanted
    }

    func add(_ way: LayerWay) {
        guard let owner, let place = owner.maskPlace else { return }
        guard !isFull else { return sayFull() }
        add(place.new(way, name: name(tr(way.name))))
    }

    private func add(_ new: MaskLayer) {
        apply { $0.append(new) }
        // There is nothing to change of a brush's part before it is painted.
        edit(new.id, mask: LayerKind(new) == .brush)
    }

    /** A soft circle around the face the photo has, the largest if there are more. */
    func addFace() {
        guard let owner, let photo = owner.photo, !findingFace else { return }
        guard !isFull else { return sayFull() }
        findingFace = true
        Task {
            let found = await owner.retouch.largestFace()
            findingFace = false
            guard owner.photo?.key == photo.key, panel == .add else { return }
            guard let found, let math else {
                owner.notices.post(Notice(tr("No faces found"), key: "face"))
                return
            }
            add(math.around(found.box, up: SIMD2(Double(found.up.x), Double(found.up.y)), name: name(tr("Face"))))
        }
    }
    @Published private(set) var findingFace = false

    private func sayFull() {
        owner?.notices.post(Notice(tr("A photo can have %s local edits", "\(Masks.maxLayers)"), key: "layers"))
    }

    func toggle(_ id: String) { apply(id) { $0.enabled.toggle() } }
    func invert(_ id: String) { apply(id) { $0.invert.toggle() } }
    func resetAdjustments(_ id: String) { apply(id) { $0.adjust = LayerAdjust() } }

    func rename(_ id: String, _ to: String) {
        let to = String(to.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        if !to.isEmpty { apply(id) { $0.name = to } }
    }

    func duplicate(_ id: String) {
        guard !isFull else { return sayFull() }
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        var new = layers[i]
        new.id = Masks.newId()
        new.name = name(new.name)
        apply { $0.insert(new, at: i + 1) }
    }

    func delete(_ id: String) {
        if target == .layer(id) {
            // The list stays: there may be more to do in it.
            target = .photo
            maskPart = false
            brushing = false
            owner?.tone.turned()
            owner?.color.close()
        }
        apply { $0.removeAll { $0.id == id } }
    }

    /** By the panel's order, the newest on top. */
    func reorder(_ from: IndexSet, _ to: Int) {
        apply { all in
            var shown = Array(all.reversed())
            shown.move(fromOffsets: from, toOffset: to)
            all = shown.reversed()
        }
    }

    // MARK: - Values

    var maskDials: [MaskDial] { layer.map { MaskDial.of($0, brushing: brushing) } ?? [] }
    var dials: [LayerDial] { LayerDial.allCases.filter { $0 != .saturation || owner?.isMono != true } }

    /** The value on the ruler: of the mask or the brush while its mask is open, else an adjustment. */
    enum Dial: Hashable {
        case mask(MaskDial)
        case adjust(LayerDial)

        var scale: any RulerScale {
            switch self {
            case let .mask(d): d
            case let .adjust(d): d
            }
        }
        var id: String {
            switch self {
            case let .mask(d): "mask.\(d.rawValue)"
            case let .adjust(d): "layer.\(d.rawValue)"
            }
        }
        var title: String {
            switch self {
            case let .mask(d): d.title
            case let .adjust(d): d.title
            }
        }
        func text(_ v: Float) -> String {
            switch self {
            case let .mask(d): d.text(v)
            case let .adjust(d): d.text(v)
            }
        }
    }

    var shownDials: [Dial] { onMask ? maskDials.map(Dial.mask) : dials.map(Dial.adjust) }

    var dial: Dial {
        if onMask { return .mask(maskDials.contains(maskDial) ? maskDial : maskDials.first ?? .strength) }
        return .adjust(dials.contains(layerDial) ? layerDial : dials[0])
    }

    func pick(_ d: Dial) {
        guard owner?.dragging != true else { return }
        switch d {
        case let .mask(m): maskDial = m
        case let .adjust(a): layerDial = a
        }
    }

    private var math: MaskMath? {
        owner?.photo.map { MaskMath(width: Double($0.copy.preview.fullWidth), height: Double($0.copy.preview.fullHeight)) }
    }

    private static func isTip(_ d: MaskDial) -> Bool { d == .size || d == .edge || d == .flow }

    func value(_ d: Dial) -> Float {
        guard let layer, let math else { return 0 }
        switch d {
        case let .mask(m): return Self.isTip(m) ? tip[m] : m.value(layer, math)
        case let .adjust(a): return layer.adjust[keyPath: a.path]
        }
    }

    func home(_ d: Dial) -> Float { if case let .mask(m) = d { m.home } else { 0 } }
    func range(_ d: Dial) -> ClosedRange<Float> {
        switch d {
        case let .mask(m): m.range
        case let .adjust(a): a.range
        }
    }

    /** The photo with the layer changed. */
    private func with(_ change: (inout MaskLayer) -> Void) -> DevelopParams? {
        guard let owner, owner.photo != nil, let index else { return nil }
        var p = owner.params
        change(&p.masks[index])
        return p
    }

    private func with(_ d: Dial, _ v: Float, stepped: Bool) -> DevelopParams? {
        with { l in
            switch d {
            case let .mask(m): if let math { m.set(v, on: &l, stepped: stepped) }
            case let .adjust(a): a.set(v, on: &l.adjust, stepped: stepped)
            }
        }
    }

    func beginDial() {
        owner?.beginDrag()
        // The brush in the middle, to see how large it gets.
        if case let .mask(m) = dial, Self.isTip(m) { brushAt = owner?.maskPlace?.middle }
    }

    func drag(to v: Float) {
        if case let .mask(m) = dial, Self.isTip(m) {
            tip[m] = v.rounded()
        } else if let p = with(dial, v, stepped: true) {
            owner?.change(p, shown: with(dial, v, stepped: false))
        }
    }

    func endDial() {
        brushAt = nil
        owner?.endDrag()
    }

    private func set(_ d: Dial, _ v: Float) {
        if case let .mask(m) = d, Self.isTip(m) {
            tip[m] = min(max(v, m.range.lowerBound), m.range.upperBound)
        } else if let p = with(d, v, stepped: true) {
            owner?.apply(p)
        }
    }

    func nudge(up: Bool) {
        let by: Float = if case let .adjust(a) = dial { a.nudge } else { 5 }
        set(dial, value(dial) + (up ? by : -by))
    }

    func reset(_ d: Dial) { set(d, home(d)) }

    // MARK: - Fingers on the photo

    private enum Hold {
        case mask(MaskLayer, MaskGrip, from: SIMD2<Double>)
        /** Two fingers on the one mask. */
        case pinch(MaskLayer, SIMD2<Double>, SIMD2<Double>)
        /** One finger or two on all of them. */
        case all([MaskLayer], SIMD2<Double>, SIMD2<Double>?)
        case paint
    }

    private var hold: Hold?
    /** What the hold did so far, for what is painted: that is drawn anew only once the finger lets go. */
    private var move = MaskMove()

    /** Whether a finger at [at] (the view's pixels) is the mask's: on a handle, or anywhere while it paints or moves them all. */
    func grabs(_ at: SIMD2<Double>, unit: Double) -> Bool {
        guard takesFingers else { return false }
        // A second finger beside the one that holds a handle would bring the next photo.
        if paints || movingAll || hold != nil { return true }
        guard let layer, let place = owner?.maskPlace else { return false }
        return place.grip(layer, at: at, unit: unit) != nil
    }

    /** One finger came down at [at]; false when it holds nothing. */
    func touch(_ at: SIMD2<Double>, unit: Double) -> Bool {
        guard takesFingers, let owner, let place = owner.maskPlace, hold == nil, !owner.dragging else { return false }
        move = MaskMove()
        if movingAll {
            hold = .all(layers, at, nil)
            held = .all
        } else if paints {
            let p = place.image(at)
            guard let start = with({ $0.strokes.append(tip.stroke(at: place.math.fraction(p), zoom: place.zoom)) }) else { return false }
            hold = .paint
            held = .all
            brushAt = at
            owner.beginDrag()
            owner.change(start)
            return true
        } else if let layer, let grip = place.grip(layer, at: at, unit: unit) {
            stopFlash()
            hold = .mask(layer, grip, from: at)
            held = grip
            changed()
        } else {
            return false
        }
        owner.beginDrag()
        return true
    }

    /** What the finger did wasn't meant: as if it had never come down. */
    func abandon() {
        hold = nil
        held = nil
        brushAt = nil
        owner?.abandonDrag()
    }

    /** Two fingers; false when they aren't for a mask: then they zoom the photo. */
    func touch(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Bool {
        guard takesFingers, let owner, let place = owner.maskPlace, hold == nil, !owner.dragging else { return false }
        move = MaskMove()
        if movingAll {
            hold = .all(layers, a, b)
        } else if onMask, !paints, let layer, place.isOn(layer, (a + b) / 2) {
            hold = .pinch(layer, a, b)
        } else {
            return false
        }
        held = .all
        owner.beginDrag()
        return true
    }

    func drag(_ a: SIMD2<Double>, _ b: SIMD2<Double>? = nil) {
        guard let hold, let owner, let place = owner.maskPlace else { return }
        switch hold {
        case let .mask(start, grip, from):
            let from = place.image(from), to = place.image(a)
            if grip == .all { move = MaskMove(shift: to - from) }
            if let p = with({ $0.shape = place.math.dragged(start, grip, from: from, to: to).shape }) { owner.change(p) }
        case let .pinch(start, x, y):
            guard let b else { return }
            move = place.move(x, y, to: a, b)
            if let p = with({ $0.shape = place.math.moved(start, move).shape }) { owner.change(p) }
        case let .all(start, x, y):
            if let y, let b { move = place.move(x, y, to: a, b) } else { move = MaskMove(shift: place.image(a) - place.image(x)) }
            var p = owner.params
            p.masks = start.map { place.math.moved($0, move) }
            owner.change(p)
        case .paint:
            brushAt = a
            let to = place.image(a)
            guard let last = layer?.strokes.last, last.points.count >= 2 else { return }
            let n = last.points.count
            let gone = SIMD2(to.x - Double(last.points[n - 2]) * place.math.width, to.y - Double(last.points[n - 1]) * place.math.height)
            guard hypot(gone.x, gone.y) >= max(Double(last.radius) * place.math.long * Self.step, 0.5) else { return }
            let at = place.math.fraction(to)
            if let p = with({ $0.strokes[$0.strokes.count - 1].points += [at.x, at.y] }) { owner.change(p) }
        }
    }

    /** A new point of a stroke once the finger went this part of the radius. */
    private static let step = 0.15

    func lift() { if hold != nil { owner?.endDrag() } }

    /** The drag ends, here or because something else ended it: what is painted goes where its mask went. The params to keep, if they change. */
    func settle() -> DevelopParams? {
        guard let hold else { return nil }
        self.hold = nil
        held = nil
        brushAt = nil
        changed()
        // Another place may want the other colour, the next time.
        Task { await findTint() }
        guard let owner, !move.isNone, let math else { return nil }
        var p = owner.params
        switch hold {
        case let .mask(start, .all, _), let .pinch(start, _, _):
            guard !start.strokes.isEmpty, let index else { return nil }
            p.masks[index].strokes = math.moved(start, move, strokes: true).strokes
        case let .all(start, _, _):
            guard start.contains(where: { !$0.strokes.isEmpty }) else { return nil }
            p.masks = start.map { math.moved($0, move, strokes: true) }
        case .mask, .paint: return nil
        }
        return p
    }

    /** What the hold did so far to the paint, for its outlines. */
    var paintMove: MaskMove { hold == nil ? MaskMove() : move }

    // MARK: - After a paste

    private var pastes = 0

    /** [n] of a paste are layers. */
    func wasPasted(_ n: Int) {
        // The card is there without them too: to choose the parts again.
        defer { withAnimation(.easeOut(duration: 0.2)) { pasted = n > 0 && math?.middle(layers) == nil ? 0 : n } }
        pastes += 1
        guard n > 0 else {
            // Nothing to put right on this photo: it goes by itself. Read out, it needs longer.
            let paste = pastes
            DispatchQueue.main.asyncAfter(deadline: .now() + (UIAccessibility.isVoiceOverRunning ? 30 : 8)) { [weak self] in
                if let self, paste == pastes, pasted == 0 { edited() }
            }
            return
        }
        target = .photo
        // The new ones are the last: one layer is added to those there are.
        unchecked.formUnion(layers.suffix(n).filter { !$0.strokes.isEmpty }.map(\.id))
    }

    /** A change that belongs to the paste itself (its match switch): the card stays up. */
    func stillPasted(_ n: Int) { if pasted == nil { pasted = n } }

    /** The photo changed in some other way, or the card was closed. */
    func edited() { if pasted != nil { withAnimation(.easeOut(duration: 0.2)) { pasted = nil } } }

    var canMoveAll: Bool { math?.middle(layers) != nil }
    var isMoved: Bool { movingAll && layers != before }

    func moveAll() {
        guard canMoveAll, let owner else { return }
        owner.endDrag()
        leave()
        owner.pick(.adjust)
        before = layers
        withAnimation(.easeOut(duration: 0.15)) {
            panel = nil
            pasted = nil
            movingAll = true
        }
        changed()
    }

    func resetPlace() {
        let to = before
        apply { $0 = to }
    }

    func doneMoving() {
        owner?.endDrag()
        withAnimation(.easeOut(duration: 0.15)) { movingAll = false }
        before = []
        changed()
    }

    // MARK: - Another photo

    /** The presets stay for the next photo: to put one on several, one after another. */
    func drop(keepsPresets: Bool = false) {
        hold = nil
        held = nil
        brushAt = nil
        if target != .photo { owner?.tone.show(.basic) }
        target = .photo
        maskPart = false
        if !keepsPresets || panel != .presets { panel = nil }
        brushing = false
        flash?.cancel()
        flashing = false
        movingAll = false
        before = []
        pasted = nil
        unchecked = []
    }
}
