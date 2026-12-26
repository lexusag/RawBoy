package app.rawboy.gimbal

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.BluetoothStatusCodes
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import android.util.Log
import java.util.UUID

/**
 * The Bluetooth LE connection to a DJI Osmo Mobile: finds it, connects, reports what it sends ([onData]) and writes
 * frames to it. No pairing in the phone's settings is needed. While [start]ed it keeps trying: a gimbal known by its
 * [start] address is listened for and waited for by turns, otherwise the nearest one is searched for.
 *
 * Listening matters for a known one too: an address alone doesn't say of which kind it is (public or random), Android
 * knows that only for devices it has heard since Bluetooth started, and calls of the wrong kind are never answered.
 *
 * Everything runs on [handler]'s thread, the callbacks too. The caller holds the Bluetooth permissions.
 */
@SuppressLint("MissingPermission")
class GimbalLink(private val context: Context, private val handler: Handler) {
    /** Connected and ready for [write]: the gimbal's address and name. */
    var onReady: (address: String, name: String) -> Unit = { _, _ -> }
    var onLost: () -> Unit = {}
    var onData: (ByteArray) -> Unit = {}

    var ready = false
        private set

    private var readySince = 0L

    private val manager = context.getSystemService(BluetoothManager::class.java)
    private var wanted = false
    private var address: String? = null
    private var name = ""
    private var gatt: BluetoothGatt? = null
    private var out: BluetoothGattCharacteristic? = null
    /** The services were asked for: once per connection, though the phone reports the MTU twice (its own request and ours). */
    private var discovering = false
    private var scanning = false
    /** The likeliest gimbal heard in this search. */
    private var nearest: ScanResult? = null
    /** Gimbals heard in this search that aren't the known one. */
    private val others = HashSet<String>()
    private var retryMs = FIRST_RETRY_MS
    /** What the next try for a known gimbal is: to listen for it (a second, if it is on), else to wait for it. */
    private var listenNext = true
    private var writing = false
    private var writeSince = 0L

    fun start(known: String?) {
        if (wanted) return
        wanted = true
        address = known
        retryMs = FIRST_RETRY_MS
        listenNext = true
        connectOrSearch()
    }

    fun stop() {
        wanted = false
        handler.removeCallbacks(retry)
        handler.removeCallbacks(timeout)
        endSearch()
        close()
    }

    private val retry = Runnable { if (wanted) connectOrSearch() }
    private val timeout = Runnable {
        Log.i(TAG, "no answer from the gimbal")
        failed()
    }

    private fun connectOrSearch() {
        close()
        val adapter = manager?.adapter
        if (adapter == null || !adapter.isEnabled) {
            again()
            return
        }
        val known = address
        try {
            // Waiting finds one that announces nothing because this phone still holds it (our other app lets go late).
            val listen = known == null || listenNext
            listenNext = !listen
            if (listen) search() else connect(adapter.getRemoteDevice(known), patient = true)
        } catch (e: Exception) { // a permission taken away, a bad address, Bluetooth going off
            Log.w(TAG, "could not reach the gimbal", e)
            again()
        }
    }

    private fun again() {
        if (!wanted) return
        handler.removeCallbacks(retry)
        handler.postDelayed(retry, retryMs)
        retryMs = (retryMs * 2).coerceAtMost(LAST_RETRY_MS)
    }

    private fun failed() {
        val had = ready
        close()
        if (had) onLost()
        again()
    }

    // ---- Search ----

    private fun search() {
        val scanner = manager?.adapter?.bluetoothLeScanner ?: return again()
        nearest = null
        others.clear()
        scanning = true
        // No filter: the gimbal's service isn't always in what it announces, its name is.
        scanner.startScan(null, ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build(), scan)
        handler.postDelayed(searched, SEARCH_MS)
    }

    private val searched = Runnable {
        endSearch()
        val found = nearest
        if (found == null) {
            // A known one not heard: wait for it at once, so that one switched on now is noticed.
            if (address != null && wanted) connectOrSearch() else again()
        } else {
            name = nameOf(found)
            Log.i(TAG, "found $name (${found.rssi} dBm)")
            try {
                connect(found.device, patient = false)
            } catch (e: Exception) {
                Log.w(TAG, "could not connect", e)
                again()
            }
        }
    }

    private fun endSearch() {
        handler.removeCallbacks(searched)
        if (!scanning) return
        scanning = false
        runCatching { manager?.adapter?.bluetoothLeScanner?.stopScan(scan) }
    }

