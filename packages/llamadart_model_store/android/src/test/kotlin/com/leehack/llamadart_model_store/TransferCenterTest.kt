package com.leehack.llamadart_model_store

import com.leehack.llamadart_model_store.FixtureServer.Companion.send
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.io.IOException

class TransferCenterTest {
    @get:Rule
    val folder = TemporaryFolder()

    private class FakeScheduler : TransferScheduler {
        var refuse = false
        val scheduled = mutableListOf<Int>()
        val unmetered = mutableListOf<Boolean>()
        val cancelled = mutableListOf<Int>()
        val pending = mutableSetOf<Int>()

        override fun schedule(jobId: Int, id: String, unmetered: Boolean): Boolean {
            if (refuse) return false
            scheduled.add(jobId)
            this.unmetered.add(unmetered)
            pending.add(jobId)
            return true
        }

        override fun cancel(jobId: Int) {
            cancelled.add(jobId)
            pending.remove(jobId)
        }

        override fun isScheduled(jobId: Int) = jobId in pending
    }

    private val bytes = ByteArray(5000) { (it % 251).toByte() }
    private val id = "a".repeat(64)
    private val scheduler = FakeScheduler()
    private val downloads = mutableListOf<Runnable>()
    private val events = mutableListOf<Map<String, Any?>>()
    private val finished = mutableListOf<Boolean>()

    private var diskFull = false
    private var time = 0L

    /** A new one stands for a new process: the files stay, the memory does not. */
    private fun center(cleartext: Boolean = true) = TransferCenter(
        TransferRecords(folder.root) { file, text ->
            if (diskFull) throw IOException("No space left on device")
            file.writeText(text)
        },
        scheduler,
        Downloader({ cleartext }),
        clock = { time += 1000; time },
        launch = { downloads.add(it) },
    ).also { it.addListener(events::add) }

    private fun TransferCenter.start(
        url: String,
        token: String? = null,
        headers: Map<String, String> = emptyMap(),
    ) = start(id, url, "model.gguf", token, headers, false)

    private fun TransferCenter.runJob() = run(id, { _, _ -> }, { finished.add(it) })

    private fun download() = downloads.removeAt(0).run()

    private fun TransferCenter.state() = statuses().single()["state"]

    private fun onDisk() = folder.root.walk().filter(File::isFile)
        .joinToString("\n") { it.readText(Charsets.ISO_8859_1) }

    @Test
    fun completesAndStagesTheFile() {
        FixtureServer { send(it, 200, bytes, mapOf("ETag" to "\"v1\"")) }.use { server ->
            val center = center()
            center.start(server.url())
            assertNotNull(center.runJob())
            download()
            val status = center.statuses().single()
            assertEquals("completed", status["state"])
            assertEquals(5000L, status["totalBytes"])
            assertEquals("\"v1\"", status["etag"])
            assertArrayEquals(bytes, File(status["filePath"] as String).readBytes())
            assertEquals("completed", events.last()["state"])
            assertEquals(listOf(false), finished)
            center.start(server.url())
            assertEquals(1, scheduler.scheduled.size)
            center.discard(id)
            assertTrue(center.statuses().isEmpty())
            assertEquals("", onDisk())
        }
    }

