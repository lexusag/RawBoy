package app.rawboy.camera.ui

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import app.rawboy.device.DeviceMemory
import app.rawboy.camera.RawPreview
import app.rawboy.camera.i18n.AppLanguage
import app.rawboy.camera.i18n.tr
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import app.rawboy.gimbal.Gimbal
import app.rawboy.lens.FrameAspect
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.unit.Dp
import app.rawboy.view.formatSliderValue
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.material3.LocalContentColor
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.layout.offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import app.rawboy.camera.capture.FlashMode
import app.rawboy.camera.capture.InfoReadout
import app.rawboy.camera.capture.DoubleExposureBlend
import app.rawboy.camera.capture.LongExposureStack
import app.rawboy.camera.capture.ManualExposure
import app.rawboy.camera.capture.ManualControl
import app.rawboy.camera.capture.SnapFocus
import app.rawboy.camera.capture.StreetExposure
import app.rawboy.camera.capture.VideoExposure
import app.rawboy.camera.capture.StreetShutter
import app.rawboy.export.DateStampFormat
import app.rawboy.export.DateStampStyle
import app.rawboy.export.FilmFrameColor
import app.rawboy.export.HeicSupport
import app.rawboy.export.Pentax645Field
import app.rawboy.export.PhotoFrame
import app.rawboy.export.TimeStampFormat
import androidx.compose.runtime.key
import androidx.compose.ui.zIndex
import app.rawboy.camera.qr.QrPayload
import androidx.compose.foundation.layout.widthIn
import androidx.compose.ui.text.style.TextOverflow
import app.rawboy.view.HistogramView
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.MediaStore
import androidx.lifecycle.compose.LifecycleResumeEffect
import android.hardware.camera2.CameraMetadata
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.RepeatMode
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.infiniteRepeatable
import androidx.compose.animation.core.rememberInfiniteTransition
import androidx.compose.animation.core.tween
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.RowScope
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentSize
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.material3.Slider
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.runtime.State
import kotlinx.coroutines.coroutineScope
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.runtime.rememberUpdatedState
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.gl.ViewfinderRenderer
import kotlin.math.min
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import android.content.pm.ApplicationInfo
import app.rawboy.camera.platform.PlatformRegistry
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.ui.text.style.TextAlign
import app.rawboy.auto.looks.Look
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.color.BwFilter
import app.rawboy.camera.BurstMode
import app.rawboy.camera.capture.CaptureDuration
import app.rawboy.camera.ZoomMode
import app.rawboy.lens.ZoomPolicy
import app.rawboy.camera.DepthSource
import app.rawboy.camera.depth.DepthCalibrationActivity
import app.rawboy.camera.VideoFps
import app.rawboy.camera.VideoQuality
import app.rawboy.camera.VideoStabilizationMode
import app.rawboy.camera.VideoDenoiseLevel
import app.rawboy.camera.StabilizedFiles
import app.rawboy.stab.StabCrop
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.CameraStatus
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.Edition
import app.rawboy.camera.PowerLaunchCamera
import app.rawboy.camera.timelapse.IntervalSetup
import app.rawboy.camera.timelapse.SeriesCover
import app.rawboy.camera.timelapse.SeriesDarkScreen
import app.rawboy.camera.timelapse.SeriesFormatMenu
import app.rawboy.camera.timelapse.SeriesNoteCard
import app.rawboy.camera.timelapse.SeriesProgress
import app.rawboy.camera.timelapse.SeriesSpaceWidget
import app.rawboy.camera.timelapse.SeriesStopButton
import app.rawboy.camera.timelapse.SeriesTimer
import app.rawboy.camera.timelapse.SmoothExposureSwitch
import app.rawboy.camera.timelapse.StopSeriesDialog
import app.rawboy.view.LicensesDialog
import app.rawboy.view.CompactSlider
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.Job
import androidx.compose.ui.platform.LocalView
import android.view.HapticFeedbackConstants
import android.os.Build
import kotlin.math.roundToInt

