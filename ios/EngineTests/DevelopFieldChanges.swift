import XCTest
@testable import RawBoyEngine

/**
 * One visible change for every field of DevelopParams. A field added there without an entry here fails
 * `assertCoversEveryField`, so a test that walks this table can't quietly miss a new slider.
 */
enum DevelopFieldChanges {
    typealias Change = (inout DevelopParams) -> Void

    static let all: [(name: String, change: Change)] = [
        ("toneMapper", { $0.toneMapper = .sigmoid; $0.film = nil }),
        ("exposure", { $0.exposure = 0.85 }), ("contrast", { $0.contrast = 31 }), ("lumaContrast", { $0.lumaContrast = 22 }),
        ("highlights", { $0.highlights = -47 }), ("shadows", { $0.shadows = 38 }), ("whites", { $0.whites = 17 }),
        ("blacks", { $0.blacks = -23 }), ("temperature", { $0.temperature = 4100 }), ("tint", { $0.tint = 19 }),
        ("saturation", { $0.saturation = 27 }), ("redHue", { $0.redHue = 12 }), ("redPurity", { $0.redPurity = 40 }),
        ("greenHue", { $0.greenHue = -9 }), ("greenPurity", { $0.greenPurity = 33 }), ("blueHue", { $0.blueHue = 14 }),
        ("bluePurity", { $0.bluePurity = -35 }), ("tintHue", { $0.tintHue = 60 }), ("tintPurity", { $0.tintPurity = 21 }),
        ("channelOrder", { $0.channelOrder = .bgr }), ("bwFilter", { $0.bwFilter = .red }), ("monoFx", { $0.monoFx = true }),
        ("denoise", { $0.denoise = 83 }), ("colorDenoise", { $0.colorDenoise = 91 }), ("aiDenoise", { $0.aiDenoise = 44 }),
        ("grain", { $0.grain = 62 }), ("grainSize", { $0.grainSize = 57 }), ("grainRoughness", { $0.grainRoughness = 36 }),
        ("grainColor", { $0.grainColor = 71 }), ("sharpening", { $0.sharpening = 55 }), ("localContrast", { $0.localContrast = 48 }),
        ("highpassContrast", { $0.highpassContrast = 52 }), ("bloom", { $0.bloom = 41 }), ("anamorphic", { $0.anamorphic = 29 }),
        ("anamorphicColor", { $0.anamorphicColor = .blue }), ("anamorphicGhosts", { $0.anamorphicGhosts = true }),
        ("skinRetouch", { $0.skinRetouch = 64 }), ("blemishRemoval", { $0.blemishRemoval = 13 }), ("bumpRemoval", { $0.bumpRemoval = 11 }),
        ("portraitRetouch", { $0.portraitRetouch = 40 }), ("retouchBlemishes", { $0.retouchBlemishes = 10 }),
        ("retouchSkinEven", { $0.retouchSkinEven = 20 }), ("retouchRedness", { $0.retouchRedness = 30 }),
        ("retouchUnderEye", { $0.retouchUnderEye = 15 }), ("retouchLines", { $0.retouchLines = 25 }), ("retouchShine", { $0.retouchShine = 35 }),
        ("depthBlur", { $0.depthBlur = 45 }), ("depthFocus", { $0.depthFocus = 65 }), ("depthFalloff", { $0.depthFalloff = 34 }),
        ("depthEdge", { $0.depthEdge = 56 }),
        ("lut", { $0.lut = nil }), ("lutAmount", { $0.lutAmount = 43 }), ("film", { $0.film = nil }), ("filmAmount", { $0.filmAmount = 53 }),
        ("filmGrain", { $0.filmGrain = 132 }), ("halation", { $0.halation = 155 }), ("filmHalo", { $0.filmHalo = 60 }),
        ("extremeHalation", { $0.extremeHalation = true }),
        ("curves", { $0.curves = ToneCurves.parse(["rgb": [[0, 0.05], [0.5, 0.42], [1, 0.97]]]) ?? .none }),
        ("tone", {
            $0.tone[levels: .rgb] = LevelsSetting(black: 18, mid: 1.3, white: 236)
            $0.tone[curve: .luma] = [CurvePoint(0, 0), CurvePoint(0.4, 0.5), CurvePoint(1, 1)]
        }),
        ("colorEdits", { $0.colorEdits = [ColorEdit(hue: 30, chroma: 0.125, light: 0.5, hueShift: 25, saturation: -40, lightness: 20)] }),
        ("finish", { $0.finish.exposure = 0.4; $0.finish.warmth = 30; $0.finish.saturation = -20 }), ("lookPick", { $0.lookPick = "film:gold200@80" }),
        ("lensProfile", { $0.lensProfile = false }), ("lensDistortion", { $0.lensDistortion = 24 }),
        ("lensAnamorphic", { $0.lensAnamorphic = -18 }), ("lensFisheye", { $0.lensFisheye = 37 }), ("lensFisheyeFov", { $0.lensFisheyeFov = 150 }),
        ("lensFisheyeAuto", { $0.lensFisheyeAuto = false }), ("lensFisheyeCircle", { $0.lensFisheyeCircle = 88 }),
        ("lensFisheyeX", { $0.lensFisheyeX = 4 }), ("lensFisheyeY", { $0.lensFisheyeY = -6 }), ("lensCrop", { $0.lensCrop = 9 }),
        ("caRed", { $0.caRed = 58 }), ("caBlue", { $0.caBlue = -61 }), ("vignetteAmount", { $0.vignetteAmount = 49 }),
        ("vignetteMidpoint", { $0.vignetteMidpoint = 28 }), ("rotation", { $0.rotation = 1 }), ("flipHorizontal", { $0.flipHorizontal = true }),
        ("flipVertical", { $0.flipVertical = true }), ("straighten", { $0.straighten = 3.5 }),
        ("perspectiveVertical", { $0.perspectiveVertical = 16 }), ("perspectiveHorizontal", { $0.perspectiveHorizontal = -12 }),
        ("scale", { $0.scale = 120 }), ("cropLeft", { $0.cropLeft = 0.11 }), ("cropTop", { $0.cropTop = 0.07 }),
        ("cropRight", { $0.cropRight = 0.83 }), ("cropBottom", { $0.cropBottom = 0.91 }),
        ("masks", {
            var l = Masks.newRadial()
            l.adjust.exposure = 1.2
            l.adjust.clarity = 40
            $0.masks = [l]
        }),
        ("leaks", { $0.leaks = [LightLeaks.newLeak()] }),
        ("filmLeaks", { $0.filmLeaks = [FilmLeaks.randomForCamera(aspect: 1.33, seed: 7, shortSideSprockets: false)] }),
        ("imprint", { $0.imprint = Imprint(.date(text: "25 12 '26", style: .redLed)) }),
        ("flares", { $0.flares = [LensFlares.random(aspect: 1.33, seed: 0.4)] }),
        ("censor", { $0.censor = [CensorLayer(.blur)] }),
        ("fx", { $0.fx = [LightEffects.newEffect()] }),
        ("healSpots", { $0.healSpots = [HealSpot(x: 0.4, y: 0.5, radius: 0.02)] }),
        ("faces", {
            var roster = FaceRoster()
            let ids = roster.update([FacePlace(box: CGRect(x: 0.25, y: 0.25, width: 0.125, height: 0.25), turns: 1)])
            $0.faces.set(.amount, 40, face: nil, roster: roster)
            $0.faces.set(.redness, 25, face: ids[0], roster: roster)
        }),
        ("displaySource", { $0.displaySource = true }), ("clipLevel", { $0.clipLevel = 0.8 }),
        ("labSaturation", { $0.labSaturation = true; $0.saturation = 30 }), ("wideColor", { $0.wideColor = true }), ("wideFilm", { $0.wideColor = true; $0.wideFilm = true }),
        ("disabledSections", { $0.disabledSections = ["detail"] }),
    ]

    static func assertCoversEveryField(file: StaticString = #filePath, line: UInt = #line) {
        let fields = Set(Mirror(reflecting: DevelopParams()).children.compactMap(\.label))
        XCTAssertEqual(fields.subtracting(all.map(\.name)), [], "DevelopParams fields without a change here", file: file, line: line)
    }
}