    @Test
    fun neverWritesCredentials() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(
                server.url("/model.gguf?sig=hunter2"),
                token = "tok3n",
                headers = mapOf("x-key" to "h3ad"),
            )
            center.runJob()
            download()
            for (secret in listOf("hunter2", "tok3n", "h3ad", "sig=")) {
                assertFalse(secret, onDisk().contains(secret))
            }
            assertEquals("Bearer tok3n", server.requests.single()["authorization"])
        }
    }

    @Test
    fun continuesAPlainTransferInANewProcess() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            center().start(server.url("/model.gguf?download=true"))
            val restarted = center()
            assertNotNull(restarted.runJob())
            download()
            assertEquals("completed", restarted.state())
        }
    }

    @Test
    fun holdsACredentialedTransferUntilTheCredentialsReturn() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            center().start(server.url(), token = "tok3n")
            val restarted = center()
            assertNull(restarted.runJob())
            assertEquals("running", restarted.state())
            // The finished job can still be listed as pending.
            restarted.start(server.url(), token = "tok3n")
            assertEquals(2, scheduler.scheduled.size)
            assertNotNull(restarted.runJob())
            download()
            assertEquals("completed", restarted.state())
        }
    }

    @Test
    fun doesNotScheduleARunningTransferAgain() {
        val center = center()
        center.start("https://models.test/model.gguf")
        center.runJob()
        scheduler.pending.clear()
        center.start("https://models.test/model.gguf")
        assertEquals(1, scheduler.scheduled.size)
    }

    @Test
    fun startingAWaitingTransferSkipsItsBackoff() {
        val center = center()
        center.start("https://models.test/model.gguf")
        center.start("https://models.test/model.gguf")
        assertEquals(listOf(1, 1), scheduler.scheduled)
        // Android refuses from the background, but the waiting job stays.
        scheduler.refuse = true
        center.start("https://models.test/model.gguf")
        assertEquals("running", center.state())
    }

    @Test
    fun resumesACutConnectionWithinTheSameJob() {
        var responses = 0
        FixtureServer {
            val etag = "ETag" to "\"v1\""
            if (responses++ == 0) {
                send(it, 200, bytes.copyOf(1000), mapOf(etag), length = 5000)
            } else {
                send(
                    it, 206, bytes.copyOfRange(1000, 5000),
                    mapOf(etag, "Content-Range" to "bytes 1000-4999/5000"),
                )
            }
        }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            download()
            assertEquals("completed", center.state())
            assertEquals(listOf(false), finished)
            assertEquals("bytes=1000-", server.requests.last()["range"])
            assertEquals("\"v1\"", server.requests.last()["if-range"])
        }
    }

    @Test
    fun schedulesADroppedTransferAgain() {
        center().start("https://models.test/model.gguf")
        scheduler.pending.clear()
        center().start("https://models.test/model.gguf")
        assertEquals(listOf(1, 1), scheduler.scheduled)
    }

    @Test
    fun reportsThatAHiddenAppCannotSchedule() {
        scheduler.refuse = true
        val center = center()
        val error = assertThrows(TransferException::class.java) {
            center.start("https://models.test/model.gguf")
        }
        assertEquals("state", error.code)
        assertTrue(center.statuses().isEmpty())
    }

    @Test
    fun refusesCleartextAndMalformedIds() {
        val error = assertThrows(TransferException::class.java) {
            center(cleartext = false).start("http://models.test/model.gguf?sig=hunter2")
        }
        assertEquals("unsupported", error.code)
        assertFalse(error.message!!.contains("hunter2"))
        assertThrows(TransferException::class.java) {
            center().start("../x", "https://models.test/m", "m", null, emptyMap(), false)
        }
        assertEquals("", onDisk())
    }

    @Test
    fun aCancelledRunReportsNothing() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            center.cancel(id)
            download()
            assertEquals("cancelled", center.state())
            assertTrue(events.isEmpty())
            assertTrue(finished.isEmpty())
            assertEquals(listOf(1), scheduler.cancelled)
        }
    }

    @Test
    fun theNotificationCancelReportsIt() {
        val center = center()
        center.start("https://models.test/model.gguf")
        center.cancel(id, report = true)
        assertEquals("cancelled", events.single()["state"])
    }

    @Test
    fun aSystemStopReschedulesAndAUserStopCancels() {
        val center = center()
        center.start("https://models.test/model.gguf")
        val first = center.runJob()!!
        assertTrue(center.stop(first, byUser = false))
        assertEquals("running", center.state())
        val second = center.runJob()!!
        // A late stop of the replaced run leaves the new one alone.
        assertFalse(center.stop(first, byUser = true))
        assertEquals("running", center.state())
        assertFalse(center.stop(second, byUser = true))
        assertEquals("cancelled", center.state())
        assertEquals("cancelled", events.single()["state"])
    }

    @Test
    fun givesUpAfterRepeatedAttemptsWithoutProgress() {
        FixtureServer { send(it, 503) }.use { server ->
            val center = center()
            center.start(server.url())
            repeat(8) {
                center.runJob()
                download()
            }
            assertEquals(List(7) { true } + false, finished)
            assertEquals("failed", center.state())
            assertEquals(503, center.statuses().single()["httpStatusCode"])
        }
    }

    @Test
    fun aFullDiskFailsTheTransferWithoutThrowing() {
        FixtureServer { send(it, 404) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            diskFull = true
            download()
            assertEquals("failed", center.state())
            assertEquals("failed", events.last()["state"])
            assertEquals(404, center.statuses().single()["httpStatusCode"])
            assertEquals(listOf(false), finished)
            center.discard(id)
            assertTrue(center.statuses().isEmpty())
        }
    }

    @Test
    fun aFullDiskDoesNotEscapeFromACancelOrAStop() {
        val center = center()
        center.start("https://models.test/model.gguf")
        diskFull = true
        center.cancel(id, report = true)
        assertEquals("cancelled", center.state())
        assertEquals("cancelled", events.single()["state"])
        diskFull = false
        center.start("https://models.test/model.gguf")
        val run = center.runJob()!!
        diskFull = true
        assertFalse(center.stop(run, byUser = true))
        assertEquals("cancelled", center.state())
    }

    @Test
    fun aStartOnAFullDiskStillRuns() {
        val center = center()
        diskFull = true
        center.start("https://models.test/model.gguf")
        assertEquals("running", center.state())
        assertNotNull(center.runJob())
    }

    @Test
    fun aFileCompletedOnAFullDiskIsStillCompletedInANewProcess() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            diskFull = true
            download()
            assertEquals("completed", center.state())
            assertEquals("completed", events.last()["state"])
            val restarted = center()
            assertEquals("completed", restarted.state())
            assertEquals(5000L, restarted.statuses().single()["totalBytes"])
        }
    }

    @Test
    fun aStopAfterARetryableFailureKeepsTheJob() {
        FixtureServer { send(it, 503) }.use { server ->
            val center = center()
            center.start(server.url())
            val run = center.runJob()!!
            download()
            assertEquals(listOf(true), finished)
            // The job hears of the stop before it hears of the finish.
            assertTrue(center.stop(run, byUser = false))
            assertEquals("running", center.state())
            assertFalse(center.stop(run, byUser = true))
            assertEquals("cancelled", center.state())
        }
    }

    @Test
    fun aStopOfAFinishedOrReplacedRunDoesNotReschedule() {
        FixtureServer { send(it, 503) }.use { server ->
            val center = center()
            center.start(server.url())
            val first = center.runJob()!!
            download()
            center.runJob()
            assertFalse(center.stop(first, byUser = false))
            download()
            center.cancel(id)
            assertFalse(center.stop(first, byUser = false))
        }
    }

    @Test
    fun anUnmeteredStartReplacesARunningJobThatAllowsAnyNetwork() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            center.start(id, server.url(), "model.gguf", null, emptyMap(), true)
            assertEquals(listOf(false, true), scheduler.unmetered)
            download()
            assertTrue(finished.isEmpty())
            assertEquals(0L, center.statuses().single()["receivedBytes"])
            assertNotNull(center.runJob())
        }
    }

    @Test
    fun aHiddenAppLeavesARunningJobUntilItCanReplaceIt() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            scheduler.refuse = true
            center.start(id, server.url(), "model.gguf", null, emptyMap(), true)
            scheduler.refuse = false
            center.start(id, server.url(), "model.gguf", null, emptyMap(), true)
            assertEquals(listOf(false, true), scheduler.unmetered)
        }
    }

    @Test
    fun userInfoAndAFragmentStayOffDisk() {
        val center = center()
        center.start("https://user:s3cret@models.test/model.gguf")
        assertFalse(onDisk().contains("s3cret"))
        center.discard(id)
        center.start("https://models.test/model.gguf#fr4gment")
        assertFalse(onDisk().contains("fr4gment"))
        assertNull(center().runJob())
    }

    @Test
    fun headersAloneAreCredentials() {
        center().start("https://models.test/model.gguf", headers = mapOf("x-key" to "h3ad"))
        assertNull(center().runJob())
    }

    @Test
    fun keepsLastModifiedForTheNextAttempt() {
        FixtureServer {
            send(it, 200, bytes.copyOf(1000), mapOf("Last-Modified" to "Mon"), length = 5000)
        }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            diskFull = false
            download()
            assertEquals("Mon", center.statuses().single()["lastModified"])
            assertEquals("Mon", server.requests.last()["if-range"])
        }
    }

    @Test
    fun progressStartsTheAttemptCountAgain() {
        var progress = false
        var sent = false
        FixtureServer {
            if (progress && !sent) {
                sent = true
                send(it, 200, bytes.copyOf(1000), mapOf("ETag" to "\"v1\""), length = 5000)
            } else {
                send(it, 503)
            }
        }.use { server ->
            val center = center()
            center.start(server.url())
            fun attempt() {
                center.runJob()
                download()
            }
            repeat(7) { attempt() }
            progress = true
            attempt()
            progress = false
            repeat(7) { attempt() }
            assertEquals("running", center.state())
            attempt()
            assertEquals("failed", center.state())
        }
    }

    @Test
    fun givesEachTransferItsOwnJob() {
        val center = center()
        center.start("https://models.test/model.gguf")
        center.start("b".repeat(64), "https://models.test/b.gguf", "b.gguf", null, emptyMap(), false)
        assertEquals(listOf(1, 2), scheduler.scheduled)
    }

    @Test
    fun aRefusedStartKeepsTheEarlierRecord() {
        FixtureServer { send(it, 404) }.use { server ->
            val center = center()
            center.start(server.url())
            center.runJob()
            download()
            scheduler.pending.clear()
            scheduler.refuse = true
            assertThrows(TransferException::class.java) { center.start(server.url()) }
            assertEquals("failed", center.state())
            assertEquals(404, center.statuses().single()["httpStatusCode"])
        }
    }

    @Test
    fun reportsProgressWhileRunning() {
        FixtureServer { send(it, 200, bytes) }.use { server ->
            val center = center()
            center.start(server.url())
            val received = mutableListOf<Long>()
            center.run(id, { bytes, _ -> received.add(bytes) }, {})
            download()
            assertEquals(5000L, received.last())
            assertTrue(events.any { it["state"] == "running" && it["receivedBytes"] != 0L })
        }
    }

    @Test
    fun aHiddenAppLeavesAWaitingJobsNetworkUntilItCanReplaceIt() {
        val center = center()
        center.start("https://models.test/model.gguf")
        scheduler.refuse = true
        center.start(id, "https://models.test/model.gguf", "model.gguf", null, emptyMap(), true)
        scheduler.refuse = false
        center.runJob()
        center.start(id, "https://models.test/model.gguf", "model.gguf", null, emptyMap(), true)
        assertEquals(listOf(false, true), scheduler.unmetered)
    }

    /** Runs jobs until the transfer ends, or for long enough to show it would not. */
    private fun TransferCenter.runToTheEnd() {
        var jobs = 0
        while (state() == "running" && jobs++ < 30) {
            runJob()
            download()
        }
    }

    @Test
    fun givesUpOnAServerThatNeverLetsItResume() {
        // Each response is cut off later than the one before.
        for (version in listOf<(Int) -> Map<String, String>>(
            { emptyMap() },
            { mapOf("ETag" to "\"$it\"") },
        )) {
            var responses = 0
            FixtureServer {
                responses++
                send(it, 200, bytes.copyOf(responses * 100), version(responses), length = 5000)
            }.use { server ->
                val center = center()
                center.start(server.url())
                center.runToTheEnd()
                assertEquals("failed", center.state())
                assertEquals(
                    "the server kept restarting it from the beginning",
                    center.statuses().single()["failureReason"],
                )
                assertTrue("${server.requests.size}", server.requests.size <= 10)
                center.discard(id)
            }
        }
    }

    @Test
    fun keepsTheRestartCountUntilTheTransferStartsAgain() {
        var responses = 0
        FixtureServer {
            responses++
            send(it, 200, bytes.copyOf(responses * 100), length = 5000)
        }.use { server ->
            val url = server.url("/model.gguf?download=true")
            val center = center()
            center.start(url)
            center.runToTheEnd()
            val used = server.requests.size
            // A new process reads the same record, so starting again counts afresh.
            val restarted = center()
            restarted.start(url)
            assertNull(restarted.statuses().single()["failureReason"])
            restarted.runToTheEnd()
            assertEquals("failed", restarted.state())
            // The bytes left by the failed transfer cost one of the new restarts.
            assertEquals(used - 1, server.requests.size - used)
        }
    }
}
