import Foundation

/**
 * Slider values as the user sees them.
 *
 * - toneMapper: the display transform (AgX by default; Pro only, Auto and Camera stay on AgX)
 * - exposure: EV, -5..+5
 * - contrast, saturation, highlights, shadows, whites, blacks, tint: -100..+100
 * - lumaContrast: -100..+100 contrast on luminance only (colour ratios kept), 0 = off
 * - temperature: Kelvin; the as-shot value is the default
 * - denoise, grain, sharpening: 0..100, 0 = off; denoise is luminance noise (and colour noise while colorDenoise is nil)
 * - grainSize: 0..100, 25 = the default ~1/3200 of the long edge, each 25 doubles it (0 = half, 100 = 8x);
 *   grainRoughness: 0..100 clumping (0 = even grain); grainColor: 0..100 per-channel colour in the grain (0 = mono)
 * - colorDenoise: 0..100 colour (chroma) noise, Pro's own slider; nil = follows denoise (Auto, Camera, older edits)
 * - localContrast: -100..100 edge-aware mid-frequency detail (texture a few pixels across), 0 = off
 * - highpassContrast: -100..100 local (clarity-style) contrast, 0 = off
 * - bloom: 0..100 diffusion-filter glow, 0 = off
 * - anamorphic: 0..100 horizontal anamorphic lens flare, 0 = off; anamorphicColor: AnamorphicColor coating;
 *   anamorphicGhosts: faint oval ghosts of the lights
 * - skinRetouch: 0..100 smoothing of skin (found by a segmentation model), 0 = off
 * - blemishRemoval: 0..100 automatic spot healing on skin; higher heals fainter spots, 0 = off
 * - portraitRetouch: 0..100 natural portrait retouch (spots, under-eyes, lines, evening; PortraitRetouch), 0 = off, 40 = the tuned Natural look
 * - depthBlur: 0..100 portrait blur from the depth map in a RawBoy Camera DNG (no map: no effect), 0 = off; depthFocus: 0..100
 *   the depth kept sharp (0 = near, 100 = far; the camera's own focus is the default); depthFalloff: 0..100 how fast the
 *   blur grows away from it (shallow = steep); depthEdge: 0..100 how gradually it starts at a subject's edge
 * - lut: LutEntry id or nil for "No LUT"; lutAmount: 0..100 strength
 * - film: film stock id (FilmStocks) or nil for none (Pro, Auto, Camera); filmAmount: 0..100 blend of the film
 *   render over the AgX one; filmGrain, halation: 0..200, 100 = the stock as formation.json describes it
 * - lensProfile: apply the lens corrections embedded in the file (if any)
 * - lensDistortion: -100..100, + removes barrel distortion; auto crop/scale follows
 * - lensAnamorphic: -100..100 cylindrical (horizontal) distortion; - bows vertical edges outward like an anamorphic lens
 * - lensFisheye: 0..100 straightens a fisheye lens (equidistant projection assumed) towards rectilinear, 0 = off; lensFisheyeFov: 90..220
 *   degrees across the lens's image circle (the frame's diagonal when the circle fills it), lensFisheyeAuto: use the circle found in the picture instead of the next three, lensFisheyeCircle: 20..100 radius
 *   of that circle in % of the frame's half diagonal, lensFisheyeX/Y: -50..50 offset of the circle's centre in % of width/height
 * - lensCrop: -100..100 scale around the auto crop (0 = no empty edges; < 0 reveals curved borders; > 0 crops tighter)
 * - caRed, caBlue: -100..100, lateral chromatic aberration: + enlarges the red (blue) plane around the image centre
 * - vignetteAmount: -100..100, + brightens corners; vignetteMidpoint: 0..100 (higher = only the corners)
 * - curves: point curves (RGB, then red, green, blue) on the final display-encoded image (see ToneCurves)
 * - channelOrder: which channels the red, green and blue show (ChannelOrder; .rgb = as shot), after white balance and
 *   before the RGB primaries
 * - RGB primaries (after darktable): redHue/greenHue/blueHue in degrees (-45..45),
 *   red/green/bluePurity -200..200 (0 = unchanged), tintHue degrees (-180..180), tintPurity 0..100
 * - monoFx: the picture is black and white (Camera's B&W mode): leaks and effects go grey too (`uMonoFx`);
 *   a bundled monochrome LUT at full strength does the same without it. Not a slider or preset value.
 * - bwFilter: colour filter for black and white (BwFilter, RawBoy Camera's B&W mode; .off = identity), channel gains
 *   after white balance and the RGB primaries
 * - rotation: clockwise quarter turns; straighten: degrees -45..45, + turns clockwise (auto crop).
 * - perspectiveVertical/perspectiveHorizontal: -100..100 keystone correction, a virtual tilt of the camera (auto crop):
 *   Vertical - widens the top (buildings shot looking up), Horizontal + widens the right side. Both act on the frame
 *   as shown (after the turns and flips), before straighten. See LensTransform.
 * - flipHorizontal/flipVertical: mirror the photo (display orientation, before rotation) left-right / top-bottom.
 * - cropLeft/Top/Right/Bottom: 0..1 edges of the user crop within the rotated + straightened frame
 *   (0, 0, 1, 1 = no crop). See CropMath.
 *   Rotation, flips, straighten, perspective and crop are per photo: they reset when another file is opened.
 *
 * Whites/Blacks follow Lightroom: Blacks < 0 raises the black point (deeper
 * blacks), Blacks > 0 lifts/fades them; Whites > 0 lowers the white point
 * (brighter whites), Whites < 0 dims them.
 */
