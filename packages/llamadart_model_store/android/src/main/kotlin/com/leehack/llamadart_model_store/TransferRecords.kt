package com.leehack.llamadart_model_store

import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.IOException

/**
 * What one transfer keeps on disk. It never holds a bearer token, headers or
 * a URL with credentials.
 */
internal data class TransferRecord(
    val id: String,
    val jobId: Int,
    val fileName: String,
    var url: String? = null,
    var needsCredentials: Boolean = false,
    var unmetered: Boolean = false,
    var state: String = RUNNING,
    var totalBytes: Long? = null,
    var etag: String? = null,
    var lastModified: String? = null,
    var httpStatusCode: Int? = null,
    var attempts: Int = 0,
) {
    companion object {
        const val RUNNING = "running"
        const val COMPLETED = "completed"
        const val FAILED = "failed"
        const val CANCELLED = "cancelled"
    }
}

internal class TransferRecords(private val directory: File) {
    fun part(id: String) = File(directory, "$id.part")

    fun staged(id: String) = File(directory, "$id.file")

    private fun record(id: String) = File(directory, "$id.json")

    fun load(id: String): TransferRecord? = try {
        val json = JSONObject(record(id).readText())
        TransferRecord(
            id = id,
            jobId = json.getInt("jobId"),
            fileName = json.getString("fileName"),
            url = json.text("url"),
            needsCredentials = json.getBoolean("needsCredentials"),
            unmetered = json.getBoolean("unmetered"),
            state = json.getString("state"),
            totalBytes = if (json.has("totalBytes")) json.getLong("totalBytes") else null,
            etag = json.text("etag"),
            lastModified = json.text("lastModified"),
            httpStatusCode =
                if (json.has("httpStatusCode")) json.getInt("httpStatusCode") else null,
            attempts = json.getInt("attempts"),
        )
    } catch (error: IOException) {
        null
    } catch (error: JSONException) {
        null
    }

    fun all(): List<TransferRecord> = (directory.listFiles() ?: emptyArray())
        .filter { it.name.endsWith(".json") }
        .mapNotNull { load(it.name.removeSuffix(".json")) }

    fun save(record: TransferRecord) {
        val json = JSONObject()
            .put("jobId", record.jobId)
            .put("fileName", record.fileName)
            .put("needsCredentials", record.needsCredentials)
            .put("unmetered", record.unmetered)
            .put("state", record.state)
            .put("attempts", record.attempts)
            // put drops a null value.
            .put("url", record.url)
            .put("totalBytes", record.totalBytes)
            .put("etag", record.etag)
            .put("lastModified", record.lastModified)
            .put("httpStatusCode", record.httpStatusCode)
        directory.mkdirs()
        val temporary = File(directory, "${record.id}.tmp")
        temporary.writeText(json.toString())
        if (!temporary.renameTo(record(record.id))) {
            throw IOException("Cannot write a transfer record.")
        }
    }

    fun delete(id: String) {
        part(id).delete()
        staged(id).delete()
        record(id).delete()
    }

    private fun JSONObject.text(name: String) = if (has(name)) getString(name) else null
}
