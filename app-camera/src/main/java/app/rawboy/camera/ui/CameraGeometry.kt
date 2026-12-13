package app.rawboy.camera.ui

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** A rectangle in whole pixels, y down. */
data class PixelRect(val left: Int, val top: Int, val width: Int, val height: Int) {
    val right: Int get() = left + width
    val bottom: Int get() = top + height
}

/**
 * Where the camera screen's parts go in portrait (design page 18, "Fixed zones"; iOS `CameraLayout`).
 *
 * [zone] is the viewfinder zone: the badges over the viewfinder (lock chip, histogram, lenses, messages, the stock
 * tray) lie in it, so they keep their places whatever the picture's shape is (photo 4:3, video 16:9, a selfie camera's
 * 1.40:1). [picture] is where the camera's picture is drawn: the zone itself for a 3:4 picture, a wider one fitted
 * inside it, a taller one (upright video) at full width from the zone's top, running on under the controls, which stay
 * where they are. [controls] is the space between the zone and the shutter rows (the stock name).
 *
 * Short screens (a 16:9 phone such as the Pixel 2): a 3:4 zone that fits above the controls would leave a picture
 * narrower than [COMPACT_PICTURE_SHARE] of the screen, so the picture takes the height from the top to the shutter
 * rows and the bar and the controls lie over it ([compact]); the zone is still the part between them.
 */
data class PortraitGeometry(
    val zone: PixelRect,
    val picture: PixelRect,
    val controls: PixelRect,
    val shutterTop: Int,
    val compact: Boolean,
) {
    /** Whether the picture runs under the bar (it needs a scrim there). */
    val pictureUnderBar: Boolean get() = picture.top < zone.top
    /** Whether the picture runs under the controls or the shutter rows. */
    val pictureUnderControls: Boolean get() = picture.bottom > zone.bottom

    companion object {
        /** The viewfinder zone's upright width over height: the photo frame's, whatever the picture is now. */
        const val ZONE_ASPECT = 3f / 4f

        /**
         * [width] x [height]: the screen inside the system bars; [barHeight], [controlsHeight], [shutterHeight]: what
         * those parts need; [aspect]: the picture's width over height as the screen shows it (0 = not known yet).
         */
        fun portrait(
            width: Int,
            height: Int,
            barHeight: Int,
            controlsHeight: Int,
            shutterHeight: Int,
            aspect: Float,
        ): PortraitGeometry {
            val w = max(width, 0)
            val h = max(height, 0)
            val pictureAspect = if (aspect > 0f) aspect else ZONE_ASPECT
            val shutterTop = max(h - shutterHeight, 0)
            val free = max(shutterTop - barHeight - controlsHeight, 0)
            val zoneH = min((w / ZONE_ASPECT).roundToInt(), free)
            val zone = PixelRect(0, barHeight, w, zoneH)
            // How wide a 3:4 picture would be in the zone.
            val compact = zoneH * ZONE_ASPECT < w * COMPACT_PICTURE_SHARE
            if (compact) {
                // The picture from the top of the screen to the shutter rows; the zone is the part the bar and the
                // controls leave uncovered.
                val slot = PixelRect(0, 0, w, shutterTop)
                val picture = fit(pictureAspect, slot)
                val covered = PixelRect(0, barHeight, w, free)
                return PortraitGeometry(
                    zone = covered,
                    picture = picture,
                    controls = PixelRect(0, covered.bottom, w, controlsHeight),
                    shutterTop = shutterTop,
                    compact = true,
                )
            }
            val picture = if (pictureAspect < ZONE_ASPECT - 0.01f) {
                // Taller than the zone: full width from the zone's top, moved up under the bar only where the screen
                // ends first, narrower only where even the whole height is too short.
                val pictureH = min(w / pictureAspect, h.toFloat())
                val pictureW = pictureH * pictureAspect
                val top = min(barHeight.toFloat(), h - pictureH)
                PixelRect(((w - pictureW) / 2).roundToInt(), top.roundToInt(), pictureW.roundToInt(), pictureH.roundToInt())
            } else {
                fit(pictureAspect, zone)
            }
            // The stock name in the middle of the space between the zone and the shutter rows.
            val gap = max(shutterTop - zone.bottom, 0)
            val controlsH = min(controlsHeight, gap)
            return PortraitGeometry(
                zone = zone,
                picture = picture,
                controls = PixelRect(0, zone.bottom + (gap - controlsH) / 2, w, controlsH),
                shutterTop = shutterTop,
                compact = false,
            )
        }

        /** The largest rectangle of [aspect] (width over height) centred in [slot]. */
        fun fit(aspect: Float, slot: PixelRect): PixelRect {
            if (slot.width <= 0 || slot.height <= 0 || aspect <= 0f) return PixelRect(slot.left, slot.top, 0, 0)
            val w: Float
            val h: Float
            if (slot.width / slot.height.toFloat() > aspect) {
                h = slot.height.toFloat()
                w = h * aspect
            } else {
                w = slot.width.toFloat()
                h = w / aspect
            }
            val pw = w.roundToInt()
            val ph = h.roundToInt()
            return PixelRect(slot.left + (slot.width - pw) / 2, slot.top + (slot.height - ph) / 2, pw, ph)
        }
    }
}

/**
 * Portrait: below this share of the screen's width, a picture in the zone above the controls is too narrow and the
 * picture takes the screen's height down to the shutter rows instead, with the bar and the controls over it (Pixel 2,
 * 411 x 659 dp). Phones of 19.5:9 and taller keep the full-width zone (the Pixel 9 Pro's).
 */
const val COMPACT_PICTURE_SHARE = 0.9f
