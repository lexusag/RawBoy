import CoreGraphics
import Foundation

/** Uniform values derived from DevelopParams; immutable so it can cross threads. */
public final class ShaderParams: @unchecked Sendable {
    /** Local tone's gain map (iOS Camera shots, see LocalTone.swift); set once after `from`, before it crosses threads. */
    public var localTone: LocalToneMap?
    /**
     * `uWide`: 1 = the develop gives Display P3 (DevelopParams.wideColor), 0 = sRGB as always. Black and white is 0 in either
     * case: greys are the same numbers in both.
     */
    public private(set) var wide: Float = 0
    /** `uSatLab`: 1 = saturation in OKLab (DevelopParams.labSaturation). Black and white stays as it is. */
    public private(set) var labSaturation: Float = 0
    /** `uFilmHalo` (FilmHalo.strength / FilmHalo.extremeStrength); drawn with [haloSource] or the viewfinder's live map. */
    public private(set) var filmHalo: [Float] = [0, 0, 0, 0]
    /** DevelopParams.channelOrder, already in [whiteBalance]: a film's halation is added before it and keeps its own colour. */
    public private(set) var channelOrder: ChannelOrder = .rgb
    /** Camera's Extreme halation mode: wider spread kernel in FilmHalo.encode. */
    public private(set) var extremeHalation: Bool = false
    /** FilmHalo.source of the photo's preview; set once after `from`, before it crosses threads. */
    public var haloSource: PreviewImage?
    /** The film frame or date stamp to draw over the developed picture, when it is on; the shaders know nothing of it. Set as [localTone]. */
    public var imprint: Imprint?
    /** Black and white: the imprint has no colour either. */
    var isMonochrome: Bool { saturation <= 0 || monoFx > 0 }
    var imprintKey: ImprintOverlay.Key? {
        imprint.map { ImprintOverlay.Key(imprint: $0, monochrome: isMonochrome, width: lens.outputWidth, height: lens.outputHeight) }
    }
    /** `uToneTable` and `uToneParts`: the editor's levels and curves (DevelopParams.tone), nil when they change nothing. */
    public private(set) var tone: ToneTable?
    /** `uColorTable` and `uColorEdit`: the Color Editor's colours and its view, nil when there is nothing to draw. */
    private(set) var colors: ColorTable?
    /** `uFinishTable` and `uFinishParts`: the editor's last step (DevelopParams.finish), nil when it changes nothing. */
    public private(set) var finish: FinishTable?
    /** The film's print table for Display P3, or nil: the sRGB one (its result is then converted). */
    public private(set) var printLut: LutData?
    public let whiteBalance: [Float]  // column-major 3x3
    public let exposure: Float
    public let contrast: Float
    public let saturation: Float
    public let shadows: Float
    public let highlights: Float
    public let blacks: Float
    public let whites: Float
    public let denoise: Float
    /** 0..1: the coarse denoise stage, for the slider's top third (see wideDenoiseFrom). */
    public let denoiseWide: Float
    /** Colour (chroma) denoise and its coarse stage, as denoise and denoiseWide. */
    public let colorDenoise: Float
    public let colorDenoiseWide: Float
    /** 0..1 AI denoise strength (RawNIND Linear Rec.2020, on the source region after the wavelet pre-pass, before the shader); 0 = off. */
    public let aiDenoise: Float
    public let grain: Float
    /** 0..1 clumping and 0..1 per-channel colour of the grain (`uGrainRoughness`, `uGrainColor`). */
    public let grainRoughness: Float
    public let grainColor: Float
    /** Loaded LUT matching DevelopParams.lut, or nil for none (always nil while a film stock is on). */
    public let lut: LutData?
    public let lutAmount: Float
    public let lens: LensTransform
    public let sharpening: Float
    /** -1..1 edge-aware mid-frequency detail (`uLocalContrast`). */
    public let localContrast: Float
    public let highpassContrast: Float
    /** Small (about 512 px) copy of the whole image, the large-radius blur for high-pass contrast. */
    public let base: PreviewImage?
    public let bloom: Float
    /** Highlight-boosted copies of the whole image: ~512 px (halo) and ~128 px (long tail). */
    public let bloomHalo: PreviewImage?
    public let bloomTail: PreviewImage?
    public let skinRetouch: Float
    public let skinMask: SkinMask?
    /** Multiplies the grain cell size (1 = film-scaled default, ~1/3200 of the long edge). */
    public let grainSizeScale: Float
    /** 1 = purity-limited saturation and soft gamut compression (no hard colour clipping), 0 = off. */
    public let gamutSoft: Float
    /** `uToneMapper`: ToneMapper.shaderId. */
    public let toneMapper: Int
    /** `uDisplaySource`: 1 for a JPEG/HEIC (DevelopParams.displaySource of the as-shot defaults), else 0. */
    public let displaySource: Float
    /** Mask layers packed for the shader (see packLayers). */
    public var layers: LayerUniforms
    /** Light leaks over the finished picture (shaders/light_leak.glsl). */
    public let leaks: LeakUniforms
    /** Generated film leaks over the finished picture (shaders/film_leak.glsl). */
    public let filmLeaks: FilmLeakUniforms
    /** Lens flares over the finished picture, after the film leaks (shaders/lens_flare.glsl). */
    public let flares: FlareUniforms
    /** Censor layers for the censor pre-pass (CensorPass), or nil: nothing censored. */
    public let censor: CensorUniforms?
    /** Light effects over the finished picture, after the leaks (shaders/light_fx.glsl). */
    public let fx: FxUniforms
    /** Film stock (shaders/film_form.glsl) matching DevelopParams.film, or nil for none. */
    public let film: FilmData?
    /** 0..1 blend of the film render over AgX; 0 = off. */
    public let filmAmount: Float
    /** Film grain and halation/scatter amounts, 1 = the stock as formation.json describes it. */
    public let filmGrain: Float
    public let halation: Float
    /** `uCurve`: DevelopParams.curves as ToneCurves.table(), or nil when they are all the identity. */
    public let curve: [Float]?
    /** `uClipLevel`: DevelopParams.clipLevel of the as-shot defaults (blown highlights), 0 = unknown. */
    public let clipLevel: Float
    /** Horizontal anamorphic flare strength (`uAnamorphic`, 0 = off) and coating tint (`uAnamorphicTint`). */
    public let anamorphic: Float
    public let anamorphicTint: [Float]
    public let anamorphicLength: [Float]
    public let anamorphicBar: [Float]
    /** What the flare scatters light from (FlareSource, `uFlare`), or nil: no flare. */
    public let flareSource: PreviewImage?
    /** The whole-image copy the lens blur starts from (BokehTexture, `uBokeh`), or nil: no lens blur. */
    public let bokehSource: PreviewImage?
    /** The portrait depth map (`uDepthMap`) and `uDepthBlur`: max disc radius in full-resolution pixels (0 = off), focus, falloff, edge softness (0..1). */
    public let depthMap: DepthMap?
    public let depthBlurPx: Float
    public let depthFocus: Float
    public let depthFalloff: Float
    public let depthEdge: Float
    /** Portrait retouch: the gains map (PortraitRetouch, packed into the skin texture) and `uSkinFix`, 0 = off. */
    public let retouchMap: RetouchMap?
    public let skinFix: Float
    /** Exponent of the luminance-only gain `pow(Y / 0.18, x)` (`uLumaContrast`); 0 = neutral. */
    public let lumaContrast: Float
    /** `uMonoFx`: 1 when the picture is black and white, so the leaks and effects go grey too. */
    public let monoFx: Float

