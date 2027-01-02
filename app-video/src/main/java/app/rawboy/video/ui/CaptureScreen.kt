package app.rawboy.video.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalMinimumInteractiveComponentSize
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.gimbal.Gimbal
import app.rawboy.gl.RawPreviewFrames
import app.rawboy.video.DEFAULT_MONITOR_MODE
import app.rawboy.video.MonitorMode
import app.rawboy.video.VideoUiState
import app.rawboy.video.capture.RawVideoCameraController
import app.rawboy.video.capture.SsdRules
import app.rawboy.video.capture.SubjectFollower
import app.rawboy.video.raw.RbrawFormat
import app.rawboy.view.CompactSlider
import app.rawboy.view.HelpButton
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.StateFlow
import java.util.Locale
import kotlin.math.abs
import kotlin.math.min
import kotlin.math.roundToInt

private enum class ControlTray { NONE, FORMAT, EXPOSURE, LOOK }

/** Battery temperature from which the readout turns amber. */
private const val WARM_C = 40f

/** How long a non-locked tap-to-focus reticle stays visible on the viewfinder. */
private const val FOCUS_RETICLE_MS = 2200L

@Composable
fun CaptureScreen(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
    displayTurns: Int,
    onSurfaceTexture: (android.graphics.SurfaceTexture) -> Unit,
    onSelectLens: (RawVideoCameraController.RawLens) -> Unit,
    onSelectCrop: (RbrawFormat.CropPreset) -> Unit,
    onSelectCodec: (RbrawFormat.RecordingCodec) -> Unit,
    onSelectHwBitrate: (RbrawFormat.HwBitratePreset) -> Unit,
    onSelectSensorBus: (RbrawFormat.SensorBusFormat) -> Unit,
    onRestoreDefaults: () -> Unit,
    onToggleMotionData: () -> Unit,
    onSelectMonitorMode: (MonitorMode) -> Unit,
    onSelectShutter: (RbrawFormat.ShutterPreset) -> Unit,
    onSelectIso: (Int?) -> Unit,
    onToggleAeLock: () -> Unit,
    onEvCompensation: (Float) -> Unit,
    onToggleOis: () -> Unit,
    onToggleTorch: () -> Unit,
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
    followedSpot: StateFlow<SubjectFollower.Spot?>,
    onTrackLuma: (Int, Int, ByteArray) -> Unit,
    onStopFollowing: () -> Unit,
    onGimbal: (Boolean) -> Unit,
    onForgetGimbal: () -> Unit,
) {
    var tray by remember { mutableStateOf(ControlTray.NONE) }
    var guide by remember { mutableStateOf(FrameGuide.OFF) }
    var tapSpot by remember { mutableStateOf<Pair<Float, Float>?>(null) }
    var tapSeq by remember { mutableIntStateOf(0) }
    var confirmRestore by remember { mutableStateOf(false) }

    // Dismiss any open control tray before letting system back leave the app.
    BackHandler(enabled = tray != ControlTray.NONE) {
        tray = ControlTray.NONE
    }

    // Auto-hide transient tap focus reticle after a moment unless AE/AF lock is holding that spot.
    LaunchedEffect(tapSeq, state.lockedAtSpot, state.exposure.aeLocked) {
        if (tapSpot != null && !(state.lockedAtSpot && state.exposure.aeLocked)) {
            delay(FOCUS_RETICLE_MS)
            tapSpot = null
        }
    }
    LaunchedEffect(state.lockedAtSpot) {
        if (!state.lockedAtSpot && !state.exposure.aeLocked) {
            tapSpot = null
        }
    }

    val totalTakes = state.takes.size + state.ssdTakes.size
    val ssdWarning = !state.recordingCodec.isHardwareLog && state.recordToSsd &&
        ((!state.ssdConnected && !state.ssdFallbackToPhone) || !SsdRules.keepsUp(state.estimatedMBps, state.ssdMeasuredMBps))

    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        BoxWithConstraints(
            modifier = Modifier
                .fillMaxSize()
                .safeDrawingPadding(),
        ) {
            val landscape = maxWidth > maxHeight

            VideoCaptureLayout(
                landscape = landscape,
                modifier = Modifier.fillMaxSize(),
                topBar = {
                    TopTelemetryBar(
                        state = state,
                        guide = guide,
                        onCycleGuide = { guide = guide.next() },
                        onToggleTorch = onToggleTorch,
                        onOpenDiagnostics = onOpenDiagnostics,
                    )
                },
                viewfinder = {
                    CaptureViewfinderPane(
                        state = state,
                        rawFrames = rawFrames,
                        displayTurns = displayTurns,
                        guide = guide,
                        tapSpot = tapSpot,
                        onSurfaceTexture = onSurfaceTexture,
                        onTapFocus = { spot, picture ->
                            tapSpot = spot
                            tapSeq++
                            val (nx, ny) = VideoUiHelpers.unrotateTapPoint(picture.first, picture.second, displayTurns)
                            onFocusAt(nx, ny)
                        },
                        onLongPressLock = { spot, picture ->
                            tapSpot = spot
                            tapSeq++
                            val (nx, ny) = VideoUiHelpers.unrotateTapPoint(picture.first, picture.second, displayTurns)
                            onLockAt(nx, ny)
                        },
                        onTapFormatPill = {
                            if (!state.recording) {
                                tray = if (tray == ControlTray.FORMAT) ControlTray.NONE else ControlTray.FORMAT
                            }
                        },
                        onTapMonitorPill = {
                            tray = if (tray == ControlTray.LOOK) ControlTray.NONE else ControlTray.LOOK
                        },
                        followedSpot = followedSpot,
                        onTrackLuma = onTrackLuma,
                        onStopFollowing = onStopFollowing,
                    )
                },
                tray = {
                    if (tray != ControlTray.NONE) {
                        Column(
                            modifier = Modifier
                                .fillMaxWidth()
                                // Laid over the bottom of the viewfinder (both orientations), so the picture never
                                // jumps or rescales when a tray opens or closes.
                                .background(VideoColors.GraphiteSurface.copy(alpha = 0.96f)),
                        ) {
                            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
                            run {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(horizontal = 12.dp, vertical = 4.dp),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = when (tray) {
                                            ControlTray.FORMAT -> "FORMAT & STORAGE"
                                            ControlTray.EXPOSURE -> "EXPOSURE"
                                            ControlTray.LOOK -> "MONITOR & LOOK"
                                            ControlTray.NONE -> ""
                                        },
                                        color = VideoColors.SafelightAmber,
                                        fontSize = 11.sp,
                                        fontWeight = FontWeight.Bold,
                                    )
                                    SmallIconButton(
                                        icon = Icons.Filled.Close,
                                        contentDescription = "Close panel",
                                        onClick = { tray = ControlTray.NONE },
                                    )
                                }
                            }
                            Column(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .heightIn(max = if (landscape) 210.dp else 320.dp)
                                    .verticalScroll(rememberScrollState()),
                            ) {
                                when (tray) {
                                    ControlTray.FORMAT -> FormatControlTray(
                                        state = state,
                                        onSelectCrop = onSelectCrop,
                                        onSelectCodec = onSelectCodec,
                                        onSelectHwBitrate = onSelectHwBitrate,
                                        onSelectSensorBus = onSelectSensorBus,
                                        onToggleFrameRate = onToggleFrameRate,
                                        onToggleRecordTarget = onToggleRecordTarget,
                                        onToggleMotionData = onToggleMotionData,
                                        onToggleOis = onToggleOis,
                                        onGimbal = onGimbal,
                                        onForgetGimbal = onForgetGimbal,
                                        onRestoreDefaults = { confirmRestore = true },
                                    )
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
                            }
                        }
                    }
                },
                deck = {
                    if (landscape) {
                        LandscapeControlRail(
                            state = state,
                            totalTakes = totalTakes,
                            tray = tray,
                            ssdWarning = ssdWarning,
                            onSelectLens = onSelectLens,
                            onToggleAeLock = onToggleAeLock,
                            onToggleTray = { t -> tray = if (tray == t) ControlTray.NONE else t },
                            onRecordClick = onRecordClick,
                            onOpenClips = onOpenClips,
                        )
                    } else {
                        PortraitControlDeck(
                            state = state,
                            totalTakes = totalTakes,
                            tray = tray,
                            ssdWarning = ssdWarning,
                            onSelectLens = onSelectLens,
                            onToggleAeLock = onToggleAeLock,
                            onToggleTray = { t -> tray = if (tray == t) ControlTray.NONE else t },
                            onRecordClick = onRecordClick,
                            onOpenClips = onOpenClips,
                        )
                    }
                },
            )
        }
    }

    if (confirmRestore) {
        ConfirmDeleteDialog(
            title = "Restore defaults?",
            message = "Resets frame (4K 16:9), rate (24p), codec (L10 Lossless), Log bitrate, RAW16 bus, recording target " +
                "(phone), Gyro data, shutter, ISO, exposure, lock on record, monitor mode, film stock and monitor EV.",
            confirmLabel = "Restore",
            onConfirm = {
                confirmRestore = false
                onRestoreDefaults()
            },
            onDismiss = { confirmRestore = false },
        )
    }
}

