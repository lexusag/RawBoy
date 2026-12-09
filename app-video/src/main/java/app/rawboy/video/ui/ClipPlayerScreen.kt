package app.rawboy.video.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import android.graphics.SurfaceTexture
import app.rawboy.auto.looks.Look
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.gl.VideoTransfer
import app.rawboy.video.VideoUiState
import app.rawboy.video.playback.VideoClipRules
import app.rawboy.view.CompactSlider
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Grades a recorded MP4 (a Log HEVC / AV1 clip, or any video picked): the platform player plays it with sound into the
 * same viewfinder develop as a RAW take, with the same looks, Exposure and Warmth, and Export MP4 writes a graded copy.
 */
@Composable
fun ClipPlayerScreen(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
    onSurfaceTexture: (SurfaceTexture) -> Unit,
    onBack: () -> Unit,
    onTogglePlay: () -> Unit,
    onSeek: (Long) -> Unit,
    onStep: (Int) -> Unit,
    onSelectTransfer: (VideoTransfer) -> Unit,
    onSelectLook: (Look) -> Unit,
    onExposure: (Float) -> Unit,
    onWarmth: (Float) -> Unit,
    onExportMp4: () -> Unit,
) {
    val busy = state.exportStatus != null
    BackHandler(enabled = !busy) { onBack() }

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        BoxWithConstraints(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
            val landscape = maxWidth > maxHeight
            VideoPlayerLayout(
                landscape = landscape,
                modifier = Modifier.fillMaxSize(),
                topBar = { ClipTopBar(state, busy, onBack, onExportMp4) },
                viewport = {
                    Box(modifier = Modifier.fillMaxSize().background(Color.Black)) {
                        VideoViewfinder(
                            frame = state.clipFrame,
                            params = state.shaderParams,
                            rawFrames = rawFrames,
                            onSurfaceTexture = onSurfaceTexture,
                            turns = 0,
                            animateGrain = state.clipPlaying,
                            modifier = Modifier.fillMaxSize(),
                        )
                        state.exportStatus?.let { status ->
                            Box(
                                modifier = Modifier
                                    .align(Alignment.Center)
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(VideoColors.Scrim)
                                    .border(1.dp, VideoColors.SafelightAmber, RoundedCornerShape(8.dp))
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                            ) {
                                Text(status, color = VideoColors.SafelightAmber, fontSize = 14.sp, fontWeight = FontWeight.Medium)
                            }
                        }
                    }
                },
                controls = {
                    ClipControlsPanel(
                        state = state,
                        landscape = landscape,
                        onTogglePlay = onTogglePlay,
                        onSeek = onSeek,
                        onStep = onStep,
                        onSelectTransfer = onSelectTransfer,
                        onSelectLook = onSelectLook,
                        onExposure = onExposure,
                        onWarmth = onWarmth,
                    )
                },
            )
        }
    }
}

