import RawBoyEngine
import SwiftUI
import UIKit

/**
 * The Color Editor, of the photo or of the part being edited (design page 47): which colour is in hand, the dropper, and the
 * grey view of what the colour reaches. The values go to the photo through [PhotoEditorModel] as any other: a drag is one
 * step of undo.
 */
@MainActor
final class ColorEditor: ObservableObject {
    weak var owner: PhotoEditorModel?

    @Published private(set) var isOpen = false
    /** The mask layer whose colours are on screen; nil: the photo's. */
    private(set) var layer: String?
    @Published private var chosen = 0
    /** The dropper was switched on. With no colours it is on anyway. */
    @Published private var wantsPick = false
    /** The grey view stays. */
    @Published private(set) var eye = false
    @Published private(set) var dial = ColorDial.hue
    /** The grey view shows for a moment after a pick. */
    @Published private var flashing = false
    /** Why the last pick took nothing. */
    @Published private(set) var message: String?
    /** A colour's ring is under the finger: what it takes replaces that colour. */
    @Published private(set) var repicking = false
    /** The colour that ring belongs to; nil: it is gone since, and the finger takes nothing. */
    private var target: Int?
    /** What the loupe's ring shows: the colour under the finger, encoded. */
    @Published private(set) var under: SIMD3<Float>?
    /** The picture's main colours, for VoiceOver. */
    @Published private(set) var offered: [ColorPick.Offer] = []

    /** The photo as the colour step gets it, and what it was made of. */
    private var picture: TonePicture?
    private var madeOf: Source?
    private var making: Source?
    private var task: Task<Void, Never>?
    /** Where the finger is, on the picture; nil: none is down. */
    private var finger: SIMD2<Float>?
    private var flash: Task<Void, Never>?
    /** The message goes by itself. */
    private var fade: Task<Void, Never>?
    /** A finger let go before the picture was there. */
    private var waiting: (at: SIMD2<Float>, place: SIMD2<Float>, replace: Int?, from: Source)?

    private struct Source: Equatable {
        let key: EditKey
        let params: DevelopParams
    }

    // MARK: - What there is

    var colors: [ColorEdit] { owner.map { ColorPick.list($0.params, layer: layer) } ?? [] }
    var index: Int? { ColorPick.selection(chosen, count: colors.count) }
    var selected: ColorEdit? { index.map { colors[$0] } }
    var full: Bool { colors.count >= ColorEdit.maxCount }
    var picking: Bool { isOpen && (colors.isEmpty || wantsPick && !full) }
    /** The ring of the colour in hand can be dragged. */
    var showsRing: Bool { isOpen && !picking && selected != nil && owner?.comparing != true }

    /** The colour whose range is shown, all else grey (ShaderParams.from). */
    var view: (layer: String?, index: Int)? {
        guard let owner, isOpen, owner.layers.layer?.id == layer, let index,
              ColorPick.showsRange(comparing: owner.comparing, picking: picking || repicking, turning: owner.dragging ? dial : nil,
                                   eye: eye, flashing: flashing) else { return nil }
        return (layer, index)
    }

    /** The picture's values and the chips' are Display P3, else sRGB. */
    var isP3: Bool { picture?.isP3 ?? (owner?.shader?.outputSpace.name == CGColorSpace.displayP3) }

    func color(_ v: SIMD3<Float>) -> Color { Self.color(v, p3: isP3) }

    private nonisolated static func color(_ v: SIMD3<Float>, p3: Bool) -> Color {
        Color(p3 ? .displayP3 : .sRGB, red: Double(v.x), green: Double(v.y), blue: Double(v.z))
    }

    /** Where each value of the dial in hand takes the colour: the strip under the ruler. nil where the dial changes no colour. */
    var strip: (@Sendable (Float) -> Color?)? {
        guard dial.isChange, let picked = selected else { return nil }
        let d = dial, p3 = isP3
        return { v in
            var c = picked
            d.set(v, on: &c, stepped: false)
            c.on = true
            return Self.color(c.chip(p3: p3).after, p3: p3)
        }
    }

    // MARK: - Opening and leaving

