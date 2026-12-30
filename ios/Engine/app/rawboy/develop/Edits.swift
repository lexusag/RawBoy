import Foundation

/**
 * One photo's complete edit as JSON (port of Android's Edits.kt and web's Edits.ts, the same format): what RawBoy
 * Desktop keeps in the photo's XMP sidecar (`rawboy:Develop`, see `XmpSidecar`). Unlike a preset it holds every field:
 * geometry (rotation, flips, straighten, perspective, crop), mask layers with their brush strokes and lens blur, light
 * leaks, lens flares, light effects and censor layers. Only fields that differ from the photo's as-shot defaults are kept: absolute values, but a
 * small sidecar.
 *
 * The web writes a few fields this engine has no counterpart for (heal spots, portrait retouch, luma contrast): they
 * come back in `Decoded.extras` and go out again through `encode(extras:)`, so saving a photo edited on the web doesn't
 * lose them.
 */
public enum Edits {
    public static let format = "rawboy-edit"
    public static let version = 1

    /** Every preset group's fields; masks are written with their strokes (below), not as a preset keeps them. */
    private static let sliders: [String] = (PresetGroup.allCases.flatMap(\.fields) + ["depthFocus"]).filter { $0 != "masks" }

    private static let geometry = [
        "rotation", "flipHorizontal", "flipVertical", "straighten", "perspectiveVertical", "perspectiveHorizontal", "scale",
        "cropLeft", "cropTop", "cropRight", "cropBottom", "masks", "leaks", "filmLeaks", "flares", "censor", "fx",
        "healSpots", "disabled", "tone", "finish", "faces", "filmHalo", "extremeHalation", "colorEdits",
    ]
    private static let known = Set(sliders + geometry)

    /** A decoded edit: the parameters, and the values this engine doesn't know (kept verbatim, JSON objects). */
    public struct Decoded {
        public var params: DevelopParams
        public var extras: [String: Any]
    }

    private static func values(_ p: DevelopParams) -> [String: Any] {
        var out: [String: Any] = [:]
        for f in sliders {
            switch Presets.get(p, f) {
            case let .number(n): out[f] = Masks.num(n)
            case let .text(s): out[f] = s.map { $0 as Any } ?? NSNull()
            case let .flag(b): out[f] = b
            case let .curves(c): out[f] = c.toJson()
            case .layers, .filmLeaks: break
            }
        }
        out["rotation"] = p.rotation
        out["flipHorizontal"] = p.flipHorizontal
        out["flipVertical"] = p.flipVertical
        out["straighten"] = Masks.num(p.straighten)
        out["perspectiveVertical"] = Masks.num(p.perspectiveVertical)
        out["perspectiveHorizontal"] = Masks.num(p.perspectiveHorizontal)
        out["scale"] = Masks.num(p.scale)
        out["cropLeft"] = Masks.num(p.cropLeft)
        out["cropTop"] = Masks.num(p.cropTop)
        out["cropRight"] = Masks.num(p.cropRight)
        out["cropBottom"] = Masks.num(p.cropBottom)
        out["masks"] = Masks.toJson(p.masks, strokes: true)
        out["leaks"] = LightLeaks.toJson(p.leaks)
        out["filmLeaks"] = FilmLeaks.toJson(p.filmLeaks)
        out["flares"] = LensFlares.toJson(p.flares)
        out["censor"] = Censor.toJson(p.censor)
        out["fx"] = LightEffects.toJson(p.fx)
        out["healSpots"] = HealSpots.toJson(p.healSpots)
        out["disabled"] = p.disabledSections.sorted()
        out["tone"] = p.tone.toJson()
        out["colorEdits"] = ColorEdit.toJson(p.colorEdits)
        out["faces"] = p.faces.toJson()
        out["finish"] = p.finish.toJson()
        out["filmHalo"] = Masks.num(p.filmHalo)
        out["extremeHalation"] = p.extremeHalation
        return out
    }

