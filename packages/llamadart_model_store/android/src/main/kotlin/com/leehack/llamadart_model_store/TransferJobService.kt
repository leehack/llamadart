package com.leehack.llamadart_model_store

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobParameters
import android.app.job.JobService
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.RequiresApi

/** Runs one transfer as a user-initiated data transfer job. */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class TransferJobService : JobService() {
    private val main = Handler(Looper.getMainLooper())
    private val runs = HashMap<Int, TransferCenter.Run>()

    override fun onStartJob(params: JobParameters): Boolean {
        if (!transfersSupported()) return false
        val id = params.extras.getString(EXTRA_TRANSFER_ID) ?: return false
        val center = transferCenter(this)
        val fileName = center.fileName(id) ?: return false
        createChannel()
        // Android requires the notification soon after the job starts.
        notify(params, id, fileName, 0, null)
        var estimated = false
        var started: TransferCenter.Run? = null
        val run = center.run(
            id,
            progress = { received, total ->
                main.post {
                    if (runs.containsKey(params.jobId)) {
                        notify(params, id, fileName, received, total)
                        if (total != null && !estimated) {
                            estimated = true
                            updateEstimatedNetworkBytes(params, total, 0)
                        }
                    }
                }
            },
            finished = { reschedule ->
                main.post {
                    // A stop or a new start of the job can have got here first.
                    if (runs[params.jobId] === started) {
                        runs.remove(params.jobId)
                        jobFinished(params, reschedule)
                    }
                }
            },
        ) ?: return false
        started = run
        runs[params.jobId] = run
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        val run = runs.remove(params.jobId) ?: return false
        return transferCenter(this)
            .stop(run, params.stopReason == JobParameters.STOP_REASON_USER)
    }

    private fun createChannel() {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(
                CHANNEL,
                getString(R.string.llamadart_model_store_channel),
                NotificationManager.IMPORTANCE_LOW,
            ),
        )
    }

    private fun notify(
        params: JobParameters,
        id: String,
        fileName: String,
        received: Long,
        total: Long?,
    ) {
        // The data makes each transfer's PendingIntent its own.
        val cancel = PendingIntent.getBroadcast(
            this,
            0,
            Intent(this, TransferCancelReceiver::class.java)
                .setData(Uri.fromParts("llamadart", id, null)),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val percent =
            if (total == null || total <= 0) 0 else (received * 100 / total).toInt()
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(fileName)
            .setProgress(100, percent, total == null)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(
                Notification.Action.Builder(null, getString(android.R.string.cancel), cancel)
                    .build(),
            )
            .build()
        setNotification(
            params,
            NOTIFICATION_IDS + params.jobId,
            notification,
            JOB_END_NOTIFICATION_POLICY_REMOVE,
        )
    }

    private companion object {
        const val CHANNEL = "llamadart_model_store_downloads"
        const val NOTIFICATION_IDS = 0x4C440000
    }
}