public struct DevelopParams: Equatable, Sendable {
    public var toneMapper: ToneMapper = .agx
    public var exposure: Float = 0
    public var contrast: Float = 0
    public var lumaContrast: Float = 0
    public var highlights: Float = 0
    public var shadows: Float = 0
    public var whites: Float = 0
    public var blacks: Float = 0
    public var temperature: Float = 5500
    public var tint: Float = 0
    public var saturation: Float = 0
    public var channelOrder: ChannelOrder = .rgb
    public var redHue: Float = 0
    public var redPurity: Float = 0
    public var greenHue: Float = 0
    public var greenPurity: Float = 0
    public var blueHue: Float = 0
    public var bluePurity: Float = 0
    public var tintHue: Float = 0
    public var tintPurity: Float = 0
    public var bwFilter: BwFilter = .off
    public var monoFx = false
    public var denoise: Float = 0
    public var colorDenoise: Float? = nil
    /** 0..100 AI denoise (RawNIND Linear Rec.2020) after the wavelet (Luma/Colour) denoise, blended in by strength; 0 = off. */
    public var aiDenoise: Float = 0
    public var grain: Float = 0
    public var grainSize: Float = 25
    public var grainRoughness: Float = 0
    public var grainColor: Float = 15
    public var sharpening: Float = 0
    public var localContrast: Float = 0
    public var highpassContrast: Float = 0
    public var bloom: Float = 0
    public var anamorphic: Float = 0
    public var anamorphicColor: AnamorphicColor = .neutral
    public var anamorphicGhosts = false
    public var skinRetouch: Float = 0
    public var blemishRemoval: Float = 0
    /** 0..100 automatic flattening of shadowed skin bumps (side light; Relief mode); higher heals fainter bumps, 0 = off. */
    public var bumpRemoval: Float = 0
    public var portraitRetouch: Float = 0
    public var retouchBlemishes: Float = 0
    public var retouchSkinEven: Float = 0
    public var retouchRedness: Float = 0
    public var retouchUnderEye: Float = 0
    public var retouchLines: Float = 0
    public var retouchShine: Float = 0
    public var depthBlur: Float = 0
    public var depthFocus: Float = 20
    public var depthFalloff: Float = 50
    public var depthEdge: Float = 30
    public var lut: String? = nil
    public var lutAmount: Float = 100
    public var film: String? = nil
    public var filmAmount: Float = 100
    public var filmGrain: Float = 75
    public var halation: Float = 100
    /** 0..100 halation as an effect of its own, with a film stock or without (see FilmHalo.swift), over the stock's own small one. Metal only; not in presets. */
    public var filmHalo: Float = 0
    /** Camera's optional Extreme halation mode (FX panel): wider, stronger red-orange halation (white in B&W); not in presets. */
    public var extremeHalation: Bool = false
    public var curves = ToneCurves.none
    /** Levels and curves of RawBoy Camera's photo editor (see Tone.swift): after `curves`, in the picture's own colour space. Metal only; not in presets. */
    public var tone = Tone.none
    /** The Color Editor's picked colours (ColorEdit.swift), ColorEdit.maxCount at most: after the film or LUT, before `curves`. Metal only; not in presets. */
    public var colorEdits: [ColorEdit] = []
    /** The last step, over everything else (RawBoy Camera's photo editor). */
    public var finish = Finish.none
    /** The film picked in RawBoy Camera's editor in place of the camera's, as its own text (LookPick); nil = the one it was shot with. Renders nothing itself. */
    public var lookPick: String?
    public var lensProfile: Bool = true
    public var lensDistortion: Float = 0
    public var lensAnamorphic: Float = 0
    public var lensFisheye: Float = 0
    public var lensFisheyeFov: Float = 180
    public var lensFisheyeAuto: Bool = true
    public var lensFisheyeCircle: Float = 100
    public var lensFisheyeX: Float = 0
    public var lensFisheyeY: Float = 0
    public var lensCrop: Float = 0
    public var caRed: Float = 0
    public var caBlue: Float = 0
    public var vignetteAmount: Float = 0
    public var vignetteMidpoint: Float = 50
    public var rotation: Int = 0
    public var flipHorizontal: Bool = false
    public var flipVertical: Bool = false
    public var straighten: Float = 0
    public var perspectiveVertical: Float = 0
    public var perspectiveHorizontal: Float = 0
    public var scale: Float = 100
    public var cropLeft: Float = 0
    public var cropTop: Float = 0
    public var cropRight: Float = 1
    public var cropBottom: Float = 1
    /** Up to Masks.maxLayers mask layers with local adjustments (see Masks.swift); per photo, like the crop. */
    public var masks: [MaskLayer] = []
    /** Up to LightLeaks.maxLeaks light leaks over the finished picture (see LightLeaks.swift); per photo, like the masks. */
    public var leaks: [LightLeak] = []
    /** Up to FilmLeaks.maxLeaks generated film leaks (see FilmLeaks.swift); shares the leaks budget with `leaks`. */
    public var filmLeaks: [FilmLeak] = []
    /** The film frame or date stamp over it all (RawBoy Camera's photo editor); not in presets or sidecars. */
    public var imprint: Imprint?
    /** Up to LensFlares.maxFlares lens flares over the leaks (see LensFlares.swift); per photo, not in presets. */
    public var flares: [LensFlare] = []
    /** Up to Censor.maxLayers censor layers (see Censor.swift), applied to the source image before anything develops it; per photo, not in presets. */
    public var censor: [CensorLayer] = []
    /** Up to LightEffects.maxEffects light (lomo) effects over the leaks (see LightEffects.swift); per photo, not in presets. */
    public var fx: [LightEffect] = []
    /** Up to HealSpots.maxSpots healing brush strokes (see HealSpots.swift), healed in the full-resolution image; per photo, not in presets. */
    public var healSpots: [HealSpot] = []
    /** Retouch of the faces one by one (see FaceRetouch.swift), RawBoy Camera's photo editor; per photo, not in presets. */
    public var faces = FaceRetouch.none
    /**
     * The photo is display-referred (JPEG, HEIC: see display_inverse.cpp), rendered with AgX per channel. Set only on
     * a photo's as-shot defaults, from the decoder; never a slider or preset value.
     */
    public var displaySource = false
    /**
     * Pixel value of the photo's blown highlights (RawImage.clipLevel), which white balance changes leave neutral
     * (`uClipLevel`); 0 = unknown. Set only on a photo's as-shot defaults, from the decoder, like displaySource.
     */
    public var clipLevel: Float = 0
    /**
     * The recipe marks of wide colour (shaders/wide_color.glsl): the finished picture is Display P3, with the colours sRGB can't
     * hold, instead of sRGB. Off for every photo saved without them, which then looks as it always did. Set by RawBoy Camera on
     * iOS for the photos it takes and edits; Pro, Auto and Desktop leave it off. Not an adjustment and not in presets.
     */
    public var wideColor = false
    /** With wideColor: the film's print table made for Display P3 (luts/spektrafilm_p3) instead of the sRGB one. */
    public var wideFilm = false
    /** The recipe mark of saturation worked out in OKLab (saturateLab, shaders/wide_color.glsl), which bends hues less. Off = as always. */
    public var labSaturation = false
    /**
     * Inspector sections (`EditSection` raw values) switched off: their values stay here but render as the photo's defaults
     * (`EditSections.effective`). Per photo: not carried to the next one, not in presets.
     */
    public var disabledSections: Set<String> = []

