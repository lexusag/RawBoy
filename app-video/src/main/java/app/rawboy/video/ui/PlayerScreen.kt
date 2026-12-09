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
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SliderState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.auto.looks.Look
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.video.VideoUiState
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.view.CompactSlider
import java.util.Locale
import kotlin.math.min
import kotlin.math.roundToInt

@Composable
fun PlayerScreen(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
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
    onCopyToPhone: () -> Unit,
) {
    val busy = state.exportStatus != null
    val hasFrames = state.playerFrameCount > 0

    BackHandler(enabled = !busy) { onBack() }

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding(),
        ) {
            val landscape = maxWidth > maxHeight

            VideoPlayerLayout(
                landscape = landscape,
                modifier = Modifier.fillMaxSize(),
                topBar = {
                    PlayerTopBar(
                        state = state,
                        busy = busy,
                        hasFrames = hasFrames,
                        onBack = onBack,
                        onExportMp4 = onExportMp4,
                        onSaveDng = onSaveDng,
                        onExportRaw = onExportRaw,
                        onExportCinemaDng = onExportCinemaDng,
                        onCopyToPhone = onCopyToPhone,
                    )
                },
                viewport = {
                    Box(
                        modifier = Modifier
                            .fillMaxSize()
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
                                    .clip(RoundedCornerShape(8.dp))
                                    .background(VideoColors.Scrim)
                                    .border(1.dp, VideoColors.SafelightAmber, RoundedCornerShape(8.dp))
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                            ) {
                                Text(
                                    status,
                                    color = VideoColors.SafelightAmber,
                                    fontSize = 14.sp,
                                    fontWeight = FontWeight.Medium,
                                )
                            }
                        }
                    }
                },
                controls = {
                    PlayerControlsPanel(
                        state = state,
                        landscape = landscape,
                        onTogglePlay = onTogglePlay,
                        onSeek = onSeek,
                        onStep = onStep,
                        onSelectLook = onSelectLook,
                        onToggleFastPreview = onToggleFastPreview,
                        onExposure = onExposure,
                        onWarmth = onWarmth,
                    )
                },
            )
        }
    }
}

/**
 * Keeps [viewport] in a stable Compose slot across portrait <-> landscape so the player's
 * `GLSurfaceView` never restarts on rotation.
 */
@Composable
internal fun VideoPlayerLayout(
    landscape: Boolean,
    modifier: Modifier = Modifier,
    topBar: @Composable () -> Unit,
    viewport: @Composable () -> Unit,
    controls: @Composable () -> Unit,
) {
    Layout(
        contents = listOf(topBar, viewport, controls),
        modifier = modifier,
    ) { (topList, vpList, ctlList), constraints ->
        val w = constraints.maxWidth
        val h = constraints.maxHeight
        val topM = topList.firstOrNull()
        val vpM = vpList.firstOrNull()
        val ctlM = ctlList.firstOrNull()

        val topP = topM?.measure(Constraints(minWidth = w, maxWidth = w, maxHeight = h))
        val topH = topP?.height ?: 0
        val bodyH = (h - topH).coerceAtLeast(0)

        if (landscape) {
            val sideW = min(320.dp.roundToPx(), (w * 0.40f).roundToInt()).coerceAtLeast(240.dp.roundToPx())
            val vpW = (w - sideW).coerceAtLeast(0)
            val vpP = vpM?.measure(Constraints.fixed(vpW, bodyH))
            val ctlP = ctlM?.measure(Constraints.fixed(sideW, bodyH))
            layout(w, h) {
                vpP?.place(0, topH)
                topP?.place(0, 0)
                ctlP?.place(vpW, topH)
            }
        } else {
            val ctlP = ctlM?.measure(Constraints(minWidth = w, maxWidth = w, maxHeight = bodyH))
            val ctlH = ctlP?.height ?: 0
            val vpH = (bodyH - ctlH).coerceAtLeast(0)
            val vpP = vpM?.measure(Constraints.fixed(w, vpH))
            layout(w, h) {
                vpP?.place(0, topH)
                topP?.place(0, 0)
                ctlP?.place(0, h - ctlH)
            }
        }
    }
}