    func open() {
        guard !isOpen, let owner, owner.photo != nil, owner.canTurn, !owner.dragging else { return }
        if ColorPick.isColorless(owner.params) {
            owner.say("A black and white photo has no colors to pick", key: "colors")
            return
        }
        owner.endWhitePicker()
        owner.layers.stopFlash()
        layer = owner.layers.layer?.id
        chosen = 0
        wantsPick = false
        eye = false
        dial = .hue
        message = nil
        isOpen = true
        owner.colorViewChanged()
        refresh()
    }

    func close() {
        guard isOpen else { return }
        drop()
        owner?.colorViewChanged()
    }

    /** Another photo, or the editor closed. */
    func drop() {
        task?.cancel()
        flash?.cancel()
        fade?.cancel()
        picture = nil
        madeOf = nil
        making = nil
        waiting = nil
        finger = nil
        offered = []
        under = nil
        message = nil
        repicking = false
        target = nil
        wantsPick = false
        eye = false
        flashing = false
        isOpen = false
        layer = nil
    }

    /** The photo's values changed: an undo, a paste, Revert. */
    func photoChanged() {
        guard isOpen, let owner else { return }
        if owner.layers.layer?.id != layer || ColorPick.isColorless(owner.params) { return close() }
        // The colours may be others now: what was to replace one of them must not land on another.
        waiting = nil
        target = nil
        refresh()
    }

    // MARK: - Choosing

    func choose(_ i: Int) {
        guard owner?.dragging != true else { return }
        waiting = nil
        chosen = i
        wantsPick = false
        message = nil
        owner?.colorViewChanged()
    }

    func toggleDropper() {
        guard let owner, !owner.dragging else { return }
        if full { return owner.say("No more than 8 colors", key: "colors") }
        waiting = nil
        wantsPick.toggle()
        message = nil
        owner.colorViewChanged()
    }

    func toggleEye() {
        eye.toggle()
        stopFlash()
        owner?.colorViewChanged()
    }

    func pick(_ d: ColorDial) {
        guard owner?.dragging != true else { return }
        dial = d
    }

    // MARK: - Values

    func value(_ d: ColorDial) -> Float { selected.map { d.value($0) } ?? d.home }
    func isHome(_ d: ColorDial) -> Bool { value(d) == d.home }
    var range: ClosedRange<Float> { dial.limits }

    private func params(_ change: (inout [ColorEdit]) -> Void) -> DevelopParams? {
        guard let owner, owner.photo != nil else { return nil }
        return ColorPick.changing(owner.params, layer: layer, change)
    }

    private func with(_ d: ColorDial, _ v: Float, stepped: Bool = true) -> DevelopParams? {
        guard let i = index else { return nil }
        return params { d.set(v, on: &$0[i], stepped: stepped) }
    }

    func beginDial() {
        // A pick still on its way would land in the middle of the drag.
        waiting = nil
        stopFlash()
        message = nil
        owner?.beginDrag()
    }

    func drag(to v: Float) { if let p = with(dial, v) { owner?.change(p, shown: with(dial, v, stepped: false)) } }
    func endDial() { owner?.endDrag() }
    func nudge(up: Bool) { step(with(dial, value(dial) + (up ? dial.nudge : -dial.nudge))) }
    func reset(_ d: ColorDial) { step(with(d, d.home)) }

    private func step(_ p: DevelopParams?) { if let p { owner?.apply(p) } }

    // MARK: - The chip's menu

    func toggleOn() {
        guard let i = index else { return }
        step(params { $0[i].on.toggle() })
    }

    func resetColor() {
        guard let i = index else { return }
        step(params { $0[i] = ColorPick.reset($0[i]) })
    }

    func delete() {
        guard let i = index else { return }
        chosen = min(i, max(colors.count - 2, 0))
        message = nil
        step(params { $0.remove(at: i) })
    }

    // MARK: - The finger

    /** A finger came down with the dropper, or ([ring]) on the ring of the colour in hand. */
    func began(ring: Bool) {
        waiting = nil
        stopFlash()
        repicking = ring
        target = ring ? index : nil
        message = nil
        owner?.colorViewChanged()
        refresh()
    }

