import Foundation
import RawBoyEngine

extension LookPick {
    var look: Look {
        switch kind {
        case .film: Edition.filmLook(id)
        case .lut: Edition.look(id)
        case .mono: Edition.monoLook(id)
        }
    }

    /** Natural is the develop alone: there is nothing whose strength could be set. */
    var hasStrength: Bool { look.film != nil || look.lutFile != nil }
}

/**
 * One photo as each look develops it, before anything was turned by hand: where the dials stand at 0. The photo is analysed once, the
 * first time another look is wanted; after that a look, or a step of its strength, is only sums. Thread-safe.
 */
final class LookBases: PhotoLooks, @unchecked Sendable {
    let shot: DevelopParams
    /** The look the photo was shot with; nil for a JPEG or HEIC, whose look is in its pixels. */
    let shotLook: LookPick?
    private let copy: WorkingCopy
    private let recipe: CaptureRecipe?
    private let baked: Set<BakedEffect>
    private let lock = NSLock()
    private var analysis: Analysis?
    /** The camera's develop with the photo's own look, worked out as the others are. */
    private var own: DevelopParams?
    private var made: [String: DevelopParams] = [:]

    /** [baked]: what is in the photo's pixels, which no look puts on again. */
    init(copy: WorkingCopy, shot: DevelopParams, recipe: CaptureRecipe?, baked: Set<BakedEffect> = []) {
        self.baked = baked
        self.copy = copy
        self.shot = shot
        self.recipe = recipe
        shotLook = recipe.map { LookPick($0.pick) }
    }

    /** The look [p] is developed with; nil: a JPEG as it is. */
    func look(of p: DevelopParams) -> LookPick? { LookPick(p.lookPick) ?? shotLook }

    /** [pick] as it is kept: nil for the photo's own look at the strength it was shot with, so that going back to it is no edit. */
    func text(_ pick: LookPick?) -> String? { pick == shotLook ? nil : pick?.text }

    /** The photo with [text]'s look (DevelopParams.lookPick) and nothing else changed. The first call may take a while: [warm] before. */
    func base(_ text: String?) -> DevelopParams {
        guard let pick = LookPick(text) else { return shot }
        lock.lock()
        defer { lock.unlock() }
        if let known = made[pick.text] { return known }
        let new: DevelopParams, old: DevelopParams
        if let recipe {
            let a = analysis ?? ShotLook.analyze(copy, recipe)
            analysis = a
            old = own ?? ShotLook.develop(copy, recipe, a)
            own = old
            var other = recipe
            other.pick = pick.applied(to: recipe.pick)
            new = ShotLook.develop(copy, other, a)
        } else {
            // Toned and cleaned already: the look alone, without what the camera adds for its raws.
            old = copy.defaults
            var p = LookApplier.apply(old, look: pick.look, strength: pick.strength, adjust: .none, hasFace: false)
            p.monoFx = pick.kind == .mono
            new = LookBase.without(baked, p)
        }
        // A turn of the strength leaves many behind.
        if made.count > 60 { made = [:] }
        let base = LookBase.with(shot, old: old, new: new, pick: pick, hasSkin: copy.snapshot.skin != nil)
        made[pick.text] = base
        return base
    }

    /** [base] is only sums from here on. Never waits. */
    var isWarm: Bool {
        guard recipe != nil else { return true }
        guard lock.try() else { return false }
        defer { lock.unlock() }
        return own != nil
    }

    /** Analyses the photo, so that the first look picked doesn't wait for it. Not on the main thread. */
    func warm() {
        guard let recipe else { return }
        lock.lock()
        defer { lock.unlock() }
        if own != nil { return }
        let a = analysis ?? ShotLook.analyze(copy, recipe)
        analysis = a
        own = ShotLook.develop(copy, recipe, a)
    }
}

/** A card of the film strip. */
struct LookCard: Identifiable, Equatable {
    /** nil: As shot. */
    let pick: LookPick?
    /** The name without its family, where that is enough to tell it from the others. */
    let title: String
    /** The first card of another kind of looks: a line stands before it. */
    var starts = false
    var id: String { pick.map { "\($0.kind.rawValue):\($0.id)" } ?? "shot" }

    /** Everything the camera has: films, looks on LUTs, the unusual ones, black and white. */
    static let all: [LookCard] = {
        func cards(_ kind: LookPick.Kind, _ looks: [Look]) -> [LookCard] {
            let names = looks.map { short($0.name) }
            return looks.enumerated().map { i, look in
                let alone = names.filter { $0 == names[i] }.count == 1
                return LookCard(pick: LookPick(kind: kind, id: look.id), title: alone ? names[i] : look.name, starts: i == 0)
            }
        }
        var out = [LookCard(pick: nil, title: "As shot")]
        out += cards(.film, Edition.filmLooks)
        let luts = Edition.looks.filter { $0.id != Looks.natural.id }
        out += cards(.lut, luts.filter { !$0.experimental }) + cards(.lut, luts.filter(\.experimental)) + cards(.mono, Edition.monoLooks)
        return out
    }()

    private static func short(_ name: String) -> String {
        for family in ["Yellow ", "Green "] where name.hasPrefix(family) { return String(name.dropFirst(family.count)) }
        return name
    }
}
