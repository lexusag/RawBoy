package app.rawboy.video

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.SensorManager
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.view.KeyEvent
import android.view.OrientationEventListener
import android.view.Surface
import android.view.WindowManager
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Surface as M3Surface
import androidx.compose.material3.Text
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import app.rawboy.gimbal.Gimbal
import app.rawboy.video.ui.ActionButton
import app.rawboy.video.ui.ActionTone
import app.rawboy.video.ui.CaptureScreen
import app.rawboy.video.ui.ClipsScreen
import app.rawboy.video.ui.DiagnosticsDialog
import app.rawboy.video.ui.ClipPlayerScreen
import app.rawboy.video.ui.ExportDialog
import app.rawboy.video.ui.PlayerScreen
import app.rawboy.video.ui.RawBoyVideoTheme
import app.rawboy.video.ui.TransferScreen
import app.rawboy.video.ui.VideoColors

class VideoActivity : ComponentActivity() {
    private val vm: VideoViewModel by viewModels()
    private var hasCamera by mutableStateOf(false)
    private var hasAudio by mutableStateOf(false)

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { results ->
        hasCamera = results[Manifest.permission.CAMERA] == true || hasPermission(Manifest.permission.CAMERA)
        hasAudio = results[Manifest.permission.RECORD_AUDIO] == true || hasPermission(Manifest.permission.RECORD_AUDIO)
        if (hasCamera) {
            vm.onPermissionsReady(hasAudio)
        }
    }

