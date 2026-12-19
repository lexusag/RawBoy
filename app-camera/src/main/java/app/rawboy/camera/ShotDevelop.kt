package app.rawboy.camera

import app.rawboy.auto.analysis.SceneLight
import app.rawboy.auto.analysis.SceneRecognition
import app.rawboy.auto.analysis.SceneStats
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.camera.platform.NoiseProfile
import app.rawboy.camera.platform.StillProfile
import app.rawboy.develop.DevelopParams
import app.rawboy.raw.BlackFix
import kotlin.math.roundToInt

/**
 * The platform-dependent steps of a shot's develop ([ShotSaver]), kept free of Android objects so they can be checked
 * on the JVM.
 */
internal object ShotDevelop {
    /**
     * Final auto base develop before applying the look:
     * - manual flash shots keep [base] as metered by AutoTone,
     * - AE/WB-locked shots hold [lockedExposureEv] (no post-lock re-metering or scene lift),
     * - normal phone-AE shots apply [SceneRecognition].
     */
    fun autoBase(
        base: DevelopParams,
        stats: SceneStats,
        light: SceneLight,
        isFlash: Boolean,
        lockedExposureEv: Float?,
    ): DevelopParams = when {
        isFlash -> base
        lockedExposureEv != null -> base.copy(exposure = lockedExposureEv)
        else -> SceneRecognition.apply(base, stats, light)
    }

    /** [base] at the white balance held by hand or locked ([white]; as shot when null), as the viewfinder showed it. */
    fun withWhite(base: DevelopParams, white: ManualWhite?): DevelopParams =
        if (white == null) base else base.copy(temperature = white.kelvin, tint = white.tint)

    /**
     * ISO multiplier for picking the shot's denoise from the ISO table: the phone's sensor noise ([NoiseProfile]),
     * divided by the frames a merged burst is worth (as clean as one frame at 1/frames the ISO).
     */
    fun noiseIsoScale(noise: NoiseProfile, front: Boolean, effectiveFrames: Float): Float =
        (if (front) noise.frontIsoScale else noise.backIsoScale) / effectiveFrames

    /** How the shot's raw is decoded ([StillProfile]'s black handling) for the camera [cameraId] at [iso]. */
    fun blackFix(still: StillProfile, cameraId: String?, iso: Float, merged: Boolean = false): BlackFix {
        val offset = still.blackOffsets.at(cameraId, iso)
        val plateau = merged && still.clipPlateau
        if (!still.exactBlack && still.blackPedestal == 0f && offset.all { it == 0f } && !plateau) return BlackFix.LIBRAW
        return BlackFix(exact = still.exactBlack, pedestal = still.blackPedestal, offset = offset, clipPlateau = plateau)
    }

    /**
     * Backlit scenes (a window, a lamp in frame): the phone's own preview lifts the dark parts locally, and the plain
     * raw develop left them near black (owner preferred the preview). Shadows rise with the scene's range, p98 - p5:
     * ordinary scenes span 3-5 stops (no change), a room against a window 7 (75, which matched the iPhone's
     * viewfinder on that shot). Fades out from ISO 800 to 3200, where lifting would mostly lift noise. Shots; the
     * viewfinder too where its frames don't come already lifted ([app.rawboy.camera.platform.PreviewProfile.liftsShadows]).
     */
    fun backlightShadows(s: SceneStats): Float {
        val lift = ((s.p98 - s.p5 - 5f) * 37.5f).coerceIn(0f, 80f)
        val t = ((s.iso - 800f) / 2400f).coerceIn(0f, 1f)
        return (lift * (1f - t * t * (3f - 2f * t))).roundToInt().toFloat()
    }

    /**
     * A lens without RAW ([app.rawboy.camera.capture.CameraController.Info.raw] false): the shot is the phone's JPEG
     * taken back to light ([DevelopParams.displaySource], as Auto opens a JPEG). The phone already exposed, toned,
     * denoised and sharpened it, so it gets the look alone: [autoBase]'s denoise and sharpening (none), not the LUT
     * looks' noise floors, and no ISP look on top of the ISP's own. [captureEv]: the Exposure the JPEG was already shot
     * with (the camera exposed it by hand, [Still.compensationEv]), taken back out of the develop's Exposure so it isn't
     * added twice. Grain at [DISPLAY_SOURCE_GRAIN]: the ISP's denoise left texture of its own under it.
     */
    fun lookedDisplaySource(
        settings: CameraSettings,
        autoBase: DevelopParams,
        hasFace: Boolean,
        platform: CameraPlatform,
        captureEv: Float = 0f,
    ): DevelopParams {
        val p = settings.develop(autoBase, hasFace, platform.noise)
        return p.copy(
            exposure = (p.exposure - captureEv).coerceIn(-5f, 5f),
            denoise = autoBase.denoise,
            colorDenoise = autoBase.colorDenoise,
            sharpening = autoBase.sharpening,
            grain = p.grain * DISPLAY_SOURCE_GRAIN,
            filmGrain = p.filmGrain * DISPLAY_SOURCE_GRAIN,
        )
    }

    /** Share of the look's grain a phone JPEG gets (owner's choice, 2026-12-01; iOS `displaySourceGrain`). */
    const val DISPLAY_SOURCE_GRAIN = 0.5f

    /** The shot's develop before the high-ISO and backlight floors: the look on [autoBase], then the ISP look. */
    fun looked(settings: CameraSettings, autoBase: DevelopParams, hasFace: Boolean, platform: CameraPlatform): DevelopParams =
        withIspLook(settings.develop(autoBase, hasFace, platform.noise), platform.still)

    /**
     * [p] with the ISP's own look added ([StillProfile.lookContrast] / [StillProfile.lookSaturation]), where the
     * viewfinder shows one the raw doesn't have; saved photos only. B&W keeps its own colour response / grey. No look:
     * [p] itself.
     */
    fun withIspLook(p: DevelopParams, still: StillProfile): DevelopParams {
        if (still.lookContrast == 0f && still.lookSaturation == 0f) return p
        return p.copy(
            contrast = (p.contrast + still.lookContrast).coerceAtMost(100f),
            saturation = if (p.saturation <= -100f || p.monoFx) p.saturation else (p.saturation + still.lookSaturation).coerceAtMost(100f),
        )
    }
}
