package app.rawboy.video.transfer

import android.content.Context
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.util.Log
import app.rawboy.share.ShareFile
import app.rawboy.share.ShareTake
import app.rawboy.share.TransferRules
import app.rawboy.share.TransferServer
import app.rawboy.video.capture.SsdStore
import app.rawboy.video.capture.TakeSummary
import app.rawboy.video.playback.StabilizedMp4Exporter
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import java.io.InputStream
import java.net.Inet4Address
import java.net.NetworkInterface
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Send to PC: shares the RAW takes (on the phone and on the SSD) over the local network through a [TransferServer],
 * only while the Send to PC screen is open. The takes stay where they are (no second copy, no extra storage) and
 * nothing is deleted or moved. A Wi-Fi lock and a wake lock keep the transfer fast if the screen dims; both go when
 * sharing stops, which also happens by itself after [IDLE_TIMEOUT_MS] without a request or a download.
 */
class TransferSession(
    private val context: Context,
    private val ssdStore: SsdStore,
    private val scope: CoroutineScope,
) {
    data class State(
        val running: Boolean = false,
        /** What to type or scan on the PC; null while stopped or when the phone has no local network. */
        val url: String? = null,
        val takeCount: Int = 0,
        val totalBytes: Long = 0,
        /** Name and progress of the file going out now. */
        val currentFile: String? = null,
        val currentFraction: Float = 0f,
        val activeDownloads: Int = 0,
        val sentBytes: Long = 0,
        /** Why it is not running (no network, stopped after idling, error); null otherwise. */
        val notice: String? = null,
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()

    private val lock = Any()
    @Volatile private var server: TransferServer? = null
    private var startJob: Job? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var watchdog: Job? = null
    private val inFlight = java.util.concurrent.ConcurrentHashMap<String, Pair<Long, Long>>()
    @Volatile private var lastActivityMs = 0L
    @Volatile private var catalog: List<ShareTake> = emptyList()

    /** Starts sharing [takes] (phone and drive). Safe to call again: it only refreshes the list while running. */
    fun start(takes: List<TakeSummary>) {
        synchronized(lock) {
            if (server != null) { update(takes); return }
            if (startJob?.isActive == true) return
            startJob = scope.launch(Dispatchers.IO) {
                val host = TransferRules.pickHost(localAddresses())
                if (!isActive) return@launch
                if (host == null) {
                    _state.value = State(notice = "Not on a local network. Join the same Wi-Fi as the PC, or turn on the phone's hotspot and join it from the PC.")
                    return@launch
                }
                val built = buildCatalog(takes)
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
                })
                val port = runCatching { srv.start(bindHost = host) }.getOrElse {
                    Log.w(TAG, "cannot listen", it)
                    if (isActive) _state.value = State(notice = "Could not start the transfer server: ${it.message ?: "unknown error"}")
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
                    TransferService.start(context, TransferRules.displayUrl(url))
                    _state.value = State(
                        running = true,
                        url = url,
                        takeCount = built.size,
                        totalBytes = built.sumOf { t -> t.files.sumOf { it.length } },
                    )
                    watchdog = scope.launch {
                        while (isActive) {
                            delay(WATCH_MS)
                            if (TransferRules.idleExpired(System.currentTimeMillis(), lastActivityMs, srv.activeTransfers, IDLE_TIMEOUT_MS)) {
                                stop("Stopped sharing after 10 minutes without use.")
                                break
                            }
                        }
                    }
                }
            }
        }
    }

    /** Re-reads the list (a take was deleted or copied meanwhile). */
    fun update(takes: List<TakeSummary>) {
        if (server == null) return
        scope.launch(Dispatchers.IO) {
            val built = buildCatalog(takes)
            if (server == null) return@launch
            catalog = built
            _state.update { s -> s.copy(takeCount = built.size, totalBytes = built.sumOf { t -> t.files.sumOf { it.length } }) }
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
            TransferService.stop(context)
            releaseLocks()
            _state.value = State(notice = notice)
        }
    }

    private fun acquireLocks() {
        val app = context.applicationContext
        runCatching {
            wifiLock = (app.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "RawBoyVideo:transfer").apply {
                    setReferenceCounted(false); acquire()
                }
        }
        runCatching {
            wakeLock = (app.getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "RawBoyVideo:transfer").apply {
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

    private fun buildCatalog(takes: List<TakeSummary>): List<ShareTake> = takes.distinctBy { it.id }.mapNotNull { take ->
        val files = if (take.ssd != null) driveFiles(take) else phoneFiles(take)
        if (files.isEmpty()) null else ShareTake(take.id, subtitle(take), files)
    }

    private fun phoneFiles(take: TakeSummary): List<ShareFile> = listOfNotNull(
        take.rbrawFile to "rbraw",
        take.wavFile?.let { it to "wav" },
        File(take.dir, "take.json") to "json",
        StabilizedMp4Exporter.motionFile(take) to "motion",
    ).filter { (f, _) -> f.isFile && f.length() > 0 }.map { (f, ext) -> LocalShareFile(f, "${take.id}.$ext") }

    private fun driveFiles(take: TakeSummary): List<ShareFile> {
        val ssd = take.ssd ?: return emptyList()
        return listOfNotNull(
            ssd.rbrawUri to "rbraw",
            ssd.wavUri?.let { it to "wav" },
            ssd.jsonUri?.let { it to "json" },
            ssd.motionUri?.let { it to "motion" },
        ).mapNotNull { (uri, ext) ->
            val size = ssdStore.sizeOf(uri)
            if (size <= 0) null else object : ShareFile {
                override val name = "${take.id}.$ext"
                override val length = size
                override fun open(offset: Long): InputStream = ssdStore.openAt(uri, offset)
            }
        }
    }

    private fun subtitle(take: TakeSummary): String {
        val date = SimpleDateFormat("d MMM yyyy, HH:mm", Locale.US).format(Date(take.createdMs))
        val size = if (take.width > 0) " · ${take.width}×${take.height} · ${take.targetFps} fps" else ""
        val where = if (take.onSsd) " · on the SSD" else ""
        return "$date · ${take.lensLabel}$size · ${String.format(Locale.US, "%.1f", take.durationSec)} s$where"
    }

    private class LocalShareFile(private val file: File, override val name: String) : ShareFile {
        override val length: Long = file.length()
        override fun open(offset: Long): InputStream {
            val s = FileInputStream(file)
            if (offset > 0) s.channel.position(offset)
            return s
        }
    }

    companion object {
        private const val TAG = "RawBoyTransfer"
        const val IDLE_TIMEOUT_MS = 10 * 60 * 1000L
        private const val WATCH_MS = 20_000L
        private const val WAKE_LOCK_MS = 2 * 60 * 60 * 1000L

        /** Private IPv4 addresses of the phone's up interfaces. */
        fun localAddresses(): List<TransferRules.Candidate> = runCatching {
            NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }.flatMap { ni ->
                ni.inetAddresses.toList().filterIsInstance<Inet4Address>()
                    .map { TransferRules.Candidate(ni.name, it.hostAddress ?: "") }
            }
        }.getOrDefault(emptyList())
    }
}
