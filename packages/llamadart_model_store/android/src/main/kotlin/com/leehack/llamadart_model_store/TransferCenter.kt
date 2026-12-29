package com.leehack.llamadart_model_store

import java.net.MalformedURLException
import java.net.URL

internal interface TransferScheduler {
    /** False when the platform refuses, such as while the app is not visible. */
    fun schedule(jobId: Int, id: String, unmetered: Boolean): Boolean

    fun cancel(jobId: Int)

    /** Whether the job is waiting or running. */
    fun isScheduled(jobId: Int): Boolean
}

/** A failure whose [message] holds no URL or credential. */
internal class TransferException(val code: String, message: String) : Exception(message)

/** The transfers of this app, shared by the plugin, the job and the notification. */
internal class TransferCenter(
    private val records: TransferRecords,
    private val scheduler: TransferScheduler,
    private val downloader: Downloader,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
    private val launch: (Runnable) -> Unit = { Thread(it).start() },
) {
    class Run internal constructor(val id: String) {
        internal val gate = DownloadGate()

        /** Set once the run ended with its transfer worth another job. */
        internal var retries = false
    }

    /** Held in memory only, so they are lost with the process. */
    private val requests = HashMap<String, DownloadRequest>()
    private val runs = HashMap<String, Run>()

    /** Transfers whose job ended because it lacked the credentials. */
    private val waiting = HashSet<String>()
    private val listeners = LinkedHashSet<(Map<String, Any?>) -> Unit>()

    @Synchronized
    fun addListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.add(listener)
    }

    @Synchronized
    fun removeListener(listener: (Map<String, Any?>) -> Unit) {
        listeners.remove(listener)
    }

    @Synchronized
    fun start(
        id: String,
        url: String,
        fileName: String,
        bearerToken: String?,
        headers: Map<String, String>,
        unmetered: Boolean,
    ) {
        requireId(id)
        val parsed = try {
            URL(url)
        } catch (error: MalformedURLException) {
            throw TransferException("unsupported", "Background transfers need an HTTP(S) URL.")
        }
        if (!downloader.permitted(parsed)) {
            throw TransferException(
                "unsupported",
                "The app's network security configuration does not permit cleartext " +
                    "HTTP for this host.",
            )
        }
        val previous = records.load(id)
        if (previous?.state == TransferRecord.COMPLETED && records.staged(id).isFile) return

        val secretUrl = parsed.userInfo != null || parsed.ref != null ||
            (parsed.query != null && parsed.query != "download=true")
        val record = previous?.copy() ?: TransferRecord(id, nextJobId(), fileName)
        val running = runs[id]
        record.url = if (secretUrl) null else url
        record.needsCredentials = secretUrl || bearerToken != null || headers.isNotEmpty()
        record.unmetered = unmetered
        if (record.state != TransferRecord.RUNNING) {
            record.attempts = 0
            record.restarts = 0
        }
        record.state = TransferRecord.RUNNING
        record.httpStatusCode = null
        record.failureReason = null
        records.save(record)
        requests[id] = DownloadRequest(url, bearerToken, headers)

        val stalled = waiting.remove(id)
        // Scheduling a job id again stops the download it is running, which only
        // a change of network is worth. A waiting job is replaced, which also
        // skips its backoff.
        if (running != null && previous?.unmetered == unmetered) return
        if (!scheduler.schedule(record.jobId, id, unmetered)) {
            // Android refuses a hidden app, but a job it has still runs, on the
            // network it was scheduled for.
            if (running != null || (!stalled && scheduler.isScheduled(record.jobId))) {
                record.unmetered = previous?.unmetered ?: unmetered
                records.save(record)
                return
            }
            requests.remove(id)
            if (stalled) waiting.add(id)
            if (previous == null) records.delete(id) else records.save(previous)
            throw TransferException(
                "state",
                "Android starts a background transfer only while the app is visible.",
            )
        }
        runs.remove(id)?.gate?.stop()
    }

    @Synchronized
    fun statuses(): List<Map<String, Any?>> = records.all().map { status(it) }

    /** Stops the transfer; [report] tells listeners, for a cancel from the notification. */
    @Synchronized
    fun cancel(id: String, report: Boolean = false) {
        requireId(id)
        runs.remove(id)?.gate?.stop()
        requests.remove(id)
        waiting.remove(id)
        val record = records.load(id) ?: return
        scheduler.cancel(record.jobId)
        if (record.state != TransferRecord.RUNNING) return
        record.state = TransferRecord.CANCELLED
        records.save(record)
        if (report) emit(record)
    }

    @Synchronized
    fun discard(id: String) {
        cancel(id)
        records.delete(id)
    }

    @Synchronized
    fun fileName(id: String): String? = records.load(id)?.fileName

    /**
     * Downloads the transfer for its job, or returns null when there is
     * nothing to run now. [finished] is not called for a run [stop] ended.
     */
    fun run(
        id: String,
        progress: (receivedBytes: Long, totalBytes: Long?) -> Unit,
        finished: (reschedule: Boolean) -> Unit,
    ): Run? {
        val run: Run
        val record: TransferRecord
        val request: DownloadRequest
        synchronized(this) {
            record = records.load(id) ?: return null
            if (record.state != TransferRecord.RUNNING) return null
            request = requests[id] ?: record.url.takeUnless { record.needsCredentials }
                ?.let { DownloadRequest(it, null, emptyMap()) }
                ?: run {
                    waiting.add(id)
                    return null
                }
            waiting.remove(id)
            runs.remove(id)?.gate?.stop()
            run = Run(id)
            runs[id] = run
        }
        launch {
            val part = records.part(id)
            val before = part.length()
            var current = Validators(record.etag, record.lastModified)
            val listener = object : DownloadListener {
                private var reported = 0L

                override fun onResponse(totalBytes: Long?, validators: Validators) {
                    current = validators
                    update(run) {
                        it.totalBytes = totalBytes
                        it.etag = validators.etag
                        it.lastModified = validators.lastModified
                        records.save(it)
                    }
                }

                override fun onRestart(): Boolean {
                    var allowed = true
                    update(run) {
                        allowed = ++it.restarts <= MAX_RESTARTS
                        records.save(it)
                    }
                    return allowed
                }

                override fun onProgress(receivedBytes: Long) {
                    val now = clock()
                    if (now - reported < PROGRESS_MILLIS) return
                    reported = now
                    update(run) {
                        emit(it)
                        progress(receivedBytes, it.totalBytes)
                    }
                }
            }
            var result: DownloadResult
            // A connection cut after new bytes resumes here, because a
            // rescheduled job waits out a growing backoff.
            do {
                val kept = part.length()
                result = try {
                    downloader.download(request, part, current, listener, run.gate)
                } catch (error: RuntimeException) {
                    DownloadResult.Failed()
                }
            } while (result == DownloadResult.Retry() && part.length() > kept)
            finish(run, result, before)?.let(finished)
        }
        return run
    }

    /** Ends [run] for a job Android stopped, returning whether to run it again. */
    @Synchronized
    fun stop(run: Run, byUser: Boolean): Boolean {
        run.gate.stop()
        // A run can end before its job hears of it, and the stop then replaces
        // what [finished] asked of the job.
        val current = runs[run.id] === run
        val retriesAlone = run.retries && !runs.containsKey(run.id) &&
            records.load(run.id)?.state == TransferRecord.RUNNING
        if (!current && !retriesAlone) return false
        runs.remove(run.id)
        if (byUser) cancel(run.id, report = true)
        return !byUser
    }

    private fun finish(run: Run, result: DownloadResult, kept: Long): Boolean? {
        var reschedule: Boolean? = null
        update(run) { record ->
            runs.remove(run.id)
            reschedule = false
            when (result) {
                DownloadResult.Completed -> {
                    val staged = records.staged(run.id)
                    if (records.part(run.id).renameTo(staged)) {
                        record.state = TransferRecord.COMPLETED
                        record.totalBytes = staged.length()
                    } else {
                        record.state = TransferRecord.FAILED
                    }
                }
                is DownloadResult.Retry -> {
                    record.attempts =
                        if (records.part(run.id).length() > kept) 0 else record.attempts + 1
                    if (record.attempts < MAX_ATTEMPTS) {
                        reschedule = true
                    } else {
                        record.state = TransferRecord.FAILED
                        record.httpStatusCode = result.httpStatus
                    }
                }
                is DownloadResult.Failed -> {
                    record.state = TransferRecord.FAILED
                    record.httpStatusCode = result.httpStatus
                    record.failureReason = result.reason
                }
                DownloadResult.Stopped -> return@update
            }
            run.retries = reschedule == true
            records.save(record)
            if (record.state != TransferRecord.RUNNING) {
                requests.remove(run.id)
                emit(record)
            }
        }
        return reschedule
    }

    /** Runs [block] unless [run] was stopped or replaced. */
    @Synchronized
    private fun update(run: Run, block: (TransferRecord) -> Unit) {
        if (runs[run.id] !== run) return
        records.load(run.id)?.let(block)
    }

    private fun emit(record: TransferRecord) {
        val status = status(record)
        for (listener in listeners) listener(status)
    }

    private fun status(record: TransferRecord): Map<String, Any?> {
        val completed = record.state == TransferRecord.COMPLETED
        val file = if (completed) records.staged(record.id) else records.part(record.id)
        return mapOf(
            "id" to record.id,
            "state" to record.state,
            "receivedBytes" to file.length(),
            "totalBytes" to record.totalBytes,
            "filePath" to if (completed) file.path else null,
            "etag" to record.etag,
            "lastModified" to record.lastModified,
            "httpStatusCode" to record.httpStatusCode,
            "failureReason" to record.failureReason,
        )
    }

    private fun nextJobId(): Int = (records.all().maxOfOrNull { it.jobId } ?: 0) + 1

    private fun requireId(id: String) {
        // The id names files, so nothing but a cache key is accepted.
        if (!ID.matches(id)) throw TransferException("failed", "Malformed transfer id.")
    }

    private companion object {
        const val MAX_ATTEMPTS = 8

        /** How often a transfer may drop its kept bytes and start over. */
        const val MAX_RESTARTS = 8
        const val PROGRESS_MILLIS = 500L
        val ID = Regex("[0-9a-f]{64}")
    }
}