    public init() {}

    /** The colour denoise in effect: colorDenoise, or denoise while it isn't set. */
    public var effectiveColorDenoise: Float { colorDenoise ?? denoise }
}

/**
 * Scene -> display tone mapping. All share AgX's log range and middle grey; AgX, Filmic and Sigmoid also
 * the slope there. They differ in toe/shoulder and in colour (see shaders/develop.glsl).
 * [shaderId] is the `uToneMapper` value; [key] is stored in presets.
 */
public enum ToneMapper: CaseIterable, Sendable {
    case agx, filmic, sigmoid, aces, neutral, gt, opendrt

    public var shaderId: Int {
        switch self {
        case .agx: 0
        case .filmic: 1
        case .sigmoid: 2
        case .aces: 3
        case .neutral: 4
        case .gt: 5
        case .opendrt: 6
        }
    }

    public var key: String {
        switch self {
        case .agx: "agx"
        case .filmic: "filmic"
        case .sigmoid: "sigmoid"
        case .aces: "aces"
        case .neutral: "neutral"
        case .gt: "gt"
        case .opendrt: "opendrt"
        }
    }

    public var label: String {
        switch self {
        case .agx: "AgX"
        case .filmic: "Filmic"
        case .sigmoid: "Sigmoid"
        case .aces: "ACES"
        case .neutral: "Neutral"
        case .gt: "GT"
        case .opendrt: "OpenDRT"
        }
    }

