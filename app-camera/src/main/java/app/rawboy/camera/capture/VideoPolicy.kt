package app.rawboy.camera.capture

import app.rawboy.develop.DevelopParams
import kotlin.math.exp
import kotlin.math.pow

/**
 * The capture pipeline tier active for Android video mode: phones with 10-bit HLG10 capture grade true wide-gamut
 * scene-linear latitude instead of filtering an 8-bit sRGB ISP preview. Mirrors iOS `VideoTier`.
 */
enum class VideoTier(val label: String) {
    /** 10-bit BT.2020 HLG (`DynamicRangeProfiles.HLG10`): wide Rec.2020 gamut and real highlight headroom. */
    HLG10("10-bit HLG"),

    /** 8-bit SDR preview stream: fallback for phones/lenses without HLG10 or when 10-bit video is off. */
    SDR("SDR");

    val isTenBit: Boolean get() = this == HLG10
}

/**
 * Transfer-function constants shared between the GPU lineariser and JVM tests; kept in step with
 * `ViewfinderRenderer.LinearizeProgram` and iOS `VideoTransferMath`.
 */
object VideoTransferMath {
    /** RawBoy's ShaderParams base exposure (+0.7 EV): linear inputs scaled by 2^-0.7 land 0.18 grey on 0.18. */
    const val BASE_EXPOSURE_EV = 0.7
    val RAW_UNIT_SCALE: Double = 2.0.pow(-BASE_EXPOSURE_EV) // 0.61557221

    // ITU-R BT.2100 HLG OETF constants.
    private const val HLG_A = 0.17883277
    private const val HLG_B = 0.28466892
    private const val HLG_C = 0.55991073

    /** HLG inverse OETF ([0, 1] -> [0, 1], diffuse white E=0.75 -> 0.264963). */
    fun hlgInverseOetf(e: Double): Double {
        val x = e.coerceIn(0.0, 1.0)
        return if (x <= 0.5) (x * x) / 3.0 else (exp((x - HLG_C) / HLG_A) + HLG_B) / 12.0
    }

    /** Maps HLG diffuse white (E = 0.75) to 1.0 after RawBoy's +0.7 EV base lift (~2.323242). */
    val HLG_RAW_SCALE: Float = ((1.0 / hlgInverseOetf(0.75)) * RAW_UNIT_SCALE).toFloat()
}

/**
 * Real-camera video develop policy (mirrors iOS `VideoDevelopPolicy`):
 * - No per-frame `AutoTone` / `SceneRecognition` pumping while shooting video.
 * - Exposure slider drives hardware `CONTROL_AE_EXPOSURE_COMPENSATION`; only any residual beyond hardware AE range
 *   (or while AE/WB is locked) is applied digitally in the shader.
 * - Video grain uses [GRAIN_SIZE_SCALE] = 1.0 (photo mode's 0.5 aliases sub-pixel at 1080p).
 */
object VideoDevelopPolicy {
    /** Fixed AgX base contrast/saturation when a non-Film LUT/Natural look grades scene-linear HLG10. */
    const val AGX_BASE_CONTRAST = 15f
    const val AGX_BASE_SATURATION = 30f
    const val BASE_GRAIN = 5f

    /** Video grain size scale: 1.0 keeps a clean ~1 px grain cell at 1080p instead of photo mode's 0.5. */
    const val GRAIN_SIZE_SCALE = 1.0f

    /**
     * HLG10 grey placement. [VideoTransferMath.HLG_RAW_SCALE] puts HLG diffuse white (E = 0.75) on 1.0 after RawBoy's
     * +0.7 EV base lift (18% reflectance at 0.18), whereas photo mode meters a normal scene's key at
     * `0.06 x 2^0.7 = 0.0975` (`AutoTone.PHONE_KEY`), and Android's HLG10 ISP exposes midtones brightly for HDR
     * displays. A fixed -1.0 EV offset closes that ~1-stop gap without per-frame pumping (matching iOS Apple Log).
     */
    const val HLG_EXPOSURE_OFFSET_EV = -1.0f

