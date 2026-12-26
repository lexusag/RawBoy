import RawBoyEngine
import SwiftUI
import UIKit

/** The Look tab of the open photo: its film and the film's strength, and the effects over it. The values stay with PhotoEditorModel, as ToneEditor's do. */
@MainActor
final class LookEditor: ObservableObject {
    weak var owner: PhotoEditorModel?

    /** What is open of the tab: the looks, the effects, or the Frame or the Tone among them. */
    enum Page { case looks, effects, frame, tone }
    @Published private(set) var page = Page.looks
    /** The effect the row has picked. */
    @Published private(set) var effect = PhotoEffect.grain
    /** What an effect was set to before it was switched off, while the editor is open. */
    private var switchedOff: [EditKey: [EditDial: Float]] = [:]
    /** A frame or a stamp is being made (it may read the photo's file). */
    private var framing: Task<Void, Never>?
    /** The value of Tone on the ruler. */
    @Published private(set) var finishDial = FinishDial.exposure
    /** Small pictures of the photo with each film. */
    let thumbs = LookThumbs()
    /** How far the saturation was turned before a black and white film hid it. */
    private var saturation: [EditKey: Float] = [:]
    /** A card tapped too early. */
    private var waiting: LookCard?
    /** The photo when the strength began to be turned. */
    private var start: DevelopParams?

    private var bases: LookBases? { owner?.photo?.looks }

    // MARK: - Film

    /** The film in use; nil: a JPEG as it is. */
    var look: LookPick? { owner.flatMap { o in bases?.look(of: o.params) } }

    /** The photo's own film, at whatever strength, is As shot. */
    func isPicked(_ c: LookCard) -> Bool {
        guard let bases, let look else { return c.pick == nil }
        return look.same(look: bases.shotLook) ? c.pick == nil : look.same(look: c.pick)
    }

    /** nil: there is nothing to set the strength of. */
    var strength: Float? { look.flatMap { $0.hasStrength ? $0.strength : nil } }
    /** What a double tap goes back to. */
    var homeStrength: Float {
        guard let look, let shot = bases?.shotLook, look.same(look: shot) else { return LookApplier.defaultStrength }
        return shot.strength
    }

    /** [p] with another film, and all that was turned by hand. */
    private func with(_ pick: LookPick?, _ p: DevelopParams) -> DevelopParams? {
        guard let bases, let key = owner?.photo?.key else { return nil }
        let old = bases.base(p.lookPick), new = bases.base(bases.text(pick))
        if !LookBase.isGrey(old), LookBase.isGrey(new) { saturation[key] = p.saturation - old.saturation }
        return LookBase.carry(p, from: old, to: new, saturation: saturation[key] ?? 0)
    }

