package app.rawboy.raw

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.net.Uri
import app.rawboy.auto.analysis.NoiseLevel
import app.rawboy.export.DepthMap
import app.rawboy.gl.DetailTile
import app.rawboy.lens.LensInfo
import app.rawboy.retouch.SkinMask
import app.rawboy.gl.PixelRect
import app.rawboy.gl.PreviewImage
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * A decoded raw file held in native memory as linear Rec.2020 half floats,
 * white balanced for the as-shot illuminant and oriented for display.
 * JPEGs and HEICs are taken back to scene light by the decoder ([displayReferred]).
 */
class RawImage private constructor(private var handle: Long) : AutoCloseable {

    /** The photo's own size, also of a draft ([open]). */
    val width: Int = RawNative.fullWidth(handle)
    val height: Int = RawNative.fullHeight(handle)

    /** Decoded at half size without a demosaic: for small pictures ([createPreview], [createCopies]) only. */
    val isDraft: Boolean = RawNative.width(handle) != width

    val description: String = RawNative.describe(handle)

    /** Camera and exposure essentials for the editor's info line. */
    val shotInfo: ShotInfo = RawNative.shotInfo(handle).let {
        ShotInfo(RawNative.camera(handle), it[0], it[1], it[2], it[3], it[4])
    }

    /** ISO speed from the file's metadata, 0 if unknown. */
    val iso: Float = RawNative.iso(handle)

    /** DNG BaselineExposure in EV, already applied to the pixels; NaN if the file has none. */
    val baselineExposure: Float = RawNative.baselineExposure(handle)

    /** Pixel value of blown highlights (clipped in every channel), 0 if unknown (see DevelopParams.clipLevel). */
    val clipLevel: Float = RawNative.clipLevel(handle)

    /** Camera maker from the file's metadata, empty if unknown. */
    val make: String = RawNative.make(handle)

    /** A JPEG/HEIC, not a raw: rendered with `uDisplaySource` (see DevelopParams.displaySource). */
    val displayReferred: Boolean = RawNative.displayReferred(handle)

    /** As-shot white chromaticity, CIE 1931 xy. */
    val asShotWhite: DoubleArray = RawNative.asShotWhite(handle)

    /** Lens name and embedded lens corrections. */
    val lens: LensInfo = LensInfo.fromNative(
        RawNative.lensName(handle), width, height, RawNative.lensInfo(handle), RawNative.lensShading(handle),
    )

    /** Embedded depth map from a RawBoy Camera DNG (`"RBDP"` trailer), or `null` if the file has none. */
    val depth: DepthMap? = RawNative.depthInfo(handle).takeIf { it.size == 5 }?.let { info ->
        DepthMap(
            width = info[0],
            height = info[1],
            data = RawNative.depthData(handle),
            hardware = info[2] != 0,
            subjectDetected = info[3] != 0,
            focusDepth = info[4] / 65535f,
        )
    }

