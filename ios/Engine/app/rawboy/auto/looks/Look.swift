import Foundation

/**
 * A film look: one of the bundled LUTs plus adjustments added on top of the auto
 * develop. Deltas are in slider units (see DevelopParams); all are scaled by Strength.
 */
public struct Look: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /** Bundled LUT file in luts/, or nil for none. */
    public let lutFile: String?
    public var lutAmount: Float = 100
    public var exposure: Float = 0
    public var contrast: Float = 0
    /** Luminance-only contrast delta (preserves colour ratios). */
    public var lumaContrast: Float = 0
    public var saturation: Float = 0
    public var highlights: Float = 0
    public var shadows: Float = 0
    public var blacks: Float = 0
    public var whites: Float = 0
    public var grain: Float = 0
    public var bloom: Float = 0
    public var highpass: Float = 0
    /** Edge-aware mid-frequency detail delta (< 0 smooths surface grit while keeping geometric edges sharp). */
    public var localContrast: Float = 0
    /** Denoise adjustment delta (colour first, luma gently; skipped on display sources like JPEG/HEIC). */
    public var denoiseBoost: Float = 0
    /** Sharpening delta (skipped on display sources). */
    public var sharpening: Float = 0
    public var vignette: Float = 0
    /** Kelvin added to the white balance; + is warmer. */
    public var warmth: Float = 0
    /** Skin retouch applied when the photo has a face. */
    public var portraitRetouch: Float = 0
    public var monochrome: Bool = false
    /** An unusual colour look (Redscale, Movie Green, Lagoon…): pickers list these in their own section. */
    public var experimental: Bool = false
    /** Skip Camera's extra film-LUT contrast/saturation punch when ported to Camera. */
    public var noCameraPunch: Bool = false
    /** Kept in Auto only until the look is ported to Camera's live viewfinder. */
    public var autoOnly: Bool = false
    /** Film stock id (FilmStocks) rendered instead of AgX + LUT, or nil. */
    public var film: String? = nil
    /** Film grain and halation, 100 = the stock as formation.json describes it. */
    public var filmGrain: Float = 75
    public var halation: Float = 100
    /** Short brand-free character note shown in pickers and the camera HUD. */
    public var note: String? = nil
    /** Film stock family for Film mode pickers, or nil for non-film looks. */
    public var filmGroup: FilmStockGroup? = nil

    init(_ id: String, _ name: String, _ lutFile: String?, contrast: Float = 0, lumaContrast: Float = 0,
         saturation: Float = 0, highlights: Float = 0, shadows: Float = 0, blacks: Float = 0, whites: Float = 0,
         grain: Float = 0, bloom: Float = 0, highpass: Float = 0, localContrast: Float = 0,
         denoiseBoost: Float = 0, sharpening: Float = 0, vignette: Float = 0, warmth: Float = 0,
         portraitRetouch: Float = 0, monochrome: Bool = false, experimental: Bool = false,
         noCameraPunch: Bool = false, autoOnly: Bool = false, film: String? = nil,
         note: String? = nil, filmGroup: FilmStockGroup? = nil) {
        self.id = id
        self.name = name
        self.lutFile = lutFile
        self.contrast = contrast
        self.lumaContrast = lumaContrast
        self.saturation = saturation
        self.highlights = highlights
        self.shadows = shadows
        self.blacks = blacks
        self.whites = whites
        self.grain = grain
        self.bloom = bloom
        self.highpass = highpass
        self.localContrast = localContrast
        self.denoiseBoost = denoiseBoost
        self.sharpening = sharpening
        self.vignette = vignette
        self.warmth = warmth
        self.portraitRetouch = portraitRetouch
        self.monochrome = monochrome
        self.experimental = experimental
        self.noCameraPunch = noCameraPunch
        self.autoOnly = autoOnly
        self.film = film
        self.note = note
        self.filmGroup = filmGroup
    }

    /** LutEntry id, as LutRepository names bundled LUTs. */
    public var lutId: String? { lutFile.map { "asset:luts/\($0)" } }

    /** The picker section this look is listed in. */
    public var group: LookGroup { monochrome ? .monochrome : experimental ? .experimental : .color }
}