/**
 * Keeps [viewfinder] in one stable slot across portrait <-> landscape so rotating the phone never
 * recreates the `GLSurfaceView` or interrupts Camera2 streaming.
 */
@Composable
private fun VideoCaptureLayout(
    landscape: Boolean,
    modifier: Modifier = Modifier,
    topBar: @Composable () -> Unit,
    viewfinder: @Composable () -> Unit,
    tray: @Composable () -> Unit,
    deck: @Composable () -> Unit,
) {
    Layout(
        contents = listOf(topBar, viewfinder, tray, deck),
        modifier = modifier,
    ) { (topList, vfList, trayList, deckList), constraints ->
        val w = constraints.maxWidth
        val h = constraints.maxHeight
        val topM = topList.firstOrNull()
        val vfM = vfList.firstOrNull()
        val trayM = trayList.firstOrNull()
        val deckM = deckList.firstOrNull()

        if (landscape) {
            val railW = min(156.dp.roundToPx(), (w * 0.26f).roundToInt()).coerceAtLeast(124.dp.roundToPx())
            val mainW = (w - railW).coerceAtLeast(0)
            val deckP = deckM?.measure(Constraints.fixed(railW, h))
            val topP = topM?.measure(Constraints(minWidth = mainW, maxWidth = mainW, maxHeight = h))
            val topH = topP?.height ?: 0
            val vfH = (h - topH).coerceAtLeast(0)
            val vfP = vfM?.measure(Constraints.fixed(mainW, vfH))
            val trayP = trayM?.measure(Constraints(minWidth = mainW, maxWidth = mainW, maxHeight = vfH))
            val trayH = trayP?.height ?: 0
            layout(w, h) {
                // Place viewfinder first so its GL surface never paints over Compose overlays.
                vfP?.place(0, topH)
                topP?.place(0, 0)
                trayP?.place(0, h - trayH)
                deckP?.place(mainW, 0)
            }
        } else {
            val rowC = Constraints(minWidth = w, maxWidth = w, maxHeight = h)
            val topP = topM?.measure(rowC)
            val topH = topP?.height ?: 0
            val deckP = deckM?.measure(rowC.copy(maxHeight = (h - topH).coerceAtLeast(0)))
            val deckH = deckP?.height ?: 0
            val vfH = (h - topH - deckH).coerceAtLeast(0)
            val vfP = vfM?.measure(Constraints.fixed(w, vfH))
            // The tray covers the bottom of the viewfinder instead of shrinking it.
            val trayP = trayM?.measure(rowC.copy(maxHeight = vfH))
            val trayH = trayP?.height ?: 0
            layout(w, h) {
                vfP?.place(0, topH)
                topP?.place(0, 0)
                trayP?.place(0, h - deckH - trayH)
                deckP?.place(0, h - deckH)
            }
        }
    }
}

