package app.rawboy.auto.analysis

import app.rawboy.develop.DevelopParams
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The automatic base develop: exposure and tone from [SceneStats], set through the
 * same sliders RawBoy Pro has, so the pipeline stays one and the same. White balance
 * stays as shot (a fixed 6% warming was dropped: the camera's own is the better start);
 * a look may warm or cool it afterwards.
 */
object AutoTone {
    /** RawBoy lifts exposure by this before AgX (ShaderParams.BASE_EXPOSURE_EV). */
    internal const val BASE_EXPOSURE_EV = 0.7f

    /**
     * Where the scene's key (geometric mean, decoded units: 1.0 = sensor clip) should land. Cameras
     * meter normal scenes to about 0.06 (Olympus, Fuji, Canon, Pixel raws); film looks read better
     * a little darker than that (owner's preference, measured on test raws: about -0.6 EV).
     */
    private const val TARGET_KEY = 0.043f

    /**
     * RawBoy Camera ([phoneAe]): the key a phone's AE gives a normal scene, the neutral camera key above. The Pixel's AE
     * protects highlights for its own local tone mapping: a white bird or a window in the metered box took the whole
     * frame 1-2 EV down. A key below this is lifted back up to it; a brighter one is kept. Camera's long exposures
     * aim for it too.
     */
    const val PHONE_KEY = 0.06f

    /** Where the brightest 2% should sit, in EV below sensor clip, before exposure is raised. */
    private const val TARGET_P98 = -1.3f

    /** Skin is metered brighter than the scene key (about a stop, like an incident reading on a face). */
    private const val TARGET_SKIN = 0.09f

    /**
     * Faces start to steer exposure at the first share of the frame and get their full weight at the
     * second. A ramp, not a step: tiny faces are often misdetections (a cat's fur counted as skin) or
     * figures in a landscape, but a person a few metres away should still count a little.
     */
    private const val FACE_AREA_FROM = 0.003f
    private const val FACE_AREA_FULL = 0.02f

    /** How much the skin decides when a face is large enough. */
    private const val SKIN_WEIGHT = 0.6f

    /**
     * Phones that store their own auto exposure in the DNG's BaselineExposure (HDR+, Smart HDR): the raw is exposed
     * to protect highlights and the tag says how much to lift it. Their metering knows the scene (snow, night,
     * backlight) far better than ours: on the owner's darktable edits, keeping it was 0.95 EV RMS off,
     * re-metering 1.78. Other cameras' BaselineExposure (e.g. Adobe DNG Converter's) is a fixed per-model offset.
     */
    private val CAMERA_METERED_MAKES = setOf("google", "apple", "samsung")

    /** A fine film grain every photo gets, even without a look (looks add their own on top; 10 read too noisy). */
    private const val BASE_GRAIN = 5f

    /** Contrast every photo starts from: RawBoy's AgX render alone looks flat under the film LUTs. */
    private const val BASE_CONTRAST = 15f

    /** Saturation every photo starts from (owner's preference: the plain AgX render under the looks read too muted; 40 too much). */
    private const val BASE_SATURATION = 30f

    /**
     * Measured noise ([NoiseLevel], std in the shader's sqrt domain) -> Denoise and Color denoise slider values. The
     * shader's denoise at slider s assumes a std of s / 100 * 0.03; these put it at about 6x (luma) and 8x (colour)
     * the measured std, times how far the develop's exposure lifts it (noise shows by about the square root of the
     * gain after the display encoding). Fitted by eye on 100% crops of 26 raws from 9 cameras (Canon G9 at ISO 400
     * needed ~55/90, GFX 50R at 6400 ~30/40, clean Pixel shots ~5).
     */
    private const val LUMA_DENOISE_PER_STD = 2000f
    internal const val COLOR_DENOISE_PER_STD = 2600f

    /**
     * The measured auto Denoise (luma) is this much of what the fit above gives: the full amount read too smooth (owner,
     * 2026-10-18). Colour denoise and sharpening stay where the full amount puts them. The ISO table (Camera, unmeasured
     * photos) is unchanged.
     */
    private const val LUMA_DENOISE_SCALE = 0.8f

    /**
     * Then this much less, down to 0: what Auto's Denoise -5 took away, where the owner liked it better (2026-10-25). Colour
     * denoise lost only 0.25 there, so it stays.
     */
    private const val LUMA_DENOISE_OFFSET = 10

    /** And then half of that: the owner wants about 1 luma to 2 colour (2026-10-25). Colour denoise stays. */
    private const val LUMA_DENOISE_SHARE = 0.5f

    /** Scene-linear value AgX maps to display white (0.18 * 2^4.03). */
    private const val DISPLAY_WHITE = 2.95f

    /**
     * [noise]: the photo's measured noise; when measured it sets Denoise, Color denoise and sharpening, else they come
     * from the ISO table. [noiseIsoScale] multiplies the ISO used for that table: its points were measured on
     * camera raws, and a small phone sensor is about as noisy as those at a few times its ISO.
     * A display source (JPEG, HEIC: [DevelopParams.displaySource]) is already exposed, toned, denoised and sharpened
     * by the camera, and its neutral render is the file itself: it gets only the base grain.
     * [phoneAe]: RawBoy Camera's raw, exposed by the phone's AE (see [exposure]). [captureEv]: AE compensation the raw
     * was shot with (Camera's Brightness, see [exposure]); 0 = none. [splitLuma]: the ISO table's luma is half of its
     * colour (see [noiseSettings]); Camera turns it off, its luma was tuned on the table as it was.
     */
    fun develop(
        stats: SceneStats,
        asShot: DevelopParams,
        noiseIsoScale: Float = 1f,
        cameraMetered: Boolean = false,
        noise: NoiseLevel = NoiseLevel.NONE,
        phoneAe: Boolean = false,
        captureEv: Float = 0f,
        splitLuma: Boolean = true,
    ): DevelopParams {
        if (asShot.displaySource) return asShot.copy(grain = BASE_GRAIN)
        val exposure = exposure(stats, cameraMetered, phoneAe, captureEv)
        val gainEv = exposure + BASE_EXPOSURE_EV

        // Highlights: recover when a noticeable part of the frame lands in AgX's top stop.
        val nearWhite = stats.fractionAbove(log2(DISPLAY_WHITE / 2f) - gainEv)
        val highlights = -(nearWhite * 400f).coerceIn(0f, 60f)

        // Shadows: lift when the darkest 5% sit far below grey after exposure.
        val shadowDepth = log2(0.18f) - (stats.p5 + gainEv) // EV below scene grey after exposure
        val shadows = ((shadowDepth - 5f) * 12f).coerceIn(0f, 40f)

        // Contrast: a punchier base, a little less for very wide scenes, more for flat ones.
        val contrast = (BASE_CONTRAST + (9f - stats.dynamicRange) * 4f).coerceIn(0f, 30f)

        val (denoise, colorDenoise, sharpening) =
            // From the rounded exposure and Shadows the photo gets, so LookApplier's live recompute gives the same values.
            if (noise.measured) measuredNoiseSettings(noise, (exposure * 20f).roundToInt() / 20f, shadows.roundToInt().toFloat()) else noiseSettings(stats.iso * noiseIsoScale, splitLuma)
        return asShot.copy(
            exposure = (exposure * 20f).roundToInt() / 20f, // 0.05 EV steps, as the slider shows
            highlights = highlights.roundToInt().toFloat(),
            shadows = shadows.roundToInt().toFloat(),
            contrast = contrast.roundToInt().toFloat(),
            saturation = BASE_SATURATION,
            denoise = denoise,
            colorDenoise = colorDenoise,
            sharpening = sharpening,
            grain = BASE_GRAIN,
        )
    }

    /**
     * EV that brings the key to its target, but never brighter than what puts the scene's
     * highlights near the top: so dark interiors and night scenes stay dark, while a frame the
     * camera underexposed (highlights far below clip) is lifted. [cameraMetered]: the camera's own
     * exposure is kept instead (see [cameraMetered]). [phoneAe]: the phone's exposure is kept unless it put the key
     * below [PHONE_KEY], which is then lifted to it (never darker than the phone's). With a face, mostly the skin decides.
     * [captureEv]: AE compensation the raw was shot with (RawBoy Camera's Brightness moves the capture exposure, not only
     * the develop). The exposure is worked out for the raw as it would be without it, then the compensation is taken back
     * out, so the develop only adds what the look's Brightness asks for on top of the auto exposure: a brighter capture
     * (less noise) for the same picture, never brightened twice, and a darker one isn't lifted back to [PHONE_KEY].
     */
    fun exposure(stats: SceneStats, cameraMetered: Boolean = false, phoneAe: Boolean = false, captureEv: Float = 0f): Float {
        val uncompensated = exp2(-captureEv)
        var ev = when {
            phoneAe -> max(0f, log2(PHONE_KEY / (stats.key * uncompensated)))
            cameraMetered -> 0f
            else -> min(log2(TARGET_KEY / stats.key), TARGET_P98 - stats.p98)
        }
        // A camera-metered raw (Pixel, iPhone, Samsung) keeps the camera's exposure: its metering already knows the face, and the
        // skin mask (Vision on the Mac, MediaPipe elsewhere) lifted it by 1-2 EV. Faces still steer the look (LookSuggester).
        if (stats.skinLuminance > 0f && (!cameraMetered || phoneAe)) {
            val t = ((stats.faceArea - FACE_AREA_FROM) / (FACE_AREA_FULL - FACE_AREA_FROM)).coerceIn(0f, 1f)
            val w = SKIN_WEIGHT * t * t * (3f - 2f * t)
            val bySkin = log2(TARGET_SKIN / (stats.skinLuminance * uncompensated))
            ev = w * bySkin + (1f - w) * ev
        }
        return ev.coerceIn(-2f, 2f) - captureEv
    }

    /**
     * [current] with the light, colour and detail of the auto develop [auto] (RawBoy Pro's Auto button): exposure,
     * tone, white balance, saturation, denoise and sharpening, on AgX (what AutoTone is tuned for). The LUT, grain,
     * retouch, lens corrections, geometry, masks and the rest of the user's edit stay as they are.
     */
    fun applyTo(current: DevelopParams, auto: DevelopParams): DevelopParams = current.copy(
        toneMapper = auto.toneMapper,
        exposure = auto.exposure,
        contrast = auto.contrast,
        highlights = auto.highlights,
        shadows = auto.shadows,
        whites = auto.whites,
        blacks = auto.blacks,
        temperature = auto.temperature,
        tint = auto.tint,
        saturation = auto.saturation,
        denoise = auto.denoise,
        colorDenoise = auto.colorDenoise,
        sharpening = auto.sharpening,
    )

    /** Whether a raw from [make] with this [baselineExposure] (EV, NaN if none) carries the camera's own exposure. */
    fun cameraMetered(make: String, baselineExposure: Float): Boolean =
        !baselineExposure.isNaN() && make.lowercase() in CAMERA_METERED_MAKES

    /**
     * Positive Shadows (0..100) lifts shadow pixels up to +2 EV in develop.glsl (shadowWeight = 0.5 at -3 EV), so +100
     * raises visible shadow noise by about this many EV; negative Shadows (crushing) doesn't reduce midtone noise.
     */
    private const val SHADOWS_DENOISE_EV = 1f

    /**
     * (denoise, colour denoise, sharpening) for the measured [noise] at [exposure] (EV) and [shadows] (-100..100);
     * sharpening eases off as denoise grows, as in the ISO table.
     */
    fun measuredNoiseSettings(noise: NoiseLevel, exposure: Float, shadows: Float = 0f): Triple<Float, Float, Float> {
        val effectiveEv = exposure + max(0f, shadows) / 100f * SHADOWS_DENOISE_EV
        val shown = exp2((effectiveEv + BASE_EXPOSURE_EV) / 2f)
        val full = (LUMA_DENOISE_PER_STD * noise.luma * shown).roundToInt().coerceIn(0, 100).toFloat()
        val color = (COLOR_DENOISE_PER_STD * noise.chroma * shown).roundToInt().coerceIn(0, 100).toFloat()
        val sharpening = when {
            full <= 20f -> 15f
            full <= 45f -> 15f - (full - 20f) / 25f * 5f
            full <= 65f -> 10f - (full - 45f) / 20f * 5f
            else -> 5f
        }.roundToInt().toFloat()
        val luma = ((full * LUMA_DENOISE_SCALE).roundToInt() - LUMA_DENOISE_OFFSET).coerceAtLeast(0) * LUMA_DENOISE_SHARE
        return Triple(luma.roundToInt().toFloat(), color, sharpening)
    }

    /**
     * Exposure- and shadows-aware (denoise, colour denoise, sharpening) for Auto and Pro (Pro's Auto denoise toggle keeps
     * all three): uses measured [noise] when available, else shifts [iso] by the effective EV lift through the ISO table.
     * Display sources (JPEG/HEIC) stay at 0, unknown ISO gets the ISO table's (0, none, 15).
     */
    fun autoNoiseSettings(
        noise: NoiseLevel,
        iso: Float,
        exposure: Float,
        shadows: Float = 0f,
        displaySource: Boolean = false,
    ): Triple<Float, Float?, Float> {
        if (displaySource) return Triple(0f, null, 0f)
        if (noise.measured) return measuredNoiseSettings(noise, exposure, shadows)
        if (iso <= 0f) return noiseSettings(0f)
        val effectiveEv = exposure + max(0f, shadows) / 100f * SHADOWS_DENOISE_EV
        return noiseSettings(iso * exp2(effectiveEv), splitLuma = true)
    }

    /** (denoise, colour denoise) of [autoNoiseSettings]; Auto keeps the auto develop's sharpening. */
    fun autoDenoise(
        noise: NoiseLevel,
        iso: Float,
        exposure: Float,
        shadows: Float = 0f,
        displaySource: Boolean = false,
    ): Pair<Float, Float?> =
        autoNoiseSettings(noise, iso, exposure, shadows, displaySource).let { (luma, color, _) -> luma to color }

    /** The ISO table's luma denoise is this much of its colour denoise at every ISO (the owner always halved it by hand). */
    private const val ISO_TABLE_LUMA_SHARE = 0.5f

    /**
     * (denoise, colour denoise, sharpening) by ISO, interpolated between measured points; ISO 0 = unknown. The table's
     * value is the colour denoise and luma is [ISO_TABLE_LUMA_SHARE] of it; without [splitLuma] (Camera) colour is null
     * (follows denoise) and luma is the table's value, as before. This is what photos get without a noise
     * measurement (Auto's "As is" with Auto denoise); the measured path has its own split ([LUMA_DENOISE_SHARE]).
     */
    internal fun noiseSettings(iso: Float, splitLuma: Boolean = true): Triple<Float, Float?, Float> {
        if (iso <= 0f) return Triple(0f, null, 15f)
        val points = arrayOf(
            floatArrayOf(400f, 0f, 15f),
            floatArrayOf(1600f, 20f, 15f),
            floatArrayOf(6400f, 45f, 10f),
            floatArrayOf(25600f, 65f, 5f),
        )
        val value: Float
        val sharpening: Float
        if (iso <= points.first()[0]) { value = points.first()[1]; sharpening = points.first()[2] }
        else if (iso >= points.last()[0]) { value = points.last()[1]; sharpening = points.last()[2] }
        else {
            val i = points.indexOfLast { it[0] <= iso }
            val a = points[i]
            val b = points[min(i + 1, points.lastIndex)]
            // Interpolate in stops, as noise grows per stop.
            val t = (log2(iso / a[0]) / log2(b[0] / a[0])).coerceIn(0f, 1f)
            value = (a[1] + (b[1] - a[1]) * t).roundToInt().toFloat()
            sharpening = (a[2] + (b[2] - a[2]) * t).roundToInt().toFloat()
        }
        if (!splitLuma) return Triple(value, null, sharpening)
        return Triple((value * ISO_TABLE_LUMA_SHARE).roundToInt().toFloat(), value, sharpening)
    }

    private fun exp2(v: Float): Float = Math.pow(2.0, v.toDouble()).toFloat()

    private fun log2(v: Float): Float = (ln(v.toDouble()) / ln(2.0)).toFloat()
}
