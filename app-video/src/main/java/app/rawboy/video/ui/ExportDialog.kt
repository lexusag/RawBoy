package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.playback.ExportBitrate
import app.rawboy.video.playback.ExportResolution
import app.rawboy.video.playback.ExportSettings

/** Size, bitrate and stabilization of an MP4 export of [take]; Export starts it with [settings]. */
@Composable
fun ExportDialog(
    take: TakeSummary,
    settings: ExportSettings,
    stabilizeUnavailableReason: String?,
    onChange: (ExportSettings) -> Unit,
    onExport: () -> Unit,
    onDismiss: () -> Unit,
) {
    val longEdge = maxOf(take.width, take.height)
    val canStabilize = stabilizeUnavailableReason == null
    Dialog(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .clip(RoundedCornerShape(10.dp))
                .background(VideoColors.GraphiteSurface)
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text("Export MP4", color = VideoColors.PaperWhite, fontSize = 18.sp, fontWeight = FontWeight.Bold)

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

            Label("Stabilization")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                CompactChip("Off", selected = !settings.stabilize, enabled = true, onClick = { onChange(settings.copy(stabilize = false)) })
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
                    settings.stabilize -> "Grades first, then stabilizes from the gyro. Crops the picture to about 70% (88% for 4:3 Open Gate) and takes about twice as long."
                    else -> "Uses the gyro recorded with the take."
                },
                color = VideoColors.AshMuted,
                fontSize = 12.sp,
            )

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

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, androidx.compose.ui.Alignment.End),
            ) {
                CompactChip("Cancel", selected = false, enabled = true, onClick = onDismiss)
                CompactChip("Export", selected = true, enabled = true, onClick = onExport)
            }
        }
    }
}

@Composable
private fun Label(text: String) {
    Text(text, color = VideoColors.AshMuted, fontSize = 12.sp)
}