@Composable
private fun CaptureViewfinderPane(
    state: VideoUiState,
    rawFrames: RawPreviewFrames,
    displayTurns: Int,
    guide: FrameGuide,
    tapSpot: Pair<Float, Float>?,
    onSurfaceTexture: (android.graphics.SurfaceTexture) -> Unit,
    /** (spot in the pane for the reticle, point in the picture for metering), both as fractions. */
    onTapFocus: (Pair<Float, Float>, Pair<Float, Float>) -> Unit,
    onLongPressLock: (Pair<Float, Float>, Pair<Float, Float>) -> Unit,
    onTapFormatPill: () -> Unit,
    onTapMonitorPill: () -> Unit,
    followedSpot: StateFlow<SubjectFollower.Spot?>,
    onTrackLuma: (Int, Int, ByteArray) -> Unit,
    onStopFollowing: () -> Unit,
) {
    // Upright size of the picture the viewfinder fits into the pane (the recorded crop); guides and taps use its rect.
    val (imageW, imageH) = state.captureDisplayFrame?.let { it.fullWidth to it.fullHeight }
        ?: state.activeLens?.let { lens ->
            val c = RbrawFormat.computeCrop(lens.rawSize.width, lens.rawSize.height, state.cropPreset)
            val swap = lens.sensorOrientation % 180 != 0
            if (swap) c.height to c.width else c.width to c.height
        }
        ?: (0 to 0)
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.Black)
            .pointerInput(displayTurns, imageW, imageH) {
                // Tap: focus & expose. Long press: focus, expose, then lock AE/AF/AWB on that spot.
                fun points(offset: Offset): Pair<Pair<Float, Float>, Pair<Float, Float>> {
                    val pw = size.width.toFloat().coerceAtLeast(1f)
                    val ph = size.height.toFloat().coerceAtLeast(1f)
                    val rect = VideoUiHelpers.fittedRect(pw, ph, imageW, imageH, displayTurns)
                    val spot = (offset.x / pw).coerceIn(0f, 1f) to (offset.y / ph).coerceIn(0f, 1f)
                    return spot to VideoUiHelpers.normalizeInRect(offset.x, offset.y, rect)
                }
                detectTapGestures(
                    onTap = { offset ->
                        val (spot, picture) = points(offset)
                        onTapFocus(spot, picture)
                    },
                    onLongPress = { offset ->
                        val (spot, picture) = points(offset)
                        onLongPressLock(spot, picture)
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
            onTrackLuma = if (state.following) onTrackLuma else null,
            modifier = Modifier.fillMaxSize(),
        )

        // Optional framing guides (Thirds or 2.39:1 cinema scope)
        if (guide != FrameGuide.OFF) {
            FrameGuideOverlay(
                guide = guide,
                imageWidth = imageW,
                imageHeight = imageH,
                displayTurns = displayTurns,
                cropIsScope = state.cropPreset == RbrawFormat.CropPreset.SCOPE_239,
                modifier = Modifier.fillMaxSize(),
            )
        }

        // Focus / AE-AF Lock reticle right where the user tapped
        if (state.following) {
            FollowedReticle(followedSpot, imageW, imageH, displayTurns, Modifier.fillMaxSize())
        } else if (tapSpot != null) {
            FocusReticleOverlay(
                spot = tapSpot,
                locked = state.lockedAtSpot && state.exposure.aeLocked,
                modifier = Modifier.fillMaxSize(),
            )
        }

        // Subtle red tally border while recording
        if (state.recording) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .border(2.dp, VideoColors.RecordRed),
            )
        }

        // Top-left live recording HUD or interactive 2-line standby pill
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
                val codecTag = state.recordingCodec.hudTag
                val isHwLog = state.recordingCodec.isHardwareLog
                val tooFast = !isHwLog && state.recordToSsd &&
                    !SsdRules.keepsUp(state.estimatedMBps, state.ssdMeasuredMBps)
                val target = when {
                    isHwLog -> " · Movies"
                    !state.recordToSsd -> ""
                    !state.ssdConnected && state.ssdFallbackToPhone -> " · SSD missing: phone"
                    !state.ssdConnected -> " · SSD missing"
                    tooFast -> " · SSD too slow"
                    else -> " · SSD"
                }
                val warn = tooFast || (!isHwLog && state.recordToSsd && !state.ssdConnected && !state.ssdFallbackToPhone)
                HudPill(
                    text = "$codecTag · $dimLabel · ${state.frameRate.label}",
                    subtext = "~${String.format(Locale.US, "%.0f", state.estimatedMBps)} MB/s · ${
                        RbrawFormat.formatDuration(state.remainingSec)
                    } free$target",
                    accent = warn,
                    subtextAccent = warn,
                    onClick = onTapFormatPill,
                )
            }
        }

        // Top-right stereo audio VU meter while recording
        if (state.recording) {
            AudioVuMeter(
                leftDb = state.audioLeftDb,
                rightDb = state.audioRightDb,
                badge = VideoUiHelpers.audioBadge(
                    hardwareLog = state.recordingCodec.isHardwareLog,
                    source = state.audioActiveSource,
                    micAllowed = state.audioEnabled,
                ),
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .padding(10.dp),
            )
        }

        // Bottom-left interactive monitoring look / fast-preview badge
        val monBadge = when {
            state.isCaptureFastActive && state.recording -> "MON · Fast Raw (12 fps)"
            state.isCaptureFastActive -> "MON · Fast Raw"
            state.monitorMode == MonitorMode.FAST_ON_REC -> "MON · ${state.selectedLook.name} · Fast REC"
            else -> "MON · ${state.selectedLook.name}"
        }
        HudPill(
            text = monBadge,
            accent = state.isCaptureFastActive,
            onClick = onTapMonitorPill,
            modifier = Modifier
                .align(Alignment.BottomStart)
                .padding(10.dp),
        )

        // While the gimbal's slider moves the exposure, and a moment after
        if (state.exposureGliding) {
            val iso = state.exposure.manualIso
            HudPill(
                text = if (iso != null) "ISO $iso" else String.format(Locale.US, "%+.1f EV", state.exposure.evCompensation),
                accent = true,
                modifier = Modifier
                    .align(Alignment.CenterEnd)
                    .padding(10.dp),
            )
        }

        // Bottom-right AF distance / lock readout
        if (state.following) {
            HudPill(
                text = "TRACKING ✕",
                accent = true,
                onClick = onStopFollowing,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(10.dp),
            )
        } else if ((tapSpot != null && !state.recording) || (state.lockedAtSpot && state.exposure.aeLocked)) {
            val af = if (state.telemetry.focusDistance > 0.01f) {
                String.format(Locale.US, "AF %.2fm", 1f / state.telemetry.focusDistance)
            } else "AF"
            HudPill(
                text = if (state.lockedAtSpot && state.exposure.aeLocked) "AE/AF LOCK · $af" else af,
                accent = state.lockedAtSpot && state.exposure.aeLocked,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(10.dp),
            )
        }
    }
}

