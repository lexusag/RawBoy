package app.rawboy.camera.edit

import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import java.util.Locale
import kotlin.math.abs

/**
 * The values of the Crop tab: the angle in degrees, and two tilts of the camera (`DevelopParams.perspective…`). Pure, as
 * [EditDial]; port of iOS `CropDial.swift`.
 */
enum class CropDial(
    val title: String,
    private val read: (DevelopParams) -> Float,
    private val write: (DevelopParams, Float) -> DevelopParams,
    val range: ClosedFloatingPointRange<Float>,
    private val step: Float,
    private val major: Float,
    override val nudge: Float,
) : RulerScale {
    STRAIGHTEN("Straighten", { it.straighten }, { p, v -> p.copy(straighten = v) }, -45f..45f, 0.1f, 5f, 0.5f),
    VERTICAL("Vertical", { it.perspectiveVertical }, { p, v -> p.copy(perspectiveVertical = v) }, -100f..100f, 1f, 20f, 5f),
    HORIZONTAL("Horizontal", { it.perspectiveHorizontal }, { p, v -> p.copy(perspectiveHorizontal = v) }, -100f..100f, 1f, 20f, 5f);

    fun value(p: DevelopParams): Float = read(p)

    fun snapped(v: Float): Float {
        val s = Math.round(v / step) * step
        return if (abs(s) < step / 2) 0f else Math.round(s * 10f) / 10f
    }

    fun set(v: Float, p: DevelopParams, stepped: Boolean = true): DevelopParams = write(p, (if (stepped) snapped(v) else v).coerceIn(range))

    override fun text(v: Float, turning: Boolean): String {
        if (this != STRAIGHTEN) return EditDial.CONTRAST.text(v, turning)
        val at = snapped(v)
        return (if (at < 0) EditDial.MINUS else if (at > 0) "+" else "") + String.format(Locale.ROOT, "%.1f°", abs(at))
    }

    override fun dragged(start: Float, travel: Float, range: ClosedFloatingPointRange<Float>): Float =
        (start + travel / EditDial.MAJOR_SPACING * major).coerceIn(range)

    override fun ticks(v: Float, reach: Float, range: ClosedFloatingPointRange<Float>): List<Tick> =
        EditDial.evenTicks(v, reach, range, major) { i ->
            val n = i * major.toInt()
            (if (n < 0) EditDial.MINUS else if (n > 0) "+" else "") + abs(n)
        }

    companion object {
        /**
         * Whether a frame still has the shape it was held to, standing (true) or lying, after the photo was changed by other
         * means than the frame itself (undo, revert); null: it has another one, and nothing holds it.
         */
        fun standing(crop: CropRect, aspect: CropAspect, frameWidth: Int, frameHeight: Int): Boolean? {
            if (crop.height <= 0f || frameHeight <= 0) return null
            val now = crop.width.toDouble() * frameWidth / (crop.height.toDouble() * frameHeight)
            return listOf(now < 1, now >= 1).firstOrNull { portrait ->
                val want = aspect.ratio(frameWidth, frameHeight, portrait) ?: return@firstOrNull false
                abs(now / want - 1) < 0.01
            }
        }
    }
}

/** The same develop turned, tilted and cut as [o]. */
internal fun DevelopParams.withGeometry(o: DevelopParams): DevelopParams = copy(
    rotation = o.rotation,
    flipHorizontal = o.flipHorizontal,
    flipVertical = o.flipVertical,
    straighten = o.straighten,
    perspectiveVertical = o.perspectiveVertical,
    perspectiveHorizontal = o.perspectiveHorizontal,
    scale = o.scale,
).withCrop(o.crop)

internal fun DevelopParams.sameGeometry(o: DevelopParams): Boolean = withGeometry(o) == this

/** Turned by a quarter, clockwise ([quarters] 1) or back (-1), with the crop and the tilts on the same edges of the picture. */
internal fun DevelopParams.turned(quarters: Int): DevelopParams =
    CropMath.rotatePerspective(this, quarters).copy(rotation = Math.floorMod(rotation + quarters, 4)).withCrop(CropMath.rotate(crop, quarters))
