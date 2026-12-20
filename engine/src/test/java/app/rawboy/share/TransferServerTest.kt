package app.rawboy.share

import app.rawboy.share.ShareFile
import app.rawboy.share.ShareTake
import app.rawboy.share.StreamingZipWriter
import app.rawboy.share.TransferRules
import app.rawboy.share.TransferServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.util.zip.ZipFile
import java.util.zip.ZipInputStream

class TransferServerTest {
    private val data = ByteArray(1_000_000) { (it * 31 + 7).toByte() }
    private val wavData = ByteArray(4096) { (it * 13 + 3).toByte() }
    private val take2Data = ByteArray(8192) { (it * 17 + 5).toByte() }

    private fun memFile(name: String, bytes: ByteArray) = object : ShareFile {
        override val name = name
        override val length = bytes.size.toLong()
        override fun open(offset: Long): InputStream = ByteArrayInputStream(bytes, offset.toInt(), bytes.size - offset.toInt())
    }

    private val takes = listOf(
        ShareTake("VID_1", "14 Dec 2026", listOf(memFile("VID_1.rbraw", data), memFile("VID_1.wav", wavData))),
        ShareTake("VID_2", "15 Dec 2026", listOf(memFile("VID_2.rbraw", take2Data))),
    )
    private val server = TransferServer("k3x9", { takes })
    private var port = 0

    @Before fun up() { port = server.start(0, bindHost = "127.0.0.1") }
    @After fun down() = server.stop()

    private fun get(path: String, method: String = "GET", range: String? = null, followRedirects: Boolean = true): HttpURLConnection =
        (URL("http://127.0.0.1:$port$path").openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = followRedirects
            if (range != null) setRequestProperty("Range", range)
        }

    @Test fun indexListsTakesFilesAndZipLinks() {
        val c = get("/k3x9/")
        assertEquals(200, c.responseCode)
        val html = c.inputStream.readBytes().decodeToString()
        assertTrue(html.contains("VID_1"))
        assertTrue(html.contains("href=\"f/VID_1/VID_1.rbraw\""))
        assertTrue(html.contains("href=\"z/VID_1.zip\""))
        assertTrue(html.contains("href=\"all.zip\""))
    }

    @Test fun missingTrailingSlashRedirectsAndTokenIsCaseInsensitive() {
        val c = get("/k3x9", followRedirects = false)
        assertEquals(302, c.responseCode)
        assertEquals("/k3x9/", c.getHeaderField("Location"))
        assertEquals(200, get("/K3X9/").responseCode)
    }

    @Test fun wrongOrMissingTokenIsNotFound() {
        assertEquals(404, get("/").responseCode)
        assertEquals(404, get("/k3x/").responseCode)
        assertEquals(404, get("/other/f/VID_1/VID_1.rbraw").responseCode)
        assertEquals(404, get("/other/all.zip").responseCode)
    }

    @Test fun wrongTokenGuessesAreRationedAndDoNotKeepSharingAlive() {
        var requests = 0
        val s = TransferServer("k3x9", { takes }, object : TransferServer.Listener {
            override fun onRequest() { requests++ }
            override fun onProgress(name: String, sent: Long, total: Long, done: Boolean) {}
        })
        val p = s.start(0, bindHost = "127.0.0.1")
        try {
            fun code(path: String) = try {
                (URL("http://127.0.0.1:$p$path").openConnection() as HttpURLConnection).responseCode
            } catch (_: java.io.IOException) { -1 }
            val codes = (0 until 40).map { code("/aaa$it/") }
            assertEquals(0, requests)
            assertTrue(codes.count { it == 404 } in 1..11)
            assertTrue(codes.any { it == -1 })
            assertEquals(200, code("/k3x9/"))
            assertEquals(1, requests)
        } finally { s.stop() }
    }

    @Test fun servesWholeFile() {
        val c = get("/k3x9/f/VID_1/VID_1.rbraw")
        assertEquals(200, c.responseCode)
        assertEquals(data.size.toLong(), c.getHeaderField("Content-Length").toLong())
        assertTrue(c.getHeaderField("Content-Disposition").contains("VID_1.rbraw"))
        assertTrue(c.inputStream.readBytes().contentEquals(data))
    }

