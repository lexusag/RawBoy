package app.rawboy.camera.timelapse

import android.content.Context
import android.text.format.Formatter
import app.rawboy.camera.i18n.Strings
import app.rawboy.camera.i18n.tr
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max

/** The words of a series' numbers. Port of iOS `IntervalText`. */
internal object IntervalText {
    /** "5 s"; a minute stays "60 s". */
    fun step(seconds: Int): String = tr("%s s", seconds)

    fun total(seconds: Int): String = when {
        seconds == 0 -> "∞"
        seconds < 3600 -> tr("%s min", seconds / 60)
        else -> tr("%s h", seconds / 3600)
    }

    fun name(f: IntervalFormat): String = if (f.isRaw) "RAW" else "JPEG"

    /** What it is good for. */
    fun about(f: IntervalFormat): String = if (f.isRaw) tr("For edits: night, sky") else tr("A finished photo for any app")

    /** "32 s", "2 min", "2 min 30 s". */
    fun length(seconds: Int): String =
        if (seconds < 60) step(seconds) else tr("%s min", seconds / 60) + if (seconds % 60 == 0) "" else " " + step(seconds % 60)

    /** A time that is left: "5 h 12 min", "7 min", "1:42". */
    fun span(seconds: Int): String = when {
        seconds >= 3600 -> tr("%s h %s min", seconds / 3600, seconds % 3600 / 60)
        seconds >= 120 -> tr("%s min", seconds / 60)
        else -> "%d:%02d".format(Locale.ROOT, seconds / 60, seconds % 60)
    }

    /** "≈ 3 min": how long an export takes. */
    fun time(seconds: Int): String = when {
        seconds < 60 -> tr("under 1 min")
        seconds >= 3600 -> "≈ " + span(seconds)
        else -> tr("≈ %s min", max(1, (seconds + 59) / 60))
    }

    fun size(context: Context, bytes: Long): String = Formatter.formatShortFileSize(context, bytes)

    /** "1 frame", "3600 frames", with the plural of the language in force. */
    fun frames(count: Int): String = frames(count, Strings.effective())

    internal fun frames(count: Int, language: String): String {
        if (language != "uk") return if (count == 1) "1 frame" else "$count frames"
        val tens = abs(count) % 100
        val ones = abs(count) % 10
        return when {
            ones == 1 && tens != 11 -> "$count кадр"
            ones in 2..4 && tens !in 12..14 -> "$count кадри"
            else -> "$count кадрів"
        }
    }
}