    func pick(_ c: LookCard) {
        guard let owner, let photo = owner.photo, !owner.dragging, !isPicked(c) else { return }
        waiting = nil
        guard photo.looks.isWarm else {
            // Tapped before the photo was analysed: as soon as it is, unless another card is tapped until then.
            waiting = c
            Task {
                await Task.detached(priority: .userInitiated) { photo.looks.warm() }.value
                if waiting == c, owner.photo?.key == photo.key { pick(c) }
            }
            return
        }
        var to = c.pick ?? bases?.shotLook
        // The strength stays as it was set, the way the camera keeps it; a JPEG's own look has none.
        if c.pick != nil, let strength, strength > 0 { to?.strength = strength }
        if let p = with(to, owner.params) { owner.apply(p) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func beginStrength() {
        guard let owner, owner.photo != nil else { return }
        start = owner.params
        owner.beginDrag()
    }

    func turnStrength(to v: Float) {
        guard let owner, let start, var pick = look else { return }
        pick.strength = StrengthScale.snapped(v)
        var between = pick
        between.strength = min(max(v, 0), 100)
        if let p = with(pick, start) { owner.change(p, shown: with(between, start)) }
    }

    func endStrength() {
        start = nil
        owner?.endDrag()
    }

    func setStrength(_ v: Float) {
        guard let owner, var pick = look else { return }
        pick.strength = StrengthScale.snapped(v)
        if let p = with(pick, owner.params) { owner.apply(p) }
    }

    // MARK: - Effects

    func show(_ p: Page) {
        guard let owner, p != page, !owner.dragging else { return }
        if page == .tone { owner.tone.show(.basic) }
        page = p
        switch p {
        case .effects:
            owner.prepareEffects()
            if let d = dial(effect) { owner.dial = d }
        case .frame: effect = .frame
        case .tone: effect = .tone
        case .looks: break
        }
        owner.tone.opened()
    }

    /** The dial of the effect on the photo as it is; Tone has more than one. */
    func dial(_ e: PhotoEffect) -> EditDial? {
        switch e {
        case .grain: EditDial.grain(owner?.base ?? owner?.shot)
        case .bloom: .bloom
        case .halation: .halation
        case .frame, .leak, .tone: nil
        }
    }

    /** It is in the JPEG's pixels already, and mustn't be put on twice. */
    func isBaked(_ e: PhotoEffect) -> Bool { owner?.photo?.baked.map { !$0.isDisjoint(with: e.baked) } ?? false }
    /** So is the look itself. */
    var isLookBaked: Bool { owner?.photo?.baked?.contains(.film) ?? false }

    func pick(_ e: PhotoEffect) {
        guard let owner, !owner.dragging else { return }
        effect = e
        if isBaked(e) { return owner.say("Already in this JPEG", key: "baked") }
        switch e {
        case .grain, .bloom, .halation: if let d = dial(e) { owner.dial = d }
        case .leak: break
        case .frame: show(.frame)
        case .tone: show(.tone)
        }
    }

    func isOn(_ e: PhotoEffect) -> Bool {
        guard let owner else { return false }
        return switch e {
        case .grain, .bloom, .halation: dial(e).map { owner.value($0) > 0 } ?? false
        case .leak: owner.params.leakOn && leak > 0
        case .frame: frame != .none
        case .tone: finish.on && !finish.isEmpty
        }
    }

    /** Not as the photo was shot. */
    func isChanged(_ e: PhotoEffect) -> Bool {
        guard let owner, let shot = owner.photo?.shot else { return false }
        return switch e {
        case .grain, .bloom, .halation: dial(e).map { !owner.isHome($0) } ?? false
        case .leak: owner.params.filmLeaks != shot.filmLeaks
        case .frame: owner.params.imprint != shot.imprint
        case .tone: !finish.isEmpty
        }
    }

    /** The eye: the picture without the effect, whose value comes back with it. One the photo never had starts where it shows. */
    func toggle(_ e: PhotoEffect) {
        guard let owner, let key = owner.photo?.key, !owner.dragging, !isBaked(e) else { return }
        var p = owner.params
        switch e {
        case .grain, .bloom, .halation: break
        case .leak:
            guard p.hasLeak else { return anotherLeak() }
            // Turned down to nothing there is nothing to switch on.
            if leak == 0 { p.setLeakStrength(DevelopParams.newLeakStrength) } else { p.setLeak(on: !p.leakOn) }
            return owner.apply(p)
        case .frame:
            guard let on = p.imprint?.on else { return set(frame: usualFrame) }
            p.setImprint(on: !on)
            return owner.apply(p)
        case .tone:
            p.finish.on.toggle()
            return owner.apply(p)
        }
        guard let d = dial(e) else { return }
        let v = owner.value(d), home = owner.home(d)
        if v > 0 { switchedOff[key, default: [:]][d] = v }
        owner.set(d, to: v > 0 ? 0 : switchedOff[key]?[d] ?? (home > 0 ? home : PhotoEffect.start(d)))
    }

    // MARK: - Light leak

    var leak: Float { owner?.params.leakStrength ?? 0 }
    /** Of the shot's own leak, or of a new one. */
    var homeLeak: Float { owner?.photo?.shot.hasLeak == true ? owner?.photo?.shot.leakStrength ?? 0 : DevelopParams.newLeakStrength }

    /** [p] with a leak as strong as [v]; turning the ruler of a photo without one adds one. */
    private func with(leak v: Float) -> DevelopParams? {
        guard let owner, let photo = owner.photo else { return nil }
        var p = owner.params
        if !p.hasLeak { add(to: &p, photo) }
        p.setLeakStrength(v)
        return p
    }

    private func add(to p: inout DevelopParams, _ photo: EditablePhoto) {
        let lens = photo.copy.lensFor(p)
        p.anotherLeak(width: lens.width, height: lens.height, shortSideSprockets: CameraSettingsStore.load().shortSideSprockets)
    }

    func turnLeak(to v: Float) { if let p = with(leak: StrengthScale.snapped(v)) { owner?.change(p) } }
    func setLeak(_ v: Float) { if let p = with(leak: StrengthScale.snapped(v)) { owner?.apply(p) } }

    func anotherLeak() {
        guard let owner, let photo = owner.photo, !owner.dragging else { return }
        var p = owner.params
        add(to: &p, photo)
        p.setLeak(on: true)
        owner.apply(p)
    }

    // MARK: - Frame

    /** On the photo now. */
    var frame: PhotoFrame { owner?.params.imprint.flatMap { $0.on ? $0.kind : nil } ?? .none }

    /** The film frame the camera had last. */
    /// Read once for the editor: the panel asks at every redraw, and the settings are a hundred keys to read.
    private(set) lazy var usualFrame: PhotoFrame = {
        let last = CameraSettingsStore.load().lastPhotoFrame
        return [.pentax645, .contax645].contains(last) ? last : .pentax645
    }()

    func set(frame kind: PhotoFrame) {
        guard let owner, let photo = owner.photo, !owner.dragging, kind != frame else { return }
        framing?.cancel()
        if kind == .none || kind == owner.params.imprint?.kind {
            var p = owner.params
            p.setImprint(on: kind != .none)
            return owner.apply(p)
        }
        // The shot's own comes back as it was, not made anew.
        if let own = photo.shot.imprint, own.kind == kind {
            var p = owner.params
            p.imprint = own
            p.setImprint(on: true)
            return owner.apply(p)
        }
        framing = Task {
            let made = await owner.imprint(kind)
            guard !Task.isCancelled, owner.photo?.key == photo.key, !owner.dragging else { return }
            guard let made else { return owner.say("The date of this photo isn't known", key: "frame") }
            var p = owner.params
            p.imprint = made
            owner.apply(p)
        }
    }

    // MARK: - Tone

    var finish: Finish { owner?.params.finish ?? .none }

    func pick(_ d: FinishDial) { if owner?.dragging == false { finishDial = d } }

    private func with(finish change: (inout Finish) -> Void) -> DevelopParams? {
        guard let owner, owner.photo != nil else { return nil }
        var p = owner.params
        change(&p.finish)
        p.finish = p.finish.tidy
        return p
    }

    func turnFinish(to v: Float) {
        let d = finishDial
        if let p = with(finish: { d.set(v, on: &$0) }) { owner?.change(p, shown: with(finish: { d.set(v, on: &$0, stepped: false) })) }
    }

    func set(_ d: FinishDial, to v: Float) { if let p = with(finish: { d.set(v, on: &$0) }) { owner?.apply(p) } }

    func resetFinish() { if let p = with(finish: { $0 = .none }) { owner?.apply(p) } }

    // MARK: - Another photo

    func drop() {
        start = nil
        waiting = nil
        thumbs.stop()
    }

    func close() {
        drop()
        saturation = [:]
        switchedOff = [:]
        thumbs.clear()
    }
}

/** What Effects has in its row. */
enum PhotoEffect: String, CaseIterable {
    case grain, bloom, halation, frame, leak, tone

    var title: String {
        switch self {
        case .grain: "Grain"
        case .bloom: "Bloom"
        case .halation: "Halation"
        case .frame: "Frame"
        case .leak: "Light leak"
        case .tone: "Tone"
        }
    }

    /** What it is called in a finished JPEG. */
    var baked: Set<BakedEffect> {
        switch self {
        case .grain: [.grain]
        case .bloom: [.bloom]
        case .halation: [.halation]
        case .frame: [.frame, .date]
        case .leak: [.leak]
        case .tone: []
        }
    }

    /** Where an effect the photo was shot without starts: enough to see. A film's grain is that of its stock. */
    static func start(_ d: EditDial) -> Float {
        switch d {
        case .filmGrain: 100
        case .bloom: 30
        default: 25
        }
    }
}

/**
 * The photo with every film, for the strip's cards: made one after another while the strip is on screen, those in view first, and
 * not under a finger. Of the photo as it was shot, so they stay the same while it is edited.
 */
@MainActor
final class LookThumbs: ObservableObject {
    @Published private(set) var images: [String: UIImage] = [:]
    private var key: EditKey?
    /** Of the photos looked at last. */
    private var kept: [(key: EditKey, images: [String: UIImage])] = []
    private var wanted: [LookCard] = []
    private var task: Task<Void, Never>?

    private static let side = 288

    /** The cards of [photo]. */
    func show(_ photo: EditablePhoto) {
        guard key != photo.key else { return }
        stop()
        key = photo.key
        images = kept.first { $0.key == photo.key }?.images ?? [:]
    }

    func want(_ card: LookCard, owner: PhotoEditorModel) {
        guard let photo = owner.photo else { return }
        show(photo)
        guard images[card.id] == nil, !wanted.contains(card) else { return }
        wanted.append(card)
        guard task == nil else { return }
        task = Task { [weak self, weak owner] in
            await Task.detached(priority: .userInitiated) { photo.looks.warm() }.value
            while let self, let owner, !Task.isCancelled, let next = self.wanted.first {
                if owner.dragging {
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    continue
                }
                let image = try? await owner.look(next, of: photo, side: Self.side)
                guard !Task.isCancelled else { return }
                self.wanted.removeAll { $0 == next }
                if let image { self.images[next.id] = UIImage(cgImage: image) }
            }
            if !Task.isCancelled { self?.task = nil }
        }
    }

    /** The card went out of view before its turn. */
    func leave(_ card: LookCard) { wanted.removeAll { $0 == card } }

    func stop() {
        task?.cancel()
        task = nil
        wanted = []
        if let key, !images.isEmpty {
            kept.removeAll { $0.key == key }
            kept = kept.suffix(3) + [(key, images)]
        }
        key = nil
        images = [:]
    }

    func clear() {
        stop()
        kept = []
    }
}