    @Test fun servesSingleTakeZipAndMatchesContentLength() {
        val head = get("/k3x9/z/VID_1.zip", method = "HEAD")
        assertEquals(200, head.responseCode)
        assertEquals("application/zip", head.getHeaderField("Content-Type"))
        val expectedLength = head.getHeaderField("Content-Length").toLong()

        val c = get("/k3x9/z/VID_1.zip")
        assertEquals(200, c.responseCode)
        assertEquals(expectedLength, c.getHeaderField("Content-Length").toLong())
        assertTrue(c.getHeaderField("Content-Disposition").contains("VID_1.zip"))
        val zipBytes = c.inputStream.readBytes()
        assertEquals(expectedLength, zipBytes.size.toLong())

        val extracted = readZipEntries(zipBytes)
        assertEquals(setOf("VID_1/VID_1.rbraw", "VID_1/VID_1.wav"), extracted.keys)
        assertTrue(extracted["VID_1/VID_1.rbraw"]!!.contentEquals(data))
        assertTrue(extracted["VID_1/VID_1.wav"]!!.contentEquals(wavData))

        val tmp = File.createTempFile("rawboy-take", ".zip")
        try {
            tmp.writeBytes(zipBytes)
            ZipFile(tmp).use { zf ->
                assertTrue(zf.getInputStream(zf.getEntry("VID_1/VID_1.rbraw")).readBytes().contentEquals(data))
                assertTrue(zf.getInputStream(zf.getEntry("VID_1/VID_1.wav")).readBytes().contentEquals(wavData))
            }
        } finally {
            tmp.delete()
        }
    }

    @Test fun servesAllTakesZip() {
        val c = get("/k3x9/all.zip")
        assertEquals(200, c.responseCode)
        assertEquals("application/zip", c.getHeaderField("Content-Type"))
        assertTrue(c.getHeaderField("Content-Disposition").contains("rawboy-takes.zip"))
        val zipBytes = c.inputStream.readBytes()
        assertEquals(c.getHeaderField("Content-Length").toLong(), zipBytes.size.toLong())

        val extracted = readZipEntries(zipBytes)
        assertEquals(setOf("VID_1/VID_1.rbraw", "VID_1/VID_1.wav", "VID_2/VID_2.rbraw"), extracted.keys)
        assertTrue(extracted["VID_1/VID_1.rbraw"]!!.contentEquals(data))
        assertTrue(extracted["VID_1/VID_1.wav"]!!.contentEquals(wavData))
        assertTrue(extracted["VID_2/VID_2.rbraw"]!!.contentEquals(take2Data))
    }

    @Test fun zipEntryFolderNeverEscapes() {
        val file = memFile("a.rbraw", ByteArray(1))
        val names = StreamingZipWriter.entriesFor(
            listOf("..", " ", "a/b", "ok").map { ShareTake(it, "", listOf(file)) },
        ).map { it.name }
        assertEquals(listOf("take/a.rbraw", "take/a.rbraw", "a_b/a.rbraw", "ok/a.rbraw"), names)
    }

    @Test fun zip64PlanActivatesAbove4GiB() {
        val fiveGiB = 5L * 1024 * 1024 * 1024
        val bigFile = object : ShareFile {
            override val name = "BIG.rbraw"
            override val length = fiveGiB
            override fun open(offset: Long): InputStream = error("not read in plan")
        }
        val smallPlan = StreamingZipWriter.plan(StreamingZipWriter.entriesFor(takes))
        assertFalse(smallPlan.eocdNeedsZip64)
        assertFalse(smallPlan.entries.any { it.sizeNeedsZip64 || it.offsetNeedsZip64 })

        val bigPlan = StreamingZipWriter.plan(listOf(StreamingZipWriter.Entry("BIG.rbraw", bigFile)))
        assertTrue(bigPlan.entries[0].sizeNeedsZip64)
        assertTrue(bigPlan.eocdNeedsZip64)
        assertTrue(bigPlan.totalBytes > fiveGiB)
    }

    @Test fun servesRangesForResume() {
        val c = get("/k3x9/f/VID_1/VID_1.rbraw", range = "bytes=999000-")
        assertEquals(206, c.responseCode)
        assertEquals("bytes 999000-999999/1000000", c.getHeaderField("Content-Range"))
        assertTrue(c.inputStream.readBytes().contentEquals(data.copyOfRange(999000, 1_000_000)))
        val mid = get("/k3x9/f/VID_1/VID_1.rbraw", range = "bytes=10-19")
        assertTrue(mid.inputStream.readBytes().contentEquals(data.copyOfRange(10, 20)))
        assertEquals(416, get("/k3x9/f/VID_1/VID_1.rbraw", range = "bytes=2000000-").responseCode)
    }

    @Test fun headHasLengthButNoBody() {
        val c = get("/k3x9/f/VID_1/VID_1.rbraw", method = "HEAD")
        assertEquals(200, c.responseCode)
        assertEquals(data.size.toLong(), c.getHeaderField("Content-Length").toLong())
    }

