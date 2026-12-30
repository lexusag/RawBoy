import Foundation
import RawBoyEngine

/** A paste on one photo, to be done again with other parts. */
struct PastedEdits {
    let key: EditKey
    let edits: CopiedEdits
    let before: DevelopParams
    /** When it was saved (PhotoEditStore.revision). */
    var revision: Date?
}

/**
 * What can be copied from one photo to others, by where it is in the editor. [finish] is the Look tab's effects: the name is from when it was their
 * Tone alone.
 */
enum EditPart: String, CaseIterable, Codable {
    case look, finish, light, tone, color, detail, retouch, heal, layers, crop

    /** What Copy edits takes: the cut and the healed spots belong to the one photo. */
    static let usual = Set(allCases).subtracting([.crop, .heal])

    var title: String {
        switch self {
        case .look: "Look"
        case .finish: "Effects"
        case .light: "Light"
        case .tone: "Levels & Curve"
        case .color: "Color"
        case .detail: "Detail"
        case .retouch: "Face retouch"
        case .heal: "Healing spots"
        case .layers: "Local edits"
        case .crop: "Crop"
        }
    }

    /** [title] in the app's language. */
    var name: String { self == .light ? trLightTab() : tr(title) }

    /** Whether a preset can keep it. What belongs to one picture (a crop, layers, healed spots) can't. */
    var inPresets: Bool {
        switch self {
        case .look, .finish, .light, .tone, .color, .detail, .retouch: true
        case .heal, .layers, .crop: false
        }
    }

    /** Whether it is ticked when a preset is saved: what belongs to every photo of a kind, not to this one's sharpness or face. */
    var inNewPreset: Bool { inPresets && self != .detail && self != .retouch }
}

/** Copied layers with their masks, and how their photo was framed: they land at the same place of another one's frame. */
struct CopiedLayers: Equatable, Codable {
    let layers: [MaskLayer]
    let frame: MaskFrame?
    /** One layer, copied by itself: it comes on top of those there are. */
    var added = false

    init(_ layers: [MaskLayer], frame: MaskFrame?, added: Bool = false) {
        self.layers = layers
        self.frame = frame
        self.added = added
    }

    private enum Key: String, CodingKey { case layers, frame, added }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        layers = Masks.parseFull(try? JSONSerialization.jsonObject(with: c.decode(Data.self, forKey: .layers)))
        frame = try c.decodeIfPresent(MaskFrame.self, forKey: .frame)
        added = try c.decodeIfPresent(Bool.self, forKey: .added) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(JSONSerialization.data(withJSONObject: Masks.toFullJson(layers)), forKey: .layers)
        try c.encodeIfPresent(frame, forKey: .frame)
        try c.encode(added, forKey: .added)
    }

    /** For a photo framed as [to] that has [now]. */
    func pasted(on now: [MaskLayer], frame to: MaskFrame?) -> [MaskLayer] {
        // Strokes as they are kept, or the photo wouldn't be known to have them once it is opened again. Where a colour was picked
        // is that photo's own.
        let here = (frame.flatMap { f in to.map { f.carried(layers, to: $0) } } ?? layers).map { l in
            var l = l
            for i in l.strokes.indices { l.strokes[i].points = l.strokes[i].keptPoints }
            l.adjust.colorEdits = l.adjust.colorEdits.map(\.unplaced)
            return l
        }
        // The same layers as there are, but for that: the photo they came from keeps its places.
        let same = now.map { l in
            var l = l
            for i in l.strokes.indices { l.strokes[i].points = l.strokes[i].keptPoints }
            l.adjust.colorEdits = l.adjust.colorEdits.map(\.unplaced)
            return l
        }
        guard added else { return here == same ? now : here }
        // The same layer can be pasted twice, and never past what a photo can have.
        return now + here.prefix(max(Masks.maxLayers - now.count, 0)).map { l in
            var l = l
            l.id = Masks.newId()
            return l
        }
    }
}

/**
 * The light leak and the frame or stamp among copied effects, where they were changed; the others go back to how the photo was shot. The leak is
 * laid into the other photo's crop, and a frame says what is known of that photo, never what it said on this one (EditablePhoto.pasted).
 */
struct CopiedExtras: Equatable {
    var leakChanged = false
    /** Placed in the frame, not in the whole photo; nil: off. */
    var leak: FilmLeak?
    var frameChanged = false
    /** `.none`: off. */
    var frame = PhotoFrame.none