    public init(whiteBalance: [Float], exposure: Float, contrast: Float, saturation: Float, shadows: Float,
                highlights: Float, blacks: Float, whites: Float, denoise: Float, denoiseWide: Float,
                colorDenoise: Float, colorDenoiseWide: Float, aiDenoise: Float = 0, grain: Float, grainRoughness: Float = 0, grainColor: Float = 0.15,
                lut: LutData?, lutAmount: Float, lens: LensTransform, sharpening: Float, localContrast: Float = 0,
                highpassContrast: Float,
                base: PreviewImage?, bloom: Float, bloomHalo: PreviewImage?, bloomTail: PreviewImage?,
                skinRetouch: Float, skinMask: SkinMask?, grainSizeScale: Float = 1, gamutSoft: Float = 1,
                toneMapper: Int = 0, displaySource: Float = 0, layers: LayerUniforms = .none, leaks: LeakUniforms = .none,
                filmLeaks: FilmLeakUniforms = .none, flares: FlareUniforms = .none, censor: CensorUniforms? = nil, fx: FxUniforms = .none,
                film: FilmData? = nil, filmAmount: Float = 0,
                filmGrain: Float = 1, halation: Float = 1, curve: [Float]? = nil, clipLevel: Float = 0,
                anamorphic: Float = 0, anamorphicTint: [Float] = AnamorphicColor.neutral.tintVec(ghosts: false),
                anamorphicLength: [Float] = AnamorphicColor.neutral.lengthVec,
                anamorphicBar: [Float] = AnamorphicColor.neutral.barVec, flareSource: PreviewImage? = nil,
                bokehSource: PreviewImage? = nil, retouchMap: RetouchMap? = nil, skinFix: Float = 0,
                lumaContrast: Float = 0, monoFx: Float = 0, depthMap: DepthMap? = nil, depthBlurPx: Float = 0,
                depthFocus: Float = 0.2, depthFalloff: Float = 0.5, depthEdge: Float = 0.3) {
        self.whiteBalance = whiteBalance
        self.exposure = exposure
        self.contrast = contrast
        self.saturation = saturation
        self.shadows = shadows
        self.highlights = highlights
        self.blacks = blacks
        self.whites = whites
        self.denoise = denoise
        self.denoiseWide = denoiseWide
        self.colorDenoise = colorDenoise
        self.colorDenoiseWide = colorDenoiseWide
        self.aiDenoise = aiDenoise
        self.grain = grain
        self.grainRoughness = grainRoughness
        self.grainColor = grainColor
        self.lut = lut
        self.lutAmount = lutAmount
        self.lens = lens
        self.sharpening = sharpening
        self.localContrast = localContrast
        self.highpassContrast = highpassContrast
        self.base = base
        self.bloom = bloom
        self.bloomHalo = bloomHalo
        self.bloomTail = bloomTail
        self.skinRetouch = skinRetouch
        self.skinMask = skinMask
        self.grainSizeScale = grainSizeScale
        self.gamutSoft = gamutSoft
        self.toneMapper = toneMapper
        self.displaySource = displaySource
        self.layers = layers
        self.leaks = leaks
        self.filmLeaks = filmLeaks
        self.flares = flares
        self.censor = censor
        self.fx = fx
        self.film = film
        self.filmAmount = filmAmount
        self.filmGrain = filmGrain
        self.halation = halation
        self.curve = curve
        self.clipLevel = clipLevel
        self.anamorphic = anamorphic
        self.anamorphicTint = anamorphicTint
        self.anamorphicLength = anamorphicLength
        self.anamorphicBar = anamorphicBar
        self.flareSource = flareSource
        self.bokehSource = bokehSource
        self.retouchMap = retouchMap
        self.skinFix = skinFix
        self.lumaContrast = lumaContrast
        self.monoFx = monoFx
        self.depthMap = depthMap
        self.depthBlurPx = depthMap != nil ? depthBlurPx : 0
        self.depthFocus = depthFocus
        self.depthFalloff = depthFalloff
        self.depthEdge = depthEdge
    }

