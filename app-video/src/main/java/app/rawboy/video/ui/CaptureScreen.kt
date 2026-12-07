package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.video.MonitorMode
import app.rawboy.video.VideoUiState
import app.rawboy.video.capture.RawVideoCameraController
import app.rawboy.video.capture.SsdRules
import app.rawboy.video.raw.RbrawFormat
import java.util.Locale
import kotlin.math.roundToInt

private enum class ControlTray { NONE, EXPOSURE, LOOK }

/** Battery temperature from which the readout turns amber. */
private const val WARM_C = 40f

@Composable
fun CaptureScreen(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
    displayTurns: Int,
    onSurfaceTexture: (android.graphics.SurfaceTexture) -> Unit,
    onSelectLens: (RawVideoCameraController.RawLens) -> Unit,
    onSelectCrop: (RbrawFormat.CropPreset) -> Unit,
    onToggleLossless: () -> Unit,
    onToggleMotionData: () -> Unit,
    onSelectMonitorMode: (MonitorMode) -> Unit,
    onCycleMonitorMode: () -> Unit,
    onSelectShutter: (RbrawFormat.ShutterPreset) -> Unit,
    onSelectIso: (Int?) -> Unit,
    onToggleAeLock: () -> Unit,
    onEvCompensation: (Float) -> Unit,
    onToggleOis: () -> Unit,
    onFocusAt: (Float, Float) -> Unit,
    onLockAt: (Float, Float) -> Unit,
    onToggleLockOnRecord: () -> Unit,
    onSelectLook: (app.rawboy.auto.looks.Look) -> Unit,
    onMonitorExposure: (Float) -> Unit,
    onRecordClick: () -> Unit,
    onOpenClips: () -> Unit,
    onOpenDiagnostics: () -> Unit,
    onToggleRecordTarget: () -> Unit = {},
    onToggleFrameRate: () -> Unit = {},
) {
    var tray by remember { mutableStateOf(ControlTray.NONE) }
    var tapSpot by remember { mutableStateOf<Pair<Float, Float>?>(null) }

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding(),
        ) {
            // Top Cinema Telemetry Bar
            TopTelemetryBar(
                state = state,
                onOpenDiagnostics = onOpenDiagnostics,
            )

            // Viewfinder area
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .background(Color.Black)
                    .pointerInput(Unit) {
                        // Tap: focus and expose there. Long press: the same, then lock exposure, focus and white balance.
                        detectTapGestures(
                            onTap = { offset ->
                                val nx = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                val ny = (offset.y / size.height.coerceAtLeast(1)).coerceIn(0f, 1f)
                                tapSpot = nx to ny
                                onFocusAt(nx, ny)
                            },
                            onLongPress = { offset ->
                                val nx = (offset.x / size.width.coerceAtLeast(1)).coerceIn(0f, 1f)
                                val ny = (offset.y / size.height.coerceAtLeast(1)).coerceIn(0f, 1f)
                                tapSpot = nx to ny
                                onLockAt(nx, ny)
                            },
                        )
                    },
            ) {
                VideoViewfinder(
                    frame = state.captureDisplayFrame,
                    params = state.captureDisplayParams,
                    rawFrames = rawFrames,
                    onSurfaceTexture = onSurfaceTexture,
                    turns = displayTurns,
                    animateGrain = !state.isCaptureFastActive,
                    modifier = Modifier.fillMaxSize(),
                )

                // Top-left live recording HUD or standby bitrate pill
                Box(
                    modifier = Modifier
                        .align(Alignment.TopStart)
                        .padding(10.dp),
                ) {
                    if (state.recording) {
                        RecordingHudCard(state)
                    } else {
                        val lens = state.activeLens
                        val crop = lens?.let {
                            RbrawFormat.computeCrop(it.rawSize.width, it.rawSize.height, state.cropPreset)
                        }
                        val dimLabel = if (crop != null) "${crop.width}×${crop.height}" else "—"
                        val codecTag = if (state.losslessCompression) "RAW10-L" else "RAW10"
                        val target = when {
                            !state.recordToSsd -> ""
                            state.ssdConnected -> " · SSD"
                            else -> " · SSD not found"
                        }
                        val tooFast = state.recordToSsd &&
                            !SsdRules.keepsUp(state.estimatedMBps, state.ssdMeasuredMBps)
                        HudPill(
                            text = "$codecTag · $dimLabel · ~${String.format(Locale.US, "%.0f", state.estimatedMBps)} MB/s · ${
                                RbrawFormat.formatDuration(state.remainingSec)
                            } free$target${if (tooFast) " · too fast for the SSD" else ""}",
                            accent = tooFast || (state.recordToSsd && !state.ssdConnected),
                        )
                    }
                }

                // Top-right stereo audio VU meter while recording (or mic status badge)
                if (state.recording) {
                    AudioVuMeter(
                        leftDb = state.audioLeftDb,
                        rightDb = state.audioRightDb,
                        source = state.audioActiveSource,
                        modifier = Modifier
                            .align(Alignment.TopEnd)
                            .padding(10.dp),
                    )
                }

                // Bottom-left active monitoring look / fast-preview badge
                val monBadge = when {
                    state.isCaptureFastActive && state.recording -> "MON: Fast Raw (12 fps)"
                    state.isCaptureFastActive -> "MON: Fast Raw (ungraded)"
                    state.monitorMode == MonitorMode.FAST_ON_REC -> "MON: ${state.selectedLook.name} · Fast REC"
                    else -> "MON: ${state.selectedLook.name}"
                }
                HudPill(
                    text = monBadge,
                    accent = state.isCaptureFastActive,
                    modifier = Modifier
                        .align(Alignment.BottomStart)
                        .padding(10.dp),
                )

                // Subtle focus tap confirmation dot
                if ((tapSpot != null && !state.recording) || state.lockedAtSpot) {
                    val af = if (state.telemetry.focusDistance > 0.01f) {
                        String.format(Locale.US, "AF %.2fm", 1f / state.telemetry.focusDistance)
                    } else "AF"
                    HudPill(
                        text = if (state.lockedAtSpot && state.exposure.aeLocked) "AE/AF LOCK · $af" else af,
                        accent = true,
                        modifier = Modifier
                            .align(Alignment.BottomEnd)
                            .padding(10.dp),
                    )
                }
            }

            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            // Expandable control tray (Exposure or Look)
            when (tray) {
                ControlTray.EXPOSURE -> ExposureControlTray(
                    state = state,
                    onSelectShutter = onSelectShutter,
                    onSelectIso = onSelectIso,
                    onEvCompensation = onEvCompensation,
                    onToggleLockOnRecord = onToggleLockOnRecord,
                )
                ControlTray.LOOK -> LookControlTray(
                    state = state,
                    onSelectMonitorMode = onSelectMonitorMode,
                    onSelectLook = onSelectLook,
                    onMonitorExposure = onMonitorExposure,
                )
                ControlTray.NONE -> Unit
            }

            // Bottom Control Deck
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(VideoColors.GraphiteSurface)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // Row 1: Lenses + Crop presets + Lossless + Monitor mode + AE Lock / OIS
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    for (lens in state.lenses) {
                        val selected = state.activeLens?.label == lens.label
                        CompactChip(
                            label = lens.label,
                            selected = selected,
                            enabled = !state.recording,
                            onClick = { onSelectLens(lens) },
                        )
                    }
                    Spacer(Modifier.width(4.dp))
                    for (preset in RbrawFormat.CropPreset.entries) {
                        CompactChip(
                            label = preset.shortLabel,
                            selected = state.cropPreset == preset,
                            enabled = !state.recording,
                            onClick = { onSelectCrop(preset) },
                        )
                    }
                    Spacer(Modifier.width(4.dp))
                    CompactChip(
                        label = if (state.losslessCompression) "L10" else "P10",
                        selected = state.losslessCompression,
                        enabled = !state.recording,
                        onClick = onToggleLossless,
                    )
                    CompactChip(
                        label = state.frameRate.label,
                        selected = state.frameRate != RbrawFormat.FrameRate.FPS_24,
                        enabled = !state.recording,
                        onClick = onToggleFrameRate,
                    )
                    CompactChip(
                        label = if (state.recordToSsd) "SSD" else "PHONE",
                        selected = state.recordToSsd,
                        enabled = !state.recording,
                        onClick = onToggleRecordTarget,
                    )
                    CompactChip(
                        label = "GYRO",
                        selected = state.motionData,
                        enabled = !state.recording,
                        onClick = onToggleMotionData,
                    )
                    CompactChip(
                        label = state.monitorMode.chipLabel,
                        selected = state.monitorMode != MonitorMode.GRADED,
                        enabled = true,
                        onClick = onCycleMonitorMode,
                    )
                    Spacer(Modifier.width(4.dp))
                    val manualExposure = state.exposure.shutterPreset.isManual || state.exposure.manualIso != null
                    CompactChip(
                        // The lock holds white balance too; in manual exposure that is all it holds.
                        label = when {
                            manualExposure -> if (state.exposure.aeLocked) "WB LOCK" else "WB"
                            else -> if (state.exposure.aeLocked) "AE LOCK" else "AE"
                        },
                        selected = state.exposure.aeLocked,
                        enabled = true,
                        onClick = onToggleAeLock,
                    )
                    if (state.activeLens?.hasOis == true) {
                        CompactChip(
                            label = if (state.exposure.oisEnabled) "OIS ON" else "OIS OFF",
                            selected = state.exposure.oisEnabled,
                            enabled = true,
                            onClick = onToggleOis,
                        )
                    }
                }

                // Row 2: Clips | Shutter/ISO toggle | RECORD | Look toggle
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // Clips button
                    Box(
                        modifier = Modifier
                            .clip(RoundedCornerShape(8.dp))
                            .background(VideoColors.GraphiteRaised)
                            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
                            .clickable(enabled = !state.recording, onClick = onOpenClips)
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                    ) {
                        Text(
                            text = "Clips (${state.takes.size})",
                            color = if (state.recording) VideoColors.AshMuted else VideoColors.PaperWhite,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.Medium,
                        )
                    }

                    // Exposure tray toggle
                    CompactChip(
                        label = if (state.exposure.shutterPreset == RbrawFormat.ShutterPreset.AUTO) {
                            "EXP Auto"
                        } else {
                            state.exposure.shutterPreset.label(state.frameRate.fps)
                        },
                        selected = tray == ControlTray.EXPOSURE,
                        enabled = true,
                        onClick = { tray = if (tray == ControlTray.EXPOSURE) ControlTray.NONE else ControlTray.EXPOSURE },
                    )

                    // Big Record Button
                    RecordButton(
                        recording = state.recording,
                        onClick = onRecordClick,
                    )

                    // Look tray toggle
                    CompactChip(
                        label = "Look",
                        selected = tray == ControlTray.LOOK,
                        enabled = true,
                        onClick = { tray = if (tray == ControlTray.LOOK) ControlTray.NONE else ControlTray.LOOK },
                    )
                }
            }
        }
    }
}