/**
 * Thirds or a 2.39:1 frame line over the picture itself (the aspect-fitted [imageWidth] x [imageHeight] rect turned
 * by [displayTurns]), not over the letterbox bars. The 2.39:1 guide draws nothing when the crop is already Scope.
 */
@Composable
private fun FrameGuideOverlay(
    guide: FrameGuide,
    imageWidth: Int,
    imageHeight: Int,
    displayTurns: Int,
    cropIsScope: Boolean,
    modifier: Modifier = Modifier,
) {
    Canvas(modifier = modifier) {
        if (size.width <= 0f || size.height <= 0f) return@Canvas
        val r = VideoUiHelpers.fittedRect(size.width, size.height, imageWidth, imageHeight, displayTurns)
        val l = r.left
        val t = r.top
        val w = r.width
        val h = r.height
        if (w <= 0f || h <= 0f) return@Canvas
        when (guide) {
            FrameGuide.THIRDS -> {
                val stroke = 1.dp.toPx()
                val color = Color.White.copy(alpha = 0.28f)
                drawLine(color, Offset(l + w / 3f, t), Offset(l + w / 3f, t + h), stroke)
                drawLine(color, Offset(l + w * 2f / 3f, t), Offset(l + w * 2f / 3f, t + h), stroke)
                drawLine(color, Offset(l, t + h / 3f), Offset(l + w, t + h / 3f), stroke)
                drawLine(color, Offset(l, t + h * 2f / 3f), Offset(l + w, t + h * 2f / 3f), stroke)
            }
            FrameGuide.SCOPE_239 -> {
                if (cropIsScope) return@Canvas
                // 2.39:1 across the picture's long side (wide when the picture is turned upright for a portrait take).
                val wide = w >= h
                val targetAspect = 2.39f
                val stroke = 1.dp.toPx()
                val lineColor = Color.White.copy(alpha = 0.45f)
                val maskColor = Color.Black.copy(alpha = 0.28f)
                if (wide) {
                    val boxH = (w / targetAspect).coerceAtMost(h)
                    val barH = (h - boxH) / 2f
                    drawRect(maskColor, Offset(l, t), androidx.compose.ui.geometry.Size(w, barH))
                    drawRect(maskColor, Offset(l, t + h - barH), androidx.compose.ui.geometry.Size(w, barH))
                    drawLine(lineColor, Offset(l, t + barH), Offset(l + w, t + barH), stroke)
                    drawLine(lineColor, Offset(l, t + h - barH), Offset(l + w, t + h - barH), stroke)
                } else {
                    val boxW = (h / targetAspect).coerceAtMost(w)
                    val barW = (w - boxW) / 2f
                    drawRect(maskColor, Offset(l, t), androidx.compose.ui.geometry.Size(barW, h))
                    drawRect(maskColor, Offset(l + w - barW, t), androidx.compose.ui.geometry.Size(barW, h))
                    drawLine(lineColor, Offset(l + barW, t), Offset(l + barW, t + h), stroke)
                    drawLine(lineColor, Offset(l + w - barW, t), Offset(l + w - barW, t + h), stroke)
                }
            }
            FrameGuide.OFF -> Unit
        }
    }
}