    /**
     * Extra source pixels needed around an output region for the spatial effects
     * (denoise, sharpening, skin smoothing), so tiles join seamlessly.
     */
    public var spatialMargin: Int {
        var retouch = 0
        if skinRetouch > 0, let skinMask, skinMask.hasSkin { retouch = Int(skinMask.sigmaPx * 2.4) + 4 }
        let wide = denoiseWide > 0 || colorDenoiseWide > 0 ? Self.wideDenoiseMargin : 0
        // The wavelet denoise pre-pass runs before the shader, so its reach adds to the shader's.
        let prePass = denoise > 0 || colorDenoise > 0 ? WaveletDenoise.margin : 0
        // AI denoise runs on the source region (after the wavelet pre-pass, before the shader): its reach adds to both.
        let ai = aiDenoise > 0 ? AiDenoiser.margin : 0
        return max(ZoomMath.halo, retouch, wide) + prePass + ai
    }

    /**
     * AgX puts display white ~6.5 EV above middle grey, but a sensor clips only
     * ~2.5 EV above it. This base lift (as darktable does for AgX/filmic) puts
     * clipped highlights near display white at Exposure 0.
     */
    private static let baseExposureEv: Float = 0.7

    /** Denoise above this adds the coarse stage, fully at 100 (high-ISO noise the fine stage can't reach). */
    public static let wideDenoiseFrom: Float = 65