@Composable
private fun TopTelemetryBar(
    state: VideoUiState,
    onOpenDiagnostics: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .background(VideoColors.GraphiteSurface)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            val fpsText = if (state.telemetry.fps > 0.5) {
                String.format(Locale.US, "%.1f fps", state.telemetry.fps)
            } else "${state.frameRate.fps} fps"
            val fpsGood = kotlin.math.abs(state.telemetry.fps - state.frameRate.fps) <= 1.5
            Text(
                text = fpsText,
                color = if (fpsGood) VideoColors.SafelightAmber else VideoColors.PaperWhite,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = "${RbrawFormat.formatShutter(state.telemetry.exposureTimeNs)} (${
                    RbrawFormat.formatShutterAngle(state.telemetry.exposureTimeNs, state.frameRate.fps)
                })",
                color = VideoColors.PaperWhite,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
            Text(
                text = "ISO ${state.telemetry.iso}",
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
        }

        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            if (!state.temperatureC.isNaN()) {
                // Battery sensor: the phone's own temperature; amber from 40 °C (long takes throttle), red at Hot.
                val hot = state.thermalLevel.isWarning
                val warm = state.temperatureC >= WARM_C || (!state.thermalHeadroom.isNaN() && state.thermalHeadroom >= 0.85f)
                Text(
                    text = String.format(Locale.US, "%.1f°C", state.temperatureC),
                    color = when {
                        hot -> VideoColors.WarningRed
                        warm -> VideoColors.SafelightAmber
                        else -> VideoColors.AshMuted
                    },
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                    fontWeight = if (hot || warm) FontWeight.Bold else FontWeight.Normal,
                )
            }
            if (state.thermalLevel.isWarning) {
                Text(
                    text = state.thermalLevel.label,
                    color = VideoColors.WarningRed,
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Bold,
                )
            }
            Box(
                modifier = Modifier
                    .clip(RoundedCornerShape(6.dp))
                    .background(VideoColors.GraphiteRaised)
                    .border(1.dp, VideoColors.Hairline, RoundedCornerShape(6.dp))
                    .clickable(enabled = !state.recording, onClick = onOpenDiagnostics)
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                Text(
                    text = "Probe",
                    color = VideoColors.PaperWhite,
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Medium,
                )
            }
        }
    }
}

