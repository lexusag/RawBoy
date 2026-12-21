package app.rawboy.camera.platform.oem.nothing

import app.rawboy.camera.platform.LayerLevel
import app.rawboy.camera.platform.PlatformLayer
import app.rawboy.camera.platform.PlatformPatch

/**
 * Nothing Phone (1) (model A063, "Spacewar", Snapdragon 778G+ SM7325, Adreno 642L, Android 15), on top of the
 * Qualcomm layer.
 *
 * First data: one A063's device report and tuning zip (2026-12-21, app 1.30.11, 10 shots, all back W, indoor, merged
 * bursts of 8). Its viewfinder is about twice as contrasty as the raw: log-log slope of viewfinder on raw 1.55-1.91
 * (a perfect copy is 1.0), vf/raw rising ~3-4x per two stops (0.09-0.4 at 2^-8..2^-6 of white, 0.5-1.5 at 2^-4..2^-2,
 * 1.2-4.4 above), blue at about half of green's ratio under the room's light, and the first shot's viewfinder key 10x
 * below its raw's (0.0076 against 0.074), so the learned preview scale wandered between 0.9 and 4.0. The Pixel 2's,
 * OnePlus 11's and Fold7's symptom: the HAL (`maxCurvePoints` 64, one fewer than the 65 packed points we sent) applies
 * `TONEMAP_CURVE` points as if evenly spaced, so the preview is the raw squared. So this phone gets the curve at 64
 * evenly spaced points ([app.rawboy.camera.platform.PreviewProfile.curveAtEvenPoints]), the fourth Qualcomm HAL out of four.
 * Not yet confirmed on the phone: the follow-up is a second tuning zip with this layer.
 *
 * Calibration: the scales learned under the packed curve are wrong for the even one, so the model keeps its own
 * calibration slot and starts again; three shots per lens settle it.
 *
 * Left neutral (no data against it): preview colour path (sRGB: the result's CCM is identity and its gains 1.8/1/1/2.2,
 * but the per-channel ratios above mix the tone error with the colour one), extra black (black 64.0 static and dynamic
 * on every frame), noise scales, flash, video. Seen, not changed: the camera lists only the back W (23.6 mm, camera 0)
 * and the selfie (camera 1, 24.5 mm, fixed focus; RAW 2304x1728, ISO 50..800); the Phone (1)'s ultrawide is not a RAW
 * camera for third-party apps. No maximum-resolution RAW. Shots developed in 7.9-10.9 s at normal priority (an 8-frame
 * merge took 2.7 s); the viewfinder ran 24-34 fps.
 */
val nothingPhone1Layer = PlatformLayer(
    name = "nothing-phone-1",
    title = "Nothing Phone (1)",
    level = LayerLevel.MODEL,
    matches = { it.madeBy("Nothing") && it.model.equals("A063", ignoreCase = true) },
    patch = PlatformPatch { p ->
        p.copy(
            preview = p.preview.copy(curveAtEvenPoints = true),
            calibrationSlot = "nothing-phone-1",
        )
    },
)