/** One section of a look picker: a group and its looks, in catalogue order. */
public struct LookSection: Identifiable, Sendable {
    public let group: LookGroup
    public let looks: [Look]
    public var id: LookGroup { group }
}

/** The pickers' sections of looks and bundled LUTs, in the order they are shown. */
public enum LookGroup: CaseIterable, Sendable {
    case color, experimental, monochrome

    public var label: String {
        switch self {
        case .color: "Colour"
        case .experimental: "Experimental"
        case .monochrome: "Black & white"
        }
    }
}

/** The pickers' sections of Film mode stocks, in the order they are shown. */
public enum FilmStockGroup: String, CaseIterable, Sendable, Hashable {
    case natural, colorNegative, cinema, slide

    public var label: String {
        switch self {
        case .natural: "Natural"
        case .colorNegative: "Colour negative"
        case .cinema: "Cinema print"
        case .slide: "Slide"
        }
    }

    public var shortLabel: String {
        switch self {
        case .natural: "Natural"
        case .colorNegative: "Negative"
        case .cinema: "Cinema"
        case .slide: "Slide"
        }
    }
}

/** One section of a film-stock picker, in catalogue order. */
public struct FilmStockSection: Identifiable, Sendable {
    public let group: FilmStockGroup
    public let looks: [Look]
    public var id: FilmStockGroup { group }
}

/** One section of any look or film-stock picker, in catalogue order. */
public struct LookPickerSection: Identifiable, Sendable {
    public let id: String
    public let label: String
    public let shortLabel: String
    public let looks: [Look]
}

/**
 * The looks RawBoy Auto offers, built on the LUTs in <repo>/luts.
 *
 * The film LUTs are generated by tools/film_luts/generate.py from datasheet simulations.
 * Each one already replaces AgX's tone curve with the film's and keeps middle grey, so
 * looks only add what a LUT can't: grain by film speed, bloom on the fast films, skin
 * retouch on the portrait films. Numbers are first estimates to be tuned against test renders.
 */