    /** Asked when the gimbal is switched on ("Nearby devices"; before Android 12 it is location access). */
    private val gimbalPermissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions(),
    ) { vm.setGimbal(true) }

    private fun toggleGimbal(on: Boolean) {
        if (on && !vm.gimbal.hasPermission()) gimbalPermissionLauncher.launch(Gimbal.PERMISSIONS.toTypedArray()) else vm.setGimbal(on)
    }

    /** System folder picker for the external drive (SSD): the only way Android lets an app write to a USB drive. */
    private val ssdFolderLauncher = registerForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        vm.onSsdFolderChosen(uri)
    }

    /** System picker for any video to grade (read access lasts while the app has it open). */
    private val videoPicker = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        vm.openVideoUri(uri)
    }

    private fun pickVideo() {
        runCatching { videoPicker.launch(arrayOf("video/*")) }
            .onFailure { Toast.makeText(this, "No file picker on this phone", Toast.LENGTH_LONG).show() }
    }

    private fun chooseSsdFolder() {
        runCatching { ssdFolderLauncher.launch(null) }
            .onFailure { Toast.makeText(this, "No folder picker on this phone", Toast.LENGTH_LONG).show() }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        hasCamera = hasPermission(Manifest.permission.CAMERA)
        hasAudio = hasPermission(Manifest.permission.RECORD_AUDIO)
        if (!hasCamera || !hasAudio) {
            permissionLauncher.launch(arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO))
        } else {
            vm.onPermissionsReady(hasAudio)
        }

        setContent {
            RawBoyVideoTheme {
                val state by vm.ui.collectAsState()
                val turns = rememberViewfinderTurns()
                // Above the screen switch, so the clip list keeps its place while a clip or player is open.
                val clipsListState = rememberLazyListState()

                LaunchedEffect(state.toastMessage) {
                    state.toastMessage?.let { msg ->
                        Toast.makeText(this@VideoActivity, msg, Toast.LENGTH_LONG).show()
                        vm.consumeToast()
                    }
                }

                // Camera without the microphone: takes are silent. Say so once, without blocking the camera.
                LaunchedEffect(hasCamera, hasAudio) {
                    if (hasCamera && !hasAudio) {
                        Toast.makeText(
                            this@VideoActivity,
                            "Microphone access is off: takes record without sound",
                            Toast.LENGTH_LONG,
                        ).show()
                    }
                }

                if (!hasCamera) {
                    PermissionPrompt(
                        onGrant = {
                            permissionLauncher.launch(
                                arrayOf(Manifest.permission.CAMERA, Manifest.permission.RECORD_AUDIO),
                            )
                        },
                    )
                } else {
                    when (state.screen) {
                        AppScreen.CAPTURE -> CaptureScreen(
                            state = state,
                            rawFrames = vm.captureRawFrames,
                            displayTurns = turns,
                            onSurfaceTexture = vm::onSurfaceTexture,
                            onSelectLens = vm::selectLens,
                            onSelectCrop = vm::selectCrop,
                            onSelectCodec = vm::selectRecordingCodec,
                            onSelectHwBitrate = vm::selectHwBitrate,
                            onSelectSensorBus = vm::selectSensorBus,
                            onRestoreDefaults = vm::restoreDefaults,
                            onToggleMotionData = vm::toggleMotionData,
                            onSelectMonitorMode = vm::setMonitorMode,
                            onSelectShutter = vm::selectShutter,
                            onSelectIso = vm::setManualIso,
                            onToggleAeLock = vm::toggleAeLock,
                            onEvCompensation = vm::setEvCompensation,
                            onToggleOis = vm::toggleOis,
                            onToggleTorch = vm::toggleTorch,
                            onFocusAt = vm::focusAt,
                            onLockAt = vm::lockAt,
                            onToggleLockOnRecord = vm::toggleLockOnRecord,
                            onSelectLook = vm::selectLook,
                            onMonitorExposure = vm::setMonitorExposure,
                            onRecordClick = { vm.toggleRecording(hasAudio) },
                            onOpenClips = vm::openClips,
                            onOpenDiagnostics = vm::openDiagnostics,
                            onToggleFrameRate = vm::toggleFrameRate,
                            onToggleRecordTarget = {
                                if (vm.needsSsdFolder()) chooseSsdFolder() else vm.toggleRecordTarget()
                            },
                            followedSpot = vm.follower.spot,
                            onTrackLuma = vm.follower::onLuma,
                            onStopFollowing = vm::stopFollowing,
                            onGimbal = ::toggleGimbal,
                            onForgetGimbal = vm.gimbal::forget,
                        )
                        AppScreen.CLIPS -> ClipsScreen(
                            takes = state.takes,
                            ssdTakes = state.ssdTakes,
                            ssdLabel = state.ssdLabel,
                            ssdConnected = state.ssdConnected,
                            ssdFreeBytes = state.ssdFreeBytes,
                            ssdFallbackToPhone = state.ssdFallbackToPhone,
                            availableBytes = if (state.recordToSsd) {
                                // Phone space, not the drive's: the header shows both.
                                state.phoneFreeBytes
                            } else state.availableBytes,
                            exportStatus = state.exportStatus,
                            onBack = vm::backToCapture,
                            onPlay = vm::openPlayer,
                            onExportMp4 = vm::openExportDialog,
                            onExportRaw = vm::exportRawToDownloads,
                            onShare = { take ->
                                vm.shareTakeIntent(take)?.let { intent ->
                                    startActivity(android.content.Intent.createChooser(intent, "Share ${take.id}"))
                                }
                            },
                            onDelete = vm::deleteTake,
                            onCopyToPhone = vm::copySsdTakeToPhone,
                            onSendToPc = vm::openTransfer,
                            onChooseSsd = ::chooseSsdFolder,
                            videos = state.videoClips,
                            onOpenVideo = vm::openVideoClip,
                            onPickVideo = ::pickVideo,
                            listState = clipsListState,
                        )
                        AppScreen.PLAYER -> PlayerScreen(
                            state = state,
                            rawFrames = vm.playerRawFrames,
                            onBack = vm::openClips,
                            onTogglePlay = vm::togglePlayerPlay,
                            onSeek = vm::seekPlayer,
                            onStep = vm::stepPlayer,
                            onSelectLook = vm::selectLook,
                            onToggleFastPreview = vm::togglePlayerFastPreview,
                            onExposure = vm::setPlayerExposure,
                            onWarmth = vm::setMonitorWarmth,
                            onSaveDng = vm::savePlayerFrameDng,
                            onExportMp4 = { state.playerTake?.let(vm::openExportDialog) },
                            onExportRaw = { state.playerTake?.let(vm::exportRawToDownloads) },
                            onExportCinemaDng = vm::exportPlayerCinemaDng,
                            onCopyToPhone = { state.playerTake?.let(vm::copySsdTakeToPhone) },
                        )
                        AppScreen.TRANSFER -> TransferScreen(
                            state = state.transfer,
                            onBack = vm::closeTransfer,
                        )
                        AppScreen.VIDEO -> ClipPlayerScreen(
                            state = state,
                            rawFrames = vm.playerRawFrames,
                            onSurfaceTexture = vm::onVideoSurfaceTexture,
                            onBack = vm::openClips,
                            onTogglePlay = vm::toggleClipPlay,
                            onSeek = vm::seekClip,
                            onStep = vm::stepClip,
                            onSelectTransfer = vm::setClipTransfer,
                            onSelectLook = vm::selectLook,
                            onExposure = vm::setPlayerExposure,
                            onWarmth = vm::setMonitorWarmth,
                            onExportMp4 = vm::openClipExportDialog,
                        )
                    }

                    state.exportDialogClip?.let { clip ->
                        ExportDialog(
                            subtitle = "${clip.displayName} · ${clip.uprightWidth}×${clip.uprightHeight}",
                            longEdge = maxOf(clip.width, clip.height),
                            settings = state.exportSettings,
                            stabilizeUnavailableReason = state.exportStabilizeUnavailableReason,
                            onChange = vm::changeExportSettings,
                            onExport = {
                                val settings = state.exportSettings.copy(stabilize = false)
                                vm.dismissClipExportDialog()
                                vm.exportClip(clip, settings)
                            },
                            onDismiss = vm::dismissClipExportDialog,
                        )
                    }

                    state.exportDialogTake?.let { take ->
                        ExportDialog(
                            take = take,
                            settings = state.exportSettings,
                            stabilizeUnavailableReason = state.exportStabilizeUnavailableReason,
                            stabilizeNote = state.exportStabilizeNote,
                            onChange = vm::changeExportSettings,
                            onExport = {
                                val settings = state.exportSettings
                                val canStab = state.exportStabilizeUnavailableReason == null
                                vm.dismissExportDialog()
                                vm.exportMp4(take, settings.copy(stabilize = settings.stabilize && canStab))
                            },
                            onDismiss = vm::dismissExportDialog,
                        )
                    }

                    if (state.showDiagnostics) {
                        DiagnosticsDialog(
                            reportText = state.diagnosticsText,
                            benchmarkRunning = state.benchmarkRunning,
                            benchmarkMBps = state.benchmarkMBps,
                            fuseBenchmarkMBps = state.fuseBenchmarkMBps,
                            onRunBenchmark = vm::runStorageBenchmark,
                            ssdLabel = state.ssdLabel,
                            ssdConnected = state.ssdConnected,
                            ssdBenchmarkRunning = state.ssdBenchmarkRunning,
                            ssdBenchmarkText = state.ssdBenchmarkText,
                            ssdLiveMBps = state.ssdLiveMBps,
                            ssdFallbackToPhone = state.ssdFallbackToPhone,
                            onSetSsdFallback = vm::setSsdFallbackToPhone,
                            onRunSsdBenchmark = vm::runSsdBenchmark,
                            onChooseSsd = ::chooseSsdFolder,
                            probeRunning = state.probeRunning,
                            darkProbeRunning = state.darkProbeRunning,
                            probeProgress = state.probeProgress,
                            probeStatus = state.probeStatus,
                            probeVerdicts = state.probeVerdicts,
                            probeBundleReady = state.probeBundleReady,
                            probeIncludeSampleDng = state.probeIncludeSampleDng,
                            onToggleProbeIncludeSampleDng = vm::setProbeIncludeSampleDng,
                            onRunOnboardingProbe = vm::runOnboardingProbe,
                            onCancelOnboardingProbe = vm::cancelOnboardingProbe,
                            onRunDarkFrameProbe = vm::runDarkFrameProbe,
                            onShareOnboardingBundle = {
                                vm.shareOnboardingBundleIntent()?.let { intent ->
                                    startActivity(android.content.Intent.createChooser(intent, "Share Onboarding Bundle"))
                                }
                            },
                            onShare = {
                                vm.shareDiagnosticsIntent()?.let { intent ->
                                    startActivity(android.content.Intent.createChooser(intent, "Share Diagnostics"))
                                }
                            },
                            onDismiss = vm::closeDiagnostics,
                        )
                    }
                }
            }
        }
    }

    private val orientationListener by lazy {
        object : OrientationEventListener(this, SensorManager.SENSOR_DELAY_UI) {
            override fun onOrientationChanged(degrees: Int) {
                if (degrees == ORIENTATION_UNKNOWN) return
                vm.deviceDegrees = ((degrees + 45) / 90 * 90) % 360
            }
        }
    }

    override fun onResume() {
        super.onResume()
        val rot = if (android.os.Build.VERSION.SDK_INT >= 30) {
            display?.rotation ?: Surface.ROTATION_0
        } else {
            @Suppress("DEPRECATION")
            (getSystemService(Context.WINDOW_SERVICE) as WindowManager).defaultDisplay.rotation
        }
        vm.deviceDegrees = ((4 - rot) % 4) * 90
        if (orientationListener.canDetectOrientation()) orientationListener.enable()
        hasCamera = hasPermission(Manifest.permission.CAMERA)
        hasAudio = hasPermission(Manifest.permission.RECORD_AUDIO)
        vm.onActivityResume(hasCamera)
    }

    override fun onPause() {
        orientationListener.disable()
        vm.onActivityPause()
        super.onPause()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if ((keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN) &&
            hasCamera && vm.ui.value.screen == AppScreen.CAPTURE
        ) {
            if (event?.repeatCount == 0) {
                vm.remoteRecord(fromGimbal = false)
            }
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun hasPermission(permission: String): Boolean =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED
}

@Composable
private fun rememberViewfinderTurns(): Int {
    val context = LocalContext.current
    fun currentTurns(): Int {
        val rot = if (android.os.Build.VERSION.SDK_INT >= 30) {
            context.display.rotation
        } else {
            @Suppress("DEPRECATION")
            (context.getSystemService(Context.WINDOW_SERVICE) as WindowManager).defaultDisplay.rotation
        }
        return (4 - rot) % 4
    }

    var turns by remember { mutableIntStateOf(currentTurns()) }
    DisposableEffect(context) {
        val dm = context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = Unit
            override fun onDisplayRemoved(displayId: Int) = Unit
            override fun onDisplayChanged(displayId: Int) {
                turns = currentTurns()
            }
        }
        dm.registerDisplayListener(listener, null)
        onDispose { dm.unregisterDisplayListener(listener) }
    }
    return turns
}

@Composable
private fun PermissionPrompt(onGrant: () -> Unit) {
    M3Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        Box(
            modifier = Modifier.fillMaxSize().safeDrawingPadding().padding(24.dp),
            contentAlignment = Alignment.Center,
        ) {
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Text("RawBoy Video", color = VideoColors.PaperWhite, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Text(
                    "Camera and microphone access are required to shoot RAW video with synced audio.",
                    color = VideoColors.AshMuted,
                    fontSize = 14.sp,
                )
                Spacer(Modifier.height(8.dp))
                ActionButton(label = "Grant Permissions", tone = ActionTone.PRIMARY, onClick = onGrant)
            }
        }
    }
}
