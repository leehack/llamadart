package com.leehack.llamadart_model_store

import com.leehack.llamadart_model_store.FixtureServer.Companion.send
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class DownloaderTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val bytes = ByteArray(5000) { (it % 251).toByte() }
    private var total: Long? = null
    private var saved: Validators? = null
    private val listener = object : DownloadListener {
        override fun onResponse(totalBytes: Long?, validators: Validators) {
            total = totalBytes
            saved = validators
        }

        override fun onProgress(receivedBytes: Long) = Unit
    }

    private fun part() = File(folder.root, "model.part")

    private fun download(
        url: String,
        validators: Validators = Validators(null, null),
        token: String? = null,
        headers: Map<String, String> = emptyMap(),
        cleartext: (String) -> Boolean = { true },
        free: Long = Long.MAX_VALUE,
        gate: DownloadGate = DownloadGate(),
    ) = Downloader(cleartext, { free }).download(
        DownloadRequest(url, token, headers), part(), validators, listener, gate,
    )

    @Test
    fun savesTheFileAndItsValidators() {
        FixtureServer {
            send(it, 200, bytes, mapOf("ETag" to "\"v1\"", "Last-Modified" to "Mon"))
        }.use { server ->
            assertEquals(DownloadResult.Completed, download(server.url()))
            assertArrayEquals(bytes, part().readBytes())
            assertEquals(5000L, total)
            assertEquals(Validators("\"v1\"", "Mon"), saved)
            assertEquals("identity", server.requests.single()["accept-encoding"])
            assertNull(server.requests.single()["range"])
        }
    }

    @Test
    fun resumesWithTheStrongEtagElseLastModified() {
        for ((validators, expected) in listOf(
            Validators("\"v1\"", "Mon") to "\"v1\"",
            Validators("W/\"v1\"", "Mon") to "Mon",
        )) {
            part().writeBytes(bytes.copyOf(2000))
            FixtureServer {
                send(
                    it, 206, bytes.copyOfRange(2000, 5000),
                    mapOf("Content-Range" to "bytes 2000-4999/5000"),
                )
            }.use { server ->
                assertEquals(DownloadResult.Completed, download(server.url(), validators))
                assertArrayEquals(bytes, part().readBytes())
                assertEquals("bytes=2000-", server.requests.single()["range"])
                assertEquals(expected, server.requests.single()["if-range"])
            }
        }
    }

    @Test
    fun startsOverWithoutAValidator() {
        part().writeBytes(ByteArray(2000))
        FixtureServer { send(it, 200, bytes) }.use { server ->
            assertEquals(DownloadResult.Completed, download(server.url(), Validators("W/\"w\"", null)))
            assertNull(server.requests.single()["range"])
            assertArrayEquals(bytes, part().readBytes())
        }
    }

    @Test
    fun replacesKeptBytesWhenTheFileChanged() {
        part().writeBytes(ByteArray(2000))
        FixtureServer { send(it, 200, bytes, mapOf("ETag" to "\"v2\"")) }.use { server ->
            download(server.url(), Validators("\"v1\"", null))
            assertArrayEquals(bytes, part().readBytes())
        }
    }

    @Test
    fun refusesAPartialResponseFromAnotherOffset() {
        part().writeBytes(ByteArray(2000))
        FixtureServer {
            send(it, 206, bytes, mapOf("Content-Range" to "bytes 0-4999/5000"))
        }.use { server ->
            assertEquals(
                DownloadResult.Retry(), download(server.url(), Validators("\"v1\"", null)),
            )
            assertFalse(part().exists())
        }
    }

    @Test
    fun takesAnUnsatisfiableRangeOfTheWholeFileAsComplete() {
        part().writeBytes(bytes)
        FixtureServer {
            send(it, 416, headers = mapOf("Content-Range" to "bytes */5000"))
        }.use { server ->
            assertEquals(
                DownloadResult.Completed, download(server.url(), Validators("\"v1\"", null)),
            )
            assertArrayEquals(bytes, part().readBytes())
        }
    }

    @Test
    fun keepsCredentialsOnlyForTheFirstOrigin() {
        FixtureServer { send(it, 200, bytes) }.use { other ->
            FixtureServer {
                val path = it.path
                val next = if (path == "/model.gguf") "/same" else other.url("/cdn")
                send(it, 302, headers = mapOf("Location" to next))
            }.use { origin ->
                val result = download(
                    origin.url(), token = "tok3n", headers = mapOf("X-Key" to "h3ad"),
                )
                assertEquals(DownloadResult.Completed, result)
                assertEquals(2, origin.requests.size)
                for (request in origin.requests) {
                    assertEquals("Bearer tok3n", request["authorization"])
                    assertEquals("h3ad", request["x-key"])
                }
                assertNull(other.requests.single()["authorization"])
                assertNull(other.requests.single()["x-key"])
            }
        }
    }

    @Test
    fun sendsUserInfoAsBasicAuthorization() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            download(server.url().replace("//", "//u:p@"))
            assertEquals("Basic dTpw", server.requests.single()["authorization"])
        }
    }

    @Test
    fun refusesCleartextTheAppDoesNotPermit() {
        FixtureServer {
            send(it, 302, headers = mapOf("Location" to "http://localhost:1/model.gguf"))
        }.use { server ->
            val result = download(server.url(), cleartext = { it == "127.0.0.1" })
            assertEquals(DownloadResult.Failed(), result)
            assertEquals(1, server.requests.size)
            assertEquals(DownloadResult.Failed(), download(server.url(), cleartext = { false }))
            assertEquals(1, server.requests.size)
        }
    }

    @Test
    fun separatesPermanentAndTemporaryStatuses() {
        for ((status, expected) in listOf(
            401 to DownloadResult.Failed(401),
            404 to DownloadResult.Failed(404),
            408 to DownloadResult.Retry(408),
            429 to DownloadResult.Retry(429),
            503 to DownloadResult.Retry(503),
        )) {
            FixtureServer { send(it, status) }.use { server ->
                assertEquals(expected, download(server.url()))
            }
        }
    }

    @Test
    fun keepsTheBytesOfATruncatedBody() {
        FixtureServer {
            send(it, 200, bytes.copyOf(1000), mapOf("ETag" to "\"v1\""), length = 5000)
        }.use { server ->
            assertEquals(DownloadResult.Retry(), download(server.url()))
            assertEquals(1000, part().length())
        }
    }

    @Test
    fun writesNothingOnceStopped() {
        val gate = DownloadGate().apply { stop() }
        FixtureServer { send(it, 200, bytes) }.use { server ->
            assertEquals(DownloadResult.Stopped, download(server.url(), gate = gate))
            assertFalse(part().exists())
        }
    }

    @Test
    fun failsWhenTheFileDoesNotFit() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            assertEquals(DownloadResult.Failed(), download(server.url(), free = 4999))
            assertFalse(part().exists())
        }
    }
}