public enum Looks {
    /** The auto develop alone (which already has a fine grain). */
    public static let natural = Look("natural", "Natural", nil, note: "Auto develop, no film look")
    /** Studio / archviz 3D render clean look: zero grain, PBR Neutral–inspired tone/albedo, smooth micro-surfaces and crisp edges (tools/render3d_luts). */
    public static let clean = Look("clean", "Clean", "Clean.cube",
                                   contrast: -5, lumaContrast: 14, saturation: -5,
                                   highlights: -6, shadows: 15, blacks: -8, whites: 5,
                                   grain: -5, bloom: 5, highpass: 10, localContrast: -14,
                                   denoiseBoost: 40, sharpening: 8, portraitRetouch: 12,
                                   noCameraPunch: true, autoOnly: true,
                                   note: "Zero grain, studio 3D render cleanliness")
    /** The default: suggested for portraits and everyday scenes. */
    public static let portra400 = Look("portra400", "Yellow Portrait 400", "Yellow Portrait 400.cube",
                                       grain: 20, bloom: 5, portraitRetouch: 20,
                                       note: "Soft skin tones, wide latitude")
    public static let portra800 = Look("portra800", "Yellow Portrait 800", "Yellow Portrait 800.cube",
                                       grain: 35, bloom: 15, portraitRetouch: 20,
                                       note: "Warm shadows, faster film grain")
    public static let ektar100 = Look("ektar100", "Yellow Vivid 100", "Yellow Vivid 100.cube", grain: 10, highpass: 10,
                                      note: "Rich reds and blues, crisp detail")
    public static let gold200 = Look("gold200", "Yellow Warm 200", "Yellow Warm 200.cube", grain: 25, vignette: -10, warmth: 200,
                                     note: "Golden sunlit warmth, gentle vignette")
    public static let superia400 = Look("superia400", "Green Everyday 400", "Green Everyday 400.cube", grain: 25,
                                        note: "Punchy greens, everyday street colour")
    public static let fuji400h = Look("fuji400h", "Green Pastel 400", "Green Pastel 400.cube",
                                      grain: 20, bloom: 5, portraitRetouch: 20,
                                      note: "Airy pastels, cool mint highlights")
    /** Tungsten cinema film, the base of CineStill 800T. */
    public static let vision3500t = Look("vision500t", "Yellow Cine 500T", "Yellow Cine 500T.cube", grain: 35, bloom: 20,
                                         note: "Tungsten cinema, soft highlight bloom")
    /** Slide film: vivid colour, deep shadows. */
    public static let velvia50 = Look("velvia50", "Green Vivid Slide 50", "Green Vivid Slide 50.cube", grain: 8, vignette: -10,
                                      note: "Vivid slide colour, deep shadows")
    /** Direct flash 35mm film scan: vivid cadmium red, warm peach skin, high-key cool background. */
    public static let filmFlash = Look("filmflash", "Film Flash", "Film Flash.cube", grain: 20,
                                       note: "Cadmium reds, high-key cool flash scan")
    /** A strong green-teal film grade with lifted blacks, made by the owner in Affinity Photo. */
    public static let movieGreen = Look("moviegreen", "Movie Green", "Movie Green.cube", grain: 20, vignette: -10,
                                         experimental: true, note: "Green-teal film grade, lifted blacks")
    public static let movieGreenV2 = Look("moviegreenv2", "Movie Green V2", "Movie Green V2.cube",
                                          grain: 20, vignette: -10, experimental: true,
                                          note: "Refined green-teal film grade")
    public static let redscale = Look("redscale", "Redscale", "Redscale.png", contrast: 5, grain: 30, vignette: -15,
                                        experimental: true, note: "Amber and crimson reversed emulsion")
    public static let redscaleV2 = Look("redscalev2", "Redscale V2", "Redscale V2.cube",
                                        grain: 20, vignette: -10, experimental: true,
                                        note: "Richer amber-red reversed emulsion")
    /** Colour swap: warm tones and skin turn turquoise, blue sky amber, highlights cream (tools/swap_luts). */
    public static let lagoon = Look("lagoon", "Lagoon", "Lagoon.cube", grain: 20, vignette: -10, experimental: true,
                                    note: "Turquoise skin, amber sky colour swap")
    /** Colour swap: greens turn violet, blue sky mint, reds stay (tools/swap_luts). */
    public static let violetDust = Look("violetdust", "Violet Dust", "Violet Dust.cube", grain: 20, vignette: -10,
                                         experimental: true, note: "Violet greens, mint sky colour swap")
    /** False-colour infrared: foliage and yellows turn crimson, magenta mids (tools/swap_luts). */
    public static let unseen = Look("unseen", "Unseen", "Unseen.cube", grain: 20, vignette: -10, experimental: true,
                                    note: "False-colour crimson foliage")
    /** Monochrome, soft: Tri-X on a soft paper grade, gentle highlights, open shadows. */
    public static let trixSoft = Look("trixsoft", "Yellow Mono Soft", "Yellow Mono Soft.cube", grain: 20, monochrome: true,
                                      note: "Soft paper grade, open shadows")
    /** Monochrome, classic: Tri-X on a normal paper grade. */
    public static let trix400 = Look("trix400", "Yellow Mono 400", "Yellow Mono 400.cube", grain: 25, monochrome: true,
                                     note: "Classic 400 contrast and grain")
    /** Monochrome, Tri-X developed longer: harder and grainier. */
    public static let trixPush = Look("trixpush", "Yellow Mono Push", "Yellow Mono Push.cube", grain: 40, monochrome: true,
                                      note: "Pushed development, gritty contrast")
    /** Monochrome, hard: pushed Tri-X on a hard paper grade, deep blacks, bright whites. */
    public static let trixHard = Look("trixhard", "Yellow Mono Hard", "Yellow Mono Hard.cube",
                                      grain: 30, vignette: -10, monochrome: true,
                                      note: "Hard paper, deep blacks and crisp whites")
    /** Monochrome, Eastman Double-X cinema film. */
    public static let doubleX = Look("doublex", "Yellow Cine Mono", "Yellow Cine Mono.cube", grain: 20, monochrome: true,
                                     note: "Cinema monochrome, silky midtones")
    /** Monochrome, soft: Double-X developed short on a soft paper grade, open shadows. */
    public static let doubleXSoft = Look("doublexsoft", "Yellow Cine Mono Soft", "Yellow Cine Mono Soft.cube",
                                         grain: 20, monochrome: true,
                                         note: "Soft cinema monochrome, open shadows")

