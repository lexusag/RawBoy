package app.rawboy.gl

import app.rawboy.color.ChannelOrder
import app.rawboy.color.Mat3
import app.rawboy.color.Primaries
import app.rawboy.color.WhiteBalance
import app.rawboy.develop.AnamorphicColor
import app.rawboy.develop.BrushRaster
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FilmLeakUniforms
import app.rawboy.develop.FilmLeaks
import app.rawboy.develop.FinishTable
import app.rawboy.develop.FxUniforms
import app.rawboy.develop.Imprint
import app.rawboy.develop.LeakUniforms
import app.rawboy.develop.LightEffects
import app.rawboy.develop.LightLeaks
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.MaskShape
import app.rawboy.develop.Masks
import app.rawboy.develop.ToneTable
import app.rawboy.export.DepthMap
import app.rawboy.export.ImprintOverlay
import app.rawboy.film.FilmData
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import app.rawboy.retouch.PortraitRetouch
import app.rawboy.retouch.RetouchMap
import app.rawboy.retouch.SkinMask
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/** Uniform values derived from [DevelopParams]; immutable so it can cross threads. */
class ShaderParams(
    val whiteBalance: FloatArray, // column-major 3x3
    val exposure: Float,
    val contrast: Float,
    /** Exponent of the luminance-only contrast gain, `pow(Y / 0.18, lumaContrast)`; 0 = neutral. */
    val lumaContrast: Float,
    val saturation: Float,
    val shadows: Float,
    val highlights: Float,
    val blacks: Float,
    val whites: Float,
    /** Luminance denoise, 0..1. */
    val denoise: Float,
    /** 0..1: the coarse luminance denoise stage, for the slider's top third (see [WIDE_DENOISE_FROM]). */
    val denoiseWide: Float,
    /** Colour (chroma) denoise and its coarse stage, as [denoise] and [denoiseWide]. */
    val colorDenoise: Float,
    val colorDenoiseWide: Float,
    val grain: Float,
    /** 0..1 clumping and 0..1 per-channel colour of the grain (`uGrainRoughness`, `uGrainColor`). */
    val grainRoughness: Float,
    val grainColor: Float,
    /** Loaded LUT matching DevelopParams.lut, or null for none (always null while a film stock is on). */
    val lut: LutData?,
    val lutAmount: Float,
    val lens: LensTransform,
    val sharpening: Float,
    /** -1..1 edge-aware mid-frequency detail (`uLocalContrast`). */
    val localContrast: Float,
    val highpassContrast: Float,
    /** Small (about 512 px) copy of the whole image, the large-radius blur for high-pass contrast. */
    val base: PreviewImage?,
    val bloom: Float,
    /** Highlight-boosted copies of the whole image: ~512 px (halo) and ~128 px (long tail). */
    val bloomHalo: PreviewImage?,
    val bloomTail: PreviewImage?,
    val skinRetouch: Float,
    val skinMask: SkinMask?,
    /** Cached modular Portrait retouch map (RGBA16F: R = skin mask, GBA = log2 RGB gains), or null. */
    val retouchMap: RetouchMap? = null,
    /** Global Portrait retouch multiplier (`uSkinFix`), 0 = off. */
    val skinFix: Float = 0f,
    /** Negative `uMaskView` visual check aid (-1 skin mask, -2 tone, -3 colour, -10..-110 spots), 0 = off. */
    val checkView: Int = 0,
    /** Multiplies the grain cell size (1 = film-scaled default, ~1/3200 of the long edge). */
    val grainSizeScale: Float = 1f,
    /** 1 = purity-limited saturation and soft gamut compression (no hard colour clipping), 0 = off. */
    val gamutSoft: Float = 1f,
    /** `uToneMapper`: [app.rawboy.develop.ToneMapper.shaderId]. */
    val toneMapper: Int = 0,
    /** `uDisplaySource`: 1 for a JPEG/HEIC (DevelopParams.displaySource of the as-shot defaults), else 0. */
    val displaySource: Float = 0f,
    /** Mask layers packed for the shader (see [packLayers]). */
    val layers: LayerUniforms = LayerUniforms.NONE,
    /** Film stock (shaders/film_form.glsl) matching DevelopParams.film, or null for none. */
    val film: FilmData? = null,
    /** 0..1 blend of the film render over AgX; 0 = off. */
    val filmAmount: Float = 0f,
    /** Film grain and halation/scatter amounts, 1 = the stock as formation.json describes it. */
    val filmGrain: Float = 1f,
    val halation: Float = 1f,
    /** `uCurve`: DevelopParams.curves as [app.rawboy.develop.ToneCurves.table], or null when they are all the identity. */
    val curve: FloatArray? = null,
    /** `uClipLevel`: DevelopParams.clipLevel of the as-shot defaults (blown highlights), 0 = unknown. */
    val clipLevel: Float = 0f,
    /** Light leaks over the finished picture (shaders/light_leak.glsl). */
    val leaks: LeakUniforms = LeakUniforms.NONE,
    /** Generated film leaks over the finished picture (shaders/film_leak.glsl). */
    val filmLeaks: FilmLeakUniforms = FilmLeakUniforms.NONE,
    /** Light effects over the finished picture, after the leaks (shaders/light_fx.glsl). */
    val fx: FxUniforms = FxUniforms.NONE,
    /** ~1536 px copy of the whole image the lens blur works from (BokehTexture), or null. */
    val bokehSource: PreviewImage? = null,
    /** Horizontal anamorphic flare strength (`uAnamorphic`, 0 = off) and coating tint (`uAnamorphicTint`). */
    val anamorphic: Float = 0f,
    val anamorphicTint: FloatArray = AnamorphicColor.NEUTRAL.tintVec(false),
    val anamorphicLength: FloatArray = AnamorphicColor.NEUTRAL.lengthVec(),
    val anamorphicBar: FloatArray = AnamorphicColor.NEUTRAL.barVec(),
    /** [DevelopParams.channelOrder], already in [whiteBalance]: a film's halation is added before it and keeps its own colour. */
    val channelOrder: ChannelOrder = ChannelOrder.RGB,
    /** What the flare scatters light from ([FlareSource], `uFlare`), or null: no flare. */
    val flareSource: PreviewImage? = null,
    /** `uMonoFx`: 1 when the picture is black and white, so the leaks and effects go grey too. */
    val monoFx: Float = 0f,
    /** Upright normalized depth map (`uDepthMap`), or null when none is available. */
    val depthMap: DepthMap? = null,
    /** Max portrait depth blur disc radius in full-resolution pixels (`uDepthBlur.x`); 0 = off. */
    val depthBlurPx: Float = 0f,
    /** Normalized focus depth `0..1` (`uDepthBlur.y`) and depth-of-field falloff `0..1` (`uDepthBlur.z`). */
    val depthFocus: Float = 0.2f,
    val depthFalloff: Float = 0.5f,
    /** Edge softness `0..1` (`uDepthBlur.w`): how gradually the blur starts at a subject's edge. */
    val depthEdge: Float = DEFAULT_DEPTH_EDGE,
    /**
     * Live colour denoise 0..[LIVE_CHROMA_MAX] (`uLiveChroma`, main_body.glsl's `liveChroma`): the pixel's chroma
     * towards the area's around it in the 512 px live base copy, for Camera's RAW video at high ISO
     * ([app.rawboy.auto.analysis.LiveNoiseGate]); 0 = off. Without a base copy it does nothing.
     */
    val liveChroma: Float = 0f,
    /** `uLiveChroma.y`: about how many full-resolution pixels around the pixel [liveChroma] reads. */
    val liveChromaFootprint: Float = LIVE_CHROMA_FOOTPRINT,
    /** The grain stays where it is from frame to frame (Camera's photo viewfinder), so the live renderer draws it once ([GrainField]). */
    val stillGrain: Boolean = false,
    /** Levels and curves of RawBoy Camera's photo editor (`uToneTable`, `uToneParts`), or null: none. */
    val tone: ToneTable? = null,
    /** The editor's last step (`uFinishParts`), or null: none. */
    val finish: FinishTable? = null,
    /** `uFilmHalo` ([FilmHalo.strength] or [FilmHalo.extremeStrength]); drawn with [haloSource] or live in the viewfinder. */
    val filmHalo: FloatArray = FloatArray(4),
    /** True when [filmHalo] uses [FilmHalo.EXTREME_SPREAD] (Android Camera FX Extreme halation mode). */
    val extremeHalation: Boolean = false,
    /** What the Halation effect takes its light from ([FilmHalo.source]). */
    val haloSource: PreviewImage? = null,
    /** The film frame or date stamp laid over the photo in the preview, or null: none, or switched off. */
    val imprint: Imprint? = null,
) {
    /** Printed on a photo without colour, a frame or stamp has none either. */
    val isMonochrome: Boolean get() = saturation <= 0f || monoFx > 0f

    val imprintKey: ImprintOverlay.Key?
        get() = imprint?.let { ImprintOverlay.Key(it, isMonochrome, lens.outputWidth, lens.outputHeight) }

    /** Something is on that only the editor's version of the shader draws ([Shaders.fragment]). */
    val editor: Boolean
        get() = tone != null || finish != null || layers.tones.any { it != null } || (haloSource != null && filmHalo[0] > 0f)

    /**
     * Extra source pixels needed around an output region for the spatial effects
     * (denoise, sharpening, skin smoothing), so tiles join seamlessly.
     */
    val spatialMargin: Int
        get() {
            val retouch = if (skinRetouch > 0f && skinMask?.hasSkin == true) (skinMask.sigmaPx * 2.4f).toInt() + 4 else 0
            val wide = if (denoiseWide > 0f || colorDenoiseWide > 0f) WIDE_DENOISE_MARGIN else 0
            // The wavelet denoise pre-pass runs before the shader, so its reach adds to the shader's.
            val prePass = if (denoise > 0f || colorDenoise > 0f) WaveletDenoise.MARGIN else 0
            return maxOf(ZoomMath.HALO, retouch, wide) + prePass
        }

    companion object {
        /**
         * AgX puts display white ~6.5 EV above middle grey, but a sensor clips only
         * ~2.5 EV above it. This base lift (as darktable does for AgX/filmic) puts
         * clipped highlights near display white at Exposure 0.
         */
        private const val BASE_EXPOSURE_EV = 0.7f

        /** Portrait blur edge softness 0..1 (`uDepthBlur.w`) for Camera's portraits; web Pro's slider defaults to the same 30. */
        const val DEFAULT_DEPTH_EDGE = 0.3f

        /** The picture is black and white: Camera's B&W mode ([DevelopParams.monoFx]) or a bundled mono LUT at full strength. */
        fun isMono(p: DevelopParams): Boolean =
            p.monoFx || (p.film == null && p.lutAmount >= 100f && app.rawboy.auto.looks.Looks.isMonochromeLut(p.lut))

        /** Denoise above this adds the coarse stage, fully at 100 (high-ISO noise the fine stage can't reach). */
        const val WIDE_DENOISE_FROM = 65f

        /** Source pixels the coarse stage reads around a pixel (chroma radius 18 px, plus bilinear). */
        const val WIDE_DENOISE_MARGIN = 20

        /** Grain Size slider -> cell size factor: 1 at 25, doubling every 25 (0.5..8). */
        fun grainSizeFactor(size: Float): Float = 2f.pow((size - 25f) / 25f)

        /** Halation slider -> amount: the stock's own at 100 (0..1 below it), above it doubling every 25 (16 at 200). */
        fun halationGain(halation: Float): Float = if (halation <= 100f) halation / 100f else 2f.pow((halation - 100f) / 25f)

        /** `uLiveChroma.y`: the live colour denoise reads about this many full-resolution pixels around. */
        const val LIVE_CHROMA_FOOTPRINT = 8f

        /** The strongest [ShaderParams.liveChroma] (Camera's High video denoise asks for 3× the noise's own). */
        const val LIVE_CHROMA_MAX = 3f

        fun wideDenoise(denoise: Float): Float = ((denoise - WIDE_DENOISE_FROM) / (100f - WIDE_DENOISE_FROM)).coerceIn(0f, 1f)

        /** [asShot] holds the defaults the image was decoded with (its as-shot temperature/tint). */
        fun from(
            p: DevelopParams,
            asShot: DevelopParams,
            lut: LutData?,
            lens: LensTransform,
            base: PreviewImage?,
            bloomSources: BloomSources?,
            skinMask: SkinMask?,
            /** Grain cell size factor (see [grainSizeScale]) and amplitude factor, for apps that size grain differently. */
            grainSizeScale: Float = 1f,
            grainStrength: Float = 1f,
            /** Mask layer whose mask is shown in red (Masks tool), or null. */
            maskView: String? = null,
            maskBlue: Boolean = false,
            /** Each layer's painted mask (the session's cache); none by default (Auto, Camera). */
            brushFor: (MaskLayer) -> BrushRaster? = { null },
            /** Loaded film stock for DevelopParams.film (Camera). */
            film: FilmData? = null,
            /** See [ShaderParams.bokehSource]; lens blur stays off without it. */
            bokehSource: PreviewImage? = null,
            /** See [ShaderParams.flareSource]; the anamorphic flare stays off without it. */
            flareSource: PreviewImage? = null,
            /** See [ShaderParams.depthMap] and [ShaderParams.depthBlurPx] (in-camera portrait blur). */
            depthMap: DepthMap? = null,
            depthBlurPx: Float = 0f,
            depthFocus: Float = depthMap?.focusDepth ?: 0.2f,
            depthFalloff: Float = 0.5f,
            depthEdge: Float = DEFAULT_DEPTH_EDGE,
            /** Modular Portrait retouch map (unit 6 RGBA16F), or null. */
            retouchMap: RetouchMap? = null,
            /** Negative `uMaskView` check overlay code (0 = off). */
            checkView: Int = 0,
            /** See [ShaderParams.liveChroma]. */
            liveChroma: Float = 0f,
            /** See [ShaderParams.liveChromaFootprint]. */
            liveChromaFootprint: Float = LIVE_CHROMA_FOOTPRINT,
            /** See [ShaderParams.stillGrain]. */
            stillGrain: Boolean = false,
            /** See [ShaderParams.haloSource]; the Halation effect stays off without it. */
            haloSource: PreviewImage? = null,
        ): ShaderParams {
            val filmUsed = film?.takeIf { it.stock.id == p.film }
            val sourceWhite = WhiteBalance.xyFromTempTint(asShot.temperature.toDouble(), asShot.tint.toDouble())
            val targetWhite = WhiteBalance.xyFromTempTint(p.temperature.toDouble(), p.tint.toDouble())
            val skinFix = PortraitRetouch.skinFix(p, retouchMap)
            return ShaderParams(
                // White balance, then the channel order, the RGB primaries adjustment and the B&W filter; all 3x3 in linear Rec.2020.
                whiteBalance = Mat3.toGlColumnMajor(
                    Mat3.multiply(
                        p.bwFilter.matrix(),
                        Mat3.multiply(
                            Primaries.fromParams(p),
                            Mat3.multiply(p.channelOrder.matrix(), WhiteBalance.rebalanceMatrix(sourceWhite, targetWhite)),
                        ),
                    ),
                ),
                exposure = 2f.pow(p.exposure + BASE_EXPOSURE_EV),
                contrast = 2f.pow(p.contrast / 100f * 0.7f),
                lumaContrast = 2f.pow(p.lumaContrast / 100f * 0.7f) - 1f,
                saturation = 1f + p.saturation / 100f,
                shadows = p.shadows / 100f,
                highlights = p.highlights / 100f,
                blacks = p.blacks / 100f,
                whites = p.whites / 100f,
                denoise = p.denoise / 100f,
                denoiseWide = wideDenoise(p.denoise),
                colorDenoise = p.effectiveColorDenoise / 100f,
                colorDenoiseWide = wideDenoise(p.effectiveColorDenoise),
                grain = p.grain / 100f * grainStrength,
                grainRoughness = p.grainRoughness / 100f,
                grainColor = p.grainColor / 100f,
                // Film replaces the user LUT (Pro keeps the choice for when Film is turned off).
                lut = lut?.takeIf { it.id == p.lut && p.film == null },
                lutAmount = p.lutAmount / 100f,
                lens = lens,
                sharpening = p.sharpening / 100f,
                localContrast = p.localContrast / 100f,
                highpassContrast = p.highpassContrast / 100f,
                base = base,
                bloom = p.bloom / 100f * (0.35f + 0.4f * p.bloom / 100f), // up to 75% of the light scattered
                bloomHalo = bloomSources?.halo,
                bloomTail = bloomSources?.tail,
                skinRetouch = p.skinRetouch / 100f,
                skinMask = skinMask,
                retouchMap = retouchMap,
                skinFix = skinFix,
                checkView = checkView,
                grainSizeScale = grainSizeScale * grainSizeFactor(p.grainSize),
                toneMapper = p.toneMapper.shaderId,
                displaySource = if (asShot.displaySource) 1f else 0f,
                layers = packLayers(
                    p.masks, lens.width, lens.height, p.temperature, p.tint, base != null, maskView,
                    retouchMap?.strength ?: 0f, maskBlue, brushFor,
                ),
                film = filmUsed,
                filmAmount = if (filmUsed != null) (p.filmAmount / 100f).coerceIn(0f, 1f) else 0f,
                channelOrder = p.channelOrder,
                filmGrain = p.filmGrain / 100f,
                halation = halationGain(p.halation),
                curve = p.curves.table(),
                clipLevel = asShot.clipLevel,
                leaks = LightLeaks.pack(p.leaks, lens.width, lens.height),
                filmLeaks = FilmLeaks.pack(p.filmLeaks, lens.width, lens.height),
                fx = LightEffects.pack(p.fx, lens.width, lens.height),
                bokehSource = bokehSource,
                anamorphic = p.anamorphic / 100f * (0.35f + 0.65f * p.anamorphic / 100f),
                anamorphicTint = p.channelOrder.before(p.anamorphicColor.tintVec(p.anamorphicGhosts)),
                anamorphicLength = p.channelOrder.before(p.anamorphicColor.lengthVec()),
                anamorphicBar = p.channelOrder.before(p.anamorphicColor.barVec()),
                flareSource = flareSource,
                monoFx = if (isMono(p)) 1f else 0f,
                depthMap = depthMap,
                depthBlurPx = if (depthMap != null) depthBlurPx else 0f,
                depthFocus = depthFocus,
                depthFalloff = depthFalloff,
                depthEdge = depthEdge,
                liveChroma = liveChroma.coerceIn(0f, LIVE_CHROMA_MAX),
                liveChromaFootprint = liveChromaFootprint.coerceAtLeast(1f),
                stillGrain = stillGrain,
                tone = ToneTable.of(p.tone),
                finish = FinishTable.of(p.finish),
                filmHalo = when {
                    p.extremeHalation -> FilmHalo.extremeStrength(mono = p.saturation <= -100f || isMono(p))
                    p.filmHalo > 0f -> FilmHalo.strength(p.filmHalo, mono = p.saturation <= -100f || isMono(p))
                    else -> FloatArray(4)
                },
                extremeHalation = p.extremeHalation,
                haloSource = haloSource,
                imprint = p.imprint?.takeIf { it.on },
            )
        }

        /** Full layer temperature offset (100) moves the white this many mireds; + = warmer, as the global slider. */
        private const val LAYER_MIRED_RANGE = 100.0

        /**
         * Packs the layers that change the image (plus [viewId], the layer whose mask is shown, even without
         * adjustments) into the shader's uniform arrays. Positions go from image fractions to full-resolution image
         * pixels. [clarityReady]: the base copy the clarity blur needs is loaded (as for the global slider).
         * Mirrors web's ShaderParams.packLayers.
         */
        fun packLayers(
            masks: List<MaskLayer>,
            imageWidth: Int,
            imageHeight: Int,
            kelvin: Float,
            tint: Float,
            clarityReady: Boolean,
            viewId: String? = null,
            retouchStrength: Float = 0f,
            viewBlue: Boolean = false,
            brushFor: (MaskLayer) -> BrushRaster? = { null },
        ): LayerUniforms {
            val used = masks.filter { it.hasMask && (!it.isIdentity || (it.id == viewId && it.enabled)) }.take(Masks.MAX_LAYERS)
            if (used.isEmpty()) return LayerUniforms.NONE
            val n = Masks.MAX_LAYERS
            val geom = FloatArray(n * 4)
            val shape = FloatArray(n * 4)
            val form = FloatArray(n * 4)
            val tone = FloatArray(n * 4)
            val color = FloatArray(n * 4)
            val wbs = FloatArray(n * 9)
            val blur = FloatArray(n)
            val retouch = FloatArray(n)
            val brush = arrayOfNulls<BrushRaster>(n)
            val tones = arrayOfNulls<ToneTable>(n)
            var view = 0
            val target = WhiteBalance.xyFromTempTint(kelvin.toDouble(), tint.toDouble())
            val w = imageWidth.toFloat()
            val h = imageHeight.toFloat()
            val long = max(w, h)
            used.forEachIndexed { i, l ->
                val o = i * 4
                when (val s = l.shape) {
                    is MaskShape.Linear -> {
                        val x0 = s.x0 * w
                        val y0 = s.y0 * h
                        val dx = s.x1 * w - x0
                        val dy = s.y1 * h - y0
                        val len2 = max(dx * dx + dy * dy, 1f)
                        floatArrayOf(x0, y0, dx / len2, dy / len2).copyInto(geom, o)
                        // Curvature: t grows by curveOffset(s) / length, with s the distance across the gradient.
                        floatArrayOf(0f, s.curve / 100f * Masks.CURVE_SCALE * 4f / (long * sqrt(len2)), 0f, 0f).copyInto(shape, o)
                    }
                    is MaskShape.Radial -> {
                        val a = Math.toRadians(s.angle.toDouble())
                        floatArrayOf(s.cx * w, s.cy * h, 1f / max(s.rx * long, 1f), 1f / max(s.ry * long, 1f)).copyInto(geom, o)
                        floatArrayOf(1f, cos(a).toFloat(), sin(a).toFloat(), (s.feather / 100f).coerceIn(0.01f, 1f)).copyInto(shape, o)
                    }
                    is MaskShape.Stripe -> {
                        val a = Math.toRadians(s.angle.toDouble())
                        val rxPx = max(s.rx * long, 1f)
                        val ryPx = max(s.ry * long, 1f)
                        val feather = (s.feather / 100f).coerceIn(0.01f, 1f)
                        floatArrayOf(s.cx * w, s.cy * h, 1f / rxPx, 1f / ryPx).copyInto(geom, o)
                        floatArrayOf(3f, cos(a).toFloat(), sin(a).toFloat(), feather).copyInto(shape, o)
                        // The ends fade over the same pixels as the sides.
                        floatArrayOf(
                            LightLeaks.bendCurvature(s.bend, rxPx), (s.taper / 100f).coerceIn(-1f, 1f), min(1f, feather * ryPx / rxPx), 0f,
                        ).copyInto(form, o)
                    }
                    MaskShape.Brush -> floatArrayOf(2f, 0f, 0f, 0f).copyInto(shape, o) // only the painted mask
                }
                val a = l.adjust
                floatArrayOf(a.exposure, a.contrast / 100f * 0.7f, a.highlights / 100f, a.shadows / 100f).copyInto(tone, o)
                floatArrayOf(
                    1f + a.saturation / 100f, if (clarityReady) a.clarity / 100f else 0f, l.opacity / 100f, if (l.invert) 1f else 0f,
                ).copyInto(color, o)
                val mired = 1e6 / kelvin - a.temperature / 100.0 * LAYER_MIRED_RANGE
                val layerWhite = WhiteBalance.xyFromTempTint(1e6 / max(mired, 1.0), (tint + a.tint).toDouble())
                val wb = if (a.temperature == 0f && a.tint == 0f) Mat3.diagonal(1.0, 1.0, 1.0) else WhiteBalance.rebalanceMatrix(target, layerWhite)
                Mat3.toGlColumnMajor(wb).copyInto(wbs, i * 9)
                // Lens blur: the disc radius at full mask, in full-resolution pixels.
                blur[i] = a.lensBlur / 100f * Masks.MAX_LENS_BLUR * long
                retouch[i] = if (retouchStrength > 0f && a.retouch > 0f) min(2.5f, a.retouch / retouchStrength) else 0f
                tones[i] = ToneTable.of(a.tone)
                if (l.id == viewId) view = i + 1 + if (viewBlue) Masks.MAX_LAYERS else 0
                if (l.strokes.isNotEmpty()) brush[i] = brushFor(l)
            }
            return LayerUniforms(used.size, geom, shape, tone, color, wbs, view, brush.toList(), blur, form, retouch, tones.toList())
        }
    }
}

