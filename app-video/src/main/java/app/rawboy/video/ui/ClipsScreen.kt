package app.rawboy.video.ui

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.playback.VideoClip
import app.rawboy.video.playback.VideoClipRules
import app.rawboy.video.raw.RbrawFormat
import java.util.Locale

private const val CARD_WARM_C = 40f

/** Hardware Log clips are ordinary MP4s, saved where other video apps look, listed under Videos. */
private const val LOG_CLIPS_NOTE =
    "Log HEVC / AV1 clips and graded exports are MP4s in Movies/RawBoy Video: tap one under Videos to grade it, " +
        "or open any other video with Open video."

@Composable
fun ClipsScreen(
    takes: List<TakeSummary>,
    ssdTakes: List<TakeSummary>,
    /** The drive folder ("T7/RawBoy"), or null before one is chosen. */
    ssdLabel: String?,
    ssdConnected: Boolean,
    ssdFreeBytes: Long,
    ssdFallbackToPhone: Boolean,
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
    /** Opens Send to PC (copy RAW takes over Wi-Fi). */
    onSendToPc: () -> Unit = {},
    /** MP4s in Movies/RawBoy Video. */
    videos: List<VideoClip> = emptyList(),
    onOpenVideo: (VideoClip) -> Unit = {},
    /** Opens the system picker for any video. */
    onPickVideo: () -> Unit = {},
    /** Owned by the caller so the scroll position survives opening a clip and coming back. */
    listState: LazyListState = rememberLazyListState(),
) {
    val busy = exportStatus != null
    var pendingDelete by remember { mutableStateOf<TakeSummary?>(null) }

    BackHandler(enabled = !busy) { onBack() }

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
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    ActionButton(
                        label = "Camera",
                        icon = Icons.AutoMirrored.Filled.ArrowBack,
                        tone = ActionTone.SECONDARY,
                        enabled = !busy,
                        onClick = onBack,
                    )
                    Text(
                        text = "Clips (${takes.size + ssdTakes.size + videos.size})",
                        color = VideoColors.PaperWhite,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Row(
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (takes.isNotEmpty() || ssdTakes.isNotEmpty()) {
                        ActionButton(
                            label = "Send to PC",
                            tone = ActionTone.PRIMARY,
                            enabled = !busy,
                            onClick = onSendToPc,
                        )
                    }
                    Text(
                        text = String.format(Locale.US, "%.1f GB free", availableBytes / (1024.0 * 1024.0 * 1024.0)),
                        color = VideoColors.AshMuted,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                    )
                }
            }
            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            SsdBar(
                label = ssdLabel,
                connected = ssdConnected,
                freeBytes = ssdFreeBytes,
                fallbackToPhone = ssdFallbackToPhone,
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

            if (ssdTakes.isEmpty() && takes.isEmpty() && videos.isEmpty()) {
                Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Column(
                        horizontalAlignment = Alignment.CenterHorizontally,
                        modifier = Modifier.padding(horizontal = 24.dp),
                    ) {
                        Text(
                            "No clips yet",
                            color = VideoColors.PaperWhite,
                            fontSize = 16.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            "Shoot a RAW clip to inspect, re-grade, and export it here.",
                            color = VideoColors.AshMuted,
                            fontSize = 13.sp,
                        )
                        Spacer(Modifier.height(6.dp))
                        Text(
                            LOG_CLIPS_NOTE,
                            color = VideoColors.AshMuted,
                            fontSize = 12.sp,
                        )
                        Spacer(Modifier.height(12.dp))
                        ActionButton(
                            label = "Open video…",
                            tone = ActionTone.SECONDARY,
                            enabled = !busy,
                            onClick = onPickVideo,
                        )
                    }
                }
            } else {
                LazyColumn(
                    state = listState,
                    modifier = Modifier
                        .fillMaxSize()
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (ssdTakes.isNotEmpty()) {
                        item(key = "header-ssd") {
                            SectionHeader(
                                title = ssdLabel?.let { "EXTERNAL SSD · $it (${ssdTakes.size})" }
                                    ?: "EXTERNAL SSD (${ssdTakes.size})",
                            )
                        }
                        items(ssdTakes, key = { it.key }) { take ->
                            TakeCard(
                                take = take,
                                enabled = !busy,
                                onPlay = { onPlay(take) },
                                onExportMp4 = { onExportMp4(take) },
                                onExportRaw = { onExportRaw(take) },
                                onShare = { onShare(take) },
                                onDelete = { pendingDelete = take },
                                onCopyToPhone = { onCopyToPhone(take) },
                            )
                        }
                    }
                    if (takes.isNotEmpty()) {
                        // Videos always have their header below, so the phone's takes get one too.
                        item(key = "header-phone") {
                            SectionHeader(title = "RAW TAKES · ON PHONE (${takes.size})")
                        }
                        items(takes, key = { it.key }) { take ->
                            TakeCard(
                                take = take,
                                enabled = !busy,
                                onPlay = { onPlay(take) },
                                onExportMp4 = { onExportMp4(take) },
                                onExportRaw = { onExportRaw(take) },
                                onShare = { onShare(take) },
                                onDelete = { pendingDelete = take },
                                onCopyToPhone = { onCopyToPhone(take) },
                            )
                        }
                    }
                    item(key = "header-videos") {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.SpaceBetween,
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            SectionHeader(title = "VIDEOS · MP4 (${videos.size})")
                            ActionButton(
                                label = "Open video…",
                                tone = ActionTone.GHOST,
                                enabled = !busy,
                                onClick = onPickVideo,
                            )
                        }
                    }
                    items(videos, key = { it.key }) { clip ->
                        VideoClipRow(clip = clip, enabled = !busy, onOpen = { onOpenVideo(clip) })
                    }
                    item(key = "footer-log") {
                        Text(
                            text = LOG_CLIPS_NOTE,
                            color = VideoColors.AshMuted,
                            fontSize = 12.sp,
                            modifier = Modifier.padding(horizontal = 2.dp, vertical = 4.dp),
                        )
                    }
                }
            }
        }
    }

    pendingDelete?.let { take ->
        val sizeMb = take.totalBytes / (1024.0 * 1024.0)
        val where = if (take.onSsd) "the external SSD" else "this phone"
        ConfirmDeleteDialog(
            title = "Delete ${take.id}?",
            message = String.format(
                Locale.US,
                "This permanently removes %.1f MB (%d frames) from %s and cannot be undone.",
                sizeMb,
                take.frameCount,
                where,
            ),
            onConfirm = {
                pendingDelete = null
                onDelete(take)
            },
            onDismiss = { pendingDelete = null },
        )
    }
}