/** The reticle on the followed subject, faint while it is out of sight. Only this redraws as the subject moves. */
@Composable
private fun FollowedReticle(
    followed: StateFlow<SubjectFollower.Spot?>,
    imageWidth: Int,
    imageHeight: Int,
    displayTurns: Int,
    modifier: Modifier = Modifier,
) {
    val spot = followed.collectAsState().value ?: return
    BoxWithConstraints(modifier) {
        val w = constraints.maxWidth.toFloat().coerceAtLeast(1f)
        val h = constraints.maxHeight.toFloat().coerceAtLeast(1f)
        val rect = VideoUiHelpers.fittedRect(w, h, imageWidth, imageHeight, displayTurns)
        val (x, y) = VideoUiHelpers.rotateToDisplay(spot.x, spot.y, displayTurns)
        FocusReticleOverlay(
            spot = (rect.left + x * rect.width) / w to (rect.top + y * rect.height) / h,
            locked = true,
            modifier = Modifier.fillMaxSize().alpha(if (spot.hidden) 0.4f else 1f),
        )
    }
}

@Composable
private fun FocusReticleOverlay(
    spot: Pair<Float, Float>,
    locked: Boolean,
    modifier: Modifier = Modifier,
) {
    val color = if (locked) VideoColors.SafelightAmber else VideoColors.PaperWhite
    Canvas(modifier = modifier) {
        val cx = (spot.first * size.width).coerceIn(32.dp.toPx(), (size.width - 32.dp.toPx()).coerceAtLeast(32.dp.toPx()))
        val cy = (spot.second * size.height).coerceIn(32.dp.toPx(), (size.height - 32.dp.toPx()).coerceAtLeast(32.dp.toPx()))
        val half = 26.dp.toPx()
        val arm = 10.dp.toPx()
        val stroke = if (locked) 2.2.dp.toPx() else 1.7.dp.toPx()

        // Four corner brackets
        val corners = listOf(
            Offset(cx - half, cy - half) to Pair(Offset(cx - half + arm, cy - half), Offset(cx - half, cy - half + arm)),
            Offset(cx + half, cy - half) to Pair(Offset(cx + half - arm, cy - half), Offset(cx + half, cy - half + arm)),
            Offset(cx - half, cy + half) to Pair(Offset(cx - half + arm, cy + half), Offset(cx - half, cy + half - arm)),
            Offset(cx + half, cy + half) to Pair(Offset(cx + half - arm, cy + half), Offset(cx + half, cy + half - arm)),
        )
        for ((corner, arms) in corners) {
            drawLine(color, corner, arms.first, stroke, cap = StrokeCap.Round)
            drawLine(color, corner, arms.second, stroke, cap = StrokeCap.Round)
        }
        // Subtle center dot
        drawCircle(color, radius = if (locked) 3.dp.toPx() else 2.dp.toPx(), center = Offset(cx, cy))
    }
}