/** Viewfinder with the look controls, shutter and the last photo. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun CameraScreen(
    vm: CameraViewModel,
    requestPermission: () -> Unit,
    requestLocation: () -> Unit,
    requestAudio: () -> Unit,
    openPhoto: (Uri, String) -> Unit,
    shareMedia: (List<Uri>, String) -> Unit,
    editInRawBoy: (Uri, String) -> Unit,
    openQr: (QrPayload) -> Unit,
    shareDeviceReport: () -> Unit,
    shareTuningData: () -> Unit,
) {
    val status by vm.status.collectAsStateWithLifecycle()
    val settings by vm.settings.collectAsStateWithLifecycle()
    val uprightAspect by remember(vm) {
        vm.frame.map { f -> f?.let { it.fullWidth.toFloat() / it.fullHeight } ?: (3f / 4f) }.distinctUntilChanged()
    }.collectAsStateWithLifecycle(3f / 4f)
    val pending by vm.pending.collectAsStateWithLifecycle()
    val unsaved by vm.unsaved.collectAsStateWithLifecycle()
    val merging by vm.merging.collectAsStateWithLifecycle()
    val selfTimerLeft by vm.selfTimerLeft.collectAsStateWithLifecycle()
    val longExposing by vm.longExposing.collectAsStateWithLifecycle()
    val longProgress by vm.longExposureProgress.collectAsStateWithLifecycle()
    val mergeProgress by vm.burstProgress.collectAsStateWithLifecycle()
    val burstStatus by vm.burstStatus.collectAsStateWithLifecycle()
    val lastShot by vm.lastShot.collectAsStateWithLifecycle()
    val sessionOnlyGallery by vm.sessionOnlyGallery.collectAsStateWithLifecycle()
    val sessionSeries by vm.sessionSeries.collectAsStateWithLifecycle()
    val sessionGalleryUris by vm.sessionGalleryUris.collectAsStateWithLifecycle()
    val compare by vm.compare.collectAsStateWithLifecycle()
    val message by vm.message.collectAsStateWithLifecycle()
    val lenses by vm.lenses.collectAsStateWithLifecycle()
    val frontAvailable by vm.frontAvailable.collectAsStateWithLifecycle()
    val focusPoint by vm.focusPoint.collectAsStateWithLifecycle()
    val zoom by vm.zoom.collectAsStateWithLifecycle()
    val displayZoom by vm.displayZoom.collectAsStateWithLifecycle()
    val zoomPresets by vm.zoomPresets.collectAsStateWithLifecycle()
    val dragPoint by vm.dragPoint.collectAsStateWithLifecycle()
    val tracking by vm.tracking.collectAsStateWithLifecycle()
    val trackWanted by vm.trackWanted.collectAsStateWithLifecycle()
    val trackSearching by vm.trackSearching.collectAsStateWithLifecycle()
    val focusSize by vm.controller.focusSize.collectAsStateWithLifecycle()
    val flashAvailable by vm.flashAvailable.collectAsStateWithLifecycle()
    val screenFlashCamera by vm.screenFlashCamera.collectAsStateWithLifecycle()
    val screenFlashLit by vm.screenFlashLit.collectAsStateWithLifecycle()
    val hiRes by vm.hiRes.collectAsStateWithLifecycle()
    val jpegLens by vm.jpegLens.collectAsStateWithLifecycle()
    val lightLevel by vm.lightLevel.collectAsStateWithLifecycle()
    val lowLight by vm.lowLight.collectAsStateWithLifecycle()
    val qrCode by vm.qrCode.collectAsStateWithLifecycle()
    val videoMode by vm.videoMode.collectAsStateWithLifecycle()
    val longModeSet by vm.longMode.collectAsStateWithLifecycle()
    val doubleModeSet by vm.doubleMode.collectAsStateWithLifecycle()
    val doubleFirstHeld by vm.doubleFirstHeld.collectAsStateWithLifecycle()
    val seriesModeSet by vm.seriesMode.collectAsStateWithLifecycle()
    val series by vm.interval.run.collectAsStateWithLifecycle()
    val seriesStarting by vm.seriesStarting.collectAsStateWithLifecycle()
    val seriesDark by vm.interval.dark.collectAsStateWithLifecycle()
    val seriesFree by vm.interval.free.collectAsStateWithLifecycle()
    val seriesNote by vm.seriesNote.collectAsStateWithLifecycle()
    val seriesAsksToStop by vm.interval.asksToStop.collectAsStateWithLifecycle()
    val lastSeries by vm.lastSeries.collectAsStateWithLifecycle()
    val torchAvailable by vm.torchAvailable.collectAsStateWithLifecycle()
    val videoTorch by vm.videoTorch.collectAsStateWithLifecycle()
    val recordingMs by vm.recordingMs.collectAsStateWithLifecycle()
    val videoSaving by vm.videoSaving.collectAsStateWithLifecycle()
    val videoSink by vm.videoSink.collectAsStateWithLifecycle()
    val thermalWarning by vm.thermalWarning.collectAsStateWithLifecycle()
    val heat by vm.heat.collectAsStateWithLifecycle()
    val recordingScreenFps by vm.recordingScreenFps.collectAsStateWithLifecycle()
    val recordingScreenScale by vm.recordingScreenScale.collectAsStateWithLifecycle()
    val recordableViewfinder by vm.recordableViewfinder.collectAsStateWithLifecycle()
    val street by vm.streetActive.collectAsStateWithLifecycle()
    val canSnapFocus by vm.canSnapFocus.collectAsStateWithLifecycle()
    val focusCalibrated by vm.focusCalibrated.collectAsStateWithLifecycle()
    val shutterQueued by vm.shutterQueued.collectAsStateWithLifecycle()
    // Street mode takes precedence over Easy mode when active (e.g. double-press power launch).
    val easy = !street && settings.easy
    val shown = settings.effectiveFor(street)
    // LONG mode (long exposures), the third choice of the mode switch: never in Easy or Street mode.
    val longMode = longModeSet && !videoMode && !easy && !street
    // Double exposure (two shots on one picture), set in FX while in PHOTO: never in Easy or Street mode.
    val doubleMode = doubleModeSet && !videoMode && !easy && !street
    // TIMELAPSE: a series of single frames. While one is shot, or about to be, nothing else can be touched.
    val seriesMode = seriesModeSet && !videoMode && !easy && !street
    val seriesOn = series != null || seriesStarting
    val longStack = settings.longExposureStack.forMemory(DeviceMemory.heavyFeatures)
    val showZoomPills = shown.zoomMode == ZoomMode.ZOOM && (zoomPresets.size > 1 || displayZoom > 1.05f)
    val showLensPills = shown.zoomMode == ZoomMode.LENS_SWITCH && lenses.size > 1
    // Only the AF state of the camera's per-frame metadata, so the screen doesn't recompose 30 times a second.
    val afState by remember(vm) { vm.controller.frames.map { it?.afState }.distinctUntilChanged() }
        .collectAsStateWithLifecycle(null)
    // Street mode's compact exposure readout in a corner (rounded shutter + ISO to avoid high-frequency recomposition).
    // Elsewhere the info readout at the top of the picture says it (InfoReadoutBar).
    val streetExposureText by remember(vm, street) {
        vm.controller.frames.map { f ->
            if (!street || f == null || f.exposureNs <= 0L || f.iso <= 0f) ""
            else "${StreetExposure.formatShutter(f.exposureNs)} · ISO ${((f.iso / 10f).roundToInt() * 10).coerceAtLeast(10)}"
        }.distinctUntilChanged()
    }.collectAsStateWithLifecycle("")
    val manualExposure by vm.manualExposure.collectAsStateWithLifecycle()
    val manualWhite by vm.manualWhite.collectAsStateWithLifecycle()
    val canSetExposure by vm.canSetExposure.collectAsStateWithLifecycle()
    val aeLocked by vm.exposureLocked.collectAsStateWithLifecycle()
    val infoReadout by vm.readout.collectAsStateWithLifecycle()
    // ISO and shutter by hand count where they apply now (with the flash on they wait, and the values are AE's).
    val readoutState = InfoReadout(
        focusLocked = focusPoint != null,
        tracking = tracking,
        aeLocked = aeLocked,
        manualExposure = manualExposure != null && canSetExposure,
        whiteBalanceHeld = manualWhite != null,
        exposureEv = shown.exposureEv,
    )
    val snackbar = remember { SnackbarHostState() }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var showSettings by remember { mutableStateOf(false) }
    val appName = remember { context.applicationInfo.loadLabel(context.packageManager).toString() }
    var showGallery by remember { mutableStateOf(false) }
    // The gallery opens on this series' editor.
    var openSeries by remember { mutableStateOf<String?>(null) }
    var seriesFormats by remember { mutableStateOf(false) }
    var stockTrayOpen by remember { mutableStateOf(false) }
    // The manual panel (ISO, shutter, WB, EV) over the bottom of the picture, and the value its dial turns.
    var manualOpen by rememberSaveable { mutableStateOf(false) }
    var manualSelected by rememberSaveable { mutableStateOf(ManualControl.EV) }
    // LONG mode's presets and lengths, and the FX panel (light leak, frames): over the bottom of the picture too.
    var longPanelOpen by remember { mutableStateOf(false) }
    var fxOpen by remember { mutableStateOf(false) }
    // Video mode's quick Exposure slider tray (standby portrait; while recording, the inline bar takes over).
    var videoEvOpen by remember { mutableStateOf(false) }
    var stockHudSerial by remember { mutableIntStateOf(0) }
    /** The Exposure swipe's ruler while a finger drags it up or down (and a second after), and the job that hides it. */
    var ruler by remember { mutableStateOf<SwipeValue?>(null) }
    var rulerShown by remember { mutableStateOf(false) }
    var rulerJob by remember { mutableStateOf<Job?>(null) }
    var stockHudVisible by remember { mutableStateOf(false) }
    LaunchedEffect(stockHudSerial) {
        if (stockHudSerial > 0) {
            stockHudVisible = true
            delay(STOCK_HUD_MS)
            stockHudVisible = false
        }
    }
    LaunchedEffect(easy, street, recordingMs != null) {
        if (easy || street || recordingMs != null) {
            stockTrayOpen = false
            videoEvOpen = false
        }
        if (easy || street) manualOpen = false
        if (easy || street) fxOpen = false
    }
    LaunchedEffect(longMode) { if (!longMode) longPanelOpen = false }
    LaunchedEffect(seriesMode, seriesOn) {
        seriesFormats = false
        if (seriesMode) fxOpen = false
        if (seriesOn) {
            stockTrayOpen = false
            manualOpen = false
        }
    }
    BackHandler(enabled = seriesOn) { vm.shutter() }
    LaunchedEffect(videoMode) {
        if (videoMode) fxOpen = false else videoEvOpen = false
    }
    // One panel over the picture at a time.
    LaunchedEffect(stockTrayOpen) { if (stockTrayOpen) { manualOpen = false; longPanelOpen = false; fxOpen = false; videoEvOpen = false } }
    LaunchedEffect(manualOpen) { if (manualOpen) { stockTrayOpen = false; longPanelOpen = false; fxOpen = false; videoEvOpen = false } }
    LaunchedEffect(longPanelOpen) { if (longPanelOpen) { stockTrayOpen = false; manualOpen = false; fxOpen = false; videoEvOpen = false } }
    LaunchedEffect(fxOpen) { if (fxOpen) { stockTrayOpen = false; manualOpen = false; longPanelOpen = false; videoEvOpen = false } }
    LaunchedEffect(videoEvOpen) { if (videoEvOpen) { stockTrayOpen = false; manualOpen = false; longPanelOpen = false; fxOpen = false } }
    // Landscape: what the tall slider changes (E, W/F); Exposure first.
    var adjust by rememberSaveable { mutableStateOf(Adjust.EXPOSURE) }
    // Turned sideways the UI turns with the window, the viewfinder picture stays put on the glass.
    val displayRotation = rememberDisplayRotation()
    val turns = viewfinderTurns(displayRotation)
    // Video wants the microphone: asked when the mode is first switched on.
    LaunchedEffect(videoMode) { if (videoMode && !vm.hasAudioPermission()) requestAudio() }
    // The volume keys don't shoot while a sheet or the gallery is open.
    val photoLaunches by vm.photoLaunches.collectAsState()
    LaunchedEffect(photoLaunches) {
        if (photoLaunches > 0) {
            showSettings = false
            showGallery = false
            // Else the next opening of the gallery, maybe over the lock screen, would go to a series seen before.
            openSeries = null
        }
    }
    LaunchedEffect(showSettings, showGallery) { vm.settingsOpen = showSettings || showGallery }
    // The viewfinder isn't drawn under Settings or the gallery (Viewfinder's `paused`): stop the camera's stream too.
    LaunchedEffect(showSettings, showGallery) { vm.setCovered(showSettings || showGallery) }

    // Shutter feedback: the viewfinder blinks dark, the shutter button dips, and a haptic tick.
    val blink = remember { Animatable(0f) }
    val shutterScale = remember { Animatable(1f) }
    val haptics = LocalHapticFeedback.current
    LaunchedEffect(vm) {
        vm.shutterEvents.collect {
            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
            launch {
                shutterScale.snapTo(0.85f)
                shutterScale.animateTo(1f, tween(220))
            }
            blink.snapTo(0f)
            blink.animateTo(0.85f, tween(60))
            blink.animateTo(0f, tween(160))
        }
    }

    LaunchedEffect(message) {
        message?.let {
            snackbar.showSnackbar(it)
            vm.consumeMessage()
        }
    }

    // A Surface, so text and icons get the theme's light content colour on black.
    Surface(color = Color.Black, contentColor = Color.White) {
    Box(Modifier.fillMaxSize()) {
        ScreenFlashEffect(screenFlashLit)
        // Portrait: the bar, viewfinder, controls and shutter row stacked. Landscape (the phone turned sideways):
        // the bar's buttons in a column at the left, the viewfinder, then the S/B/W picker with one tall slider and
        // the shutter column at the right edge, all under the right thumb.
        BoxWithConstraints(
            Modifier
                .fillMaxSize()
                .windowInsetsPadding(WindowInsets.systemBars.union(WindowInsets.displayCutout)),
        ) {
        val landscape = maxWidth > maxHeight
        val statusText = when {
            videoSaving != null -> videoSaving ?: ""
            recordingMs != null -> "● " + formatRecordingTime(recordingMs ?: 0L)
            longExposing -> tr("Long exposure %s% · tap to stop", ((longProgress ?: 0f) * 100).toInt())
            selfTimerLeft != null -> tr("Timer · tap to cancel")
            seriesStarting -> tr("The series is about to start…")
            merging -> tr("Merging frames…")
            pending > 0 && heat.pauseDevelop -> tr("%s waiting for the phone to cool", pending)
            pending > 0 -> tr("Saving %s…", pending)
            unsaved > 0 -> tr("%s unsaved · Retry", unsaved)
            else -> ""
        }
        // The status is the unsaved shots' Retry: tapping it saves them again.
        val retryShown = unsaved > 0 && pending == 0 && !merging && recordingMs == null && !longExposing && selfTimerLeft == null
        val onStatusClick: (() -> Unit)? = if (retryShown) ({ vm.retryUnsaved() }) else null
        // The bar's two ends (as on the iPhone): the flash and burst merge on one, RAW and Settings on the other. A button
        // that isn't offered now keeps its place, so nothing in the bar moves.
        val flashButton = @Composable {
            if (seriesMode) {
                Spacer(Modifier.size(BAR_BUTTON_SIZE))
            } else if (videoMode) {
                // Video: the flash LED held on while filming (also mid-recording); off again on leaving video mode.
                if (torchAvailable) TorchButton(videoTorch, vm::toggleVideoTorch) else Spacer(Modifier.size(BAR_BUTTON_SIZE))
            } else if (flashAvailable && !longMode && !doubleMode) {
                // LONG and double exposures shoot without the flash (it waits for Photo mode).
                FlashButton(settings.flash, screenFlashCamera, vm::cycleFlash)
            } else {
                Spacer(Modifier.size(BAR_BUTTON_SIZE))
            }
        }
        val barStart = @Composable {
            if (street) {
                StreetModePill(onClick = vm::exitStreetMode)
            } else {
                flashButton()
                // Burst merge needs hundreds of MB: hidden under 6 GB (DeviceMemory). LONG stacks frames of its own.
                if (!easy && !videoMode && !longMode && !seriesMode && DeviceMemory.heavyFeatures) {
                    BurstButton(settings.burstMode, settings.burstFrames(lightLevel).takeIf { it > 1 } ?: settings.burstFrameCount, lowLight, hiRes, flashAvailable && settings.flash != FlashMode.OFF && !doubleMode) { vm.setBurstMode(settings.burstMode.next()) }
                }
            }
        }
        val barEnd = @Composable {
            if (street || (!videoMode && !seriesMode)) RawButton(settings.keepDng) { vm.setKeepDng(!settings.keepDng) }
            if (easy && !street && !videoMode) {
                // Easy mode has no FX panel: its shape and frame stay up here.
                AspectButton(settings.frameAspect, uprightAspect, vm::setFrameAspect)
                FrameButton(settings.photoFrame) { vm.togglePhotoFrame() }
            }
            if (!seriesOn) {
                IconButton(onClick = { showSettings = true }) {
                    Icon(Icons.Filled.Settings, contentDescription = tr("Settings"))
                }
            }
        }
        val selectMode = { mode: CaptureMode ->
            when (mode) {
                CaptureMode.PHOTO -> { vm.setVideoMode(false); vm.setLongMode(false); vm.setSeriesMode(false) }
                CaptureMode.TIMELAPSE -> vm.setSeriesMode(true)
                CaptureMode.LONG -> vm.setLongMode(true)
                CaptureMode.VIDEO -> vm.setVideoMode(true)
            }
        }
        val captureMode = when {
            videoMode -> CaptureMode.VIDEO
            longMode -> CaptureMode.LONG
            seriesMode -> CaptureMode.TIMELAPSE
            else -> CaptureMode.PHOTO
        }
        // Stays while it is on, even on a lens it can't use (the shutter says so), so it can always be turned off.
        val doubleChipShown = !easy && !street && !videoMode && !seriesMode && recordingMs == null && (doubleMode || (!jpegLens && !hiRes))
        val doublePill = @Composable {
            DoubleExposurePill(
                blend = settings.doubleExposureBlend,
                onDiscard = vm::discardDoubleExposure,
            )
        }
        val longPill = @Composable {
            LongExposurePill(
                stack = longStack,
                seconds = settings.longExposure,
                open = longPanelOpen,
                inactive = hiRes,
                onClick = { longPanelOpen = !longPanelOpen },
            )
        }
        val fxButton = @Composable {
            FxButton(
                halation = settings.extremeHalation,
                leak = settings.randomLightLeak,
                frame = settings.photoFrame != PhotoFrame.NONE,
                portrait = settings.portraitActive && DeviceMemory.heavyFeatures,
                open = fxOpen,
                onClick = { fxOpen = !fxOpen },
            )
        }
        val lastPhoto = @Composable {
            Box(Modifier.size(56.dp)) {
                val made = lastSeries
                if (seriesOn) {
                    // Nothing leaves the camera while a series runs.
                } else if (made != null) {
                    SeriesCover(vm.interval.store, made, Modifier.fillMaxSize().clip(RoundedCornerShape(8.dp))) {
                        openSeries = made
                        showGallery = true
                    }
                } else lastShot?.let { shot ->
                    Image(
                        shot.thumbnail.asImageBitmap(),
                        contentDescription = tr("Last photo"),
                        contentScale = ContentScale.Crop,
                        modifier = Modifier
                            .fillMaxSize()
                            .clip(RoundedCornerShape(8.dp))
                            .clickable { showGallery = true },
                    )
                }
            }
        }
        val stopLabel = when {
            videoSaving != null -> tr("Saving video")
            recordingMs != null -> tr("Stop recording")
            longExposing -> tr("Stop long exposure")
            selfTimerLeft != null -> tr("Cancel timer")
            seriesStarting -> tr("Cancel the series")
            else -> null
        }
        val modeSwitchEnabled = recordingMs == null && !longExposing && selfTimerLeft == null && !seriesOn
        // The next photo's frame count (1, 4, or 8) for the shutter ring and seconds badge: matches CameraViewModel.shootNow.
        val plannedPhotoFrames = if (status == CameraStatus.READY && !videoMode && !longMode && !seriesMode && !longExposing) {
            if (!hiRes && !jpegLens && (!flashAvailable || shown.flash == FlashMode.OFF || doubleMode)) {
                shown.burstFrames(lightLevel)
            } else {
                1
            }
        } else null
        val mergeArmed = (merging && !longExposing) || (plannedPhotoFrames ?: 1) > 1
        val shutterButton = @Composable {
            val running = series
            if (running != null) SeriesStopButton(running, 76.dp, onClick = vm::shutter)
            else Shutter(
                enabled = videoSaving == null && (seriesStarting || selfTimerLeft != null || (status == CameraStatus.OPENING && !videoMode) || (status == CameraStatus.READY && (!merging || longExposing))),
                busy = videoSaving != null,
                video = videoMode,
                size = if (easy || street) EASY_SHUTTER_SIZE else 76.dp,
                stopLabel = stopLabel,
                queued = shutterQueued,
                merge = mergeArmed,
                plannedFrames = plannedPhotoFrames,
                exposureNs = infoReadout.exposureNs,
                burstFrameNs = infoReadout.burstFrameNs,
                burstProgress = mergeProgress,
                burstStatus = burstStatus,
                onClick = vm::shutter,
                modifier = Modifier.graphicsLayer {
                    scaleX = shutterScale.value
                    scaleY = shutterScale.value
                },
            )
        }
        val switchButton = @Composable {
            Box(Modifier.size(56.dp), contentAlignment = Alignment.Center) {
                if (frontAvailable && !seriesOn) {
                    Box(
                        Modifier
                            .fillMaxSize()
                            .padding(4.dp)
                            .clip(CircleShape)
                            .background(PlateFill)
                            .clickable(enabled = status != CameraStatus.OPENING, role = Role.Button) { vm.switchFacing() },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            CameraSwitchIcon,
                            contentDescription = if (settings.front) tr("Back camera") else tr("Selfie camera"),
                        )
                    }
                }
            }
        }
        // B&W mode lists only the mono stocks (Film on or not) and has Filter where Warmth is. Film mode lists the film stocks.
        val looks = settings.activeLooks
        val canSwipeStock = !easy && !street && !seriesOn && recordingMs == null && looks.size > 1
        // Up or down on the picture steps Exposure (continuous in video mode, also while recording), with a ruler at the right edge.
        val canSwipeExposure = !easy && !street && !seriesOn && (recordingMs == null || videoMode) && status == CameraStatus.READY
        val view = LocalView.current
        val swipeTick = { tick: ViewfinderSwipe.Tick ->
            when (tick) {
                ViewfinderSwipe.Tick.NONE -> Unit
                ViewfinderSwipe.Tick.LIGHT -> view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                ViewfinderSwipe.Tick.STRONG -> view.performHapticFeedback(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) HapticFeedbackConstants.CONFIRM
                    else HapticFeedbackConstants.LONG_PRESS,
                )
            }
        }
        val stepStock = { delta: Int ->
            if (vm.stepLook(delta) != null) {
                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                if (!stockTrayOpen) stockHudSerial++
                true
            } else {
                false
            }
        }
        val toggleFilm = { on: Boolean ->
            vm.setFilm(on)
            if (!stockTrayOpen) stockHudSerial++
        }
        val toggleMono = { on: Boolean ->
            vm.setMono(on)
            if (!stockTrayOpen) stockHudSerial++
        }
        // Where the picture runs under the bar or the controls (a tall video picture, short screens): a scrim there.
        var underBar by remember { mutableStateOf(false) }
        var underControls by remember { mutableStateOf(false) }
        // While the focus ring is dragged it shows there, with a loupe; it focuses on release.
        var viewSize by remember { mutableStateOf(IntSize.Zero) }
        val shownFocus = dragPoint ?: focusPoint
        val screenDensity = LocalDensity.current
        val loupe = dragPoint?.let { (x, y) ->
            with(screenDensity) { loupeAt(x, y, viewSize, LOUPE_SIZE.toPx(), LOUPE_GAP.toPx()) }
        }
        val pictureAspect = uprightAspect.let { if (turns % 2 == 1) 1f / it else it }
        val readout = @Composable { m: Modifier ->
            val running = series
            if (running != null) SeriesTimer(running, m)
            else InfoReadoutBar(
                readout = infoReadout,
                state = readoutState,
                // A second tap closes them again.
                onOpen = { manualOpen = !manualOpen },
                onAuto = vm::allToAuto,
                modifier = m,
                videoMode = videoMode,
                onPicture = landscape,
            )
        }
        // Sideways the info readout is a line at the top of the picture, with the chips, histogram and status under it;
        // upright it is in the bar.
        val readoutTop = if (landscape && !easy && !street) READOUT_HEIGHT else 0.dp
        CameraLayout(
            landscape = landscape,
            // Under the gallery or the settings a screen reader must not find the camera's buttons.
            modifier = if (showSettings || showGallery) Modifier.clearAndSetSemantics { } else Modifier,
            controlsWidth = if (easy || street) EASY_LANDSCAPE_CONTROLS_WIDTH else LANDSCAPE_CONTROLS_WIDTH,
            pictureAspect = pictureAspect,
            onOverlap = { bar, controls ->
                underBar = bar
                underControls = controls
            },
            bar = {
                if (landscape) {
                    Column(
                        Modifier.padding(horizontal = 4.dp, vertical = 8.dp),
                        verticalArrangement = Arrangement.SpaceEvenly,
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        barStart()
                        barEnd()
                    }
                } else {
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .then(if (underBar) Modifier.background(Brush.verticalGradient(listOf(OVERLAY_SCRIM, Color.Transparent))) else Modifier)
                            .padding(horizontal = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        // Both ends take the same width, so the values between them stand in the middle.
                        if (easy || street) {
                            barStart()
                            Spacer(Modifier.weight(1f))
                        } else {
                            Row(Modifier.width(BAR_BUTTON_SIZE * 2)) { barStart() }
                            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) { readout(Modifier) }
                        }
                        Row(
                            if (easy || street) Modifier else Modifier.width(BAR_BUTTON_SIZE * 2),
                            horizontalArrangement = Arrangement.End,
                        ) { barEnd() }
                    }
                }
            },
            picture = {
                // The camera's picture at its own aspect ratio (CameraLayout gives it its place), with what belongs to
                // the picture itself: taps and swipes, the focus ring, the grid, the level, the video frame's shade.
                Box(
                    Modifier
                        .fillMaxSize()
                        .background(Color(0xFF0A0A0A)),
                    contentAlignment = Alignment.Center,
                ) {
                    LiveViewfinder(
                        vm = vm,
                        modifier = Modifier.fillMaxSize(),
                        loupe = loupe,
                        onLuma = if (shown.scanQr && recordingMs == null && !seriesOn) vm::onViewfinderLuma else null,
                        // Only while a tap's focus may be tracked: the copies cost nothing otherwise.
                        onTrackLuma = if (trackWanted && focusPoint != null) vm::onTrackLuma else null,
                        turns = turns,
                        zoom = zoom,
                        videoSink = videoSink,
                        videoMode = videoMode,
                        fastMono = shown.monoMode,
                        eglConfig = if (recordableViewfinder) ViewfinderEglConfig.RECORDABLE_RGBA8888 else null,
                        paused = showSettings || showGallery,
                        pauseAnalysis = recordingMs != null,
                        holdQuality = (pending > 0 && !heat.pauseDevelop) || recordingMs != null,
                        // A hot phone (ThermalPolicy): a 24 fps screen; a recording draws every frame anyway, but a RAW
                        // take's screen is drawn smaller, and steps back (never under 12 fps) when the recorder needs the GPU.
                        // Under a series' black screen it only keeps the metering going.
                        maxFps = if (seriesDark) 1 else if (recordingScreenFps > 0) recordingScreenFps else if (heat.previewFps24) 24 else 0,
                        screenScaleCap = recordingScreenScale,
                    )
                    // Shade what the video's shape crops off the camera's stream (RAW video's is already cut to it).
                    val videoTarget = videoTargetOf(shown.videoShape, turns)
                    if (videoMode && !shown.videoMotionData && kotlin.math.abs(pictureAspect / videoTarget - 1f) > 0.02f) {
                        FrameShade(videoTarget)
                    }
                    // Photos: shade what the chosen frame shape (1:1, 16:9...) crops off the saved JPEG.
                    if (!videoMode && shown.frameAspect != FrameAspect.FULL) FrameShade(FrameAspect.shown(shown.frameAspect, pictureAspect))
                    // Enhanced records the whole 4:3 frame: a thin line shows the steadied 16:9 video's frame.
                    if (videoMode && shown.videoMotionData) VideoFrameGuide(if (turns % 2 == 1) 16f / 9f else 9f / 16f)
                    // Taps, swipes, the focus handle, ring and loupe work in the upright picture's coordinates, turned with it.
                    Box(
                        Modifier
                            .matchParentSize()
                            .turned(turns)
                            .onSizeChanged { viewSize = it },
                    ) {
                        val tapToShoot = street && settings.streetTapToShoot
                        val simpleTouch = easy || street
                        Box(
                            Modifier
                                .matchParentSize()
                                .semantics {
                                    if (canSwipeStock) {
                                        customActions = listOf(
                                            CustomAccessibilityAction(tr("Next stock")) { stepStock(1) },
                                            CustomAccessibilityAction(tr("Previous stock")) { stepStock(-1) },
                                        )
                                    }
                                }
                                // Pinch: two fingers zoom across lenses in Zoom mode (commits lens switch on finger lift).
                                .pointerInput(shown.zoomMode, seriesOn) {
                                    if (shown.zoomMode != ZoomMode.ZOOM || seriesOn) return@pointerInput
                                    awaitEachGesture {
                                        awaitFirstDown(requireUnconsumed = false)
                                        var pinched = false
                                        do {
                                            val event = awaitPointerEvent()
                                            if (event.changes.count { it.pressed } >= 2) {
                                                val change = event.calculateZoom()
                                                if (change != 1f) {
                                                    pinched = true
                                                    vm.setZoom(vm.displayZoom.value * change, commitLensSwitch = false)
                                                }
                                                event.changes.forEach { it.consume() }
                                            }
                                        } while (event.changes.any { it.pressed })
                                        if (pinched) vm.setZoom(vm.displayZoom.value, commitLensSwitch = true)
                                    }
                                }
                                .pointerInput(seriesOn, simpleTouch, tapToShoot, canSwipeStock, canSwipeExposure, turns, stockTrayOpen, manualOpen, videoMode, recordingMs != null) {
                                    // A series keeps its exposure and focus: no tap or swipe changes them.
                                    if (seriesOn) return@pointerInput
                                    val touchSlop = viewConfiguration.touchSlop
                                    val swipeThreshold = STOCK_SWIPE_THRESHOLD.toPx()
                                    val lockDistance = ViewfinderSwipe.LOCK_DISTANCE_DP.dp.toPx()
                                    val stepPx = ViewfinderSwipe.DP_PER_STEP.dp.toPx()
                                    val evRange = -EXPOSURE_SLIDER_RANGE.endInclusive.toInt()..EXPOSURE_SLIDER_RANGE.endInclusive.toInt()
                                    awaitEachGesture {
                                        val down = awaitFirstDown(requireUnconsumed = true)
                                        val start = down.position
                                        var lastPos = start
                                        var moved = false
                                        var multiTouch = false
                                        var compared = false
                                        var axis: ViewfinderSwipe.Axis? = null
                                        // A vertical drag moving Exposure: thirds in photo mode, continuous in video mode.
                                        var evDrag = false
                                        var evStart = 0
                                        var evStartPos = 0f
                                        var evIndex = 0
                                        // With ISO and shutter set by hand the drag steps the shutter instead (stops of
                                        // ManualExposure.SHUTTER_STOPS_NS, up = longer), as on the iPhone.
                                        var shutterDrag = false
                                        var dragRange = evRange
                                        var travelAtLock = 0f
                                        val holdJob = if (!simpleTouch && !stockTrayOpen && recordingMs == null) {
                                            scope.launch {
                                                delay(COMPARE_DELAY_MS)
                                                compared = true
                                                vm.setCompare(true)
                                            }
                                        } else {
                                            null
                                        }
                                        try {
                                            while (true) {
                                                val event = awaitPointerEvent()
                                                if (event.changes.count { it.pressed } >= 2) {
                                                    multiTouch = true
                                                    holdJob?.cancel()
                                                    if (vm.compare.value) vm.setCompare(false)
                                                }
                                                val change = event.changes.firstOrNull { it.id == down.id }
                                                if (change != null) {
                                                    if (change.isConsumed) {
                                                        multiTouch = true
                                                        holdJob?.cancel()
                                                        if (vm.compare.value) vm.setCompare(false)
                                                    } else {
                                                        lastPos = change.position
                                                        if (!moved && (lastPos - start).getDistance() > touchSlop) {
                                                            moved = true
                                                            holdJob?.cancel()
                                                            if (vm.compare.value) vm.setCompare(false)
                                                        }
                                                    }
                                                }
                                                if (multiTouch && evDrag) {
                                                    // A second finger makes it a pinch: put back what the drag changed.
                                                    evDrag = false
                                                    if (shutterDrag) {
                                                        if (evIndex != evStart) vm.setManualShutter(ManualExposure.SHUTTER_STOPS_NS[evStart])
                                                    } else if (videoMode) {
                                                        vm.setExposure(evStartPos / EXPOSURE_THIRDS)
                                                    } else if (evIndex != evStart) {
                                                        vm.setExposure(evStart / EXPOSURE_THIRDS)
                                                    }
                                                    ruler = ruler?.copy(index = evStart, position = if (videoMode && !shutterDrag) evStartPos else null)
                                                }
                                                val (sx, sy) = ViewfinderSwipe.screenTranslation(lastPos.x - start.x, lastPos.y - start.y, turns)
                                                if (axis == null && !multiTouch && !compared) {
                                                    axis = ViewfinderSwipe.axis(sx, sy, lockDistance)
                                                    if (axis == ViewfinderSwipe.Axis.VERTICAL && canSwipeExposure && !stockTrayOpen) {
                                                        evDrag = true
                                                        val held = vm.manualExposure.value?.takeIf { vm.canSetExposure.value }
                                                        shutterDrag = held != null
                                                        if (held != null) {
                                                            dragRange = ManualExposure.shutterIndices(held.exposureRangeNs.first, held.exposureRangeNs.last)
                                                            evStart = ManualExposure.nearestShutterStop(held.exposureNs).coerceIn(dragRange)
                                                            evStartPos = evStart.toFloat()
                                                        } else {
                                                            dragRange = evRange
                                                            evStartPos = ViewfinderSwipe.clamp(vm.settings.value.exposureEv * EXPOSURE_THIRDS, evRange)
                                                            evStart = ViewfinderSwipe.snap(evStartPos, evRange)
                                                        }
                                                        evIndex = evStart
                                                        travelAtLock = sy
                                                        rulerJob?.cancel()
                                                        ruler = SwipeValue(
                                                            index = evStart,
                                                            range = dragRange,
                                                            position = if (videoMode && !shutterDrag) evStartPos else null,
                                                            shutter = shutterDrag,
                                                            video = videoMode,
                                                        )
                                                        rulerShown = true
                                                    }
                                                }
                                                if (evDrag) {
                                                    // The ticks move with the finger, so a pixel of travel is a pixel of the ruler.
                                                    val position = ViewfinderSwipe.position(evStartPos, sy - travelAtLock, stepPx, dragRange)
                                                    val index = ViewfinderSwipe.snap(position, dragRange)
                                                    if (videoMode && !shutterDrag) {
                                                        vm.setExposure(position / EXPOSURE_THIRDS)
                                                    }
                                                    if (index != evIndex) {
                                                        if (shutterDrag) {
                                                            vm.setManualShutter(ManualExposure.SHUTTER_STOPS_NS[index])
                                                        } else if (!videoMode) {
                                                            vm.setExposure(index / EXPOSURE_THIRDS)
                                                        }
                                                        val detent = if (shutterDrag) null else 0
                                                        swipeTick(ViewfinderSwipe.tick(evIndex, index, detent))
                                                        evIndex = index
                                                    }
                                                    ruler = SwipeValue(evIndex, dragRange, position, shutterDrag, video = videoMode)
                                                }
                                                if (event.changes.none { it.pressed }) break
                                            }
                                        } finally {
                                            holdJob?.cancel()
                                            if (vm.compare.value) vm.setCompare(false)
                                            if (evDrag || (axis == ViewfinderSwipe.Axis.VERTICAL && rulerShown)) {
                                                // In video mode keep the continuous EV position; photo mode settles onto the snapped third.
                                                if (!videoMode || shutterDrag) {
                                                    ruler = ruler?.copy(position = null)
                                                }
                                                rulerJob?.cancel()
                                                rulerJob = scope.launch {
                                                    delay(RULER_LINGER_MS)
                                                    rulerShown = false
                                                }
                                            }
                                        }
                                        if (multiTouch || compared || axis == ViewfinderSwipe.Axis.VERTICAL) return@awaitEachGesture
                                        if (!moved) {
                                            // Tap closes the stock tray if open, otherwise shoots (Street tap-to-shoot) or locks focus.
                                            if (stockTrayOpen) {
                                                stockTrayOpen = false
                                            } else if (tapToShoot) {
                                                vm.shutter()
                                            } else {
                                                // Closes the manual controls too, and focuses there all the same.
                                                manualOpen = false
                                                videoEvOpen = false
                                                vm.tapFocus(start.x / size.width, start.y / size.height)
                                            }
                                        } else if (canSwipeStock) {
                                            val delta = swipeStockDelta(lastPos.x - start.x, lastPos.y - start.y, turns, swipeThreshold)
                                            if (delta != 0) stepStock(delta)
                                        }
                                    }
                                },
                        )
                        // Over the tap area, under the lens selector and the AF LOCK badge.
                        if (!easy && !street && !stockTrayOpen && !seriesOn) shownFocus?.let { (x, y) -> FocusHandle(
                                x, y, viewSize,
                                // As a tap anywhere on the picture: it closes the manual controls too.
                                onTap = { tx, ty ->
                                    manualOpen = false
                                    vm.tapFocus(tx, ty)
                                },
                                onDrag = vm::dragFocus,
                                onDragEnd = vm::endDragFocus,
                            ) }
                    }
                    Box(Modifier.matchParentSize().turned(turns)) {
                        shownFocus?.let { (x, y) -> FocusRing(x, y, if (dragPoint != null) null else afState, focusSize, searching = trackSearching && dragPoint == null) }
                        loupe?.let { LoupeFrame(it, focusSize) }
                    }
                    if (shown.showGrid) {
                        // Video's thirds are of the recorded shape (4:3 too, which FrameAspect.FULL doesn't crop to).
                        val videoKept = videoMode && !shown.videoMotionData
                        GridOverlay(
                            if (videoMode) FrameAspect.FULL else shown.frameAspect, Modifier.matchParentSize(),
                            target = if (videoKept) videoTargetOf(shown.videoShape, turns) else null,
                        )
                    }
                    if (shown.showLevel) LiveLevelOverlay(vm, Modifier.matchParentSize().turned(turns))
                    // Shutter blink over the viewfinder.
                    if (blink.value > 0f) {
                        Box(
                            Modifier
                                .matchParentSize()
                                .background(Color.Black.copy(alpha = blink.value)),
                        )
                    }
                }
            },
            overlay = {
                // The badges over the viewfinder, in the fixed zone (design page 18): they keep their places whatever
                // the picture's shape. The empty parts pass touches on to the picture under them.
                val density = LocalDensity.current
                var zoneSize by remember { mutableStateOf(IntSize.Zero) }
                var seriesSetupHeight by remember { mutableIntStateOf(0) }
                Box(
                    Modifier
                        .fillMaxSize()
                        .onSizeChanged { zoneSize = it },
                    contentAlignment = Alignment.Center,
                ) {
                    // The self-timer's countdown, big and upright over the picture.
                    selfTimerLeft?.let { left ->
                        Text(
                            left.toString(),
                            style = MaterialTheme.typography.displayLarge.copy(fontSize = 120.sp, fontWeight = FontWeight.Light),
                            color = Color.White.copy(alpha = 0.9f),
                        )
                    }
                    // A long exposure's progress along the bottom of the zone.
                    if (longExposing) {
                        LinearProgressIndicator(
                            progress = { longProgress ?: 0f },
                            modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(16.dp),
                        )
                    }
                    // A merging burst's progress as a thin line along the top edge of the zone.
                    if (merging) {
                        mergeProgress?.let { p ->
                            Box(
                                Modifier
                                    .align(Alignment.TopStart)
                                    .fillMaxWidth(p.coerceIn(0f, 1f))
                                    .height(2.dp)
                                    .background(MaterialTheme.colorScheme.primary),
                            )
                        }
                    }
                    when (status) {
                        CameraStatus.NEEDS_PERMISSION -> Button(onClick = requestPermission) { Text(tr("Allow camera")) }
                        CameraStatus.OPENING -> CircularProgressIndicator()
                        CameraStatus.FAILED -> Text(tr("Camera unavailable"), color = MaterialTheme.colorScheme.error)
                        CameraStatus.READY -> Unit // live passthrough draws on frame 0 before params arrives
                    }
                    // Landscape has them beside the S/B/W buttons, under the thumb. Hidden while a bottom tray is open.
                    val panelOpen = stockTrayOpen || manualOpen || longPanelOpen || fxOpen || videoEvOpen
                    // TIMELAPSE's choices stand under the lenses, which make room for them; a running series shows how far it is.
                    val underPicture = 16.dp + if (seriesMode && !landscape) with(density) { seriesSetupHeight.toDp() } else 0.dp
                    if (seriesMode && !panelOpen) {
                        val running = series
                        Box(
                            Modifier.align(Alignment.BottomCenter).padding(bottom = 10.dp).onSizeChanged { seriesSetupHeight = it.height },
                        ) {
                            if (running != null) SeriesProgress(running, seriesFree, { vm.interval.darkAt })
                            else if (!seriesStarting) IntervalSetup(vm, onFormats = { seriesFormats = !seriesFormats })
                        }
                    }
                    if ((showZoomPills || showLensPills) && !seriesOn && !landscape && !stockTrayOpen && !manualOpen && !longPanelOpen && !fxOpen && !videoEvOpen) {
                        if (showZoomPills) {
                            ZoomSelector(
                                presets = zoomPresets,
                                displayZoom = displayZoom,
                                onSelect = vm::selectZoomPreset,
                                modifier = Modifier
                                    .align(Alignment.BottomCenter)
                                    .padding(bottom = underPicture),
                            )
                        } else {
                            LensSelector(
                                labels = lenses.map { it.label },
                                selected = settings.lens,
                                onSelect = vm::selectLens,
                                modifier = Modifier
                                    .align(Alignment.BottomCenter)
                                    .padding(bottom = underPicture),
                            )
                        }
                    }
                    // Subtle live exposure readout so the shooter sees shutter speed at a glance.
                    if (streetExposureText.isNotEmpty()) {
                        Text(
                            streetExposureText,
                            style = MaterialTheme.typography.labelSmall.copy(fontFeatureSettings = "tnum"),
                            color = Color.White.copy(alpha = 0.85f),
                            modifier = Modifier
                                .align(Alignment.BottomStart)
                                .padding(start = 10.dp, bottom = 10.dp)
                                .clip(RoundedCornerShape(6.dp))
                                .background(CameraSurface)
                                .padding(horizontal = 7.dp, vertical = 3.dp),
                        )
                    }
                    // A narrow column in the bottom right corner, beside the lens selector; double exposure's chip mirrors it on the right.
                    val zoomControlShown = shown.zoomMode == ZoomMode.ZOOM && shown.showZoomControl && !stockTrayOpen && !manualOpen && !videoEvOpen && !seriesMode
                    val portraitDoubleChip = doubleChipShown && !landscape && !stockTrayOpen && !manualOpen && !longPanelOpen && !fxOpen && !videoEvOpen
                    if (zoomControlShown || portraitDoubleChip) {
                        Column(
                            modifier = Modifier
                                .align(Alignment.BottomEnd)
                                .padding(end = if (zoomControlShown) 8.dp else 16.dp, bottom = 16.dp),
                            horizontalAlignment = Alignment.End,
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (portraitDoubleChip) {
                                DoubleExposureChip(
                                    on = doubleMode,
                                    blend = settings.doubleExposureBlend,
                                    held = doubleFirstHeld,
                                    enabled = !merging && status == CameraStatus.READY,
                                    compact = false,
                                    onToggle = { vm.setDoubleExposure(if (doubleMode) null else settings.doubleExposureBlend) },
                                    onSelect = vm::setDoubleExposure,
                                )
                            }
                            if (zoomControlShown) {
                                ZoomControl(
                                    zoom = displayZoom,
                                    onZoom = { vm.setZoom(it, commitLensSwitch = true) },
                                )
                            }
                        }
                    }
                    // Above the lens selector, out of the way of the focus ring and the top badges.
                    if (!stockTrayOpen && !manualOpen && !videoEvOpen && !seriesMode) {
                        qrCode?.let { code ->
                            QrChip(
                                code,
                                onOpen = { openQr(code) },
                                onDismiss = vm::dismissQr,
                                modifier = Modifier
                                    .align(Alignment.BottomCenter)
                                    .padding(start = 16.dp, end = 16.dp, bottom = if (lenses.size > 1 && !landscape) 84.dp else 16.dp),
                            )
                        }
                    }
                    // Top left: the one lock chip (AF LOCK, AE/AF LOCK or TRACKING); the histogram has the top right. Held exposure and white balance need no chip: the readout says it.
                    if (!seriesOn) readoutState.chip?.let { chip ->
                        LockChip(
                            chip,
                            onRelease = if (chip == InfoReadout.Chip.AE_AF_LOCK) vm::releaseLocks else vm::releaseFocus,
                            modifier = Modifier.align(Alignment.TopStart).padding(start = 8.dp, top = 4.dp + readoutTop),
                        )
                    }
                    if (seriesMode && !seriesOn && !manualOpen && !stockTrayOpen) {
                        SmoothExposureSwitch(
                            vm, Modifier.align(Alignment.TopStart).padding(start = 8.dp, top = readoutTop + if (readoutState.chip != null) STATUS_UNDER_CHIP + 4.dp else 0.dp),
                        )
                    }
                    series?.let { running ->
                        SeriesSpaceWidget(
                            running, seriesFree,
                            Modifier.align(Alignment.TopEnd).padding(top = readoutTop + if (shown.showHistogram) 64.dp else 8.dp, end = 8.dp),
                        )
                    }
                    if (landscape && !easy && !street) readout(Modifier.align(Alignment.TopCenter).padding(top = 4.dp))
                    // Top right; the AF lock chip is at the top left.
                    if (shown.showHistogram) {
                        LiveHistogramOverlay(
                            vm,
                            Modifier
                                .align(Alignment.TopEnd)
                                .padding(top = readoutTop)
                                .padding(8.dp)
                                .size(width = 80.dp, height = 48.dp),
                        )
                    }
                    // Video: stabilization on/off in one tap, under the histogram (Settings › Video stabilization picks the mode).
                    if (videoMode && !easy && !street) {
                        StabilizationButton(
                            on = settings.videoStabilizationMode != VideoStabilizationMode.OFF,
                            enabled = recordingMs == null,
                            onClick = vm::toggleVideoStabilization,
                            modifier = Modifier
                                .align(Alignment.TopEnd)
                                .padding(top = readoutTop + if (shown.showHistogram) 64.dp else 8.dp, end = 8.dp),
                        )
                    }
                    // The Exposure swipe's ruler down the right edge, under the histogram, clear of the lock chip.
                    AnimatedVisibility(
                        visible = rulerShown && ruler != null,
                        enter = fadeIn(tween(120)),
                        exit = fadeOut(tween(250)),
                        modifier = Modifier
                            .align(Alignment.CenterEnd)
                            .padding(top = 64.dp, bottom = 88.dp, end = 4.dp),
                    ) {
                        // The value stays set while it fades out.
                        ruler?.let { SwipeRuler(it) }
                    }
                    // The same while the gimbal's slider moves Exposure.
                    if (!rulerShown) {
                        GimbalExposureRuler(
                            vm, videoMode,
                            Modifier
                                .align(Alignment.CenterEnd)
                                .padding(top = 64.dp, bottom = 88.dp, end = 4.dp),
                        )
                    }
                    // Transient HUD over the frame when swiping stocks or toggling Film/B&W.
                    AnimatedVisibility(
                        visible = stockHudVisible && !easy && !street && !stockTrayOpen && !compare && (landscape || statusText.isEmpty()),
                        enter = fadeIn(tween(120)),
                        exit = fadeOut(tween(260)),
                        modifier = Modifier.align(Alignment.TopCenter).padding(top = 12.dp + readoutTop, start = 24.dp, end = 24.dp),
                    ) {
                        StockSwitchHud(settings.look)
                    }
                    // Portrait capture/recording/merging status as a single-line pill over the viewfinder: keeping it
                    // out of the top toolbar row prevents long localized strings from wrapping vertically beside the
                    // toolbar buttons and collapsing the viewfinder height.
                    // A narrow picture has no room for it beside the lock chips at the top left: it goes under them.
                    val chipCount = if (readoutState.chip != null) 1 else 0
                    val narrowPicture = with(density) { zoneSize.width.toDp() } < NARROW_PICTURE
                    val statusTop = 8.dp + readoutTop + if (narrowPicture) STATUS_UNDER_CHIP * chipCount else 0.dp
                    if (!landscape && statusText.isNotEmpty()) {
                        Text(
                            statusText,
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.primary,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .align(Alignment.TopCenter)
                                .padding(top = statusTop, start = 12.dp, end = 12.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(NoticeSurface)
                                .then(onStatusClick?.let { Modifier.clickable(onClick = it) } ?: Modifier)
                                .padding(horizontal = 12.dp, vertical = 5.dp),
                        )
                    }
                    thermalWarning?.let { warning ->
                        Text(
                            warning,
                            style = MaterialTheme.typography.labelMedium,
                            color = NoticeWarning,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                            modifier = Modifier
                                .align(Alignment.TopCenter)
                                .padding(top = if (!landscape && statusText.isNotEmpty()) statusTop + 32.dp else 8.dp + readoutTop, start = 12.dp, end = 12.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(NoticeSurface)
                                .padding(horizontal = 12.dp, vertical = 5.dp),
                        )
                    }
                    if (seriesFormats && seriesMode && !seriesOn && !panelOpen) {
                        Box(Modifier.matchParentSize().clickable(remember { MutableInteractionSource() }, null) { seriesFormats = false })
                        SeriesFormatMenu(vm, onClose = { seriesFormats = false }, Modifier.align(Alignment.BottomCenter).padding(bottom = 16.dp))
                    }
                    seriesNote?.let { note ->
                        SeriesNoteCard(
                            note,
                            onOpen = { id ->
                                vm.closeSeriesNote()
                                openSeries = id
                                showGallery = true
                            },
                            onClose = vm::closeSeriesNote, Modifier.align(Alignment.TopCenter).padding(top = 48.dp + readoutTop, start = 12.dp, end = 12.dp),
                        )
                    }
                    // LONG mode's presets and lengths, docked like the stock tray.
                    AnimatedVisibility(
                        visible = longPanelOpen && longMode && recordingMs == null,
                        enter = slideInVertically(tween(180)) { it } + fadeIn(tween(140)),
                        exit = slideOutVertically(tween(160)) { it } + fadeOut(tween(120)),
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                    ) {
                        LongExposurePanel(
                            stack = longStack,
                            seconds = settings.longExposure,
                            inactive = hiRes,
                            onStack = vm::setLongExposureStack,
                            onSeconds = vm::setLongExposure,
                            onClose = { longPanelOpen = false },
                        )
                    }
                    // FX: the random light leak and the frames, for photos.
                    AnimatedVisibility(
                        visible = fxOpen && !easy && !street && !videoMode && recordingMs == null,
                        enter = slideInVertically(tween(180)) { it } + fadeIn(tween(140)),
                        exit = slideOutVertically(tween(160)) { it } + fadeOut(tween(120)),
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                    ) {
                        EffectsPanel(settings, vm, uprightAspect, timer = shown.experimental, onClose = { fxOpen = false })
                    }
                    // Non-blocking bottom-docked stock tray: keeps the upper viewfinder live while auditioning stocks.
                    AnimatedVisibility(
                        visible = stockTrayOpen && !easy && !street && recordingMs == null,
                        enter = slideInVertically(tween(180)) { it } + fadeIn(tween(140)),
                        exit = slideOutVertically(tween(160)) { it } + fadeOut(tween(120)),
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                    ) {
                        StockTray(
                            looks = looks,
                            selected = settings.look,
                            onSelect = { look ->
                                vm.setLook(look.id)
                                haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                            },
                            onClose = { stockTrayOpen = false },
                            // Upright, the tray holds what used to sit under the picture (design page 01): Film and
                            // B&W, and Warmth or the B&W filter. Sideways the column beside the picture has them.
                            toggles = if (!landscape) {
                                {
                                    FilmToggle(settings.film, toggleFilm)
                                    if (Edition.monoLooks.isNotEmpty()) MonoToggle(settings.monoMode, toggleMono)
                                }
                            } else null,
                            sliders = if (!landscape) {
                                {
                                    if (settings.monoMode) {
                                        FilterRow(settings.filter, vm::setFilter)
                                    } else {
                                        LookSlider(tr("Warmth"), settings.warmth, -100f..100f, 0f, vm::setWarmth)
                                    }
                                }
                            } else null,
                        )
                    }
                    // The manual panel over the bottom of the picture: the upper picture stays live while a dial turns.
                    AnimatedVisibility(
                        visible = manualOpen && !easy && !street,
                        enter = slideInVertically(tween(180)) { it } + fadeIn(tween(140)),
                        exit = slideOutVertically(tween(160)) { it } + fadeOut(tween(120)),
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                    ) {
                        ManualPanel(vm, manualSelected, onSelect = { manualSelected = it })
                    }
                    // Video mode's quick Exposure slider tray (standby; while recording, the inline bar under the picture takes over).
                    AnimatedVisibility(
                        visible = videoEvOpen && videoMode && !easy && !street && recordingMs == null,
                        enter = slideInVertically(tween(180)) { it } + fadeIn(tween(140)),
                        exit = slideOutVertically(tween(160)) { it } + fadeOut(tween(120)),
                        modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                    ) {
                        VideoExposureTray(
                            exposureEv = settings.exposureEv,
                            aeLocked = aeLocked,
                            manualActive = manualExposure != null && canSetExposure,
                            onChange = vm::setExposure,
                            onToggleAeLock = { vm.setExposureLock(!aeLocked) },
                        )
                    }
                    if (compare) {
                        Text(
                            tr("Without look"),
                            style = MaterialTheme.typography.labelMedium,
                            modifier = Modifier
                                .align(Alignment.BottomStart)
                                .padding(12.dp)
                                .background(CameraSurface)
                                .padding(horizontal = 8.dp, vertical = 4.dp),
                        )
                    }
                }
            },
            controls = {
                // Over the picture on short screens and over a tall video picture: a scrim keeps them readable.
                Box(
                    if (underControls) Modifier.background(OVERLAY_SCRIM) else Modifier,
                    propagateMinConstraints = true,
                ) {
                if (seriesOn) {
                    Spacer(Modifier)
                } else if (street) {
                    // Street mode: Easy-mode Colour / B&W stocks plus quick Snap Focus selector (when the lens can focus).
                    val tone = @Composable { vertical: Boolean ->
                        TwoWaySwitch(tr("COLOUR"), tr("B&W"), settings.streetMono, enabled = true, vertical = vertical, onSelect = vm::setStreetMono)
                    }
                    if (landscape) {
                        Column(
                            Modifier.fillMaxSize(),
                            verticalArrangement = Arrangement.SpaceEvenly,
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            if (showZoomPills || showLensPills) {
                                if (showZoomPills) {
                                    ZoomSelector(
                                        presets = zoomPresets,
                                        displayZoom = displayZoom,
                                        onSelect = vm::selectZoomPreset,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                } else {
                                    LensSelector(
                                        labels = lenses.map { it.label },
                                        selected = settings.lens,
                                        onSelect = vm::selectLens,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                }
                            }
                            if (canSnapFocus) {
                                SnapFocusChip(
                                    selected = settings.streetSnapFocus,
                                    calibrated = focusCalibrated,
                                    onClick = vm::cycleStreetSnapFocus,
                                )
                            }
                            tone(true)
                        }
                    } else {
                        Column(
                            Modifier.fillMaxWidth().padding(top = 8.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (canSnapFocus) {
                                SnapFocusBar(
                                    selected = settings.streetSnapFocus,
                                    calibrated = focusCalibrated,
                                    onSelect = vm::setStreetSnapFocus,
                                )
                            }
                            tone(false)
                        }
                    }
                } else if (easy) {
                    // No look menu or sliders: Colour (the default film stock) or B&W (Film + B&W, the default mono
                    // stock). Landscape: in a column with the lenses beside the shutter (portrait has them over the
                    // viewfinder).
                    val tone = @Composable { vertical: Boolean ->
                        TwoWaySwitch(tr("COLOUR"), tr("B&W"), settings.easyMono, enabled = true, vertical = vertical, onSelect = vm::setEasyMono)
                    }
                    if (landscape) {
                        Column(
                            Modifier.fillMaxSize(),
                            verticalArrangement = Arrangement.SpaceEvenly,
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            if (showZoomPills || showLensPills) {
                                if (showZoomPills) {
                                    ZoomSelector(
                                        presets = zoomPresets,
                                        displayZoom = displayZoom,
                                        onSelect = vm::selectZoomPreset,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                } else {
                                    LensSelector(
                                        labels = lenses.map { it.label },
                                        selected = settings.lens,
                                        onSelect = vm::selectLens,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                }
                            }
                            tone(true)
                        }
                    } else {
                        Box(Modifier.fillMaxWidth().padding(top = 10.dp), contentAlignment = Alignment.Center) { tone(false) }
                    }
                } else if (landscape) {
                    LandscapeControls(
                        settings = settings,
                        status = statusText,
                        onStatusClick = onStatusClick,
                        adjust = adjust,
                        onAdjust = { adjust = it },
                        lensColumn = if (showZoomPills || showLensPills) {
                            {
                                if (showZoomPills) {
                                    ZoomSelector(
                                        presets = zoomPresets,
                                        displayZoom = displayZoom,
                                        onSelect = vm::selectZoomPreset,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                } else {
                                    LensSelector(
                                        labels = lenses.map { it.label },
                                        selected = settings.lens,
                                        onSelect = vm::selectLens,
                                        modifier = Modifier,
                                        vertical = true,
                                    )
                                }
                            }
                        } else {
                            null
                        },
                        // The stock button across the column, the Film and B&W buttons under it.
                        lookRow = {
                            Column(horizontalAlignment = Alignment.End) {
                                StockPillButton(
                                    name = settings.look.name,
                                    open = stockTrayOpen,
                                    enabled = recordingMs == null,
                                    alignEnd = true,
                                    onClick = { stockTrayOpen = !stockTrayOpen },
                                )
                                Row(
                                    Modifier.padding(top = 4.dp).horizontalScroll(rememberScrollState()),
                                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    FilmToggle(settings.film, toggleFilm)
                                    if (Edition.monoLooks.isNotEmpty()) MonoToggle(settings.monoMode, toggleMono)
                                    if (!videoMode && !seriesMode && recordingMs == null) fxButton()
                                    if (doubleChipShown) {
                                        DoubleExposureChip(
                                            on = doubleMode,
                                            blend = settings.doubleExposureBlend,
                                            held = doubleFirstHeld,
                                            enabled = !merging && status == CameraStatus.READY,
                                            compact = true,
                                            onToggle = { vm.setDoubleExposure(if (doubleMode) null else settings.doubleExposureBlend) },
                                            onSelect = vm::setDoubleExposure,
                                        )
                                    }
                                }
                                if (longMode) Box(Modifier.padding(top = 6.dp)) { longPill() }
                                if (doubleMode && doubleFirstHeld) Box(Modifier.padding(top = 6.dp)) { doublePill() }
                            }
                        },
                        vm = vm,
                        videoMode = videoMode,
                    )
                } else {
                    // A clean screen (design page 01): the stock's name alone under the picture, with the frame's name
                    // after it while one is on. A tap opens the stock tray, as the film button by the shutter does.
                    val doubleHeldPill = doubleMode && doubleFirstHeld
                    val manualExposureOn = manualExposure != null && canSetExposure
                    val stockName = @Composable { paired: Boolean ->
                        StockName(
                            name = settings.look.name,
                            frame = settings.photoFrame.takeIf { it != PhotoFrame.NONE && !videoMode }?.let { tr(it.label) },
                            open = stockTrayOpen,
                            enabled = recordingMs == null,
                            onClick = { stockTrayOpen = !stockTrayOpen },
                            paired = paired,
                        )
                    }
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        if (videoMode && recordingMs != null && !manualExposureOn) {
                            // While recording video, the stock can't change: put a gradual Exposure slider right above
                            // the record button so exposure is reachable with zero taps.
                            VideoExposureBar(
                                exposureEv = settings.exposureEv,
                                onChange = vm::setExposure,
                                modifier = Modifier.weight(1f),
                            )
                        } else {
                            // LONG's preset and length, or the held double exposure's blend · 1/2, beside the name.
                            val paired = longMode || doubleHeldPill
                            Box(Modifier.weight(1f, fill = false)) { stockName(paired) }
                            if (longMode) longPill() else if (doubleHeldPill) doublePill()
                        }
                    }
                }
                }
            },
            shutter = {
                if (landscape) {
                    // The switch above, the shutter at the middle of the edge, the last photo below.
                    Column(
                        Modifier.padding(start = 8.dp, end = 12.dp, top = 8.dp, bottom = 8.dp),
                        verticalArrangement = Arrangement.SpaceEvenly,
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        if (!street) ModeSwitch(captureMode, showLong = !easy, enabled = modeSwitchEnabled, vertical = true, onSelect = selectMode)
                        switchButton()
                        shutterButton()
                        lastPhoto()
                    }
                } else {
                    // Swiping sideways anywhere on the shutter area switches too: left for video, right back to photo.
                    Column(
                        Modifier.pointerInput(modeSwitchEnabled, street, captureMode) {
                            if (!modeSwitchEnabled || street) return@pointerInput
                            var drag = 0f
                            detectHorizontalDragGestures(
                                onDragStart = { drag = 0f },
                                onDragEnd = {
                                    // Left towards VIDEO, right back to PHOTO (from LONG too).
                                    if (drag < -48.dp.toPx()) selectMode(if (captureMode == CaptureMode.VIDEO) CaptureMode.TIMELAPSE else CaptureMode.VIDEO) else if (drag > 48.dp.toPx()) selectMode(CaptureMode.PHOTO)
                                },
                                onHorizontalDrag = { _, d -> drag += d },
                            )
                        },
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        val sides = Modifier.fillMaxWidth().padding(horizontal = SHUTTER_ROW_PADDING)
                        // Film, B&W, the shutter, FX and the manual controls. Both sides take the same width, so the
                        // shutter stays in the middle; what isn't offered now keeps its place.
                        Row(
                            sides.padding(vertical = if (easy || street) 14.dp else 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                                if (easy || street) {
                                    lastPhoto()
                                } else if (!seriesOn) {
                                    FilmButton(settings.look.name, stockTrayOpen, enabled = recordingMs == null) { stockTrayOpen = !stockTrayOpen }
                                    Spacer(Modifier.weight(1f))
                                    if (Edition.monoLooks.isNotEmpty() && !stockTrayOpen && recordingMs == null) {
                                        MonoToggle(settings.monoMode, toggleMono, touchTarget = 48.dp)
                                    }
                                    Spacer(Modifier.weight(1f))
                                }
                            }
                            shutterButton()
                            // FX mirrors B&W in photo mode; in video mode, EV sits there for one-tap Exposure.
                            Row(Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                                Spacer(Modifier.weight(1f))
                                if (easy || street) {
                                    switchButton()
                                } else if (!seriesOn) {
                                    if (seriesMode) {
                                        Spacer(Modifier.size(BAR_BUTTON_SIZE))
                                    } else if (!videoMode) {
                                        fxButton()
                                    } else if (recordingMs == null) {
                                        VideoEvButton(
                                            exposureEv = settings.exposureEv,
                                            open = videoEvOpen,
                                            disabled = manualExposure != null && canSetExposure,
                                            onToggle = { videoEvOpen = !videoEvOpen },
                                            onReset = { vm.setExposure(0f) },
                                        )
                                    }
                                    Spacer(Modifier.weight(1f))
                                    ManualButton(open = manualOpen) { manualOpen = !manualOpen }
                                }
                            }
                        }
                        // The last photo, the modes and the selfie switch; Easy and Street mode have the first and the last
                        // beside their big shutter.
                        if (!street) {
                            Row(sides.padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                                if (!easy) lastPhoto()
                                Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                                    ModeSwitch(captureMode, showLong = !easy, enabled = modeSwitchEnabled, onSelect = selectMode)
                                }
                                if (!easy) switchButton()
                            }
                        }
                    }
                }
            },
        )
        }
        // Screen flash (selfie camera): the lit frame over the whole screen, under the snackbar.
        if (screenFlashLit) ScreenFlashFrame(Modifier.matchParentSize())
        SnackbarHost(snackbar, Modifier.align(Alignment.BottomCenter))
        series?.let { running ->
            if (seriesDark) SeriesDarkScreen(running, vm.interval::keepLight)
            if (seriesAsksToStop) {
                StopSeriesDialog(running, onStop = vm::stopSeries, onGoOn = {
                    vm.interval.asksToStop.value = false
                    vm.interval.keepLight()
                })
            }
        }
    }
    }

    if (showSettings) {
        // Fully open at once (as Help's sheet): a half-open sheet on a tall or folded screen left the last settings
        // under the screen's edge, and the navigation bar is padded below, inside the scroll.
        ModalBottomSheet(onDismissRequest = { showSettings = false }, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
            // The sheet is a window of its own: its touches don't pass the activity, so they report use here.
            Box(
                Modifier.pointerInput(Unit) {
                    awaitPointerEventScope {
                        while (true) {
                            awaitPointerEvent(PointerEventPass.Initial)
                            vm.onUserActivity()
                        }
                    }
                },
            ) {
                SettingsContent(settings, vm, recordingMs != null, requestLocation, shareDeviceReport, shareTuningData)
            }
        }
    }

    if (showGallery) {
        app.rawboy.camera.gallery.GalleryScreen(
            store = vm.gallery,
            settings = settings,
            sessionOnly = sessionOnlyGallery,
            sessionUris = sessionGalleryUris,
            sessionSeries = if (sessionOnlyGallery) sessionSeries else null,
            openSeries = openSeries,
            onDismiss = {
                showGallery = false
                openSeries = null
                vm.syncLastShotFromGallery()
            },
            onOpenExternal = openPhoto,
            onShare = shareMedia,
            onEditInRawBoy = editInRawBoy,
            onStabilize = { item, motion -> vm.stabilizeAgain(item.primary.displayName, Uri.parse(item.primary.id), motion) },
            onSaved = vm::onEditSaved,
        )
    }
}

/**
 * A QR code the viewfinder sees, as Google Camera shows it: what it holds and what a tap does ("example.com  Open"),
 * with ✕ to hide it until the code leaves the view.
 */
@Composable
private fun QrChip(code: QrPayload, onOpen: () -> Unit, onDismiss: () -> Unit, modifier: Modifier) {
    Row(
        modifier
            .widthIn(max = 360.dp)
            .clip(RoundedCornerShape(24.dp))
            .background(NoticeSurface)
            .clickable(onClick = onOpen)
            .padding(start = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(QrCodeIcon, contentDescription = tr("QR code"), modifier = Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(
            // A map code's label is our own word, every other one is the code's content.
            if (code is QrPayload.Action && code.verb == "Map") tr(code.label) else code.label,
            style = MaterialTheme.typography.bodyMedium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f, fill = false),
        )
        Spacer(Modifier.width(10.dp))
        Text(tr(code.verb), style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.primary)
        Box(
            Modifier
                .size(44.dp)
                .clickable(onClick = onDismiss)
                .semantics { contentDescription = tr("Hide QR code") },
            contentAlignment = Alignment.Center,
        ) {
            Text("✕", style = MaterialTheme.typography.labelLarge, color = Color.White.copy(alpha = 0.7f))
        }
    }
}

/**
 * Digital zoom 1-10x for seeing something far away, as one narrow column: + on top, the zoom in the middle (a tap goes
 * to the next of 1x, 2x, 5x, 10x, then back to 1x), − below; 48 dp touch targets, holding + or − zooms smoothly.
 * Pinching the viewfinder zooms too.
 */
@Composable
private fun ZoomControl(zoom: Float, onZoom: (Float) -> Unit, modifier: Modifier = Modifier) {
    val current = rememberUpdatedState(zoom)
    val setZoom = rememberUpdatedState(onZoom)
    val label = zoomLabel(zoom)
    val next = ZOOM_PRESETS.firstOrNull { it > zoom + 0.05f } ?: ZOOM_PRESETS.first()
    Column(
        modifier.clip(RoundedCornerShape(28.dp)).background(CameraSurface).padding(4.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        ZoomStepButton("+", tr("Zoom in"), 1, current, setZoom)
        Box(
            Modifier
                .size(48.dp)
                .clip(CircleShape)
                .background(if (zoom > 1.05f) LensSelected else Color.Transparent)
                .clickable(role = Role.Button, onClickLabel = tr("Zoom %s times", zoomLabel(next))) { onZoom(next) }
                .semantics { contentDescription = tr("Zoom %s times", label); stateDescription = tr("%s times", label) },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                label + "×",
                style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold),
                color = if (zoom > 1.05f) Color.Black else Color.White,
                maxLines = 1,
            )
        }
        ZoomStepButton("−", tr("Zoom out"), -1, current, setZoom)
    }
}

/** − or +: a tap zooms by [ZOOM_TAP_FACTOR], holding keeps zooming smoothly. */
@Composable
private fun ZoomStepButton(
    text: String,
    description: String,
    direction: Int,
    current: State<Float>,
    onZoom: State<(Float) -> Unit>,
) {
    Box(
        Modifier
            .size(48.dp)
            .clip(CircleShape)
            .pointerInput(direction) {
                detectTapGestures(
                    onPress = {
                        val factor = if (direction > 0) ZOOM_TAP_FACTOR else 1f / ZOOM_TAP_FACTOR
                        onZoom.value(current.value * factor)
                        coroutineScope {
                            val hold = launch {
                                delay(ZOOM_HOLD_DELAY_MS)
                                while (true) {
                                    onZoom.value(current.value * if (direction > 0) ZOOM_HOLD_FACTOR else 1f / ZOOM_HOLD_FACTOR)
                                    delay(ZOOM_HOLD_TICK_MS)
                                }
                            }
                            tryAwaitRelease()
                            hold.cancel()
                        }
                    },
                )
            }
            .semantics(mergeDescendants = true) {
                role = Role.Button
                contentDescription = description
                onClick(label = description) { onZoom.value(current.value * if (direction > 0) ZOOM_TAP_FACTOR else 1f / ZOOM_TAP_FACTOR); true }
            },
        contentAlignment = Alignment.Center,
    ) {
        Text(text, style = MaterialTheme.typography.titleLarge, color = Color.White)
    }
}

/** "1", "2.5", "10": one decimal below 10x. */
private fun zoomLabel(zoom: Float): String =
    if (zoom >= 9.95f) "10" else String.format(java.util.Locale.US, "%.1f", zoom).removeSuffix(".0")

private val ZOOM_PRESETS = listOf(1f, 2f, 5f, 10f)
private const val ZOOM_TAP_FACTOR = 1.25f
private const val ZOOM_HOLD_FACTOR = 1.04f
private const val ZOOM_HOLD_DELAY_MS = 300L
private const val ZOOM_HOLD_TICK_MS = 30L

/** UW · W · T, as Google Camera shows them: the selected lens in a filled circle. */
@Composable
private fun LensSelector(
    labels: List<String>,
    selected: String,
    onSelect: (String) -> Unit,
    modifier: Modifier,
    vertical: Boolean = false,
) {
    val buttons = @Composable {
        // Upright: the longest lens at the top, as zooming in goes up.
        for (label in if (vertical) labels.asReversed() else labels) {
            val isSelected = label == selected
            Box(
                Modifier
                    .size(if (vertical) 44.dp else 48.dp)
                    .clip(CircleShape)
                    .background(if (isSelected) LensSelected else Color.Transparent)
                    .clickable(role = Role.Button) { onSelect(label) }
                    .semantics { this.selected = isSelected },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    label,
                    style = MaterialTheme.typography.titleSmall,
                    color = if (isSelected) Color.Black else Color.White,
                )
            }
        }
    }
    val shape = modifier
        .clip(RoundedCornerShape(28.dp))
        .background(if (vertical) PanelChipFill else CameraSurface)
        .padding(4.dp)
    if (vertical) {
        Column(shape, verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally) { buttons() }
    } else {
        Row(shape, horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) { buttons() }
    }
}

/** Zoom mode preset pills (`0.5`, `1`, `2`, `5`…): the active pill shows the live zoom factor (e.g. `1.7×`). */
@Composable
private fun ZoomSelector(
    presets: List<ZoomPolicy.Preset>,
    displayZoom: Float,
    onSelect: (ZoomPolicy.Preset) -> Unit,
    modifier: Modifier,
    vertical: Boolean = false,
) {
    val activeIdx = ZoomPolicy.activePresetIndex(displayZoom, presets)
    val items = if (vertical) presets.indices.reversed() else presets.indices
    val buttons = @Composable {
        for (i in items) {
            val preset = presets[i]
            val isSelected = i == activeIdx
            val text = if (isSelected) "${ZoomPolicy.formatFactor(displayZoom)}×" else preset.label
            Box(
                Modifier
                    .size(if (vertical) 44.dp else 48.dp)
                    .clip(CircleShape)
                    .background(if (isSelected) LensSelected else Color.Transparent)
                    .clickable(role = Role.Button) { onSelect(preset) }
                    .semantics { this.selected = isSelected },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text,
                    style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
                    maxLines = 1,
                    color = if (isSelected) Color.Black else Color.White,
                )
            }
        }
    }
    val shape = modifier
        .clip(RoundedCornerShape(28.dp))
        .background(if (vertical) PanelChipFill else CameraSurface)
        .padding(4.dp)
    if (vertical) {
        Column(shape, verticalArrangement = Arrangement.spacedBy(4.dp), horizontalAlignment = Alignment.CenterHorizontally) { buttons() }
    } else {
        Row(shape, horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) { buttons() }
    }
}

