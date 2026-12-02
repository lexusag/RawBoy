package app.rawboy.camera.platform.oem.google

import app.rawboy.camera.platform.LayerLevel
import app.rawboy.camera.platform.PlatformLayer
import app.rawboy.camera.platform.PlatformPatch

/**
 * Pixel 2 and 2 XL ("walleye", "taimen": Snapdragon 835 MSM8998, Android 11 at most), on top of the Qualcomm layer.
 *
 * First data: one Pixel 2's device report and tuning zip (2026-12-02, Android 11 RP1A.201005.004.A1, 10 shots: 7 on the
 * back camera, indoor tungsten, merged bursts and single frames; 3 selfies). Its viewfinder was about twice as
 * contrasty as the raw: log-log slope of viewfinder on raw 1.72 and 2.10 (a perfect copy is 1.0), vf/raw rising
 * ~1.7x per stop (0.26 at -2 EV, 0.58 at -1, 1.34 at 0, 3.4 at +1), blue at 0.30-0.36 of the raw's under tungsten,
 * and the selfie viewfinder's key 100x below its raw's (3e-5 against 0.004), which drove that lens's learned scale to
 * its clamp (32). The OnePlus 11's and Galaxy Z Fold7's symptom: the HAL (`maxCurvePoints` 64, one fewer than the
 * 65 packed points we sent) applies `TONEMAP_CURVE` points as if evenly spaced, so the preview is the raw squared.
 * So this phone gets the curve at 64 evenly spaced points ([app.rawboy.camera.platform.PreviewProfile.curveAtEvenPoints]).
 * Not yet confirmed on the phone: the follow-up is a second tuning zip with this layer.
 *
 * Calibration: the scales learned under the packed curve (W 11.5, selfie 32) are wrong for the even one, so the model
 * keeps its own calibration slot and starts again; three shots per lens settle it.
 *
 * Left neutral (no data against it): preview colour path (sRGB, the per-channel ratios above mix the tone error with
 * the colour one), extra black (frames report 63.1-64.0 of 1023 against a static 64), noise scales, flash, video.
 * Seen, not changed: the viewfinder ran at 13-17 fps (5 fps while a shot developed at low priority, which the
 * Qualcomm layer now lifts), shots took 8-28 s to develop on the GPU (275 s once at low priority).
 */
val pixel2Layer = PlatformLayer(
    name = "pixel-2",
    title = "Pixel 2",
    level = LayerLevel.MODEL,
    matches = { it.madeBy("Google") && it.device.lowercase() in setOf("walleye", "taimen") },
    patch = PlatformPatch { p ->
        p.copy(
            preview = p.preview.copy(curveAtEvenPoints = true),
            calibrationSlot = "pixel-2",
        )
    },
)