@Composable
private fun PortraitControlDeck(
    state: VideoUiState,
    totalTakes: Int,
    tray: ControlTray,
    ssdWarning: Boolean,
    onSelectLens: (RawVideoCameraController.RawLens) -> Unit,
    onToggleAeLock: () -> Unit,
    onToggleTray: (ControlTray) -> Unit,
    onRecordClick: () -> Unit,
    onOpenClips: () -> Unit,
) {
    val manualExposure = state.exposure.shutterPreset.isManual || state.exposure.manualIso != null
    val expModified = manualExposure || abs(state.exposure.evCompensation) > 0.05f || state.lockOnRecord
    val lookModified = state.monitorMode != DEFAULT_MONITOR_MODE || abs(state.monitorExposureEv) > 0.05f
    val fmtSummary = VideoUiHelpers.formatSummary(
        crop = state.cropPreset,
        frameRate = state.frameRate,
        codec = state.recordingCodec,
        recordToSsd = state.recordToSsd,
        motionData = state.motionData,
    )

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(VideoColors.GraphiteSurface),
    ) {
        HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            // Row 1: Lens segmented control | Format summary pill | AE/WB Lock button
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (state.lenses.isNotEmpty()) {
                    LensSegmentedGroup(
                        lenses = state.lenses,
                        activeLens = state.activeLens,
                        enabled = !state.recording,
                        onSelectLens = onSelectLens,
                    )
                }

                CompactChip(
                    label = fmtSummary,
                    selected = tray == ControlTray.FORMAT,
                    enabled = !state.recording,
                    warning = ssdWarning,
                    onClick = { onToggleTray(ControlTray.FORMAT) },
                    modifier = Modifier.weight(1f),
                )

                AeLockButton(
                    locked = state.exposure.aeLocked,
                    manualExposure = manualExposure,
                    compact = false,
                    onClick = onToggleAeLock,
                )
            }

            // Row 2: Clips | RECORD (always centred) | EXP + Look
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                    ActionButton(
                        label = "Clips ($totalTakes)",
                        tone = ActionTone.SECONDARY,
                        enabled = !state.recording,
                        onClick = onOpenClips,
                    )
                }

                RecordButton(
                    recording = state.recording,
                    onClick = onRecordClick,
                )

                Box(modifier = Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CompactChip(
                            label = VideoUiHelpers.compactShutterLabel(state.exposure.shutterPreset, state.frameRate.fps),
                            selected = tray == ControlTray.EXPOSURE,
                            enabled = true,
                            showDot = expModified,
                            onClick = { onToggleTray(ControlTray.EXPOSURE) },
                        )
                        CompactChip(
                            label = "Look",
                            selected = tray == ControlTray.LOOK,
                            enabled = true,
                            showDot = lookModified,
                            onClick = { onToggleTray(ControlTray.LOOK) },
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun LandscapeControlRail(
    state: VideoUiState,
    totalTakes: Int,
    tray: ControlTray,
    ssdWarning: Boolean,
    onSelectLens: (RawVideoCameraController.RawLens) -> Unit,
    onToggleAeLock: () -> Unit,
    onToggleTray: (ControlTray) -> Unit,
    onRecordClick: () -> Unit,
    onOpenClips: () -> Unit,
) {
    val manualExposure = state.exposure.shutterPreset.isManual || state.exposure.manualIso != null
    val expModified = manualExposure || abs(state.exposure.evCompensation) > 0.05f || state.lockOnRecord
    val lookModified = state.monitorMode != DEFAULT_MONITOR_MODE || abs(state.monitorExposureEv) > 0.05f

    Row(modifier = Modifier.fillMaxSize().background(VideoColors.GraphiteSurface)) {
        VerticalDivider(color = VideoColors.Hairline, thickness = 1.dp)
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 8.dp, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            // Top: Lenses
            if (state.lenses.isNotEmpty()) {
                LensSegmentedGroup(
                    lenses = state.lenses,
                    activeLens = state.activeLens,
                    enabled = !state.recording,
                    onSelectLens = onSelectLens,
                    // A phone with four or more lenses scrolls instead of clipping the last one.
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                )
            }

            // Upper-mid: Format + Lock
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CompactChip(
                    label = state.cropPreset.shortLabel,
                    selected = tray == ControlTray.FORMAT,
                    enabled = !state.recording,
                    warning = ssdWarning,
                    showDot = state.recordToSsd || state.motionData,
                    onClick = { onToggleTray(ControlTray.FORMAT) },
                    modifier = Modifier.weight(1f),
                )
                AeLockButton(
                    locked = state.exposure.aeLocked,
                    manualExposure = manualExposure,
                    compact = true,
                    onClick = onToggleAeLock,
                )
            }

            // Center: Record button (under the right thumb)
            RecordButton(
                recording = state.recording,
                onClick = onRecordClick,
            )

            // Lower-mid: EXP + Look
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                CompactChip(
                    label = VideoUiHelpers.compactShutterLabel(state.exposure.shutterPreset, state.frameRate.fps),
                    selected = tray == ControlTray.EXPOSURE,
                    enabled = true,
                    showDot = expModified,
                    onClick = { onToggleTray(ControlTray.EXPOSURE) },
                    modifier = Modifier.weight(1f),
                    horizontalPadding = 7.dp,
                )
                CompactChip(
                    label = "Look",
                    selected = tray == ControlTray.LOOK,
                    enabled = true,
                    showDot = lookModified,
                    onClick = { onToggleTray(ControlTray.LOOK) },
                    modifier = Modifier.weight(1f),
                    horizontalPadding = 7.dp,
                )
            }

            // Bottom: Clips
            ActionButton(
                label = "Clips ($totalTakes)",
                tone = ActionTone.SECONDARY,
                enabled = !state.recording,
                onClick = onOpenClips,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }
}

@Composable
private fun LensSegmentedGroup(
    lenses: List<RawVideoCameraController.RawLens>,
    activeLens: RawVideoCameraController.RawLens?,
    enabled: Boolean,
    onSelectLens: (RawVideoCameraController.RawLens) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(VideoColors.GraphiteRaised)
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
            .padding(2.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (lens in lenses) {
            val selected = activeLens?.label == lens.label
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .defaultMinSize(minWidth = 38.dp, minHeight = 36.dp)
                    .clip(RoundedCornerShape(6.dp))
                    .background(if (selected) VideoColors.SafelightAmber else Color.Transparent)
                    .clickable(enabled = enabled, role = Role.Button, onClick = { onSelectLens(lens) })
                    .padding(horizontal = 8.dp, vertical = 4.dp),
            ) {
                Text(
                    text = lens.label,
                    color = when {
                        selected -> VideoColors.AmberInk
                        !enabled -> VideoColors.AshMuted
                        else -> VideoColors.PaperWhite
                    },
                    fontSize = 12.sp,
                    fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                )
            }
        }
    }
}

@Composable
private fun AeLockButton(
    locked: Boolean,
    manualExposure: Boolean,
    compact: Boolean,
    onClick: () -> Unit,
) {
    val label = if (manualExposure) "WB" else "AE"
    val desc = if (manualExposure) {
        if (locked) "Unlock white balance" else "Lock white balance"
    } else {
        if (locked) "Unlock exposure and white balance" else "Lock exposure and white balance"
    }
    val bg = if (locked) VideoColors.SafelightAmber else VideoColors.GraphiteRaised
    val fg = if (locked) VideoColors.AmberInk else VideoColors.PaperWhite
    val border = if (locked) VideoColors.SafelightAmber else VideoColors.Hairline

    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
        modifier = Modifier
            .defaultMinSize(minWidth = 40.dp, minHeight = 36.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .border(1.dp, border, RoundedCornerShape(8.dp))
            .semantics { contentDescription = desc }
            .clickable(role = Role.Button, onClick = onClick)
            .padding(horizontal = if (compact) 8.dp else 10.dp, vertical = 6.dp),
    ) {
        Icon(
            imageVector = Icons.Filled.Lock,
            contentDescription = null,
            tint = fg,
            modifier = Modifier.size(15.dp),
        )
        if (!compact) {
            Spacer(Modifier.width(4.dp))
            Text(
                text = label,
                color = fg,
                fontSize = 12.sp,
                fontWeight = if (locked) FontWeight.Bold else FontWeight.Medium,
            )
        }
    }
}