/**
 * Focus lock ring at ([x], [y]) of the viewfinder (normalised): pulsing while focusing, white once
 * focus is locked, red when the camera couldn't find focus there. The ring is about the metered spot; the square
 * inside it is the AF box ([focusSize] of the short side); a dot once AF falls back to the ring's area. Dim and dashed
 * while a tracked subject is out of sight and [searching] for.
 */
@Composable
private fun BoxScope.FocusRing(x: Float, y: Float, afState: Int?, focusSize: Float, searching: Boolean = false) {
    val scanning = afState == CameraMetadata.CONTROL_AF_STATE_ACTIVE_SCAN || afState == CameraMetadata.CONTROL_AF_STATE_PASSIVE_SCAN
    val pulse by rememberInfiniteTransition(label = "focus").animateFloat(
        initialValue = 0.4f,
        targetValue = 1f,
        animationSpec = infiniteRepeatable(tween(350), RepeatMode.Reverse),
        label = "focus pulse",
    )
    // The small box's miss isn't shown: CameraController retries with the spot first.
    val failed = afState == CameraMetadata.CONTROL_AF_STATE_NOT_FOCUSED_LOCKED && focusSize >= MeterArea.SPOT_SIZE
    val color = if (failed) Color(0xFFFF5252) else Color.White
    val ringSize = 72.dp
    Canvas(
        Modifier
            .matchParentSize()
            .graphicsLayer { alpha = if (searching) 0.55f else if (scanning) pulse else 1f },
    ) {
        val radius = ringSize.toPx() / 2
        val center = Offset(x * size.width, y * size.height)
        val dash = if (searching) PathEffect.dashPathEffect(floatArrayOf(6.dp.toPx(), 5.dp.toPx())) else null
        drawCircle(color, radius, center, style = Stroke(width = 2.dp.toPx(), pathEffect = dash))
        if (focusSize < MeterArea.SPOT_SIZE) {
            val box = focusSize * min(size.width, size.height)
            drawRect(color, center - Offset(box / 2, box / 2), Size(box, box), style = Stroke(width = 1.5.dp.toPx()))
        } else {
            drawCircle(color, 3.dp.toPx(), center) // AF uses the ring's area
        }
    }
}

/**
 * Where the focus ring can be grabbed, around ([x], [y]) of a [view]-sized viewfinder (normalised): a drag moves the
 * point ([onDrag], then [onDragEnd] focuses there), a tap focuses at the tap as anywhere else ([onTap]). It sits above
 * the viewfinder's own gestures, so a drag here doesn't also start the press-and-hold comparison.
 */