    public static func fromKey(_ key: String?) -> ToneMapper? { allCases.first { $0.key == key } }
}

/**
 * Coating colour of Pro's fake anamorphic lens flare (see `anamorphicFlare` in shaders/develop.glsl). `tint` is the
 * linear Rec.2020 colour of the streak, `length` how far each channel's streak reaches (a short red and a long blue make
 * a white core, cyan, then blue tips) and `bar` the colour of the soft glow round it. [key] is stored in presets.
 */
public enum AnamorphicColor: String, CaseIterable, Equatable, Sendable {
    case neutral, blue, golden, magenta

    public var key: String { rawValue }

    public var label: String {
        switch self {
        case .neutral: "Neutral"
        case .blue: "Blue"
        case .golden: "Golden"
        case .magenta: "Magenta"
        }
    }

    public var tint: [Float] {
        switch self {
        case .neutral: [1, 1, 1]
        case .blue: [0.7, 0.9, 1.45]
        case .golden: [1.2, 0.9, 0.55]
        case .magenta: [1.15, 0.8, 1.25]
        }
    }

    public var length: [Float] {
        switch self {
        case .neutral: [0.85, 0.85, 0.85]
        case .blue: [0.3, 0.55, 1]
        case .golden: [1, 0.7, 0.4]
        case .magenta: [0.8, 0.45, 1]
        }
    }

    public var bar: [Float] {
        switch self {
        case .neutral: [0.8, 0.85, 0.95]
        case .blue: [0.2, 0.5, 1]
        case .golden: [1, 0.6, 0.2]
        case .magenta: [0.7, 0.3, 1]
        }
    }

    /** `uAnamorphicTint`: the colour, and a = 1 when [ghosts] are on. */
    public func tintVec(ghosts: Bool) -> [Float] { tint + [ghosts ? 1 : 0] }
    public var lengthVec: [Float] { length + [0] }
    public var barVec: [Float] { bar + [0] }

    public static func fromKey(_ key: String?) -> AnamorphicColor? { key.flatMap(AnamorphicColor.init(rawValue:)) }
}
