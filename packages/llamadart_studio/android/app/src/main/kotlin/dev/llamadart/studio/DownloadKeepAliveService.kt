package dev.llamadart.studio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log

class DownloadKeepAliveService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val wakeLockHandler = Handler(Looper.getMainLooper())
    private val renewWakeLock = object : Runnable {
        override fun run() {
            val lock = wakeLock ?: return
            lock.acquire(WAKE_LOCK_TIMEOUT_MS)
            wakeLockHandler.postDelayed(this, WAKE_LOCK_RENEWAL_MS)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_CANCEL) {
            if (running === this) {
                onCancel?.invoke()
            } else {
                stopSelf(startId)
            }
            return START_NOT_STICKY
        }

        startPending = false
        try {
            val notifications = getSystemService(NotificationManager::class.java)
            notifications.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    getString(R.string.model_download_channel),
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
            startForeground(
                NOTIFICATION_ID,
                notification(),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
            running = this
            if (status.count == 0) {
                stop()
            } else {
                acquireLocks()
            }
        } catch (error: IllegalStateException) {
            Log.w(TAG, "Could not keep model downloads in the foreground", error)
            stop()
        } catch (error: SecurityException) {
            Log.w(TAG, "Missing Android model download permission", error)
            stop()
        }
        return START_NOT_STICKY
    }

    private fun acquireLocks() {
        val power = getSystemService(PowerManager::class.java)
        wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "llamadart:downloads")
            .apply { setReferenceCounted(false) }
        renewWakeLock.run()
        val wifi = applicationContext.getSystemService(WifiManager::class.java)
        @Suppress("DEPRECATION")
        val lock = wifi.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "llamadart:downloads")
        wifiLock = lock
        lock.acquire()
    }

    private fun releaseLocks() {
        wakeLockHandler.removeCallbacks(renewWakeLock)
        wifiLock?.takeIf { it.isHeld }?.release()
        wifiLock = null
        wakeLock?.takeIf { it.isHeld }?.release()
        wakeLock = null
    }

    private fun stop() {
        if (running === this) running = null
        releaseLocks()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stop()
        onTimedOut?.invoke()
    }

    override fun onDestroy() {
        if (running === this) running = null
        releaseLocks()
        super.onDestroy()
    }

    private fun notification(): Notification {
        val count = status.count
        val percent = status.percent
        val cancel = PendingIntent.getService(
            this,
            0,
            Intent(this, DownloadKeepAliveService::class.java).setAction(ACTION_CANCEL),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(resources.getQuantityString(R.plurals.model_downloading, count, count))
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setProgress(100, percent ?: 0, percent == null)
            .addAction(Notification.Action.Builder(null, getString(android.R.string.cancel), cancel).build())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private data class DownloadStatus(
        val count: Int,
        val percent: Int?,
        val hasDownloadingTransfer: Boolean,
    )

    companion object {
        private const val TAG = "StudioDownloads"
        private const val CHANNEL_ID = "model_downloads"
        private const val NOTIFICATION_ID = 214
        private const val ACTION_CANCEL = "dev.llamadart.studio.CANCEL_DOWNLOADS"
        private const val WAKE_LOCK_TIMEOUT_MS = 6 * 60 * 60 * 1000L
        private const val WAKE_LOCK_RENEWAL_MS = 5 * 60 * 60 * 1000L

        // Activity updates and service callbacks share the Android main thread.
        private var status = DownloadStatus(0, null, false)
        private var running: DownloadKeepAliveService? = null
        private var startPending = false
        var onCancel: (() -> Unit)? = null
        var onTimedOut: (() -> Unit)? = null

        fun update(
            context: Context,
            count: Int,
            percent: Int?,
            hasDownloadingTransfer: Boolean,
            canStart: Boolean,
        ) {
            val next = DownloadStatus(count, percent, hasDownloadingTransfer)
            val changed = status != next
            status = next
            val service = running
            if (service != null) {
                if (count == 0) {
                    service.stop()
                } else if (changed) {
                    service.getSystemService(NotificationManager::class.java)
                        .notify(NOTIFICATION_ID, service.notification())
                }
            } else if (canStart) {
                startIfDownloading(context)
            }
        }

        fun startIfDownloading(context: Context): Boolean {
            if (!status.hasDownloadingTransfer) return false
            if (running == null && !startPending) {
                try {
                    context.startForegroundService(Intent(context, DownloadKeepAliveService::class.java))
                    startPending = true
                } catch (error: IllegalStateException) {
                    Log.w(TAG, "Android declined the model download foreground service", error)
                } catch (error: SecurityException) {
                    Log.w(TAG, "Android denied the model download foreground service", error)
                }
            }
            return true
        }
    }
}