    public static let all: [Look] = [
        natural, clean, portra400, portra800, ektar100, gold200, superia400, fuji400h,
        vision3500t, velvia50, filmFlash, movieGreen, movieGreenV2, redscale, redscaleV2, lagoon, violetDust, unseen, trixSoft, trix400, trixPush, trixHard, doubleX, doubleXSoft,
    ]

    public static func byId(_ id: String) -> Look {
        let key = RetiredLooks.look(id)
        return all.first { $0.id == key } ?? natural
    }

    /** Bundled LUT ids of the monochrome looks: the LUT alone makes a photo black and white. */
    private static let monochromeLuts: Set<String> = Set(all.filter(\.monochrome).compactMap(\.lutId))

    /** True for a bundled black and white LUT (retired ids too); pickers list these in their own section. */
    public static func isMonochromeLut(_ id: String?) -> Bool {
        guard let id else { return false }
        return monochromeLuts.contains(RetiredLooks.lut(id))
    }

    /** Bundled LUT ids of the experimental looks. */
    private static let experimentalLuts: Set<String> = Set(all.filter(\.experimental).compactMap(\.lutId))

    /** The section a bundled LUT is listed in (retired ids too); any other LUT is `.color`. */
    public static func lutGroup(_ id: String?) -> LookGroup {
        if isMonochromeLut(id) { return .monochrome }
        if let id, experimentalLuts.contains(RetiredLooks.lut(id)) { return .experimental }
        return .color
    }

    /**
     * `looks` split into the pickers' sections, in LookGroup order, empty ones left out. A list of a single group
     * (Film mode's stocks, Camera's B&W looks) is one section; pickers show headings only when there are several.
     */
    public static func sections(_ looks: [Look]) -> [LookSection] {
        LookGroup.allCases.compactMap { g in
            let l = looks.filter { $0.group == g }
            return l.isEmpty ? nil : LookSection(group: g, looks: l)
        }
    }

    /**
     * Picker sections for any mode's list: Film stocks split by FilmStockGroup (Natural, Colour negative,
     * Cinema print, Slide); LUT and B&W looks split by LookGroup.
     */
    public static func pickerSections(_ looks: [Look]) -> [LookPickerSection] {
        if looks.contains(where: { $0.film != nil }) {
            return FilmLooks.sections(looks).map { s in
                LookPickerSection(id: s.group.rawValue, label: s.group.label, shortLabel: s.group.shortLabel, looks: s.looks)
            }
        }
        return sections(looks).map { s in
            let short: String
            switch s.group {
            case .color: short = "Colour"
            case .experimental: short = "Experimental"
            case .monochrome: short = "B&W"
            }
            return LookPickerSection(id: String(describing: s.group), label: s.group.label, shortLabel: short, looks: s.looks)
        }
    }

    /** Display category label for a single look or film stock (shown in HUD and tray subtitle). */
    public static func categoryLabel(_ look: Look) -> String {
        if look.film != nil { return FilmLooks.group(look).label }
        if look.id == natural.id { return FilmStockGroup.natural.label }
        return look.group.label
    }

    /**
     * Steps `delta` positions from `currentId` in `looks`, wrapping around by default.
     * Returns nil when the list has fewer than two items, `delta` is zero, or clamping stays put.
     */
    public static func step(_ looks: [Look], currentId: String, delta: Int, wrap: Bool = true) -> Look? {
        guard looks.count >= 2, delta != 0 else { return nil }
        let cur = looks.firstIndex { $0.id == currentId } ?? 0
        let next: Int
        if wrap {
            let m = (cur + delta) % looks.count
            next = m < 0 ? m + looks.count : m
        } else {
            next = min(max(cur + delta, 0), looks.count - 1)
        }
        return next == cur ? nil : looks[next]
    }

