package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import java.util.Locale

@Composable
fun DiagnosticsDialog(
    reportText: String,
    benchmarkRunning: Boolean,
    benchmarkMBps: Double?,
    fuseBenchmarkMBps: Double?,
    onRunBenchmark: () -> Unit,
    ssdLabel: String?,
    ssdConnected: Boolean,
    ssdBenchmarkRunning: Boolean,
    ssdBenchmarkText: String?,
    ssdLiveMBps: Double?,
    ssdFallbackToPhone: Boolean,
    onSetSsdFallback: (Boolean) -> Unit,
    onRunSsdBenchmark: () -> Unit,
    onChooseSsd: () -> Unit,
    onShare: () -> Unit,
    onDismiss: () -> Unit,
) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(VideoColors.GraphiteSurface)
                .border(1.dp, VideoColors.Hairline, RoundedCornerShape(12.dp))
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "Hardware Probe & Bench",
                    color = VideoColors.PaperWhite,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                SmallIconButton(
                    icon = Icons.Filled.Close,
                    contentDescription = "Close",
                    onClick = onDismiss,
                )
            }

            HorizontalDivider(color = VideoColors.Hairline)

            // Everything under the title scrolls, so a landscape phone reaches the report and the SSD choices.
            Column(
                modifier = Modifier
                    .weight(1f, fill = false)
                    .verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ActionButton(
                        label = if (benchmarkRunning) "Benchmarking…" else "UFS Bench",
                        tone = ActionTone.PRIMARY,
                        enabled = !benchmarkRunning,
                        onClick = onRunBenchmark,
                        modifier = Modifier.weight(1f),
                    )
                    ActionButton(
                        label = "Share",
                        icon = Icons.Filled.Share,
                        tone = ActionTone.SECONDARY,
                        enabled = true,
                        onClick = onShare,
                    )
                }

                if (benchmarkMBps != null) {
                    val verdict = when {
                        benchmarkMBps >= 260.0 -> "4K L10 (~130 MB/s) & P10 (~240 MB/s) ready"
                        benchmarkMBps >= 145.0 -> "4K L10 (~130 MB/s) ready!"
                        else -> "Use 2K 2× Crop (~40 MB/s) for long takes"
                    }
                    val fuseNote = fuseBenchmarkMBps?.let { String.format(Locale.US, " · FUSE: %.0f MB/s", it) }.orEmpty()
                    Text(
                        text = String.format(Locale.US, "Direct /data: %.0f MB/s%s — %s", benchmarkMBps, fuseNote, verdict),
                        color = if (benchmarkMBps >= 145.0) VideoColors.HealthyGreen else VideoColors.SafelightAmber,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        lineHeight = 17.sp,
                    )
                }

                HorizontalDivider(color = VideoColors.Hairline)

                // External drive: the same sustained write as recording does, through the system's file access.
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (ssdLabel == null) {
                        ActionButton(
                            label = "Choose SSD folder…",
                            tone = ActionTone.SECONDARY,
                            enabled = true,
                            onClick = onChooseSsd,
                        )
                    } else {
                        ActionButton(
                            label = if (ssdBenchmarkRunning) "Testing SSD…" else "Test SSD (1 GB)",
                            tone = ActionTone.SECONDARY,
                            enabled = !ssdBenchmarkRunning && ssdConnected,
                            onClick = onRunSsdBenchmark,
                        )
                        Text(
                            text = if (ssdConnected) ssdLabel else "$ssdLabel (not plugged in)",
                            color = if (ssdConnected) VideoColors.AshMuted else VideoColors.SafelightAmber,
                            fontSize = 12.sp,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f),
                        )
                    }
                }
                if (ssdBenchmarkText != null) {
                    Text(
                        text = ssdBenchmarkText,
                        color = if (ssdBenchmarkRunning && ssdLiveMBps != null) VideoColors.SafelightAmber else VideoColors.PaperWhite,
                        fontSize = if (ssdBenchmarkRunning) 14.sp else 12.sp,
                        fontWeight = FontWeight.Medium,
                        fontFamily = if (ssdBenchmarkRunning) FontFamily.Monospace else FontFamily.Default,
                    )
                }
                if (ssdLabel != null) {
                    Text(
                        text = "If the SSD isn't plugged in",
                        color = VideoColors.AshMuted,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CompactChip(
                            label = "Record to phone",
                            selected = ssdFallbackToPhone,
                            enabled = true,
                            onClick = { onSetSsdFallback(true) },
                        )
                        CompactChip(
                            label = "Wait for it",
                            selected = !ssdFallbackToPhone,
                            enabled = true,
                            onClick = { onSetSsdFallback(false) },
                        )
                    }
                }

                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 320.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .background(VideoColors.InkBlack)
                        .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
                        .verticalScroll(rememberScrollState())
                        .padding(10.dp),
                ) {
                    Text(
                        text = reportText,
                        color = VideoColors.PaperWhite,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                        lineHeight = 15.sp,
                    )
                }
            }
            Spacer(Modifier.height(2.dp))
        }
    }
}
