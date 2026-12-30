import Foundation
import os
import RawBoyEngine

/**
 * How a photo was shot, kept beside its DNG: every value of the camera's own develop, how the file is rendered besides
 * them, and the look as it was picked. "As shot" and Revert in the editor come from this, whatever the camera's settings
 * are by then. A photo shot as Pure RAW was never developed: its record has the pick alone, and [params] are worked out
 * and added the first time it is opened. Pure Foundation and the engine's own JSON.
 */
struct CaptureRecipe {
    private static let log = Logger(subsystem: "app.rawboy", category: "PhotoEdit")
    static let format = "rawboy-capture"
    static let version = 1

    /** The look as picked in the camera. */
    struct Pick: Codable, Equatable {
        var lookId: String
        var strength: Float
        var exposureEv: Float
        var warmth: Float = 0
        var film: Bool
        var mono: Bool
        /** B&W's colour filter (BwFilter.key). */
        var filter: String = BwFilter.off.key
        var grain: Bool = true
        var drCurve: Bool = true
        var extremeHalation: Bool = false

        init(lookId: String, strength: Float, exposureEv: Float, warmth: Float = 0, film: Bool, mono: Bool,
             filter: String = BwFilter.off.key, grain: Bool = true, drCurve: Bool = true, extremeHalation: Bool = false) {
            self.lookId = lookId
            self.strength = strength
            self.exposureEv = exposureEv
            self.warmth = warmth
            self.film = film
            self.mono = mono
            self.filter = filter
            self.grain = grain
            self.drCurve = drCurve
            self.extremeHalation = extremeHalation
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            lookId = try c.decode(String.self, forKey: .lookId)
            strength = try c.decode(Float.self, forKey: .strength)
            exposureEv = try c.decode(Float.self, forKey: .exposureEv)
            warmth = try c.decodeIfPresent(Float.self, forKey: .warmth) ?? 0
            film = try c.decode(Bool.self, forKey: .film)
            mono = try c.decode(Bool.self, forKey: .mono)
            filter = try c.decodeIfPresent(String.self, forKey: .filter) ?? BwFilter.off.key
            grain = try c.decodeIfPresent(Bool.self, forKey: .grain) ?? true
            drCurve = try c.decodeIfPresent(Bool.self, forKey: .drCurve) ?? true
            extremeHalation = try c.decodeIfPresent(Bool.self, forKey: .extremeHalation) ?? false
        }
    }

    /** What the camera did to the exposure of a raw it hasn't developed. */
    struct Exposure: Codable, Equatable {
        /** EV the raw got over AE's metering, what DR took away included. */
        var captureEv: Float = 0
        /** The DR level the tone curve goes with. */
        var drEv: Float = 0
        /** The develop's exposure held by AE LOCK or by ISO and shutter set by hand, for a raw at AE's metering. */
        var lockedEv: Float?
        /** ISO and shutter by hand: a frame made dark on purpose keeps its shadows. */
        var byHand = false
    }

    /** What a shot saved without a develop (Pure RAW) would have got besides its look: put on it when it is first opened. */
    struct Undeveloped: Codable, Equatable {
        /** FrameAspect's own text. */
        var aspect = FrameAspect.full.rawValue
        var digitalZoom: Float = 1
        /** The shot was to get a random light leak: which. */
        var leakSeed: Double?
        var shortSideSprockets = false
        var imprint: Imprint?

        /** [p] with it, for a photo [width] x [height]. */
        func applied(to p: DevelopParams, width: Int, height: Int) -> DevelopParams {
            let zoom = digitalZoom.isFinite ? max(digitalZoom, 1) : 1
            let cut = FrameAspect.cropRect(FrameAspect(rawValue: aspect) ?? .full, width: width, height: height, digitalZoom: zoom)
            var p = p.withCrop(CropRect(cut.left, cut.top, cut.right, cut.bottom))
            if let leakSeed {
                p.filmLeaks = [FilmLeaks.shot(seed: leakSeed, width: width, height: height, crop: p.crop, shortSideSprockets: shortSideSprockets)]
            }
            p.imprint = Imprint.parse(imprint?.toJson())
            return p
        }
    }

    /**
     * Versions of the develop's functions when this was written. A function that later renders the same values differently
     * gets a higher number, and older records keep asking for the old one.
     */
    static let functions: [String: Int] = {
        var f = ["develop": 1, "look": 1, "film": 1, "grain": 1, "denoise": 1, "localTone": 1, "drCurve": 1, "tone": 1, "layers": 1, "finish": 1, wide: 1]
        if wideFilmDefault { f[wideFilm] = 1 }
        if labSaturationDefault { f[labSaturation] = 1 }
        return f
    }()

    /** The curves of Lab, only in the marks of edits that have them: a version without them would leave them out (PhotoEditStore.isNewer). */
    static let lab = "labCurves"

    /** A frame or stamp of its own, or a leak turned down: the same, only where there is one. */
    static let effects = "effects"

    /** Colours of the Color Editor, only where there are some: a version without it would leave them out. */
    static let colors = "colorEdits"