    /**
     * Builds the base [DevelopParams] for video mode before `CameraSettings.develop(...)` applies the active look
     * and sliders. [appliedHardwareBiasEv] is the EV already put onto the sensor by hardware AE compensation (0 when
     * AE/WB is locked), subtracted so the Exposure slider's brightness adjustment only applies any unapplied residual.
     *
     * On Android, both HLG10 and SDR (`SRGB_CURVE`) linearise to scene-linear Rec.2020 (neither uses `displaySource`),
     * so SDR receives the same fixed base contrast/saturation as photo mode (`AutoTone`), and HLG10 LUT/Natural looks
     * receive the fixed AgX base while HLG10 Film keeps 0 (the HLG10 ISP already carries its own contrast curve).
     */
    fun baseParams(
        tier: VideoTier,
        asShot: DevelopParams,
        isFilmLook: Boolean,
        appliedHardwareBiasEv: Float,
    ): DevelopParams {
        val useBaseTone = !isFilmLook || tier == VideoTier.SDR
        return asShot.copy(
            exposure = -appliedHardwareBiasEv + if (tier == VideoTier.HLG10) HLG_EXPOSURE_OFFSET_EV else 0f,
            highlights = 0f,
            shadows = 0f,
            denoise = 0f,
            colorDenoise = 0f,
            sharpening = 0f,
            skinRetouch = 0f,
            grain = BASE_GRAIN,
            contrast = if (useBaseTone) AGX_BASE_CONTRAST else 0f,
            saturation = if (useBaseTone) AGX_BASE_SATURATION else 0f,
        )
    }
}

/**
 * Gradual, fluid exposure helpers for video mode (pure JVM, unit-tested without Camera2):
 * - Smooth continuous EV within ±[MAX_EV] (snapping tiny values near 0 cleanly to 0) instead of coarse 1/3-stop jumps,
 *   so hardware AE steps as finely as the sensor allows (e.g. 1/6 EV on Pixel).
 * - Within the lens's hardware AE compensation range (when AE is unlocked), [appliedBiasEv] cancels the full requested
 *   EV in the shader so brightness transitions come solely from the camera's smooth hardware AE ramp with zero digital
 *   jump or sub-step sawtooth. Beyond the hardware range (or while AE is locked), only the residual is applied digitally.
 * - RAW video (`digitalLift`): only a darker Exposure goes to the camera, which then keeps more of the highlights; a
 *   brighter one is a gain of our own on the frames. In low light a phone's AE answers a brighter compensation with
 *   little or nothing (the Pixel 9 Pro: +0.27 EV of +2.33, at a candle-lit table none of +3), so there Exposure did
 *   nothing while the develop took it for granted.
 */
object VideoExposure {
    const val MAX_EV = 3f
    private const val ZERO_SNAP_EV = 0.02f

    /** Clamps [ev] into ±[maxEv] and snaps tiny values near 0 cleanly to 0f. */
    fun clamp(ev: Float, maxEv: Float = MAX_EV): Float {
        if (!ev.isFinite()) return 0f
        val c = ev.coerceIn(-maxEv, maxEv)
        return if (kotlin.math.abs(c) < ZERO_SNAP_EV) 0f else c
    }

    /**
     * The EV already carried by hardware AE compensation so `exposureEv - appliedBiasEv` is the digital residual
     * (0 inside hardware AE range while unlocked, continuous residual past the range or while AE is locked).
     */
    fun appliedBiasEv(
        exposureEv: Float,
        flatRaiseEv: Float,
        hwMinEv: Float,
        hwMaxEv: Float,
        aeLocked: Boolean,
        lockedBiasEv: Float,
        digitalLift: Boolean = false,
    ): Float {
        if (aeLocked) return lockedBiasEv
        if (hwMaxEv <= hwMinEv) return 0f
        return (flatRaiseEv + forCamera(exposureEv, digitalLift)).coerceIn(hwMinEv, hwMaxEv) - flatRaiseEv
    }

    /**
     * The AE compensation to ask the camera for. While AE is locked it stays what it was ([lockedBiasEv]): a camera may
     * answer a new compensation even then, on top of the develop, which makes up the whole change.
     */
    fun requestedBiasEv(exposureEv: Float, flatRaiseEv: Float, aeLocked: Boolean, lockedBiasEv: Float, digitalLift: Boolean): Float =
        flatRaiseEv + if (aeLocked) lockedBiasEv else forCamera(exposureEv, digitalLift)

    private fun forCamera(exposureEv: Float, digitalLift: Boolean) = if (digitalLift) minOf(exposureEv, 0f) else exposureEv

    /**
     * [from] a step of [seconds] nearer to [to]: during a take our own gain follows Exposure as quickly as a finger moves
     * it, but never within one frame (a reset, a push of a gimbal's slider).
     */
    fun ease(from: Float, to: Float, seconds: Float): Float {
        val step = EASE_EV_PER_SECOND * seconds
        return from + (to - from).coerceIn(-step, step)
    }

