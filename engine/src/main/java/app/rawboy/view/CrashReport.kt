package app.rawboy.view

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import app.rawboy.diagnostics.CrashLog

/**
 * Asks once after the app crashed or was killed (see [CrashLog]) whether to share the report, so a crash can be
 * reported from the phone alone. Shown by every app's main screen.
 */
@Composable
fun CrashReportPrompt() {
    val context = LocalContext.current
    var show by remember { mutableStateOf(CrashLog.hasUnseen(context)) }
    if (!show) return
    val summary = remember { CrashLog.latestSummary(context) }
    AlertDialog(
        onDismissRequest = {
            CrashLog.markSeen(context)
            show = false
        },
        title = { Text("The app closed unexpectedly") },
        text = {
            Text(
                "A report of what happened was saved on this phone. Share it to help fix the problem: it holds the " +
                    "phone model, the app version and where the app stopped, no photos." +
                    (summary?.let { "\n\n$it" } ?: ""),
            )
        },
        confirmButton = {
            TextButton(onClick = {
                show = false
                CrashLog.share(context)
            }) { Text("Share report") }
        },
        dismissButton = {
            TextButton(onClick = {
                CrashLog.markSeen(context)
                show = false
            }) { Text("Not now") }
        },
    )
}

/** "Share crash report" for a help sheet or Settings; shown only when there is something to share. */
@Composable
fun ShareCrashReportButton() {
    val context = LocalContext.current
    val has = remember { CrashLog.hasReport(context) }
    if (!has) return
    TextButton(onClick = { CrashLog.share(context) }) { Text("Share crash report") }
}