    /** Source pixels the coarse stage reads around a pixel (chroma radius 18 px, plus bilinear). */
    public static let wideDenoiseMargin = 20

    /** Grain Size slider -> cell size factor: 1 at 25, doubling every 25 (0.5..8). */
    public static func grainSizeFactor(_ size: Float) -> Float { powf(2, (size - 25) / 25) }

    /** Halation slider -> amount: the stock's own at 100 (0..1 below it), above it doubling every 25 (16 at 200). */
    public static func halationGain(_ halation: Float) -> Float {
        halation <= 100 ? halation / 100 : powf(2, (halation - 100) / 25)
    }

    public static func wideDenoise(_ denoise: Float) -> Float {
        ((denoise - wideDenoiseFrom) / (100 - wideDenoiseFrom)).clamped(0, 1)
    }

    /**
     * [asShot] holds the defaults the image was decoded with (its as-shot temperature/tint).
     * [grainSizeScale] / [grainStrength]: grain cell size and amplitude factors, for apps that size grain
     * differently. [maskView]: mask layer whose mask is shown in red (Masks tool), or nil. [brushFor]: each layer's
     * painted mask (the session's cache); none by default (Auto, Camera). [film]: the loaded film stock for
     * DevelopParams.film (Pro, Auto, Camera). [censorFor]: painted coverage of each censor layer (the session's cache);
     * [censorSource]: whole-image copy the censor effects average (the session preview), nil: nothing censored;
     * [censorView]: the Censor panel's Show cover.
     */
    public static func from(_ p: DevelopParams, asShot: DevelopParams, lut: LutData?, lens: LensTransform,
                            base: PreviewImage?, bloomSources: BloomSources?, skinMask: SkinMask?,
                            grainSizeScale: Float = 1, grainStrength: Float = 1, maskView: String? = nil,
                            brushFor: (MaskLayer) -> BrushRaster? = { _ in nil },
                            film: FilmData? = nil, flareSource: PreviewImage? = nil,
                            bokehSource: PreviewImage? = nil, retouchMap: RetouchMap? = nil,
                            depthMap: DepthMap? = nil, checkView: Int = 0,
                            censorFor: (CensorLayer) -> CensorRaster? = { _ in nil }, censorSource: PreviewImage? = nil,
                            censorView: Bool = false, colorView: (layer: String?, index: Int)? = nil) -> ShaderParams {
        let filmUsed = film.flatMap { $0.stock.id == p.film ? $0 : nil }
        let sourceWhite = WhiteBalance.xyFromTempTint(Double(asShot.temperature), Double(asShot.tint))
        let targetWhite = WhiteBalance.xyFromTempTint(Double(p.temperature), Double(p.tint))
        // White balance, then the channel order, the RGB primaries adjustment and the B&W filter; all 3x3 in linear Rec.2020.
        let whiteBalance = Mat3.toGlColumnMajor(
            Mat3.multiply(p.bwFilter.matrix(),
                          Mat3.multiply(Primaries.fromParams(p),
                                        Mat3.multiply(p.channelOrder.matrix(),
                                                      WhiteBalance.rebalanceMatrix(asShotXY: sourceWhite, targetXY: targetWhite)))))
        let exposure = powf(2, p.exposure + baseExposureEv)
        let contrast = powf(2, p.contrast / 100 * 0.7)
        let (w, h) = (lens.width, lens.height)
        // The Censor's light first: when all places are taken, a cover never goes without.
        let coveringLeaks = Censor.leaks(p.censor, Float(w), Float(h))
        let coveringFlares = Censor.flares(p.censor, Float(w), Float(h))
        let made = ShaderParams(
            whiteBalance: whiteBalance,
            exposure: exposure,
            contrast: contrast,
            saturation: 1 + p.saturation / 100,
            shadows: p.shadows / 100,
            highlights: p.highlights / 100,
            blacks: p.blacks / 100,
            whites: p.whites / 100,
            denoise: p.denoise / 100,
            denoiseWide: wideDenoise(p.denoise),
            colorDenoise: p.effectiveColorDenoise / 100,
            colorDenoiseWide: wideDenoise(p.effectiveColorDenoise),
            aiDenoise: min(1, max(0, p.aiDenoise / 100)),
            grain: p.grain / 100 * grainStrength,
            grainRoughness: p.grainRoughness / 100,
            grainColor: p.grainColor / 100,
            // Film replaces the user LUT (Pro keeps the choice for when Film is turned off).
            lut: lut?.id == p.lut && p.film == nil ? lut : nil,
            lutAmount: p.lutAmount / 100,
            lens: lens,
            sharpening: p.sharpening / 100,
            localContrast: p.localContrast / 100,
            highpassContrast: p.highpassContrast / 100,
            base: base,
            bloom: p.bloom / 100 * (0.35 + 0.4 * p.bloom / 100),  // up to 75% of the light scattered
            bloomHalo: bloomSources?.halo,
            bloomTail: bloomSources?.tail,
            skinRetouch: p.skinRetouch / 100,
            skinMask: skinMask,
            grainSizeScale: grainSizeScale * grainSizeFactor(p.grainSize),
            toneMapper: p.toneMapper.shaderId,
            displaySource: asShot.displaySource ? 1 : 0,
            layers: packLayers(p.masks, imageWidth: lens.width, imageHeight: lens.height, kelvin: p.temperature,
                               tint: p.tint, clarityReady: base != nil, viewId: maskView, brushFor: brushFor,
                               retouchMapStrength: retouchMap?.strength ?? 0, checkView: checkView,
                                 colorViewLayer: colorView?.layer),
            leaks: LightLeaks.pack(p.leaks, imageWidth: lens.width, imageHeight: lens.height),
            filmLeaks: FilmLeaks.pack(coveringLeaks + p.filmLeaks, imageWidth: w, imageHeight: h, free: Set(coveringLeaks.map(\.id))),
            flares: LensFlares.pack(coveringFlares + p.flares, imageWidth: w, imageHeight: h),
            censor: CensorUniforms.pack(p.censor, imageWidth: w, imageHeight: h, rasterFor: censorFor, source: censorSource,
                                        whiteBalance: whiteBalance, exposure: exposure, contrast: contrast, leaks: p.filmLeaks,
                                        flares: p.flares, view: censorView,
                                        agxMatrices: p.toneMapper.shaderId == 0 && !asShot.displaySource),
            fx: LightEffects.pack(p.fx, imageWidth: lens.width, imageHeight: lens.height),
            film: filmUsed,
            filmAmount: filmUsed != nil ? (p.filmAmount / 100).clamped(0, 1) : 0,
            filmGrain: p.filmGrain / 100,
            halation: halationGain(p.halation),
            curve: p.curves.table(),
            clipLevel: asShot.clipLevel,
            anamorphic: p.anamorphic / 100 * (0.35 + 0.65 * p.anamorphic / 100),
            anamorphicTint: p.channelOrder.before(p.anamorphicColor.tintVec(ghosts: p.anamorphicGhosts)),
            anamorphicLength: p.channelOrder.before(p.anamorphicColor.lengthVec),
            anamorphicBar: p.channelOrder.before(p.anamorphicColor.barVec),
            flareSource: flareSource, bokehSource: bokehSource, retouchMap: retouchMap,
            skinFix: PortraitRetouch.skinFix(params: p, map: retouchMap),
            lumaContrast: powf(2, p.lumaContrast / 100 * 0.7) - 1,
            monoFx: isMono(p) ? 1 : 0,
            depthMap: depthMap,
            depthBlurPx: p.depthBlur / 100 * Masks.maxLensBlur * Float(max(lens.width, lens.height)),
            depthFocus: (p.depthFocus / 100).clamped(0, 1), depthFalloff: (p.depthFalloff / 100).clamped(0, 1),
            depthEdge: (p.depthEdge / 100).clamped(0, 1))
        made.channelOrder = p.channelOrder
        made.tone = ToneTable.of(p.tone)
        // The layers' colours in the order the layers were packed in; the view names its layer by id.
        var shown: (row: Int, index: Int)?
        if let v = colorView {
            let row = v.layer == nil ? 0 : made.layers.colorViewRow
            if v.layer == nil || row > 0 { shown = (row, v.index) }
        }
        // A black and white picture has no colours to change; what is left of them before monoFx would only darken its greys.
        if !isMono(p), p.saturation > -100 { made.colors = ColorTable.of([p.colorEdits] + made.layers.colors, view: shown) }
        made.finish = FinishTable(p.finish)
        if let i = p.imprint, i.on { made.imprint = i }
        if p.extremeHalation {
            made.filmHalo = FilmHalo.extremeStrength(mono: p.saturation <= -100 || isMono(p))
            made.extremeHalation = true
        } else if p.filmHalo > 0 {
            made.filmHalo = FilmHalo.strength(p.filmHalo, mono: p.saturation <= -100 || isMono(p))
        }
        if p.labSaturation && !isMono(p) { made.labSaturation = 1 }
        if p.wideColor && !isMono(p) {
            made.wide = 1
            if p.wideFilm { made.printLut = filmUsed?.printP3 }
        }
        return made
    }