    /** [shot]: the photo as it was shot, with its own leak and frame. */
    init(_ p: DevelopParams, shot: DevelopParams) {
        leakChanged = p.filmLeaks != shot.filmLeaks
        if leakChanged, p.leakOn, let l = p.filmLeaks.first {
            // The whole photo as a part of its own crop: fitToCrop the other way.
            let c = p.crop, w = max(c.right - c.left, 1e-3), h = max(c.bottom - c.top, 1e-3)
            let whole = CropRect(-c.left / w, -c.top / h, (1 - c.left) / w, (1 - c.top) / h)
            leak = Self.placed(l, w < 0.999 || h < 0.999 ? whole : CropMath.full)
        }
        frameChanged = p.imprint != shot.imprint
        if frameChanged, let i = p.imprint, i.on { frame = i.kind }
    }

    init?(_ json: Any?) {
        guard let o = json as? [String: Any] else { return nil }
        if o["leak"] != nil {
            leakChanged = true
            leak = FilmLeaks.parseLeaks(o["leak"]).first.map { Self.placed($0, CropMath.full) }
        }
        if let f = o["frame"] as? String {
            frameChanged = true
            frame = PhotoFrame(rawValue: f) ?? .none
        }
    }

    /** [l] of a frame in the [rect] of a photo, or the other way round. */
    static func placed(_ l: FilmLeak, _ r: CropRect) -> FilmLeak {
        var out = l
        out.cx = r.left + l.cx * (r.right - r.left)
        out.cy = r.top + l.cy * (r.bottom - r.top)
        out.w = l.w * (r.right - r.left)
        out.h = l.h * (r.bottom - r.top)
        // The same edit read back is the same one (Edits.decodeFull).
        out.id = "leak-0"
        return out
    }

    func toJson() -> [String: Any] {
        var o: [String: Any] = [:]
        if leakChanged { o["leak"] = FilmLeaks.toJson(leak.map { [$0] } ?? []) }
        if frameChanged { o["frame"] = frame.rawValue }
        return o
    }
}

/**
 * Edits copied from a photo. They are kept as the ruler shows them, as distances from how that photo was shot, and are laid
 * over the other photo's own shot: +0.7 EV is +0.7 EV there too, whatever the camera had set for each. Only a raw's white is
 * carried as it is, since a series in one light should get one white; a preset ([forPreset]) carries that as a shift too,
 * because it goes on photos shot in any light. Pure, so the rules are tested without a screen.
 */
struct CopiedEdits: Equatable {
    /** The photo they came from; nil: a preset. */
    let source: EditKey?
    /** What that photo looked like, to even out a series it is pasted on (SeriesMatch); a preset has none. */
    var scene: SeriesMatch.Source?
    /** What a paste changes. */
    private(set) var parts: Set<EditPart>
    /** All that was taken from the photo: a paste can be done again with other parts of it. */
    let held: Set<EditPart>
    /** A preset from when grain, bloom, halation and local contrast were a part of Detail: they still are in it. */
    private var effectsInDetail = false
    private var effectsPart: EditPart { effectsInDetail ? .detail : .finish }
    private var contrastPart: EditPart { effectsInDetail ? .detail : .light }
    /** By dial; a zero is copied too, and puts the other photo's value back to its shot's. */
    private var values: [EditDial: Float] = [:]
    /** A raw's temperature and tint once the temperature was changed: they make one white. Always there in a preset. */
    private var white: White?

    /** Levels and curves, and the last step: numbers of the picture itself, the same for every photo. */
    private var tone: Tone?
    private var finish: Finish?
    /** The Color Editor's colours, without the places they were picked at; nil: nothing is known of them, and they stay. */
    private var colors: [ColorEdit]?
    /** The film (DevelopParams.lookPick), whose nil is copied too: the other photo gets the one it was shot with. */
    private var look: String??
    /** The turn, the angle, the tilts and the frame. */
    private var geometry: DevelopParams?
    /** One set of values for every face of the other photo: nobody is recognised there. */
    private var retouch: FaceValues?
    private var spots: [HealSpot]?

    /** nil: nothing is known of them (an older preset), and they stay as they are. */
    var extras: CopiedExtras?
    /** Set only with the effects themselves. */
    var pastedExtras: CopiedExtras? { parts.contains(.finish) ? extras : nil }

