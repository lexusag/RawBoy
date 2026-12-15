package app.rawboy.video.transfer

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
import app.rawboy.video.R
import app.rawboy.video.VideoActivity

/**
 * Foreground service held while Send to PC is open. Keeps Android from freezing the process or throttling sockets if
 * the user switches apps (for example to paste the copied address) or locks the screen during a large download.
 */
class TransferService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        ensureChannel(this)
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, VideoActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val address = intent?.getStringExtra(EXTRA_ADDRESS)
        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle("Send to PC is active")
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

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    companion object {
        private const val TAG = "RawBoyTransfer"
        private const val CHANNEL_ID = "transfer"
        private const val NOTIFICATION_ID = 10
        private const val EXTRA_ADDRESS = "address"

        fun start(context: Context, address: String) {
            val intent = Intent(context.applicationContext, TransferService::class.java)
                .putExtra(EXTRA_ADDRESS, address)
            runCatching {
                ContextCompat.startForegroundService(context.applicationContext, intent)
            }.onFailure { Log.w(TAG, "TransferService start", it) }
        }

        fun stop(context: Context) {
            runCatching {
                context.applicationContext.stopService(Intent(context.applicationContext, TransferService::class.java))
            }.onFailure { Log.w(TAG, "TransferService stop", it) }
        }

        private fun ensureChannel(context: Context) {
            val nm = context.getSystemService(NotificationManager::class.java)
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Send to PC", NotificationManager.IMPORTANCE_LOW),
            )
        }
    }
}
