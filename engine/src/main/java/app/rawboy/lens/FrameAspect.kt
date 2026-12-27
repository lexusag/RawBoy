package app.rawboy.lens

import kotlin.math.max
import kotlin.math.min

/**
 * The shape RawBoy Camera crops its developed photo to (the DNG stays the whole sensor). [ratio] is the long side over
 * the short side, so a choice keeps the photo's own orientation: 16:9 held upright is 9:16, 4:5 held sideways is 5:4.
 * [FULL] is the sensor's own shape (no crop). Ids are stored in the settings: never rename one.
 */
enum class FrameAspect(val id: String, val label: String, val ratio: Float) {
    FULL("full", "Full", 0f),
    SQUARE("1:1", "1:1", 1f),
    FOUR_FIVE("4:5", "4:5", 5f / 4f),
    THREE_TWO("3:2", "3:2", 3f / 2f),
    SIXTEEN_NINE("16:9", "16:9", 16f / 9f),
    CINEMA("2.39:1", "2.39:1", 2.39f),
    XPAN("65:24", "65:24", 65f / 24f);

    /** The manual panel names the whole frame by its shape: phone sensors are 4:3. */
    val panelLabel: String get() = if (this == FULL) "4:3" else label

    /** A rectangle in the units of the frame it was asked for. */
    data class Shown(val x: Float, val y: Float, val width: Float, val height: Float)

    companion object {
        /** The shapes as the manual panel offers them: the everyday ones first. */
        val PANEL_ORDER = listOf(FULL, SQUARE, SIXTEEN_NINE, THREE_TWO, FOUR_FIVE, CINEMA, XPAN)

        /**
         * The largest centred rectangle of [aspect] in a frame [width] x [height]: what the photo keeps of the viewfinder. The
         * shade and the grid both use it, whichever way the frame is turned.
         */
        fun shownRect(aspect: FrameAspect, width: Float, height: Float): Shown {
            if (aspect == FULL || width <= 0f || height <= 0f) return Shown(0f, 0f, width, height)
            val target = shown(aspect, width / height)
            val w = min(width, height * target)
            val h = min(height, width / target)
            return Shown((width - w) / 2f, (height - h) / 2f, w, h)
        }

        fun byId(id: String?): FrameAspect = entries.firstOrNull { it.id == id } ?: FULL

        /**
         * Width over height of the photo's frame after the crop for [aspect], on a frame [frameAspect] (width over height,
         * as the photo or the screen shows it). [FULL] gives [frameAspect] back.
         */
        fun shown(aspect: FrameAspect, frameAspect: Float): Float {
            if (aspect == FULL || aspect.ratio <= 0f || frameAspect <= 0f) return frameAspect
            return if (frameAspect >= 1f) aspect.ratio else 1f / aspect.ratio
        }

        /**
         * Crop edges in fractions of a [width] x [height] frame (the upright photo): the centre crop of [digitalZoom]
         * (as [ZoomPolicy.cropEdges]), then the largest centred rectangle of [aspect] inside it.
         */
        fun cropEdges(aspect: FrameAspect, width: Int, height: Int, digitalZoom: Float = 1f): ZoomPolicy.CropEdges {
            val zoom = ZoomPolicy.cropEdges(digitalZoom)
            if (aspect == FULL || width <= 0 || height <= 0) return zoom
            val frame = width.toFloat() / height
            val target = shown(aspect, frame)
            // Fractions of the zoomed region kept along each side.
            val keepW = min(1f, target / frame)
            val keepH = min(1f, frame / target)
            val halfW = (zoom.right - zoom.left) * keepW / 2f
            val halfH = (zoom.bottom - zoom.top) * keepH / 2f
            val cx = (zoom.left + zoom.right) / 2f
            val cy = (zoom.top + zoom.bottom) / 2f
            return ZoomPolicy.CropEdges(max(0f, cx - halfW), max(0f, cy - halfH), min(1f, cx + halfW), min(1f, cy + halfH))
        }
    }
}