    /** The marks of an edit. */
    static func functions(of p: DevelopParams) -> [String: Int] {
        var marks = functions(withLab: p.tone.hasLab || p.finish.tone.hasLab || p.masks.contains { $0.adjust.tone.hasLab },
                              withColors: !p.colorEdits.isEmpty || p.masks.contains { !$0.adjust.colorEdits.isEmpty })
        if p.imprint != nil || p.filmLeaks.contains(where: { $0.strength != 100 }) { marks[effects] = 1 }
        return marks
    }

    static func functions(withLab: Bool, withColors: Bool = false) -> [String: Int] {
        var marks = functions
        if withLab { marks[lab] = 1 }
        if withColors { marks[colors] = 1 }
        return marks
    }

    /** All this version can render. */
    private static let known = functions.merging([wideFilm: 1, labSaturation: 1, lab: 1, effects: 1, colors: 1]) { a, _ in a }
    static func isNewer(_ marks: [String: Int]) -> Bool { marks.contains { $0.value > known[$0.key] ?? 0 } }

    /** Wide colour (DevelopParams.wideColor): photos whose record doesn't have it keep the sRGB develop they were made with. */
    static let wide = "wideColor"
    /** The marks for a develop worked out from this record. Once there is a [state], the state's own count. */
    var isWide: Bool { functions[Self.wide] != nil }
    var isWideFilm: Bool { functions[Self.wideFilm] != nil }

    /**
     * Films print through their Display P3 tables (DevelopParams.wideFilm). They shift ordinary colours a little: the owner picked
     * them for new photos ([wideFilmDefault]) from pictures side by side, and each photo remembers which it was made with.
     */
    static let wideFilm = "wideFilm"
    static let wideFilmDefault = true

    /** Saturation in OKLab (DevelopParams.labSaturation), for new photos: the owner picked it from pictures side by side (2026-12-24). */
    static let labSaturation = "labSaturation"
    static let labSaturationDefault = true
    var isLabSaturation: Bool { functions[Self.labSaturation] != nil }

    /** For a raw nobody recorded, opened for the first time: taken before there were records, so before wide colour. */
    static func unrecorded(pick: Pick, context: RenderContext) -> CaptureRecipe {
        var r = CaptureRecipe(date: Date(), pick: pick, context: context)
        r.functions[wide] = nil
        r.functions[wideFilm] = nil
        r.functions[labSaturation] = nil
        return r
    }

    var date: Date
    var pick: Pick
    var context: RenderContext
    var exposure = Exposure()
    var functions = Self.functions
    /** `Edits.encodeFull` of the develop; nil until a Pure RAW is first opened. */
    var state: [String: Any]?
    /** What a frame or stamp added later can say of the shot. */
    var facts: ImprintFacts?
    /** Only while there is no [state]. */
    var undeveloped: Undeveloped?

    /** The develop the photo was saved with, over the opened file's own [defaults]; nil when it wasn't developed. */
    func params(_ defaults: DevelopParams) -> DevelopParams? { state.flatMap { Edits.decodeFull($0, defaults: defaults) } }

    func json() throws -> Data {
        func object<T: Encodable>(_ v: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) }
        var o: [String: Any] = [
            "format": Self.format, "version": Self.version, "date": date.timeIntervalSince1970, "functions": functions,
            "pick": try object(pick), "render": try object(context), "exposure": try object(exposure),
        ]
        o["state"] = state
        if let facts { o["facts"] = try object(facts) }
        if let undeveloped, state == nil { o["undeveloped"] = try object(undeveloped) }
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }

    /**
     * Puts a copy into the shot's DNG, for when the app's own record is gone (a new phone, the app installed again). It has the look and
     * the develop's numbers, and of the shot only what the file's EXIF says too: no place, no names. Without the copy the DNG is as good.
     */
    func put(into dng: URL) {
        do {
            if try !DngTags.setAppData(json(), in: dng) { Self.log.notice("\(dng.lastPathComponent, privacy: .public): no copy of the record in it") }
        } catch {
            Self.log.error("\(dng.lastPathComponent, privacy: .public): copy of the record: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func read(from dng: URL) -> CaptureRecipe? { DngTags.appData(dng).flatMap(parse) }

    static func parse(_ data: Data) -> CaptureRecipe? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["format"] as? String == format else { return nil }
        func read<T: Decodable>(_ key: String, _ type: T.Type) -> T? {
            guard let v = o[key] as? [String: Any], let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
            return try? JSONDecoder().decode(type, from: d)
        }
        guard let pick = read("pick", Pick.self), let context = read("render", RenderContext.self) else { return nil }
        return CaptureRecipe(date: Date(timeIntervalSince1970: (o["date"] as? NSNumber)?.doubleValue ?? 0), pick: pick, context: context,
                             exposure: read("exposure", Exposure.self) ?? Exposure(), functions: o["functions"] as? [String: Int] ?? [:],
                             state: o["state"] as? [String: Any],
                             facts: read("facts", ImprintFacts.self), undeveloped: read("undeveloped", Undeveloped.self))
    }
}