    /** The finger is at [at] (fractions of the picture): the loupe's ring takes its colour, once the picture is there. */
    func moved(to at: SIMD2<Float>) {
        finger = at
        under = current.map { ColorPick.sample($0, at: at) }
    }

    /** The finger is up at [at] of the picture, which is [place] of the decoded image. */
    func take(at: SIMD2<Float>, place: SIMD2<Float>) {
        let replace = target
        let ring = repicking
        finger = nil
        under = nil
        repicking = false
        target = nil
        owner?.colorViewChanged()
        if ring, replace == nil { return }
        if current != nil { return finish(at: at, place: place, replace: replace) }
        guard let source else { return }
        waiting = (at, place, replace, source)
        refresh()
    }

    /** A second finger came to zoom, or the system took the touch: nothing was picked. */
    func cancelled() {
        finger = nil
        under = nil
        repicking = false
        target = nil
        owner?.colorViewChanged()
    }

    /** One of the offered colours, for VoiceOver. */
    func take(_ offer: ColorPick.Offer) {
        guard let owner, let photo = owner.photo else { return }
        if full { return owner.say("No more than 8 colors", key: "colors") }
        take(at: offer.at, place: ColorPick.place(of: offer.at, photo.copy.lensFor(owner.params)))
    }

    private func finish(at: SIMD2<Float>, place: SIMD2<Float>, replace: Int?) {
        guard let owner, !owner.dragging, let picture = current else { return }
        guard let found = ColorPick.take(picture, at: at, place: place) else { return refuse(tr("There is almost no color here. Try another spot")) }
        if let replace {
            guard colors.indices.contains(replace) else { return }
            chosen = replace
            step(params { $0[replace] = ColorPick.again($0[replace], as: found) })
        } else {
            guard !full else { return }
            chosen = colors.count
            wantsPick = false
            dial = .hue
            step(params { $0.append(found) })
        }
        UISelectionFeedbackGenerator().selectionChanged()
        UIAccessibility.post(notification: .announcement, argument: tr(ColorPick.name(found)))
        flashForAMoment()
        owner.colorViewChanged()
    }

    private func refuse(_ words: String) {
        message = words
        UIAccessibility.post(notification: .announcement, argument: words)
        fade?.cancel()
        fade = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            message = nil
        }
    }

    private func flashForAMoment() {
        flash?.cancel()
        flashing = true
        flash = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            flashing = false
            owner?.colorViewChanged()
        }
    }

    private func stopFlash() {
        flash?.cancel()
        guard flashing else { return }
        flashing = false
        owner?.colorViewChanged()
    }

    // MARK: - The picture the colours are taken from

    private var source: Source? {
        guard let owner, let photo = owner.photo else { return nil }
        return Source(key: photo.key, params: owner.params.beforeColors(layer: layer))
    }

    /** The picture, when it is of the photo as it is now: a colour is never taken from an old one. */
    private var current: TonePicture? { madeOf != nil && madeOf == source ? picture : nil }

    /** Makes the picture again if what it is made of changed: picking and turning colours don't. */
    func refresh() {
        guard isOpen, let owner, let from = source, madeOf != from, making != from else { return }
        making = from
        task?.cancel()
        task = Task {
            try? await Task.sleep(nanoseconds: 60_000_000)
            guard !Task.isCancelled else { return }
            let made = await Self.made(await owner.small(from.params))
            guard !Task.isCancelled else { return }
            making = nil
            guard let made else {
                waiting = nil
                return
            }
            picture = made.0
            offered = made.1
            madeOf = from
            // A finger that rests gets its colour now.
            if let finger { moved(to: finger) }
            guard let w = waiting else { return }
            waiting = nil
            if w.from == from, current != nil { finish(at: w.at, place: w.place, replace: w.replace) }
        }
    }

    private nonisolated static func made(_ image: CGImage?) async -> (TonePicture, [ColorPick.Offer])? {
        guard let image else { return nil }
        return await Task.detached(priority: .userInitiated) { TonePicture(image).map { ($0, ColorPick.offers($0)) } }.value
    }
}