    /** The colour space of the finished picture's values. */
    public var outputSpace: CGColorSpace { ColorProfiles.space(p3: wide > 0) }

    /// The picture is black and white: Camera's B&W mode (DevelopParams.monoFx) or a bundled mono LUT at full strength.
    public static func isMono(_ p: DevelopParams) -> Bool {
        p.monoFx || (p.film == nil && p.lutAmount >= 100 && Looks.isMonochromeLut(p.lut))
    }

    /** Full layer temperature offset (100) moves the white this many mireds; + = warmer, as the global slider. */
    private static let layerMiredRange = 100.0

    /**
     * Packs the layers that change the image (plus [viewId], the layer whose mask is shown, even without
     * adjustments) into the shader's uniform arrays. Positions go from image fractions to full-resolution image
     * pixels. [clarityReady]: the base copy the clarity blur needs is loaded (as for the global slider).
     * Mirrors Android's and web's ShaderParams.packLayers.
     */
    public static func packLayers(_ masks: [MaskLayer], imageWidth: Int, imageHeight: Int, kelvin: Float, tint: Float,
                                  clarityReady: Bool, viewId: String? = nil,
                                  brushFor: (MaskLayer) -> BrushRaster? = { _ in nil },
                                  retouchMapStrength: Float = 0, checkView: Int = 0, colorViewLayer: String? = nil) -> LayerUniforms {
        // A shown layer is packed also while it changes nothing: its mask is what is shown, or bounds its colour's range.
        let used = Array(masks.filter { $0.hasMask && (!$0.isIdentity || (($0.id == viewId || $0.id == colorViewLayer) && $0.enabled)) }
            .prefix(Masks.maxLayers))
        if used.isEmpty {
            if checkView < 0 {
                var empty = LayerUniforms.none
                empty.view = checkView
                return empty
            }
            return .none
        }
        let n = Masks.maxLayers
        var geom = [Float](repeating: 0, count: n * 4)
        var shape = [Float](repeating: 0, count: n * 4)
        var form = [Float](repeating: 0, count: n * 4)
        var tone = [Float](repeating: 0, count: n * 4)
        var color = [Float](repeating: 0, count: n * 4)
        var wbs = [Float](repeating: 0, count: n * 9)
        var brush = [BrushRaster?](repeating: nil, count: n)
        var blur = [Float](repeating: 0, count: n)
        var retouch = [Float](repeating: 0, count: n)
        var tones = [ToneTable?](repeating: nil, count: n)
        var view = 0
        var colorViewRow = 0
        let target = WhiteBalance.xyFromTempTint(Double(kelvin), Double(tint))
        let w = Float(imageWidth)
        let h = Float(imageHeight)
        let long = max(w, h)
        func put(_ values: [Float], into array: inout [Float], at o: Int) {
            for (k, v) in values.enumerated() { array[o + k] = v }
        }
        for (i, l) in used.enumerated() {
            let o = i * 4
            switch l.shape {
            case let .linear(sx0, sy0, sx1, sy1, curve):
                let x0 = sx0 * w
                let y0 = sy0 * h
                let dx = sx1 * w - x0
                let dy = sy1 * h - y0
                let len2 = max(dx * dx + dy * dy, 1)
                put([x0, y0, dx / len2, dy / len2], into: &geom, at: o)
                // Curvature: t grows by curveOffset(s) / length, with s the distance across the gradient.
                put([0, curve / 100 * Masks.curveScale * 4 / (long * len2.squareRoot()), 0, 0], into: &shape, at: o)
            case let .radial(cx, cy, rx, ry, angle, feather):
                let a = Double(angle) * .pi / 180
                put([cx * w, cy * h, 1 / max(rx * long, 1), 1 / max(ry * long, 1)], into: &geom, at: o)
                put([1, Float(cos(a)), Float(sin(a)), (feather / 100).clamped(0.01, 1)], into: &shape, at: o)
            case let .stripe(cx, cy, rx, ry, angle, feather, bend, taper):
                let a = Double(angle) * .pi / 180
                let rxPx = max(rx * long, 1)
                let ryPx = max(ry * long, 1)
                let f = (feather / 100).clamped(0.01, 1)
                put([cx * w, cy * h, 1 / rxPx, 1 / ryPx], into: &geom, at: o)
                put([3, Float(cos(a)), Float(sin(a)), f], into: &shape, at: o)
                // The ends fade over the same pixels as the sides.
                put([LightLeaks.bendCurvature(bend, rxPx: rxPx), (taper / 100).clamped(-1, 1), min(1, f * ryPx / rxPx), 0],
                    into: &form, at: o)
            case .brush:
                put([2, 0, 0, 0], into: &shape, at: o)  // only the painted mask
            }
            let a = l.adjust
            put([a.exposure, a.contrast / 100 * 0.7, a.highlights / 100, a.shadows / 100], into: &tone, at: o)
            put([1 + a.saturation / 100, clarityReady ? a.clarity / 100 : 0, l.opacity / 100, l.invert ? 1 : 0],
                into: &color, at: o)
            let mired = 1e6 / Double(kelvin) - Double(a.temperature) / 100 * layerMiredRange
            let layerWhite = WhiteBalance.xyFromTempTint(1e6 / max(mired, 1), Double(tint + a.tint))
            let wb = a.temperature == 0 && a.tint == 0
                ? Mat3.diagonal(1, 1, 1)
                : WhiteBalance.rebalanceMatrix(asShotXY: target, targetXY: layerWhite)
            put(Mat3.toGlColumnMajor(wb), into: &wbs, at: i * 9)
            blur[i] = a.lensBlur / 100 * Masks.maxLensBlur * long
            // Without a map (none made yet, no face) there is nothing to scale.
            retouch[i] = retouchMapStrength > 0 ? min(2.5, a.retouch / retouchMapStrength) : 0
            tones[i] = ToneTable.of(a.tone)
            if l.id == viewId { view = i + 1 }
            if l.id == colorViewLayer { colorViewRow = i + 1 }
            if !l.strokes.isEmpty { brush[i] = brushFor(l) }
        }
        if view == 0 && checkView < 0 { view = checkView }
        return LayerUniforms(count: used.count, geom: geom, shape: shape, tone: tone, color: color, whiteBalance: wbs,
                             view: view, brush: brush, form: form, blur: blur, retouch: retouch, tones: tones,
                             colors: used.map(\.adjust.colorEdits), colorViewRow: colorViewRow)
    }
}

