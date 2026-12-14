package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import app.rawboy.rawvideo.VideoDenoise
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.playback.ExportBitrate
import app.rawboy.video.playback.ExportResolution
import app.rawboy.video.playback.ExportSettings
import app.rawboy.video.raw.RbrawFormat

/** Size, bitrate, denoise and stabilization of an MP4 export of [take]; Export starts it with [settings]. */
@Composable
fun ExportDialog(
    take: TakeSummary,
    settings: ExportSettings,
    stabilizeUnavailableReason: String?,
    onChange: (ExportSettings) -> Unit,
    onExport: () -> Unit,
    onDismiss: () -> Unit,
    stabilizeNote: String? = null,
) = ExportDialog(
    subtitle = "${take.id} · ${take.width}×${take.height} · ${
        RbrawFormat.formatDuration(take.durationSec.toLong())
    } @ ${take.targetFps}p",
    longEdge = maxOf(take.width, take.height),
    settings = settings,
    stabilizeUnavailableReason = stabilizeUnavailableReason,
    onChange = onChange,
    onExport = onExport,
    onDismiss = onDismiss,
    stabilizeNote = stabilizeNote,
    canDenoise = true,
)

/** The same choices for any source: [subtitle] names it, [longEdge] (pixels) limits the sizes offered. */
@Composable
fun ExportDialog(
    subtitle: String,
    longEdge: Int,
    settings: ExportSettings,
    stabilizeUnavailableReason: String?,
    onChange: (ExportSettings) -> Unit,
    onExport: () -> Unit,
    onDismiss: () -> Unit,
    /** Replaces the usual explanation while Stabilization is on (stabilizing from the picture, without gyro data). */
    stabilizeNote: String? = null,
    /** Offers Denoise: RAW takes only (a recorded clip was denoised by the phone). */
    canDenoise: Boolean = false,
) {
    val canStabilize = stabilizeUnavailableReason == null
    Dialog(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(VideoColors.GraphiteSurface)
                .border(1.dp, VideoColors.Hairline, RoundedCornerShape(12.dp))
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text("Export MP4", color = VideoColors.PaperWhite, fontSize = 18.sp, fontWeight = FontWeight.SemiBold)
                Text(
                    text = subtitle,
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
            }

            HorizontalDivider(color = VideoColors.Hairline)

            // The choices scroll; the title and the Cancel / Export row stay put (a landscape phone is ~360 dp tall).
            Column(
                modifier = Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label("Size")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (r in ExportResolution.entries) {
                            CompactChip(
                                label = r.label,
                                selected = settings.resolution == r,
                                enabled = ExportSettings.fits(r, longEdge),
                                onClick = { onChange(settings.copy(resolution = r)) },
                            )
                        }
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label("Bitrate")
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        for (b in ExportBitrate.entries) {
                            CompactChip(
                                label = "${b.label} · ${ExportSettings.bitrateMbps(settings.resolution, b)} Mbit/s",
                                selected = settings.bitrate == b,
                                enabled = true,
                                onClick = { onChange(settings.copy(bitrate = b)) },
                            )
                        }
                    }
                }

                if (canDenoise) {
                    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        Label("Denoise")
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            for (level in VideoDenoise.Level.entries) {
                                CompactChip(
                                    label = level.label,
                                    selected = settings.denoise == level,
                                    enabled = true,
                                    onClick = { onChange(settings.copy(denoise = level)) },
                                )
                            }
                        }
                        Text(
                            text = when (settings.denoise) {
                                VideoDenoise.Level.OFF -> "The sensor's noise as recorded."
                                VideoDenoise.Level.AUTO -> "Evens out noise from frame to frame where the picture holds still, and colour blotches everywhere. Follows each frame's measured noise, so clean low-ISO takes stay as they are."
                                VideoDenoise.Level.STRONG -> "More of the same, for night takes: a still picture keeps about 30% of its noise instead of 40%, with a little more softening."
                            },
                            color = VideoColors.AshMuted,
                            fontSize = 12.sp,
                            lineHeight = 17.sp,
                        )
                    }
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label("Stabilization")
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        CompactChip(
                            "Off",
                            selected = !settings.stabilize,
                            enabled = true,
                            onClick = { onChange(settings.copy(stabilize = false)) },
                        )
                        CompactChip(
                            "On",
                            selected = settings.stabilize && canStabilize,
                            enabled = canStabilize,
                            onClick = { onChange(settings.copy(stabilize = true)) },
                        )
                    }
                    Text(
                        text = when {
                            stabilizeUnavailableReason != null -> stabilizeUnavailableReason
                            settings.stabilize && stabilizeNote != null -> stabilizeNote
                            settings.stabilize -> "Grades first, then stabilizes from the gyro. Keeps 70–90% of the picture (calmer takes keep more; 88% for Open Gate 4:3, the best choice for stabilized takes) and takes about twice as long."
                            stabilizeNote != null -> "No gyro data with this take: stabilizes from the picture."
                            else -> "Uses the gyro recorded with the take."
                        },
                        color = VideoColors.AshMuted,
                        fontSize = 12.sp,
                        lineHeight = 17.sp,
                    )
                }

                Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Label("Rotation")
                    Row(
                        modifier = Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        val options = listOf(0 to "Auto", 270 to "90° CCW", 90 to "90° CW", 180 to "180°")
                        for ((deg, label) in options) {
                            CompactChip(
                                label = label,
                                selected = settings.extraRotationDeg == deg,
                                enabled = true,
                                onClick = { onChange(settings.copy(extraRotationDeg = deg)) },
                            )
                        }
                    }
                }
            }

            HorizontalDivider(color = VideoColors.Hairline)

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
            ) {
                ActionButton("Cancel", tone = ActionTone.GHOST, onClick = onDismiss)
                ActionButton("Export", tone = ActionTone.PRIMARY, onClick = onExport)
            }
        }
    }
}

@Composable
private fun Label(text: String) {
    Text(text, color = VideoColors.AshMuted, fontSize = 12.sp, fontWeight = FontWeight.Medium)
}
