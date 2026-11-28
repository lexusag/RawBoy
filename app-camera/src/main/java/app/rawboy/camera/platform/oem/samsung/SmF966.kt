package app.rawboy.camera.platform.oem.samsung

import app.rawboy.camera.platform.LayerLevel
import app.rawboy.camera.platform.PlatformLayer
import app.rawboy.camera.platform.PlatformPatch

/**
 * Galaxy Z Fold7 (SM-F966*, Snapdragon 8 Elite SM8750, SDK 37), on top of [samsungLayer].
 *
 * First data: one SM-F966B's tuning zip (2026-11-28, 10 shots: W, T and UW, indoor and night; no per-feature checks
 * yet). Its viewfinder is far more contrasty than the raw: log-log slope of viewfinder on raw 1.63-1.95 on the three
 * daylight/indoor shots (a perfect copy is 1.0), vf/raw rising ~1.5x per stop (0.33 at -3 EV, 0.83 at -1, 1.22 at 0,
 * 1.89 at +1), and at night the viewfinder's key came out 3-27x below the raw's (6e-6 against 1.7e-4), which drove the
 * learned preview scale to its clamp (32 on the ultrawide, 27.7 on the main camera). That is the OnePlus 11's
 * symptom: the HAL (maxCurvePoints 512 here) applying `TONEMAP_CURVE` points as if evenly spaced. Our 65 points are
 * packed near black (x = u^2), so read at even spacing the preview's linear value is the raw's squared, a slope of 2.
 * So this phone gets the preview curve at evenly spaced points ([app.rawboy.camera.platform.PreviewProfile.curveAtEvenPoints]).
 * Not yet confirmed on the phone: the follow-up is a second tuning zip with this layer.
 *
 * The +25 contrast and saturation of [samsungLayer] were fitted to a viewfinder that was this contrasty (Galaxy S25),
 * so with the curve fixed they would put the photo past the viewfinder: this model takes them off. If the new
 * viewfinder still looks punchier than the photo, the ISP adds a rendering of its own and the look goes back in.
 *
 * Calibration: the preview scales this phone learned under the packed curve are wrong for the even one (and clamped), so
 * the model keeps its own calibration slot and starts again; three shots per lens settle it.
 *
 * Left as the Samsung layer has it (no data against it): extra black (frames report black 64.0-64.25 of 1023, static
 * and dynamic alike), preview colour path (`UndoIspPreviewColor`: per-channel viewfinder/raw ratios of 0.83-1.49 in the
 * three shots mix the tone error with the colour one, so they say nothing yet), noise scales, flash, lenses
 * (W camera 0, UW camera 2, T 0/6, selfie 1 and 3 all found).
 */
val smF966Layer = PlatformLayer(
    name = "sm-f966",
    title = "Galaxy Z Fold7",
    level = LayerLevel.MODEL,
    matches = { it.madeBy("samsung") && it.model.startsWith("SM-F966", ignoreCase = true) },
    patch = PlatformPatch { p ->
        p.copy(
            preview = p.preview.copy(curveAtEvenPoints = true),
            still = p.still.copy(lookContrast = 0f, lookSaturation = 0f),
            calibrationSlot = "sm-f966",
        )
    },
)
