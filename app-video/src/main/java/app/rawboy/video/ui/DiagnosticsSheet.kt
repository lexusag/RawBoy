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
import androidx.compose.material3.LinearProgressIndicator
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
import app.rawboy.video.diagnostics.VerdictItem
import app.rawboy.video.diagnostics.VerdictStatus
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
    probeRunning: Boolean,
    darkProbeRunning: Boolean,
    probeProgress: Float,
    probeStatus: String?,
    probeVerdicts: List<VerdictItem>,
    probeBundleReady: Boolean,
    probeIncludeSampleDng: Boolean,
    onToggleProbeIncludeSampleDng: (Boolean) -> Unit,
    onRunOnboardingProbe: () -> Unit,
    onCancelOnboardingProbe: () -> Unit,
    onRunDarkFrameProbe: () -> Unit,
    onShareOnboardingBundle: () -> Unit,
    onShare: () -> Unit,
    onDismiss: () -> Unit,
) {
    val busyProbe = probeRunning || darkProbeRunning
    Dialog(onDismissRequest = { if (!busyProbe) onDismiss() }) {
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
                    onClick = { if (!busyProbe) onDismiss() },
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
                // --- Phone / Chipset Onboarding Probe ---
                Text(
                    text = "Phone / Chipset Onboarding Probe",
                    color = VideoColors.PaperWhite,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(
                    text = "Point at a lit scene (~30-40 s). Actively tests RAW-only vs preview 3A, 24p/30p cadence, EGL/HEVC/AV1 encoders, audio/gyro clocks, and /data speed into one shareable .zip.",
                    color = VideoColors.AshMuted,
                    fontSize = 11.sp,
                    lineHeight = 15.sp,
                )
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (busyProbe) {
                        ActionButton(
                            label = "Cancel Probe",
                            tone = ActionTone.SECONDARY,
                            enabled = true,
                            onClick = onCancelOnboardingProbe,
                            modifier = Modifier.weight(1f),
                        )
                    } else {
                        ActionButton(
                            label = if (probeBundleReady) "Re-run Full Probe" else "Run Onboarding Probe",
                            tone = ActionTone.PRIMARY,
                            enabled = !benchmarkRunning && !ssdBenchmarkRunning,
                            onClick = onRunOnboardingProbe,
                            modifier = Modifier.weight(1f),
                        )
                    }
                    CompactChip(
                        label = if (probeIncludeSampleDng) "+ Sample DNG" else "Metadata only",
                        selected = probeIncludeSampleDng,
                        enabled = !busyProbe,
                        onClick = { onToggleProbeIncludeSampleDng(!probeIncludeSampleDng) },
                    )
                }

                if (busyProbe) {
                    LinearProgressIndicator(
                        progress = { probeProgress.coerceIn(0f, 1f) },
                        modifier = Modifier.fillMaxWidth(),
                        color = VideoColors.SafelightAmber,
                        trackColor = VideoColors.GraphiteRaised,
                    )
                }
                if (probeStatus != null) {
                    Text(
                        text = probeStatus,
                        color = if (busyProbe) VideoColors.SafelightAmber else VideoColors.AshMuted,
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                    )
                }

                if (probeVerdicts.isNotEmpty()) {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .background(VideoColors.InkBlack)
                            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
                            .padding(10.dp),
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        for (v in probeVerdicts) {
                            val badgeColor = when (v.status) {
                                VerdictStatus.PASS -> VideoColors.HealthyGreen
                                VerdictStatus.WARN -> VideoColors.SafelightAmber
                                VerdictStatus.FAIL -> VideoColors.WarningRed
                            }
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(6.dp),
                                verticalAlignment = Alignment.Top,
                            ) {
                                Text(
                                    text = v.status.name,
                                    color = badgeColor,
                                    fontFamily = FontFamily.Monospace,
                                    fontSize = 11.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                Text(
                                    text = "${v.area}: ${v.summary}",
                                    color = VideoColors.PaperWhite,
                                    fontSize = 11.sp,
                                    lineHeight = 15.sp,
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }

                if (probeBundleReady && !busyProbe) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        ActionButton(
                            label = "Share .zip Bundle",
                            icon = Icons.Filled.Share,
                            tone = ActionTone.PRIMARY,
                            enabled = true,
                            onClick = onShareOnboardingBundle,
                            modifier = Modifier.weight(1f),
                        )
                        ActionButton(
                            label = "+ Dark Frame",
                            tone = ActionTone.SECONDARY,
                            enabled = true,
                            onClick = onRunDarkFrameProbe,
                        )
                    }
                    Text(
                        text = "Tip: cover the lens tightly before tapping + Dark Frame to measure true sensor black offsets and read noise.",
                        color = VideoColors.AshMuted,
                        fontSize = 11.sp,
                        lineHeight = 15.sp,
                    )
                }

                HorizontalDivider(color = VideoColors.Hairline)

                // --- Quick Storage Benchmark & Text Share ---
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ActionButton(
                        label = if (benchmarkRunning) "Benchmarking…" else "UFS Bench",
                        tone = ActionTone.SECONDARY,
                        enabled = !benchmarkRunning && !busyProbe,
                        onClick = onRunBenchmark,
                        modifier = Modifier.weight(1f),
                    )
                    ActionButton(
                        label = "Share Text",
                        icon = Icons.Filled.Share,
                        tone = ActionTone.SECONDARY,
                        enabled = !busyProbe,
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
                            enabled = !busyProbe,
                            onClick = onChooseSsd,
                        )
                    } else {
                        ActionButton(
                            label = if (ssdBenchmarkRunning) "Testing SSD…" else "Test SSD (1 GB)",
                            tone = ActionTone.SECONDARY,
                            enabled = !ssdBenchmarkRunning && ssdConnected && !busyProbe,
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