    /** Mask layers, all of the photo's or one. */
    private var allLayers: CopiedLayers?
    var layers: CopiedLayers? { parts.contains(.layers) ? allLayers : nil }

    private enum White: Equatable {
        case kelvin(Float, tint: Float)
        /** From the shot's own, in mireds (1e6 / K): as much warmer or colder in any light. */
        case shift(mired: Float, tint: Float)
    }

    /** What a paste did. */
    struct Result: Equatable {
        var params: DevelopParams
        /** The photo is a JPEG or HEIC, and a changed white balance was left out. */
        var whiteSkipped = false
        /** There was no room left for the layer. */
        var layersFull = false
    }

    /** One layer alone. */
    init(layer: MaskLayer, frame: MaskFrame?, source: EditKey) {
        self.source = source
        parts = [.layers]
        held = parts
        allLayers = CopiedLayers([layer], frame: frame, added: true)
    }

    /**
     * [shot]: the photo as [p]'s film gives it, before anything was turned by hand. [frame]: how the photo is framed, for the masks; [face]: whose retouch
     * is taken when faces differ.
     */
    init(_ p: DevelopParams, shot: DevelopParams, raw: Bool, source: EditKey, parts: Set<EditPart> = EditPart.usual, frame: MaskFrame? = nil,
         face: Int? = nil) {
        self.source = source
        self.parts = parts
        held = parts
        if parts.contains(.light) {
            for d in EditDial.light { values[d] = d.value(p, from: shot) }
        }
        if parts.contains(.detail) {
            // Only what was turned, as the number it was turned to: how much noise there is depends on the photo.
            for d in EditDial.detail where !d.isHome(p, shot) { values[d] = d.value(p, from: shot) }
        }
        // As distances: another film has another grain to start from.
        if parts.contains(.finish) { for d in EditDial.effects(shot: shot) where !d.isHome(p, shot) { values[d.shared] = d.turned(p, from: shot) } }
        if parts.contains(.light), !EditDial.localContrast.isHome(p, shot) { values[.localContrast] = EditDial.localContrast.turned(p, from: shot) }
        if parts.contains(.tone) { tone = p.tone }
        if parts.contains(.layers) { allLayers = CopiedLayers(p.masks, frame: frame) }
        if parts.contains(.finish) { finish = p.finish }
        if parts.contains(.look) { look = .some(p.lookPick) }
        if parts.contains(.crop) { geometry = DevelopParams().withGeometry(of: p) }
        if parts.contains(.retouch) { retouch = p.faces.copied(from: face) }
        if parts.contains(.heal) { spots = p.healSpots }
        if parts.contains(.color) {
            colors = p.colorEdits.map(\.unplaced)
            let dials = EditDial.color(raw: raw, shot: shot)
            for d in dials where d != .temperature { values[d] = d.value(p, from: shot) }
            if raw, !EditDial.temperature.isHome(p, shot) { white = .kelvin(p.temperature, tint: p.tint) }
        }
    }

    private init(parts: Set<EditPart>) {
        source = nil
        self.parts = parts
        held = parts
    }

    /** The same edits, of which a paste takes only [some]. */
    func taking(_ some: Set<EditPart>) -> CopiedEdits {
        var out = self
        out.parts = some.intersection(held)
        return out
    }

    /**
     * [p]'s edits for a preset: free of the photo and of the light it was shot in. [look] is the film the photo has, also when it
     * was shot with it: another photo was shot with another. nil: a JPEG as it is.
     */
    static func forPreset(_ p: DevelopParams, shot: DevelopParams, look: String? = nil, raw: Bool, parts: Set<EditPart>) -> CopiedEdits {
        let from = CopiedEdits(p, shot: shot, raw: raw, source: .package(id: "", frame: 0), parts: parts.filter(\.inPresets))
        var out = CopiedEdits(parts: from.parts)
        out.values = from.values.filter { ![.warmth, .temperature, .tint].contains($0.key) }
        out.tone = from.tone
        out.finish = from.finish
        out.retouch = from.retouch
        out.colors = from.colors
        if from.parts.contains(.look) { out.look = .some(look) }
        if from.parts.contains(.color) { out.white = .shift(mired: 1e6 / p.temperature - 1e6 / shot.temperature, tint: p.tint - shot.tint) }
        return out
    }