    /** Downscaled copy; [boostHighlights] makes it a bloom source (see RawNative.downsample). */
    fun createPreview(maxDimension: Int, boostHighlights: Boolean = false): PreviewImage {
        // A draft has no more than half the photo's pixels to give.
        val limit = if (isDraft) minOf(maxDimension, max(width, height) / 2) else maxDimension
        val scale = minOf(1.0, limit.toDouble() / max(width, height))
        val w = max(1, (width * scale).roundToInt())
        val h = max(1, (height * scale).roundToInt())
        val pixels = ByteBuffer.allocateDirect(w * h * BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
        synchronized(this) {
            check(handle != 0L) { "image closed" }
            RawNative.downsample(handle, w, h, pixels, boostHighlights)
        }
        return PreviewImage(w, h, pixels, width, height)
    }

    /**
     * Builds the [baseMaxDimension] base copy, [baseMaxDimension] highlight-boosted halo copy, and
     * [tailMaxDimension] highlight-boosted tail copy: base and halo share one pass over the full-resolution pixels,
     * the tail is its own (two passes instead of [createPreview]'s three; the same pixels).
     */
    fun createCopies(baseMaxDimension: Int, tailMaxDimension: Int): Triple<PreviewImage, PreviewImage, PreviewImage> {
        val baseScale = minOf(1.0, baseMaxDimension.toDouble() / max(width, height))
        val bw = max(1, (width * baseScale).roundToInt())
        val bh = max(1, (height * baseScale).roundToInt())
        val tailScale = minOf(1.0, tailMaxDimension.toDouble() / max(width, height))
        val tw = max(1, (width * tailScale).roundToInt())
        val th = max(1, (height * tailScale).roundToInt())
        val basePixels = ByteBuffer.allocateDirect(bw * bh * BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
        val haloPixels = ByteBuffer.allocateDirect(bw * bh * BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
        val tailPixels = ByteBuffer.allocateDirect(tw * th * BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
        synchronized(this) {
            check(handle != 0L) { "image closed" }
            RawNative.downsampleCopies(handle, bw, bh, basePixels, haloPixels, tw, th, tailPixels)
        }
        return Triple(
            PreviewImage(bw, bh, basePixels, width, height),
            PreviewImage(bw, bh, haloPixels, width, height),
            PreviewImage(tw, th, tailPixels, width, height),
        )
    }

    fun createTile(rect: PixelRect): DetailTile {
        val pixels = ByteBuffer.allocateDirect(rect.width * rect.height * BYTES_PER_PIXEL)
            .order(ByteOrder.nativeOrder())
        copyTile(rect.x, rect.y, rect.width, rect.height, pixels)
        return DetailTile(rect, pixels)
    }

    /** Copies a full-resolution region as tightly packed RGB half floats. */
    fun copyTile(x: Int, y: Int, w: Int, h: Int, out: ByteBuffer) = synchronized(this) {
        check(handle != 0L) { "image closed" }
        check(!isDraft) { "a draft has no full-size pixels" }
        RawNative.copyTile(handle, x, y, w, h, out)
    }

    /** Measures the photo's noise on the full-resolution pixels (~30 ms); [NoiseLevel.NONE] for JPEG/HEIC. */
    fun measureNoise(): NoiseLevel = synchronized(this) {
        check(handle != 0L) { "image closed" }
        RawNative.noiseLevel(handle).let { NoiseLevel(it[0], it[1]) }
    }

    /** Blemish candidates on [mask]: (x, y, radius, score) per spot, most obvious first. */
    fun detectBlemishes(mask: SkinMask): FloatArray = synchronized(this) {
        check(handle != 0L) { "image closed" }
        RawNative.detectBlemishes(handle, mask.data, mask.width, mask.height, mask.faceDiameterPx)
    }

    /** Patches only the sub-rectangle of [preview] covered by full-resolution [dirty], avoiding a full downsample. */
    fun patchPreview(preview: PreviewImage, dirty: PixelRect, boostHighlights: Boolean = false): PreviewImage {
        val ox = max(0, (dirty.x * preview.width) / max(width, 1) - 1)
        val oy = max(0, (dirty.y * preview.height) / max(height, 1) - 1)
        val x1 = minOf(preview.width, ((dirty.x + dirty.width) * preview.width + width - 1) / max(width, 1) + 1)
        val y1 = minOf(preview.height, ((dirty.y + dirty.height) * preview.height + height - 1) / max(height, 1) + 1)
        val ow = x1 - ox
        val oh = y1 - oy
        if (ow <= 0 || oh <= 0) return preview
        val sub = ByteBuffer.allocateDirect(ow * oh * BYTES_PER_PIXEL).order(ByteOrder.nativeOrder())
        synchronized(this) {
            check(handle != 0L) { "image closed" }
            RawNative.downsampleRegion(handle, preview.width, preview.height, ox, oy, ow, oh, sub, boostHighlights)
        }
        val totalBytes = preview.width * preview.height * BYTES_PER_PIXEL
        val out = ByteBuffer.allocateDirect(totalBytes).order(ByteOrder.nativeOrder())
        val prev = preview.pixels.duplicate()
        prev.position(0).limit(totalBytes)
        out.put(prev)
        val rowBytes = ow * BYTES_PER_PIXEL
        val rowTmp = ByteArray(rowBytes)
        sub.position(0)
        for (y in 0 until oh) {
            sub.get(rowTmp)
            out.position(((oy + y) * preview.width + ox) * BYTES_PER_PIXEL)
            out.put(rowTmp)
        }
        out.position(0)
        return PreviewImage(preview.width, preview.height, out, preview.fullWidth, preview.fullHeight)
    }

    /** Result of [syncHeal]: full-resolution dirty rectangle (null if nothing changed) and resolved sources in image fractions. */
    class SyncHealResult(val dirty: PixelRect?, val resolvedSources: List<Pair<Float, Float>>)

    /** Incremental unified polyline healing/cloning (mirrors Swift's RawImage.syncHeal). */
    fun syncHeal(spots: FloatArray, packedStrokes: FloatArray, strokeCount: Int, skin: SkinMask? = null): SyncHealResult {
        val dirty = IntArray(4)
        val resolved = synchronized(this) {
            check(handle != 0L) { "image closed" }
            val validSkin = skin?.takeIf { it.width >= 2 && it.height >= 2 }
            RawNative.syncHeal(
                handle, spots, packedStrokes,
                validSkin?.data,
                validSkin?.width ?: 0,
                validSkin?.height ?: 0,
                dirty,
            )
        }
        val rect = if (dirty[2] > 0 && dirty[3] > 0) PixelRect(dirty[0], dirty[1], dirty[2], dirty[3]) else null
        val w = max(width, 1).toFloat()
        val h = max(height, 1).toFloat()
        val n = minOf(resolved.size, strokeCount * 2)
        val sources = ArrayList<Pair<Float, Float>>(n / 2)
        var i = 0
        while (i + 1 < n) {
            sources.add((resolved[i] / w) to (resolved[i + 1] / h))
            i += 2
        }
        return SyncHealResult(rect, sources)
    }

    @Synchronized
    override fun close() {
        if (handle != 0L) {
            RawNative.close(handle)
            handle = 0L
        }
    }

    companion object {
        const val BYTES_PER_PIXEL = 6 // RGB, half float

        /**
         * [extraBlack]: black to take off beyond the file's black level, as a fraction of the white range (LibRaw
         * path only). RawBoy Camera passes its phone's value to match the phone's own rendering of black.
         * [black]: how a 2x2 per-site DNG black is taken off ([BlackFix]); the default is LibRaw's own handling.
         * [draft]: half size without a demosaic, two to four times faster; [RawImage.isDraft] says whether the file had one.
         */
        fun open(
            context: Context,
            uri: Uri,
            extraBlack: Float = 0f,
            black: BlackFix = BlackFix.LIBRAW,
            draft: Boolean = false,
        ): RawImage {
            val pfd = context.contentResolver.openFileDescriptor(uri, "r")
                ?: throw IOException("Cannot open $uri")
            val handle = pfd.use {
                if (platformDecoded(it.fileDescriptor)) openWithImageDecoder(context, uri, it.fd)
                else RawNative.open(it.fd, extraBlack, black.exact, black.pedestal, black.offset, black.clipPlateau, draft)
            }
            return RawImage(handle)
        }

        private val HEIF_BRANDS = setOf("heic", "heix", "heim", "heis", "hevc", "hevx", "mif1", "msf1")

        private val PNG_SIGNATURE = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)

        /** HEIC (an ISO base media file with a HEIF brand) or PNG: decoded by the platform, not by our native code. */
        private fun platformDecoded(fd: java.io.FileDescriptor): Boolean {
            val head = ByteArray(12)
            val n = try {
                android.system.Os.pread(fd, head, 0, head.size, 0)
            } catch (e: android.system.ErrnoException) {
                0
            }
            if (n < 12) return false
            val heif = String(head, 4, 4, Charsets.US_ASCII) == "ftyp" &&
                String(head, 8, 4, Charsets.US_ASCII) in HEIF_BRANDS
            return heif || head.copyOf(8).contentEquals(PNG_SIGNATURE)
        }

        /**
         * HEIC and PNG through the platform decoder (no HEVC decoder of our own), as linear extended sRGB half floats,
         * colour managed and already upright.
         */
        private fun openWithImageDecoder(context: Context, uri: Uri, fd: Int): Long {
            val linear = ColorSpace.get(ColorSpace.Named.LINEAR_EXTENDED_SRGB)
            val decoded = ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { d, _, _ ->
                d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                d.setTargetColorSpace(linear)
            }
            // Normally already RGBA_F16 in the linear space; otherwise drawing converts it.
            val bitmap = if (decoded.config == Bitmap.Config.RGBA_F16 && decoded.colorSpace == linear) decoded else {
                Bitmap.createBitmap(decoded.width, decoded.height, Bitmap.Config.RGBA_F16, true, linear).also {
                    Canvas(it).drawBitmap(decoded, 0f, 0f, null)
                    decoded.recycle()
                }
            }
            try {
                return RawNative.openBitmap(bitmap, fd)
            } finally {
                bitmap.recycle()
            }
        }
    }
}
