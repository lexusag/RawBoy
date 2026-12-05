package app.rawboy.video.raw

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Writes standard uncompressed 16-bit Bayer DNG 1.4 files from unpacked `.rbraw` frames so
 * single grabs open directly in RawBoy Pro / Google Photos on the phone, and full takes can be
 * exported as CinemaDNG sequences + time-synced WAV.
 */
object DngFrameExporter {
    private const val TYPE_BYTE: Short = 1
    private const val TYPE_ASCII: Short = 2
    private const val TYPE_SHORT: Short = 3
    private const val TYPE_LONG: Short = 4
    private const val TYPE_RATIONAL: Short = 5
    private const val TYPE_SRATIONAL: Short = 10

    private class Entry(val tag: Int, val type: Short, val count: Int, val bytes: ByteArray)

    /** Writes a single unpacked 16-bit frame into `Pictures/RawBoy Video/<fileName>` via MediaStore. */
    fun saveFrameToPictures(
        context: Context,
        fileName: String,
        header: RbrawHeader,
        frame: RbrawFrameMeta,
        raw16: ByteBuffer,
    ): Uri {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Images.Media.MIME_TYPE, "image/x-adobe-dng")
            put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/RawBoy Video")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
            ?: error("MediaStore insert failed for $fileName")
        try {
            resolver.openOutputStream(uri)?.use { os ->
                BufferedOutputStream(os, 256 * 1024).use { bos ->
                    writeDng(bos, header, frame, raw16)
                }
            } ?: error("Cannot open output stream for $uri")
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri
        } catch (t: Throwable) {
            resolver.delete(uri, null, null)
            throw t
        }
    }

    /** Writes a standard uncompressed 16-bit Bayer DNG 1.4 file to [out]. */
    fun writeDng(out: OutputStream, header: RbrawHeader, frame: RbrawFrameMeta, raw16: ByteBuffer) {
        val w = header.cropWidth
        val h = header.cropHeight
        val pixelBytes = w * h * 2
        val entries = ArrayList<Entry>(32)

        fun putInt(tag: Int, v: Int) = entries.add(Entry(tag, TYPE_LONG, 1, le32(v)))
        fun putShort(tag: Int, v: Int) = entries.add(Entry(tag, TYPE_SHORT, 1, le16(v)))
        fun putAscii(tag: Int, s: String) {
            val b = (s + "\u0000").toByteArray(Charsets.US_ASCII)
            entries.add(Entry(tag, TYPE_ASCII, b.size, b))
        }

        putInt(254, 0) // NewSubfileType = full-resolution
        putInt(256, w) // ImageWidth
        putInt(257, h) // ImageLength
        putShort(258, 16) // BitsPerSample
        putShort(259, 1) // Compression = Uncompressed
        putShort(262, 32803) // PhotometricInterpretation = CFA
        putAscii(271, "RawBoy")
        val model = header.cameraModel.ifBlank { "Pixel 9 Pro" }
        putAscii(272, model)
        // 273 StripOffsets added below
        putShort(274, orientationToExif(header.sensorOrientation))
        putShort(277, 1) // SamplesPerPixel
        putInt(278, h) // RowsPerStrip
        putInt(279, pixelBytes) // StripByteCounts
        putShort(284, 1) // PlanarConfiguration
        putAscii(305, "RawBoy Video")
        entries.add(Entry(33421, TYPE_SHORT, 2, le16Array(2, 2))) // CFARepeatPatternDim
        entries.add(Entry(33422, TYPE_BYTE, 4, cfaBytes(header.cfaPattern))) // CFAPattern
        entries.add(Entry(33434, TYPE_RATIONAL, 1, rational(frame.exposureTimeNs.coerceAtLeast(1L).toInt(), 1_000_000_000)))
        if (header.apertureF > 0f) {
            entries.add(Entry(33437, TYPE_RATIONAL, 1, rational((header.apertureF * 100f).roundToInt(), 100)))
        }
        putShort(34855, frame.iso.coerceIn(1, 65535))
        if (header.focalLengthMm > 0f) {
            entries.add(Entry(37386, TYPE_RATIONAL, 1, rational((header.focalLengthMm * 100f).roundToInt(), 100)))
        }
        entries.add(Entry(50706, TYPE_BYTE, 4, byteArrayOf(1, 4, 0, 0))) // DNGVersion 1.4.0.0
        entries.add(Entry(50707, TYPE_BYTE, 4, byteArrayOf(1, 1, 0, 0))) // DNGBackwardVersion
        putAscii(50708, model) // UniqueCameraModel
        entries.add(Entry(50714, TYPE_SHORT, 2, le16Array(2, 2))) // BlackLevelRepeatDim
        entries.add(Entry(50715, TYPE_RATIONAL, 4, rationals(frame.blackLevel, 1000)))
        putInt(50717, header.whiteLevel) // WhiteLevel
        entries.add(Entry(50719, TYPE_RATIONAL, 2, rationalArray(0, 1, 0, 1))) // DefaultCropOrigin
        entries.add(Entry(50720, TYPE_RATIONAL, 2, rationalArray(w, 1, h, 1))) // DefaultCropSize
        entries.add(Entry(50721, TYPE_SRATIONAL, 9, srationalMatrix(header.colorMatrix1)))
        if (header.colorMatrix2.any { abs(it) > 1e-6f }) {
            entries.add(Entry(50722, TYPE_SRATIONAL, 9, srationalMatrix(header.colorMatrix2)))
        }
        if (header.calibration1.any { abs(it) > 1e-6f }) {
            entries.add(Entry(50723, TYPE_SRATIONAL, 9, srationalMatrix(header.calibration1)))
        }
        if (header.calibration2.any { abs(it) > 1e-6f }) {
            entries.add(Entry(50724, TYPE_SRATIONAL, 9, srationalMatrix(header.calibration2)))
        }
        entries.add(Entry(50728, TYPE_RATIONAL, 3, rationals(frame.asShotNeutral, 100_000)))
        putShort(50778, if (header.illuminant1 > 0) header.illuminant1 else 21)
        if (header.illuminant2 > 0) putShort(50779, header.illuminant2)
        // CinemaDNG FrameRate tag (51044)
        entries.add(Entry(51044, TYPE_SRATIONAL, 1, srational(header.targetFpsNum, header.targetFpsDen.coerceAtLeast(1))))

        // Placeholder for StripOffsets (tag 273)
        entries.add(Entry(273, TYPE_LONG, 1, ByteArray(4)))
        entries.sortBy { it.tag }

        val ifdOffset = 8
        val ifdSize = 2 + entries.size * 12 + 4
        val extraStart = ifdOffset + ifdSize
        val extra = java.io.ByteArrayOutputStream(2048)

        val resolved = ArrayList<Triple<Entry, Int, ByteArray>>(entries.size)
        for (e in entries) {
            if (e.bytes.size <= 4) {
                val padded = ByteArray(4)
                e.bytes.copyInto(padded)
                resolved.add(Triple(e, -1, padded))
            } else {
                val off = extraStart + extra.size()
                extra.write(e.bytes)
                if (extra.size() % 2 != 0) extra.write(0)
                resolved.add(Triple(e, off, le32(off)))
            }
        }
        while ((extraStart + extra.size()) % 4 != 0) extra.write(0)
        val stripOffset = extraStart + extra.size()

        // TIFF header
        val hdr = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN)
        hdr.put('I'.code.toByte()); hdr.put('I'.code.toByte())
        hdr.putShort(42)
        hdr.putInt(ifdOffset)
        out.write(hdr.array())

        // IFD0
        val ifdBuf = ByteBuffer.allocate(ifdSize).order(ByteOrder.LITTLE_ENDIAN)
        ifdBuf.putShort(resolved.size.toShort())
        for ((e, _, valBytes) in resolved) {
            ifdBuf.putShort(e.tag.toShort())
            ifdBuf.putShort(e.type)
            ifdBuf.putInt(e.count)
            if (e.tag == 273) ifdBuf.putInt(stripOffset) else ifdBuf.put(valBytes)
        }
        ifdBuf.putInt(0) // next IFD = 0
        out.write(ifdBuf.array())
        out.write(extra.toByteArray())

        // Pixel strip (streamed in 256 KB chunks to avoid doubling RAM)
        val src = raw16.duplicate()
        src.position(0)
        src.limit(pixelBytes)
        val chunk = ByteArray(256 * 1024)
        while (src.hasRemaining()) {
            val n = minOf(chunk.size, src.remaining())
            src.get(chunk, 0, n)
            out.write(chunk, 0, n)
        }
        out.flush()
    }

    /** Writes a time-aligned copy of [srcWav] applying [audioOffsetUs] so frame 0 aligns with sample 0. */
    fun writeSyncedWav(srcWav: File, dstWav: File, audioOffsetUs: Long, sampleRate: Int, channels: Int, bits: Int) {
        BufferedOutputStream(FileOutputStream(dstWav), 256 * 1024).use { bos ->
            writeSyncedWav(srcWav, bos, audioOffsetUs, sampleRate, channels, bits)
        }
    }

    /** Streams a time-aligned WAV copy of [srcWav] applying [audioOffsetUs] directly into [out]. */
    fun writeSyncedWav(srcWav: File, out: OutputStream, audioOffsetUs: Long, sampleRate: Int, channels: Int, bits: Int) {
        val frameBytes = channels * (bits / 8)
        val shiftFrames = RbrawFormat.audioOffsetSamples(audioOffsetUs, sampleRate)
        val srcDataLen = (srcWav.length() - 44L).coerceAtLeast(0L)
        val trimBytes = if (shiftFrames < 0L) minOf(srcDataLen, (-shiftFrames) * frameBytes) else 0L
        val padBytes = if (shiftFrames > 0L) shiftFrames * frameBytes else 0L
        val outDataLen = (srcDataLen - trimBytes) + padBytes

        FileInputStream(srcWav).use { fis ->
            val bos = BufferedOutputStream(out, 256 * 1024)
            bos.write(RbrawFormat.buildWavHeader(outDataLen, sampleRate, channels, bits))
            if (padBytes > 0L) {
                val zeros = ByteArray(64 * 1024)
                var rem = padBytes
                while (rem > 0L) {
                    val n = minOf(zeros.size.toLong(), rem).toInt()
                    bos.write(zeros, 0, n)
                    rem -= n
                }
            }
            var toSkip = 44L + trimBytes
            while (toSkip > 0L) {
                val skipped = fis.skip(toSkip)
                if (skipped <= 0L) break
                toSkip -= skipped
            }
            val buf = ByteArray(256 * 1024)
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                bos.write(buf, 0, n)
            }
            bos.flush()
        }
    }

    private fun orientationToExif(deg: Int): Int = when (((deg % 360) + 360) % 360) {
        90 -> 6
        180 -> 3
        270 -> 8
        else -> 1
    }

    private fun cfaBytes(cfa: Int): ByteArray = when (cfa) {
        1 -> byteArrayOf(1, 0, 2, 1) // GRBG
        2 -> byteArrayOf(1, 2, 0, 1) // GBRG
        3 -> byteArrayOf(2, 1, 1, 0) // BGGR
        else -> byteArrayOf(0, 1, 1, 2) // RGGB
    }

    private fun le16(v: Int): ByteArray = ByteBuffer.allocate(2).order(ByteOrder.LITTLE_ENDIAN).putShort(v.toShort()).array()
    private fun le32(v: Int): ByteArray = ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(v).array()
    private fun le16Array(vararg vals: Int): ByteArray = ByteBuffer.allocate(vals.size * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
        for (v in vals) putShort(v.toShort())
    }.array()

    private fun rational(num: Int, den: Int): ByteArray = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putInt(num).putInt(den).array()
    private fun srational(num: Int, den: Int): ByteArray = ByteBuffer.allocate(8).order(ByteOrder.LITTLE_ENDIAN).putInt(num).putInt(den).array()
    private fun rationalArray(vararg pairs: Int): ByteArray = ByteBuffer.allocate(pairs.size * 4).order(ByteOrder.LITTLE_ENDIAN).apply {
        for (v in pairs) putInt(v)
    }.array()

    private fun rationals(vals: FloatArray, den: Int): ByteArray = ByteBuffer.allocate(vals.size * 8).order(ByteOrder.LITTLE_ENDIAN).apply {
        for (v in vals) {
            putInt((v.coerceAtLeast(0f) * den).roundToInt())
            putInt(den)
        }
    }.array()

    private fun srationalMatrix(m: FloatArray, den: Int = 10_000): ByteArray = ByteBuffer.allocate(m.size * 8).order(ByteOrder.LITTLE_ENDIAN).apply {
        for (v in m) {
            putInt((v * den).roundToInt())
            putInt(den)
        }
    }.array()
}
