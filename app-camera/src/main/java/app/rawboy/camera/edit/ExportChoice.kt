package app.rawboy.camera.edit

import android.content.Context
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.export.ExportFormat
import app.rawboy.export.ExportSettings
import app.rawboy.export.HeicSupport
import app.rawboy.export.JpegEncoder
import java.security.MessageDigest
import java.util.Locale
import kotlin.math.max
import kotlin.math.roundToInt

/** What the Export sheet was set to; it opens with the last one. Port of iOS `ExportChoice`. */
internal data class ExportChoice(
    val format: Format = Format.JPEG,
    val quality: Int = 90,
    val side: Side = Side.FULL,
    val location: Boolean = false,
) {
    enum class Format(val title: String, val file: ExportFormat?) {
        JPEG("JPEG", ExportFormat.JPEG),
        HEIC("HEIC", ExportFormat.HEIC),
        PNG("PNG", ExportFormat.PNG),
        TIFF("TIFF", ExportFormat.TIFF),

        /** The RAW file itself with the edits in an XMP file beside it, for RawBoy on a computer. */
        RAW("RAW + edits", null),
        ;

        val isLossy: Boolean get() = file?.isLossy ?: false

        companion object {
            fun offered(raw: Boolean, heic: Boolean = HeicSupport.available): List<Format> =
                entries.filter { (it != HEIC || heic) && (it != RAW || raw) }
        }
    }

    enum class Side(val pixels: Int?) {
        FULL(null),
        LARGE(3000),
        MEDIUM(2048),
        SMALL(1280),
        ;

        /** What a photo of [width] x [height] becomes; a smaller one stays as it is. */
        fun size(width: Int, height: Int): Pair<Int, Int> {
            val long = max(width, height)
            val to = pixels?.takeIf { it < long } ?: return width to height
            return (width * to.toDouble() / long).roundToInt().coerceAtLeast(1) to (height * to.toDouble() / long).roundToInt().coerceAtLeast(1)
        }

        companion object {
            /** The sizes that make a photo of this size smaller, and the whole one. */
            fun offered(width: Int, height: Int): List<Side> = entries.filter { it.pixels == null || it.pixels < max(width, height) }
        }
    }

    /** What tells two copies of the same photo apart: a quality that isn't used doesn't. */
    val signature: String get() = "${format.name}|${if (format.isLossy) quality else 0}|${side.name}|$location"

    fun settings(camera: CameraSettings): ExportSettings = ExportSettings(
        format = requireNotNull(format.file),
        jpegQuality = quality,
        tiffBits = 16,
        jpegEncoder = JpegEncoder.JPEGLI,
        maxLongSide = side.pixels,
        downscaleSharpen = CameraSettings.SMALL_SHARPEN,
        hdrGainMap = camera.hdrGainMap,
        keepLocation = location,
        phoneTimeZone = true,
    )

    /** A file without edits is good as it is when it is what these settings ask for. */
    fun suits(extension: String): Boolean = side == Side.FULL && quality >= UNTOUCHED_QUALITY && when (extension.lowercase(Locale.ROOT)) {
        "jpg", "jpeg" -> format == Format.JPEG
        "heic", "heif" -> format == Format.HEIC
        else -> false
    }

    companion object {
        /** Whether a photo with this long side is as large as its RAW gives it: not when the camera saved it smaller, or it can't be told. */
        fun isWhole(longSide: Int?): Boolean = longSide != null && longSide != CameraSettings.SMALL_LONG_SIDE

        const val MIN_QUALITY = 50
        private const val UNTOUCHED_QUALITY = 90
        private const val PREFS = "photo_editor"

        fun load(context: Context): ExportChoice {
            val p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            return ExportChoice(
                Format.entries.firstOrNull { it.name == p.getString("exportFormat", null) } ?: Format.JPEG,
                p.getInt("exportQuality", 90).coerceIn(MIN_QUALITY, 100),
                Side.entries.firstOrNull { it.name == p.getString("exportSide", null) } ?: Side.FULL,
                p.getBoolean("exportLocation", false),
            )
        }

        fun save(context: Context, choice: ExportChoice) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString("exportFormat", choice.format.name)
                .putInt("exportQuality", choice.quality)
                .putString("exportSide", choice.side.name)
                .putBoolean("exportLocation", choice.location)
                .apply()
        }
    }
}

/** Which copies were already saved, so that the same photo with the same edits and settings isn't saved twice. */
internal class SavedCopies(context: Context) {
    private val prefs = context.getSharedPreferences("export_copies", Context.MODE_PRIVATE)

    /** [edit]: the photo's edit as it is kept, null without one. */
    fun key(item: GalleryItemGroup, edit: String?, choice: ExportChoice): String {
        val hash = MessageDigest.getInstance("SHA-256").digest("${edit.orEmpty()}\n${choice.signature}".toByteArray())
        return PhotoEditStore.key(item) + "|" + hash.take(12).joinToString("") { "%02x".format(Locale.ROOT, it) }
    }

    operator fun get(key: String): String? = prefs.getString(key, null)

    operator fun set(key: String, uri: String?) = prefs.edit().putString(key, uri).apply()
}

/** A photo's edits as the XMP file beside it that RawBoy on a computer opens (`rawboy:Develop`). Port of iOS `DevelopSidecar`. */
internal object DevelopSidecar {
    fun text(editsJson: String): String =
        """
        <?xpacket begin="${'\uFEFF'}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="RawBoy">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:rawboy="http://ns.rawboy.app/1.0/"
           rawboy:Develop="@"/>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>

        """.trimIndent().replace("@", escape(editsJson))

    /** The name that belongs to a DNG called [photo]. */
    fun name(photo: String): String = photo.substringBeforeLast('.') + ".xmp"

    private fun escape(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;").replace("'", "&apos;")
}
