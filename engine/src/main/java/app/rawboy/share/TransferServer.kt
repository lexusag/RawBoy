package app.rawboy.share

import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.URLDecoder
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/** One file offered to the computer. Read-only: the server never writes, renames or deletes anything. */
interface ShareFile {
    /** Name the computer saves it under (`VID_20261214_101500.rbraw`); also the last part of its URL. */
    val name: String

    /** Size in bytes, fixed when the list was made. */
    val length: Long

    /** Stream positioned at [offset] (browsers resume and seek with `Range`). The server closes it. */
    fun open(offset: Long): InputStream
}

/** A take as the web page lists it: a title and the files that belong to it. */
data class ShareTake(val title: String, val subtitle: String, val files: List<ShareFile>)

/**
 * A tiny read-only HTTP/1.1 server that lists RAW takes and sends their files to a browser on the same network, so a
 * multi-gigabyte take goes from the phone to a PC without a cable, a cloud or a second copy on the phone.
 *
 * Every URL starts with a random [token] (`http://192.168.1.20:8765/k3x9…/`): anything else gets the same 404, so
 * someone else on the Wi-Fi cannot find the take list by guessing paths. Plain HTTP on the local network (no TLS
 * certificate a phone could get): the token is the access control, and the screen of the phone shows it only to
 * whoever holds the phone. Files are served by name from the [catalog], never by a path, so there is no way to ask
 * for anything else on the phone. `GET`, `HEAD` and a single `Range` are supported, which is what browsers and
 * download managers need to resume a 5 GB take.
 */
