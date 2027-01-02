import Foundation

/**
 * Groups of sliders a preset can hold. Geometry (rotation, flips, straighten, crop) belongs to one photo and is
 * never part of a preset. [key] is the name in preset files (shared with Android's Presets.kt and web's Presets.ts).
 */
public enum PresetGroup: String, CaseIterable, Sendable {
    case light, whiteBalance, curves, color, detail, denoise, retouch, healing, lut, lens, masks, leaks

    public var key: String { rawValue }

    public var label: String {
        switch self {
        case .light: "Light"
        case .whiteBalance: "White balance"
        case .curves: "Curves"
        case .color: "Colour"
        case .detail: "Detail"
        case .denoise: "Denoise & sharpening"
        case .retouch: "Retouch"
        case .healing: "Healing (found on each photo)"
        case .lut: "LUT"
        case .lens: "Lens"
        case .masks: "Masks (gradients only)"
        case .leaks: "Light leaks (generated)"
        }
    }

    public var fields: [String] {
        switch self {
        // The film fields belong to the tone mapper: Film is its fourth choice (film != nil).
        case .light: ["toneMapper", "film", "filmAmount", "filmGrain", "halation",
                      "exposure", "contrast", "lumaContrast", "highlights", "shadows", "whites", "blacks"]
        case .whiteBalance: ["temperature", "tint"]
        case .curves: ["curves"]
        case .color: ["saturation", "channelOrder", "redHue", "redPurity", "greenHue", "greenPurity", "blueHue", "bluePurity",
                      "tintHue", "tintPurity"]
        case .detail: ["localContrast", "highpassContrast", "grain", "grainSize", "grainRoughness", "grainColor", "bloom",
                       "anamorphic", "anamorphicColor", "anamorphicGhosts", "depthBlur", "depthFalloff", "depthEdge"]
        // Its own group, off by default: RawBoy Auto measures denoise and sharpening on each photo (its ISO and noise),
        // and a preset overrides that only when it holds this group.
        case .denoise: ["denoise", "colorDenoise", "aiDenoise", "sharpening"]
        case .retouch: ["skinRetouch", "portraitRetouch", "retouchBlemishes", "retouchSkinEven", "retouchRedness", "retouchUnderEye", "retouchLines", "retouchShine"]
        case .healing: ["blemishRemoval", "bumpRemoval"]
        case .lut: ["lut", "lutAmount"]
        case .lens: ["lensProfile", "lensDistortion", "lensAnamorphic", "lensFisheye", "lensFisheyeFov", "lensFisheyeAuto", "lensFisheyeCircle", "lensFisheyeX", "lensFisheyeY", "lensCrop", "caRed", "caBlue", "vignetteAmount", "vignetteMidpoint"]
        case .masks: ["masks"]
        case .leaks: ["filmLeaks"]
        }
    }

    public static func ofKey(_ key: String) -> PresetGroup? { PresetGroup(rawValue: key) }

    /**
     * What the save dialog ticks first: lens corrections are usually specific to one camera and lens, masks to one
     * composition, denoise to one photo's noise (Auto measures it per photo), and Detail (grain, bloom, flare) is a look
     * rather than a correction, so it is a deliberate choice.
     */
    public static let defaultGroups: Set<PresetGroup> = Set(allCases).subtracting([.lens, .masks, .denoise, .detail, .leaks])
}

/** A stored field value: a number, an optional string (LUT id, tone mapper), a switch, mask layers, film leaks or curves. */
public enum PresetValue: Equatable, Sendable {
    case number(Float)
    case text(String?)
    case flag(Bool)
    case layers([MaskLayer])
    case filmLeaks([FilmLeak])
    case curves(ToneCurves)
}

/**
 * A named set of slider values. [values] holds only the fields of [groups] (by DevelopParams property name);
 * applying it overrides those and leaves everything else as it is. [id] is local to one device. [lens] is the lens
 * name of the photo it was saved on ("" = the file names none), nil for presets from before it was recorded.
 */
