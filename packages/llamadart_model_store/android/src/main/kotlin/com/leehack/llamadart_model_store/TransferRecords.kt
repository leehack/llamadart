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
    var restarts: Int = 0,
    var failureReason: String? = null,
) {
    companion object {
        const val RUNNING = "running"
        const val COMPLETED = "completed"
        const val FAILED = "failed"
        const val CANCELLED = "cancelled"
    }
}

internal class TransferRecords(
    private val directory: File,
    private val write: (File, String) -> Unit = { file, text -> file.writeText(text) },
) {
    /**
     * Records that could not be written, such as on a full disk. Each stands
     * for its file until one can be written or the process ends, so that no
     * write failure reaches a caller.
     */
    private val unsaved = HashMap<String, TransferRecord>()

    fun part(id: String) = File(directory, "$id.part")

    fun staged(id: String) = File(directory, "$id.file")

    private fun record(id: String) = File(directory, "$id.json")

    fun load(id: String): TransferRecord? {
        val record = unsaved[id]?.copy() ?: read(id) ?: return null
        // A staged file stands for a completion that was not written.
        if (record.state == TransferRecord.RUNNING && staged(id).isFile) {
            record.state = TransferRecord.COMPLETED
            record.totalBytes = staged(id).length()
        }
        return record
    }

    private fun read(id: String): TransferRecord? = try {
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
            restarts = json.optInt("restarts"),
            failureReason = json.text("failureReason"),
        )
    } catch (error: IOException) {
        null
    } catch (error: JSONException) {
        null
    }

    fun all(): List<TransferRecord> {
        val written = (directory.listFiles() ?: emptyArray())
            .filter { it.name.endsWith(".json") }
            .map { it.name.removeSuffix(".json") }
        return (written + unsaved.keys).distinct().mapNotNull(::load)
    }

    fun save(record: TransferRecord) {
        val json = JSONObject()
            .put("jobId", record.jobId)
            .put("fileName", record.fileName)
            .put("needsCredentials", record.needsCredentials)
            .put("unmetered", record.unmetered)
            .put("state", record.state)
            .put("attempts", record.attempts)
            .put("restarts", record.restarts)
            .put("failureReason", record.failureReason)
            // put drops a null value.
            .put("url", record.url)
            .put("totalBytes", record.totalBytes)
            .put("etag", record.etag)
            .put("lastModified", record.lastModified)
            .put("httpStatusCode", record.httpStatusCode)
        val temporary = File(directory, "${record.id}.tmp")
        val written = try {
            directory.mkdirs()
            write(temporary, json.toString())
            temporary.renameTo(record(record.id))
        } catch (error: IOException) {
            false
        }
        if (written) {
            unsaved.remove(record.id)
        } else {
            temporary.delete()
            unsaved[record.id] = record.copy()
        }
    }

    fun delete(id: String) {
        unsaved.remove(id)
        part(id).delete()
        staged(id).delete()
        record(id).delete()
    }

    private fun JSONObject.text(name: String) = if (has(name)) getString(name) else null
}