class TransferServer(
    private val token: String,
    private val catalog: () -> List<ShareTake>,
    private val listener: Listener = Listener.NONE,
    private val pageText: TransferPage.Text = TransferPage.Text.VIDEO,
) {
    interface Listener {
        /** A request with the right token arrived (keeps the idle timer fresh). */
        fun onRequest()

        /** A file is going out: [sent] of [total] bytes (the range's own length), [done] when it ended. */
        fun onProgress(name: String, sent: Long, total: Long, done: Boolean)

        companion object {
            val NONE = object : Listener {
                override fun onRequest() {}
                override fun onProgress(name: String, sent: Long, total: Long, done: Boolean) {}
            }
        }
    }

    private var server: ServerSocket? = null
    private val pool = Executors.newFixedThreadPool(MAX_CONNECTIONS) { r ->
        Thread(r, "RawBoy-transfer").apply { isDaemon = true }
    }
    private val clients = ConcurrentHashMap.newKeySet<Socket>()
    private val active = AtomicInteger(0)
    private val sentTotal = AtomicLong(0)

    /** Downloads running right now. */
    val activeTransfers: Int get() = active.get()

    /** Bytes sent since the server started (not counting page requests). */
    val bytesSent: Long get() = sentTotal.get()

    /**
     * Starts listening on [bindHost] (null = any interface, for tests), on [preferredPort] when it is free (a URL that
     * stays the same between runs) else any port on the same address.
     */
    fun start(preferredPort: Int = DEFAULT_PORT, bindHost: String? = null): Int {
        check(server == null) { "already started" }
        fun addr(port: Int) = if (bindHost != null) InetSocketAddress(bindHost, port) else InetSocketAddress(port)
        val s = try {
            ServerSocket().apply { reuseAddress = true; bind(addr(preferredPort)) }
        } catch (_: java.io.IOException) {
            ServerSocket().apply { reuseAddress = true; bind(addr(0)) }
        }
        server = s
        Thread({
            while (!s.isClosed) {
                val c = try { s.accept() } catch (_: java.io.IOException) { break }
                // Tracked from here, so stop() also closes a connection still waiting in the pool's queue.
                clients.add(c)
                runCatching { pool.execute { runCatching { serve(c) } } }
                    .onFailure { clients.remove(c); runCatching { c.close() } }
            }
        }, "RawBoy-transfer-accept").apply { isDaemon = true }.start()
        return s.localPort
    }

    fun stop() {
        runCatching { server?.close() }
        server = null
        pool.shutdownNow()
        // Blocking socket writes ignore interrupts: closing the sockets ends downloads in flight. Each is removed
        // as it is closed, so one added meanwhile isn't dropped unclosed.
        for (c in clients) {
            clients.remove(c)
            runCatching { c.close() }
        }
    }

    private fun serve(socket: Socket) {
        try {
            socket.use { sock ->
                serveOpen(sock)
            }
        } finally {
            clients.remove(socket)
        }
    }

    private fun serveOpen(sock: Socket) {
        sock.soTimeout = READ_TIMEOUT_MS
        sock.tcpNoDelay = true
        val input = sock.getInputStream().buffered(8192)
        val out = sock.getOutputStream()
        val req = try { readRequest(input) } catch (_: SocketTimeoutException) { return } ?: return
        if (req.method != "GET" && req.method != "HEAD") {
            return respond(out, 405, "Method Not Allowed", "text/plain", "Read-only.\n", head = false, extra = "Allow: GET, HEAD\r\n")
        }
        val head = req.method == "HEAD"
        val rawPath = req.path.substringBefore('?')
        val parts = rawPath.split('/').filter { it.isNotEmpty() }.map {
            runCatching { URLDecoder.decode(it.replace("+", "%2B"), "UTF-8") }.getOrDefault("")
        }
        if (parts.isEmpty() || !tokenMatches(parts[0])) {
            // A 4-character token can be guessed, so wrong guesses are rationed (the connection is just dropped past
            // the limit) and never count as activity: guessing cannot keep sharing alive.
            if (!missAllowed(System.currentTimeMillis())) return
            return respond(out, 404, "Not Found", "text/plain", "Not found.\n", head)
        }
        listener.onRequest()
        when {
            parts.size == 1 && !rawPath.endsWith("/") ->
                respond(out, 302, "Found", "text/plain", "", head, extra = "Location: /$token/\r\n")
            parts.size == 1 -> respond(out, 200, "OK", "text/html; charset=utf-8", TransferPage.index(catalog(), pageText), head)
            parts.size == 2 && parts[1] == ALL_ZIP_NAME -> sendAllZip(out, head)
            parts.size == 3 && parts[1] == "z" && parts[2].endsWith(".zip") ->
                sendTakeZip(out, parts[2].removeSuffix(".zip"), head)
            parts.size == 4 && parts[1] == "f" -> sendFile(out, req, parts[2], parts[3], head)
            else -> notFound(out, head)
        }
    }

    private var missWindowStart = 0L
    private var missCount = 0

    /** At most [MAX_MISSES_PER_SECOND] wrong-token requests are answered each second; a good token is never limited. */
    @Synchronized
    private fun missAllowed(nowMs: Long): Boolean {
        if (nowMs - missWindowStart >= 1000L) { missWindowStart = nowMs; missCount = 0 }
        return ++missCount <= MAX_MISSES_PER_SECOND
    }

    private fun notFound(out: OutputStream, head: Boolean) = respond(out, 404, "Not Found", "text/plain", "Not found.\n", head)

    private fun tokenMatches(candidate: String) =
        MessageDigest.isEqual(candidate.lowercase(Locale.ROOT).toByteArray(), token.lowercase(Locale.ROOT).toByteArray())

    private fun sendAllZip(out: OutputStream, head: Boolean) {
        val takes = catalog().filter { it.files.isNotEmpty() }
        if (takes.isEmpty()) return notFound(out, head)
        sendZip(out, ALL_ZIP_DOWNLOAD_NAME, takes, head)
    }

    private fun sendTakeZip(out: OutputStream, takeTitle: String, head: Boolean) {
        val take = catalog().firstOrNull { it.title == takeTitle && it.files.isNotEmpty() }
            ?: return notFound(out, head)
        val safeName = "${takeTitle.replace(Regex("[^A-Za-z0-9._-]"), "_")}.zip"
        sendZip(out, safeName, listOf(take), head)
    }

    private fun sendZip(out: OutputStream, zipName: String, takes: List<ShareTake>, head: Boolean) {
        val plan = StreamingZipWriter.plan(StreamingZipWriter.entriesFor(takes))
        val total = plan.totalBytes
        val header = buildString {
            append("HTTP/1.1 200 OK\r\n")
            append("Content-Type: application/zip\r\n")
            append("Content-Length: $total\r\n")
            append("Accept-Ranges: none\r\n")
            append("Content-Disposition: attachment; filename=\"$zipName\"\r\n")
            append("Cache-Control: no-store\r\nConnection: close\r\n\r\n")
        }
        out.write(header.toByteArray(Charsets.ISO_8859_1))
        if (head) { out.flush(); return }

        active.incrementAndGet()
        var sent = 0L
        var lastReport = 0L
        var lastReportMs = 0L
        try {
            StreamingZipWriter.write(plan, out, BUFFER) { n ->
                sent += n
                sentTotal.addAndGet(n.toLong())
                val now = System.currentTimeMillis()
                if (sent - lastReport >= REPORT_BYTES && now - lastReportMs >= REPORT_MS) {
                    lastReport = sent; lastReportMs = now
                    listener.onProgress(zipName, sent, total, false)
                }
            }
        } finally {
            active.decrementAndGet()
            listener.onProgress(zipName, sent, total, true)
        }
    }

    private fun sendFile(out: OutputStream, req: Request, takeTitle: String, fileName: String, head: Boolean) {
        val file = catalog().firstOrNull { it.title == takeTitle }?.files?.firstOrNull { it.name == fileName }
            ?: return notFound(out, head)
        val total = file.length
        val range = parseRange(req.headers["range"], total)
        if (range == RangeResult.Unsatisfiable) {
            return respond(out, 416, "Range Not Satisfiable", "text/plain", "", head, extra = "Content-Range: bytes */$total\r\n")
        }
        val (start, end) = (range as? RangeResult.Part)?.let { it.start to it.end } ?: (0L to total - 1)
        val length = if (total == 0L) 0 else end - start + 1
        val partial = range is RangeResult.Part
        val safeName = fileName.replace(Regex("[^A-Za-z0-9._-]"), "_")
        val header = buildString {
            append(if (partial) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
            append("Content-Type: ${mimeOf(fileName)}\r\n")
            append("Content-Length: $length\r\n")
            append("Accept-Ranges: bytes\r\n")
            if (partial) append("Content-Range: bytes $start-$end/$total\r\n")
            append("Content-Disposition: attachment; filename=\"$safeName\"\r\n")
            append("Cache-Control: no-store\r\nConnection: close\r\n\r\n")
        }
        out.write(header.toByteArray(Charsets.ISO_8859_1))
        if (head || length == 0L) { out.flush(); return }

        active.incrementAndGet()
        var sent = 0L
        var lastReport = 0L
        var lastReportMs = 0L
        try {
            file.open(start).use { src ->
                val buf = ByteArray(BUFFER)
                while (sent < length) {
                    if (Thread.currentThread().isInterrupted) break
                    val n = src.read(buf, 0, minOf(buf.size.toLong(), length - sent).toInt())
                    if (n <= 0) break
                    out.write(buf, 0, n)
                    sent += n
                    sentTotal.addAndGet(n.toLong())
                    val now = System.currentTimeMillis()
                    if (sent - lastReport >= REPORT_BYTES && now - lastReportMs >= REPORT_MS) {
                        lastReport = sent; lastReportMs = now
                        listener.onProgress(fileName, sent, length, false)
                    }
                }
                out.flush()
            }
        } finally {
            active.decrementAndGet()
            listener.onProgress(fileName, sent, length, true)
        }
    }

    private fun respond(
        out: OutputStream,
        code: Int,
        reason: String,
        type: String,
        body: String,
        head: Boolean,
        extra: String = "",
    ) {
        val bytes = body.toByteArray(Charsets.UTF_8)
        val header = "HTTP/1.1 $code $reason\r\nContent-Type: $type\r\nContent-Length: ${bytes.size}\r\n" +
            "Cache-Control: no-store\r\nConnection: close\r\n$extra\r\n"
        out.write(header.toByteArray(Charsets.ISO_8859_1))
        if (!head) out.write(bytes)
        out.flush()
    }

    class Request(val method: String, val path: String, val headers: Map<String, String>)

    sealed interface RangeResult {
        data object Whole : RangeResult
        data object Unsatisfiable : RangeResult
        data class Part(val start: Long, val end: Long) : RangeResult
    }

    companion object {
        const val DEFAULT_PORT = 8765
        const val ALL_ZIP_NAME = "all.zip"
        const val ALL_ZIP_DOWNLOAD_NAME = "rawboy-takes.zip"
        private const val MAX_CONNECTIONS = 12
        private const val MAX_MISSES_PER_SECOND = 10
        private const val READ_TIMEOUT_MS = 30_000
        private const val BUFFER = 256 * 1024
        private const val REPORT_BYTES = 4L * 1024 * 1024
        private const val REPORT_MS = 250L
        private const val MAX_HEADER_BYTES = 16 * 1024

        /** Reads the request line and headers (lower-cased names); null for an empty or malformed request. */
        internal fun readRequest(input: InputStream): Request? {
            val lines = ArrayList<String>()
            var total = 0
            while (true) {
                val sb = StringBuilder()
                while (true) {
                    val b = input.read()
                    if (b < 0) return null
                    total++
                    if (total > MAX_HEADER_BYTES) return null
                    if (b == '\n'.code) break
                    if (b != '\r'.code) sb.append(b.toChar())
                }
                if (sb.isEmpty()) break
                lines += sb.toString()
            }
            val first = lines.firstOrNull()?.split(' ') ?: return null
            if (first.size < 2) return null
            val headers = lines.drop(1).mapNotNull {
                val i = it.indexOf(':')
                if (i <= 0) null else it.substring(0, i).trim().lowercase(Locale.ROOT) to it.substring(i + 1).trim()
            }.toMap()
            return Request(first[0].uppercase(Locale.ROOT), first[1], headers)
        }

        /** One `bytes=a-b`, `a-` or `-n` range; anything else (several ranges, other units) serves the whole file. */
        fun parseRange(header: String?, total: Long): RangeResult {
            if (header == null || !header.startsWith("bytes=") || header.contains(',')) return RangeResult.Whole
            val spec = header.removePrefix("bytes=").trim()
            val dash = spec.indexOf('-')
            if (dash < 0) return RangeResult.Whole
            val a = spec.substring(0, dash).trim()
            val b = spec.substring(dash + 1).trim()
            val start: Long
            val end: Long
            if (a.isEmpty()) {
                val n = b.toLongOrNull() ?: return RangeResult.Whole
                if (n <= 0 || total == 0L) return RangeResult.Unsatisfiable
                start = maxOf(0L, total - n); end = total - 1
            } else {
                start = a.toLongOrNull() ?: return RangeResult.Whole
                end = if (b.isEmpty()) total - 1 else minOf(b.toLongOrNull() ?: return RangeResult.Whole, total - 1)
                if (start >= total || end < start) return RangeResult.Unsatisfiable
            }
            return RangeResult.Part(start, end)
        }

        fun mimeOf(name: String): String = when (name.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
            "json" -> "application/json"
            "wav" -> "audio/wav"
            else -> "application/octet-stream"
        }

        fun encode(segment: String): String = URLEncoder.encode(segment, "UTF-8").replace("+", "%20")
    }
}