    /** How many there are of what can be counted. */
    func count(_ part: EditPart) -> Int? {
        switch part {
        case .heal: spots?.count
        case .layers: allLayers?.layers.count
        // Said only where there are some: Color is more than them.
        case .color: colors.flatMap { $0.isEmpty ? nil : $0.count }
        default: nil
        }
    }

    var hasLab: Bool { parts.contains(.tone) && tone?.hasLab == true || parts.contains(.finish) && finish?.tone.hasLab == true }
    /** Colours of the Color Editor, the photo's or a layer's. */
    var hasColors: Bool {
        parts.contains(.color) && colors?.isEmpty == false || layers?.layers.contains { !$0.adjust.colorEdits.isEmpty } == true
    }

    private var changesWhite: Bool {
        if case let .shift(mired, tint) = white { return mired != 0 || tint != 0 }
        return white != nil || values[.warmth] ?? 0 != 0 || values[.tint] ?? 0 != 0
    }

    /**
     * [p] with the copied parts replaced and everything else as it was. A JPEG's white balance isn't touched: the camera has
     * already put one into the picture. A black and white photo keeps its saturation, or colour would come back.
     * [frame] tells how this photo is framed, for the masks: a pasted crop counts. [baked]: the effects that are in its pixels and aren't put on twice.
     */
    func pasted(on p: DevelopParams, shot: DevelopParams, raw: Bool) -> Result { pasted(on: p, looks: OneLook(shot: shot), raw: raw) }

    func pasted(on p: DevelopParams, looks: any PhotoLooks, raw: Bool, baked: Set<BakedEffect> = [], frame: ((DevelopParams) -> MaskFrame?)? = nil) -> Result {
        var out = Result(params: p)
        var shot = looks.base(p.lookPick)
        if parts.contains(.look), let look {
            let new = looks.base(looks.text(LookPick(look)))
            if new.lookPick != p.lookPick {
                out.params = LookBase.carry(p, from: shot, to: new)
                shot = new
            }
        }
        if parts.contains(.finish), let finish { out.params.finish = finish }
        if parts.contains(.crop), let geometry { out.params = out.params.withGeometry(of: geometry) }
        if parts.contains(.retouch), let retouch { out.params.faces = FaceRetouch(all: retouch, roster: p.faces.roster) }
        if parts.contains(.heal), let spots { out.params.healSpots = spots }
        if parts.contains(.light) {
            for d in EditDial.light { d.set(values[d] ?? 0, on: &out.params, from: shot) }
        }
        if parts.contains(.detail) {
            for d in EditDial.detail { d.set(values[d] ?? d.home(shot), on: &out.params, from: shot) }
        }
        if parts.contains(effectsPart) { for d in EditDial.effects(shot: shot) where !d.isBaked(baked) { d.turn(values[d.shared] ?? 0, on: &out.params, from: shot) } }
        if parts.contains(contrastPart) { EditDial.localContrast.turn(values[.localContrast] ?? 0, on: &out.params, from: shot) }
        if parts.contains(.tone), let tone { out.params.tone = tone }
        if let layers {
            out.params.masks = layers.pasted(on: p.masks, frame: frame?(out.params))
            out.layersFull = layers.added && out.params.masks.count == p.masks.count
        }
        guard parts.contains(.color) else { return out }
        // The photo they came from keeps the places they were picked at.
        if let colors, out.params.colorEdits.map(\.unplaced) != colors { out.params.colorEdits = colors }
        if EditDial.color(raw: raw, shot: shot).contains(.saturation), let v = values[.saturation] {
            EditDial.saturation.set(v, on: &out.params, from: shot)
        }
        guard raw else {
            out.whiteSkipped = changesWhite
            return out
        }
        switch white {
        case let .kelvin(temperature, tint):
            out.params.temperature = temperature
            out.params.tint = tint
        case let .shift(mired, tint):
            let limits = EditDial.temperature.range(from: shot), tints = EditDial.tint.limits
            out.params.temperature = mired == 0 ? shot.temperature
                : min(max(1e6 / max(1e6 / shot.temperature + mired, 1), limits.lowerBound), limits.upperBound)
            out.params.tint = tint == 0 ? shot.tint : min(max(shot.tint + tint, tints.lowerBound), tints.upperBound)
        case nil:
            EditDial.warmth.set(values[.warmth] ?? 0, on: &out.params, from: shot)
            let limits = EditDial.temperature.range(from: shot)
            out.params.temperature = min(max(out.params.temperature, limits.lowerBound), limits.upperBound)
            EditDial.tint.set(values[.tint] ?? 0, on: &out.params, from: shot)
        }
        return out
    }

