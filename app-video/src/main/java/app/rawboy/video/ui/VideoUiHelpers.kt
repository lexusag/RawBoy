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
        if (motionData && !codec.isHardwareLog) append(" · GYRO")
    }
}