    private const val EASE_EV_PER_SECOND = 5f

    /**
     * Compensation-free auto exposure lift for graded RAW video: removes the analysis frame's [captureEv] that
     * `AutoTone.develop(captureEv = ...)` already subtracted, so `gradedRawTakeBaseEv - appliedBiasEv` cancels
     * hardware AE compensation cleanly both in standby and during recording without double-applying exposure.
     */
    fun gradedRawTakeBaseEv(autoExposureEv: Float, captureEv: Float): Float = autoExposureEv + captureEv

    /** Slider readout in video mode (matching RawBoy Video): "0.0 EV", "+0.5 EV", "-1.2 EV". */
    fun formatEv(ev: Float): String {
        val v = if (!ev.isFinite() || kotlin.math.abs(ev) < 0.05f) 0f else ev
        return if (v == 0f) "0.0 EV" else String.format(java.util.Locale.US, "%+.1f EV", v)
    }

    /** Compact video EV label for chips/readout: "0", "+0.5", "−1.2". */
    fun formatEvShort(ev: Float): String {
        val v = if (!ev.isFinite() || kotlin.math.abs(ev) < 0.05f) 0f else ev
        if (v == 0f) return "0"
        val formatted = String.format(java.util.Locale.US, "%+.1f", v)
        return formatted.replace('-', '−')
    }
}

/**
 * Thermal, battery, and storage safety ladder evaluated while recording (pure JVM; matches `PowerManager.THERMAL_STATUS_*`
 * integer values). Never alters the recorded look mid-clip — sheds only preview/display heat before stopping cleanly.
 */
object ThermalLadder {
    const val STATUS_NONE = 0
    const val STATUS_LIGHT = 1
    const val STATUS_MODERATE = 2
    const val STATUS_SEVERE = 3
    const val STATUS_CRITICAL = 4

    /** Thermal headroom thresholds (1.0 = point of severe throttling). */
    const val HEADROOM_MODERATE = 0.80f
    const val HEADROOM_SEVERE = 0.95f

    /** Battery floor (%) when unplugged before stopping cleanly to avoid losing an unfinalized MP4. */
    const val MIN_BATTERY_PCT = 5

    /** Free space floor (bytes) while recording before stopping cleanly. */
    const val MIN_FREE_BYTES = 500L * 1024 * 1024

    /** Pre-record free space required to start (bytes). */
    const val START_FREE_BYTES_1080P = 300L * 1024 * 1024
    const val START_FREE_BYTES_4K = 1500L * 1024 * 1024

    /** What the recording loop should do right now. */
    data class Action(
        /** Preview stride: 1 = full preview, 2 = shed non-essential preview work (MODERATE), 3 = aggressive (SEVERE). */
        val screenStride: Int = 1,
        /** Dim screen brightness to save display OLED heat during long takes. */
        val dimScreen: Boolean = false,
        /** Non-fatal warning pill text (null = none). */
        val warning: String? = null,
        /** Fatal stop reason: when non-null, stop & finalize the recording immediately. */
        val stopReason: String? = null,
    )

    fun evaluate(
        thermalStatus: Int,
        headroom10s: Float,
        batteryPct: Int,
        charging: Boolean,
        freeBytes: Long?,
    ): Action {
        val headroomValid = headroom10s.isFinite()
        if (freeBytes != null && freeBytes in 0 until MIN_FREE_BYTES) {
            return Action(screenStride = 3, dimScreen = true, stopReason = "Storage full: recording stopped")
        }
        if (batteryPct in 1..MIN_BATTERY_PCT && !charging) {
            return Action(screenStride = 3, dimScreen = true, stopReason = "Low battery: recording stopped")
        }
        // Only the phone's own CRITICAL status stops a take: the 10 s headroom forecast swings with load and would cut
        // long takes the phone could have finished. A forecast past critical sheds preview work and warns instead.
        if (thermalStatus >= STATUS_CRITICAL) {
            return Action(screenStride = 3, dimScreen = true, stopReason = "Phone is too hot: recording stopped")
        }
        if (thermalStatus >= STATUS_SEVERE || (headroomValid && headroom10s >= HEADROOM_SEVERE)) {
            return Action(screenStride = 3, dimScreen = true, warning = "Phone is hot")
        }
        if (thermalStatus >= STATUS_MODERATE || (headroomValid && headroom10s >= HEADROOM_MODERATE)) {
            return Action(screenStride = 2, dimScreen = true)
        }
        return Action()
    }
}
