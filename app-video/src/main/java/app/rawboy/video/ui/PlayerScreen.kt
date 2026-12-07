package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.auto.looks.Look
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.video.VideoUiState
import app.rawboy.video.raw.RbrawFormat
import java.util.Locale
import kotlin.math.roundToInt

@Composable
fun PlayerScreen(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
    displayTurns: Int,
    onBack: () -> Unit,
    onTogglePlay: () -> Unit,
    onSeek: (Int) -> Unit,
    onStep: (Int) -> Unit,
    onSelectLook: (Look) -> Unit,
    onToggleFastPreview: () -> Unit,
    onExposure: (Float) -> Unit,
    onWarmth: (Float) -> Unit,
    onSaveDng: () -> Unit,
    onExportMp4: () -> Unit,
    onExportRaw: () -> Unit,
    onExportCinemaDng: () -> Unit,
) {
    val take = state.playerTake
    val meta = state.playerFrameMeta
    val maxIdx = (state.playerFrameCount - 1).coerceAtLeast(0)

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding(),
        ) {
            // Top bar
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(VideoColors.GraphiteSurface)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CompactChip(label = "← Clips", selected = false, enabled = state.exportStatus == null, onClick = onBack)
                Row(
                    modifier = Modifier
                        .weight(1f)
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.End),
                ) {
                    CompactChip(
                        label = "Export MP4",
                        selected = true,
                        enabled = state.exportStatus == null && state.playerFrameCount > 0,
                        onClick = onExportMp4,
                    )
                    CompactChip(
                        label = "Save DNG",
                        selected = false,
                        enabled = state.exportStatus == null && state.playerFrameCount > 0,
                        onClick = onSaveDng,
                    )
                    CompactChip(
                        label = "Save Raw",
                        selected = false,
                        enabled = state.exportStatus == null && state.playerFrameCount > 0,
                        onClick = onExportRaw,
                    )
                    CompactChip(
                        label = "cDNG",
                        selected = false,
                        enabled = state.exportStatus == null && state.playerFrameCount > 0,
                        onClick = onExportCinemaDng,
                    )
                }
            }

            // Live RAW develop viewport
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .background(Color.Black),
            ) {
                VideoViewfinder(
                    frame = state.playerDisplayFrame,
                    params = state.playerDisplayParams,
                    rawFrames = rawFrames,
                    turns = 0,
                    animateGrain = state.playerPlaying && !state.playerFastPreview,
                    modifier = Modifier.fillMaxSize(),
                )

                state.exportStatus?.let { status ->
                    Box(
                        modifier = Modifier
                            .align(Alignment.Center)
                            .background(Color(0xDD121212))
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                    ) {
                        Text(status, color = VideoColors.SafelightAmber, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                    }
                }
            }

            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            // Playback + live grading controls
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(VideoColors.GraphiteSurface)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                // Frame metadata line
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = "Frame ${state.playerFrameIndex + 1} / ${state.playerFrameCount}",
                        color = VideoColors.SafelightAmber,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    val metaStr = if (meta != null) {
                        "ISO ${meta.iso} · ${RbrawFormat.formatShutter(meta.exposureTimeNs)} · sync ${
                            String.format(Locale.US, "%+.1fms", (take?.audioOffsetUs ?: 0L) / 1000.0)
                        }"
                    } else "—"
                    Text(
                        text = metaStr,
                        color = VideoColors.AshMuted,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                    )
                }

                // Scrub bar
                Slider(
                    value = state.playerFrameIndex.toFloat(),
                    onValueChange = { onSeek(it.roundToInt()) },
                    valueRange = 0f..maxIdx.toFloat().coerceAtLeast(1f),
                    enabled = state.playerFrameCount > 1 && state.exportStatus == null,
                    colors = SliderDefaults.colors(
                        thumbColor = VideoColors.SafelightAmber,
                        activeTrackColor = VideoColors.SafelightAmber,
                        inactiveTrackColor = VideoColors.GraphiteRaised,
                    ),
                )

                // Transport buttons
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        CompactChip(label = "-1f", selected = false, enabled = !state.playerPlaying, onClick = { onStep(-1) })
                        CompactChip(
                            label = if (state.playerPlaying) "Pause" else "Play ${state.playerTake?.targetFps ?: 24}fps",
                            selected = true,
                            enabled = state.exportStatus == null && state.playerFrameCount > 0,
                            onClick = onTogglePlay,
                        )
                        CompactChip(label = "+1f", selected = false, enabled = !state.playerPlaying, onClick = { onStep(1) })
                        CompactChip(
                            label = if (state.playerFastPreview) "Fast Raw" else "Graded",
                            selected = state.playerFastPreview,
                            enabled = true,
                            onClick = onToggleFastPreview,
                        )
                    }
                }

                // Live Film stock re-grade strip
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    for (look in state.looks) {
                        CompactChip(
                            label = look.name,
                            selected = !state.playerFastPreview && state.selectedLook.id == look.id,
                            enabled = true,
                            onClick = {
                                if (state.playerFastPreview) onToggleFastPreview()
                                onSelectLook(look)
                            },
                        )
                    }
                }

                // Exposure & Warmth grade sliders
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = String.format(Locale.US, "Exp %+.1f", state.monitorExposureEv),
                        color = VideoColors.AshMuted,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                    )
                    Slider(
                        value = state.monitorExposureEv,
                        onValueChange = onExposure,
                        valueRange = -2f..2f,
                        colors = SliderDefaults.colors(
                            thumbColor = VideoColors.SafelightAmber,
                            activeTrackColor = VideoColors.SafelightAmber,
                            inactiveTrackColor = VideoColors.GraphiteRaised,
                        ),
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        text = String.format(Locale.US, "WB %+.0f", state.monitorWarmth),
                        color = VideoColors.AshMuted,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 11.sp,
                    )
                    Slider(
                        value = state.monitorWarmth,
                        onValueChange = onWarmth,
                        valueRange = -30f..30f,
                        colors = SliderDefaults.colors(
                            thumbColor = VideoColors.SafelightAmber,
                            activeTrackColor = VideoColors.SafelightAmber,
                            inactiveTrackColor = VideoColors.GraphiteRaised,
                        ),
                        modifier = Modifier.weight(1f),
                    )
                }
            }
        }
    }
}