public struct Preset: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public let groups: Set<PresetGroup>
    public let values: [String: PresetValue]
    public let lens: String?

    public init(id: String, name: String, groups: Set<PresetGroup>, values: [String: PresetValue], lens: String? = nil) {
        self.id = id
        self.name = name
        self.groups = groups
        self.values = values
        self.lens = lens
    }

    /**
     * A lens preset holds the Lens group alone: RawBoy Auto keeps it for photos taken with [lens] and applies it on top
     * of their look (or RawBoy preset), changing only the lens corrections.
     */
    public var isLensPreset: Bool { groups == [.lens] }

    /**
     * The preset makes photos black and white: Saturation -100, or a bundled monochrome LUT at full strength (and no
     * film stock, which drops the LUT). Preset lists show these in their own section.
     */
    public var isMonochrome: Bool {
        if case let .number(s) = values["saturation"], s <= -100 { return true }
        if case let .text(film) = values["film"], film != nil { return false }
        guard case let .text(lut) = values["lut"], Looks.isMonochromeLut(lut) else { return false }
        if case let .number(amount) = values["lutAmount"] { return amount >= 100 }
        return true
    }
}

/** Capturing, applying and the JSON file format of Presets (mirrored in Android's Presets.kt and web's Presets.ts). */
public enum Presets {
    public static let format = "rawboy-preset"
    public static let version = 1

    /**
     * [presets] in sections for a list: colour ones, then black and white ones (Preset.isMonochrome) under their own
     * heading. With no black and white preset there is one section without a heading (nil).
     */
    public static func sections(_ presets: [Preset]) -> [(label: String?, presets: [Preset])] {
        let mono = presets.filter(\.isMonochrome)
        if mono.isEmpty { return [(nil, presets)] }
        let color = presets.filter { !$0.isMonochrome }
        return (color.isEmpty ? [] : [("Colour", color)]) + [("Black & white", mono)]
    }

    /**
     * [presets] by what they hold, for Pro's list: Lens (lens presets), Detail (only the Detail and Denoise &
     * sharpening groups) and Mixed (everything else). Empty types are left out.
     */
    public static func typeSections(_ presets: [Preset]) -> [(label: String, presets: [Preset])] {
        func type(_ p: Preset) -> String {
            if p.isLensPreset { return "Lens" }
            return !p.groups.isEmpty && p.groups.isSubset(of: [.detail, .denoise]) ? "Detail" : "Mixed"
        }
        return ["Lens", "Detail", "Mixed"]
            .map { label in (label: label, presets: presets.filter { type($0) == label }) }
            .filter { !$0.presets.isEmpty }
    }

    public static func capture(_ name: String, _ params: DevelopParams, _ groups: Set<PresetGroup>, lens: String? = nil) -> Preset {
        var values: [String: PresetValue] = [:]
        for g in PresetGroup.allCases where groups.contains(g) {
            for f in g.fields { values[f] = get(params, f) }
        }
        return Preset(
            id: newId(), name: name.trimmingCharacters(in: .whitespaces), groups: groups, values: values,
            lens: lens?.trimmingCharacters(in: .whitespaces)
        )
    }