@Composable
private fun SectionHeader(title: String) {
    Text(
        text = title,
        color = VideoColors.AshMuted,
        fontSize = 11.sp,
        fontWeight = FontWeight.Bold,
        letterSpacing = 0.6.sp,
        modifier = Modifier.padding(top = 4.dp, bottom = 2.dp, start = 2.dp),
    )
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
            .clip(RoundedCornerShape(12.dp))
            .background(VideoColors.GraphiteSurface)
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(12.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onPlay)
            .padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.weight(1f),
            ) {
                if (take.onSsd) {
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(4.dp))
                            .background(VideoColors.SubtleAmber)
                            .border(1.dp, VideoColors.SafelightAmber.copy(alpha = 0.6f), RoundedCornerShape(4.dp))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    ) {
                        Text(
                            text = "SSD",
                            color = VideoColors.SafelightAmber,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 10.sp,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
                // The whole card plays the take; the icon says so.
                Icon(
                    imageVector = Icons.Filled.PlayArrow,
                    contentDescription = null,
                    tint = VideoColors.PaperWhite,
                    modifier = Modifier.size(18.dp),
                )
                Text(
                    text = take.id,
                    color = VideoColors.PaperWhite,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            Text(
                text = String.format(Locale.US, "%.1f MB", sizeMb),
                color = VideoColors.PaperWhite,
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

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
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
                    color = if (take.maxTemperatureC >= CARD_WARM_C) VideoColors.SafelightAmber else VideoColors.AshMuted,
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

        HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // Tapping the card plays the take, so the row holds the other actions and fits without scrolling.
            if (take.onSsd) {
                // Exports run on phone takes; on a computer the web page exports straight from the drive.
                ActionButton(
                    label = "Copy to phone",
                    tone = ActionTone.SECONDARY,
                    enabled = enabled,
                    onClick = onCopyToPhone,
                )
            } else {
                ActionButton(
                    label = "MP4",
                    tone = ActionTone.SECONDARY,
                    enabled = enabled,
                    onClick = onExportMp4,
                )
                ActionButton(
                    label = "Downloads",
                    tone = ActionTone.SECONDARY,
                    enabled = enabled,
                    onClick = onExportRaw,
                )
                ActionButton(
                    label = "Share",
                    icon = Icons.Filled.Share,
                    tone = ActionTone.SECONDARY,
                    enabled = enabled,
                    onClick = onShare,
                )
            }
            ActionButton(
                label = "Delete",
                icon = Icons.Filled.Delete,
                tone = ActionTone.DESTRUCTIVE,
                enabled = enabled,
                onClick = onDelete,
            )
        }
    }
}

/** Which drive folder takes go to, its free space, and the button to pick another. */
@Composable
private fun SsdBar(
    label: String?,
    connected: Boolean,
    freeBytes: Long,
    fallbackToPhone: Boolean,
    enabled: Boolean,
    onChoose: () -> Unit,
) {
    val text = when {
        label == null -> "External SSD: none chosen. Plug in an exFAT drive and choose a folder on it."
        !connected && fallbackToPhone -> "SSD $label: not plugged in. New takes go to the phone (change in Diagnostics)."
        !connected -> "SSD $label: not plugged in. Recording waits for it."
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
        ActionButton(
            label = if (label == null) "Choose SSD…" else "Change",
            tone = ActionTone.SECONDARY,
            enabled = enabled,
            onClick = onChoose,
        )
    }
}

/** One MP4 in Movies/RawBoy Video: tap to grade it. */
@Composable
private fun VideoClipRow(clip: VideoClip, enabled: Boolean, onOpen: () -> Unit) {
    val graded = VideoClipRules.isGradedExport(clip.displayName)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .background(VideoColors.GraphiteSurface)
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(10.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onOpen)
            .padding(horizontal = 12.dp, vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(
            imageVector = Icons.Filled.PlayArrow,
            contentDescription = null,
            tint = if (enabled) VideoColors.PaperWhite else VideoColors.AshMuted,
            modifier = Modifier.size(18.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = clip.displayName,
                color = VideoColors.PaperWhite,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val size = if (clip.width > 0 && clip.height > 0) "${clip.uprightWidth}×${clip.uprightHeight} · " else ""
            Text(
                text = size + RbrawFormat.formatDuration(clip.durationMs / 1000L) + " · " +
                    String.format(Locale.US, "%.0f MB", clip.sizeBytes / (1024.0 * 1024.0)) +
                    if (graded) " · graded" else "",
                color = VideoColors.AshMuted,
                fontSize = 11.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            text = if (graded) "Rec.709" else when (clip.transfer) {
                app.rawboy.gl.VideoTransfer.APPLE_LOG -> "Log"
                app.rawboy.gl.VideoTransfer.HLG -> "HLG"
                app.rawboy.gl.VideoTransfer.SDR -> "Rec.709"
            },
            color = VideoColors.AshMuted,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.sp,
        )
    }
}
