package app.rawboy.develop

import app.rawboy.export.DateStamp
import app.rawboy.export.DateStampStyle
import app.rawboy.export.FilmFrameColor
import app.rawboy.export.FilmFrameStyle
import app.rawboy.export.Pentax645Frame
import app.rawboy.export.Pentax645Info
import app.rawboy.export.PhotoFrame
import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.abs

/**
 * The film frame or the date stamp over a finished photo, as RawBoy Camera shot it or as its editor added it: every text in it is
 * settled already, so it looks the same whatever the camera's settings are by then. The preview lays it over the photo
 * ([app.rawboy.export.ImprintOverlay]), an export draws it at the file's own size; not in presets or sidecars. Port of Swift's
 * `Imprint.swift`.
 */
data class Imprint(val content: Content, val on: Boolean = true) {
    sealed interface Content {
        data class Date(val text: String, val style: DateStampStyle) : Content
        data class Frame(val info: Pentax645Info) : Content
    }

    /** What the camera's settings call it. */
    val kind: PhotoFrame
        get() = when (content) {
            is Content.Date -> PhotoFrame.DATE_STAMP
            is Content.Frame -> if (content.info.style == FilmFrameStyle.CONTAX_645) PhotoFrame.CONTAX_645 else PhotoFrame.PENTAX_645
        }

    /** An automatic colour that still has to be picked from the photo ([settled]). */
    val isUnsettled: Boolean get() = content is Content.Frame && content.info.autoColor && content.info.ledOverride == null

    /** With its automatic colour picked, once: it doesn't change with every edit after that. [led] null: the photo has no clear colour. */
    fun settled(led: Triple<Float, Float, Float>?): Imprint =
        if (content is Content.Frame) copy(content = Content.Frame(content.info.copy(ledOverride = led, autoColor = false))) else this

    /**
     * Draws it over the rows [[y], [y] + [rows]) of a [width] x [height] picture, in place. [scratch] gives an array of at least as
     * many values as it is asked for; the caller keeps it from band to band.
     */
    fun draw(band: ShortArray, width: Int, height: Int, y: Int, rows: Int, monochrome: Boolean, scratch: (Int) -> ShortArray = ::ShortArray) {
        when (content) {
            is Content.Date -> DateStamp.imprint(band, width, height, y, rows, content.text, monochrome, content.style)
            is Content.Frame -> {
                val count = width * rows * 3
                val photo = scratch(count)
                System.arraycopy(band, 0, photo, 0, count)
                Pentax645Frame.coverBand(photo, band, Pentax645Frame.layout(width, height, content.info.style), y, rows, monochrome, content.info)
            }
        }
    }

    // ---- JSON ----

    fun toJson(): JSONObject {
        val o = JSONObject()
        when (content) {
            is Content.Date -> o.put("date", JSONObject().put("text", content.text).put("style", content.style.name))
            is Content.Frame -> o.put("frame", content.info.toJson())
        }
        return o.put("on", on)
    }

