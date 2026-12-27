package app.rawboy.export

import java.io.OutputStream

/**
 * An endless GIF89a, written frame by frame: each has its own 256 colours (median cut) and an ordered dither, whose pattern stands
 * still, so a flat sky neither bands nor boils from frame to frame. All frames are [width] x [height]. Pure Kotlin.
 */
class GifWriter(private val out: OutputStream, private val width: Int, private val height: Int, private val fps: Int) {
    private var frames = 0

    init {
        require(width in 1..0xffff && height in 1..0xffff) { "$width x $height is no GIF" }
        out.write("GIF89a".toByteArray(Charsets.US_ASCII))
        short(width)
        short(height)
        // No colours for the whole file: every frame brings its own.
        out.write(byteArrayOf(0x70, 0, 0))
        out.write(byteArrayOf(0x21, 0xff.toByte(), 11))
        out.write("NETSCAPE2.0".toByteArray(Charsets.US_ASCII))
        out.write(byteArrayOf(3, 1, 0, 0, 0))
    }

    /** Adds a picture of [width] x [height] pixels, 0xAARRGGBB; alpha is ignored. */
    fun add(argb: IntArray) {
        require(argb.size == width * height) { "Another size" }
        val palette = palette(argb)
        // Hundredths of a second, rounded so that the sum stays right.
        val delay = (frames + 1) * 100 / fps - frames * 100 / fps
        out.write(byteArrayOf(0x21, 0xf9.toByte(), 4, 4))
        short(delay)
        out.write(byteArrayOf(0, 0, 0x2c, 0, 0, 0, 0))
        short(width)
        short(height)
        // Its own table of 256 colours.
        out.write(0x87)
        for (c in palette) {
            out.write(c shr 16)
            out.write(c shr 8)
            out.write(c)
        }
        compress(indices(argb, palette))
        frames++
    }

    fun finish() {
        out.write(0x3b)
        out.flush()
    }

    private fun short(v: Int) {
        out.write(v)
        out.write(v shr 8)
    }

    /** The pixels as places in [palette]: the nearest colour, looked up by 5 bits a channel after the dither. */
    private fun indices(argb: IntArray, palette: IntArray): ByteArray {
        val near = IntArray(1 shl 15) { -1 }
        val out = ByteArray(argb.size)
        for (y in 0 until height) {
            for (x in 0 until width) {
                val c = argb[y * width + x]
                val d = BAYER[(y and 7) * 8 + (x and 7)]
                val r = level(c shr 16 and 255, d)
                val g = level(c shr 8 and 255, d)
                val b = level(c and 255, d)
                val key = r shl 10 or (g shl 5) or b
                if (near[key] < 0) near[key] = nearest(palette, r * 255 / 31, g * 255 / 31, b * 255 / 31)
                out[y * width + x] = near[key].toByte()
            }
        }
        return out
    }

    /** 0..255 as 0..31, the rest spread by the dither [d] (0..63). */
    private fun level(v: Int, d: Int): Int = ((v * 31 * 64 / 255 + d) shr 6).coerceAtMost(31)

    private fun nearest(palette: IntArray, r: Int, g: Int, b: Int): Int {
        var best = 0
        var least = Int.MAX_VALUE
        for (i in palette.indices) {
            val dr = (palette[i] shr 16 and 255) - r
            val dg = (palette[i] shr 8 and 255) - g
            val db = (palette[i] and 255) - b
            // The eye sees green best.
            val d = 2 * dr * dr + 4 * dg * dg + 3 * db * db / 2
            if (d < least) {
                least = d
                best = i
            }
        }
        return best
    }

