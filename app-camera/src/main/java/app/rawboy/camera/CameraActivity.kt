package app.rawboy.camera

import android.hardware.SensorManager
import android.Manifest
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiNetworkSuggestion
import android.os.Build
import android.os.Bundle
import android.os.PersistableBundle
import android.os.PowerManager
import android.provider.MediaStore
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.OrientationEventListener
import android.view.WindowManager
import androidx.activity.ComponentActivity
import app.rawboy.camera.i18n.tr
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.graphics.Color
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import app.rawboy.camera.qr.QrPayload
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.camera.ui.CameraScreen
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import app.rawboy.camera.gallery.PrivatePhotos

class CameraActivity : ComponentActivity() {
    private val viewModel: CameraViewModel by viewModels()

    private val permission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        viewModel.onPermission(granted)
    }

    /** Asked only when geotagging is turned on. Approximate location (coarse only) is enough too. */
    private val locationPermission = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { granted ->
        viewModel.onLocationPermission(granted.values.any { it })
    }

    /** Asked when video mode is first switched on; without it videos are silent. */
    private val audioPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        viewModel.onAudioPermission(granted)
    }

    /** Android's "add this network?" sheet for a Wi-Fi QR code; it saves the network itself, nothing comes back to us. */
    private val addWifi = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {}

    /**
     * The device's rotation sets each photo's orientation (even with auto-rotate off, when the UI stays portrait).
     * The UI turns with the window: the manifest's configChanges keep the activity, so the camera and the
     * viewfinder's GL view survive a turn.
     */
    private val orientation by lazy {
        object : OrientationEventListener(this, SensorManager.SENSOR_DELAY_UI) {
            override fun onOrientationChanged(degrees: Int) {
                viewModel.onTilt(degrees.takeIf { it != ORIENTATION_UNKNOWN })
                if (degrees == ORIENTATION_UNKNOWN) return
                viewModel.deviceDegrees = ((degrees + 45) / 90 * 90) % 360
            }
        }
    }

    /**
     * Opened from the lock screen (the power button's double press on a locked phone, with RawBoy Camera as the
     * default camera): shown over the lock screen, and closed when the screen turns off, so locking the phone
     * again doesn't leave it there. Viewing photos asks to unlock first.
     */
    private var overLockScreen = false

    /** Screen turned off while Camera2 was still reading a shot: close as soon as the raw is captured. */
    private var closeAfterCapture = false

    /**
     * Power pressed while the screensaver starts on sleep (charging, "When to start: while charging"): the phone dreams
     * instead of turning the screen off, so [PowerManager.isInteractive] stays true in [onStop]. The lock screen camera
     * closes on that too, but only if it was the lock screen camera when it left the screen ([stoppedOverLockScreen]):
     * a process frozen in the background gets the dream broadcasts late, after a new secure launch has already arrived
     * (as a late ACTION_SCREEN_OFF did in #116).
     */
    private var dreaming = false

    /** Stopped while it was the lock screen camera (by the dream, or by the passcode prompt), not started since. */
    private var stoppedOverLockScreen = false

    private val onDream = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            dreaming = intent.action == Intent.ACTION_DREAMING_STARTED
            if (dreaming && overLockScreen && stoppedOverLockScreen) closeWhenCaptured()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val hasCameraPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        onLaunch(intent, fresh = savedInstanceState == null, hasCameraPerm = hasCameraPerm)
        ContextCompat.registerReceiver(this, onDream, IntentFilter(Intent.ACTION_DREAMING_STARTED).apply { addAction(Intent.ACTION_DREAMING_STOPPED) }, ContextCompat.RECEIVER_NOT_EXPORTED)
        lifecycleScope.launch {
            viewModel.capturing.collect { count ->
                if (count == 0 && closeAfterCapture) finishAndRemoveTask()
            }
        }
        lifecycleScope.launch {
            // Dimmed for a long recording (ThermalLadder) or after a minute unused (IdlePolicy).
            combine(viewModel.dimScreen, viewModel.idleStage, viewModel.interval.dark) { dim, idle, dark ->
                // Black for a series in the night: as dark as the screen goes.
                if (dark) 0.01f else if (dim || idle >= IdlePolicy.Stage.DIM) 0.25f else WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            }.distinctUntilChanged()
                .collect { brightness ->
                    val attrs = window.attributes
                    attrs.screenBrightness = brightness
                    window.attributes = attrs
                }
        }
        lifecycleScope.launch {
            // The screen stays on while the camera is used; unused (IdlePolicy.SLEEP) the system's timeout applies.
            viewModel.idleStage.collect { idle ->
                if (idle == IdlePolicy.Stage.SLEEP) {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }
        }
        enableEdgeToEdge()
        setContent {
            MaterialTheme(colorScheme = CameraColors) {
                CameraScreen(
                    viewModel,
                    requestPermission = { permission.launch(Manifest.permission.CAMERA) },
                    requestLocation = {
                        locationPermission.launch(arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION))
                    },
                    requestAudio = { audioPermission.launch(Manifest.permission.RECORD_AUDIO) },
                    openPhoto = ::openPhoto,
                    shareMedia = ::shareMedia,
                    editInRawBoy = ::editInRawBoy,
                    openQr = ::openQr,
                    shareDeviceReport = ::shareDeviceReport,
                    shareTuningData = ::shareTuningData,
                )
            }
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            viewModel.onAudioPermission(true)
        }
        if (hasCameraPerm) {
            viewModel.onPermission(true)
        } else {
            permission.launch(Manifest.permission.CAMERA)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val hasCameraPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
        onLaunch(intent, fresh = true, hasCameraPerm = hasCameraPerm)
    }

    private fun onLaunch(intent: Intent?, fresh: Boolean, hasCameraPerm: Boolean) {
        closeAfterCapture = false
        stoppedOverLockScreen = false
        val action = intent?.action
        val secure = action == MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA_SECURE
        val powerLaunch = secure || action == MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA
        val streetShortcut = action == ACTION_STREET
        if (fresh) {
            when {
                streetShortcut -> viewModel.setStreetSession(true)
                powerLaunch && viewModel.settings.value.streetOnPowerLaunch -> viewModel.setStreetSession(true)
                else -> viewModel.setStreetSession(false)
            }
            if (powerLaunch) {
                viewModel.openForPhoto()
                viewModel.applyPowerLaunchCamera()
            }
        }
        val source = when {
            streetShortcut -> "street-shortcut"
            secure -> "power-secure"
            powerLaunch -> "power"
            else -> "main"
        }
        StartupTrace.beginLaunch(source, viewModel.isStreetActive)
        // Start camera HAL power-up and LUT preload immediately before Compose layout and EGL context creation.
        viewModel.prewarm(hasCameraPerm)
        // The secure action on an unlocked phone (Settings' "Lock screen camera" choice) is an ordinary launch.
        overLockScreen = secure && getSystemService(KeyguardManager::class.java).isKeyguardLocked
        // Only the secure launch shows over the lock screen. The manifest allows it for every launch (a secure launch
        // into an existing camera then shows reliably), so an ordinary one, or one recreated in its task after the
        // process died, turns it off here.
        setShowWhenLocked(secure)
        setTurnScreenOn(secure)
        viewModel.setLockScreenSession(overLockScreen, fresh)
    }

    /**
     * Closes the lock screen camera task, waiting only if Camera2 is still reading a shot just taken (the JPEG develop
     * continues in [SaveService] after this activity finishes).
     */
    private fun closeWhenCaptured() {
        if (viewModel.capturing.value == 0) finishAndRemoveTask() else closeAfterCapture = true
    }

    /**
     * Another app (photo viewer, browser, dialler, Wi-Fi settings) in its own task: in the camera's task it was what a
     * later lock screen launch brought back, and it can't show over the lock screen.
     */
    private fun startOutside(intent: Intent) = startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))

    /** Opens a photo or video in the phone's external viewer, after unlocking when over the lock screen. */
    private fun openPhoto(uri: Uri, mime: String) = whenUnlocked {
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(PrivatePhotos.shared(this, uri), mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        runCatching { startOutside(intent) }
    }

    /** Opens the Android share sheet for one or more gallery items, after unlocking when over the lock screen. */
    private fun shareMedia(uris: List<Uri>, mime: String) = whenUnlocked {
        if (uris.isEmpty()) return@whenUnlocked
        val files = uris.map { PrivatePhotos.shared(this, it) }
        val send = if (uris.size == 1) {
            Intent(Intent.ACTION_SEND)
                .setType(mime)
                .putExtra(Intent.EXTRA_STREAM, files.first())
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        } else {
            Intent(Intent.ACTION_SEND_MULTIPLE)
                .setType(mime)
                .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(files))
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        runCatching { startOutside(Intent.createChooser(send, null)) }
    }

    /** Hands a gallery photo or DNG to RawBoy Pro for editing, after unlocking when over the lock screen. */
    private fun editInRawBoy(uri: Uri, mime: String) = whenUnlocked {
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(PrivatePhotos.shared(this, uri), mime)
            .setPackage(app.rawboy.camera.gallery.GalleryStore.RAWBOY_PRO_PACKAGE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        runCatching { startOutside(intent) }
    }

    /**
     * Settings › Share device report: the system share sheet with the report's text file (after unlocking when the
     * camera is over the lock screen). The report goes only where the user sends it.
     */
    private fun shareDeviceReport() = whenUnlocked {
        lifecycleScope.launch {
            val uri = runCatching { viewModel.writeDeviceReport() }.getOrElse {
                Log.w("RawBoyCamera", "device report", it)
                viewModel.showMessage(tr("Could not make the device report"))
                return@launch
            }
            val send = Intent(Intent.ACTION_SEND)
                .setType("text/plain")
                .putExtra(Intent.EXTRA_STREAM, uri)
                .putExtra(Intent.EXTRA_SUBJECT, "RawBoy Camera device report")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // The chooser's preview and the receiving app read the file through this grant.
            send.clipData = ClipData.newRawUri(null, uri)
            runCatching { startOutside(Intent.createChooser(send, tr("Share device report"))) }
                .onFailure { viewModel.showMessage(tr("No app to share the report with")) }
        }
    }

    /**
     * Settings › Share tuning data: the share sheet with [CameraViewModel.writeTuningBundle]'s zip (after unlocking
     * when the camera is over the lock screen). It goes only where the user sends it.
     */
    private fun shareTuningData() = whenUnlocked {
        lifecycleScope.launch {
            val uri = runCatching { viewModel.writeTuningBundle() }.getOrElse {
                Log.w("RawBoyCamera", "tuning data", it)
                viewModel.showMessage(tr("Could not make the tuning data file"))
                return@launch
            }
            val send = Intent(Intent.ACTION_SEND)
                .setType("application/zip")
                .putExtra(Intent.EXTRA_STREAM, uri)
                .putExtra(Intent.EXTRA_SUBJECT, "RawBoy Camera tuning data")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            send.clipData = ClipData.newRawUri(null, uri)
            runCatching { startOutside(Intent.createChooser(send, tr("Share tuning data"))) }
                .onFailure { viewModel.showMessage(tr("No app to share the file with")) }
        }
    }

    /**
     * The viewfinder's QR chip: opens the link (or mail, call, message, map), offers to join the Wi-Fi network, or
     * copies the text. Anything that leaves the camera asks to unlock first, so a locked phone can't be used to
     * open a link.
     */
    private fun openQr(code: QrPayload) {
        when (code) {
            is QrPayload.Text -> copy("QR code", code.text)
            is QrPayload.Link -> whenUnlocked {
                val intent = Intent(Intent.ACTION_VIEW, Uri.parse(code.url)).addCategory(Intent.CATEGORY_BROWSABLE)
                if (runCatching { startOutside(intent) }.isFailure) copy("Link", code.url)
            }
            is QrPayload.Action -> whenUnlocked {
                val uri = Uri.parse(code.uri)
                val intent = when (uri.scheme) {
                    "tel" -> Intent(Intent.ACTION_DIAL, uri) // the dialler with the number, never a call straight away
                    "smsto" -> Intent(Intent.ACTION_SENDTO, uri).apply { code.body?.let { putExtra("sms_body", it) } }
                    else -> Intent(Intent.ACTION_VIEW, uri)
                }
                if (runCatching { startOutside(intent) }.isFailure) copy("QR code", code.text)
            }
            is QrPayload.Wifi -> whenUnlocked { joinWifi(code) }
        }
    }

    /**
     * Android 11+: the system sheet that adds the network (apps can't join one themselves since Android 10). WEP,
     * which that sheet doesn't take, and older Android: the password is copied and Wi-Fi settings open.
     */
    private fun joinWifi(w: QrPayload.Wifi) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val suggestion = runCatching {
                WifiNetworkSuggestion.Builder().setSsid(w.ssid).setIsHiddenSsid(w.hidden).apply {
                    when (w.security) {
                        "" -> Unit
                        "WPA" -> setWpa2Passphrase(requireNotNull(w.password))
                        "SAE" -> setWpa3Passphrase(requireNotNull(w.password))
                        else -> error("${w.security} networks can't be suggested")
                    }
                }.build() // also throws for a passphrase of the wrong length
            }.getOrNull()
            if (suggestion != null) {
                val intent = Intent(Settings.ACTION_WIFI_ADD_NETWORKS)
                    .putParcelableArrayListExtra(Settings.EXTRA_WIFI_NETWORK_LIST, arrayListOf(suggestion))
                if (runCatching { addWifi.launch(intent) }.isSuccess) return
            }
        }
        w.password?.let { copy("Wi-Fi password", it, sensitive = true) }
        viewModel.showMessage(if (w.password != null) tr("Password copied: choose %s in Wi-Fi settings", w.ssid) else tr("Choose %s in Wi-Fi settings", w.ssid))
        runCatching { startOutside(Intent(Settings.ACTION_WIFI_SETTINGS)) }
    }

    private fun copy(label: String, text: String, sensitive: Boolean = false) {
        val clip = ClipData.newPlainText(label, text)
        if (sensitive && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            // Kept out of the clipboard preview Android shows.
            clip.description.extras = PersistableBundle().apply { putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true) }
        }
        getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        // Android 13+ confirms copies itself.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) viewModel.showMessage(tr("Copied"))
    }

    /** Runs [action] now, or after the user unlocks the phone when the camera is over the lock screen. */
    private fun whenUnlocked(action: () -> Unit) {
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (!keyguard.isKeyguardLocked) {
            leaveLockScreen()
            action()
            return
        }
        keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
            override fun onDismissSucceeded() {
                leaveLockScreen()
                action()
            }
        })
    }

    /** Unlocked: from now on an ordinary camera, which stays open in the background. */
    private fun leaveLockScreen() {
        if (!overLockScreen) return
        overLockScreen = false
    }

    /** Volume up / down take a photo (one per press; holding doesn't repeat), as in Google Camera. */
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (isVolumeKey(keyCode) && !viewModel.settingsOpen) {
            if (event.repeatCount == 0) viewModel.remoteShutter(fromGimbal = false)
            return true // consumed: no volume panel
        }
        return super.onKeyDown(keyCode, event)
    }

    /** Any touch or key is use of the camera ([IdlePolicy]). */
    override fun dispatchTouchEvent(ev: MotionEvent): Boolean {
        viewModel.onUserActivity()
        // A series' screen stays lit for a while after a touch.
        if (ev.actionMasked == MotionEvent.ACTION_DOWN) viewModel.interval.keepLight()
        return super.dispatchTouchEvent(ev)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        viewModel.onUserActivity()
        return super.dispatchKeyEvent(event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        if (isVolumeKey(keyCode) && !viewModel.settingsOpen) true else super.onKeyUp(keyCode, event)

    private fun isVolumeKey(keyCode: Int) = keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN

    override fun onResume() {
        super.onResume()
        if (getSystemService(PowerManager::class.java).isInteractive) closeAfterCapture = false
        orientation.enable()
        viewModel.onResume()
    }

    override fun onPause() {
        orientation.disable()
        viewModel.onPause()
        super.onPause()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) viewModel.onLowMemory()
    }

    /**
     * Over the lock screen, only the screen turning off closes the camera, so it can't be left there for the next
     * person. Finishing on any stop also closed it during the unlock and left a black screen after the passcode.
     */
    override fun onStop() {
        super.onStop()
        if (isChangingConfigurations) return
        if (!overLockScreen) {
            // An ordinary camera (or one unlocked since) mustn't come back over the lock screen when the phone wakes,
            // with the last photo's thumbnail. Hidden anyway once stopped; a secure launch turns it on in onLaunch.
            setShowWhenLocked(false)
            setTurnScreenOn(false)
        } else if (dreaming || !getSystemService(PowerManager::class.java).isInteractive) {
            closeWhenCaptured()
        } else {
            stoppedOverLockScreen = true // the dream may start just after: onDream closes it then
        }
    }

    override fun onDestroy() {
        unregisterReceiver(onDream)
        super.onDestroy()
    }

    /** Unlocked while it was open: from now on an ordinary camera. */
    override fun onStart() {
        super.onStart()
        stoppedOverLockScreen = false
        if (overLockScreen && !getSystemService(KeyguardManager::class.java).isKeyguardLocked) leaveLockScreen()
    }

    companion object {
        /** Intent action used by the Street home-screen shortcut and Quick Settings tile. */
        const val ACTION_STREET = "app.rawboy.camera.ACTION_STREET"
    }
}

// Neutral greys in place of Material's default purple-tinted containers (slider tracks, the selected filter chip, the
// look menu and the Settings sheet): nothing but the amber accent carries colour next to the viewfinder.
private val CameraColors = darkColorScheme(
    primary = CameraAccent,
    onPrimary = Color(0xFF2B1700),
    secondary = Color(0xFF80CBC4),
    secondaryContainer = Color(0xFF3A3A3C),
    onSecondaryContainer = Color(0xFFECECEC),
    surface = Color(0xFF1B1B1B),
    onSurface = Color(0xFFECECEC),
    onBackground = Color(0xFFECECEC),
    surfaceVariant = Color(0xFF3A3A3C),
    onSurfaceVariant = Color(0xFFB4B4BA),
    surfaceContainerLowest = Color(0xFF0E0E0F),
    surfaceContainerLow = Color(0xFF1B1B1C),
    surfaceContainer = Color(0xFF1F1F21),
    surfaceContainerHigh = Color(0xFF262628),
    surfaceContainerHighest = Color(0xFF303032),
    outline = Color(0xFF8A8A90),
    outlineVariant = Color(0xFF3A3A3C),
    background = Color(0xFF000000),
)