/** The two highlight-boosted, downscaled images bloom scatters light from. */
class BloomSources(val halo: PreviewImage, val tail: PreviewImage)

/** Mask layers packed for the shader's uniform arrays (see shaders/develop.glsl, layerMask). */
class LayerUniforms(
    val count: Int,
    val geom: FloatArray,
    val shape: FloatArray,
    val tone: FloatArray,
    val color: FloatArray,
    /** Masks.MAX_LAYERS column-major 3x3 matrices. */
    val whiteBalance: FloatArray,
    /** 0 = off, else the shown layer's packed index + 1; [Masks.MAX_LAYERS] more: in blue, not red (the photo editor). */
    val view: Int,
    /** Painted mask of each packed layer (null = no strokes); slot i of the brush atlas. */
    val brush: List<BrushRaster?>,
    /** Lens blur radius of each packed layer at full mask, full-resolution pixels (`uLayerBlur`); 0 = none. */
    val blur: FloatArray = FloatArray(4),
    /** Stripe only: bend curvature (1/px), taper -1..1, end feather (in half lengths), 0 (`uMaskForm`). */
    val form: FloatArray = FloatArray(16),
    /** Portrait retouch of each packed layer at full mask, as a multiple of the gains map (`uLayerRetouch`); 0 = none. */
    val retouch: FloatArray = FloatArray(4),
    /** Levels and curves of each packed layer (`uLayerToneParts`; the photo editor), null = none. */
    val tones: List<ToneTable?> = emptyList(),
) {
    companion object {
        val NONE = LayerUniforms(
            0, FloatArray(16), FloatArray(16), FloatArray(16), FloatArray(16), FloatArray(36), 0, List(4) { null },
        )
    }
}
