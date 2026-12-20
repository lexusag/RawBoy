package app.rawboy.camera.share

import android.content.Context
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.provider.OpenableColumns
import android.util.Log
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.i18n.tr
import app.rawboy.share.ShareFile
import app.rawboy.share.ShareTake
import app.rawboy.share.TransferPage
import app.rawboy.share.TransferRules
import app.rawboy.share.TransferServer
import java.io.FileInputStream
import java.io.InputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Gallery › Select › Wi-Fi: serves the selected photos, RAWs and videos to a browser on the same network (the engine's
 * read-only [TransferServer], as RawBoy Video's Send to PC) with a QR code for the address. Files are read from
 * MediaStore where they are: nothing is copied, moved or deleted. Sharing stops when the screen is left, or after
 * [IDLE_TIMEOUT_MS] without a request or a download.
 */
class WifiShareSession(private val context: Context) {
    data class State(
        val running: Boolean = false,
        /** What to type or scan on the other device; null while starting, stopped or without a local network. */
        val url: String? = null,
        val itemCount: Int = 0,
        val totalBytes: Long = 0,
        val currentFile: String? = null,
        val currentFraction: Float = 0f,
        val activeDownloads: Int = 0,
        val sentBytes: Long = 0,
        /** Why it is not running (no network, idle stop, error); null otherwise. */
        val notice: String? = null,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Any()
    @Volatile private var server: TransferServer? = null
    private var startJob: Job? = null
    private var watchdog: Job? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val inFlight = ConcurrentHashMap<String, Pair<Long, Long>>()
    @Volatile private var lastActivityMs = 0L
    @Volatile private var catalog: List<ShareTake> = emptyList()

    /** Starts sharing [items]. Does nothing if already running. */
    fun start(items: List<GalleryItemGroup>) {
        synchronized(lock) {
            if (server != null || startJob?.isActive == true) return
            active += this
            startJob = scope.launch(Dispatchers.IO) {
                val host = TransferRules.pickHost(localAddresses())
                if (!isActive) return@launch
                if (host == null) {
                    _state.value = State(notice = tr("Not on a local network. Join the same Wi-Fi as the other device, or turn on the phone's hotspot and join it from there."))
                    return@launch
                }
                val built = buildCatalog(items)
                if (!isActive) return@launch
                catalog = built
                val token = TransferRules.newToken()
                val srv = TransferServer(token, { catalog }, object : TransferServer.Listener {
                    override fun onRequest() { lastActivityMs = System.currentTimeMillis() }
                    override fun onProgress(name: String, sent: Long, total: Long, done: Boolean) {
                        lastActivityMs = System.currentTimeMillis()
                        if (done) inFlight.remove(name) else inFlight[name] = sent to total
                        val shown = if (!done) name to (sent to total) else inFlight.entries.firstOrNull()?.let { it.key to it.value }
                        _state.update {
                            it.copy(
                                currentFile = shown?.first,
                                currentFraction = shown?.second?.let { (s, t) -> if (t <= 0) 0f else (s.toDouble() / t).toFloat() } ?: 0f,
                                activeDownloads = server?.activeTransfers ?: 0,
                                sentBytes = server?.bytesSent ?: it.sentBytes,
                            )
                        }
                    }
                }, TransferPage.Text.CAMERA)
                val port = runCatching { srv.start(bindHost = host) }.getOrElse {
                    Log.w(TAG, "cannot listen", it)
                    if (isActive) _state.value = State(notice = tr("Could not start sharing: %s", it.message ?: "unknown error"))
                    return@launch
                }
                synchronized(lock) {
                    if (!isActive) {
                        srv.stop()
                        return@launch
                    }
                    server = srv
                    lastActivityMs = System.currentTimeMillis()
                    val url = TransferRules.url(host, port, token)
                    acquireLocks()
                    WifiShareService.start(context, TransferRules.displayUrl(url))
                    _state.value = State(
                        running = true,
                        url = url,
                        itemCount = built.size,
                        totalBytes = built.sumOf { t -> t.files.sumOf { it.length } },
                    )
                    watchdog = scope.launch {
                        while (isActive) {
                            delay(WATCH_MS)
                            if (TransferRules.idleExpired(System.currentTimeMillis(), lastActivityMs, srv.activeTransfers, IDLE_TIMEOUT_MS)) {
                                stop(tr("Stopped sharing after 10 minutes without use."))
                                break
                            }
                        }
                    }
                }
            }
        }
    }

    fun stop(notice: String? = null) {
        synchronized(lock) {
            startJob?.cancel()
            startJob = null
            watchdog?.cancel()
            watchdog = null
            server?.stop()
            server = null
            inFlight.clear()
            WifiShareService.stop(context)
            releaseLocks()
            active -= this
            _state.value = State(notice = notice)
        }
    }

    /** Stops for good (the screen is gone): also ends the session's coroutines. */
    fun close() {
        stop()
        scope.cancel()
    }

    private fun acquireLocks() {
        val app = context.applicationContext
        runCatching {
            wifiLock = (app.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "RawBoyCamera:share").apply {
                    setReferenceCounted(false); acquire()
                }
        }
        runCatching {
            wakeLock = (app.getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RawBoyCamera:share").apply {
                    setReferenceCounted(false); acquire(WAKE_LOCK_MS)
                }
        }
    }

    private fun releaseLocks() {
        runCatching { wifiLock?.takeIf { it.isHeld }?.release() }
        runCatching { wakeLock?.takeIf { it.isHeld }?.release() }
        wifiLock = null
        wakeLock = null
    }

    private fun buildCatalog(items: List<GalleryItemGroup>): List<ShareTake> {
        val titles = WifiShareRules.titles(items.map { it.primary.displayName })
        return items.mapIndexedNotNull { i, item ->
            val entries = listOfNotNull(item.primary, item.raw?.takeIf { it.id != item.primary.id })
            val used = HashSet<String>()
            val files = entries.mapNotNull { e ->
                val uri = Uri.parse(e.id)
                val size = sizeOf(uri)
                if (size <= 0) return@mapNotNull null
                val fileName = WifiShareRules.uniqueName(e.displayName, used)
                object : ShareFile {
                    override val name = fileName
                    override val length = size
                    override fun open(offset: Long): InputStream = openAt(uri, offset)
                }
            }
            if (files.isEmpty()) null else ShareTake(titles[i], subtitle(item), files)
        }
    }

    private fun sizeOf(uri: Uri): Long {
        runCatching {
            context.contentResolver.openAssetFileDescriptor(uri, "r")?.use { if (it.length > 0) return it.length }
        }
        return runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) it.getLong(0) else 0L
            } ?: 0L
        }.getOrDefault(0L)
    }

    private fun openAt(uri: Uri, offset: Long): InputStream {
        val afd = context.contentResolver.openAssetFileDescriptor(uri, "r") ?: throw java.io.FileNotFoundException(uri.toString())
        val stream = try {
            afd.createInputStream()
        } catch (t: Throwable) {
            runCatching { afd.close() }
            throw t
        }
        try {
            // MediaStore files are plain files: seek by channel (an asset's data may start past 0, hence startOffset).
            if (offset > 0 && stream is FileInputStream) stream.channel.position(afd.startOffset + offset)
            else if (offset > 0) stream.skip(offset)
            return stream
        } catch (t: Throwable) {
            runCatching { stream.close() }
            throw t
        }
    }

    private fun subtitle(item: GalleryItemGroup): String {
        val date = SimpleDateFormat("d MMM yyyy, HH:mm", Locale.US).format(Date(item.dateAddedSeconds * 1000))
        val kind = when {
            item.primary.isVideo -> "video"
            item.raw != null && item.raw.id != item.primary.id -> "photo + RAW"
            item.primary.isRaw -> "RAW"
            else -> "photo"
        }
        return "$date · $kind"
    }

    companion object {
        private const val TAG = "RawBoyWifiShare"
        const val IDLE_TIMEOUT_MS = 10 * 60 * 1000L
        private const val WATCH_MS = 20_000L
        private const val WAKE_LOCK_MS = 2 * 60 * 60 * 1000L

        private val active = java.util.Collections.synchronizedSet(HashSet<WifiShareSession>())

        /** The service's timeout hook: stops every running session. */
        fun stopAll() = synchronized(active) { active.toList() }.forEach { it.stop(null) }

        /** Private IPv4 addresses of the phone's up interfaces. */
        fun localAddresses(): List<TransferRules.Candidate> = runCatching {
            NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }.flatMap { ni ->
                ni.inetAddresses.toList().filterIsInstance<Inet4Address>()
                    .map { TransferRules.Candidate(ni.name, it.hostAddress ?: "") }
            }
        }.getOrDefault(emptyList())
    }
}
