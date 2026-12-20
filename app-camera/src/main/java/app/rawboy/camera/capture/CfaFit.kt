package app.rawboy.camera.capture

import java.util.stream.IntStream
import kotlin.math.max
import kotlin.math.min

/**
 * One shot's Bayer raw as [CfaFit] needs it: 16-bit samples in sensor orientation, row by row, and what turns them into
 * light. Used to lay a double exposure's second shot, taken with another lens, onto the first shot's raw.
 */
class CfaRaw(
    val width: Int,
    val height: Int,
    /** `width * height` samples, read as unsigned 16-bit. */
    val samples: ShortArray,
    /** Colour of each 2x2 site, row-major: 0 = R, 1 = G, 2 = B ([CfaFit.pattern]). */
    val cfa: IntArray,
    /** Black level of each 2x2 site, row-major. */
    val black: FloatArray,
    val white: Float,
    /** The camera's as-shot neutral (camera RGB of a grey under the scene's light). */
    val neutral: FloatArray,
    /** The photo's EXIF orientation (1-8): how this raw is turned and mirrored for viewing. */
    val orientation: Int,
    /**
     * The lens shading gain at a point of the raw (fractions 0..1 of the width and height) for a colour (0-2), the
     * correction the develop applies to this raw; null = none.
     */
    val shading: ((u: Float, v: Float, colour: Int) -> Float)? = null,
)

/**
 * Lays a raw from one lens onto another lens's raw grid, so two shots of different lenses can be stacked as one double
 * exposure. Each output photosite samples the same colour of the source bilinearly at the matching point of the picture
 * as composed: both raws are turned upright by their orientation, the source's view is centred over the target's and
 * scaled so it covers it (cropping the rest), then taken back into the source's sensor coordinates. Levels go from the
 * source's black/white to the target's, the source's white balance is moved onto the target camera's (grey stays grey
 * under the same light), and its lens shading is swapped for the target's, which the DNG carries. Clipped highlights
 * stay clipped. Mirrored in iOS `CfaFit.swift`; keep the two in step.
 */
object CfaFit {
    /** Camera2's `SENSOR_INFO_COLOR_FILTER_ARRANGEMENT` (0 RGGB, 1 GRBG, 2 GBRG, 3 BGGR) as a 2x2 colour map; null otherwise. */
    fun pattern(arrangement: Int): IntArray? = when (arrangement) {
        0 -> intArrayOf(0, 1, 1, 2)
        1 -> intArrayOf(1, 0, 2, 1)
        2 -> intArrayOf(1, 2, 0, 1)
        3 -> intArrayOf(2, 1, 1, 0)
        else -> null
    }

    /**
     * Whether [b] can be stacked on [a] as it is: same size, colours, white level and orientation. Taken by one lens, the
     * black, white balance and shading differ only as two frames of one scene do; the caller checks the lens.
     */
    fun same(a: CfaRaw, b: CfaRaw): Boolean =
        a.width == b.width && a.height == b.height && a.cfa.contentEquals(b.cfa) && a.white == b.white &&
            a.orientation == b.orientation

    /** Whether EXIF orientation [o] swaps width and height for viewing. */
    fun swapsAxes(o: Int): Boolean = o in 5..8

    /** EXIF orientation [o]: a point of the stored image (fractions) to where it shows upright. */
    fun toUpright(o: Int, u: Float, v: Float): Pair<Float, Float> = when (o) {
        2 -> (1 - u) to v
        3 -> (1 - u) to (1 - v)
        4 -> u to (1 - v)
        5 -> v to u
        6 -> (1 - v) to u
        7 -> (1 - v) to (1 - u)
        8 -> v to (1 - u)
        else -> u to v
    }

    /** The inverse of [toUpright]: an upright point back to the stored image. */
    fun fromUpright(o: Int, x: Float, y: Float): Pair<Float, Float> = toUpright(
        when (o) {
            6 -> 8
            8 -> 6
            else -> o
        },
        x, y,
    )

    /** Per-colour gains taking [from]'s white balance onto [to]'s, green 1. */
    fun gains(from: FloatArray, to: FloatArray): FloatArray {
        val r = FloatArray(3) { c -> if (from[c] > 0f) to[c] / from[c] else 1f }
        val g = if (r[1] > 0f) r[1] else 1f
        return FloatArray(3) { r[it] / g }
    }

    /** Fraction of white above which a source sample counts as clipped and lands on the target's white. */
    const val CLIP = 0.98f