    /**
     * A lens preset ([Preset.isLensPreset]) of [params]' lens corrections for the lens named [lens], called [name] (by
     * default after the lens, or "Lens preset" when the file names none). Manual lenses record no name: their presets
     * are named by hand and picked in Auto ([chosenLensPreset]).
     */
    public static func captureLens(_ params: DevelopParams, lens: String, name: String? = nil) -> Preset {
        let lens = lens.trimmingCharacters(in: .whitespaces)
        let given = (name ?? lens).trimmingCharacters(in: .whitespaces)
        return capture(given.isEmpty ? (lens.isEmpty ? "Lens preset" : lens) : given, params, [.lens], lens: lens.isEmpty ? nil : lens)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func isBlank(_ s: String?) -> Bool { (s ?? "").trimmingCharacters(in: .whitespaces).isEmpty }

    /** Whether [preset] was made for the lens named [lens]: same name, ignoring case and outer spaces; never a blank one. */
    public static func isFor(_ preset: Preset, lens: String) -> Bool {
        guard !isBlank(lens), let l = preset.lens else { return false }
        return same(l, lens)
    }

    /**
     * The lens preset among [presets] for the lens named [lens] (the last one when there are several); nil if none or
     * the file names no lens (a manual lens: its presets are picked by hand, [chosenLensPreset]).
     */
    public static func lensPresetFor(_ presets: [Preset], lens: String) -> Preset? {
        presets.last { $0.isLensPreset && isFor($0, lens: lens) }
    }

    /** [chosenLensPreset]'s choice for "no lens preset". */
    public static let noLensPreset = "none"

    /**
     * The lens preset a photo taken with [lens] gets for [choice]: nil = by its lens ([lensPresetFor]),
     * [noLensPreset] = none, else the lens preset with that id (none if it was removed).
     */
    public static func chosenLensPreset(_ presets: [Preset], choice: String?, lens: String) -> Preset? {
        guard let choice else { return lensPresetFor(presets, lens: lens) }
        if choice == noLensPreset { return nil }
        return presets.first { $0.isLensPreset && $0.id == choice }
    }

    /**
     * [reloaded] (lens presets read from a file again) under the ids [known] has for them. A preset file holds no ids
     * ([decode] makes fresh ones), and a picked lens preset is remembered by id. The same lens and name is the same
     * preset; else one of the same lens and settings (a rename). The rest keep their new ids.
     */
    public static func keepingLensPresetIds(_ reloaded: [Preset], from known: [Preset]) -> [Preset] {
        var list = reloaded
        var free = known
        var matched = Set<Int>()
        func match(_ isSame: (Preset, Preset) -> Bool) {
            for i in list.indices where !matched.contains(i) {
                guard let j = free.firstIndex(where: { same($0.lens ?? "", list[i].lens ?? "") && isSame($0, list[i]) }) else { continue }
                list[i].id = free.remove(at: j).id
                matched.insert(i)
            }
        }
        match { same($0.name, $1.name) }
        match { $0.groups == $1.groups && $0.values == $1.values }
        return list
    }

    /**
     * [presets] with [lensPreset] in place of the one it updates, keeping its id and position; else added at the end.
     * It updates the one of the same name for the same lens (or for no lens, as manual lenses record), so one photo can
     * save several named lens presets side by side.
     */
    public static func putLensPreset(_ presets: [Preset], _ lensPreset: Preset) -> [Preset] {
        let lens = lensPreset.lens ?? ""
        guard let i = presets.lastIndex(where: {
            $0.isLensPreset && (isBlank(lens) ? isBlank($0.lens) : isFor($0, lens: lens)) && same($0.name, lensPreset.name)
        }) else {
            return presets + [lensPreset]
        }
        var list = presets
        var replaced = lensPreset
        replaced.id = presets[i].id
        list[i] = replaced
        return list
    }

    /**
     * [preset] without its Denoise & sharpening group (nil when nothing else is left); [preset] itself when it has
     * none. RawBoy Auto's "Auto denoise all" uses it so the measured values win again. Port of web's withoutDenoise.
     */
    public static func withoutDenoise(_ preset: Preset) -> Preset? {
        guard preset.groups.contains(.denoise) else { return preset }
        let groups = preset.groups.subtracting([.denoise])
        if groups.isEmpty { return nil }
        let values = preset.values.filter { !PresetGroup.denoise.fields.contains($0.key) }
        return Preset(id: preset.id, name: preset.name, groups: groups, values: values, lens: preset.lens)
    }

    /**
     * [copied] with [own]'s Lens group in place of its own (none when [own] has none); nil when nothing is left.
     * RawBoy Auto's "Copy previous" uses it, so a photo keeps its lens corrections. Port of web's keepingLens.
     */
    public static func keepingLens(_ copied: Preset?, _ own: Preset?) -> Preset? {
        let fields = PresetGroup.lens.fields
        guard let lens = own, lens.groups.contains(.lens) else {
            guard let copied, copied.groups.contains(.lens) else { return copied }
            let groups = copied.groups.subtracting([.lens])
            if groups.isEmpty { return nil }
            let values = copied.values.filter { !fields.contains($0.key) }
            return Preset(id: copied.id, name: copied.name, groups: groups, values: values, lens: copied.lens)
        }
        let values = lens.values.filter { fields.contains($0.key) }
        guard let base = keepingLens(copied, nil) else {
            return Preset(id: lens.id, name: lens.name, groups: [.lens], values: values, lens: lens.lens)
        }
        return Preset(id: base.id, name: base.name, groups: base.groups.union([.lens]),
                      values: base.values.merging(values) { _, own in own }, lens: base.lens)
    }

    /** True when [params] hold per-photo brush work (healing brush strokes, Censor layers, brush mask layers, or strokes on a mask). */
    public static func hasBrush(_ params: DevelopParams) -> Bool {
        !params.healSpots.isEmpty || !params.censor.isEmpty || params.masks.contains { $0.shape.isBrush || !$0.strokes.isEmpty }
    }

    /** [params] with the preset's stored fields; fields it doesn't hold (or doesn't know) stay. */
    public static func apply(_ preset: Preset, _ params: DevelopParams) -> DevelopParams {
        preset.values.reduce(params) { set($0, $1.key, $1.value) }
    }

    public static func newId() -> String { UUID().uuidString.lowercased() }

    static func toJson(_ p: Preset) -> [String: Any] {
        var values: [String: Any] = [:]
        for (k, v) in p.values {
            switch v {
            // Floats via their shortest decimal, so 0.1 is written as 0.1, not 0.10000000149011612.
            case let .number(f): values[k] = Masks.num(f)
            case let .text(s): values[k] = s ?? NSNull()
            case let .flag(b): values[k] = b
            case let .layers(l): values[k] = Masks.toJson(l)
            case let .filmLeaks(fl): values[k] = FilmLeaks.toJson(fl)
            case let .curves(c): values[k] = c.toJson()
            }
        }
        var json: [String: Any] = [
            "format": format, "version": version, "name": p.name,
            "groups": PresetGroup.allCases.filter { p.groups.contains($0) }.map(\.key),
            "values": values,
        ]
        if let lens = p.lens { json["lens"] = lens }
        return json
    }

    /** One preset as an object, several as an array (what "Export all" writes). */
    public static func encode(_ presets: [Preset]) -> String {
        let object: Any = presets.count == 1 ? toJson(presets[0]) : presets.map(toJson)
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public struct DecodeError: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    /**
     * Presets in [text] (an object or an array of them), each with a fresh id. Unknown groups and
     * fields are skipped, so files from newer versions still load. Throws on text that isn't a preset file.
     */
    public static func decode(_ text: String) throws -> [Preset] {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else {
            throw DecodeError(message: "Not a RawBoy preset")
        }
        let objects: [Any] = (json as? [Any]) ?? [json]
        return try objects.map { o in
            guard let o = o as? [String: Any] else { throw DecodeError(message: "Not a RawBoy preset") }
            return try fromJson(o)
        }
    }

    private static func fromJson(_ o: [String: Any]) throws -> Preset {
        guard o["format"] as? String == format else { throw DecodeError(message: "Not a RawBoy preset") }
        var groups = Set(((o["groups"] as? [Any]) ?? []).compactMap { ($0 as? String).flatMap(PresetGroup.ofKey) })
        let v = o["values"] as? [String: Any] ?? [:]
        if groups.contains(.retouch) && v["blemishRemoval"] != nil { groups.insert(.healing) }
        // Before denoise had its own group it was part of Detail. A preset with Detail but no Light (a denoise or grain
        // preset) keeps its denoise; one with Light leaves denoise to Auto, as it did (web's Presets.ts does the same).
        let oldDetail = groups.contains(.detail) && !groups.contains(.denoise)
            && PresetGroup.denoise.fields.contains { v[$0] != nil }
        if oldDetail && !groups.contains(.light) { groups.insert(.denoise) }
        var values: [String: PresetValue] = [:]
        for f in groups.flatMap(\.fields) {
            guard let raw = v[f] else { continue }
            if f == "masks" {
                values[f] = .layers(Masks.parseLayers(raw))
            } else if f == "filmLeaks" {
                values[f] = .filmLeaks(FilmLeaks.parseLeaks(raw))
            } else if f == "curves" {
                if let c = ToneCurves.parse(raw) { values[f] = .curves(c) }
            } else if raw is NSNull {
                values[f] = .text(nil)
            } else if let n = raw as? NSNumber {
                values[f] = CFGetTypeID(n) == CFBooleanGetTypeID() ? .flag(n.boolValue) : .number(n.floatValue)
            } else if let s = raw as? String {
                values[f] = .text(s)
            }
        }
        // Presets from before the separate colour denoise had one denoise for both: colour follows it.
        if values["denoise"] != nil, groups.contains(where: { $0.fields.contains("colorDenoise") }), v["colorDenoise"] == nil {
            values["colorDenoise"] = .text(nil)
        }
        let name = (o["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        return Preset(id: newId(), name: name.isEmpty ? "Preset" : name, groups: groups, values: values, lens: o["lens"] as? String)
    }

    private static let numberFields: [String: WritableKeyPath<DevelopParams, Float>] = [
        "exposure": \.exposure, "contrast": \.contrast, "lumaContrast": \.lumaContrast, "highlights": \.highlights, "shadows": \.shadows,
        "whites": \.whites, "blacks": \.blacks, "temperature": \.temperature, "tint": \.tint,
        "saturation": \.saturation, "redHue": \.redHue, "redPurity": \.redPurity, "greenHue": \.greenHue,
        "greenPurity": \.greenPurity, "blueHue": \.blueHue, "bluePurity": \.bluePurity, "tintHue": \.tintHue,
        "tintPurity": \.tintPurity, "denoise": \.denoise, "aiDenoise": \.aiDenoise, "sharpening": \.sharpening, "localContrast": \.localContrast,
        "highpassContrast": \.highpassContrast, "grain": \.grain, "grainSize": \.grainSize,
        "grainRoughness": \.grainRoughness, "grainColor": \.grainColor, "bloom": \.bloom,
        "anamorphic": \.anamorphic, "depthBlur": \.depthBlur, "depthFocus": \.depthFocus, "depthFalloff": \.depthFalloff,
        "depthEdge": \.depthEdge, "skinRetouch": \.skinRetouch,
        "blemishRemoval": \.blemishRemoval, "bumpRemoval": \.bumpRemoval, "portraitRetouch": \.portraitRetouch,
        "retouchBlemishes": \.retouchBlemishes, "retouchSkinEven": \.retouchSkinEven,
        "retouchRedness": \.retouchRedness, "retouchUnderEye": \.retouchUnderEye,
        "retouchLines": \.retouchLines, "retouchShine": \.retouchShine, "lutAmount": \.lutAmount, "lensDistortion": \.lensDistortion,
        "lensAnamorphic": \.lensAnamorphic, "lensFisheye": \.lensFisheye, "lensFisheyeFov": \.lensFisheyeFov,
        "lensFisheyeCircle": \.lensFisheyeCircle, "lensFisheyeX": \.lensFisheyeX, "lensFisheyeY": \.lensFisheyeY, "lensCrop": \.lensCrop, "caRed": \.caRed, "caBlue": \.caBlue,
        "vignetteAmount": \.vignetteAmount, "vignetteMidpoint": \.vignetteMidpoint,
        "filmAmount": \.filmAmount, "filmGrain": \.filmGrain, "halation": \.halation,
    ]

    static func get(_ p: DevelopParams, _ field: String) -> PresetValue {
        switch field {
        case "toneMapper": .text(p.toneMapper.key)
        case "channelOrder": .text(p.channelOrder.key)
        case "anamorphicColor": .text(p.anamorphicColor.key)
        case "lut": .text(p.lut)
        case "film": .text(p.film)
        case "lensProfile": .flag(p.lensProfile)
        case "lensFisheyeAuto": .flag(p.lensFisheyeAuto)
        case "anamorphicGhosts": .flag(p.anamorphicGhosts)
        case "colorDenoise": p.colorDenoise.map { PresetValue.number($0) } ?? .text(nil)
        case "masks": .layers(Masks.forPreset(p.masks))  // strokes stay with the photo
        case "filmLeaks": .filmLeaks(p.filmLeaks)
        case "curves": .curves(p.curves)
        default: .number(p[keyPath: numberFields[field]!])
        }
    }

    /** A value of the wrong type (a hand-edited file) leaves the field unchanged. */
    static func set(_ p: DevelopParams, _ field: String, _ value: PresetValue) -> DevelopParams {
        var out = p
        switch (field, value) {
        case let ("lut", .text(s)): out.lut = s.map(RetiredLooks.lut)
        case let ("film", .text(s)): out.film = s.map(RetiredLooks.stock)
        case let ("lensProfile", .flag(b)): out.lensProfile = b
        case let ("lensFisheyeAuto", .flag(b)): out.lensFisheyeAuto = b
        case let ("anamorphicGhosts", .flag(b)): out.anamorphicGhosts = b
        case let ("colorDenoise", .number(n)): if n.isFinite { out.colorDenoise = n }
        case ("colorDenoise", .text(.none)): out.colorDenoise = nil
        case let ("curves", .curves(c)): out.curves = c
        case let ("toneMapper", .text(s)): if let t = ToneMapper.fromKey(s) { out.toneMapper = t }
        case let ("channelOrder", .text(s)): if let o = ChannelOrder.fromKey(s) { out.channelOrder = o }
        case let ("anamorphicColor", .text(s)): if let c = AnamorphicColor.fromKey(s) { out.anamorphicColor = c }
        case let ("masks", .layers(layers)):
            // Fresh ids, so two photos never share a layer id; existing brush layers belong to the photo and stay.
            let brush = p.masks.filter(\.shape.isBrush)
            let incoming = layers.filter { !$0.shape.isBrush }
                .prefix(max(0, Masks.maxLayers - brush.count))
                .map { var l = $0; l.id = Masks.newId(); return l }
            out.masks = brush + incoming
        case let ("filmLeaks", .filmLeaks(fl)):
            out.filmLeaks = fl.prefix(FilmLeaks.maxLeaks).map { var l = $0; l.id = Masks.newId(); return l }
        case let (f, .number(n)): if n.isFinite, let kp = numberFields[f] { out[keyPath: kp] = n }
        default: break
        }
        return out
    }
}