    /** A value's canonical text, to tell whether an edit differs from the default. */
    private static func canonical(_ v: Any?) -> String {
        guard let v, let data = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /**
     * [params] as edits JSON, or nil when they are the photo's [defaults] (nothing to keep); with [keepEmpty] an edit
     * with no values then. [extras] (from `decode`) are written as they came.
     */
    public static func encode(_ params: DevelopParams, defaults: DevelopParams, keepEmpty: Bool = false,
                              extras: [String: Any] = [:]) -> String? {
        let base = values(defaults)
        var changed: [String: Any] = [:]
        for (k, v) in values(params) where canonical(v) != canonical(base[k]) { changed[k] = v }
        for (k, v) in extras where changed[k] == nil && !known.contains(k) { changed[k] = v }
        if changed.isEmpty && !keepEmpty { return nil }
        let json: [String: Any] = ["format": format, "version": version, "values": changed]
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /**
     * Every value of [params], not only what differs from a photo's defaults: a state that stands on its own (how a photo
     * was shot, a keyframe of a series), Camera's black and white fields and the wide colour marks included. `displaySource` and `clipLevel` belong to the file, not to an edit, and are left out.
     */
    public static func encodeFull(_ params: DevelopParams) -> [String: Any] {
        var all = values(params)
        // Only with colours: a record without any stays as it was before the Color Editor.
        if params.colorEdits.isEmpty { all["colorEdits"] = nil }
        all["masks"] = Masks.toFullJson(params.masks)
        all["monoFx"] = params.monoFx
        all["bwFilter"] = params.bwFilter.key
        // Only when on: a record without them is a photo from before wide colour.
        if params.wideColor { all["wideColor"] = true }
        if params.wideFilm { all["wideFilm"] = true }
        if params.labSaturation { all["labSaturation"] = true }
        if let pick = params.lookPick { all["lookPick"] = pick }
        if let imprint = params.imprint?.toJson() { all["imprint"] = imprint }
        return ["format": format, "version": version, "full": true, "values": all]
    }

    /** [json] from `encodeFull` over the file's [defaults]; nil when it isn't one. */
    public static func decodeFull(_ json: [String: Any], defaults: DevelopParams) -> DevelopParams? {
        // The rest is small, and goes through text once more: a file's numbers are read a hair off their short form
        // (0.082340778 as 0.08234077800000002), and what was read would not equal what was saved. Masks have whole strokes in them.
        var rest = json, values = json["values"] as? [String: Any]
        values?["masks"] = nil
        rest["values"] = values
        guard json["full"] as? Bool == true, let data = try? JSONSerialization.data(withJSONObject: rest),
              let d = decodeAll(String(decoding: data, as: UTF8.self), defaults: defaults) else { return nil }
        var p = d.params
        p.masks = Masks.parseFull((json["values"] as? [String: Any])?["masks"])
        p.monoFx = d.extras["monoFx"] as? Bool ?? false
        p.bwFilter = BwFilter.fromKey(d.extras["bwFilter"] as? String) ?? .off
        p.wideColor = d.extras["wideColor"] as? Bool ?? false
        p.wideFilm = d.extras["wideFilm"] as? Bool ?? false
        p.labSaturation = d.extras["labSaturation"] as? Bool ?? false
        p.lookPick = d.extras["lookPick"] as? String
        p.imprint = Imprint.parse(d.extras["imprint"])
        // The same state read twice is the same edit: ids aren't kept, and new ones would tell the two apart.
        for i in p.filmLeaks.indices { p.filmLeaks[i].id = "leak-\(i)" }
        return p
    }

    /**
     * The photo's [defaults] with the edits in [text]; fields missing from it (unedited, or newer than the RawBoy that
     * wrote it) keep their defaults and values of the wrong type are skipped. nil when [text] isn't RawBoy edits.
     */
    public static func decode(_ text: String, defaults: DevelopParams) -> DevelopParams? {
        decodeAll(text, defaults: defaults)?.params
    }

    /** As `decode`, keeping the values this engine doesn't know (web-only fields) for `encode(extras:)`. */
    public static func decodeAll(_ text: String, defaults: DevelopParams) -> Decoded? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        guard json["format"] as? String == format else { return nil }
        let v = json["values"] as? [String: Any] ?? [:]
        var p = defaults
        for f in sliders {
            guard let raw = v[f] else { continue }
            let value: PresetValue
            if f == "curves" {
                guard let c = ToneCurves.parse(raw) else { continue }
                value = .curves(c)
            } else if raw is NSNull {
                value = .text(nil)
            } else if let n = raw as? NSNumber {
                value = CFGetTypeID(n) == CFBooleanGetTypeID() ? .flag(n.boolValue) : .number(n.floatValue)
            } else if let s = raw as? String {
                value = .text(s)
            } else {
                continue
            }
            p = Presets.set(p, f, value)
        }
        func number(_ k: String) -> NSNumber? {
            guard let n = v[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return n
        }
        func f(_ k: String, _ lo: Float, _ hi: Float) -> Float? {
            guard let n = number(k), n.floatValue.isFinite else { return nil }
            return n.floatValue.clamped(lo, hi)
        }
        let left = f("cropLeft", 0, 1) ?? p.cropLeft
        let top = f("cropTop", 0, 1) ?? p.cropTop
        let right = f("cropRight", 0, 1) ?? p.cropRight
        let bottom = f("cropBottom", 0, 1) ?? p.cropBottom
        let cropOk = right > left && bottom > top
        if let n = number("rotation"), n.doubleValue.isFinite {
            // The remainder is taken in Double (exact, same sign rule as Int's %): Int(1e300) would trap on a
            // damaged or hand-edited sidecar.
            p.rotation = ((Int(n.doubleValue.rounded().truncatingRemainder(dividingBy: 4)) % 4) + 4) % 4
        }
        p.flipHorizontal = v["flipHorizontal"] as? Bool ?? p.flipHorizontal
        p.flipVertical = v["flipVertical"] as? Bool ?? p.flipVertical
        p.straighten = f("straighten", -45, 45) ?? p.straighten
        p.perspectiveVertical = f("perspectiveVertical", -100, 100) ?? p.perspectiveVertical
        p.perspectiveHorizontal = f("perspectiveHorizontal", -100, 100) ?? p.perspectiveHorizontal
        p.scale = f("scale", 100, 200) ?? p.scale
        p.filmHalo = f("filmHalo", 0, 100) ?? p.filmHalo
        p.extremeHalation = v["extremeHalation"] as? Bool ?? p.extremeHalation
        if cropOk {
            p.cropLeft = left
            p.cropTop = top
            p.cropRight = right
            p.cropBottom = bottom
        }
        if v["masks"] != nil { p.masks = Masks.parseLayers(v["masks"], strokes: true) }
        if v["leaks"] != nil { p.leaks = LightLeaks.parseLeaks(v["leaks"]) }
        if v["filmLeaks"] != nil { p.filmLeaks = FilmLeaks.parseLeaks(v["filmLeaks"]) }
        if v["flares"] != nil { p.flares = LensFlares.parse(v["flares"]) }
        if v["censor"] != nil { p.censor = Censor.parse(v["censor"]) }
        if v["fx"] != nil { p.fx = LightEffects.parseEffects(v["fx"]) }
        if v["healSpots"] != nil { p.healSpots = HealSpots.parse(v["healSpots"]) }
        if v["tone"] != nil { p.tone = Tone.parse(v["tone"]) }
        if v["colorEdits"] != nil { p.colorEdits = ColorEdit.parse(v["colorEdits"]) }
        if v["faces"] != nil { p.faces = FaceRetouch.parse(v["faces"]) }
        if v["finish"] != nil { p.finish = Finish.parse(v["finish"]) }
        if let ids = v["disabled"] as? [String] { p.disabledSections = Set(ids.filter { EditSection(rawValue: $0) != nil }) }
        return Decoded(params: p, extras: v.filter { !known.contains($0.key) })
    }
}