@Composable
private fun PlayerTopBar(
    state: VideoUiState,
    busy: Boolean,
    hasFrames: Boolean,
    onBack: () -> Unit,
    onExportMp4: () -> Unit,
    onSaveDng: () -> Unit,
    onExportRaw: () -> Unit,
    onExportCinemaDng: () -> Unit,
    onCopyToPhone: () -> Unit,
) {
    var moreMenuOpen by remember { mutableStateOf(false) }
    val take = state.playerTake

    Column(modifier = Modifier.fillMaxWidth().background(VideoColors.GraphiteSurface)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 8.dp),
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
                    text = take?.id ?: "Player",
                    color = VideoColors.PaperWhite,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (take != null) {
                    Text(
                        text = "${take.lensLabel} · ${take.width}×${take.height} · ${take.targetFps}p",
                        color = VideoColors.AshMuted,
                        fontSize = 11.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }

            // MP4, RAW and CinemaDNG exports read the take from the phone: a take on the SSD is copied over first.
            val onSsd = take?.onSsd == true
            if (onSsd) {
                ActionButton(
                    label = "Copy to phone",
                    tone = ActionTone.PRIMARY,
                    enabled = !busy && hasFrames,
                    onClick = onCopyToPhone,
                )
            } else {
                ActionButton(
                    label = "Export MP4",
                    tone = ActionTone.PRIMARY,
                    enabled = !busy && hasFrames,
                    onClick = onExportMp4,
                )
            }

            Box {
                SmallIconButton(
                    icon = Icons.Filled.MoreVert,
                    contentDescription = "More export options",
                    enabled = !busy && hasFrames,
                    onClick = { moreMenuOpen = true },
                )
                DropdownMenu(
                    expanded = moreMenuOpen,
                    onDismissRequest = { moreMenuOpen = false },
                    containerColor = VideoColors.GraphiteRaised,
                ) {
                    DropdownMenuItem(
                        text = { Text("Save Frame as DNG", color = VideoColors.PaperWhite, fontSize = 13.sp) },
                        onClick = {
                            moreMenuOpen = false
                            onSaveDng()
                        },
                    )
                    if (!onSsd) {
                        DropdownMenuItem(
                            text = { Text("Save RAW Take to Downloads", color = VideoColors.PaperWhite, fontSize = 13.sp) },
                            onClick = {
                                moreMenuOpen = false
                                onExportRaw()
                            },
                        )
                        DropdownMenuItem(
                            text = { Text("Export CinemaDNG Sequence", color = VideoColors.PaperWhite, fontSize = 13.sp) },
                            onClick = {
                                moreMenuOpen = false
                                onExportCinemaDng()
                            },
                        )
                    }
                }
            }
        }
        HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PlayerControlsPanel(
    state: VideoUiState,
    landscape: Boolean,
    onTogglePlay: () -> Unit,
    onSeek: (Int) -> Unit,
    onStep: (Int) -> Unit,
    onSelectLook: (Look) -> Unit,
    onToggleFastPreview: () -> Unit,
    onExposure: (Float) -> Unit,
    onWarmth: (Float) -> Unit,
) {
    val take = state.playerTake
    val meta = state.playerFrameMeta
    val fps = take?.targetFps ?: 24
    val maxIdx = (state.playerFrameCount - 1).coerceAtLeast(0)
    val timecode = VideoUiHelpers.formatTimecode(state.playerFrameIndex, fps)
    val scrubRange = 0f..maxIdx.toFloat().coerceAtLeast(1f)
    val scrubState = remember(scrubRange) {
        SliderState(
            value = state.playerFrameIndex.toFloat().coerceIn(scrubRange),
            steps = 0,
            trackRange = scrubRange,
        )
    }
    scrubState.value = state.playerFrameIndex.toFloat().coerceIn(scrubRange)

    val content = @Composable {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .then(if (landscape) Modifier.verticalScroll(rememberScrollState()) else Modifier)
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            // Timecode + frame index + per-frame metadata
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = timecode,
                        color = VideoColors.SafelightAmber,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        text = "${state.playerFrameIndex + 1}/${state.playerFrameCount}",
                        color = VideoColors.AshMuted,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                    )
                }
                val metaStr = if (meta != null) {
                    "ISO ${meta.iso} · ${RbrawFormat.formatShutter(meta.exposureTimeNs)} · ${
                        String.format(Locale.US, "%+.1fms", (take?.audioOffsetUs ?: 0L) / 1000.0)
                    }"
                } else "—"
                Text(
                    text = metaStr,
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }

            // Timeline scrubber
            Slider(
                state = scrubState,
                onValueChange = { onSeek(it.roundToInt()) },
                enabled = state.playerFrameCount > 1 && state.exportStatus == null,
                colors = SliderDefaults.colors(
                    thumbColor = VideoColors.SafelightAmber,
                    activeTrackColor = VideoColors.SafelightAmber,
                    inactiveTrackColor = VideoColors.GraphiteRaised,
                ),
            )

            // Transport bar
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SmallIconButton(
                    icon = VideoIcons.SkipPrevious,
                    contentDescription = "Previous frame",
                    enabled = !state.playerPlaying && state.playerFrameCount > 0,
                    onClick = { onStep(-1) },
                )
                ActionButton(
                    label = if (state.playerPlaying) "Pause" else "Play ${fps}p",
                    icon = if (state.playerPlaying) VideoIcons.Pause else Icons.Filled.PlayArrow,
                    // Export MP4 is the screen's one amber action.
                    tone = ActionTone.SECONDARY,
                    enabled = state.exportStatus == null && state.playerFrameCount > 0,
                    onClick = onTogglePlay,
                )
                SmallIconButton(
                    icon = VideoIcons.SkipNext,
                    contentDescription = "Next frame",
                    enabled = !state.playerPlaying && state.playerFrameCount > 0,
                    onClick = { onStep(1) },
                )
                CompactChip(
                    label = if (state.playerFastPreview) "Fast Raw" else "Graded",
                    selected = state.playerFastPreview,
                    enabled = true,
                    onClick = onToggleFastPreview,
                )
            }

            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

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

            // Full-width signed CompactSliders (centre-filled amber, double-tap / value-tap resets)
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