/** The two highlight-boosted, downscaled images bloom scatters light from. */
public struct BloomSources: @unchecked Sendable {
    public let halo: PreviewImage
    public let tail: PreviewImage

    public init(halo: PreviewImage, tail: PreviewImage) {
        self.halo = halo
        self.tail = tail
    }
}

/** Mask layers packed for the shader's uniform arrays (see shaders/develop.glsl, layerMask). */
public struct LayerUniforms: @unchecked Sendable {
    public let count: Int
    public let geom: [Float]
    public let shape: [Float]
    public let tone: [Float]
    public let color: [Float]
    /** Masks.maxLayers column-major 3x3 matrices. */
    public let whiteBalance: [Float]
    /** 0 = off, >0 = shown layer's packed index + 1, <0 = retouch check view mode. */
    public var view: Int
    /** Painted mask of each packed layer (nil = no strokes). */
    public var brush: [BrushRaster?]
    /** Stripe only: bend curvature (1/px), taper -1..1, end feather (in half lengths), 0 (`uMaskForm`). */
    public var form = [Float](repeating: 0, count: 4 * Masks.maxLayers)
    /** Lens blur radius of each layer at full mask, full-resolution pixels (`uLayerBlur`); 0 = none. */
    public var blur = [Float](repeating: 0, count: Masks.maxLayers)
    /** Portrait retouch of each layer at full mask, as a multiple of the gains map (`uLayerRetouch`). */
    public var retouch = [Float](repeating: 0, count: Masks.maxLayers)
    /** Each layer's own levels and curves (`uLayerToneParts` and its rows of `uToneTable`). */
    public var tones = [ToneTable?](repeating: nil, count: Masks.maxLayers)
    /** Each packed layer's colours (`uColorTable`'s rows after the photo's). */
    var colors: [[ColorEdit]] = []
    /** The row of the layer whose colour's range is shown (its packed index + 1), 0 = none. */
    var colorViewRow = 0