    @Test fun unknownFilesAndPathTricksAreNotFound() {
        assertEquals(404, get("/k3x9/f/VID_1/other.rbraw").responseCode)
        assertEquals(404, get("/k3x9/f/VID_2/VID_1.rbraw").responseCode)
        assertEquals(404, get("/k3x9/f/../../etc/passwd").responseCode)
        assertEquals(404, get("/k3x9/f/VID_1/..%2F..%2Fetc%2Fpasswd").responseCode)
        assertEquals(404, get("/k3x9/z/UNKNOWN.zip").responseCode)
        assertEquals(404, get("/k3x9/z/..%2FVID_1.zip").responseCode)
    }

    @Test fun onlyReadsAreAllowed() {
        assertEquals(405, get("/k3x9/", method = "DELETE").responseCode)
    }

    @Test fun rangeParsing() {
        val p = TransferServer.Companion::parseRange
        assertEquals(TransferServer.RangeResult.Whole, p(null, 100))
        assertEquals(TransferServer.RangeResult.Part(0, 9), p("bytes=0-9", 100))
        assertEquals(TransferServer.RangeResult.Part(90, 99), p("bytes=-10", 100))
        assertEquals(TransferServer.RangeResult.Part(50, 99), p("bytes=50-500", 100))
        assertEquals(TransferServer.RangeResult.Unsatisfiable, p("bytes=100-", 100))
        assertEquals(TransferServer.RangeResult.Whole, p("bytes=0-1,5-6", 100))
    }

    @Test fun rulesPickWifiAndRefuseMobileData() {
        val wifi = TransferRules.Candidate("wlan0", "192.168.1.20")
        val cell = TransferRules.Candidate("rmnet_data1", "10.20.30.40")
        val hotspot = TransferRules.Candidate("ap0", "192.168.43.1")
        assertEquals("192.168.1.20", TransferRules.pickHost(listOf(cell, hotspot, wifi)))
        assertEquals("192.168.43.1", TransferRules.pickHost(listOf(cell, hotspot)))
        assertEquals(null, TransferRules.pickHost(listOf(cell)))
        assertEquals(null, TransferRules.pickHost(listOf(TransferRules.Candidate("wlan0", "100.64.1.2"))))
        assertTrue(TransferRules.isPrivateIpv4("172.31.0.1"))
        assertFalse(TransferRules.isPrivateIpv4("172.32.0.1"))
    }

    @Test fun tokensAreShortAndVary() {
        val a = TransferRules.newToken()
        assertEquals(TransferRules.TOKEN_LENGTH, a.length)
        assertEquals(4, a.length)
        assertTrue(a != TransferRules.newToken())
        val full = TransferRules.url("10.0.0.5", 8765, "k3x9")
        assertEquals("http://10.0.0.5:8765/k3x9", full)
        assertEquals("10.0.0.5:8765/k3x9", TransferRules.displayUrl(full))
        assertTrue(TransferRules.idleExpired(1000, 0, 0, 500))
        assertFalse(TransferRules.idleExpired(1000, 0, 1, 500))
    }

    @Test fun stopAbortsInFlightDownload() {
        val started = java.util.concurrent.CountDownLatch(1)
        val slow = object : ShareFile {
            override val name = "slow.bin"
            override val length = 10_000_000L
            override fun open(offset: Long): InputStream = object : InputStream() {
                override fun read(): Int = read(ByteArray(1), 0, 1)
                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    started.countDown()
                    Thread.sleep(50)
                    return minOf(len, 1024)
                }
            }
        }
        val s = TransferServer("k3x9", { listOf(ShareTake("SLOW", "test", listOf(slow))) })
        val p = s.start(0, bindHost = "127.0.0.1")
        val done = java.util.concurrent.CountDownLatch(1)
        var received = 0L
        val client = Thread {
            try {
                val c = URL("http://127.0.0.1:$p/k3x9/f/SLOW/slow.bin").openConnection() as HttpURLConnection
                c.inputStream.use { inp ->
                    val buf = ByteArray(4096)
                    while (true) {
                        val n = inp.read(buf)
                        if (n <= 0) break
                        received += n
                    }
                }
            } catch (_: java.io.IOException) {
            } finally {
                done.countDown()
            }
        }.apply { isDaemon = true; start() }
        assertTrue(started.await(5, java.util.concurrent.TimeUnit.SECONDS))
        s.stop()
        assertTrue("client should finish promptly after stop()", done.await(5, java.util.concurrent.TimeUnit.SECONDS))
        assertTrue("download should be cut short (received $received)", received < slow.length)
        client.join(1000)
    }

    private fun readZipEntries(bytes: ByteArray): Map<String, ByteArray> {
        val out = LinkedHashMap<String, ByteArray>()
        ZipInputStream(ByteArrayInputStream(bytes)).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                out[entry.name] = zis.readBytes()
                zis.closeEntry()
            }
        }
        return out
    }
}
