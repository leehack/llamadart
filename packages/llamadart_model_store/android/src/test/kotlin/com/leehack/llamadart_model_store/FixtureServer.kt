package com.leehack.llamadart_model_store

import java.io.Closeable
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread

/**
 * A local server that records each request's headers.
 *
 * Android unit tests compile without the JDK's HTTP server.
 */
internal class FixtureServer(private val handle: (Exchange) -> Unit) : Closeable {
    class Exchange(val path: String, val socket: Socket, val range: String?)

    private val server = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    val requests = mutableListOf<Map<String, String>>()

    init {
        thread(isDaemon = true) {
            while (!server.isClosed) {
                try {
                    server.accept().use(::serve)
                } catch (error: IOException) {
                    // Closed, or the client went away.
                }
            }
        }
    }

    private fun serve(socket: Socket) {
        val reader = socket.getInputStream().bufferedReader(Charsets.ISO_8859_1)
        val path = reader.readLine()?.split(' ')?.getOrNull(1) ?: return
        val headers = generateSequence { reader.readLine() }
            .takeWhile { it.isNotEmpty() }
            .associate {
                it.substringBefore(':').lowercase() to it.substringAfter(':').trim()
            }
        synchronized(requests) { requests.add(headers) }
        handle(Exchange(path, socket, headers["range"]))
    }

    fun url(path: String = "/model.gguf") = "http://127.0.0.1:${server.localPort}$path"

    override fun close() = server.close()

    companion object {
        /** A [length] beyond the body's cuts the response off. */
        fun send(
            exchange: Exchange,
            status: Int,
            body: ByteArray = ByteArray(0),
            headers: Map<String, String> = emptyMap(),
            length: Int = body.size,
        ) {
            val head = buildString {
                append("HTTP/1.1 $status Fixture\r\n")
                headers.forEach { (name, value) -> append("$name: $value\r\n") }
                append("Content-Length: $length\r\nConnection: close\r\n\r\n")
            }
            val output = exchange.socket.getOutputStream()
            output.write(head.toByteArray(Charsets.ISO_8859_1))
            output.write(body)
            output.flush()
        }
    }
}
