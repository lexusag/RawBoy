package app.rawboy.camera.timelapse

import android.content.Context
import android.net.Uri
import app.rawboy.auto.AutoAnalysis
import app.rawboy.auto.analysis.AutoTone
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.ShotDevelop
import app.rawboy.camera.capture.ManualWhite
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.develop.Edits
import app.rawboy.lens.FrameAspect
import app.rawboy.raw.BlackFix
import app.rawboy.raw.RawImage
import app.rawboy.session.RenderContext
import java.io.File
import kotlin.math.abs
import kotlin.math.log2
import kotlin.math.pow

/** What the first frame of a series is developed with, fixed at the start. Port of iOS `SeriesFirst`. */
internal class SeriesFirst(
    val settings: CameraSettings,
    val platform: CameraPlatform,
    /** The develop's exposure the camera held ([app.rawboy.camera.capture.ManualExposure.developEv]). */
    val developEv: Float,
    /** What the frame carries over the metered exposure, EV. */
    val captureEv: Float,
    val meter: MeterArea,
    /** The viewfinder's key: the series has to come out as bright as it was framed, also on a lens that isn't calibrated yet. */
    val matchKey: Float?,
    val digitalZoom: Float,
    val white: ManualWhite?,
    val cameraId: String?,
    val iso: Float,
)

/**
 * The develop of a whole series, worked out once from its first frame as [app.rawboy.camera.ShotSaver] does for a photo and then
 * fixed: an auto develop of every frame would make the clip flicker. No leak, imprint or face retouch, which belong to one photo.
 */
internal object SeriesDevelop {
    class Found(val shot: String, val context: String, val width: Int, val height: Int)

    fun of(app: Context, file: File, first: SeriesFirst): Found {
        val s = first.settings
        val raw = file.extension == IntervalFormat.RAW.extension
        val still = first.platform.still
        val context = RenderContext(
            extraBlack = if (raw) still.extraBlack else 0f,
            black = if (raw) ShotDevelop.blackFix(still, first.cameraId, first.iso) else BlackFix.LIBRAW,
            grainSize = CameraViewModel.grainSizeScale(s),
            // A clip is smaller than the photo, so it gets the grain of a small export.
            grainStrength = CameraViewModel.grainStrength(s.copy(smallExport = true)),
        )
        RawImage.open(app, Uri.fromFile(file), context.extraBlack, context.black).use { img ->
            val noiseScale = ShotDevelop.noiseIsoScale(first.platform.noise, s.front, 1f)
            var captureEv = first.captureEv
            val a = AutoAnalysis.analyze(
                app, img, "series", noiseScale, first.iso, detectSkin = false, meter = first.meter, phoneAe = true,
                captureEv = captureEv, splitLuma = false,
            )
            var auto = a.autoBase
            val key = first.matchKey
            if (key != null && key > 0f && a.stats.key > 0f) {
                // The frame isn't at the viewfinder's brightness: read as extra compensation.
                val offset = log2(key * 2f.pow(captureEv) / a.stats.key).coerceIn(-3f, 3f)
                if (abs(offset) > 0.05f) {
                    captureEv -= offset
                    auto = AutoTone.develop(a.stats, a.defaults, noiseScale, false, NoiseLevel.NONE, true, captureEv, false)
                }
            }
            val base = auto.copy(exposure = first.developEv + first.captureEv - captureEv)
            val looked = if (img.displayReferred) {
                ShotDevelop.lookedDisplaySource(s, base, false, first.platform)
            } else {
                ShotDevelop.floored(
                    ShotDevelop.looked(s, ShotDevelop.withWhite(base, first.white), false, first.platform),
                    ShotDevelop.floors(a.stats, noiseScale, img.measureNoise()),
                )
            }
            val crop = FrameAspect.cropEdges(s.frameAspect, img.width, img.height, first.digitalZoom)
            val params = looked.copy(
                skinRetouch = 0f, cropLeft = crop.left, cropTop = crop.top, cropRight = crop.right, cropBottom = crop.bottom,
            )
            return Found(Edits.encodeFull(params).toString(), context.toJson().toString(), img.width, img.height)
        }
    }
}
