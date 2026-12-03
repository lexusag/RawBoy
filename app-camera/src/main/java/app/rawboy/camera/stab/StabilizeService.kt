package app.rawboy.camera.stab

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.rawboy.camera.R
import app.rawboy.camera.i18n.tr
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Foreground service held while [VideoStabilizer] renders. Without it the render ran on a bare thread: leaving the
 * camera let Android freeze or kill the process, and the stabilized copy was silently never written. Started from
 * [VideoStabilizer.enqueue] (the camera is on screen then); stops itself when nothing is pending. [report] leaves the
 * outcome in a notification, since the camera's toast is gone by the time a long render finishes.
 */
class StabilizeService : Service() {
    private var job: Job? = null
    private var lastStartId = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        ensureChannel(this)
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(tr("Stabilizing video…"))
            .setOngoing(true)
            .setSilent(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        if (job == null) {
            job = CoroutineScope(Dispatchers.Main.immediate).launch {
                VideoStabilizer.pending.collect { if (it == 0) stopSelf(lastStartId) }
            }
        } else if (VideoStabilizer.pending.value == 0) {
            stopSelf(lastStartId)
        }
        return START_NOT_STICKY
    }

    // Android 15 limits data-sync services; the render restarts nothing, so say so rather than vanish quietly.
    override fun onTimeout(startId: Int, fgsType: Int) {
        report(this, tr("Couldn't stabilize the video: %s", "the system stopped the service"), failed = true)
        stopSelf()
    }

    override fun onDestroy() {
        job?.cancel()
        job = null
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL_ID = "stabilize"
        private const val NOTIFICATION_ID = 2
        private const val RESULT_ID = 3

        fun start(context: Context) {
            runCatching {
                ContextCompat.startForegroundService(context.applicationContext, Intent(context, StabilizeService::class.java))
            }.onFailure { Log.w("RawBoyStab", "StabilizeService start", it) }
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(NotificationChannel(CHANNEL_ID, "Video stabilization", NotificationManager.IMPORTANCE_LOW))
        }

        /** Leaves the outcome where the user will see it after the camera closed (best effort: needs notification permission). */
        fun report(context: Context, text: String, failed: Boolean) {
            runCatching {
                ensureChannel(context)
                val n: Notification = NotificationCompat.Builder(context, CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_launcher_monochrome)
                    .setContentTitle(if (failed) tr("Video not stabilized") else tr("Video stabilized"))
                    .setContentText(text)
                    .setStyle(NotificationCompat.BigTextStyle().bigText(text))
                    .setAutoCancel(true)
                    .build()
                context.getSystemService(NotificationManager::class.java).notify(RESULT_ID, n)
            }
        }
    }
}