    /** Which way `to` lies from `from` in `looks`: 1 further on, -1 back, 0 the same one or one not listed. */
    public static func direction(_ looks: [Look], from: String, to: String) -> Int {
        guard let a = looks.firstIndex(where: { $0.id == from }), let b = looks.firstIndex(where: { $0.id == to })
        else { return 0 }
        return (b - a).signum()
    }

    /** Immediate next and previous looks around `currentId` (wrapped) for background preloading. */
    public static func neighbors(_ looks: [Look], currentId: String) -> [Look] {
        guard looks.count >= 2 else { return [] }
        var seen = Set<String>([currentId])
        var out: [Look] = []
        for delta in [1, -1] {
            if let item = step(looks, currentId: currentId, delta: delta, wrap: true), seen.insert(item.id).inserted {
                out.append(item)
            }
        }
        return out
    }
}

/**
 * Looks on spektrafilm stocks (luts/spektrafilm, ids as in its stocks.json): RawBoy
 * Film's looks and Auto's Film mode. The stock replaces AgX and the LUT: negative, print and scan (slides: scan only),
 * with RawBoy's own grain and halation (shaders/film_form.glsl). Looks add only skin
 * retouch on the portrait films. Mirrors Android's FilmLooks.
 */
public enum FilmLooks {
    /** Auto's film grain, finer than the stock's own (100): 25% lower than it was (owner's choice, 2026-11-07). */
    public static let filmGrain: Float = 60
    /** RawBoy Camera's film grain, unchanged by that: its film looks keep their earlier 80. */
    public static let cameraFilmGrain: Float = 80

    private static func stock(_ id: String, _ name: String, _ filmGroup: FilmStockGroup, _ note: String,
                              portraitRetouch: Float = 0) -> Look {
        var look = Look(id, name, nil, portraitRetouch: portraitRetouch, film: id, note: note, filmGroup: filmGroup)
        look.filmGrain = filmGrain
        return look
    }

    public static let portra400 = stock("portra400", "Yellow Portrait 400", .colorNegative,
                                        "Soft skin tones, wide latitude", portraitRetouch: 20)

    public static let all: [Look] = [
        Looks.natural,
        portra400,
        stock("portra800", "Yellow Portrait 800", .colorNegative, "Warm shadows, punchier grain", portraitRetouch: 20),
        stock("ektar100", "Yellow Vivid 100", .colorNegative, "Rich reds and blues, fine grain"),
        stock("gold200", "Yellow Warm 200", .colorNegative, "Golden sunlit cast, warm mids"),
        stock("fuji400h", "Green Pastel 400", .colorNegative, "Airy pastels, cool mint highlights", portraitRetouch: 20),
        stock("xtra400", "Green Everyday 400", .colorNegative, "Punchy greens, crisp everyday colour"),
        stock("vision250d", "Yellow Cine 250D", .cinema, "Daylight cinema print, smooth roll-off"),
        stock("vision500t", "Yellow Cine 500T", .cinema, "Tungsten cinema, cool shadows and halation"),
        stock("velvia100", "Green Vivid Slide 100", .slide, "Deep blacks, bold landscape saturation"),
        stock("provia100", "Green Slide 100", .slide, "Crisp neutral slide, clean blues"),
        stock("ektachrome100", "Yellow Slide 100", .slide, "Clean contrast, cool bright whites"),
        stock("kodachrome64", "Yellow Classic 64", .slide, "Archival reds and yellows, dense contrast"),
    ]

    public static func byId(_ id: String) -> Look {
        let key = RetiredLooks.stock(id)
        return all.first { $0.id == key } ?? portra400
    }

    /** Film family of `look`: its `filmGroup`, or `.natural` for Natural. */
    public static func group(_ look: Look) -> FilmStockGroup {
        look.filmGroup ?? .natural
    }

    /** `looks` split into FilmStockGroup sections in order, empty sections omitted. */
    public static func sections(_ looks: [Look]) -> [FilmStockSection] {
        FilmStockGroup.allCases.compactMap { g in
            let l = looks.filter { group($0) == g }
            return l.isEmpty ? nil : FilmStockSection(group: g, looks: l)
        }
    }
}
