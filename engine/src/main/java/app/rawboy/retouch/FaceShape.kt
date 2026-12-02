package app.rawboy.retouch

import kotlin.math.max
import kotlin.math.min

/**
 * What Portrait retouch needs to know about one face, in fractions of the image (display orientation): the regions
 * it works on hang on these points, and its size scales everything ([width]). Built from MediaPipe's 478-point mesh
 * ([fromMesh], matching web's PortraitRetouch.ts and Swift's FaceShape.swift).
 */
data class FaceShape(
    /** Lower eyelids from the outer to the inner corner, nine points each. */
    val lowerLidRight: List<Point>,
    val lowerLidLeft: List<Point>,
    /** Centres of the line areas: frown (between the brows), forehead, nasolabial (each side), marionette (each side). */
    val glabella: Point,
    val forehead: Point,
    val nasolabialRight: Point,
    val nasolabialLeft: Point,
    val marionetteRight: Point,
    val marionetteLeft: Point,
    /** Horizontal extent of the face (fraction of the image width). */
    val width: Float,
) {
    data class Point(val x: Float, val y: Float)

    companion object {
        // MediaPipe face mesh: lower lids (outer to inner corner).
        private val RIGHT_LOWER_LID = intArrayOf(33, 7, 163, 144, 145, 153, 154, 155, 133)
        private val LEFT_LOWER_LID = intArrayOf(263, 249, 390, 373, 374, 380, 381, 382, 362)

        /** From MediaPipe's mesh: [xy] = x, y pairs (478 points) in fractions of the image. */
        fun fromMesh(xy: FloatArray): FaceShape? {
            if (xy.size < 478 * 2) return null
            fun pt(i: Int) = Point(xy[i * 2], xy[i * 2 + 1])
            fun mid(a: Int, b: Int): Point {
                val pa = pt(a)
                val pb = pt(b)
                return Point((pa.x + pb.x) * 0.5f, (pa.y + pb.y) * 0.5f)
            }
            fun toward(a: Int, b: Int, t: Float): Point {
                val pa = pt(a)
                val pb = pt(b)
                return Point(pa.x + (pb.x - pa.x) * t, pa.y + (pb.y - pa.y) * t)
            }
            var lo = Float.POSITIVE_INFINITY
            var hi = Float.NEGATIVE_INFINITY
            var i = 0
            while (i < xy.size) {
                lo = min(lo, xy[i])
                hi = max(hi, xy[i])
                i += 2
            }
            return FaceShape(
                lowerLidRight = RIGHT_LOWER_LID.map(::pt),
                lowerLidLeft = LEFT_LOWER_LID.map(::pt),
                glabella = mid(9, 8),
                forehead = toward(151, 9, -0.3f),
                nasolabialRight = mid(205, 216),
                nasolabialLeft = mid(425, 436),
                marionetteRight = toward(57, 152, 0.35f),
                marionetteLeft = toward(287, 152, 0.35f),
                width = hi - lo,
            )
        }
    }
}
