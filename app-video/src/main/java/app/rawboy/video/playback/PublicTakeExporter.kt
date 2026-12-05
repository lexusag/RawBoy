package app.rawboy.video.playback

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.raw.DngFrameExporter
import app.rawboy.video.raw.RawVideoNative
import app.rawboy.video.raw.RbrawFrameMeta
import app.rawboy.video.raw.RbrawHeader
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale

/**
 * Exports internal `.rbraw` takes and CinemaDNG sequences into public `Downloads/RawBoy Video/`
 * via [MediaStore.Downloads], making takes directly visible in the Android Files app and over USB
 * without touching `/Android/data`.
 */
object PublicTakeExporter {
    /**
     * Copies `take.rbraw`, time-aligned `audio_synced.wav` (when audio was recorded), and `take.json`
     * into `Downloads/RawBoy Video/<take.id>/`.
     */
    fun exportRawTakeToDownloads(
        context: Context,
        take: TakeSummary,
        onProgress: (copiedBytes: Long, totalBytes: Long) -> Unit,
    ): String {
        val relPath = "${Environment.DIRECTORY_DOWNLOADS}/RawBoy Video/${take.id}"
        val totalBytes = take.rbrawFile.length() + (take.wavFile?.takeIf { it.exists() }?.length() ?: 0L)
        var copiedTotal = 0L

        // 1. Copy take.rbraw (streamed in 1 MB chunks for multi-GB takes)
        writeDownloadFile(context, relPath, "${take.id}.rbraw", "application/octet-stream") { out ->
            FileInputStream(take.rbrawFile).use { fis ->
                val buf = ByteArray(1024 * 1024)
                var lastReported = 0L
                while (true) {
                    val n = fis.read(buf)
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    copiedTotal += n
                    if (copiedTotal - lastReported >= 8L * 1024L * 1024L || copiedTotal >= totalBytes) {
                        lastReported = copiedTotal
                        onProgress(copiedTotal, totalBytes)
                    }
                }
            }
        }

        // 2. Write time-synced WAV (reading sample rate / offset from .rbraw header when available)
        take.wavFile?.takeIf { it.exists() && it.length() > 44 }?.let { wav ->
            val header = readHeader(take.rbrawFile)
            val sr = header?.audioSampleRate?.coerceAtLeast(8000) ?: 48_000
            val ch = header?.audioChannels?.coerceIn(1, 2) ?: 2
            val bits = header?.audioBitsPerSample?.takeIf { it == 16 || it == 24 } ?: 16
            val offsetUs = header?.audioOffsetUs ?: take.audioOffsetUs
            writeDownloadFile(context, relPath, "${take.id}_synced.wav", "audio/wav") { out ->
                DngFrameExporter.writeSyncedWav(wav, out, offsetUs, sr, ch, bits)
            }
            copiedTotal += wav.length()
            onProgress(copiedTotal, totalBytes)
        }

        // 3. Copy take.json manifest if present
        val manifest = File(take.dir, "take.json")
        if (manifest.exists()) {
            writeDownloadFile(context, relPath, "take.json", "application/json") { out ->
                FileInputStream(manifest).use { it.copyTo(out) }
            }
        }

        // 4. Copy take.motion sidecar if present
        val motion = StabilizedMp4Exporter.motionFile(take)
        if (motion.exists() && motion.length() > 0L) {
            writeDownloadFile(context, relPath, motion.name, "application/octet-stream") { out ->
                FileInputStream(motion).use { it.copyTo(out) }
            }
        }

        return "Downloads/RawBoy Video/${take.id}"
    }