    /** [src] on [dst]'s grid: `dst.width * dst.height` samples in [dst]'s levels, ready to stack with it. */
    fun fit(src: CfaRaw, dst: CfaRaw): ShortArray {
        val out = ShortArray(dst.width * dst.height)
        val gain = gains(src.neutral, dst.neutral)
        // Upright sizes in pixels, and the scale from the target's upright pixels to the source's (the source covers it).
        val dw = if (swapsAxes(dst.orientation)) dst.height else dst.width
        val dh = if (swapsAxes(dst.orientation)) dst.width else dst.height
        val sw = if (swapsAxes(src.orientation)) src.height else src.width
        val sh = if (swapsAxes(src.orientation)) src.width else src.height
        val scale = min(sw.toFloat() / dw, sh.toFloat() / dh)
        // Each colour's black in the source (mean over its sites) and its range.
        val srcBlack = FloatArray(3) { c ->
            var sum = 0f
            var n = 0
            for (i in 0 until 4) if (src.cfa[i] == c) { sum += src.black[i]; n++ }
            if (n > 0) sum / n else 0f
        }
        // Turning, scaling and cropping are affine: a target pixel's point in the source is ox + x * xx + y * yx (and so
        // on for y), worked out from three points rather than per pixel.
        fun srcPoint(x: Float, y: Float): Pair<Float, Float> {
            val (ux, uy) = toUpright(dst.orientation, x / dst.width, y / dst.height)
            val px = (ux * dw - dw / 2f) * scale + sw / 2f
            val py = (uy * dh - dh / 2f) * scale + sh / 2f
            val (su, sv) = fromUpright(src.orientation, px / sw, py / sh)
            return su * src.width to sv * src.height
        }
        val (ox, oy) = srcPoint(0.5f, 0.5f)
        val (x1, y1) = srcPoint(1.5f, 0.5f)
        val (x2, y2) = srcPoint(0.5f, 1.5f)
        val xx = x1 - ox
        val xy = y1 - oy
        val yx = x2 - ox
        val yy = y2 - oy
        // Shading changes slowly: its ratio is taken once per block of SHADE_BLOCK pixels and colour.
        val blocksX = (dst.width + SHADE_BLOCK - 1) / SHADE_BLOCK
        val blocksY = (dst.height + SHADE_BLOCK - 1) / SHADE_BLOCK
        val shade = if (src.shading == null && dst.shading == null) {
            null
        } else {
            Array(3) { colour ->
                FloatArray(blocksX * blocksY) { i ->
                    val cx = ((i % blocksX) + 0.5f) * SHADE_BLOCK
                    val cy = ((i / blocksX) + 0.5f) * SHADE_BLOCK
                    val (sx, sy) = srcPoint(cx, cy)
                    val s = src.shading?.invoke(sx / src.width, sy / src.height, colour) ?: 1f
                    val d = dst.shading?.invoke(cx / dst.width, cy / dst.height, colour) ?: 1f
                    if (d > 0f) s / d else 1f
                }
            }
        }
        // The source's 2x2 positions of each colour.
        val sites = Array(3) { c -> (0 until 4).filter { src.cfa[it] == c }.toIntArray() }
        // Rows are independent: spread over the cores (a 12 MP raw is ~1 s on one).
        IntStream.range(0, dst.height).parallel().forEach { y ->
            for (x in 0 until dst.width) {
                val site = (y and 1) * 2 + (x and 1)
                val colour = dst.cfa[site]
                val sx = ox + x * xx + y * yx - 0.5f
                val sy = oy + x * xy + y * yy - 0.5f
                val raw = sample(src, sites[colour], sx, sy)
                val range = src.white - srcBlack[colour]
                var n = if (range > 0f) (raw - srcBlack[colour]) / range else 0f
                n = if (n >= CLIP) {
                    1f
                } else {
                    val k = shade?.get(colour)?.get((y / SHADE_BLOCK) * blocksX + x / SHADE_BLOCK) ?: 1f
                    min(1f, max(0f, n * gain[colour] * k))
                }
                val b = dst.black[site]
                val value = b + n * (dst.white - b)
                out[y * dst.width + x] = min(65535f, max(0f, value + 0.5f)).toInt().toShort()
            }
        }
        return out
    }

    /** Side of the blocks the shading ratio is taken once for, in target pixels. */
    private const val SHADE_BLOCK = 16

    /**
     * [raw]'s colour at a point in pixel coordinates (a pixel's centre at its index), bilinear over that colour's sites
     * ([sites]: the 2x2 positions holding it); green averages its two sets. Points past the edge take the nearest site.
     */
    private fun sample(raw: CfaRaw, sites: IntArray, x: Float, y: Float): Float {
        var sum = 0f
        for (site in sites) sum += lattice(raw.samples, raw.width, raw.height, site and 1, site shr 1, x, y)
        return sum / sites.size
    }

    /** Bilinear over the samples at (ox + 2i, oy + 2j). */
    private fun lattice(samples: ShortArray, width: Int, height: Int, ox: Int, oy: Int, x: Float, y: Float): Float {
        val cols = (width - ox + 1) / 2
        val rows = (height - oy + 1) / 2
        val fx = min(max((x - ox) * 0.5f, 0f), (cols - 1).toFloat())
        val fy = min(max((y - oy) * 0.5f, 0f), (rows - 1).toFloat())
        val i0 = fx.toInt()
        val j0 = fy.toInt()
        val i1 = min(i0 + 1, cols - 1)
        val j1 = min(j0 + 1, rows - 1)
        val ax = fx - i0
        val ay = fy - j0
        val r0 = (oy + 2 * j0) * width + ox
        val r1 = (oy + 2 * j1) * width + ox
        val a = (samples[r0 + 2 * i0].toInt() and 0xFFFF).toFloat()
        val b = (samples[r0 + 2 * i1].toInt() and 0xFFFF).toFloat()
        val c = (samples[r1 + 2 * i0].toInt() and 0xFFFF).toFloat()
        val d = (samples[r1 + 2 * i1].toInt() and 0xFFFF).toFloat()
        val top = a + (b - a) * ax
        val bottom = c + (d - c) * ax
        return top + (bottom - top) * ay
    }
}