@Composable
private fun BoxScope.FocusHandle(
    x: Float,
    y: Float,
    view: IntSize,
    onTap: (Float, Float) -> Unit,
    onDrag: (Float, Float) -> Unit,
    onDragEnd: () -> Unit,
) {
    // The gesture code outlives recompositions: it reads the latest point and size.
    val point by rememberUpdatedState(x to y)
    val viewNow by rememberUpdatedState(view)
    val half = with(LocalDensity.current) { FOCUS_HANDLE_SIZE.toPx() / 2 }
    if (view.width == 0 || view.height == 0) return
    Box(
        Modifier
            .align(Alignment.TopStart)
            .offset { IntOffset((x * view.width - half).roundToInt(), (y * view.height - half).roundToInt()) }
            .size(FOCUS_HANDLE_SIZE)
            .pointerInput(Unit) {
                // Summed from the drag's start: several moves can come before the point recomposes.
                var start = point
                var moved = Offset.Zero
                detectDragGestures(
                    onDragStart = {
                        start = point
                        moved = Offset.Zero
                    },
                    onDragEnd = onDragEnd,
                    onDragCancel = onDragEnd,
                ) { change, amount ->
                    change.consume()
                    moved += amount
                    onDrag(start.first + moved.x / viewNow.width, start.second + moved.y / viewNow.height)
                }
            }
            .pointerInput(Unit) {
                detectTapGestures { o ->
                    val (px, py) = point
                    onTap(px + (o.x - half) / viewNow.width, py + (o.y - half) / viewNow.height)
                }
            },
    )
}

/**
 * Video stabilization on or off (video mode, top right of the picture): white with a phone and its shake marks when
 * on, dark and slashed when off; dimmed and inert while recording, since a change restarts the preview.
 */
@Composable
private fun StabilizationButton(on: Boolean, enabled: Boolean, onClick: () -> Unit, modifier: Modifier = Modifier) {
    val label = tr("Video stabilization")
    val state = if (on) tr("On") else tr("Off")
    val fg = if (on) Color.Black else Color.White
    Box(
        modifier
            .size(40.dp)
            .graphicsLayer { alpha = if (enabled) 1f else 0.4f }
            .clip(CircleShape)
            .background(if (on) Color.White.copy(alpha = 0.92f) else CameraSurface)
            .clickable(enabled = enabled, role = Role.Switch, onClick = onClick)
            .semantics {
                contentDescription = label
                stateDescription = state
            },
        contentAlignment = Alignment.Center,
    ) {
        Canvas(Modifier.size(22.dp)) {
            val stroke = 1.6.dp.toPx()
            // The phone, upright in the middle.
            val pw = size.width * 0.36f
            val ph = size.height * 0.62f
            val topLeft = Offset((size.width - pw) / 2, (size.height - ph) / 2)
            drawRoundRect(fg, topLeft, Size(pw, ph), CornerRadius(2.5.dp.toPx()), style = Stroke(stroke))
            // Shake marks either side.
            val gap = size.width * 0.1f
            for (side in listOf(-1f, 1f)) {
                val x = size.width / 2 + side * (pw / 2 + gap)
                drawLine(fg, Offset(x, size.height * 0.36f), Offset(x, size.height * 0.64f), stroke, StrokeCap.Round)
            }
            if (!on) drawLine(fg, Offset(size.width * 0.12f, size.height * 0.12f), Offset(size.width * 0.88f, size.height * 0.88f), stroke, StrokeCap.Round)
        }
    }
}

/** The loupe's frame (the renderer draws the image inside it), with the AF box magnified at its centre. */
@Composable
private fun BoxScope.LoupeFrame(l: ViewfinderRenderer.Loupe, focusSize: Float) {
    Canvas(Modifier.matchParentSize()) {
        val side = l.size * size.width
        val center = Offset(l.centerX * size.width, l.centerY * size.height)
        drawRect(Color.White, center - Offset(side / 2, side / 2), Size(side, side), style = Stroke(width = 2.dp.toPx()))
        val box = focusSize * min(size.width, size.height) * l.zoom
        drawRect(Color.White, center - Offset(box / 2, box / 2), Size(box, box), style = Stroke(width = 1.dp.toPx()))
    }
}

/**
 * The loupe for a drag at ([x], [y]) of a [view]-sized viewfinder: a [side] px square [gap] px above the point (under
 * the finger otherwise), or below it near the top, kept inside the view.
 */
private fun loupeAt(x: Float, y: Float, view: IntSize, side: Float, gap: Float): ViewfinderRenderer.Loupe? {
    if (view.width == 0 || view.height == 0) return null
    val w = view.width.toFloat()
    val h = view.height.toFloat()
    val s = min(side, min(w, h))
    val above = y * h - gap - s / 2
    val cy = if (above >= s / 2) above else y * h + gap + s / 2
    val cx = (x * w).coerceIn(s / 2, w - s / 2)
    return ViewfinderRenderer.Loupe(x, y, cx / w, cy.coerceIn(s / 2, h - s / 2) / h, s / w, LOUPE_ZOOM)
}

@Composable
private fun Shutter(
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    video: Boolean = false,
    stopLabel: String? = null,
    queued: Boolean = false,
    busy: Boolean = false,
    size: Dp = 76.dp,
    merge: Boolean = false,
    plannedFrames: Int? = null,
    exposureNs: Long? = null,
    burstFrameNs: Long? = exposureNs,
    burstProgress: Float? = null,
    burstStatus: app.rawboy.camera.capture.CameraController.BurstStatus? = null,
) {
    val stopping = stopLabel != null
    val activeBurst = burstStatus.takeIf { !video && !stopping }
    // The shot will merge frames: an amber ring round the white disc.
    val mergeRing = merge && !video && !stopping && activeBurst == null
    val accent = MaterialTheme.colorScheme.primary
    val ring = if (queued || mergeRing) accent else if (enabled) Color.White else Color.Gray
    // Video: a red dot; while recording, shooting a long exposure, or counting down a timer, a stop square.
    val fill = if (!video) { if (queued) ring else if (enabled) Color.White else Color.Gray } else if (enabled) NoticeCritical else Color.Gray
    val shape = if (stopping) RoundedCornerShape(8.dp) else CircleShape
    val durationBadge = when {
        video || stopping -> null
        activeBurst != null && !activeBurst.merging ->
            CaptureDuration.remainingValue(activeBurst.captured, activeBurst.total, burstFrameNs)?.let { tr("%ss", it) }
        activeBurst == null && plannedFrames != null && plannedFrames > 1 ->
            CaptureDuration.formatValue(plannedFrames, if (plannedFrames > 1) burstFrameNs else exposureNs)?.let { tr("%ss", it) }
        else -> null
    }
    val spokenState = when {
        activeBurst != null -> tr("%s of %s frames", activeBurst.captured, activeBurst.total)
        plannedFrames != null && plannedFrames > 1 -> tr("merges %s", tr("%s frames", plannedFrames))
        else -> null
    }
    Box(modifier.size(size), contentAlignment = Alignment.Center) {
        if (activeBurst != null) {
            val fraction = (burstProgress ?: if (activeBurst.total > 0) activeBurst.captured.toFloat() / activeBurst.total else 0f).coerceIn(0f, 1f)
            Box(
                Modifier
                    .size(size)
                    .clickable(
                        enabled = false,
                        role = Role.Button,
                        onClick = {},
                    )
                    .semantics {
                        contentDescription = tr("Merging frames")
                        if (spokenState != null) stateDescription = spokenState
                    },
                contentAlignment = Alignment.Center,
            ) {
                Canvas(Modifier.fillMaxSize()) {
                    val strokePx = 4.dp.toPx()
                    val inset = strokePx / 2f
                    val arcSize = Size(this.size.width - strokePx, this.size.height - strokePx)
                    drawArc(
                        color = accent.copy(alpha = 0.28f),
                        startAngle = 0f,
                        sweepAngle = 360f,
                        useCenter = false,
                        topLeft = Offset(inset, inset),
                        size = arcSize,
                        style = Stroke(width = strokePx),
                    )
                    drawArc(
                        color = accent,
                        startAngle = -90f,
                        sweepAngle = 360f * fraction,
                        useCenter = false,
                        topLeft = Offset(inset, inset),
                        size = arcSize,
                        style = Stroke(width = strokePx, cap = StrokeCap.Round),
                    )
                }
                CircularProgressIndicator(Modifier.size(size * 0.36f), color = Color.White, strokeWidth = 2.5.dp)
            }
        } else {
            Box(
                Modifier
                    .size(size)
                    .border(BorderStroke(4.dp, ring), CircleShape)
                    .padding(if (stopping) size * (20f / 76f) else 8.dp)
                    .clip(shape)
                    .background(fill)
                    .clickable(
                        enabled = enabled,
                        onClickLabel = stopLabel ?: if (video) tr("Start recording") else tr("Take a photo"),
                        role = Role.Button,
                        onClick = onClick,
                    )
                    .semantics {
                        contentDescription = stopLabel ?: if (video) tr("Record") else tr("Shutter")
                        if (spokenState != null) stateDescription = spokenState
                    },
            )
        }
        // After Stop: the file is being finished; a spinning ring says the app is working, not frozen.
        if (busy) CircularProgressIndicator(Modifier.size(size), color = accent, strokeWidth = 4.dp)
        // A merged burst's capture time in seconds (frames × shutter), counting down while it is taken; a single frame shows none.
        if (durationBadge != null) {
            Text(
                durationBadge,
                style = MaterialTheme.typography.labelMedium.copy(
                    fontSize = 13.sp,
                    lineHeight = 13.sp,
                    fontWeight = FontWeight.Bold,
                    fontFeatureSettings = "tnum",
                ),
                color = Color.Black,
                maxLines = 1,
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .offset(x = 3.dp, y = 12.dp)
                    .defaultMinSize(minWidth = 28.dp, minHeight = 28.dp)
                    .clip(RoundedCornerShape(14.dp))
                    .background(accent)
                    .border(2.dp, Color.Black, RoundedCornerShape(14.dp))
                    .padding(horizontal = 8.dp, vertical = 4.dp)
                    .wrapContentSize(Alignment.Center)
                    .clearAndSetSemantics { },
            )
        }
    }
}

/** Street mode's badge (a mode's grey capsule) in the top bar; tapping exits Street mode into the full camera. */
@Composable
private fun StreetModePill(onClick: () -> Unit) {
    Text(
        tr("STREET"),
        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.Bold, letterSpacing = 0.8.sp),
        color = Color.White,
        modifier = Modifier
            .padding(horizontal = 4.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(ActiveCapsule)
            .clickable(
                onClickLabel = tr("Switch to full camera"),
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = 10.dp, vertical = 6.dp),
    )
}

/** Horizontal Snap Focus zone selector for portrait Street mode (`AF · 1.5m · 2.5m · 5m · ∞`). */
@Composable
private fun SnapFocusBar(
    selected: SnapFocus,
    calibrated: Boolean,
    onSelect: (SnapFocus) -> Unit,
) {
    Row(
        Modifier
            .clip(RoundedCornerShape(18.dp))
            .background(PlateFill)
            .padding(3.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (preset in SnapFocus.entries) {
            val active = preset == selected
            Text(
                tr(preset.displayLabel(calibrated)),
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = if (active) FontWeight.Bold else FontWeight.Medium),
                color = if (active) Color.Black else Color.White.copy(alpha = 0.8f),
                modifier = Modifier
                    .clip(RoundedCornerShape(15.dp))
                    .background(if (active) SelectedFill else Color.Transparent)
                    .clickable(enabled = !active) { onSelect(preset) }
                    .semantics { stateDescription = if (active) tr("Selected") else tr("Not selected") }
                    .padding(horizontal = 11.dp, vertical = 6.dp),
            )
        }
    }
}

/** Compact tap-to-cycle Snap Focus chip for landscape Street mode. */
@Composable
private fun SnapFocusChip(
    selected: SnapFocus,
    calibrated: Boolean,
    onClick: () -> Unit,
) {
    val fixed = selected != SnapFocus.AF
    Text(
        tr(selected.displayLabel(calibrated)),
        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
        color = if (fixed) Color.Black else Color.White,
        modifier = Modifier
            .clip(RoundedCornerShape(16.dp))
            .background(if (fixed) SelectedFill else PlateFill)
            .clickable(
                onClickLabel = tr("Snap focus"),
                role = Role.Button,
                onClick = onClick,
            )
            .padding(horizontal = 12.dp, vertical = 8.dp),
    )
}

/**
 * Outlines the stabilized video's frame inside the recorded 4:3 one: [target] aspect (width / height as the window shows
 * it), [StabCrop.CROP_16_9] of the frame's long side, centred. The steadying moves it, so it is a guide, not a crop.
 */
@Composable
private fun VideoFrameGuide(target: Float) {
    androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
        val fill = StabCrop.CROP_16_9.toFloat()
        val w: Float
        val h: Float
        if (target >= 1f) {
            w = size.width * fill
            h = w / target
        } else {
            h = size.height * fill
            w = h * target
        }
        drawRect(
            Color.White.copy(alpha = 0.6f),
            androidx.compose.ui.geometry.Offset((size.width - w) / 2f, (size.height - h) / 2f),
            androidx.compose.ui.geometry.Size(w, h),
            style = androidx.compose.ui.graphics.drawscope.Stroke(width = 1.dp.toPx()),
        )
    }
}

/** Width over height, as the window shows it, of video's [shape] ([FrameAspect.FULL] is 4:3) at [turns] quarter turns. */
private fun videoTargetOf(shape: FrameAspect, turns: Int): Float {
    val ratio = if (shape == FrameAspect.FULL) 4f / 3f else shape.ratio
    return if (turns % 2 == 1) ratio else 1f / ratio
}

/**
 * Dims the parts of the viewfinder outside [target] (width / height as the window shows it): a 16:9 clip's frame, or the
 * photo's chosen [FrameAspect].
 */
@Composable
private fun FrameShade(target: Float) {
    androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
        val shade = Color.Black.copy(alpha = 0.55f)
        val a = size.width / size.height
        if (a > target) {
            val bar = (size.width - size.height * target) / 2f
            drawRect(shade, androidx.compose.ui.geometry.Offset.Zero, androidx.compose.ui.geometry.Size(bar, size.height))
            drawRect(shade, androidx.compose.ui.geometry.Offset(size.width - bar, 0f), androidx.compose.ui.geometry.Size(bar, size.height))
        } else {
            val bar = (size.height - size.width / target) / 2f
            drawRect(shade, androidx.compose.ui.geometry.Offset.Zero, androidx.compose.ui.geometry.Size(size.width, bar))
            drawRect(shade, androidx.compose.ui.geometry.Offset(0f, size.height - bar), androidx.compose.ui.geometry.Size(size.width, bar))
        }
    }
}

/** What the shutter takes: a photo, a long exposure (LONG, as on the iPhone), a video or a series of frames. */
private enum class CaptureMode(val label: String) { PHOTO("PHOTO"), LONG("LONG"), VIDEO("VIDEO"), TIMELAPSE("TIMELAPSE") }

/**
 * PHOTO, LONG, VIDEO and TIMELAPSE by the shutter, as on the iPhone: the active one on a grey capsule, no plate round them. In a row
 * under the shutter; vertical in landscape, where the shutter has its own column and the active one is also yellow.
 * Locked while recording. [showLong] false (Easy mode): Photo and Video only.
 */
@Composable
private fun ModeSwitch(mode: CaptureMode, showLong: Boolean, enabled: Boolean, vertical: Boolean = false, onSelect: (CaptureMode) -> Unit) {
    val modes = CaptureMode.entries.filter { showLong || (it != CaptureMode.LONG && it != CaptureMode.TIMELAPSE) }
    val item = @Composable { m: CaptureMode ->
        val selected = m == mode
        Box(
            Modifier
                .heightIn(min = if (vertical) 40.dp else 48.dp)
                .clip(RoundedCornerShape(24.dp))
                .clickable(enabled = enabled && !selected, role = Role.Tab) { onSelect(m) }
                .semantics { this.selected = selected },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                tr(m.label),
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                color = when {
                    !selected -> Color.White.copy(alpha = 0.6f)
                    vertical -> HeldYellow
                    else -> Color.White
                },
                maxLines = 1,
                softWrap = false,
                modifier = Modifier
                    .clip(CircleShape)
                    .background(if (selected) ActiveCapsule else Color.Transparent)
                    .padding(horizontal = if (vertical || modes.size < 4) 12.dp else 8.dp, vertical = 8.dp),
            )
        }
    }
    val dim = Modifier.alpha(if (enabled) 1f else 0.4f)
    if (vertical) {
        Column(dim, horizontalAlignment = Alignment.CenterHorizontally) { modes.forEach { item(it) } }
    } else {
        // Fits on every phone; it scrolls only with very large text. Off otherwise, or it would take the swipe that
        // changes the mode.
        val scroll = rememberScrollState()
        Row(dim.horizontalScroll(scroll, enabled = scroll.maxValue in 1 until Int.MAX_VALUE), horizontalArrangement = Arrangement.spacedBy(if (modes.size < 4) 4.dp else 1.dp)) {
            modes.forEach { item(it) }
        }
    }
}

/** A pill of two choices, [first] or [second], the selected one filled ([secondSelected] picks which). */
@Composable
private fun TwoWaySwitch(
    first: String,
    second: String,
    secondSelected: Boolean,
    enabled: Boolean,
    vertical: Boolean = false,
    onSelect: (Boolean) -> Unit,
) {
    val item = @Composable { label: String, selected: Boolean, target: Boolean ->
        Text(
            label,
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold, letterSpacing = 0.8.sp),
            color = if (selected) Color.Black else Color.White.copy(alpha = if (enabled) 0.8f else 0.4f),
            modifier = Modifier
                .clip(RoundedCornerShape(16.dp))
                .background(if (selected) SelectedFill else Color.Transparent)
                .clickable(enabled = enabled && !selected) { onSelect(target) }
                .semantics { stateDescription = if (selected) tr("Selected") else tr("Not selected") }
                .padding(horizontal = 14.dp, vertical = 8.dp),
        )
    }
    val shape = RoundedCornerShape(20.dp)
    val mod = Modifier.clip(shape).background(PlateFill).padding(3.dp)
    if (vertical) {
        Column(mod, horizontalAlignment = Alignment.CenterHorizontally) { item(first, !secondSelected, false); item(second, secondSelected, true) }
    } else {
        Row(mod) { item(first, !secondSelected, false); item(second, secondSelected, true) }
    }
}

private fun formatRecordingTime(ms: Long): String {
    val total = ms / 1000
    return "%02d:%02d".format(total / 60, total % 60)
}

/**
 * Colour / black and white switch: "B&W", filled while B&W mode is on. B&W mode keeps its own stock and filter, and
 * colour mode its look and warmth, so the two can be swapped back and forth. [touchTarget] widens the tappable box
 * around the 36 dp key (the main screen's, 48 dp, beside the shutter); the stock tray keeps it tight.
 */
@Composable
private fun MonoToggle(on: Boolean, onChange: (Boolean) -> Unit, touchTarget: Dp = 36.dp) {
    Box(
        Modifier
            .size(touchTarget)
            .clip(RoundedCornerShape(10.dp))
            // A switch for TalkBack (checkable, on/off), named on the node that takes the tap.
            .semantics { contentDescription = tr("Black and white") }
            .toggleable(value = on, role = Role.Switch, onValueChange = onChange),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(if (on) Color.White else PlateFill),
            contentAlignment = Alignment.Center,
        ) {
            Text(tr("B&W"), style = MaterialTheme.typography.labelMedium, color = if (on) Color.Black else Color.White)
        }
    }
}

/**
 * The Film toggle (a film strip, filled while Film mode is on): the film stocks or the LUT looks. Each mode keeps its own
 * pick, so the two can be swapped back and forth. It sits next to B&W, left of the Look menu; turning it on in B&W mode
 * leaves B&W.
 */
@Composable
private fun FilmToggle(on: Boolean, onChange: (Boolean) -> Unit, modifier: Modifier = Modifier) {
    Box(
        modifier
            .size(36.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(if (on) Color.White else PlateFill)
            // A switch for TalkBack (checkable, on/off), named on the node that takes the tap.
            .semantics { contentDescription = tr("Film stocks") }
            .toggleable(value = on, role = Role.Switch, onValueChange = onChange),
        contentAlignment = Alignment.Center,
    ) {
        Icon(FilmIcon, contentDescription = null, tint = if (on) Color.Black else Color.White, modifier = Modifier.size(22.dp))
    }
}

/**
 * Pill button showing the loaded stock/look and toggling the non-blocking [StockTray] over the bottom of the viewfinder.
 */
@Composable
private fun StockPillButton(
    name: String,
    open: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    alignEnd: Boolean = false,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = if (alignEnd) Arrangement.End else Arrangement.Start,
        modifier = modifier.fillMaxWidth(),
    ) {
        OutlinedButton(
            onClick = onClick,
            enabled = enabled,
            border = BorderStroke(1.dp, if (open) Color.White else MaterialTheme.colorScheme.outline),
            colors = ButtonDefaults.outlinedButtonColors(
                containerColor = if (open) Color.White.copy(alpha = 0.14f) else Color.Transparent,
            ),
            contentPadding = PaddingValues(start = 14.dp, end = 8.dp),
            modifier = Modifier
                .heightIn(min = 36.dp)
                .semantics {
                    contentDescription = tr("Film stock, %s", name)
                    stateDescription = if (open) tr("Expanded") else tr("Collapsed")
                },
        ) {
            Text(name, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
            Icon(
                Icons.Filled.ArrowDropDown,
                contentDescription = null,
                modifier = Modifier.graphicsLayer { rotationZ = if (open) 180f else 0f },
            )
        }
    }
}

/**
 * The stock's name under the picture (portrait), with the photo [frame]'s name after it while one is on: a tap opens the
 * stock tray. [paired]: on a capsule, beside LONG's or the double exposure's.
 */
@Composable
private fun StockName(name: String, frame: String?, open: Boolean, enabled: Boolean, onClick: () -> Unit, paired: Boolean = false) {
    val shown = if (frame == null) name else "$name · $frame"
    Box(
        Modifier
            .heightIn(min = 44.dp)
            .clip(RoundedCornerShape(22.dp))
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics(mergeDescendants = true) {
                contentDescription = tr("Film stock, %s", shown)
                stateDescription = if (open) tr("Expanded") else tr("Collapsed")
            },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            shown,
            style = MaterialTheme.typography.titleSmall,
            color = Color.White.copy(alpha = if (paired) 0.85f else 0.65f),
            textAlign = TextAlign.Center,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = if (paired) {
                Modifier.clip(CircleShape).background(PlateFill).padding(horizontal = 14.dp, vertical = 6.dp)
            } else {
                Modifier.padding(horizontal = 16.dp)
            },
        )
    }
}

/** The film button at the shutter row's start: opens and closes the stock tray, as the stock's name does. */
@Composable
private fun FilmButton(name: String, open: Boolean, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(56.dp)
            .alpha(if (enabled) 1f else 0.4f)
            .clip(CircleShape)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = tr("Film stock, %s", name)
                stateDescription = if (open) tr("Expanded") else tr("Collapsed")
            },
        contentAlignment = Alignment.Center,
    ) {
        Icon(FilmIcon, contentDescription = null, tint = Color.White, modifier = Modifier.size(26.dp))
    }
}