@Composable
private fun ClipTopBar(state: VideoUiState, busy: Boolean, onBack: () -> Unit, onExportMp4: () -> Unit) {
    val clip = state.clip
    Column(modifier = Modifier.fillMaxWidth().background(VideoColors.GraphiteSurface)) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ActionButton(
                label = "Clips",
                icon = Icons.AutoMirrored.Filled.ArrowBack,
                tone = ActionTone.SECONDARY,
                enabled = !busy,
                onClick = onBack,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = clip?.displayName ?: "Video",
                    color = VideoColors.PaperWhite,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (clip != null) {
                    Text(
                        text = "${clip.uprightWidth}×${clip.uprightHeight} · ${
                            String.format(Locale.US, "%.3g", clip.fps)
                        } fps · MP4",
                        color = VideoColors.AshMuted,
                        fontSize = 11.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            ActionButton(
                label = "Export MP4",
                tone = ActionTone.PRIMARY,
                enabled = !busy && clip != null,
                onClick = onExportMp4,
            )
        }
        HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ClipControlsPanel(
    state: VideoUiState,
    landscape: Boolean,
    onTogglePlay: () -> Unit,
    onSeek: (Long) -> Unit,
    onStep: (Int) -> Unit,
    onSelectTransfer: (VideoTransfer) -> Unit,
    onSelectLook: (Look) -> Unit,
    onExposure: (Float) -> Unit,
    onWarmth: (Float) -> Unit,
) {
    val clip = state.clip
    val fps = clip?.fps?.takeIf { it > 0f } ?: 30f
    val busy = state.exportStatus != null
    val duration = state.clipDurationMs.coerceAtLeast(0L)
    val frame = VideoClipRules.frameAt(state.clipPositionMs, fps)
    val frames = VideoClipRules.frameCount(duration, fps)
    val range = 0f..duration.toFloat().coerceAtLeast(1f)
    val scrub = remember(range) {
        SliderState(value = state.clipPositionMs.toFloat().coerceIn(range), steps = 0, trackRange = range)
    }
    scrub.value = state.clipPositionMs.toFloat().coerceIn(range)

    val content = @Composable {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (landscape) Modifier.verticalScroll(rememberScrollState()) else Modifier)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = VideoUiHelpers.formatTimecode(frame, fps.roundToInt()),
                    color = VideoColors.SafelightAmber,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                )
                Text(
                    text = "${(frame + 1).coerceAtMost(frames)}/$frames",
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
            }

            Slider(
                state = scrub,
                onValueChange = { onSeek(it.toLong()) },
                enabled = duration > 0L && !busy,
                colors = SliderDefaults.colors(
                    thumbColor = VideoColors.SafelightAmber,
                    activeTrackColor = VideoColors.SafelightAmber,
                    inactiveTrackColor = VideoColors.GraphiteRaised,
                ),
            )

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SmallIconButton(
                    icon = VideoIcons.SkipPrevious,
                    contentDescription = "Previous frame",
                    enabled = !state.clipPlaying && !busy,
                    onClick = { onStep(-1) },
                )
                ActionButton(
                    label = if (state.clipPlaying) "Pause" else "Play",
                    icon = if (state.clipPlaying) VideoIcons.Pause else Icons.Filled.PlayArrow,
                    tone = ActionTone.SECONDARY,
                    enabled = !busy,
                    onClick = onTogglePlay,
                )
                SmallIconButton(
                    icon = VideoIcons.SkipNext,
                    contentDescription = "Next frame",
                    enabled = !state.clipPlaying && !busy,
                    onClick = { onStep(1) },
                )
            }

            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            // How the clip is encoded: guessed from its name and tags, wrong guesses look flat or harsh.
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Input", color = VideoColors.AshMuted, fontSize = 12.sp, fontWeight = FontWeight.Medium)
                for ((t, label) in TRANSFER_CHIPS) {
                    CompactChip(
                        label = label,
                        selected = state.clipTransfer == t,
                        enabled = !busy,
                        onClick = { onSelectTransfer(t) },
                    )
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                for (look in state.looks) {
                    CompactChip(
                        label = look.name,
                        selected = state.selectedLook.id == look.id,
                        enabled = !busy,
                        onClick = { onSelectLook(look) },
                    )
                }
            }

            CompactSlider(
                label = "Exposure",
                value = state.playerExposureEv,
                range = -2f..2f,
                default = 0f,
                rowHeight = 38.dp,
                labelWidth = 72.dp,
                valueWidth = 60.dp,
                format = { String.format(Locale.US, "%+.1f EV", it) },
                onChange = onExposure,
            )
            CompactSlider(
                label = "Warmth",
                value = state.monitorWarmth,
                range = -30f..30f,
                default = 0f,
                rowHeight = 38.dp,
                labelWidth = 72.dp,
                valueWidth = 60.dp,
                format = { String.format(Locale.US, "%+.0f", it) },
                onChange = onWarmth,
            )
        }
    }

    if (landscape) {
        Row(modifier = Modifier.fillMaxSize().background(VideoColors.GraphiteSurface)) {
            VerticalDivider(color = VideoColors.Hairline, thickness = 1.dp)
            content()
        }
    } else {
        Column(modifier = Modifier.fillMaxWidth().background(VideoColors.GraphiteSurface)) {
            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
            content()
        }
    }
}

private val TRANSFER_CHIPS = listOf(
    VideoTransfer.APPLE_LOG to "Apple Log",
    VideoTransfer.SDR to "Rec.709",
    VideoTransfer.HLG to "HLG",
)