    /**
     * Exports every frame of [take] as uncompressed 16-bit Bayer CinemaDNG (`frame_XXXXXX.dng`) plus
     * `audio_synced.wav` into `Downloads/RawBoy Video/<take.id>_cDNG/`.
     */
    fun exportCinemaDngToDownloads(
        context: Context,
        take: TakeSummary,
        onProgress: (done: Int, total: Int) -> Unit,
    ): Pair<Int, String> {
        val ints = IntArray(20)
        val floats = FloatArray(66)
        val longs = LongArray(2)
        val strings = Array(2) { "" }
        val handle = RawVideoNative.readerOpen(take.rbrawFile.absolutePath, ints, floats, longs, strings)
        require(handle != 0L) { "Cannot open ${take.rbrawFile.name}" }

        try {
            val header = RbrawHeader.fromNative(ints, floats, longs, strings)
            val total = header.frameCount
            val relPath = "${Environment.DIRECTORY_DOWNLOADS}/RawBoy Video/${take.id}_cDNG"
            val raw16 = ByteBuffer.allocateDirect(header.cropWidth * header.cropHeight * 2)
                .order(ByteOrder.nativeOrder())
            val metaLongs = LongArray(3)
            val metaInts = IntArray(6)
            val metaFloats = FloatArray(10)

            var written = 0
            for (i in 0 until total) {
                RawVideoNative.readerReadFrame(handle, i, raw16, metaLongs, metaInts, metaFloats) ?: continue
                val meta = RbrawFrameMeta(
                    frameIndex = metaInts[0],
                    timestampNs = metaLongs[0],
                    exposureTimeNs = metaLongs[1],
                    frameDurationNs = metaLongs[2],
                    iso = metaInts[1],
                    postRawBoost = metaInts[2],
                    focusDistance = metaFloats[0],
                    blackLevel = floatArrayOf(metaFloats[1], metaFloats[2], metaFloats[3], metaFloats[4]),
                    asShotNeutral = floatArrayOf(metaFloats[5], metaFloats[6], metaFloats[7]),
                    noiseProfile = floatArrayOf(metaFloats[8], metaFloats[9]),
                    flags = metaInts[3],
                    shadingCols = metaInts[4],
                    shadingRows = metaInts[5],
                    shading = null,
                )
                val name = String.format(Locale.US, "frame_%06d.dng", i)
                writeDownloadFile(context, relPath, name, "image/x-adobe-dng") { out ->
                    BufferedOutputStream(out, 256 * 1024).use { bos ->
                        DngFrameExporter.writeDng(bos, header, meta, raw16)
                    }
                }
                written++
                onProgress(written, total)
            }

            take.wavFile?.takeIf { it.exists() && it.length() > 44 }?.let { wav ->
                writeDownloadFile(context, relPath, "audio_synced.wav", "audio/wav") { out ->
                    DngFrameExporter.writeSyncedWav(
                        srcWav = wav,
                        out = out,
                        audioOffsetUs = header.audioOffsetUs,
                        sampleRate = header.audioSampleRate,
                        channels = header.audioChannels,
                        bits = header.audioBitsPerSample,
                    )
                }
            }
            return written to "Downloads/RawBoy Video/${take.id}_cDNG"
        } finally {
            RawVideoNative.readerClose(handle)
        }
    }

    private fun readHeader(rbrawFile: File): RbrawHeader? {
        val ints = IntArray(20)
        val floats = FloatArray(66)
        val longs = LongArray(2)
        val strings = Array(2) { "" }
        val h = RawVideoNative.readerOpen(rbrawFile.absolutePath, ints, floats, longs, strings)
        if (h == 0L) return null
        return try {
            RbrawHeader.fromNative(ints, floats, longs, strings)
        } finally {
            RawVideoNative.readerClose(h)
        }
    }

    private fun writeDownloadFile(
        context: Context,
        relativePath: String,
        displayName: String,
        mimeType: String,
        writer: (OutputStream) -> Unit,
    ): Uri {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(MediaStore.Downloads.RELATIVE_PATH, relativePath)
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: error("MediaStore.Downloads insert failed for $displayName")
        try {
            resolver.openOutputStream(uri)?.use(writer)
                ?: error("Cannot open output stream for $uri")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri
        } catch (t: Throwable) {
            runCatching { resolver.delete(uri, null, null) }
            throw t
        }
    }
}
