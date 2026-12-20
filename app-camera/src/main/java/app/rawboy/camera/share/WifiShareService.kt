package app.rawboy.camera.share

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import app.rawboy.camera.CameraActivity
import app.rawboy.camera.R
import app.rawboy.camera.i18n.tr

/**
 * Foreground service held while the Wi-Fi share screen is open, so Android neither freezes the process nor throttles
 * its sockets when the user switches apps (to paste the address) or the screen locks during a large video download.
 */
class WifiShareService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel(this)
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, CameraActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val address = intent?.getStringExtra(EXTRA_ADDRESS)
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(tr("Sharing over Wi-Fi"))
            .apply { if (!address.isNullOrBlank()) setContentText(address) }
            .setContentIntent(openApp)
            .setOngoing(true)
            .setSilent(true)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    // Android 15 limits data-sync services: stop sharing rather than leave a server running without its service.
    override fun onTimeout(startId: Int, fgsType: Int) {
        WifiShareSession.stopAll()
        stopSelf()
    }

    companion object {
        private const val TAG = "RawBoyWifiShare"
        private const val CHANNEL_ID = "wifi-share"
        private const val NOTIFICATION_ID = 11
        private const val EXTRA_ADDRESS = "address"

        fun start(context: Context, address: String) {
            val app = context.applicationContext
            runCatching {
                ContextCompat.startForegroundService(app, Intent(app, WifiShareService::class.java).putExtra(EXTRA_ADDRESS, address))
            }.onFailure { Log.w(TAG, "start", it) }
        }

        fun stop(context: Context) {
            val app = context.applicationContext
            runCatching { app.stopService(Intent(app, WifiShareService::class.java)) }.onFailure { Log.w(TAG, "stop", it) }
        }

        private fun ensureChannel(context: Context) {
            context.getSystemService(NotificationManager::class.java)
                .createNotificationChannel(NotificationChannel(CHANNEL_ID, "Wi-Fi share", NotificationManager.IMPORTANCE_LOW))
        }
    }
}
