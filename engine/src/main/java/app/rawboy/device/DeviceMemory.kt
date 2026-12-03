package app.rawboy.device

import android.app.ActivityManager
import android.content.Context

/**
 * One answer to "can this phone take the memory-heavy features?" for all three apps.
 *
 * A phone under 6 GB (what Android reports as total RAM: a "6 GB" phone shows ~5.3-5.7 GiB, a "4 GB" one
 * ~3.3-3.8 GiB) or one flagged `isLowRamDevice` hides the features that need hundreds of MB beyond the photo itself:
 * Portrait retouch and blur (MediaPipe models + the analysis), the camera's depth map, burst merge, the raw ring buffer,
 * 4K video and motion data. See docs/low-ram.md for the list and the cost behind each.
 *
 * The apps call [init] once at start (before reading [heavyFeatures]); until then it answers "allowed", so a unit test
 * or a tool that never calls it behaves as before. [setShowAll] is the user's way out, kept in the app's own prefs.
 */
object DeviceMemory {
    /** Reported total RAM below this counts as "under 6 GB" (5 GiB: above a 4 GB phone, below a 6 GB one). */
    const val LOW_RAM_BYTES: Long = 5L shl 30

    private const val PREFS = "rawboy.device"
    private const val KEY_SHOW_ALL = "showAllFeatures"

    @Volatile private var lowRam = false
    @Volatile private var showAll = false
    @Volatile private var totalMb = 0L

    /** Pure rule, so tests can pin it: total RAM in bytes and Android's own low-RAM flag. */
    fun isLowRam(totalBytes: Long, lowRamFlag: Boolean): Boolean =
        lowRamFlag || (totalBytes in 1 until LOW_RAM_BYTES)

    fun init(context: Context) {
        val app = context.applicationContext
        val am = app.getSystemService(ActivityManager::class.java)
        val info = ActivityManager.MemoryInfo().also { am?.getMemoryInfo(it) }
        totalMb = info.totalMem shr 20
        lowRam = isLowRam(info.totalMem, am?.isLowRamDevice == true)
        showAll = app.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(KEY_SHOW_ALL, false)
    }

    /** The phone has under 6 GB of RAM (whatever the user chose to show). */
    val isLowRamPhone: Boolean get() = lowRam

    /** Total RAM as Android reports it, for the settings line. */
    val totalMegabytes: Long get() = totalMb

    /** The user switched the hidden features back on. */
    val showAllFeatures: Boolean get() = showAll

    /** Whether the memory-heavy features are offered: any phone with enough RAM, or when the user asked for them. */
    val heavyFeatures: Boolean get() = !lowRam || showAll

    fun setShowAll(context: Context, on: Boolean) {
        showAll = on
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(KEY_SHOW_ALL, on).apply()
    }

    /** Test hook: set the state without a Context. */
    internal fun setForTest(lowRam: Boolean, showAll: Boolean = false) {
        this.lowRam = lowRam
        this.showAll = showAll
    }
}