@Composable
private fun TopTelemetryBar(
    state: VideoUiState,
    guide: FrameGuide,
    onCycleGuide: () -> Unit,
    onToggleTorch: () -> Unit,
    onOpenDiagnostics: () -> Unit,
) {
    Column(modifier = Modifier.fillMaxWidth().background(VideoColors.GraphiteSurface)) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 10.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.weight(1f).horizontalScroll(rememberScrollState()),
            ) {
                val fpsText = if (state.telemetry.fps > 0.5) {
                    String.format(Locale.US, "%.1f fps", state.telemetry.fps)
                } else "${state.frameRate.fps} fps"
                val fpsGood = state.telemetry.fps <= 0.5 || abs(state.telemetry.fps - state.frameRate.fps) <= 1.5
                Text(
                    text = fpsText,
                    // Amber is for warnings here (the temperature beside it): a steady rate stays neutral.
                    color = if (fpsGood) VideoColors.PaperWhite else VideoColors.WarningRed,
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

            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                if (!state.temperatureC.isNaN()) {
                    // Battery sensor: phone's own temperature; amber from 40 °C (long takes throttle), red at Hot.
                    val hot = state.thermalLevel.isWarning
                    val warm = state.temperatureC >= WARM_C ||
                        (!state.thermalHeadroom.isNaN() && state.thermalHeadroom >= 0.85f)
                    Text(
                        text = String.format(Locale.US, "%.0f°C", state.temperatureC),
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
                if (state.torchAvailable) {
                    // The flash LED held on while filming; can be switched mid-take.
                    SmallIconButton(
                        icon = VideoIcons.Torch,
                        contentDescription = if (state.torchOn) "Torch on" else "Torch off",
                        active = state.torchOn,
                        onClick = onToggleTorch,
                    )
                }
                SmallIconButton(
                    icon = VideoIcons.GridOn,
                    contentDescription = "Frame guide: ${guide.label}",
                    active = guide != FrameGuide.OFF,
                    onClick = onCycleGuide,
                )
                SmallIconButton(
                    icon = VideoIcons.Speed,
                    contentDescription = "Hardware probe and storage benchmark",
                    enabled = !state.recording,
                    onClick = onOpenDiagnostics,
                )
                CompositionLocalProvider(LocalMinimumInteractiveComponentSize provides 0.dp) {
                    Box(modifier = Modifier.size(40.dp), contentAlignment = Alignment.Center) {
                        HelpButton(
                            title = "RawBoy Video",
                            sections = VIDEO_HELP_SECTIONS,
                            licences = true,
                        )
                    }
                }
            }
        }
        HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)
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
            .background(VideoColors.Scrim)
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
    badge: AudioBadge,
    modifier: Modifier = Modifier,
) {
    Column(
        modifier = modifier
            .clip(RoundedCornerShape(8.dp))
            .background(VideoColors.Scrim)
            .border(1.dp, VideoColors.Hairline, RoundedCornerShape(8.dp))
            .padding(horizontal = 8.dp, vertical = 5.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp),
    ) {
        Text(
            text = badge.label,
            color = VideoColors.AshMuted,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.sp,
        )
        // Hardware Log (AAC) isn't metered and MIC OFF records nothing: no bars that would sit empty all take.
        if (badge.metered) {
            VuBar("L", leftDb)
            VuBar("R", rightDb)
        }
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
        Text(label, color = VideoColors.AshMuted, fontFamily = FontFamily.Monospace, fontSize = 11.sp)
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
private fun FormatControlTray(
    state: VideoUiState,
    onSelectCrop: (RbrawFormat.CropPreset) -> Unit,
    onSelectCodec: (RbrawFormat.RecordingCodec) -> Unit,
    onSelectHwBitrate: (RbrawFormat.HwBitratePreset) -> Unit,
    onSelectSensorBus: (RbrawFormat.SensorBusFormat) -> Unit,
    onToggleFrameRate: () -> Unit,
    onToggleRecordTarget: () -> Unit,
    onToggleMotionData: () -> Unit,
    onToggleOis: () -> Unit,
    onGimbal: (Boolean) -> Unit,
    onForgetGimbal: () -> Unit,
    onRestoreDefaults: () -> Unit,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        // Crop / Resolution
        TrayRow(label = "Frame") {
            for (preset in RbrawFormat.CropPreset.entries) {
                CompactChip(
                    label = preset.label,
                    selected = state.cropPreset == preset,
                    enabled = !state.recording,
                    onClick = { onSelectCrop(preset) },
                )
            }
        }

        // Codec / Compression (default: L10 Lossless)
        TrayRow(label = "Codec") {
            for (codec in RbrawFormat.RecordingCodec.entries) {
                val supported = codec != RbrawFormat.RecordingCodec.LOG_AV1 || state.hwAv1Supported
                CompactChip(
                    label = codec.chipLabel,
                    selected = state.recordingCodec == codec,
                    enabled = !state.recording && supported,
                    onClick = { onSelectCodec(codec) },
                )
            }
        }

        // Hardware Log bitrate / GOP preset (only when Log HEVC or Log AV1 is active)
        if (state.recordingCodec.isHardwareLog) {
            TrayRow(label = "Bitrate") {
                for (preset in RbrawFormat.HwBitratePreset.entries) {
                    CompactChip(
                        label = preset.label,
                        selected = state.hwBitratePreset == preset,
                        enabled = !state.recording,
                        onClick = { onSelectHwBitrate(preset) },
                    )
                }
            }
        }

        // Frame rate & optional sensor bus format (RAW16 default vs RAW10 when lens supports it)
        TrayRow(label = "Rate") {
            for (rate in RbrawFormat.FrameRate.entries) {
                val active = state.frameRate == rate
                CompactChip(
                    label = rate.label,
                    selected = active,
                    enabled = !state.recording,
                    onClick = { if (!active) onToggleFrameRate() },
                )
            }
            if (state.activeLensSupportsRaw10) {
                Spacer(Modifier.width(6.dp))
                for (bus in RbrawFormat.SensorBusFormat.entries) {
                    CompactChip(
                        label = bus.label,
                        selected = state.sensorBusFormat == bus,
                        enabled = !state.recording,
                        onClick = { onSelectSensorBus(bus) },
                    )
                }
            }
        }

        // Storage target, stabilization / gyro, and Restore defaults
        TrayRow(label = "Target") {
            if (!state.recordingCodec.isHardwareLog) {
                CompactChip(
                    label = "Phone",
                    selected = !state.recordToSsd,
                    enabled = !state.recording,
                    onClick = { if (state.recordToSsd) onToggleRecordTarget() },
                )
                val ssdWarn = state.recordToSsd &&
                    (!state.ssdConnected || !SsdRules.keepsUp(state.estimatedMBps, state.ssdMeasuredMBps))
                CompactChip(
                    label = state.ssdLabel?.let { "SSD · $it" } ?: "SSD…",
                    selected = state.recordToSsd,
                    enabled = !state.recording,
                    warning = ssdWarn,
                    onClick = { if (!state.recordToSsd) onToggleRecordTarget() },
                )
            } else {
                CompactChip(
                    label = "Movies/RawBoy Video",
                    selected = true,
                    enabled = false,
                    onClick = {},
                )
            }
            Spacer(Modifier.width(6.dp))
            CompactChip(
                label = "Gyro data",
                selected = state.motionData,
                enabled = !state.recording,
                onClick = onToggleMotionData,
            )
            if (state.activeLens?.hasOis == true) {
                CompactChip(
                    label = if (state.exposure.oisEnabled) "OIS On" else "OIS Off",
                    selected = state.exposure.oisEnabled,
                    enabled = true,
                    onClick = onToggleOis,
                )
            }
        }

        TrayRow(label = "Gimbal") {
            CompactChip(
                label = "Osmo Mobile",
                selected = state.gimbalOn,
                enabled = true,
                onClick = { onGimbal(!state.gimbalOn) },
            )
            if (state.gimbalOn) {
                Text(
                    text = if (state.gimbalStatus == Gimbal.Status.CONNECTED) "Connected" else "Searching… Switch it on and close DJI Mimo",
                    color = VideoColors.AshMuted,
                    fontSize = 12.sp,
                    maxLines = 1,
                )
                if (state.gimbalName != null) {
                    CompactChip(
                        label = "Forget ${state.gimbalName}",
                        selected = false,
                        enabled = true,
                        onClick = onForgetGimbal,
                    )
                }
            }
        }

        ActionButton(
            label = "Restore defaults…",
            tone = ActionTone.GHOST,
            enabled = !state.recording,
            onClick = onRestoreDefaults,
        )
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
    val evRange = state.activeLens?.compensationRange ?: -2f..2f
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        TrayRow(label = "Shutter") {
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
            TrayRow(label = "ISO") {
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
            CompactSlider(
                label = "Exposure",
                value = state.exposure.evCompensation.coerceIn(evRange),
                range = evRange,
                default = 0f,
                labelWidth = 72.dp,
                valueWidth = 64.dp,
                format = { String.format(Locale.US, "%+.1f EV", it) },
                onChange = onEvCompensation,
            )
        }

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text("Lock", color = VideoColors.AshMuted, fontSize = 12.sp, modifier = Modifier.width(52.dp))
            CompactChip(
                label = "Lock on record",
                selected = state.lockOnRecord,
                enabled = !state.recording,
                onClick = onToggleLockOnRecord,
            )
            Text(
                text = "Long-press picture to lock spot",
                color = VideoColors.AshMuted,
                fontSize = 12.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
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
            .padding(horizontal = 12.dp, vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        TrayRow(label = "Monitor") {
            for (mode in MonitorMode.entries) {
                CompactChip(
                    label = mode.label,
                    selected = state.monitorMode == mode,
                    enabled = true,
                    onClick = { onSelectMonitorMode(mode) },
                )
            }
        }
        TrayRow(label = "Stock") {
            for (look in state.looks) {
                CompactChip(
                    label = look.name,
                    selected = state.selectedLook.id == look.id,
                    enabled = true,
                    onClick = {
                        // Fast Raw shows no look: picking a stock switches the monitor back to it, as in the player.
                        if (state.monitorMode == MonitorMode.FAST_ALWAYS) onSelectMonitorMode(MonitorMode.GRADED)
                        onSelectLook(look)
                    },
                )
            }
        }
        CompactSlider(
            label = "Mon EV",
            value = state.monitorExposureEv,
            range = -2f..2f,
            default = 0f,
            labelWidth = 72.dp,
            valueWidth = 64.dp,
            format = { String.format(Locale.US, "%+.1f EV", it) },
            onChange = onMonitorExposure,
        )
    }
}

@Composable
private fun TrayRow(
    label: String,
    content: @Composable () -> Unit,
) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text(
            text = label,
            color = VideoColors.AshMuted,
            fontSize = 12.sp,
            modifier = Modifier.width(52.dp),
        )
        Row(
            modifier = Modifier
                .weight(1f)
                .horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            content()
        }
    }
}

@Composable
private fun RecordButton(
    recording: Boolean,
    onClick: () -> Unit,
) {
    val innerSize by animateDpAsState(targetValue = if (recording) 24.dp else 46.dp, label = "recordInnerSize")
    val innerRadius by animateDpAsState(targetValue = if (recording) 6.dp else 23.dp, label = "recordInnerRadius")
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(64.dp)
            .clip(CircleShape)
            .border(3.dp, VideoColors.PaperWhite, CircleShape)
            .semantics { contentDescription = if (recording) "Stop recording" else "Start recording" }
            .clickable(role = Role.Button, onClick = onClick),
    ) {
        Box(
            modifier = Modifier
                .size(innerSize)
                .clip(RoundedCornerShape(innerRadius))
                .background(VideoColors.RecordRed),
        )
    }
}
