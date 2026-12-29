package com.leehack.llamadart_model_store

import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import android.security.NetworkSecurityPolicy
import androidx.annotation.RequiresApi
import java.io.File

/** User-initiated data transfer jobs exist from Android 14. */
internal fun transfersSupported() =
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE

internal const val EXTRA_TRANSFER_ID = "id"

private var center: TransferCenter? = null

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
@Synchronized
internal fun transferCenter(context: Context): TransferCenter = center ?: run {
    val app = context.applicationContext
    TransferCenter(
        TransferRecords(File(app.noBackupFilesDir, "llamadart_model_store/transfers")),
        JobTransferScheduler(app),
        Downloader({ NetworkSecurityPolicy.getInstance().isCleartextTrafficPermitted(it) }),
    ).also { center = it }
}

@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
private class JobTransferScheduler(private val context: Context) : TransferScheduler {
    // A namespace keeps these job ids apart from the app's own.
    private val jobs = context.getSystemService(JobScheduler::class.java)
        .forNamespace("com.leehack.llamadart_model_store")

    override fun schedule(jobId: Int, id: String, unmetered: Boolean): Boolean {
        val extras = PersistableBundle().apply { putString(EXTRA_TRANSFER_ID, id) }
        val job = JobInfo.Builder(jobId, ComponentName(context, TransferJobService::class.java))
            .setUserInitiated(true)
            .setRequiredNetworkType(
                if (unmetered) JobInfo.NETWORK_TYPE_UNMETERED else JobInfo.NETWORK_TYPE_ANY,
            )
            .setRequiresStorageNotLow(true)
            .setExtras(extras)
            .build()
        return jobs.schedule(job) == JobScheduler.RESULT_SUCCESS
    }

    override fun cancel(jobId: Int) = jobs.cancel(jobId)

    override fun isScheduled(jobId: Int) = jobs.getPendingJob(jobId) != null
}
