package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.raw.RbrawFormat
import java.util.Locale

@Composable
fun ClipsScreen(
    takes: List<TakeSummary>,
    ssdTakes: List<TakeSummary>,
    /** The drive folder ("T7/RawBoy"), or null before one is chosen. */
    ssdLabel: String?,
    ssdConnected: Boolean,
    ssdFreeBytes: Long,
    availableBytes: Long,
    exportStatus: String?,
    onBack: () -> Unit,
    onPlay: (TakeSummary) -> Unit,
    onExportMp4: (TakeSummary) -> Unit,
    onExportRaw: (TakeSummary) -> Unit,
    onShare: (TakeSummary) -> Unit,
    onDelete: (TakeSummary) -> Unit,
    onCopyToPhone: (TakeSummary) -> Unit,
    onChooseSsd: () -> Unit,
) {
    val busy = exportStatus != null

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding(),
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(VideoColors.GraphiteSurface)
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    CompactChip(label = "← Camera", selected = false, enabled = !busy, onClick = onBack)
                    Text(
                        text = "RAW Takes (${takes.size + ssdTakes.size})",
                        color = VideoColors.PaperWhite,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Text(
                    text = String.format(Locale.US, "%.1f GB free", availableBytes / (1024.0 * 1024.0 * 1024.0)),
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
            }
            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            SsdBar(
                label = ssdLabel,
                connected = ssdConnected,
                freeBytes = ssdFreeBytes,
                enabled = !busy,
                onChoose = onChooseSsd,
            )
            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            if (exportStatus != null) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth()
                        .background(VideoColors.GraphiteRaised)
                        .padding(horizontal = 14.dp, vertical = 10.dp),
                ) {
                    Text(
                        text = exportStatus,
                        color = VideoColors.SafelightAmber,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
            }

            val all = ssdTakes + takes
            if (all.isEmpty()) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Column(horizontalAlignment = Alignment.CenterHorizontally) {
                        Text("No RAW takes yet", color = VideoColors.PaperWhite, fontSize = 16.sp, fontWeight = FontWeight.Medium)
                        Spacer(Modifier.height(6.dp))
                        Text(
                            "Shoot a RAW clip to inspect and export it here.",
                            color = VideoColors.AshMuted,
                            fontSize = 13.sp,
                        )
                    }
                }
            } else {
                LazyColumn(
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    items(all, key = { it.key }) { take ->
                        TakeCard(
                            take = take,
                            enabled = !busy,
                            onPlay = { onPlay(take) },
                            onExportMp4 = { onExportMp4(take) },
                            onExportRaw = { onExportRaw(take) },
                            onShare = { onShare(take) },
                            onDelete = { onDelete(take) },
                            onCopyToPhone = { onCopyToPhone(take) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun TakeCard(
    take: TakeSummary,
    enabled: Boolean,
    onPlay: () -> Unit,
    onExportMp4: () -> Unit,
    onExportRaw: () -> Unit,
    onShare: () -> Unit,
    onDelete: () -> Unit,
    onCopyToPhone: () -> Unit,
) {
    val sizeMb = take.totalBytes / (1024.0 * 1024.0)
    val dropColor = if (take.droppedFrames > 0) VideoColors.WarningRed else VideoColors.HealthyGreen

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(VideoColors.GraphiteSurface)
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(10.dp))
            .clickable(enabled = enabled, onClick = onPlay)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = if (take.onSsd) "SSD · ${take.id}" else take.id,
                color = VideoColors.PaperWhite,
                fontFamily = FontFamily.Monospace,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = String.format(Locale.US, "%.1f MB", sizeMb),
                color = VideoColors.SafelightAmber,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
            )
        }

        Text(
            text = "${take.lensLabel} · ${take.width}×${take.height} · ${
                RbrawFormat.formatDuration(take.durationSec.toLong())
            } (${take.frameCount}f @ ${String.format(Locale.US, "%.2f", take.actualFps)} fps)",
            color = VideoColors.PaperWhite,
            fontSize = 13.sp,
        )

        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(
                text = "${take.droppedFrames} drops",
                color = dropColor,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
            Text(
                text = if (take.hasAudio) {
                    String.format(Locale.US, "WAV %+.1f ms", take.audioOffsetUs / 1000.0)
                } else "No audio",
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
            if (!take.maxTemperatureC.isNaN()) {
                Text(
                    text = String.format(Locale.US, "max %.0f°C", take.maxTemperatureC),
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
            }
            if (take.avgWriteMBps > 1.0) {
                Text(
                    text = String.format(Locale.US, "%.0f MB/s", take.avgWriteMBps),
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            CompactChip(label = "Play", selected = true, enabled = enabled, onClick = onPlay)
            if (take.onSsd) {
                // Exports run on phone takes; on a computer the web page exports straight from the drive.
                CompactChip(label = "Copy to phone", selected = false, enabled = enabled, onClick = onCopyToPhone)
            } else {
                CompactChip(label = "MP4", selected = false, enabled = enabled, onClick = onExportMp4)
                CompactChip(label = "Downloads", selected = false, enabled = enabled, onClick = onExportRaw)
                CompactChip(label = "Share", selected = false, enabled = enabled, onClick = onShare)
            }
            CompactChip(label = "Delete", selected = false, enabled = enabled, onClick = onDelete)
        }
    }
}

/** Which drive folder takes go to, its free space, and the button to pick another. */
@Composable
private fun SsdBar(
    label: String?,
    connected: Boolean,
    freeBytes: Long,
    enabled: Boolean,
    onChoose: () -> Unit,
) {
    val text = when {
        label == null -> "External SSD: none chosen. Plug in an exFAT drive and choose a folder on it."
        !connected -> "SSD $label: not plugged in"
        freeBytes >= 0 -> String.format(Locale.US, "SSD %s · %.1f GB free", label, freeBytes / (1024.0 * 1024.0 * 1024.0))
        else -> "SSD $label"
    }
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(VideoColors.GraphiteSurface)
            .padding(horizontal = 14.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = text,
            color = if (label != null && !connected) VideoColors.SafelightAmber else VideoColors.AshMuted,
            fontSize = 12.sp,
            modifier = Modifier.weight(1f),
        )
        CompactChip(label = if (label == null) "Choose SSD…" else "Change", selected = false, enabled = enabled, onClick = onChoose)
    }
}