    companion object {
        private const val MAX_TEXT = 24

        /** null when it isn't one, or holds what no camera writes. */
        fun parse(value: Any?): Imprint? {
            val o = value as? JSONObject ?: return null
            val content = o.optJSONObject("date")?.let { d ->
                val text = d.opt("text") as? String ?: return null
                if (text.length > MAX_TEXT) return null
                Content.Date(text, DateStampStyle.entries.firstOrNull { it.name == d.opt("style") } ?: DateStampStyle.CLASSIC)
            } ?: Content.Frame(info(o.optJSONObject("frame") ?: return null) ?: return null)
            return Imprint(content, o.opt("on") != false)
        }

        private fun Pentax645Info.toJson(): JSONObject = JSONObject().apply {
            // A value the camera didn't know is kept as 0: the frame shows dashes for it.
            fun number(k: String, v: Number?) {
                if (v != null) put(k, v.toString().toDouble().takeIf { it.isFinite() } ?: 0.0)
            }
            frameNumber?.let { put("frameNumber", it) }
            mode?.let { put("mode", it) }
            number("exposureTime", exposureTime)
            number("fNumber", fNumber)
            number("compensationEv", compensationEv)
            spotMetered?.let { put("spotMetered", it) }
            number("focalLengthMm", focalLengthMm)
            number("iso", iso)
            date?.let { put("date", it) }
            time?.let { put("time", it) }
            dateTime?.let { put("dateTime", it) }
            put("flipped", flipped)
            fieldOrder?.let { put("fieldOrder", JSONArray(it)) }
            put("color", color.name)
            ledOverride?.let { l -> put("led", JSONArray(l.toList().map { Masks.num(it) })) }
            put("autoColor", autoColor)
            put("matchColor", matchColor)
            put("style", style.name)
        }

        private fun info(o: JSONObject): Pentax645Info? {
            var ok = true
            fun number(k: String): Double? = (o.opt(k) as? Number)?.toDouble()?.also { if (!it.isFinite() || abs(it) >= 1e7) ok = false }
            fun text(k: String): String? = (o.opt(k) as? String)?.also { if (it.length > MAX_TEXT) ok = false }
            val order = o.optJSONArray("fieldOrder")?.let { a -> (0 until minOf(a.length(), 33)).map { a.optString(it) } }
            val led = o.optJSONArray("led")?.let { a -> (0 until a.length()).map { a.optDouble(it).toFloat() } }
            val time = number("exposureTime")
            val info = Pentax645Info(
                frameNumber = number("frameNumber")?.toInt(), mode = text("mode"), exposureTime = time, fNumber = number("fNumber"),
                compensationEv = number("compensationEv")?.toFloat(), spotMetered = o.opt("spotMetered") as? Boolean,
                focalLengthMm = number("focalLengthMm"), iso = number("iso"), date = text("date"), time = text("time"), dateTime = text("dateTime"),
                flipped = o.opt("flipped") == true, fieldOrder = order,
                color = FilmFrameColor.entries.firstOrNull { it.name == o.opt("color") } ?: FilmFrameColor.AMBER,
                ledOverride = led?.takeIf { it.size == 3 }?.let { Triple(it[0], it[1], it[2]) },
                autoColor = o.opt("autoColor") == true, matchColor = o.opt("matchColor") == true,
                style = FilmFrameStyle.entries.firstOrNull { it.name == o.opt("style") } ?: FilmFrameStyle.PENTAX_645,
            )
            if (led != null && (led.size != 3 || led.any { it !in 0f..1f })) ok = false
            if (time != null && time != 0.0 && time !in 1e-6..1e6) ok = false
            if ((order?.size ?: 0) > 32) ok = false
            return if (ok) info else null
        }
    }
}

/** What a film frame or a date stamp can say of a shot. Unknown: null. */
data class ImprintFacts(
    /** "YYYY:MM:DD HH:MM:SS" where the photo was taken, as EXIF has it: another time zone later doesn't change it. */
    val date: String? = null,
    val frameNumber: Int? = null,
    /** "FILM", "LOOK", "BW". */
    val mode: String? = null,
    /** 0: the camera didn't say, and the frame shows dashes. */
    val exposureTime: Double? = null,
    val fNumber: Double? = null,
    /** 35 mm equivalent. */
    val focalLength: Double? = null,
    val iso: Double? = null,
    val compensationEv: Float? = null,
    val spotMetered: Boolean? = null,
) {
    /** When it was taken, for this phone's calendar. */
    val day: Long? get() = DateStamp.parseExifDate(date)

    fun toJson(): JSONObject = JSONObject().apply {
        fun number(k: String, v: Number?) {
            if (v != null) put(k, v.toString().toDouble().takeIf { it.isFinite() } ?: 0.0)
        }
        date?.let { put("date", it) }
        frameNumber?.let { put("frameNumber", it) }
        mode?.let { put("mode", it) }
        number("exposureTime", exposureTime)
        number("fNumber", fNumber)
        number("focalLength", focalLength)
        number("iso", iso)
        number("compensationEv", compensationEv)
        spotMetered?.let { put("spotMetered", it) }
    }

    companion object {
        fun parse(value: Any?): ImprintFacts? {
            val o = value as? JSONObject ?: return null
            fun number(k: String) = (o.opt(k) as? Number)?.toDouble()?.takeIf { it.isFinite() && abs(it) < 1e7 }
            fun text(k: String) = (o.opt(k) as? String)?.take(24)
            return ImprintFacts(
                text("date"), number("frameNumber")?.toInt(), text("mode"), number("exposureTime"), number("fNumber"), number("focalLength"),
                number("iso"), number("compensationEv")?.toFloat(), o.opt("spotMetered") as? Boolean,
            )
        }

        /** [timeMs] as EXIF writes it. */
        fun text(timeMs: Long): String =
            java.text.SimpleDateFormat("yyyy:MM:dd HH:mm:ss", java.util.Locale.ROOT).format(java.util.Date(timeMs))
    }
}