@Composable
private fun RecordingHudCard(state: VideoUiState) {
    val st = state.writerStats
    val cap = st.ringCapacity.coerceAtLeast(1)
    val fill = (st.queuedFrames.toFloat() / cap.toFloat()).coerceIn(0f, 1f)
    val barColor = when {
        fill > 0.75f -> VideoColors.WarningRed
        fill > 0.45f -> VideoColors.SafelightAmber
        else -> VideoColors.HealthyGreen
    }

    Column(
        modifier = Modifier
            .clip(RoundedCornerShape(8.dp))
            .background(Color(0xCC121212))
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
            .padding(horizontal = 10.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Box(
                modifier = Modifier
                    .size(8.dp)
                    .clip(CircleShape)
                    .background(VideoColors.RecordRed),
            )
            Text(
                text = "REC ${RbrawFormat.formatDuration(state.recordingElapsedSec)}",
                color = VideoColors.PaperWhite,
                fontFamily = FontFamily.Monospace,
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = "· ${st.framesWritten}f",
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
            Text(
                text = "· ${st.droppedFrames} drop",
                color = if (st.droppedFrames > 0) VideoColors.WarningRed else VideoColors.HealthyGreen,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
            )
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // Ring buffer bar
            Box(
                modifier = Modifier
                    .width(72.dp)
                    .height(6.dp)
                    .clip(RoundedCornerShape(3.dp))
                    .background(VideoColors.GraphiteRaised),
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxHeight()
                        .fillMaxWidth(fill)
                        .background(barColor),
                )
            }
            Text(
                text = "BUF ${st.queuedFrames}/$cap · ${String.format(Locale.US, "%.0f", st.throughputMBps)} MB/s",
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 11.sp,
            )
        }
    }
}