    /** Called on the main thread: Android has no scan callback handler. */
    private val scan = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            handler.post {
                val likely = result.scanRecord?.serviceUuids?.any { it.uuid == SERVICE } == true || isGimbalName(nameOf(result))
                if (!scanning) return@post
                val known = address
                if (known != null) {
                    // Only the one we know, and at once.
                    if (result.device.address != known) {
                        if (likely && others.add(result.device.address)) Log.i(TAG, "another gimbal: ${nameOf(result)} (${result.rssi} dBm)")
                        return@post
                    }
                    nearest = result
                    handler.removeCallbacks(searched)
                    searched.run()
                } else if (likely && result.rssi > (nearest?.rssi ?: Int.MIN_VALUE)) {
                    nearest = result
                }
            }
        }

        override fun onScanFailed(errorCode: Int) {
            Log.w(TAG, "scan failed: $errorCode")
        }
    }

    private fun nameOf(r: ScanResult): String = r.scanRecord?.deviceName ?: runCatching { r.device.name }.getOrNull() ?: ""

    // ---- Connection ----

    /** [patient]: Android waits for the gimbal, at little cost, for [PATIENT_MS]; otherwise it must answer soon. */
    private fun connect(device: BluetoothDevice, patient: Boolean) {
        gatt = device.connectGatt(
            context, patient, callback, BluetoothDevice.TRANSPORT_LE, BluetoothDevice.PHY_LE_1M_MASK, handler,
        )
        if (gatt == null) return again()
        handler.postDelayed(timeout, if (patient) PATIENT_MS else TIMEOUT_MS)
    }

    private fun close() {
        handler.removeCallbacks(timeout)
        ready = false
        out = null
        discovering = false
        writing = false
        val g = gatt ?: return
        gatt = null
        runCatching { g.disconnect() }
        runCatching { g.close() }
    }

    private val callback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, state: Int) {
            if (g !== gatt) return
            val held = if (ready) ", after ${(SystemClock.uptimeMillis() - readySince) / 1000} s" else ""
            Log.i(TAG, "connection state $state, status $status$held")
            if (state == BluetoothProfile.STATE_CONNECTED) {
                handler.removeCallbacks(timeout)
                handler.postDelayed(timeout, TIMEOUT_MS)
                // Long enough for the gimbal's reports in one piece.
                if (!g.requestMtu(MTU)) discover(g)
            } else if (state == BluetoothProfile.STATE_DISCONNECTED) {
                failed()
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            if (g === gatt) discover(g)
        }

        private fun discover(g: BluetoothGatt) {
            if (discovering) return
            discovering = true
            if (!g.discoverServices()) failed()
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            // A second report would switch the notifications on while the first switch is still on its way, which is refused.
            if (g !== gatt || out != null) return
            val service = g.getService(SERVICE)
            val reports = service?.getCharacteristic(REPORTS)
            val commands = service?.getCharacteristic(COMMANDS)
            val switch = reports?.getDescriptor(SWITCH)
            if (reports == null || commands == null || switch == null) {
                Log.w(TAG, "not a gimbal we know (status $status)")
                failed()
                return
            }
            out = commands
            g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH)
            g.setCharacteristicNotification(reports, true)
            if (!switchOn(g, switch)) failed()
        }

        override fun onDescriptorWrite(g: BluetoothGatt, d: BluetoothGattDescriptor, status: Int) {
            if (g !== gatt || ready) return
            if (status != BluetoothGatt.GATT_SUCCESS) {
                failed()
                return
            }
            handler.removeCallbacks(timeout)
            ready = true
            readySince = SystemClock.uptimeMillis()
            retryMs = FIRST_RETRY_MS
            val device = g.device
            address = device.address
            runCatching { device.name }.getOrNull()?.takeIf { it.isNotBlank() }?.let { name = it }
            Log.i(TAG, "connected to $name")
            onReady(device.address, name.ifBlank { "Osmo Mobile" })
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, c: BluetoothGattCharacteristic, status: Int) {
            if (g === gatt) writing = false
        }

        @Deprecated("Android 12 and older")
        @Suppress("DEPRECATION")
        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU && g === gatt) c.value?.let { onData(it) }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, c: BluetoothGattCharacteristic, value: ByteArray) {
            if (g === gatt) onData(value)
        }
    }

    @Suppress("DEPRECATION")
    private fun switchOn(g: BluetoothGatt, d: BluetoothGattDescriptor): Boolean {
        val on = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return g.writeDescriptor(d, on) == BluetoothStatusCodes.SUCCESS
        d.value = on
        return g.writeDescriptor(d)
    }

    /**
     * Sends one short frame. False if it couldn't go out now (not connected, or the last one is still on its way): the
     * next command a moment later replaces it, so nothing is queued.
     */
    @Suppress("DEPRECATION")
    fun write(frame: ByteArray): Boolean {
        val g = gatt ?: return false
        val c = out ?: return false
        val now = SystemClock.uptimeMillis()
        if (!ready || writing && now - writeSince < WRITE_STUCK_MS) return false
        writing = true
        writeSince = now
        val sent = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                g.writeCharacteristic(c, frame, BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE) == BluetoothStatusCodes.SUCCESS
            } else {
                c.writeType = BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                c.value = frame
                g.writeCharacteristic(c)
            }
        } catch (e: SecurityException) {
            false
        }
        if (!sent) writing = false
        return sent
    }

    companion object {
        private const val TAG = "RawBoyGimbal"
        private val SERVICE = uuid("FFF0")
        private val REPORTS = uuid("FFF4")
        private val COMMANDS = uuid("FFF5")
        /** The standard descriptor that turns notifications on. */
        private val SWITCH = uuid("2902")
        private const val MTU = 247
        private const val SEARCH_MS = 4_000L
        private const val TIMEOUT_MS = 12_000L
        private const val PATIENT_MS = 20_000L
        private const val FIRST_RETRY_MS = 1_000L
        /** Nobody listens during this pause, so a gimbal switched on in it seems dead. Android allows 5 searches in 30 s. */
        private const val LAST_RETRY_MS = 5_000L
        private const val WRITE_STUCK_MS = 200L

        private fun uuid(short: String): UUID = UUID.fromString("0000$short-0000-1000-8000-00805F9B34FB")

        private val GIMBAL_NAME = Regex("""^(dji[ _-]?)?(osmo|om[ _-]?\d).*""", RegexOption.IGNORE_CASE)

        /** Osmo Mobiles call themselves "Osmo Mobile …" or "OM…", with a number. */
        fun isGimbalName(name: String): Boolean = GIMBAL_NAME.matches(name.trim())
    }
}
