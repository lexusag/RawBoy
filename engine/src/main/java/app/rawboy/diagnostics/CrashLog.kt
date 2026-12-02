package app.rawboy.diagnostics

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import java.io.File
import java.io.PrintWriter
import java.io.StringWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * A crash report that needs no cable: uncaught exceptions are written to `files/crash/` before the app dies, and
 * [report] adds Android's own record of why the app's last processes ended (native crashes, out of memory kills, ANRs:
 * things no handler in the app sees). Shared as plain text through the share sheet ([share]).
 *
 * [note] keeps the last few steps of heavy work (retouch analysis, healing) so a report says what was running.
 */
object CrashLog {
    private const val TAG = "RawBoyCrash"
    private const val DIR = "crash"
    private const val KEEP = 5
    private const val NOTES = 40
    private const val SEEN_PREFS = "crash_log"

    private val notes = ArrayDeque<String>()
    @Volatile private var dir: File? = null
    @Volatile private var installed = false

    /** Installs the handler (once per process); call first thing in each activity's onCreate. */
    fun install(context: Context) {
        if (installed) return
        synchronized(this) {
            if (installed) return
            installed = true
            dir = File(context.applicationContext.filesDir, DIR)
            val app = context.applicationContext
            val previous = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, e ->
                try {
                    write(app, "crash", "Crash", thread, e)
                } catch (ignored: Throwable) {
                    // Never let the report hide the crash itself.
                }
                previous?.uncaughtException(thread, e)
            }
        }
    }

    /** Remembers a step of heavy work for the next report (the last [NOTES] are kept). */
    fun note(text: String) {
        val line = "${time(System.currentTimeMillis())} [${Thread.currentThread().name}] $text"
        synchronized(notes) {
            notes.addLast(line)
            while (notes.size > NOTES) notes.removeFirst()
        }
    }

    /** Records a failure the app survived (e.g. an analysis that ran out of memory), so it shows in the report. */
    fun nonFatal(context: Context, what: String, e: Throwable) {
        Log.w(TAG, what, e)
        note("$what: $e")
        try {
            write(context.applicationContext, "error", "Error (the app carried on): $what", Thread.currentThread(), e)
        } catch (ignored: Throwable) {
        }
    }

    /** Whether the app crashed (or Android killed it) since the user last shared or dismissed a report. */
    fun hasUnseen(context: Context): Boolean {
        val newestFile = files(context).firstOrNull { it.name.startsWith("crash-") }?.lastModified() ?: 0L
        val newest = maxOf(newestFile, newestExit(context))
        if (newest == 0L) return false
        val seen = context.getSharedPreferences(SEEN_PREFS, Context.MODE_PRIVATE).getLong("seen", 0L)
        return newest > seen
    }

    /** When the app last crashed or was killed in a way no handler of ours saw (native crash, memory, ANR). */
    private fun newestExit(context: Context): Long {
        if (Build.VERSION.SDK_INT < 30) return 0L
        val am = context.getSystemService(ActivityManager::class.java) ?: return 0L
        val all = runCatching { am.getHistoricalProcessExitReasons(null, 0, 10) }.getOrNull() ?: return 0L
        return all.filter { it.reason in PROMPT }.maxOfOrNull { it.timestamp } ?: 0L
    }

    /** The newest saved crash's first line (what failed), for the prompt; null if none. */
    fun latestSummary(context: Context): String? = files(context).firstOrNull { it.name.startsWith("crash-") }?.let { f ->
        runCatching { f.readLines().firstOrNull { it.startsWith("Exception: ") }?.removePrefix("Exception: ") }.getOrNull()
    }

    fun markSeen(context: Context) {
        context.getSharedPreferences(SEEN_PREFS, Context.MODE_PRIVATE).edit()
            .putLong("seen", System.currentTimeMillis()).apply()
    }

    /** Whether there is anything to share: saved crashes or Android's exit records of crashes and kills. */
    fun hasReport(context: Context): Boolean = files(context).isNotEmpty() || exitReasons(context).isNotEmpty()

    /** The whole report as text: device, app, the saved crashes (newest first) and Android's exit records. */
    fun report(context: Context): String = buildString {
        appendLine(header(context))
        val saved = files(context)
        appendLine()
        appendLine("== Saved crashes and errors (${saved.size}) ==")
        for (f in saved) {
            appendLine()
            appendLine(runCatching { f.readText() }.getOrElse { "(unreadable: $it)" })
        }
        val exits = exitReasons(context)
        appendLine()
        appendLine("== Android's record of how the app last ended (${exits.size}) ==")
        for (line in exits) appendLine(line)
        synchronized(notes) {
            if (notes.isNotEmpty()) {
                appendLine()
                appendLine("== This session's steps ==")
                notes.forEach { appendLine(it) }
            }
        }
    }

    /** Opens the share sheet with [report]; marks it seen. */
    fun share(context: Context) {
        val name = context.applicationInfo.loadLabel(context.packageManager)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, "$name crash report")
            putExtra(Intent.EXTRA_TEXT, report(context))
        }
        markSeen(context)
        context.startActivity(Intent.createChooser(send, "Share crash report").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }

    /** Deletes the saved crashes (Android's own exit records stay). */
    fun clear(context: Context) {
        files(context).forEach { it.delete() }
        markSeen(context)
    }

    private fun files(context: Context): List<File> {
        val d = dir ?: File(context.applicationContext.filesDir, DIR)
        return d.listFiles { f -> f.name.endsWith(".txt") }?.sortedByDescending { it.lastModified() } ?: emptyList()
    }

    private fun write(context: Context, prefix: String, kind: String, thread: Thread, e: Throwable) {
        val d = dir ?: File(context.filesDir, DIR)
        d.mkdirs()
        val now = System.currentTimeMillis()
        val text = buildString {
            appendLine("$kind at ${time(now)} on thread ${thread.name}")
            appendLine("Exception: $e")
            val rt = Runtime.getRuntime()
            appendLine(
                "Java heap: ${(rt.totalMemory() - rt.freeMemory()) shr 20} MB used of ${rt.maxMemory() shr 20} MB, " +
                    "native ${android.os.Debug.getNativeHeapAllocatedSize() shr 20} MB",
            )
            val sw = StringWriter()
            e.printStackTrace(PrintWriter(sw))
            append(sw.toString().lineSequence().take(200).joinToString("\n"))
            appendLine()
            synchronized(notes) {
                if (notes.isNotEmpty()) {
                    appendLine("Steps before it:")
                    notes.forEach { appendLine("  $it") }
                }
            }
        }
        File(d, "$prefix-$now.txt").writeText(text)
        d.listFiles { f -> f.name.endsWith(".txt") }?.sortedByDescending { it.lastModified() }?.drop(KEEP)?.forEach { it.delete() }
    }

    private fun header(context: Context): String {
        val info = runCatching { context.packageManager.getPackageInfo(context.packageName, 0) }.getOrNull()
        val am = context.getSystemService(ActivityManager::class.java)
        return buildString {
            appendLine("${context.packageName} ${info?.versionName ?: "?"} (${info?.longVersionCode ?: 0})")
            appendLine("${Build.MANUFACTURER} ${Build.MODEL} (${Build.DEVICE}), Android ${Build.VERSION.RELEASE} (SDK ${Build.VERSION.SDK_INT}), ${Build.DISPLAY}")
            appendLine("SoC: ${if (Build.VERSION.SDK_INT >= 31) "${Build.SOC_MANUFACTURER} ${Build.SOC_MODEL}" else Build.HARDWARE}")
            appendLine("Heap limit: ${am?.memoryClass ?: 0} MB (large ${am?.largeMemoryClass ?: 0} MB), app max ${Runtime.getRuntime().maxMemory() shr 20} MB")
            append("Report made ${time(System.currentTimeMillis())}")
        }
    }

    /** Android's records of this app's last process exits that weren't ordinary (API 30+). */
    private fun exitReasons(context: Context): List<String> {
        if (Build.VERSION.SDK_INT < 30) return emptyList()
        val am = context.getSystemService(ActivityManager::class.java) ?: return emptyList()
        val all = runCatching { am.getHistoricalProcessExitReasons(null, 0, 10) }.getOrNull() ?: return emptyList()
        return all.filter { it.reason in NOTABLE }.map { x ->
            val proc = x.processName.substringAfter(':', "").let { if (it.isEmpty()) "" else " ($it)" }
            "${time(x.timestamp)}$proc: ${reasonName(x.reason)}" +
                (x.description?.let { " - $it" } ?: "") +
                ", memory pss ${x.pss shr 10} MB rss ${x.rss shr 10} MB, importance ${x.importance}"
        }
    }

    private val NOTABLE = setOf(
        ApplicationExitInfo.REASON_CRASH, ApplicationExitInfo.REASON_CRASH_NATIVE, ApplicationExitInfo.REASON_ANR,
        ApplicationExitInfo.REASON_LOW_MEMORY, ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE, ApplicationExitInfo.REASON_SIGNALED,
        ApplicationExitInfo.REASON_DEPENDENCY_DIED,
    )

    /** Exits worth asking about on the next start. */
    private val PROMPT = setOf(
        ApplicationExitInfo.REASON_CRASH, ApplicationExitInfo.REASON_CRASH_NATIVE, ApplicationExitInfo.REASON_ANR,
        ApplicationExitInfo.REASON_LOW_MEMORY, ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE,
    )

    private fun reasonName(r: Int) = when (r) {
        ApplicationExitInfo.REASON_CRASH -> "crash (Java/Kotlin)"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "crash (native code)"
        ApplicationExitInfo.REASON_ANR -> "not responding (ANR)"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "killed for low memory"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "killed for excessive resource use"
        ApplicationExitInfo.REASON_INITIALIZATION_FAILURE -> "failed to start"
        ApplicationExitInfo.REASON_SIGNALED -> "killed by a signal"
        ApplicationExitInfo.REASON_DEPENDENCY_DIED -> "a dependency died"
        else -> "reason $r"
    }

    private fun time(ms: Long): String =
        SimpleDateFormat("yyyy-MM-dd HH:mm:ss.SSS", Locale.ROOT).apply { timeZone = TimeZone.getDefault() }.format(Date(ms))
}
