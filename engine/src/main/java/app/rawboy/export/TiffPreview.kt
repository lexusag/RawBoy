package app.rawboy.export

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.channels.FileChannel
import java.util.stream.IntStream

/**
 * A small picture of a TIFF that [TiffWriter] wrote: Android opens no TIFFs, so a gallery has nothing else to show for them.
 * Reads only that layout (little endian, RGB, 8 or 16 bits, LZW strips with the horizontal predictor), strip by strip.
 */
class TiffPreview private constructor(val width: Int, val height: Int, /** Opaque ARGB, row by row. */ val pixels: IntArray) {
    /** One IFD entry whose value is a list of SHORTs or LONGs. */
    private class Tags(private val file: ByteBuffer) {
        private val at = HashMap<Int, Int>()

        init {
            val ifd = file.getInt(4)
            val count = file.getShort(ifd).toInt() and 0xffff
            for (i in 0 until count) (ifd + 2 + 12 * i).let { at[file.getShort(it).toInt() and 0xffff] = it }
        }

        fun list(tag: Int): IntArray? {
            val e = at[tag] ?: return null
            val short = when (file.getShort(e + 2)) {
                ExifWriter.SHORT -> true
                ExifWriter.LONG -> false
                else -> return null
            }
            val n = file.getInt(e + 4)
            val size = if (short) 2 else 4
            require(n in 1..file.capacity() / size)
            val from = if (n * size <= 4) e + 8 else file.getInt(e + 8)
            return IntArray(n) { if (short) file.getShort(from + 2 * it).toInt() and 0xffff else file.getInt(from + 4 * it) }
        }

        fun one(tag: Int): Int? = list(tag)?.first()
    }

    companion object {
        /** The picture in [file] made smaller by a whole number, to at most [maxLongSide]; null when it isn't a TIFF of ours. */
        fun read(file: FileChannel, maxLongSide: Int): TiffPreview? = try {
            read(file.map(FileChannel.MapMode.READ_ONLY, 0, file.size()).order(ByteOrder.LITTLE_ENDIAN), maxLongSide)
        } catch (_: RuntimeException) {
            // Cut short, or offsets that point outside the file.
            null
        }

        private fun read(file: ByteBuffer, maxLongSide: Int): TiffPreview? {
            if (file.capacity() < 8 || file.getShort(0).toInt() != 0x4949 || file.getShort(2).toInt() != 42) return null
            val tags = Tags(file)
            val w = tags.one(256) ?: return null
            val h = tags.one(257) ?: return null
            val depth = tags.list(258) ?: return null
            val bits = depth[0]
            if (w <= 0 || h <= 0 || depth.size != 3 || depth.any { it != bits } || (bits != 8 && bits != 16)) return null
            if (tags.one(259) != 5 || tags.one(262) != 2 || tags.one(284) != 1 || tags.one(317) != 2) return null
            val offsets = tags.list(273) ?: return null
            val sizes = tags.list(279) ?: return null
            val rows = tags.one(278) ?: return null
            if (rows <= 0 || offsets.size != (h + rows - 1) / rows || sizes.size != offsets.size) return null

            val step = maxOf(1, (maxOf(w, h) + maxLongSide - 1) / maxLongSide)
            val outW = (w + step - 1) / step
            val outH = (h + step - 1) / step
            val sums = IntArray(outW * outH * 3)
            val rowBytes = w * 3 * bits / 8
            IntStream.range(0, offsets.size).parallel().forEach { s ->
                val first = s * rows
                val n = minOf(rows, h - first)
                val strip = ByteArray(n * rowBytes)
                val packed = ByteArray(sizes[s])
                file.duplicate().apply { position(offsets[s]) }.get(packed)
                LzwDecoder.decode(packed, strip)
                val top = first / step
                val part = IntArray(((first + n - 1) / step - top + 1) * outW * 3)
                for (r in 0 until n) addRow(strip, r * rowBytes, w, bits, step, part, ((first + r) / step - top) * outW * 3)
                // Neighbouring strips can share a row of the small picture.
                synchronized(sums) { for (i in part.indices) sums[top * outW * 3 + i] += part[i] }
            }
            val pixels = IntArray(outW * outH) { i ->
                val area = minOf(step, w - i % outW * step) * minOf(step, h - i / outW * step)
                fun mean(c: Int) = (sums[i * 3 + c] + area / 2) / area
                (0xff shl 24) or (mean(0) shl 16) or (mean(1) shl 8) or mean(2)
            }
            return TiffPreview(outW, outH, pixels)
        }

        /** Undoes the predictor along one row and adds its pixels, as 8 bits, to the row of the small picture at [to]. */
        private fun addRow(strip: ByteArray, from: Int, w: Int, bits: Int, step: Int, sums: IntArray, to: Int) {
            for (c in 0 until 3) {
                var value = 0
                for (x in 0 until w) {
                    val i = x * 3 + c
                    val v = if (bits == 16) {
                        val p = from + 2 * i
                        value = (value + ((strip[p].toInt() and 0xff) or ((strip[p + 1].toInt() and 0xff) shl 8))) and 0xffff
                        (value * 255 + 32767) / 65535
                    } else {
                        value = (value + strip[from + i]) and 0xff
                        value
                    }
                    sums[to + x / step * 3 + c] += v
                }
            }
        }
    }
}

/** The other way round of [LzwEncoder]: TIFF's LZW, one strip at a time. */
internal object LzwDecoder {
    private const val CLEAR = 256
    private const val EOI = 257
    private const val FIRST_CODE = 258

    /** Unpacks [src] until [out] is full or the data ends. */
    fun decode(src: ByteArray, out: ByteArray) {
        // An entry is a piece of what is already out: where it starts and how long it is.
        val start = IntArray(4096)
        val length = IntArray(4096)
        var next = FIRST_CODE
        var width = 9
        var bits = 0
        var count = 0
        var at = 0
        var pos = 0
        var lastStart = -1
        var lastLength = 0
        while (pos < out.size) {
            while (count < width) {
                if (at == src.size) return
                bits = (bits shl 8) or (src[at++].toInt() and 0xff)
                count += 8
            }
            count -= width
            val code = (bits ushr count) and ((1 shl width) - 1)
            bits = bits and ((1 shl count) - 1)
            if (code == EOI) return
            if (code == CLEAR) {
                next = FIRST_CODE
                width = 9
                lastStart = -1
                continue
            }
            // The new entry is the last string and the byte after it, which this code's string starts with.
            if (lastStart >= 0) {
                start[next] = lastStart
                length[next] = lastLength + 1
                next++
            }
            val begin = pos
            if (code < CLEAR) {
                out[pos++] = code.toByte()
            } else {
                require(code < next)
                val n = minOf(length[code], out.size - pos)
                // Byte by byte: the piece may run into what it writes.
                for (i in 0 until n) out[pos++] = out[start[code] + i]
            }
            lastStart = begin
            lastLength = pos - begin
            if (next + 1 > (1 shl width) - 1 && width < 12) width++
        }
    }
}