/** Brief translucent readout over the viewfinder when swiping stocks or toggling Film/B&W. */
@Composable
private fun StockSwitchHud(look: Look) {
    Column(
        horizontalAlignment = Alignment.CenterHorizontally,
        modifier = Modifier
            .clip(RoundedCornerShape(12.dp))
            .background(NoticeSurface)
            .border(1.dp, Color(0x33FFFFFF), RoundedCornerShape(12.dp))
            .padding(horizontal = 14.dp, vertical = 8.dp),
    ) {
        Text(
            tr(Looks.categoryLabel(look)).uppercase(),
            style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold, letterSpacing = 0.6.sp),
            color = Color.White.copy(alpha = 0.6f),
            maxLines = 1,
        )
        Text(
            look.name,
            style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
            color = Color.White,
            textAlign = TextAlign.Center,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        look.note?.let { note ->
            Text(
                tr(note),
                style = MaterialTheme.typography.labelSmall,
                color = Color.White.copy(alpha = 0.72f),
                textAlign = TextAlign.Center,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/**
 * Non-blocking bottom-docked stock picker over the bottom edge of the viewfinder: category filter chips when the mode
 * has multiple families (Colour negative / Cinema print / Slide, or Colour / Experimental), a horizontally scrollable
 * strip of stocks that stays open so each tap previews live, and a 1-line character note for the loaded stock.
 */
@Composable
private fun StockTray(
    looks: List<Look>,
    selected: Look,
    onSelect: (Look) -> Unit,
    onClose: () -> Unit,
    toggles: (@Composable RowScope.() -> Unit)? = null,
    sliders: (@Composable ColumnScope.() -> Unit)? = null,
) {
    val sections = remember(looks) { Looks.pickerSections(looks) }
    var activeCategory by remember(looks) { mutableStateOf<String?>(null) }
    val filterableSections = remember(sections) {
        if (sections.size > 1) sections.filter { it.id != "NATURAL" } else emptyList()
    }
    val visibleLooks = remember(looks, sections, activeCategory) {
        activeCategory?.let { cat -> sections.firstOrNull { it.id == cat }?.looks } ?: looks
    }
    val listState = rememberLazyListState()
    LaunchedEffect(selected.id, visibleLooks) {
        val index = visibleLooks.indexOfFirst { it.id == selected.id }
        if (index >= 0) listState.animateScrollToItem(index)
    }

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .panelSurface()
            // Consume taps on the tray surface so they don't fall through to viewfinder focus/dismiss.
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
            .padding(horizontal = 12.dp, vertical = 4.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            toggles?.invoke(this)
            Row(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .weight(1f)
                    .horizontalScroll(rememberScrollState()),
            ) {
                if (filterableSections.isNotEmpty()) {
                    StockCategoryChip(
                        label = tr("All"),
                        selected = activeCategory == null,
                        onClick = { activeCategory = null },
                    )
                    for (sec in filterableSections) {
                        StockCategoryChip(
                            label = tr(sec.shortLabel),
                            selected = activeCategory == sec.id,
                            onClick = { activeCategory = sec.id },
                        )
                    }
                } else {
                    Text(
                        tr(Looks.categoryLabel(selected)),
                        style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
                        color = Color.White.copy(alpha = 0.6f),
                    )
                }
            }
            PanelDone(onClose)
        }

        LazyRow(
            state = listState,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            items(visibleLooks, key = { it.id }) { look ->
                PanelChip(look.name, look.id == selected.id, onClick = { onSelect(look) })
            }
        }

        val noteText = selected.note?.let { tr(it) }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.fillMaxWidth(),
        ) {
            Text(
                tr(Looks.categoryLabel(selected)),
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.SemiBold),
                color = Color.White.copy(alpha = 0.6f),
                maxLines = 1,
            )
            if (noteText != null) {
                Text(
                    " · $noteText",
                    style = MaterialTheme.typography.labelSmall,
                    color = PanelNote,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        sliders?.let { Column(Modifier.padding(top = 4.dp), content = it) }
    }
}

@Composable
private fun StockCategoryChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    Box(
        Modifier
            .heightIn(min = 48.dp)
            .clickable(interactionSource = null, indication = null, role = Role.Button, onClick = onClick)
            .semantics { this.selected = selected },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.labelSmall.copy(
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
            ),
            color = if (selected) OnSelected else Color.White.copy(alpha = 0.82f),
            maxLines = 1,
            modifier = Modifier
                .clip(RoundedCornerShape(6.dp))
                .background(if (selected) SelectedFill else PlateFill)
                .padding(horizontal = 9.dp, vertical = 4.dp),
        )
    }
}

/**
 * B&W mode's colour filter, upright: a menu like the Look pill above it (the chips ran off the edge on 360-411 dp
 * phones). The pill and each item show a dot of the filter's colour before its name. Turned sideways, [FilterColumn]
 * shows them all.
 */
@Composable
private fun FilterRow(selected: BwFilter, onSelect: (BwFilter) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(Modifier.height(36.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(tr("Filter"), style = MaterialTheme.typography.bodyMedium, modifier = Modifier.width(88.dp))
        Box {
            OutlinedButton(
                onClick = { open = true },
                contentPadding = PaddingValues(start = 16.dp, end = 8.dp),
                modifier = Modifier
                    .heightIn(min = 32.dp)
                    .semantics { contentDescription = tr("Filter, %s", tr(selected.label)) },
            ) {
                FilterDot(selected)
                Text(tr(selected.label))
                Icon(Icons.Filled.ArrowDropDown, contentDescription = null)
            }
            DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
                for (f in BwFilter.entries) {
                    val isSelected = f == selected
                    DropdownMenuItem(
                        leadingIcon = { FilterDot(f, Modifier.padding(start = 4.dp)) },
                        text = {
                            Text(
                                tr(f.label),
                                fontWeight = if (isSelected) FontWeight.Bold else null,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        },
                        onClick = {
                            open = false
                            onSelect(f)
                        },
                        modifier = Modifier.semantics { this.selected = isSelected },
                    )
                }
            }
        }
    }
}

/** The filter's colour as a small dot (an empty space of the same size for None, so names line up in the menu). */
@Composable
private fun FilterDot(f: BwFilter, modifier: Modifier = Modifier) {
    val dot = FILTER_COLORS[f]
    Box(
        modifier
            .padding(end = 8.dp)
            .size(8.dp)
            .then(if (dot != null) Modifier.clip(CircleShape).background(dot) else Modifier),
    )
}

private val FILTER_COLORS = mapOf(
    BwFilter.YELLOW to Color(0xFFE8C400),
    BwFilter.ORANGE to Color(0xFFF08A00),
    BwFilter.RED to Color(0xFFD22222),
    BwFilter.GREEN to Color(0xFF22AA22),
)

/**
 * Slider with its value; double-tap the slider or tap the value to reset. The label and the value take the same
 * width, so the track, and the zero mark of a signed one, sit exactly at the middle of the screen.
 */
@Composable
private fun LookSlider(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    default: Float,
    onChange: (Float) -> Unit,
) = CompactSlider(label, value, range, default, rowHeight = 36.dp, labelWidth = LOOK_LABEL_WIDTH, valueWidth = LOOK_LABEL_WIDTH, onChange = onChange)

private val LOOK_LABEL_WIDTH = 88.dp

@Composable
private fun SettingsContent(settings: CameraSettings, vm: CameraViewModel, recording: Boolean, requestLocation: () -> Unit, shareDeviceReport: () -> Unit, shareTuningData: () -> Unit) {
    val maxResMp by vm.maxResMp.collectAsState()
    val hardwareDepth by vm.hardwareDepthAvailable.collectAsState()
    val dualPixel by vm.dualPixelAvailable.collectAsState()
    val video4k by vm.video4kAvailable.collectAsState()
    val videoTenBit by vm.videoTenBitAvailable.collectAsState()
    val video24fps by vm.video24fpsAvailable.collectAsState()
    val videoPreviewStab by vm.videoPreviewStabAvailable.collectAsState()
    val videoEngine by vm.videoEngine.collectAsState()
    val street by vm.streetActive.collectAsState()
    val focusCalibrated by vm.focusCalibrated.collectAsState()
    val powerLaunchLenses by vm.powerLaunchLenses.collectAsState()
    val tripod by vm.tripod.collectAsState()
    var lastPickedPowerCamera by remember {
        mutableStateOf((settings.powerLaunchCamera as? PowerLaunchCamera.Lens) ?: PowerLaunchCamera.DEFAULT_LENS)
    }
    if (settings.powerLaunchCamera is PowerLaunchCamera.Lens) {
        lastPickedPowerCamera = settings.powerLaunchCamera
    }
    // Before the Frames page's early return, so coming back from Frames lands on the Photo page again.
    var page by remember { mutableStateOf<SettingsPage?>(null) }
    var showFrames by remember { mutableStateOf(false) }
    if (showFrames) {
        FramesSettingsContent(settings, vm, onBack = { showFrames = false })
        return
    }
    // Street and Easy modes keep their short single list; the full camera has a root list and a page per topic.
    val full = !street && !settings.easy
    val open = page.takeIf { full }
    // Each page starts at its top; the system back steps back a page before it closes the sheet.
    val scroll = rememberScrollState()
    LaunchedEffect(open) { scroll.scrollTo(0) }
    BackHandler(enabled = open != null) { page = null }
    Column(
        Modifier
            .verticalScroll(scroll)
            .navigationBarsPadding()
            .padding(horizontal = 24.dp)
            .padding(bottom = 32.dp),
    ) {
        when (open) {
            null -> Text(tr("Settings"), style = MaterialTheme.typography.titleMedium)
            // Help draws its own header: ← Help on its list, ← the topic on a topic's page.
            SettingsPage.HELP -> {}
            else -> SettingsPageHeader(tr(open.title)) { page = null }
        }
        if (!full) {
        SettingsSection("Language", first = true)
        SettingChoice(
            title = "Interface language",
            subtitle = null,
            options = AppLanguage.entries,
            selected = settings.language,
            // Each language in its own name, so it can be found whatever the screen says now.
            label = {
                when (it) {
                    AppLanguage.SYSTEM -> "Phone"
                    AppLanguage.ENGLISH -> "English"
                    AppLanguage.UKRAINIAN -> "Українська"
                }
            },
            onSelect = vm::setLanguage,
        )

        SettingsSection("Street mode")
        SettingSwitch(
            title = "Street mode",
            subtitle = "Instant pocket camera: Colour or B&W, Snap Focus, single-frame ZSL",
            checked = street,
            enabled = !recording,
            onChange = { if (it) vm.setStreet(true) else vm.exitStreetMode() },
        )
        SettingSwitch(
            title = "Power double-press opens Street",
            subtitle = "Double-pressing the power button launches straight into Street mode",
            checked = settings.streetOnPowerLaunch,
            onChange = vm::setStreetOnPowerLaunch,
        )
        SettingChoice(
            title = "Power double-press camera",
            subtitle = "Which camera opens on a power-button double press",
            options = listOf(false, true),
            selected = settings.powerLaunchCamera is PowerLaunchCamera.Last,
            label = { if (it) "Last opened" else "Selected camera" },
            onSelect = { useLast ->
                vm.setPowerLaunchCamera(if (useLast) PowerLaunchCamera.Last else lastPickedPowerCamera)
            },
        )
        if (settings.powerLaunchCamera is PowerLaunchCamera.Lens) {
            val (backLenses, frontLenses) = powerLaunchLenses
            val cameraOptions = PowerLaunchCamera.optionsFor(backLenses, frontLenses, settings.powerLaunchCamera)
            val multipleFront = cameraOptions.count { it.front } > 1
            SettingChoice(
                title = "Camera",
                subtitle = null,
                options = cameraOptions,
                selected = settings.powerLaunchCamera,
                label = { cam ->
                    when {
                        !cam.front -> cam.lens
                        multipleFront -> tr("Selfie %s", cam.lens)
                        else -> "Selfie"
                    }
                },
                onSelect = vm::setPowerLaunchCamera,
                indent = true,
                scrollable = cameraOptions.size > 5,
            )
        }

        if (street) {
            SettingChoice(
                title = "Snap focus",
                subtitle = if (focusCalibrated) {
                    "Fixed zone focus distance for 0 ms focus lag; AF uses continuous autofocus"
                } else {
                    "Approximate zone focus (this lens is uncalibrated); AF uses continuous autofocus"
                },
                options = SnapFocus.entries,
                selected = settings.streetSnapFocus,
                label = { tr(it.displayLabel(focusCalibrated)) },
                onSelect = vm::setStreetSnapFocus,
            )
            SettingChoice(
                title = "Min shutter speed",
                subtitle = "Freezes moving street subjects by raising ISO when light drops",
                options = StreetShutter.entries,
                selected = settings.streetShutter,
                label = { tr(it.label) },
                onSelect = vm::setStreetShutter,
            )
            SettingSwitch(
                title = "Tap viewfinder to shoot",
                subtitle = "Tap anywhere on the frame to shoot; off taps to focus",
                checked = settings.streetTapToShoot,
                onChange = vm::setStreetTapToShoot,
            )
            if (vm.rawViewfinderAvailable) {
                SettingSwitch(
                    title = "Instant capture (ZSL)",
                    subtitle = "Zero-shutter-lag 3-frame RAW buffer (~65 MB RAM)",
                    checked = settings.streetZsl,
                    enabled = !recording,
                    onChange = vm::setStreetZsl,
                )
            }
            SettingsSection("Capture")
            ShutterSoundSetting(settings, vm)
            GeotagSetting(settings, vm, requestLocation)
            SettingSwitch(
                title = "Grid",
                subtitle = "3 × 3 lines over the viewfinder",
                checked = settings.showGrid,
                onChange = vm::setShowGrid,
            )
            SettingSwitch(
                title = "Level",
                subtitle = "Horizon line over the viewfinder",
                checked = settings.showLevel,
                onChange = vm::setShowLevel,
            )
        } else {
        SettingsSection("Easy mode")
        // First under Language/Street, so whoever set the phone up finds the way back to the full camera at once.
        SettingSwitch(
            title = "Easy mode",
            subtitle = "Big shutter and only the basics; the other settings wait",
            checked = settings.easy,
            enabled = !recording,
            onChange = vm::setEasy,
        )

        if (settings.easy) {
            // The few choices someone else's phone may need; the rest keep their values for when Easy mode is off.
            SettingsSection("Capture")
            ShutterSoundSetting(settings, vm)
            GeotagSetting(settings, vm, requestLocation)
            SettingSwitch(
                title = "QR codes",
                subtitle = "Tap to open a link, join Wi-Fi or copy",
                checked = settings.scanQr,
                onChange = vm::setScanQr,
            )
        }
        }
        SettingsAbout()
        } else when (open) {
            null -> SettingsRoot { page = it }
            SettingsPage.PHOTO -> {
            SettingsSection("Look", first = true)
            CompactSlider(
                tr("Look strength"), settings.strength, 0f..100f, LookApplier.DEFAULT_STRENGTH,
                rowHeight = 40.dp, labelWidth = 104.dp, valueWidth = 44.dp,
                format = { it.roundToInt().toString() },
                onChange = { vm.setStrength(it.roundToInt().toFloat()) },
            )
            SettingSwitch(
                title = "Grain",
                subtitle = "Film grain on the viewfinder and photos",
                checked = settings.grain,
                onChange = vm::setGrain,
            )
            SettingSwitch(
                title = "Extreme halation",
                subtitle = "Strong red-orange glow around bright lights on the viewfinder and photos (white in B&W)",
                checked = settings.extremeHalation,
                onChange = vm::setExtremeHalation,
            )
            SettingSwitch(
                title = "Random light leak",
                subtitle = "Adds a random film light leak (edge burn, blob, sprocket holes, rebate glow, flare or start of roll) to saved shots",
                checked = settings.randomLightLeak,
                onChange = vm::setRandomLightLeak,
            )
            if (settings.randomLightLeak) {
                SettingChoice(
                    title = "Frequency",
                    subtitle = if (settings.randomLightLeakRate == CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE) {
                        "Every shot"
                    } else {
                        tr("%s random out of every %s shots", settings.randomLightLeakRate, CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE)
                    },
                    options = CameraSettings.LIGHT_LEAK_RATES,
                    selected = settings.randomLightLeakRate,
                    label = { "$it/${CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE}" },
                    onSelect = vm::setRandomLightLeakRate,
                    indent = true,
                )
                SettingSwitch(
                    title = "Short-side sprockets",
                    subtitle = "Also generate sprocket holes on the short edges; off keeps them on the long edges only",
                    checked = settings.shortSideSprockets,
                    onChange = vm::setShortSideSprockets,
                    indent = true,
                )
            }
            SettingChoice(
                title = "Photo shape",
                subtitle = "Crops the saved JPEG; the viewfinder shades what is cut off. The DNG keeps the whole sensor",
                options = FrameAspect.entries,
                selected = settings.frameAspect,
                label = { if (it == FrameAspect.FULL) "Full" else it.label },
                onSelect = vm::setFrameAspect,
                scrollable = true,
            )
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clickable { showFrames = true }
                    .padding(vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Column(Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(tr("Frames"), style = MaterialTheme.typography.bodyLarge)
                    Text(
                        tr("Film border, shoot info or date stamp"),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Text(
                    tr(settings.photoFrame.label),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Icon(
                    Icons.AutoMirrored.Filled.KeyboardArrowRight,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            // Both capture settings need 6 GB or more (DeviceMemory): no empty heading without them.
            if (DeviceMemory.heavyFeatures) SettingsSection("Capture")
            if (DeviceMemory.heavyFeatures) {
                SettingChoice(
                    title = tr("Burst merge"),
                    subtitle = when (settings.burstMode) {
                        BurstMode.OFF -> tr("Uses a single RAW frame for every shot")
                        BurstMode.AUTO -> tr("Merges 4 RAW frames in dim light and up to Burst frames in the dark; single frame in good light")
                        BurstMode.ON -> tr("Always merges RAW frames for cleaner shadows (flash off)")
                    },
                    options = listOf(BurstMode.OFF, BurstMode.AUTO, BurstMode.ON),
                    selected = settings.burstMode,
                    label = { tr(it.name.lowercase().replaceFirstChar { c -> c.uppercase() }) },
                    onSelect = vm::setBurstMode,
                )
                if (settings.burstMode != BurstMode.OFF) {
                    SettingChoice(
                        title = tr("Burst frames"),
                        subtitle = tr("4 is faster; 8 gives cleaner shadows"),
                        options = CameraSettings.BURST_FRAME_COUNTS,
                        selected = settings.burstFrameCount,
                        label = { tr("%s frames", it) },
                        onSelect = vm::setBurstFrameCount,
                    )
                }
            }
            if (vm.rawViewfinderAvailable && DeviceMemory.heavyFeatures) {
                SettingSwitch(
                    title = "Continuous RAW ring buffer",
                    subtitle = if (settings.burstMode == BurstMode.OFF) {
                        "Turn on Burst merge above to use zero-shutter-lag stacking"
                    } else {
                        "Zero-shutter-lag frame stacking; uses ~200 MB more RAM and more battery"
                    },
                    checked = settings.zslBurst,
                    enabled = !recording && settings.burstMode != BurstMode.OFF,
                    onChange = vm::setZslBurst,
                )
            }
            }
            SettingsPage.VIDEO -> {
            // Only where a lens streams 3840 x 2160 (from the ISP, or RAW video from a sensor that wide) and a hardware
            // encoder takes it (docs/video-4k30.md).
            if (video4k && DeviceMemory.heavyFeatures) {
                // RAW video with the look can't develop 4K in time (RAW_VIDEO_4K_NEEDS_FLAT): 1080p until Flat is on.
                val graded1080 = videoEngine?.raw == true && !settings.flatVideo
                SettingChoice(
                    title = "Resolution",
                    subtitle = when {
                        settings.videoMotionData -> "Enhanced stabilization records 1080p"
                        graded1080 -> "Video from RAW records 4K only with Flat video"
                        else -> "4K: 3840 × 2160, about 2.5× the storage"
                    },
                    options = listOf(false, true),
                    selected = settings.video4k && !settings.videoMotionData && !graded1080,
                    label = { if (it) "4K" else "1080p" },
                    onSelect = vm::setVideo4k,
                    enabled = !recording && !settings.videoMotionData && !graded1080,
                )
            }
            SettingChoice(
                title = "Video quality",
                subtitle = if (settings.video4k && video4k && !settings.videoMotionData) {
                    "Higher quality uses more storage (4K: 30 / 50 / 80 Mbit/s)"
                } else {
                    "Higher quality uses more storage (1080p: 12 / 22 / 35 Mbit/s)"
                },
                options = VideoQuality.entries,
                selected = settings.videoQuality,
                label = { it.label },
                onSelect = vm::setVideoQuality,
                enabled = !recording,
            )
            SettingChoice(
                title = "Video shape",
                subtitle = if (settings.videoMotionData) {
                    "Enhanced stabilization records 16:9"
                } else {
                    "Other shapes are cut from the middle; held upright they stand upright"
                },
                options = FrameAspect.PANEL_ORDER,
                selected = settings.videoShape,
                label = { it.panelLabel },
                onSelect = vm::setVideoAspect,
                enabled = !recording && !settings.videoMotionData,
            )
            if (video24fps) {
                SettingChoice(
                    title = "Frame rate",
                    subtitle = "24 fps for a cinema look; 30 fps for smoother motion",
                    options = VideoFps.entries,
                    selected = settings.videoFps,
                    label = { it.label },
                    onSelect = vm::setVideoFps,
                    enabled = !recording,
                )
            }
            if (videoTenBit) {
                SettingSwitch(
                    title = "10-bit video",
                    subtitle = "HLG10 capture and 10-bit HEVC for wider dynamic range and smoother gradients",
                    checked = settings.videoTenBit,
                    enabled = !recording,
                    onChange = vm::setVideoTenBit,
                )
            }
            SettingChoice(
                title = "Denoise at high ISO",
                subtitle = "Only when the picture is noisy: the camera's own denoise, colour noise only from RAW",
                options = VideoDenoiseLevel.entries,
                selected = settings.videoDenoise,
                label = { if (it == VideoDenoiseLevel.OFF) "Off" else it.label },
                onSelect = vm::setVideoDenoise,
                enabled = !recording,
            )
            SettingSwitch(
                title = "Flat video for grading",
                subtitle = "No look: Apple Log, to grade on the web video page",
                checked = settings.flatVideo,
                enabled = !recording,
                onChange = vm::setFlatVideo,
            )
            // RAW video has no electronic stabilization of the camera's own (Standard records as Optical there); Enhanced
            // steadies the video afterwards from motion data, on phones with the memory for it. Outside video mode the
            // lens's way of recording isn't known yet, so every choice is listed.
            val rawVideo = videoEngine?.raw
            val hardwareStab = videoPreviewStab && rawVideo != true
            val stabOptions = buildList {
                add(VideoStabilizationMode.OFF)
                add(VideoStabilizationMode.OPTICAL)
                if (hardwareStab) add(VideoStabilizationMode.STANDARD)
                if (DeviceMemory.heavyFeatures) add(VideoStabilizationMode.ENHANCED)
            }
            val stabShown = when {
                settings.videoStabilizationMode in stabOptions -> settings.videoStabilizationMode
                settings.videoStabilizationMode == VideoStabilizationMode.ENHANCED && hardwareStab -> VideoStabilizationMode.STANDARD
                else -> VideoStabilizationMode.OPTICAL
            }
            SettingChoice(
                title = "Video stabilization",
                subtitle = when {
                    stabShown == VideoStabilizationMode.ENHANCED ->
                        "Enhanced: steadied after recording from the gyroscope, 16:9 from the whole 4:3 frame"
                    hardwareStab -> "Standard: optical + electronic; Optical: lens only, no crop"
                    else -> "Optical: the lens's own, no crop; Off: tripod or gimbal"
                },
                options = stabOptions,
                selected = stabShown,
                label = { it.label },
                onSelect = vm::setVideoStabilization,
                enabled = !recording,
            )
            if (stabShown == VideoStabilizationMode.ENHANCED) {
                SettingChoice(
                    title = "Saved files",
                    subtitle = "Stabilized only: the original goes once the steadied video is saved",
                    options = StabilizedFiles.entries,
                    selected = settings.videoSavedFiles,
                    label = { it.label },
                    onSelect = vm::setVideoSavedFiles,
                    indent = true,
                )
                SettingSwitch(
                    title = "Horizon lock",
                    subtitle = "Levels sideways camera tilt using the accelerometer during stabilization",
                    checked = settings.videoHorizonLock,
                    enabled = !recording,
                    onChange = vm::setVideoHorizonLock,
                    indent = true,
                )
            }

            }
            SettingsPage.VIEWFINDER -> {
            SettingsSection("On screen", first = true)
            // Only phones whose profile allows it (PreviewProfile.rawViewfinder).
            if (vm.rawViewfinderAvailable) {
                SettingSwitch(
                    title = "Viewfinder from RAW",
                    subtitle = "Shows the sensor's raw data developed like the photo",
                    checked = settings.rawViewfinder,
                    enabled = !recording,
                    onChange = vm::setRawViewfinder,
                )
            }
            SettingSwitch("Grid", null, settings.showGrid, onChange = vm::setShowGrid)
            SettingSwitch("Level", null, settings.showLevel, onChange = vm::setShowLevel)
            SettingSwitch("Histogram", null, settings.showHistogram, onChange = vm::setShowHistogram)
            SettingsSection("Controls")
            SettingChoice(
                title = "Zoom mode",
                subtitle = if (settings.zoomMode == ZoomMode.ZOOM) {
                    "Pinch across lenses; uses bigger sensor and 50 MP crop in good light, DNG stays full-sensor"
                } else {
                    "Classic discrete lens buttons (UW · W · T), no pinch zoom or crop"
                },
                options = listOf(ZoomMode.ZOOM, ZoomMode.LENS_SWITCH),
                selected = settings.zoomMode,
                label = { if (it == ZoomMode.ZOOM) tr("Zoom") else tr("Lens switch") },
                onSelect = vm::setZoomMode,
            )
            if (settings.zoomMode == ZoomMode.ZOOM) {
                SettingSwitch(
                    title = "Zoom buttons",
                    subtitle = "On-screen + / − zoom column; pinching works either way",
                    checked = settings.showZoomControl,
                    onChange = vm::setShowZoomControl,
                )
            }
            SettingSwitch(
                title = "Track subject after tap",
                subtitle = "Focus follows what you tapped: a face, a person, an animal or a thing",
                checked = settings.trackFocus,
                onChange = vm::setTrackFocus,
            )
            GimbalSetting(settings, vm)
            SettingSwitch(
                title = "QR codes",
                subtitle = "Tap to open a link, join Wi-Fi or copy",
                checked = settings.scanQr,
                onChange = vm::setScanQr,
            )

            SettingSwitch(
                title = "Tripod",
                subtitle = "No dimming or sleep, until you leave the camera",
                checked = tripod,
                onChange = vm::setTripod,
            )
            }
            SettingsPage.SAVING -> {
            SettingsSection("Photo", first = true)
            // One row each; double-tap a slider to reset it.
            if (HeicSupport.available) {
                SettingSwitch(
                    title = "Save as HEIC",
                    subtitle = if (settings.saveHeic) "About half a JPEG's size, 8-bit, no HDR gain map" else "JPEG (jpegli, 16-bit, 4:4:4)",
                    checked = settings.saveHeic,
                    onChange = vm::setSaveHeic,
                )
            }
            val heic = settings.saveHeic && HeicSupport.available
            CompactSlider(
                tr(if (heic) "HEIC quality" else "JPEG quality"), settings.jpegQuality.toFloat(), CameraSettings.MIN_QUALITY.toFloat()..100f, 95f,
                rowHeight = 40.dp, labelWidth = 104.dp, valueWidth = 44.dp,
                format = { it.roundToInt().toString() },
                onChange = { vm.setJpegQuality(it.roundToInt()) },
            )
            SettingSwitch(
                title = "Smaller photos",
                subtitle = tr("%s px long side; off saves full size", CameraSettings.SMALL_LONG_SIDE),
                checked = settings.smallExport,
                onChange = vm::setSmallExport,
            )
            if (maxResMp > 0) {
                SettingSwitch(
                    title = tr("%s MP", maxResMp),
                    subtitle = "Full sensor size: slower, no merging, viewfinder pauses",
                    checked = settings.maxRes,
                    onChange = vm::setMaxRes,
                )
            }
            SettingSwitch(
                title = "HDR gain map",
                subtitle = "Ultra HDR JPEGs with extra highlight range",
                checked = settings.hdrGainMap,
                onChange = vm::setHdrGainMap,
            )
            SettingSwitch(
                title = "Mirror selfies",
                subtitle = "Save selfies mirrored, as the viewfinder shows them. Off: the true image",
                checked = settings.mirrorSelfie,
                onChange = vm::setMirrorSelfie,
            )
            // Over the lock screen neither how much is kept there nor the button that puts it in the phone's gallery.
            val locked by vm.sessionOnlyGallery.collectAsStateWithLifecycle()
            LaunchedEffect(locked) { if (!locked) vm.countPrivate() }
            val (privateFiles, privateBytes) = vm.privateSpace.collectAsStateWithLifecycle().value
            SettingSwitch(
                title = "Only in RawBoy",
                subtitle = if (settings.onlyInApp) {
                    "New photos stay in this app's gallery. Uninstalling RawBoy Camera deletes them, and the phone's backup leaves them out"
                } else {
                    "New photos go to the phone's gallery. On: only this app shows them. Videos always go to the phone's gallery"
                },
                checked = settings.onlyInApp,
                onChange = vm::setOnlyInApp,
            )
            if (privateFiles > 0 && !locked) {
                TextButton(vm::movePrivateToPhotos) {
                    Text(tr("Move all to Photos (%s)", android.text.format.Formatter.formatShortFileSize(LocalContext.current, privateBytes)))
                }
            }
            SettingsSection("RAW")
            SettingSwitch(
                title = "Keep raw (DNG)",
                subtitle = if (settings.onlyInApp) {
                    tr("Kept only in RawBoy")
                } else if (settings.stacked) {
                    tr("Saved to Pictures/%s, stacked with the JPEG", Edition.FOLDER)
                } else if (settings.rawWithJpeg) {
                    tr("Saved to Pictures/%s/RAW (with JPEG)", Edition.FOLDER)
                } else {
                    tr("RAW only, saved to Pictures/%s/RAW", Edition.FOLDER)
                },
                checked = settings.keepDng,
                onChange = vm::setKeepDng,
            )
            if (settings.keepDng) {
                SettingSwitch(
                    title = "Also save JPEG",
                    subtitle = "Save a developed JPEG alongside each DNG",
                    checked = settings.rawWithJpeg,
                    onChange = vm::setRawWithJpeg,
                    indent = true,
                )
                if (settings.rawWithJpeg) {
                    SettingSwitch(
                        title = "Stack RAW + JPEG",
                        subtitle = "One photo in Google Photos: the JPEG with the look in front, the DNG behind it",
                        checked = settings.stackRawJpeg,
                        onChange = vm::setStackRawJpeg,
                        indent = true,
                    )
                }
                SettingChoice(
                    title = "Embedded preview",
                    subtitle = when (settings.rawPreview) {
                        RawPreview.P3000 -> "3000 px processed JPEG (quality 85) inside the DNG"
                        RawPreview.MP12 -> "12 MP processed JPEG (quality 85) inside the DNG"
                        RawPreview.NONE -> "Pure RAW: no embedded preview; skips develop when JPEG is off"
                    },
                    options = RawPreview.entries,
                    selected = settings.rawPreview,
                    label = { it.label },
                    onSelect = vm::setRawPreview,
                    indent = true,
                )
                SettingSwitch(
                    title = "Lossy JPEG XL DNG",
                    subtitle = "Much smaller, visually lossless; saving takes longer",
                    checked = settings.lossyDng,
                    onChange = vm::setLossyDng,
                    indent = true,
                )
                if (settings.lossyDng) {
                    SettingSwitch(
                        title = "Compress while charging",
                        subtitle = "Saves battery: DNGs stay full size until the phone charges",
                        checked = settings.lossyDngWhenCharging,
                        onChange = vm::setLossyDngWhenCharging,
                        indent = true,
                    )
                }
            }
            SettingsSection("Location")
            GeotagSetting(settings, vm, requestLocation)
            }
            SettingsPage.GENERAL -> {
            SettingsSection("Language", first = true)
            SettingChoice(
                title = "Interface language",
                subtitle = null,
                options = AppLanguage.entries,
                selected = settings.language,
                // Each language in its own name, so it can be found whatever the screen says now.
                label = {
                    when (it) {
                        AppLanguage.SYSTEM -> "Phone"
                        AppLanguage.ENGLISH -> "English"
                        AppLanguage.UKRAINIAN -> "Українська"
                    }
                },
                onSelect = vm::setLanguage,
            )
            SettingsSection("Capture")
            ShutterSoundSetting(settings, vm)
            SettingSwitch(
                title = "Stay awake on the charger",
                subtitle = "The camera doesn't sleep while charging",
                checked = settings.noSavingOnCharger,
                onChange = vm::setNoSavingOnCharger,
            )

            SettingSwitch(
                title = "Remember camera & settings",
                subtitle = "Off: each start uses W, Yellow Portrait 400 (B&W is kept), default sliders",
                checked = settings.rememberLast,
                onChange = vm::setRememberLast,
            )

            NonRawLensesSetting(settings, vm)
            SettingsSection("Easy mode")
            SettingSwitch(
                title = "Easy mode",
                subtitle = "Big shutter and only the basics; the other settings wait",
                checked = settings.easy,
                enabled = !recording,
                onChange = vm::setEasy,
            )
            SettingsSection("Street mode")
            SettingSwitch(
                title = "Street mode",
                subtitle = "Instant pocket camera: Colour or B&W, Snap Focus, single-frame ZSL",
                checked = street,
                enabled = !recording,
                onChange = { if (it) vm.setStreet(true) else vm.exitStreetMode() },
            )
            SettingSwitch(
                title = "Power double-press opens Street",
                subtitle = "Double-pressing the power button launches straight into Street mode",
                checked = settings.streetOnPowerLaunch,
                onChange = vm::setStreetOnPowerLaunch,
            )
            SettingChoice(
                title = "Power double-press camera",
                subtitle = "Which camera opens on a power-button double press",
                options = listOf(false, true),
                selected = settings.powerLaunchCamera is PowerLaunchCamera.Last,
                label = { if (it) "Last opened" else "Selected camera" },
                onSelect = { useLast ->
                    vm.setPowerLaunchCamera(if (useLast) PowerLaunchCamera.Last else lastPickedPowerCamera)
                },
            )
            if (settings.powerLaunchCamera is PowerLaunchCamera.Lens) {
                val (backLenses, frontLenses) = powerLaunchLenses
                val cameraOptions = PowerLaunchCamera.optionsFor(backLenses, frontLenses, settings.powerLaunchCamera)
                val multipleFront = cameraOptions.count { it.front } > 1
                SettingChoice(
                    title = "Camera",
                    subtitle = null,
                    options = cameraOptions,
                    selected = settings.powerLaunchCamera,
                    label = { cam ->
                        when {
                            !cam.front -> cam.lens
                            multipleFront -> tr("Selfie %s", cam.lens)
                            else -> "Selfie"
                        }
                    },
                    onSelect = vm::setPowerLaunchCamera,
                    indent = true,
                    scrollable = cameraOptions.size > 5,
                )
            }
            SettingsSection("Opening the camera")
            DefaultCameraChoice(
                MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA,
                title = "Unlocked camera",
                whenSet = "Power button double press opens RawBoy Camera",
                whenNotSet = "Choose RawBoy Camera, then Always",
            )
            DefaultCameraChoice(
                MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA_SECURE,
                title = "Lock screen camera",
                whenSet = "Works on a locked phone",
                whenNotSet = "Choose RawBoy Camera, then Always",
            )
            var confirmReset by remember { mutableStateOf(false) }
            Spacer(Modifier.height(16.dp))
            TextButton(
                onClick = { confirmReset = true },
                contentPadding = PaddingValues(0.dp),
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) { Text(tr("Reset settings to defaults")) }
            if (confirmReset) {
                AlertDialog(
                    onDismissRequest = { confirmReset = false },
                    title = { Text(tr("Reset settings to defaults?")) },
                    text = { Text(tr("Photo, capture, viewfinder and look settings return to their defaults. Learned camera calibration is kept.")) },
                    confirmButton = {
                        TextButton(
                            onClick = {
                                confirmReset = false
                                vm.resetSettings()
                            },
                            colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
                        ) { Text(tr("Reset")) }
                    },
                    dismissButton = {
                        TextButton(onClick = { confirmReset = false }) { Text(tr("Cancel")) }
                    },
                )
            }

            PlatformInfo(vm, shareDeviceReport, shareTuningData)
            }
            SettingsPage.EXPERIMENTAL -> {
            LowRamNotice()
            SettingSwitch(
                title = "Self-timer",
                subtitle = "A timer in the FX panel: 2, 5 or 10 s",
                checked = settings.experimental,
                accent = NoticeWarning,
                onChange = vm::setExperimental,
            )
            // Phones whose profile doesn't allow RAW video yet (PreviewProfile.rawVideo).
            if (vm.rawVideoUntestedOffered) {
                SettingSwitch(
                    title = "Video from RAW",
                    subtitle = "Records video from the sensor's raw frames; not yet tried on this phone",
                    checked = settings.rawVideoUntested,
                    accent = NoticeWarning,
                    enabled = !recording,
                    onChange = vm::setRawVideoUntested,
                )
            }
            if (DeviceMemory.heavyFeatures) {
            SettingSwitch(
                title = "Highlight bracket in burst merge",
                subtitle = "2 frames at −2 EV for +2 EV linear highlight headroom in 16-bit DNG; keeps normal look",
                checked = settings.burstHighlightBracket,
                accent = NoticeWarning,
                onChange = vm::setBurstHighlightBracket,
            )
            if (video4k) {
                SettingSwitch(
                    title = "Softer 4K RAW video at high ISO",
                    subtitle = "Flat 4K from RAW in low light: from the binned sensor, less noise, about 1080p detail",
                    checked = settings.binnedHighIso4k,
                    accent = NoticeWarning,
                    enabled = !recording,
                    onChange = vm::setBinnedHighIso4k,
                )
            }
            // Every lens can save one: the AI estimate needs no depth stream. Sources the active lens lacks aren't listed.
            SettingSwitch(
                title = "Save depth map in DNG",
                subtitle = "For portrait blur in RawBoy Pro",
                checked = settings.saveDepth,
                accent = NoticeWarning,
                onChange = vm::setSaveDepth,
            )
            if (settings.saveDepth) {
                val sources = DepthSource.entries.filter {
                    it == DepthSource.AI || (it == DepthSource.SENSOR && hardwareDepth) || (it == DepthSource.DUAL_PIXEL && dualPixel)
                }
                if (sources.size > 1) {
                    SettingChoice(
                        title = "Depth from",
                        subtitle = "Dual pixel: the sensor's focus pixels; AI: estimated from the photo",
                        options = sources,
                        selected = settings.depthSource.usable(hardwareDepth, dualPixel),
                        label = { it.label },
                        onSelect = vm::setDepthSource,
                        indent = true,
                    )
                }
                // Dual pixel in millimetres: calibrated once against ARCore (the main back lens; ARCore uses no other).
                if (dualPixel && settings.depthSource.usable(hardwareDepth, dualPixel) == DepthSource.DUAL_PIXEL) {
                    val context = LocalContext.current
                    val calibrated = remember(settings) { vm.dualPixelCalibrated() }
                    Column(Modifier.padding(start = 16.dp)) {
                        TextButton(
                            onClick = { context.startActivity(Intent(context, DepthCalibrationActivity::class.java)) },
                            contentPadding = PaddingValues(0.dp),
                        ) { Text(tr(if (calibrated) "Calibrate dual-pixel distances again" else "Calibrate dual-pixel distances")) }
                        Text(
                            tr(
                                if (calibrated) "Calibrated: this lens saves distances in millimetres"
                                else "Once, with ARCore and a moving phone; then the main lens saves distances in millimetres",
                            ),
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                SettingSwitch(
                    title = "Generate portrait in camera",
                    subtitle = "Blur the background of saved JPEGs with the depth map",
                    checked = settings.depthPortrait,
                    accent = NoticeWarning,
                    onChange = vm::setDepthPortrait,
                    indent = true,
                )
            }
            }
            }
            SettingsPage.HELP -> CameraHelpTopics(scroll, onBack = { page = null })
            SettingsPage.ABOUT -> SettingsAbout()
        }
    }
}

/**
 * The pages of the full camera's Settings (design page 16): a short root list, each topic on a page of its own.
 * [summary] is the line under the title on the root list.
 */
private enum class SettingsPage(val title: String, val summary: String?) {
    PHOTO("Photo", "Look strength, grain, light leaks, frames, merging"),
    VIDEO("Video", "Quality, frame rate, stabilization"),
    VIEWFINDER("Viewfinder", "Grid, level, histogram, zoom"),
    SAVING("Saving", "JPEG, HEIC, RAW, geotag"),
    GENERAL("General", "Language, shutter sound, Easy and Street modes, opening the camera"),
    EXPERIMENTAL("Experimental", "Timer, long exposure, 4K, depth, motion data"),
    HELP("Help", null),
    ABOUT("About", null),
}

/** The root list of Settings: the topics, then Help and About apart from them. */
@Composable
private fun SettingsRoot(onOpen: (SettingsPage) -> Unit) {
    Spacer(Modifier.height(8.dp))
    for (page in SettingsPage.entries) {
        if (page == SettingsPage.HELP) {
            HorizontalDivider(Modifier.padding(vertical = 8.dp))
        }
        SettingsLinkRow(tr(page.title), page.summary?.let { tr(it) }) { onOpen(page) }
    }
}

/** A row that opens a page: title, an optional line under it and a chevron. */
@Composable
private fun SettingsLinkRow(title: String, subtitle: String?, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .clickable(role = Role.Button, onClick = onClick)
            .padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f).padding(end = 12.dp)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (subtitle != null) {
                Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Icon(
            Icons.AutoMirrored.Filled.KeyboardArrowRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** A Settings page's title with the way back to the root list. */
@Composable
private fun SettingsPageHeader(title: String, onBack: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 8.dp)) {
        IconButton(onClick = onBack, modifier = Modifier.padding(end = 4.dp)) {
            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = tr("Back"))
        }
        Text(title, style = MaterialTheme.typography.titleMedium)
    }
}

/** About: the version, the credits, the licences and Ko-fi (the last of the short list in Street and Easy modes). */
@Composable
private fun SettingsAbout() {
    val context = LocalContext.current
    val version = remember { runCatching { context.packageManager.getPackageInfo(context.packageName, 0).versionName }.getOrNull() }
    Spacer(Modifier.height(16.dp))
    if (version != null) {
        Text(tr("Version %s", version), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(8.dp))
    }
    for (line in Edition.credits) {
        Text(line, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        Spacer(Modifier.height(4.dp))
    }
    var showLicences by remember { mutableStateOf(false) }
    TextButton(onClick = { showLicences = true }, contentPadding = PaddingValues(0.dp)) { Text(tr("Open-source licences")) }
    if (showLicences) LicensesDialog(onDismiss = { showLicences = false })
    // A plain link: the browser opens it, nothing from Ko-fi is loaded into the app.
    val uriHandler = LocalUriHandler.current
    TextButton(onClick = { uriHandler.openUri(KOFI_URL) }, contentPadding = PaddingValues(0.dp)) { Text(tr("Support me on Ko-fi")) }
}

private const val KOFI_URL = "https://ko-fi.com/U7U011XOE"

/** Where the law requires the click, Android plays it anyway: shown on and locked. */
@Composable
private fun ShutterSoundSetting(settings: CameraSettings, vm: CameraViewModel) {
    SettingSwitch(
        title = "Shutter sound",
        subtitle = if (vm.shutterSoundRequired) "Required by law in this region" else null,
        checked = settings.shutterSound || vm.shutterSoundRequired,
        enabled = !vm.shutterSoundRequired,
        onChange = vm::setShutterSound,
    )
}

/** Exposure's ruler while the gimbal's slider moves it, and a moment after. */
@Composable
private fun GimbalExposureRuler(vm: CameraViewModel, video: Boolean, modifier: Modifier) {
    val gliding by vm.glidingExposure.collectAsStateWithLifecycle()
    var shown by remember { mutableStateOf(false) }
    LaunchedEffect(gliding) {
        if (!gliding && shown) delay(RULER_LINGER_MS)
        shown = gliding
    }
    AnimatedVisibility(shown, modifier, enter = fadeIn(tween(120)), exit = fadeOut(tween(250))) {
        val settings by vm.settings.collectAsStateWithLifecycle()
        val end = EXPOSURE_SLIDER_RANGE.endInclusive.toInt()
        val position = settings.exposureEv * EXPOSURE_THIRDS
        SwipeRuler(SwipeValue(index = position.roundToInt().coerceIn(-end, end), range = -end..end, position = position, video = video))
    }
}

/** Turning it on asks for Bluetooth access first ("Nearby devices"; before Android 12 it is location access). */
@Composable
private fun GimbalSetting(settings: CameraSettings, vm: CameraViewModel) {
    val status by vm.gimbal.status.collectAsStateWithLifecycle()
    val known by vm.gimbal.known.collectAsStateWithLifecycle()
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { vm.setGimbal(true) }
    SettingSwitch(
        title = "Osmo Mobile gimbal",
        subtitle = when {
            !settings.gimbal -> "Its buttons work the camera, and it follows a tracked subject"
            status == Gimbal.Status.CONNECTED -> "Connected"
            else -> "Searching… Switch the gimbal on and close DJI Mimo"
        },
        checked = settings.gimbal,
        onChange = { on -> if (on && !vm.gimbal.hasPermission()) ask.launch(Gimbal.PERMISSIONS.toTypedArray()) else vm.setGimbal(on) },
    )
    val name = known
    if (settings.gimbal && name != null) {
        TextButton(onClick = vm.gimbal::forget, contentPadding = PaddingValues(0.dp)) { Text(tr("Forget %s", name)) }
    }
}

/** Turning it on asks for location access first. */
@Composable
private fun GeotagSetting(settings: CameraSettings, vm: CameraViewModel, requestLocation: () -> Unit) {
    SettingSwitch(
        title = "Geotag",
        subtitle = "GPS position in the JPEG and DNG",
        checked = settings.geotag,
        onChange = { on -> if (on && !vm.hasLocationPermission) requestLocation() else vm.setGeotag(on) },
    )
}

/**
 * Settings › Collect tuning data ([app.rawboy.camera.report.TuningData]): start or stop collecting the next shots'
 * viewfinder and photo copies, share them as one file with the device report, or delete them.
 */
@Composable
private fun TuningDataControls(vm: CameraViewModel, shareTuningData: () -> Unit) {
    val tuning by vm.tuning.collectAsState()
    if (tuning.remaining > 0) {
        Text(
            tr("Collecting tuning data: %s more. ", tuning.remaining) +
                tr("Take photos as usual: indoors and outdoors, with each lens and the selfie camera"),
            style = MaterialTheme.typography.bodySmall,
        )
        TextButton(onClick = vm::stopTuning, contentPadding = PaddingValues(0.dp)) { Text(tr("Stop collecting")) }
    } else {
        TextButton(onClick = vm::startTuning, contentPadding = PaddingValues(0.dp)) { Text(tr("Collect tuning data")) }
        Text(
            tr(
                "Keeps a small copy of the viewfinder and of the photo for the next %s shots, with the camera's log, so the camera can be tuned to this phone without having it. Nothing leaves the phone until you share it",
                app.rawboy.camera.report.TuningData.SHOTS,
            ),
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
    if (tuning.shots > 0) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(onClick = shareTuningData, contentPadding = PaddingValues(0.dp)) { Text(tr("Share tuning data (%s)", tuning.shots)) }
            Spacer(Modifier.width(16.dp))
            TextButton(
                onClick = vm::clearTuning,
                contentPadding = PaddingValues(0.dp),
                colors = ButtonDefaults.textButtonColors(contentColor = MaterialTheme.colorScheme.error),
            ) { Text(tr("Delete")) }
        }
    }
}

/**
 * Which platform profile the camera runs with (layers, or the neutral profile on a phone nobody has tested), what
 * was detected, the device report for tuning a profile, and in a debug build the chip to take the phone for from the
 * next start.
 */
@Composable
private fun PlatformInfo(vm: CameraViewModel, shareDeviceReport: () -> Unit, shareTuningData: () -> Unit) {
    val resolved = vm.resolvedPlatform
    val layers = resolved.profile.layers.drop(1)
    val profile = if (layers.isEmpty()) tr("neutral (this phone hasn't been tested)") else layers.joinToString(" + ") { PlatformRegistry.title(it) }
    val phone = resolved.phone
    val chip = phone.chip.title + phone.socModel.takeIf { it.isNotEmpty() }?.let { " ($it)" }.orEmpty()
    Spacer(Modifier.height(16.dp))
    Text(
        tr("Phone profile: %s", profile) + if (resolved.chosenChip != null) tr(" (chosen by hand)") else "",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    Text(
        tr("Detected: %s chip, %s %s", chip, phone.manufacturer, phone.model),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    TextButton(onClick = shareDeviceReport, contentPadding = PaddingValues(0.dp)) { Text(tr("Share device report")) }
    Text(
        tr("A text file about this phone's cameras, GPU and video encoders, for tuning the camera to it. It goes only where you send it"),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    TuningDataControls(vm, shareTuningData)
    val debuggable = (LocalContext.current.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
    if (debuggable) {
        val chosen by vm.chosenChip.collectAsState()
        SettingChoice(
            title = "Take the phone for (debug)",
            subtitle = "From the next start of the app. Calibration learned under another profile is kept apart",
            options = vm.platformChoices,
            selected = chosen,
            label = { it?.shortTitle ?: "Auto" },
            onSelect = vm::choosePlatform,
        )
    }
}

@Composable
private fun FramesSettingsContent(settings: CameraSettings, vm: CameraViewModel, onBack: () -> Unit) {
    Column(
        Modifier
            .verticalScroll(rememberScrollState())
            .navigationBarsPadding()
            .padding(horizontal = 24.dp)
            .padding(bottom = 32.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(bottom = 8.dp)) {
            IconButton(onClick = onBack, modifier = Modifier.padding(end = 4.dp)) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = tr("Back"))
            }
            Text(tr("Frames"), style = MaterialTheme.typography.titleMedium)
        }
        SettingChoice(
            title = "Frame",
            subtitle = "Choose either a film frame or a date stamp",
            options = listOf(PhotoFrame.NONE, PhotoFrame.DATE_STAMP, PhotoFrame.PENTAX_645, PhotoFrame.CONTAX_645),
            selected = settings.photoFrame,
            label = { it.label },
            onSelect = vm::setPhotoFrame,
        )
        if (settings.photoFrame == PhotoFrame.DATE_STAMP) {
            SettingChoice(
                title = "Style",
                subtitle = null,
                options = DateStampStyle.entries,
                selected = settings.dateStampStyle,
                label = { it.label },
                onSelect = vm::setDateStampStyle,
                indent = true,
            )
            SettingChoice(
                title = "Date format",
                subtitle = null,
                options = listOf(DateStampFormat.DMY, DateStampFormat.YMD, DateStampFormat.MDY),
                selected = settings.dateStampFormat.takeIf { it != DateStampFormat.MMM_YY } ?: DateStampFormat.DMY,
                label = { it.label },
                onSelect = vm::setDateStampFormat,
                indent = true,
            )
        }
        if (settings.photoFrame == PhotoFrame.PENTAX_645 || settings.photoFrame == PhotoFrame.CONTAX_645) {
            SettingChoice(
                title = "Color",
                subtitle = null,
                options = FilmFrameColor.entries,
                selected = settings.frameColor,
                label = { it.label },
                onSelect = vm::setFrameColor,
                indent = true,
            )
            SettingSwitch(
                title = "Auto colour",
                subtitle = "Pick the imprint colour from each photo's main colour; Color above is used when the picture has no clear colour",
                checked = settings.frameColorAuto,
                onChange = vm::setFrameColorAuto,
            )
            if (settings.frameColorAuto) {
                SettingChoice(
                    title = "Auto colour is",
                    subtitle = null,
                    options = listOf(false, true),
                    selected = settings.frameColorMatch,
                    label = { if (it) "Matching" else "Complementary" },
                    onSelect = vm::setFrameColorMatch,
                    indent = true,
                )
            }
            SettingSwitch(
                title = "Flip info upside down",
                subtitle = "Rotate shoot info 180° like on real film",
                checked = settings.pentax645Flip,
                onChange = vm::setPentax645Flip,
            )
            if (Pentax645Field.DATE in settings.pentax645Fields) {
                SettingChoice(
                    title = "Date format",
                    subtitle = null,
                    options = DateStampFormat.entries,
                    selected = settings.dateStampFormat,
                    label = { it.label },
                    onSelect = vm::setDateStampFormat,
                    indent = true,
                )
            }
            if (Pentax645Field.TIME in settings.pentax645Fields) {
                SettingChoice(
                    title = "Time format",
                    subtitle = null,
                    options = TimeStampFormat.entries,
                    selected = settings.timeStampFormat,
                    label = { it.label },
                    onSelect = vm::setTimeStampFormat,
                    indent = true,
                )
            }
            SettingsSection("Shoot info (drag ≡ to reorder)")
            val currentOrder by rememberUpdatedState(settings.pentax645Order)
            var draggingField by remember { mutableStateOf<Pentax645Field?>(null) }
            var dragOffsetY by remember { mutableStateOf(0f) }
            var rowHeightPx by remember { mutableStateOf(0f) }
            for (field in settings.pentax645Order) {
                key(field) {
                    val isDragging = draggingField == field
                    val checked = field in settings.pentax645Fields
                    Row(
                        Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp)
                            .zIndex(if (isDragging) 1f else 0f)
                            .graphicsLayer {
                                translationY = if (isDragging) dragOffsetY else 0f
                            }
                            .onSizeChanged {
                                if (it.height > 0) rowHeightPx = it.height.toFloat()
                            }
                            .toggleable(
                                value = checked,
                                role = Role.Switch,
                                onValueChange = { vm.togglePentax645Field(field) },
                            )
                            .padding(vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier
                                .size(40.dp)
                                .pointerInput(field) {
                                    detectDragGestures(
                                        onDragStart = {
                                            draggingField = field
                                            dragOffsetY = 0f
                                        },
                                        onDragEnd = {
                                            draggingField = null
                                            dragOffsetY = 0f
                                        },
                                        onDragCancel = {
                                            draggingField = null
                                            dragOffsetY = 0f
                                        },
                                        onDrag = { change, dragAmount ->
                                            change.consume()
                                            dragOffsetY += dragAmount.y
                                            val step = rowHeightPx.takeIf { it > 0f } ?: return@detectDragGestures
                                            val idx = currentOrder.indexOf(field)
                                            if (idx >= 0) {
                                                val target = (idx + (dragOffsetY / step).roundToInt())
                                                    .coerceIn(0, currentOrder.lastIndex)
                                                if (target != idx) {
                                                    vm.movePentax645Field(idx, target)
                                                    dragOffsetY -= (target - idx) * step
                                                }
                                            }
                                        },
                                    )
                                },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                "≡",
                                style = MaterialTheme.typography.titleMedium,
                                color = if (isDragging) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Spacer(Modifier.width(4.dp))
                        Text(
                            tr(field.label),
                            style = MaterialTheme.typography.bodyMedium,
                            modifier = Modifier.weight(1f),
                        )
                        Spacer(Modifier.width(12.dp))
                        Switch(
                            checked = checked,
                            onCheckedChange = null,
                        )
                    }
                }
            }
        }
    }
}

/** A group heading in Settings: amber, small, with room above to separate it from the group before. */
@Composable
private fun SettingsSection(title: String, first: Boolean = false) {
    Text(
        tr(title),
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.padding(top = if (first) 12.dp else 24.dp, bottom = 4.dp),
    )
}

/** A row with a title, an optional one-line hint and a segmented choice under them. */
@Composable
private fun <T> SettingChoice(
    title: String,
    subtitle: String?,
    options: List<T>,
    selected: T,
    label: (T) -> String,
    onSelect: (T) -> Unit,
    indent: Boolean = false,
    enabled: Boolean = true,
    scrollable: Boolean = false,
) {
    Column(Modifier.padding(start = if (indent) 16.dp else 0.dp, top = 8.dp, bottom = 8.dp)) {
        Text(tr(title), style = MaterialTheme.typography.bodyMedium)
        if (subtitle != null) {
            Text(tr(subtitle), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        val rowModifier = Modifier
            .padding(top = 8.dp)
            .fillMaxWidth()
            .alpha(if (enabled) 1f else 0.38f)
            .clip(RoundedCornerShape(8.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerHighest)
            .let { if (scrollable) it.horizontalScroll(rememberScrollState()) else it }
        Row(rowModifier) {
            for (o in options) {
                val on = o == selected
                val itemModifier = if (scrollable) {
                    Modifier.widthIn(min = 52.dp)
                } else {
                    Modifier.weight(1f)
                }
                Box(
                    itemModifier
                        .heightIn(min = 40.dp)
                        .padding(2.dp)
                        .clip(RoundedCornerShape(6.dp))
                        .background(if (on) MaterialTheme.colorScheme.primary else Color.Transparent)
                        .clickable(enabled = enabled) { onSelect(o) }
                        .padding(horizontal = if (scrollable) 12.dp else 0.dp)
                        .semantics { stateDescription = if (on) tr("Selected") else tr("Not selected") },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        tr(label(o)),
                        style = MaterialTheme.typography.labelLarge,
                        color = if (on) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface,
                        maxLines = 1,
                    )
                }
            }
        }
    }
}

/** Keep the DNG next to the JPEG (the same setting as in Settings): "RAW" white when on, dimmed and struck through when off. */
@Composable
private fun RawButton(keep: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = Modifier.semantics { stateDescription = if (keep) tr("On") else tr("Off") }) {
        Text(
            "RAW",
            style = MaterialTheme.typography.labelSmall.copy(
                fontWeight = FontWeight.Bold,
                textDecoration = if (keep) null else TextDecoration.LineThrough,
            ),
            color = if (keep) Color.White else LocalContentColor.current.copy(alpha = 0.6f),
            modifier = Modifier.semantics { contentDescription = tr("Keep RAW (DNG)") },
        )
    }
}

/**
 * The photo's shape (Full, 1:1, 4:5, 3:2, 16:9...): its name in Easy mode's bar, bright when it crops; a tap opens the list. The
 * viewfinder shades what the shape crops off.
 */
@Composable
private fun AspectButton(aspect: FrameAspect, uprightAspect: Float, onSelect: (FrameAspect) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val active = aspect != FrameAspect.FULL
    val tint = if (active) Color.White else LocalContentColor.current.copy(alpha = 0.6f)
    Box {
        TextButton(
            onClick = { open = true },
            contentPadding = PaddingValues(horizontal = 6.dp),
            modifier = Modifier
                .heightIn(min = 48.dp)
                .semantics { stateDescription = aspectLabel(aspect, uprightAspect) },
        ) {
            Text(
                aspectLabel(aspect, uprightAspect),
                style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
                color = tint,
                modifier = Modifier.semantics { contentDescription = tr("Photo shape") },
            )
        }
        DropdownMenu(expanded = open, onDismissRequest = { open = false }) {
            FrameAspect.entries.forEach { a ->
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(aspectLabel(a, uprightAspect), fontWeight = if (a == aspect) FontWeight.SemiBold else FontWeight.Normal)
                            Text(
                                tr(aspectNote(a)),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    },
                    trailingIcon = if (a == aspect) ({ Icon(Icons.Filled.Check, contentDescription = tr("Selected")) }) else null,
                    onClick = {
                        open = false
                        onSelect(a)
                    },
                )
            }
        }
    }
}

/** The button's and menu's name for [aspect]; Full shows the sensor's own shape when it is a common one. */
private fun aspectLabel(aspect: FrameAspect, uprightAspect: Float): String {
    if (aspect != FrameAspect.FULL) return aspect.label
    val long = if (uprightAspect >= 1f) uprightAspect else 1f / uprightAspect
    return when {
        kotlin.math.abs(long - 4f / 3f) < 0.02f -> tr("Full %s", "4:3")
        kotlin.math.abs(long - 3f / 2f) < 0.02f -> tr("Full %s", "3:2")
        kotlin.math.abs(long - 16f / 9f) < 0.03f -> tr("Full %s", "16:9")
        else -> tr("Full")
    }
}

/** What each shape is for, under its name in the menu. */
private fun aspectNote(aspect: FrameAspect): String = when (aspect) {
    FrameAspect.FULL -> "The whole sensor, no crop"
    FrameAspect.SQUARE -> "Square, as 6×6 film"
    FrameAspect.FOUR_FIVE -> "Tall posts; 4×5 large format"
    FrameAspect.THREE_TWO -> "35 mm film"
    FrameAspect.SIXTEEN_NINE -> "Wide screens and stories"
    FrameAspect.CINEMA -> "Cinema widescreen"
    FrameAspect.XPAN -> "Panoramic, as 65:24 film"
}

/** Enable or disable photo frames (restoring the last chosen frame, or Pentax 645 by default). */
@Composable
private fun FrameButton(frame: PhotoFrame, onClick: () -> Unit) {
    val active = frame != PhotoFrame.NONE
    val tint = if (active) Color.White else LocalContentColor.current.copy(alpha = 0.6f)
    IconButton(
        onClick = onClick,
        modifier = Modifier.semantics { stateDescription = if (active) tr(frame.label) else tr("Off") },
    ) {
        Icon(FrameIcon, contentDescription = tr("Frames"), tint = tint)
    }
}

/**
 * Merge [frameCount] frames (the next shot's 4 or 8), cycling On -> Auto -> Off (the same setting as in Settings).
 * White while it will merge the next shot (On, or Auto in low light; never with the flash or at full sensor
 * resolution), gray otherwise; Auto carries a small "A".
 */
@Composable
private fun BurstButton(mode: BurstMode, frameCount: Int, lowLight: Boolean, hiRes: Boolean, flash: Boolean, onClick: () -> Unit) {
    val active = !hiRes && !flash && mode.merges(lowLight)
    val state = when {
        hiRes -> tr("Inactive (full sensor resolution)")
        flash -> tr("Inactive (flash)")
        mode == BurstMode.ON -> tr("On")
        mode == BurstMode.AUTO -> if (active) tr("Auto, merging (low light)") else tr("Auto, not merging (enough light)")
        else -> tr("Off")
    }
    val tint = if (active) Color.White else LocalContentColor.current.copy(alpha = 0.6f)
    IconButton(onClick = onClick, modifier = Modifier.semantics { stateDescription = state }) {
        Box {
            Icon(BurstIcon, contentDescription = tr("Merge %s frames", frameCount), tint = tint)
            if (mode == BurstMode.AUTO) {
                Text(
                    "A",
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 9.sp, lineHeight = 9.sp, fontWeight = FontWeight.Bold),
                    color = tint,
                    modifier = Modifier.align(Alignment.BottomEnd).offset(x = 5.dp, y = 2.dp),
                )
            }
        }
    }
}

/**
 * LONG mode's preset and length, beside the stock's name ("Water · 5s", as the iPhone's capsule): a tap opens
 * [LongExposurePanel]. Dimmed while the lens is at full sensor resolution, where long exposures don't run.
 */
@Composable
private fun LongExposurePill(stack: LongExposureStack, seconds: Int, open: Boolean, inactive: Boolean, onClick: () -> Unit) {
    val tint = Color.White.copy(alpha = if (inactive) 0.5f else 0.85f)
    Row(
        Modifier
            .heightIn(min = 36.dp)
            .clip(RoundedCornerShape(18.dp))
            .background(if (open) ActiveCapsule else PlateFill)
            .clickable(role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = tr("Long exposure")
                stateDescription = if (inactive) {
                    tr("%s seconds, inactive (full sensor resolution)", seconds)
                } else {
                    tr("%s seconds, %s", seconds, tr(stack.label))
                }
            }
            .padding(start = 10.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(HourglassIcon, contentDescription = null, tint = tint, modifier = Modifier.size(16.dp))
        Spacer(Modifier.width(6.dp))
        Text(
            tr(stack.label) + " · " + tr("%ss", seconds),
            style = MaterialTheme.typography.labelLarge.copy(fontWeight = FontWeight.SemiBold),
            color = tint,
            maxLines = 1,
        )
    }
}


/**
 * The double exposure's chip (port of iOS `DoubleExposureChip`): beside the lens row in portrait (bottom-end of the
 * viewfinder) and in landscape's chip row after FX. Off it is a quiet icon; on it is amber with the blend ("Mix",
 * "Lighten", "Screen", or "Darken"), and "1/2" once the first shot is held. A tap switches it on (the last blend) or
 * off; a press-and-hold gives haptic feedback and opens a menu to pick a blend (with subtitles) or turn it off.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun DoubleExposureChip(
    on: Boolean,
    blend: DoubleExposureBlend,
    held: Boolean,
    enabled: Boolean,
    compact: Boolean,
    onToggle: () -> Unit,
    onSelect: (DoubleExposureBlend?) -> Unit,
) {
    var menuOpen by remember { mutableStateOf(false) }
    val haptics = LocalHapticFeedback.current
    val view = LocalView.current
    val accent = MaterialTheme.colorScheme.primary
    val text = if (on) (if (held) "1/2" else tr(blend.label)) else null
    val fg = if (on) accent else Color.White.copy(alpha = 0.7f)
    val bg = if (compact) PlateFill.copy(alpha = 0.9f) else CameraSurface
    val spokenValue = when {
        !on -> tr("Off")
        held -> tr("%s, first shot taken", tr(blend.label))
        else -> tr(blend.label)
    }
    Box(Modifier.alpha(if (enabled) 1f else 0.4f)) {
        Row(
            modifier = Modifier
                .defaultMinSize(minWidth = if (compact) 36.dp else 44.dp, minHeight = if (compact) 36.dp else 44.dp)
                .clip(RoundedCornerShape(if (compact) 18.dp else 22.dp))
                .background(bg)
                .combinedClickable(
                    enabled = enabled,
                    role = Role.Button,
                    onClickLabel = tr("Double exposure"),
                    onLongClickLabel = tr("Hold for more choices"),
                    onClick = {
                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        onToggle()
                    },
                    onLongClick = {
                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                        menuOpen = true
                    },
                )
                .semantics {
                    contentDescription = tr("Double exposure")
                    stateDescription = spokenValue
                    selected = on
                }
                .padding(horizontal = if (compact) 10.dp else 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
        ) {
            Icon(
                LayersIcon,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(if (compact) 14.dp else 16.dp),
            )
            if (text != null) {
                Text(
                    text,
                    style = (if (compact) MaterialTheme.typography.labelMedium else MaterialTheme.typography.labelLarge).copy(
                        fontWeight = FontWeight.SemiBold,
                        fontFeatureSettings = "tnum",
                    ),
                    color = fg,
                    maxLines = 1,
                )
            }
        }
        DropdownMenu(
            expanded = menuOpen,
            onDismissRequest = { menuOpen = false },
        ) {
            for (b in DoubleExposureBlend.entries) {
                val active = on && b == blend
                DropdownMenuItem(
                    text = {
                        Column {
                            Text(
                                tr(b.label),
                                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                            )
                            Text(
                                tr(b.subtitle),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    },
                    trailingIcon = if (active) {
                        { Icon(Icons.Filled.Check, contentDescription = null, tint = accent) }
                    } else null,
                    onClick = {
                        menuOpen = false
                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        onSelect(b)
                    },
                )
            }
            if (on) {
                HorizontalDivider()
                DropdownMenuItem(
                    text = { Text(tr("Turn off"), color = MaterialTheme.colorScheme.error) },
                    onClick = {
                        menuOpen = false
                        view.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK)
                        onSelect(null)
                    },
                )
            }
        }
    }
}

/**
 * Beside the stock's name once the double exposure's first shot is held: "Mix · 1/2" (what the chip's blend is) and a ✕
 * that lets the shot go, so the next press takes a new first shot. Port of iOS `DoubleExposurePill`.
 */
@Composable
private fun DoubleExposurePill(blend: DoubleExposureBlend, onDiscard: () -> Unit) {
    val accent = MaterialTheme.colorScheme.primary
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier
                .heightIn(min = 36.dp)
                .clip(RoundedCornerShape(18.dp))
                .background(PlateFill)
                .clearAndSetSemantics {
                    contentDescription = tr("Double exposure")
                    stateDescription = tr("%s, first shot taken", tr(blend.label))
                }
                .padding(start = 10.dp, end = 12.dp, top = 6.dp, bottom = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(LayersIcon, contentDescription = null, tint = accent, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(
                tr(blend.label) + " · 1/2",
                style = MaterialTheme.typography.labelLarge.copy(
                    fontWeight = FontWeight.SemiBold,
                    fontFeatureSettings = "tnum",
                ),
                color = accent,
                maxLines = 1,
            )
        }
        Box(
            Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(18.dp))
                .background(PlateFill)
                .clickable(role = Role.Button, onClick = onDiscard)
                .semantics { contentDescription = tr("Discard the first shot") },
            contentAlignment = Alignment.Center,
        ) {
            Icon(CloseIcon, contentDescription = null, tint = Color.White.copy(alpha = 0.85f), modifier = Modifier.size(18.dp))
        }
    }
}

/** The panels' dark surface over the picture, with one line along its top. */
private fun Modifier.panelSurface(): Modifier = background(PanelSurface).drawBehind {
    drawRect(PanelLine, size = Size(size.width, 1.dp.toPx()))
}

/** The panels' "Done", in a 48 dp target. */
@Composable
private fun PanelDone(onClose: () -> Unit) {
    Box(
        Modifier
            .heightIn(min = 48.dp)
            .clip(RoundedCornerShape(8.dp))
            .clickable(role = Role.Button, onClick = onClose)
            .padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            tr("Done"),
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold),
            color = Color.White.copy(alpha = 0.85f),
        )
    }
}

/** A choice chip of the stock tray, LONG and FX: white while selected, dimmed while [enabled] is false, 48 dp to the finger. */
@Composable
private fun PanelChip(label: String, selected: Boolean, onClick: () -> Unit, enabled: Boolean = true) {
    Box(
        Modifier
            .heightIn(min = 48.dp)
            .alpha(if (enabled) 1f else 0.4f)
            .clickable(interactionSource = null, indication = null, enabled = enabled, role = Role.Button, onClick = onClick)
            .semantics { this.selected = selected },
        contentAlignment = Alignment.Center,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.labelMedium.copy(fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal),
            color = if (selected) OnSelected else PanelText,
            maxLines = 1,
            modifier = Modifier
                .clip(RoundedCornerShape(8.dp))
                .background(if (selected) SelectedFill else PanelChipFill)
                .border(1.dp, if (selected) SelectedFill else PanelLine, RoundedCornerShape(8.dp))
                .padding(horizontal = 12.dp, vertical = 8.dp),
        )
    }
}

/**
 * The LONG and FX panels' surface over the bottom of the picture, as the stock tray's, with a title and Done. What doesn't
 * fit (the phone held sideways) scrolls under them.
 */
@Composable
private fun BottomPanel(title: String, onClose: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier
            .fillMaxWidth()
            .panelSurface()
            // Taps on the panel don't fall through to the viewfinder's focus.
            .clickable(interactionSource = remember { MutableInteractionSource() }, indication = null) {}
            .padding(horizontal = 12.dp, vertical = 4.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                title,
                style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold),
                modifier = Modifier.weight(1f),
            )
            PanelDone(onClose)
        }
        Column(Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()), content = content)
    }
}

/** A row of [PanelChip]s after its [label]; the chips scroll sideways where they don't fit. */
@Composable
private fun PanelChipRow(label: String? = null, enabled: Boolean = true, chips: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        if (label != null) {
            Text(
                label,
                style = MaterialTheme.typography.labelMedium,
                color = Color.White.copy(alpha = if (enabled) 0.6f else 0.3f),
                modifier = Modifier.width(PANEL_LABEL_WIDTH).padding(end = 8.dp),
            )
        }
        Row(
            Modifier.weight(1f).horizontalScroll(rememberScrollState()),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
            content = chips,
        )
    }
}

/**
 * LONG mode's presets and lengths (the iPhone's preset and duration rows, together): Water, Trails, Remove people,
 * Night (the last two only with 6 GB or more), each bringing its own length, then 5 to 60 s.
 */
@Composable
private fun LongExposurePanel(
    stack: LongExposureStack,
    seconds: Int,
    inactive: Boolean,
    onStack: (LongExposureStack) -> Unit,
    onSeconds: (Int) -> Unit,
    onClose: () -> Unit,
) {
    // Remove people and Night need ~170 MB more: phones under 6 GB get Water and Trails.
    val stacks = LongExposureStack.entries.filter { !it.heavy || DeviceMemory.heavyFeatures }
    BottomPanel(tr("Long exposure"), onClose) {
        PanelChipRow {
            for (s in stacks) PanelChip(tr(s.label), s == stack, onClick = { onStack(s) })
        }
        PanelChipRow {
            for (t in CameraSettings.LONG_EXPOSURES) PanelChip(tr("%ss", t), t == seconds, onClick = { onSeconds(t) })
        }
        Text(
            when {
                inactive -> tr("Not at full sensor resolution: pick another lens or size")
                stack == LongExposureStack.WATER -> tr("The mean of the frames: smooth water and clouds, like an ND filter")
                stack == LongExposureStack.TRAILS -> tr("The brightest of the frames: light and star trails; use a tripod")
                stack == LongExposureStack.REMOVE_PEOPLE -> tr("What most frames agree on: people and cars passing through drop out")
                else -> tr("What most frames agree on, with long frames: a night scene without planes or headlights")
            },
            style = MaterialTheme.typography.bodySmall,
            color = Color.White.copy(alpha = 0.72f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * FX by the shutter (as the iPhone's): opens [EffectsPanel]. White dots under the letters for extreme halation,
 * the light leak, the frame and portrait blur (left to right), each only while it is on.
 */
@Composable
private fun FxButton(halation: Boolean, leak: Boolean, frame: Boolean, portrait: Boolean, open: Boolean, onClick: () -> Unit) {
    Box(
        Modifier
            .size(48.dp)
            .clip(RoundedCornerShape(10.dp))
            .clickable(role = Role.Button, onClick = onClick)
            .semantics {
                contentDescription = tr("Effects")
                stateDescription = listOfNotNull(
                    if (halation) tr("Extreme halation") else null,
                    if (leak) tr("Light leak") else null,
                    if (frame) tr("Frames") else null,
                    if (portrait) tr("Portrait blur") else null,
                ).joinToString(", ").ifEmpty { tr("Off") }
            },
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier
                .size(36.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(if (open) ActiveCapsule else PlateFill),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            Text("FX", style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
            Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                for (on in listOf(halation, leak, frame, portrait)) {
                    Box(Modifier.size(4.dp).clip(CircleShape).background(if (on) Color.White else Color.Transparent))
                }
            }
        }
    }
}

/**
 * The FX panel (the iPhone's): portrait blur, extreme halation, the random light leak and how often it comes,
 * sprocket holes on the short sides too, and the frame (tapping the selected one turns frames off); then the photo's
 * shape and, with [timer] (experimental), the self-timer. The same settings as in Settings.
 */
@Composable
private fun EffectsPanel(settings: CameraSettings, vm: CameraViewModel, uprightAspect: Float, timer: Boolean, onClose: () -> Unit) {
    val leak = settings.randomLightLeak
    BottomPanel(tr("Effects"), onClose) {
        // The depth map behind it needs hundreds of MB: hidden under 6 GB (DeviceMemory).
        if (DeviceMemory.heavyFeatures) {
            PanelSwitch(tr("Portrait blur"), settings.portraitActive, onChange = vm::setPortrait)
            HorizontalDivider(color = PanelLine)
        }
        PanelSwitch(tr("Extreme halation"), settings.extremeHalation, onChange = vm::setExtremeHalation)
        HorizontalDivider(color = PanelLine)
        PanelSwitch(tr("Light leak"), leak, onChange = vm::setRandomLightLeak)
        PanelChipRow(tr("How often"), enabled = leak) {
            val n = CameraSettings.LIGHT_LEAK_SEQUENCE_SIZE
            for (rate in CameraSettings.LIGHT_LEAK_RATES.sortedDescending()) {
                PanelChip(
                    if (rate == n) tr("Every shot") else tr("%s of %s", rate, n),
                    selected = rate == settings.randomLightLeakRate,
                    enabled = leak,
                    onClick = { vm.setRandomLightLeakRate(rate) },
                )
            }
        }
        PanelSwitch(tr("Sprockets on short sides too"), settings.shortSideSprockets, enabled = leak, onChange = vm::setShortSideSprockets)
        HorizontalDivider(color = PanelLine)
        PanelChipRow(tr("Frame")) {
            for (f in PhotoFrame.entries.filter { it != PhotoFrame.NONE }) {
                val selected = settings.photoFrame == f
                PanelChip(tr(f.label), selected, onClick = { vm.setPhotoFrame(if (selected) PhotoFrame.NONE else f) })
            }
        }
        PanelChipRow(tr("Photo shape")) {
            for (a in FrameAspect.entries) {
                PanelChip(aspectLabel(a, uprightAspect), a == settings.frameAspect, onClick = { vm.setFrameAspect(a) })
            }
        }
        if (timer) {
            PanelChipRow(tr("Self-timer")) {
                for (t in CameraSettings.SELF_TIMERS) {
                    PanelChip(if (t == 0) tr("Off") else tr("%ss", t), t == settings.selfTimer, onClick = { vm.setSelfTimer(t) })
                }
            }
        }
    }
}

/** A switch of the FX panel with its name; the whole row takes the tap. */
@Composable
private fun PanelSwitch(label: String, on: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .toggleable(value = on, enabled = enabled, role = Role.Switch, onValueChange = onChange),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            label,
            style = MaterialTheme.typography.bodyMedium,
            color = Color.White.copy(alpha = if (enabled) 1f else 0.4f),
            modifier = Modifier.weight(1f),
        )
        Switch(checked = on, enabled = enabled, onCheckedChange = null)
    }
}

/**
 * Off <-> Focus-flash (the bolt with "AF": the light comes on to focus and meter first, then the flash fires). On the
 * selfie camera, which has no flash unit: Off <-> screen flash (the bolt alone; the screen's frame lights for the shot).
 */
@Composable
private fun FlashButton(mode: FlashMode, screen: Boolean, onClick: () -> Unit) {
    val description = when {
        mode == FlashMode.OFF -> tr("Flash off")
        screen -> tr("Screen flash")
        else -> tr("Flash with focus light")
    }
    IconButton(onClick = onClick) {
        Box {
            Icon(
                if (mode == FlashMode.OFF) FlashOffIcon else FlashOnIcon,
                contentDescription = description,
                tint = Color.White,
            )
            if (mode == FlashMode.FOCUS_FLASH && !screen) {
                Text(
                    "AF",
                    style = MaterialTheme.typography.labelSmall.copy(fontSize = 8.sp, lineHeight = 8.sp),
                    color = Color.White,
                    modifier = Modifier.align(Alignment.BottomEnd).offset(x = 8.dp),
                )
            }
        }
    }
}

/** Video mode's torch: the flash LED held on while filming (bright when on). */
@Composable
private fun TorchButton(on: Boolean, onClick: () -> Unit) {
    IconButton(onClick = onClick) {
        Icon(
            if (on) TorchOnIcon else TorchOffIcon,
            contentDescription = if (on) tr("Torch on") else tr("Torch off"),
            tint = Color.White.copy(alpha = if (on) 1f else 0.6f),
        )
    }
}

private fun icon(name: String, path: String) = ImageVector.Builder(name, 24.dp, 24.dp, 24f, 24f)
    .addPath(pathData = addPathNodes(path), fill = SolidColor(Color.Black))
    .build()

/** Material "flashlight_on" icon (Apache 2.0): the torch, lit. */
private val TorchOnIcon: ImageVector by lazy {
    icon(
        "TorchOn",
        "M6,2h12v3H6V2zM6,7v1l2,3v11h8V11l2-3V7H6zM12,15.5c-0.83,0-1.5-0.67-1.5-1.5s0.67-1.5,1.5-1.5s1.5,0.67,1.5,1.5S12.83,15.5,12,15.5z",
    )
}

/** Material "flashlight_off" icon (Apache 2.0): the torch, struck through. */
private val TorchOffIcon: ImageVector by lazy {
    icon(
        "TorchOff",
        "M18,5V2H6v1.17L7.83,5H18zM8,8.83V22h8v-5.17l3.78,3.78l1.41-1.41L4.22,2.39L2.81,3.81L8,8.83zM16,11l2-3V7H9.83L16,13.17V11z",
    )
}

/** Material "theaters" icon (Apache 2.0): a film strip, the Film toggle (iOS: SF Symbol "film"). */
private val FilmIcon: ImageVector by lazy {
    icon(
        "Film",
        "M18,3v2h-2L16,3L8,3v2L6,5L6,3L4,3v18h2v-2h2v2h8v-2h2v2h2L20,3h-2zM8,17L6,17v-2h2v2zM8,13L6,13v-2h2v2zM8,9L6,9L6,7h2v2zM18,17h-2v-2h2v2zM18,13h-2v-2h2v2zM18,9h-2L16,7h2v2z",
    )
}

/** Frame icon for the top-bar Frames toggle (iOS: SF Symbol "rectangle.inset.filled"). */
private val FrameIcon: ImageVector by lazy {
    icon(
        "Frame",
        "M19,4H5C3.9,4 3,4.9 3,6v12c0,1.1 0.9,2 2,2h14c1.1,0 2,-0.9 2,-2V6C21,4.9 20.1,4 19,4zM19,18H5V6h14V18zM7,8h10v8H7z",
    )
}

/** Material "videocam" icon (Apache 2.0): a movie camera, the Video mode button in the top bar. */
private val VideocamIcon: ImageVector by lazy {
    icon("Videocam", "M17,10.5V7c0,-0.55 -0.45,-1 -1,-1H4c-0.55,0 -1,0.45 -1,1v10c0,0.55 0.45,1 1,1h12c0.55,0 1,-0.45 1,-1v-3.5l4,4v-11l-4,4z")
}

/** Material "flash_on" icon (Apache 2.0), built here because it isn't in material-icons-core. */
private val FlashOnIcon: ImageVector by lazy { icon("FlashOn", "M7,2v11h3v9l7,-12h-4l4,-8z") }

/**
 * Material "cameraswitch" icon (Apache 2.0): a camera between two turning arrows, as Google Camera's switch.
 * Refresh (the circular arrows alone) read as reset.
 */
private val CameraSwitchIcon: ImageVector by lazy {
    icon(
        "CameraSwitch",
        "M16,7h-1l-1,-1h-4L9,7H8C6.9,7 6,7.9 6,9v6c0,1.1 0.9,2 2,2h8c1.1,0 2,-0.9 2,-2V9C18,7.9 17.1,7 16,7z" +
            "M12,14c-1.1,0 -2,-0.9 -2,-2c0,-1.1 0.9,-2 2,-2s2,0.9 2,2C14,13.1 13.1,14 12,14z" +
            "M8.57,0.51l4.48,4.48V2.04c4.72,0.47 8.48,4.23 8.95,8.95c0,0 2,0 2,0C23.34,3.02 15.49,-1.59 8.57,0.51z" +
            "M10.95,21.96C6.23,21.49 2.47,17.73 2,13.01c0,0 -2,0 -2,0c0.66,7.97 8.51,12.58 15.43,10.48l-4.48,-4.48V21.96z",
    )
}

/** Material "timer" icon (Apache 2.0). */
private val TimerIcon: ImageVector by lazy {
    icon(
        "Timer",
        "M15,1H9v2h6V1zM11,14h2V8h-2V14zM19.03,7.39l1.42,-1.42c-0.43,-0.51 -0.9,-0.99 -1.41,-1.41l-1.42,1.42" +
            "C16.07,4.74 14.12,4 12,4c-4.97,0 -9,4.03 -9,9c0,4.97 4.02,9 9,9s9,-4.03 9,-9C21,10.88 20.26,8.93 19.03,7.39z" +
            "M12,20c-3.87,0 -7,-3.13 -7,-7c0,-3.87 3.13,-7 7,-7s7,3.13 7,7C19,16.87 15.87,20 12,20z",
    )
}

/** Material "hourglass_empty" icon (Apache 2.0). */
private val HourglassIcon: ImageVector by lazy {
    icon(
        "Hourglass",
        "M6,2v6h0.01L6,8.01 10,12l-4,4 0.01,0.01H6V22h12v-5.99h-0.01L18,16l-4,-4 4,-3.99 -0.01,-0.01H18V2H6z" +
            "M16,16.5V20H8v-3.5l4,-4 4,4zM12,11.5l-4,-4V4h8v3.5l-4,4z",
    )
}

/** Material "layers" icon (Apache 2.0): two sheets over each other, the double exposure's capsule. */
private val LayersIcon: ImageVector by lazy {
    icon(
        "Layers",
        "M11.99,18.54l-7.37,-5.73L3,14.07l9,7 9,-7 -1.63,-1.27 -7.38,5.74zM12,16l7.36,-5.73L21,9l-9,-7 -9,7 1.63,1.27L12,16z",
    )
}

/** Material "close" icon (Apache 2.0). */
private val CloseIcon: ImageVector by lazy {
    icon(
        "Close",
        "M19,6.41L17.59,5 12,10.59 6.41,5 5,6.41 10.59,12 5,17.59 6.41,19 12,13.41 17.59,19 19,17.59 13.41,12z",
    )
}

/** Material "burst_mode" icon (Apache 2.0): a stack of frames. */
private val BurstIcon: ImageVector by lazy {
    icon(
        "BurstMode",
        "M1,5h2v14H1zM5,5h2v14H5zM22,5H10c-0.55,0 -1,0.45 -1,1v12c0,0.55 0.45,1 1,1h12c0.55,0 1,-0.45 1,-1V6" +
            "c0,-0.55 -0.45,-1 -1,-1zM11,17l2.5,-3.15L15.29,16l2.5,-3.22L21,17H11z",
    )
}

/** Material "qr_code" icon (Apache 2.0). */
private val QrCodeIcon: ImageVector by lazy {
    icon(
        "QrCode",
        "M3,11h8V3H3V11zM5,5h4v4H5V5zM3,21h8v-8H3V21zM5,15h4v4H5V15zM13,3v8h8V3H13zM19,9h-4V5h4V9z" +
            "M19,19h2v2h-2V19zM13,13h2v2h-2V13zM15,15h2v2h-2V15zM13,17h2v2h-2V17zM15,19h2v2h-2V19z" +
            "M17,17h2v2h-2V17zM17,13h2v2h-2V13zM19,15h2v2h-2V15z",
    )
}

/** Material "flash_off" icon (Apache 2.0). */
private val FlashOffIcon: ImageVector by lazy {
    icon("FlashOff", "M3.27,3L2,4.27l5,5V13h3v9l3.58,-6.14L17.73,20 19,18.73 3.27,3zM17,10h-4l4,-8H7v2.18l8.46,8.46L17,10z")
}

/**
 * The power button's double press opens the default handler of the still-camera action, and on a locked phone that
 * of the *secure* one, a separate choice: while none is set there, Android asks for the passcode first. Enabling or
 * installing another camera app clears both. "Choose" fires the action on the unlocked phone, so Android's chooser
 * can set RawBoy Camera with Always.
 */
@Composable
private fun DefaultCameraChoice(action: String, title: String, whenSet: String, whenNotSet: String) {
    val context = LocalContext.current
    val intent = remember(action) { Intent(action) }
    var isDefault by remember { mutableStateOf(false) }
    // Re-checked whenever the sheet comes back from the chooser.
    LifecycleResumeEffect(action) {
        isDefault = context.packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)
            ?.activityInfo?.packageName == context.packageName
        onPauseOrDispose {}
    }
    Row(Modifier.heightIn(min = 48.dp).padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(tr(title), style = MaterialTheme.typography.bodyMedium)
            Text(
                tr(if (isDefault) whenSet else whenNotSet),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        if (!isDefault) TextButton(onClick = { runCatching { context.startActivity(intent) } }) { Text(tr("Choose")) }
    }
}

@Composable
private fun SettingSwitch(
    title: String,
    subtitle: String?,
    checked: Boolean,
    enabled: Boolean = true,
    accent: Color? = null,
    indent: Boolean = false,
    onChange: (Boolean) -> Unit,
) {
    // The whole row toggles, not just the switch; a hint is one line, so rows stay close to the 48 dp minimum.
    Row(
        Modifier
            .fillMaxWidth()
            .heightIn(min = 48.dp)
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(start = if (indent) 16.dp else 0.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(Modifier.weight(1f)) {
            Text(tr(title), style = MaterialTheme.typography.bodyMedium, color = accent ?: Color.Unspecified)
            if (subtitle != null) {
                Text(tr(subtitle), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.width(12.dp))
        Switch(
            checked = checked,
            onCheckedChange = null,
            enabled = enabled,
            colors = if (accent == null) SwitchDefaults.colors() else SwitchDefaults.colors(checkedTrackColor = accent, checkedThumbColor = Color.White),
        )
    }
}

/**
 * Settings › Cameras without RAW: off by default. Turning it on asks first, with what those cameras' photos lose
 * (they're developed from the phone's JPEG, like a JPEG in Auto); turning it off doesn't.
 */
@Composable
private fun NonRawLensesSetting(settings: CameraSettings, vm: CameraViewModel) {
    var confirm by remember { mutableStateOf(false) }
    SettingSwitch(
        title = "Cameras without RAW",
        subtitle = if (settings.nonRawLenses) "Shown; photos from them are lower quality" else "Hidden; only cameras with RAW are listed",
        checked = settings.nonRawLenses,
        onChange = { on -> if (on) confirm = true else vm.setNonRawLenses(false) },
    )
    if (confirm) {
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(tr("Show cameras without RAW?")) },
            text = {
                Text(
                    tr(
                        "Some cameras (often the ultra-wide or the selfie camera) give no RAW, only the phone's processed " +
                            "JPEG. RawBoy develops that JPEG instead: lower quality than RAW, with less room in highlights " +
                            "and shadows, and the phone's noise reduction and sharpening already baked in. Burst merging, " +
                            "depth and flash are off on those cameras, and no DNG is kept.",
                    ),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    confirm = false
                    vm.setNonRawLenses(true)
                }) { Text(tr("Show them")) }
            },
            dismissButton = {
                TextButton(onClick = { confirm = false }) { Text(tr("Cancel")) }
            },
        )
    }
}

private const val COMPARE_DELAY_MS = 250L
private val STOCK_SWIPE_THRESHOLD = 48.dp
private const val STOCK_HUD_MS = 1350L

/** How long the Exposure swipe's ruler stays after the finger lifts. */
private const val RULER_LINGER_MS = 1000L

/** Grab area around the focus ring (the ring is 72 dp). */
private val FOCUS_HANDLE_SIZE = 96.dp

/** Focus loupe: its side, its distance from the point (clear of the finger) and its magnification. */
private val LOUPE_SIZE = 128.dp
private val LOUPE_GAP = 64.dp
private const val LOUPE_ZOOM = 3f

/** Width of the landscape controls column (look menu, S/B/W picker and the tall slider) beside the shutter column. */
private val LANDSCAPE_CONTROLS_WIDTH = 216.dp

/** A button of the top bar (Material's IconButton): two at each end leave the middle to the info readout. */
private val BAR_BUTTON_SIZE = 48.dp

/** The shutter row's and the bottom row's distance from the screen's edges. */
private val SHUTTER_ROW_PADDING = 24.dp

/** The FX panel's names before their chips, so the chips of all rows start in one line. */
private val PANEL_LABEL_WIDTH = 92.dp

/** Easy mode's shutter: bigger than the usual 76 dp, so it can't be missed. */
private val EASY_SHUTTER_SIZE = 96.dp

/** Behind the bar and the controls where they lie over the picture (short screens, see [CameraLayout]). */
private val OVERLAY_SCRIM = CameraSurface

/** A portrait picture narrower than this puts the status pill under the lock chips, not beside them. */
private val NARROW_PICTURE = 360.dp

/** The info readout's line at the top of the picture, sideways (its pill and gap). */
private val READOUT_HEIGHT = 30.dp

/** One lock chip's height and gap, for the status pill under them on a [NARROW_PICTURE]. */
private val STATUS_UNDER_CHIP = 42.dp

/** Easy mode's landscape controls column: only the lenses. */
private val EASY_LANDSCAPE_CONTROLS_WIDTH = 72.dp

/** What the landscape slider changes: Exposure or Warmth (Filter in B&W mode). */
private enum class Adjust { EXPOSURE, WARMTH }

/** Exposure's slider runs in thirds of a stop, so its steps are whole numbers (-9..9). */
private val EXPOSURE_THIRDS = CameraSettings.EXPOSURE_STEPS_PER_EV.toFloat()
private val EXPOSURE_SLIDER_RANGE =
    -CameraSettings.EXPOSURE_RANGE_EV * EXPOSURE_THIRDS..CameraSettings.EXPOSURE_RANGE_EV * EXPOSURE_THIRDS

/** [ev] as cameras show it: "0", "+⅓", "−1⅔", "+3". */
internal fun formatExposure(ev: Float): String {
    val thirds = kotlin.math.round(ev * CameraSettings.EXPOSURE_STEPS_PER_EV).toInt()
    if (thirds == 0) return "0"
    val sign = if (thirds > 0) "+" else "−"
    val whole = kotlin.math.abs(thirds) / 3
    val fraction = when (kotlin.math.abs(thirds) % 3) {
        1 -> "⅓"
        2 -> "⅔"
        else -> ""
    }
    return sign + (if (whole > 0) "$whole" else "") + fraction
}

/**
 * Landscape controls, all within the right thumb's reach: the status line and the look row on top; below, the lens
 * buttons in a column, then round B / W chips (F, the filter, in B&W mode) pick what the tall slider beside the shutter changes. With F picked the
 * filters stand there instead of the slider. A double tap on a chip or the slider resets that setting.
 */
@Composable
private fun LandscapeControls(
    settings: CameraSettings,
    status: String,
    onStatusClick: (() -> Unit)? = null,
    adjust: Adjust,
    onAdjust: (Adjust) -> Unit,
    lensColumn: (@Composable () -> Unit)?,
    lookRow: @Composable () -> Unit,
    vm: CameraViewModel,
    videoMode: Boolean = false,
) {
    val mono = settings.monoMode
    // Packed against the shutter column: everything right-aligned, the chips right beside the slider.
    Column(
        Modifier.fillMaxSize().padding(start = 4.dp, top = 4.dp, bottom = 8.dp),
        horizontalAlignment = Alignment.End,
    ) {
        Text(
            status,
            style = MaterialTheme.typography.labelMedium,
            color = MaterialTheme.colorScheme.primary,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier
                .then(onStatusClick?.let { Modifier.clickable(onClick = it) } ?: Modifier)
                .height(16.dp),
        )
        lookRow()
        Row(
            Modifier
                .weight(1f)
                .fillMaxWidth()
                .padding(top = 6.dp),
            horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.End),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            // The lenses in the black space left of the picker, still under the thumb.
            lensColumn?.let {
                it()
                Spacer(Modifier.width(2.dp))
            }
            Column(
                verticalArrangement = Arrangement.spacedBy(8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                val evChipText = if (videoMode) VideoExposure.formatEvShort(settings.exposureEv) else formatExposure(settings.exposureEv)
                AdjustChip("E", tr("Exposure"), evChipText, adjust == Adjust.EXPOSURE,
                    onSelect = { onAdjust(Adjust.EXPOSURE) }, onReset = { vm.setExposure(0f) })
                if (mono) {
                    AdjustChip("F", tr("Filter"), tr(settings.filter.label), adjust == Adjust.WARMTH,
                        onSelect = { onAdjust(Adjust.WARMTH) }, onReset = { vm.setFilter(BwFilter.NONE) })
                } else {
                    AdjustChip("W", tr("Warmth"), formatSliderValue(settings.warmth, -100f..100f), adjust == Adjust.WARMTH,
                        onSelect = { onAdjust(Adjust.WARMTH) }, onReset = { vm.setWarmth(0f) })
                }
            }
            val primary = MaterialTheme.colorScheme.primary
            val track = Color(0xFF555555)
            when {
                adjust == Adjust.WARMTH && mono -> FilterColumn(settings.filter, vm::setFilter)
                else -> {
                    val continuous = adjust == Adjust.EXPOSURE && videoMode
                    val (value, range, default, set) = when (adjust) {
                        Adjust.EXPOSURE -> if (videoMode) {
                            SliderSpec(
                                settings.exposureEv,
                                -CameraSettings.EXPOSURE_RANGE_EV..CameraSettings.EXPOSURE_RANGE_EV,
                                0f,
                                vm::setExposure,
                            )
                        } else {
                            SliderSpec(settings.exposureEv * EXPOSURE_THIRDS, EXPOSURE_SLIDER_RANGE, 0f) {
                                vm.setExposure(it / EXPOSURE_THIRDS)
                            }
                        }
                        Adjust.WARMTH -> SliderSpec(settings.warmth, -100f..100f, 0f, vm::setWarmth)
                    }
                    VerticalSlider(
                        value, range, default, set,
                        label = when (adjust) {
                            Adjust.EXPOSURE -> tr("Exposure")
                            Adjust.WARMTH -> tr("Warmth")
                        },
                        modifier = Modifier
                            .width(40.dp)
                            .fillMaxHeight(),
                        color = primary,
                        trackColor = track,
                        continuous = continuous,
                    )
                }
            }
        }
    }
}

/** Smooth horizontal Exposure slider shown right above the record button while filming in portrait video mode. */
@Composable
private fun VideoExposureBar(
    exposureEv: Float,
    onChange: (Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    CompactSlider(
        label = "EV",
        value = exposureEv,
        range = -CameraSettings.EXPOSURE_RANGE_EV..CameraSettings.EXPOSURE_RANGE_EV,
        default = 0f,
        modifier = modifier,
        rowHeight = 40.dp,
        labelWidth = 26.dp,
        valueWidth = 60.dp,
        format = VideoExposure::formatEv,
        onChange = onChange,
    )
}

/** Bottom-docked smooth Exposure slider + AE lock over the viewfinder in standby portrait video mode. */
@Composable
private fun VideoExposureTray(
    exposureEv: Float,
    aeLocked: Boolean,
    manualActive: Boolean,
    onChange: (Float) -> Unit,
    onToggleAeLock: () -> Unit,
) {
    Row(
        Modifier
            .fillMaxWidth()
            .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.65f), Color.Black.copy(alpha = 0.8f))))
            .padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Box(Modifier.weight(1f).alpha(if (manualActive) 0.35f else 1f)) {
            CompactSlider(
                label = tr("Exposure"),
                value = exposureEv,
                range = -CameraSettings.EXPOSURE_RANGE_EV..CameraSettings.EXPOSURE_RANGE_EV,
                default = 0f,
                rowHeight = 42.dp,
                labelWidth = 68.dp,
                valueWidth = 62.dp,
                format = VideoExposure::formatEv,
                onChange = { if (!manualActive) onChange(it) },
            )
        }
        val lockDesc = if (aeLocked) tr("Unlock exposure") else tr("Lock exposure")
        Box(
            Modifier
                .size(40.dp)
                .alpha(if (manualActive) 0.35f else 1f)
                .clip(CircleShape)
                .background(if (aeLocked) HeldYellow else Color.White.copy(alpha = 0.14f))
                .clickable(enabled = !manualActive, role = Role.Button, onClickLabel = lockDesc, onClick = onToggleAeLock)
                .semantics { contentDescription = lockDesc; selected = aeLocked },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                "AE",
                style = MaterialTheme.typography.labelSmall.copy(fontWeight = FontWeight.Bold),
                color = if (aeLocked) Color.Black else Color.White,
            )
        }
    }
}

/** Quick Exposure button beside the record button in portrait video standby; tap opens slider, double-tap resets to 0. */
@Composable
private fun VideoEvButton(
    exposureEv: Float,
    open: Boolean,
    disabled: Boolean,
    onToggle: () -> Unit,
    onReset: () -> Unit,
) {
    val active = kotlin.math.abs(exposureEv) >= 0.05f
    val label = if (active) VideoExposure.formatEvShort(exposureEv) else "EV"
    val desc = tr("Exposure")
    Box(
        Modifier
            .size(48.dp)
            .alpha(if (disabled) 0.35f else 1f)
            .pointerInput(disabled) {
                if (disabled) return@pointerInput
                detectTapGestures(
                    onTap = { onToggle() },
                    onDoubleTap = { onReset() },
                )
            }
            .clearAndSetSemantics {
                contentDescription = desc
                stateDescription = VideoExposure.formatEv(exposureEv)
                role = Role.Button
                selected = open || active
                onClick(label = desc) {
                    if (!disabled) onToggle()
                    true
                }
                customActions = listOf(CustomAccessibilityAction(tr("Reset")) { if (!disabled) onReset(); true })
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier
                .height(32.dp)
                .widthIn(min = 38.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(if (open) Color.White else PlateFill)
                .padding(horizontal = 7.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(
                label,
                style = MaterialTheme.typography.labelMedium.copy(fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum"),
                color = when {
                    open -> Color.Black
                    active -> HeldYellow
                    else -> Color.White
                },
                maxLines = 1,
            )
        }
    }
}

private data class SliderSpec(
    val value: Float,
    val range: ClosedFloatingPointRange<Float>,
    val default: Float,
    val onChange: (Float) -> Unit,
)

/** A round picker chip: the setting's letter with its value under it; filled while its setting is on the slider. */
@Composable
private fun AdjustChip(letter: String, name: String, value: String, selected: Boolean, onSelect: () -> Unit, onReset: () -> Unit) {
    Column(
        Modifier
            .size(44.dp)
            .clip(CircleShape)
            .background(if (selected) SelectedFill else PlateFill)
            .pointerInput(Unit) {
                detectTapGestures(
                    onTap = { onSelect() },
                    onDoubleTap = {
                        onSelect()
                        onReset()
                    },
                )
            }
            // TalkBack: the setting's name and value, a tap puts it on the slider, an action resets it (the double tap).
            .clearAndSetSemantics {
                contentDescription = name
                stateDescription = value
                role = Role.Button
                this.selected = selected
                onClick(label = tr("Put on the slider")) {
                    onSelect()
                    true
                }
                customActions = listOf(
                    CustomAccessibilityAction(tr("Reset")) {
                        onSelect()
                        onReset()
                        true
                    },
                )
            },
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        val ink = if (selected) Color.Black else Color.White
        Text(letter, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.Bold), color = ink)
        Text(value, style = MaterialTheme.typography.labelSmall, color = ink.copy(alpha = 0.8f), maxLines = 1)
    }
}

/** B&W filters as a column beside the shutter (landscape's F): a dot of each filter's colour before its name. */
@Composable
private fun FilterColumn(selected: BwFilter, onSelect: (BwFilter) -> Unit) {
    Column(
        Modifier.width(96.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically),
    ) {
        for (f in BwFilter.entries) {
            val dot = FILTER_COLORS[f]
            FilterChip(
                selected = f == selected,
                onClick = { onSelect(f) },
                label = { Text(tr(f.label)) },
                leadingIcon = if (dot == null) null else {
                    { Box(Modifier.size(8.dp).clip(CircleShape).background(dot)) }
                },
                modifier = Modifier.height(32.dp).fillMaxWidth(),
            )
        }
    }
}

/**
 * Screen flash for the selfie camera: while [lit], the window goes to full brightness (see [ScreenFlashFrame], drawn on
 * top by [CameraScreen]).
 */
@Composable
private fun ScreenFlashEffect(lit: Boolean) {
    val activity = LocalContext.current.findActivity() ?: return
    androidx.compose.runtime.DisposableEffect(lit) {
        val attrs = activity.window.attributes
        val before = attrs.screenBrightness
        if (lit) activity.window.attributes = attrs.apply { screenBrightness = 1f }
        onDispose { if (lit) activity.window.attributes = activity.window.attributes.apply { screenBrightness = before } }
    }
}

private tailrec fun android.content.Context.findActivity(): android.app.Activity? = when (this) {
    is android.app.Activity -> this
    is android.content.ContextWrapper -> baseContext.findActivity()
    else -> null
}

/** The lit frame of the screen flash: warm white all around the screen edge, the viewfinder showing through the middle. */
@Composable
private fun ScreenFlashFrame(modifier: Modifier = Modifier) {
    androidx.compose.foundation.Canvas(modifier) {
        val t = min(size.width, size.height) * SCREEN_FLASH_FRAME_SHARE
        val c = SCREEN_FLASH_COLOUR
        drawRect(c, topLeft = androidx.compose.ui.geometry.Offset.Zero, size = Size(size.width, t))
        drawRect(c, topLeft = androidx.compose.ui.geometry.Offset(0f, size.height - t), size = Size(size.width, t))
        drawRect(c, topLeft = androidx.compose.ui.geometry.Offset(0f, t), size = Size(t, size.height - 2 * t))
        drawRect(c, topLeft = androidx.compose.ui.geometry.Offset(size.width - t, t), size = Size(t, size.height - 2 * t))
    }
}

/** Frame width as a share of the screen's short side; a wide frame is the light, the middle is still enough to compose. */
private const val SCREEN_FLASH_FRAME_SHARE = 0.2f
private val SCREEN_FLASH_COLOUR = Color(0xFFFFF4E6)

/** Thin lines at the thirds of the viewfinder; they take no touches. */
@Composable
private fun GridOverlay(aspect: FrameAspect, modifier: Modifier = Modifier, target: Float? = null) {
    Canvas(modifier) {
        val line = Color.White.copy(alpha = 0.45f)
        val w = 1.dp.toPx()
        // The thirds of what the photo keeps, not of the whole viewfinder.
        // [target] (width / height) is the rectangle FrameShade leaves clear.
        val kept = if (target == null) {
            FrameAspect.shownRect(aspect, size.width, size.height)
        } else {
            val kw = minOf(size.width, size.height * target)
            val kh = minOf(size.height, size.width / target)
            FrameAspect.Shown((size.width - kw) / 2f, (size.height - kh) / 2f, kw, kh)
        }
        for (i in 1..2) {
            val x = kept.x + kept.width * i / 3f
            val y = kept.y + kept.height * i / 3f
            drawLine(line, Offset(x, kept.y), Offset(x, kept.y + kept.height), w)
            drawLine(line, Offset(kept.x, y), Offset(kept.x + kept.width, y), w)
        }
    }
}

/**
 * A horizon line through the middle of the viewfinder, turned against the phone's tilt ([tilt] continuous degrees
 * clockwise from upright portrait, null when flat: nothing is drawn). Yellow within [LEVEL_TOLERANCE] degrees of the
 * nearest 90° upright, with a short fixed mark each side along that axis to compare it with.
 */
@Composable
private fun LevelOverlay(tilt: Float?, modifier: Modifier = Modifier) {
    // Keep the last angle while the phone is flat so the line fades out in place instead of snapping to 0.
    var last by remember { mutableStateOf(tilt) }
    if (tilt != null) last = tilt
    val target = last ?: return
    val nearest = (target / 90f).roundToInt() * 90f
    // Straight is entered at LEVEL_TOLERANCE and left at 1.5x that, so the colour doesn't flicker on the edge.
    var level by remember { mutableStateOf(false) }
    if (tilt != null) level = kotlin.math.abs(tilt - nearest) <= if (level) LEVEL_TOLERANCE * 1.5f else LEVEL_TOLERANCE
    val angle by animateFloatAsState(target, spring(dampingRatio = 1f, stiffness = Spring.StiffnessMedium), label = "levelAngle")
    val colour by animateColorAsState(
        if (level) HeldYellow else Color.White.copy(alpha = 0.7f), tween(150), label = "levelColour",
    )
    val shown by animateFloatAsState(if (tilt == null) 0f else 1f, tween(150), label = "levelShown")
    if (shown == 0f) return
    Canvas(modifier.graphicsLayer { alpha = shown }) {
        val c = Offset(size.width / 2f, size.height / 2f)
        val half = minOf(size.width, size.height) * 0.22f
        val w = 2.dp.toPx()
        // Fixed marks at the sides of the nearest upright axis, the line itself turns with the horizon.
        rotate(-nearest, c) {
            drawLine(colour.copy(alpha = colour.alpha * 0.5f), Offset(c.x - half * 1.5f, c.y), Offset(c.x - half * 1.25f, c.y), w)
            drawLine(colour.copy(alpha = colour.alpha * 0.5f), Offset(c.x + half * 1.25f, c.y), Offset(c.x + half * 1.5f, c.y), w)
        }
        rotate(-angle, c) { drawLine(colour, Offset(c.x - half, c.y), Offset(c.x + half, c.y), w) }
    }
}

private const val LEVEL_TOLERANCE = 1f

/**
 * Isolates high-frequency `frame` and `shaderParams` collection (updated every ~300 ms) to the viewfinder alone so the
 * rest of [CameraScreen] does not recompose while framing.
 */
@Composable
private fun LiveViewfinder(
    vm: CameraViewModel,
    modifier: Modifier,
    loupe: ViewfinderRenderer.Loupe?,
    onLuma: ((width: Int, height: Int, luma: ByteArray) -> Unit)?,
    onTrackLuma: ((width: Int, height: Int, luma: ByteArray) -> Unit)?,
    turns: Int,
    zoom: Float,
    videoSink: app.rawboy.gl.VideoSink?,
    videoMode: Boolean,
    fastMono: Boolean,
    eglConfig: ViewfinderEglConfig?,
    paused: Boolean,
    pauseAnalysis: Boolean,
    holdQuality: Boolean,
    maxFps: Int,
    screenScaleCap: Float = 1f,
) {
    val frame by vm.frame.collectAsStateWithLifecycle()
    val params by vm.shaderParams.collectAsStateWithLifecycle()
    // The double exposure's first shot, blended into the live picture as the merge will lay it (Mix or Lighten).
    val heldFrame by vm.doublePreview.collectAsStateWithLifecycle()
    Viewfinder(
        frame = frame,
        params = params,
        onSurfaceTexture = vm::onSurfaceTexture,
        onBase = vm::onViewfinderBase,
        modifier = modifier,
        loupe = loupe,
        onLuma = onLuma,
        onTrackLuma = onTrackLuma,
        turns = turns,
        zoom = zoom,
        rawFrames = vm.rawFrames,
        videoSink = videoSink,
        videoMode = videoMode,
        fastMono = fastMono,
        eglConfig = eglConfig,
        paused = paused,
        pauseAnalysis = pauseAnalysis,
        holdQuality = holdQuality,
        maxFps = maxFps,
        screenScaleCap = screenScaleCap,
        heldFrame = heldFrame,
    )
}

/** Isolates high-frequency sensor tilt updates to [LevelOverlay] alone. */
@Composable
private fun LiveLevelOverlay(vm: CameraViewModel, modifier: Modifier) {
    val tilt by vm.tilt.collectAsStateWithLifecycle()
    LevelOverlay(tilt, modifier)
}

/** Isolates live histogram updates to [HistogramView] alone. */
@Composable
private fun LiveHistogramOverlay(vm: CameraViewModel, modifier: Modifier) {
    val hasParams by remember(vm) { vm.shaderParams.map { it != null }.distinctUntilChanged() }
        .collectAsStateWithLifecycle(false)
    if (!hasParams) return
    val histogram by vm.histogram.collectAsStateWithLifecycle()
    HistogramView(histogram, modifier, background = CameraSurface)
}



/**
 * Under 6 GB of RAM (`DeviceMemory`) burst merge, the raw ring buffer, 4K, motion data, stabilization and the depth map
 * are hidden; this line says so and lets the user bring them back at their own risk.
 */
@Composable
private fun LowRamNotice() {
    if (!DeviceMemory.isLowRamPhone) return
    val context = LocalContext.current
    var showAll by remember { mutableStateOf(DeviceMemory.showAllFeatures) }
    SettingSwitch(
        title = "Show memory-hungry features",
        subtitle = tr(
            "This phone has %s MB of RAM, so merge, 4K, motion data and depth are hidden. Applies after a restart; showing them can close the camera",
            DeviceMemory.totalMegabytes,
        ),
        checked = showAll,
        onChange = {
            showAll = it
            DeviceMemory.setShowAll(context, it)
        },
    )
}