    /** Another film is told apart without working its develop out. */
    func hasOtherLook(_ p: DevelopParams, looks: any PhotoLooks) -> Bool {
        guard parts.contains(.look), let look else { return false }
        return looks.text(LookPick(look)) != p.lookPick
    }

    /** Works out the develop with the copied film ahead of the paste. Not on the main thread. */
    func warm(_ looks: any PhotoLooks) {
        if parts.contains(.look), let look { _ = looks.base(looks.text(LookPick(look))) }
    }

    // MARK: - A preset's JSON

    /** {"parts": ["light", ...], "effects": true (they are in "finish"; missing: in "detail"), "values": {"exposure": 0.7, ...}, "extras": CopiedExtras' own, "white": {"mired": -30, "tint": 5}, "tone": Tone's own,
     * "finish": Finish's own, "look": "film:portra400@80", none for a photo as shot}. */
    func toJson() -> [String: Any] {
        func num(_ v: Float) -> Double { Double("\(v)") ?? Double(v) }
        var o: [String: Any] = ["parts": parts.map(\.rawValue).sorted()]
        if !effectsInDetail { o["effects"] = true }
        if !values.isEmpty { o["values"] = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, num($0.value)) }) }
        if case let .shift(mired, tint) = white { o["white"] = ["mired": num(mired), "tint": num(tint)] }
        if let tone { o["tone"] = tone.toJson() }
        if let colors { o["colors"] = ColorEdit.toJson(colors) }
        if let finish { o["finish"] = finish.toJson() }
        if let extras { o["extras"] = extras.toJson() }
        if let retouch { o["retouch"] = retouch.toJson() }
        if let look, let text = look { o["look"] = text }
        return o
    }

    /** What a newer version wrote and this one doesn't know is left out; nil when nothing is left. */
    static func parse(_ value: Any?) -> CopiedEdits? {
        guard let o = value as? [String: Any] else { return nil }
        let parts = Set((o["parts"] as? [String] ?? []).compactMap(EditPart.init(rawValue:))).filter(\.inPresets)
        guard !parts.isEmpty else { return nil }
        func num(_ v: Any?) -> Float? { (v as? NSNumber)?.floatValue }
        var out = CopiedEdits(parts: parts)
        out.effectsInDetail = o["effects"] as? Bool != true
        out.extras = CopiedExtras(o["extras"])
        for (k, v) in o["values"] as? [String: Any] ?? [:] {
            if let d = EditDial(rawValue: k), let v = num(v), v.isFinite { out.values[d] = v }
        }
        if parts.contains(.color) {
            if o["colors"] != nil { out.colors = ColorEdit.parse(o["colors"]).map(\.unplaced) }
            let w = o["white"] as? [String: Any]
            out.white = .shift(mired: num(w?["mired"]) ?? 0, tint: num(w?["tint"]) ?? 0)
        }
        if parts.contains(.tone) { out.tone = Tone.parse(o["tone"]) }
        if parts.contains(.finish) { out.finish = Finish.parse(o["finish"]) }
        if parts.contains(.retouch) { out.retouch = FaceValues.parse(o["retouch"]) }
        if parts.contains(.look) { out.look = .some(LookPick(o["look"] as? String)?.text) }
        return out
    }
}

/** The boxes ticked in Copy parts, kept for the next time. What is new since then is as in Copy edits. */
enum CopyPartsChoice {
    private static let key = "editor.copyPartsOff"
    private static let unusual = "editor.copyPartsOn"

    static func load(_ defaults: UserDefaults = .standard) -> Set<EditPart> {
        let off = Set(defaults.stringArray(forKey: key) ?? []), on = Set(defaults.stringArray(forKey: unusual) ?? [])
        return Set(EditPart.allCases.filter { EditPart.usual.contains($0) ? !off.contains($0.rawValue) : on.contains($0.rawValue) })
    }

    static func save(_ parts: Set<EditPart>, _ defaults: UserDefaults = .standard) {
        defaults.set(EditPart.usual.subtracting(parts).map(\.rawValue).sorted(), forKey: key)
        defaults.set(parts.subtracting(EditPart.usual).map(\.rawValue).sorted(), forKey: unusual)
    }
}