    public static let none = LayerUniforms(
        count: 0, geom: [Float](repeating: 0, count: 4 * Masks.maxLayers), shape: [Float](repeating: 0, count: 4 * Masks.maxLayers),
        tone: [Float](repeating: 0, count: 4 * Masks.maxLayers), color: [Float](repeating: 0, count: 4 * Masks.maxLayers),
        whiteBalance: [Float](repeating: 0, count: 9 * Masks.maxLayers), view: 0, brush: [BrushRaster?](repeating: nil, count: Masks.maxLayers))

    /** Where in the atlas (uBrushMask) the painted masks lie: only they take room, in the layers' order. */
    struct Atlas {
        /** By slot, row after row. */
        let rasters: [BrushRaster]
        let columns: Int
        let rows: Int

        init(_ brush: [BrushRaster?]) {
            rasters = brush.compactMap { $0 }
            columns = max(Int(Double(rasters.count).squareRoot().rounded(.up)), 1)
            rows = max((rasters.count + columns - 1) / columns, 1)
        }

        func slot(_ r: BrushRaster) -> Int? { rasters.firstIndex { $0 === r } }
        /** Pixels of one slot. */
        var width: Int { rasters.first?.width ?? 1 }
        var height: Int { rasters.first?.height ?? 1 }
    }

    var atlas: Atlas { Atlas(brush) }

    /**
     * What the staged preview's detail pass has to know of the layers: only those with clarity or retouch, and of them only what
     * those two and the mask are made of. Everything else a layer does comes after that pass.
     */
    var forDetail: LayerUniforms {
        let used = (0..<count).filter { color[$0 * 4 + 1] != 0 || retouch[$0] != 0 }
        var out = LayerUniforms.none
        guard !used.isEmpty else { return out }
        func pick(_ a: [Float], _ n: Int = 4) -> [Float] {
            var b = [Float](repeating: 0, count: a.count)
            for (to, from) in used.enumerated() { for k in 0..<n { b[to * n + k] = a[from * n + k] } }
            return b
        }
        var masks = pick(color)
        for i in used.indices { masks[i * 4] = 0 }
        out = LayerUniforms(count: used.count, geom: pick(geom), shape: pick(shape), tone: out.tone, color: masks, whiteBalance: out.whiteBalance,
                            view: 0, brush: out.brush, form: pick(form), blur: out.blur, retouch: pick(retouch, 1))
        for (to, from) in used.enumerated() { out.brush[to] = brush[from] }
        return out
    }
}
