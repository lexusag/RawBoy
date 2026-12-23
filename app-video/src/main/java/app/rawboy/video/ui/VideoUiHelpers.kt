package app.rawboy.video.ui

import app.rawboy.video.raw.RbrawFormat
import java.util.Locale

/** Composition guides drawn lightly over the viewfinder. */
enum class FrameGuide(val label: String) {
    OFF("Off"),
    THIRDS("3×3"),
    SCOPE_239("2.39:1");

    fun next(): FrameGuide = entries[(ordinal + 1) % entries.size]
}

/** A rectangle in pane pixels (origin top-left). */
data class FitRect(val left: Float, val top: Float, val width: Float, val height: Float) {
    val right: Float get() = left + width
    val bottom: Float get() = top + height
}

/** What the recording HUD says about sound: [label], and whether L/R level bars are worth showing ([metered]). */
data class AudioBadge(val label: String, val metered: Boolean)

/**
 * Pure UI formatting and coordinate helpers for RawBoy Video (kept free of Android framework
 * classes so every rule can be unit-tested on the JVM).
 */
object VideoUiHelpers {

    /**
     * Maps normalized viewfinder touch coordinates ([vx], [vy]) in `[0, 1]` (origin top-left on screen)
     * back to upright-portrait coordinates expected by `RawVideoCameraController.focusAt`, undoing
     * the clockwise quarter-turns applied by `ViewfinderRenderer.TurnProgram`.
     */
    fun unrotateTapPoint(vx: Float, vy: Float, displayTurns: Int): Pair<Float, Float> {
        val x = vx.coerceIn(0f, 1f)
        val y = vy.coerceIn(0f, 1f)
        return when (((displayTurns % 4) + 4) % 4) {
            1 -> y to (1f - x)
            2 -> (1f - x) to (1f - y)
            3 -> (1f - y) to x
            else -> x to y
        }
    }

    /** The other way round: where the upright-portrait point ([x], [y]) is on the turned viewfinder. */
    fun rotateToDisplay(x: Float, y: Float, displayTurns: Int): Pair<Float, Float> = unrotateTapPoint(x, y, -displayTurns)

    /** Formats a 0-based [frameIndex] at [fps] as cinema timecode `MM:SS:FF`. */
    fun formatTimecode(frameIndex: Int, fps: Int): String {
        val safeFps = fps.coerceAtLeast(1)
        val clamped = frameIndex.coerceAtLeast(0)
        val ff = clamped % safeFps
        val totalSec = clamped / safeFps
        val ss = totalSec % 60
        val mm = totalSec / 60
        return String.format(Locale.US, "%02d:%02d:%02d", mm, ss, ff)
    }

    /**
     * Compact summary shown on the Capture screen's Format pill (e.g. `4K · 24p · L10` or
     * `4K · 30p · C8 · SSD`).
     */
    fun formatSummary(
        crop: RbrawFormat.CropPreset,
        frameRate: RbrawFormat.FrameRate,
        lossless: Boolean,
        recordToSsd: Boolean,
        motionData: Boolean,
    ): String = formatSummary(
        crop = crop,
        frameRate = frameRate,
        codec = if (lossless) RbrawFormat.RecordingCodec.LOSSLESS10 else RbrawFormat.RecordingCodec.PACKED10,
        recordToSsd = recordToSsd,
        motionData = motionData,
    )

    fun formatSummary(
        crop: RbrawFormat.CropPreset,
        frameRate: RbrawFormat.FrameRate,
        codec: RbrawFormat.RecordingCodec,
        recordToSsd: Boolean,
        motionData: Boolean,
    ): String = buildString {
        append(crop.shortLabel)
        append(" · ")
        append(frameRate.label)
        append(" · ")
        append(codec.shortLabel)
        if (recordToSsd && !codec.isHardwareLog) append(" · SSD")
        if (motionData) append(" · GYRO")
    }

    /**
     * Where an upright [imageWidth] x [imageHeight] picture lands inside a [paneWidth] x [paneHeight] pane when the
     * viewfinder aspect-fits it after turning it [displayTurns] clockwise quarter turns (as `ViewfinderRenderer` draws
     * it). Centred; an empty image size fills the pane.
     */
    fun fittedRect(paneWidth: Float, paneHeight: Float, imageWidth: Int, imageHeight: Int, displayTurns: Int): FitRect {
        if (paneWidth <= 0f || paneHeight <= 0f || imageWidth <= 0 || imageHeight <= 0) {
            return FitRect(0f, 0f, paneWidth.coerceAtLeast(0f), paneHeight.coerceAtLeast(0f))
        }
        val odd = (((displayTurns % 4) + 4) % 4) % 2 == 1
        val iw = (if (odd) imageHeight else imageWidth).toFloat()
        val ih = (if (odd) imageWidth else imageHeight).toFloat()
        val scale = minOf(paneWidth / iw, paneHeight / ih)
        val w = iw * scale
        val h = ih * scale
        return FitRect((paneWidth - w) / 2f, (paneHeight - h) / 2f, w, h)
    }

    /**
     * Maps a touch at ([px], [py]) in pane pixels to normalized coordinates inside [rect] (the picture), clamped to
     * its edges, so a tap on a letterbox bar meters the nearest edge of the picture.
     */
    fun normalizeInRect(px: Float, py: Float, rect: FitRect): Pair<Float, Float> {
        val x = if (rect.width > 0f) ((px - rect.left) / rect.width).coerceIn(0f, 1f) else 0.5f
        val y = if (rect.height > 0f) ((py - rect.top) / rect.height).coerceIn(0f, 1f) else 0.5f
        return x to y
    }

    /**
     * The recording HUD's sound badge: RAW takes write a metered WAV ("WAV <mic>"), hardware Log MP4s encode AAC
     * without level metering, and either says MIC OFF when nothing is recorded ([source] "OFF", blank, or no
     * microphone permission).
     */
    fun audioBadge(hardwareLog: Boolean, source: String, micAllowed: Boolean): AudioBadge = when {
        !micAllowed || source.isBlank() || source == "OFF" -> AudioBadge("MIC OFF", metered = false)
        hardwareLog -> AudioBadge("AAC", metered = false)
        else -> AudioBadge("WAV $source", metered = true)
    }

    /** Short shutter label for the EXP chip: "EXP" for Auto, "180°" for an angle, "1/250" for a fixed time. */
    fun compactShutterLabel(preset: RbrawFormat.ShutterPreset, fps: Int): String {
        if (preset == RbrawFormat.ShutterPreset.AUTO) return "EXP"
        return preset.label(fps).substringBefore(" · ")
    }
}