@Composable
private fun AudioVuMeter(
    leftDb: Float,
    rightDb: Float,
    source: String,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(Color(0xCC121212))
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
            .padding(horizontal = 8.dp, vertical = 5.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(
            text = "WAV $source",
            color = VideoColors.AshMuted,
            fontFamily = FontFamily.Monospace,
            fontSize = 10.sp,
        )
        VuBar("L", leftDb)
        VuBar("R", rightDb)
    }
}

@Composable
private fun VuBar(label: String, db: Float) {
    val norm = ((db + 60f) / 60f).coerceIn(0f, 1f)
    val color = when {
        db > -3f -> VideoColors.WarningRed
        db > -12f -> VideoColors.SafelightAmber
        else -> VideoColors.HealthyGreen
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, color = VideoColors.AshMuted, fontFamily = FontFamily.Monospace, fontSize = 10.sp)
        Box(
            modifier = Modifier
                .width(56.dp)
                .height(5.dp)
                .clip(RoundedCornerShape(2.dp))
                .background(VideoColors.GraphiteRaised),
        ) {
            Box(
                modifier = Modifier
                    .fillMaxHeight()
                    .fillMaxWidth(norm)
                    .background(color),
            )
        }
    }
}

@Composable
private fun ExposureControlTray(
    state: VideoUiState,
    onSelectShutter: (RbrawFormat.ShutterPreset) -> Unit,
    onSelectIso: (Int?) -> Unit,
    onEvCompensation: (Float) -> Unit,
    onToggleLockOnRecord: () -> Unit,
) {
    val isoSteps = listOf(50, 100, 200, 400, 800, 1600, 3200)
    val evRange = compensationRange(state.activeLens)
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(VideoColors.InkBlack)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Shutter", color = VideoColors.AshMuted, fontSize = 12.sp)
            for (p in RbrawFormat.ShutterPreset.entries) {
                CompactChip(
                    label = p.label(state.frameRate.fps),
                    selected = state.exposure.shutterPreset == p,
                    enabled = true,
                    onClick = { onSelectShutter(p) },
                )
            }
        }

        if (state.exposure.shutterPreset != RbrawFormat.ShutterPreset.AUTO || state.exposure.manualIso != null) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("ISO", color = VideoColors.AshMuted, fontSize = 12.sp)
                CompactChip(
                    label = "Auto",
                    selected = state.exposure.manualIso == null,
                    enabled = true,
                    onClick = { onSelectIso(null) },
                )
                for (iso in isoSteps) {
                    CompactChip(
                        label = "$iso",
                        selected = state.exposure.manualIso == iso,
                        enabled = true,
                        onClick = { onSelectIso(iso) },
                    )
                }
            }
        } else {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = String.format(Locale.US, "EV %+.1f", state.exposure.evCompensation),
                    color = VideoColors.AshMuted,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 12.sp,
                )
                Slider(
                    value = state.exposure.evCompensation.coerceIn(evRange),
                    onValueChange = onEvCompensation,
                    valueRange = evRange,
                    steps = ((evRange.endInclusive - evRange.start) * 3f).roundToInt() - 1,
                    colors = SliderDefaults.colors(
                        thumbColor = VideoColors.SafelightAmber,
                        activeTrackColor = VideoColors.SafelightAmber,
                        inactiveTrackColor = VideoColors.GraphiteRaised,
                    ),
                    modifier = Modifier.weight(1f),
                )
            }
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Lock", color = VideoColors.AshMuted, fontSize = 12.sp)
            CompactChip(
                label = "On record",
                selected = state.lockOnRecord,
                enabled = !state.recording,
                onClick = onToggleLockOnRecord,
            )
            Text(
                "Long-press the picture to lock on a spot",
                color = VideoColors.AshMuted,
                fontSize = 11.sp,
            )
        }
    }
}

