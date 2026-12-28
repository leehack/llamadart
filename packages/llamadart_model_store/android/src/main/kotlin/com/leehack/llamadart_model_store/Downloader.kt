package com.leehack.llamadart_model_store

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Base64

internal class DownloadRequest(
    val url: String,
    val bearerToken: String?,
    val headers: Map<String, String>,
)

internal data class Validators(val etag: String?, val lastModified: String?)

internal sealed class DownloadResult {
    object Completed : DownloadResult()

    object Stopped : DownloadResult()

    /** Worth another attempt, from the bytes kept so far. */
    data class Retry(val httpStatus: Int? = null) : DownloadResult()

    data class Failed(val httpStatus: Int? = null) : DownloadResult()
}

/** Stops one download: no bytes are written once [stop] returns. */
internal class DownloadGate {
    @Volatile
    var stopped = false
        private set

    @Synchronized
    fun stop() {
        stopped = true
    }

    @Synchronized
    fun write(block: () -> Unit): Boolean {
        if (stopped) return false
        block()
        return true
    }
}

internal interface DownloadListener {
    /** Called before any byte of the response is written to the part file. */
    fun onResponse(totalBytes: Long?, validators: Validators)

    fun onProgress(receivedBytes: Long)
}

internal class Downloader(
    private val cleartextPermitted: (String) -> Boolean,
    private val freeBytes: (File) -> Long = { it.usableSpace },
) {
    fun download(
        request: DownloadRequest,
        part: File,
        validators: Validators,
        listener: DownloadListener,
        gate: DownloadGate,
    ): DownloadResult {
        // If-Range takes no weak ETag.
        val validator =
            validators.etag?.takeUnless { it.startsWith("W/") } ?: validators.lastModified
        // Without a validator, kept bytes could be from another file.
        if (validator == null) part.delete()
        val existing = part.length()
        return try {
            val origin = URL(request.url)
            var url = origin
            var redirects = 0
            while (true) {
                if (!permitted(url)) return DownloadResult.Failed()
                val connection = url.openConnection() as HttpURLConnection
                try {
                    connection.instanceFollowRedirects = false
                    connection.connectTimeout = TIMEOUT_MILLIS
                    connection.readTimeout = TIMEOUT_MILLIS
                    connection.setRequestProperty("Accept-Encoding", "identity")
                    // Credentials never reach another origin, as in foreground downloads.
                    if (sameOrigin(origin, url)) authorize(connection, request, origin)
                    if (existing > 0) {
                        connection.setRequestProperty("Range", "bytes=$existing-")
                        connection.setRequestProperty("If-Range", validator)
                    }
                    val status = connection.responseCode
                    if (status !in REDIRECTS) {
                        return receive(
                            connection, status, part, existing, validators, listener, gate,
                        )
                    }
                    val location = connection.getHeaderField("Location")
                    if (location == null || ++redirects > MAX_REDIRECTS) {
                        return DownloadResult.Failed(status)
                    }
                    url = URL(url, location)
                } finally {
                    connection.disconnect()
                }
            }
            @Suppress("UNREACHABLE_CODE")
            DownloadResult.Failed()
        } catch (error: IOException) {
            // Not reported: the message can hold the URL.
            if (gate.stopped) DownloadResult.Stopped else DownloadResult.Retry()
        }
    }

    fun permitted(url: URL): Boolean =
        url.protocol == "https" || (url.protocol == "http" && cleartextPermitted(url.host))

    private fun authorize(connection: HttpURLConnection, request: DownloadRequest, origin: URL) {
        for ((name, value) in request.headers) connection.setRequestProperty(name, value)
        val userInfo = origin.userInfo
        val authorization = when {
            request.bearerToken != null -> "Bearer ${request.bearerToken}"
            userInfo != null ->
                "Basic ${Base64.getEncoder().encodeToString(userInfo.toByteArray())}"
            else -> return
        }
        connection.setRequestProperty("Authorization", authorization)
    }

    private fun receive(
        connection: HttpURLConnection,
        status: Int,
        part: File,
        requested: Long,
        validators: Validators,
        listener: DownloadListener,
        gate: DownloadGate,
    ): DownloadResult {
        var existing = requested
        val total: Long?
        var current = validators
        when {
            status == HttpURLConnection.HTTP_PARTIAL -> {
                val range = CONTENT_RANGE.matchEntire(
                    connection.getHeaderField("Content-Range") ?: "",
                )
                if (existing == 0L || range?.groupValues?.get(1)?.toLong() != existing) {
                    part.delete()
                    return DownloadResult.Retry()
                }
                total = range.groupValues[2].toLong()
            }
            status == HttpURLConnection.HTTP_OK -> {
                // Old bytes must be gone before the new validators are kept.
                if (!gate.write { part.delete() }) return DownloadResult.Stopped
                existing = 0
                total = connection.contentLengthLong.takeIf { it >= 0 }
                current = Validators(
                    connection.getHeaderField("ETag"),
                    connection.getHeaderField("Last-Modified"),
                )
            }
            status == 416 -> {
                val size = connection.getHeaderField("Content-Range")?.removePrefix("bytes */")
                if (existing > 0 && size?.toLongOrNull() == existing) {
                    return DownloadResult.Completed
                }
                part.delete()
                return DownloadResult.Retry()
            }
            status == 408 || status == 429 || status >= 500 -> return DownloadResult.Retry(status)
            else -> return DownloadResult.Failed(status)
        }
        listener.onResponse(total, current)
        if (total != null && freeBytes(part.parentFile!!) < total - existing) {
            return DownloadResult.Failed()
        }
        var received = existing
        connection.inputStream.use { input ->
            FileOutputStream(part, existing > 0).use { output ->
                val buffer = ByteArray(BUFFER_BYTES)
                while (true) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (!gate.write { output.write(buffer, 0, count) }) {
                        return DownloadResult.Stopped
                    }
                    received += count
                    listener.onProgress(received)
                }
                output.fd.sync()
            }
        }
        if (total != null && received != total) return DownloadResult.Retry()
        return DownloadResult.Completed
    }

    private fun sameOrigin(first: URL, second: URL): Boolean =
        first.protocol == second.protocol &&
            first.host.equals(second.host, ignoreCase = true) &&
            port(first) == port(second)

    private fun port(url: URL) = if (url.port == -1) url.defaultPort else url.port

    private companion object {
        const val TIMEOUT_MILLIS = 60_000
        const val MAX_REDIRECTS = 10
        const val BUFFER_BYTES = 256 * 1024
        val REDIRECTS = setOf(301, 302, 303, 307, 308)
        val CONTENT_RANGE = Regex("""bytes (\d+)-\d+/(\d+)""")
    }
}