    /** LZW as GIF wants it: codes of 9 to 12 bits, low bits first, in blocks of up to 255 bytes. */
    private fun compress(data: ByteArray) {
        out.write(MIN_BITS)
        val block = ByteArray(256)
        var filled = 0
        var bits = 0
        var held = 0
        fun flush() {
            if (filled == 0) return
            out.write(filled)
            out.write(block, 0, filled)
            filled = 0
        }
        fun put(code: Int, size: Int) {
            bits = bits or (code shl held)
            held += size
            while (held >= 8) {
                block[filled++] = bits.toByte()
                if (filled == 255) flush()
                bits = bits ushr 8
                held -= 8
            }
        }
        val clear = 1 shl MIN_BITS
        // The code that follows a string by a byte, by (string shl 8 or byte); 0 = none yet.
        val next = ShortArray(4096 shl 8)
        val used = IntArray(4096)
        var free = clear + 2
        var size = MIN_BITS + 1
        var many = 0
        put(clear, size)
        var code = data[0].toInt() and 255
        for (i in 1 until data.size) {
            val key = code shl 8 or (data[i].toInt() and 255)
            val known = next[key].toInt()
            if (known != 0) {
                code = known
                continue
            }
            put(code, size)
            if (free < 4096) {
                if (free == 1 shl size) size++
                next[key] = free.toShort()
                used[many++] = key
                free++
            } else {
                put(clear, size)
                for (k in 0 until many) next[used[k]] = 0
                many = 0
                free = clear + 2
                size = MIN_BITS + 1
            }
            code = data[i].toInt() and 255
        }
        put(code, size)
        // The reader adds one more string after the last code and may widen by it.
        if (free == 1 shl size && size < 12) size++
        put(clear + 1, size)
        if (held > 0) put(0, 8 - held)
        flush()
        out.write(0)
    }

    private class Box(val from: Int, val to: Int, val weight: Long, val channel: Int, val spread: Int)

    /** 256 colours for a picture: the colours it has, halved again and again where they spread the widest. */
    private fun palette(argb: IntArray): IntArray {
        val count = IntArray(1 shl 15)
        // Every colour the dither can make of a pixel lies between these two.
        for (c in argb) {
            count[(c shr 19 and 31 shl 10) or (c shr 11 and 31 shl 5) or (c shr 3 and 31)]++
        }
        val colors = IntArray(count.count { it > 0 })
        var n = 0
        for (i in count.indices) if (count[i] > 0) colors[n++] = i
        fun channel(c: Int, k: Int) = c shr (10 - 5 * k) and 31
        fun box(from: Int, to: Int): Box {
            var weight = 0L
            val low = intArrayOf(31, 31, 31)
            val high = IntArray(3)
            for (i in from until to) {
                weight += count[colors[i]]
                for (k in 0..2) {
                    val v = channel(colors[i], k)
                    if (v < low[k]) low[k] = v
                    if (v > high[k]) high[k] = v
                }
            }
            var widest = 0
            for (k in 1..2) if (high[k] - low[k] > high[widest] - low[widest]) widest = k
            return Box(from, to, weight, widest, high[widest] - low[widest])
        }
        val boxes = ArrayList<Box>()
        boxes += box(0, colors.size)
        while (boxes.size < 256) {
            // The one with the most to gain: many pixels and far apart.
            val at = boxes.indices.filter { boxes[it].spread > 0 }.maxByOrNull { boxes[it].weight * boxes[it].spread } ?: break
            val b = boxes[at]
            val sorted = (b.from until b.to).map { colors[it] }.sortedBy { channel(it, b.channel) }
            sorted.forEachIndexed { i, c -> colors[b.from + i] = c }
            var sum = 0L
            var cut = b.from + 1
            for (i in b.from until b.to - 1) {
                sum += count[colors[i]]
                cut = i + 1
                if (sum * 2 >= b.weight) break
            }
            boxes[at] = box(b.from, cut)
            boxes += box(cut, b.to)
        }
        val out = IntArray(256)
        boxes.forEachIndexed { i, b ->
            val sum = LongArray(3)
            for (j in b.from until b.to) for (k in 0..2) sum[k] += channel(colors[j], k).toLong() * count[colors[j]]
            fun mean(k: Int) = ((sum[k] * 255 + b.weight * 31 / 2) / (b.weight * 31)).toInt()
            out[i] = mean(0) shl 16 or (mean(1) shl 8) or mean(2)
        }
        return out
    }

    private companion object {
        const val MIN_BITS = 8
        val BAYER = IntArray(64) { i ->
            var x = i and 7
            var y = i shr 3
            var v = 0
            repeat(3) {
                v = v shl 2 or ((x xor y and 1) shl 1 or (y and 1))
                x = x shr 1
                y = y shr 1
            }
            v
        }
    }
}