@Composable
private fun LookControlTray(
    state: VideoUiState,
    onSelectMonitorMode: (MonitorMode) -> Unit,
    onSelectLook: (app.rawboy.auto.looks.Look) -> Unit,
    onMonitorExposure: (Float) -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(VideoColors.InkBlack)
            .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Monitor:",
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 11.sp,
            )
            for (mode in MonitorMode.entries) {
                CompactChip(
                    label = mode.label,
                    selected = state.monitorMode == mode,
                    enabled = true,
                    onClick = { onSelectMonitorMode(mode) },
                )
            }
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            for (look in state.looks) {
                CompactChip(
                    label = look.name,
                    selected = state.selectedLook.id == look.id,
                    enabled = true,
                    onClick = { onSelectLook(look) },
                )
            }
        }
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                text = String.format(Locale.US, "Mon %+.1f EV", state.monitorExposureEv),
                color = VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 12.sp,
            )
            Slider(
                value = state.monitorExposureEv,
                onValueChange = onMonitorExposure,
                valueRange = -2f..2f,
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

@Composable
fun CompactChip(
    label: String,
    selected: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val bg = when {
        selected -> VideoColors.SafelightAmber
        else -> VideoColors.GraphiteRaised
    }
    val fg = when {
        selected -> VideoColors.AmberInk
        !enabled -> VideoColors.AshMuted
        else -> VideoColors.PaperWhite
    }
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .border(1.dp, if (selected) VideoColors.SafelightAmber else VideoColors.Hairline, RoundedCornerShape(6.dp))
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 6.dp),
    ) {
        Text(
            text = label,
            color = fg,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
        )
    }
}

@Composable
private fun HudPill(
    text: String,
    accent: Boolean,
    modifier: Modifier = Modifier,
) {
    Box(
        modifier = modifier
            .clip(RoundedCornerShape(6.dp))
            .background(Color(0xB8121212))
            .border(1.dp, if (accent) VideoColors.SafelightAmber else VideoColors.Hairline, RoundedCornerShape(6.dp))
            .padding(horizontal = 8.dp, vertical = 4.dp),
    ) {
        Text(
            text = text,
            color = if (accent) VideoColors.SafelightAmber else VideoColors.PaperWhite,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.sp,
        )
    }
}

@Composable
private fun RecordButton(
    recording: Boolean,
    onClick: () -> Unit,
) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(64.dp)
            .clip(CircleShape)
            .border(3.dp, VideoColors.PaperWhite, CircleShape)
            .clickable(onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(if (recording) 24.dp else 46.dp)
                .clip(if (recording) RoundedCornerShape(5.dp) else CircleShape)
                .background(VideoColors.RecordRed),
        )
    }
}

/**
 * Exposure compensation the lens accepts (Camera2's range × step), in thirds of a stop, within ±3 EV. ±2 EV when the lens
 * doesn't say.
 */
private fun compensationRange(lens: RawVideoCameraController.RawLens?): ClosedFloatingPointRange<Float> {
    val c = lens?.characteristics ?: return -2f..2f
    val range = c.get(android.hardware.camera2.CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE) ?: return -2f..2f
    val step = c.get(android.hardware.camera2.CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toFloat() ?: return -2f..2f
    val lo = (kotlin.math.ceil(range.lower * step * 3f) / 3f).coerceAtLeast(-3f)
    val hi = (kotlin.math.floor(range.upper * step * 3f) / 3f).coerceAtMost(3f)
    return if (hi > lo) lo..hi else -2f..2f
}
