package app.rawboy.video

import app.rawboy.video.transfer.ShareFile
import app.rawboy.video.transfer.ShareTake
import app.rawboy.video.transfer.TransferRules
import app.rawboy.video.transfer.TransferServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL

class TransferServerTest {
    private val data = ByteArray(1_000_000) { (it * 31 + 7).toByte() }
    private val file = object : ShareFile {
        override val name = "VID_1.rbraw"
        override val length = data.size.toLong()
        override fun open(offset: Long): InputStream = ByteArrayInputStream(data, offset.toInt(), data.size - offset.toInt())
    }
    private val server = TransferServer("secret", { listOf(ShareTake("VID_1", "14 Dec 2026", listOf(file))) })
    private var port = 0

    @Before fun up() { port = server.start(0, bindHost = "127.0.0.1") }
    @After fun down() = server.stop()

    private fun get(path: String, method: String = "GET", range: String? = null, followRedirects: Boolean = true): HttpURLConnection =
        (URL("http://127.0.0.1:$port$path").openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = followRedirects
            if (range != null) setRequestProperty("Range", range)
        }

    @Test fun indexListsTakesAndLinksFiles() {
        val c = get("/secret/")
        assertEquals(200, c.responseCode)
        val html = c.inputStream.readBytes().decodeToString()
        assertTrue(html.contains("VID_1"))
        assertTrue(html.contains("href=\"f/VID_1/VID_1.rbraw\""))
    }

    @Test fun missingTrailingSlashRedirectsToIndex() {
        val c = get("/secret", followRedirects = false)
        assertEquals(302, c.responseCode)
        assertEquals("/secret/", c.getHeaderField("Location"))
    }

    @Test fun wrongOrMissingTokenIsNotFound() {
        assertEquals(404, get("/").responseCode)
        assertEquals(404, get("/secre/").responseCode)
        assertEquals(404, get("/other/f/VID_1/VID_1.rbraw").responseCode)
    }

    @Test fun servesWholeFile() {
        val c = get("/secret/f/VID_1/VID_1.rbraw")
        assertEquals(200, c.responseCode)
        assertEquals(data.size.toLong(), c.getHeaderField("Content-Length").toLong())
        assertTrue(c.getHeaderField("Content-Disposition").contains("VID_1.rbraw"))
        assertTrue(c.inputStream.readBytes().contentEquals(data))
    }

    @Test fun servesRangesForResume() {
        val c = get("/secret/f/VID_1/VID_1.rbraw", range = "bytes=999000-")
        assertEquals(206, c.responseCode)
        assertEquals("bytes 999000-999999/1000000", c.getHeaderField("Content-Range"))
        assertTrue(c.inputStream.readBytes().contentEquals(data.copyOfRange(999000, 1_000_000)))
        val mid = get("/secret/f/VID_1/VID_1.rbraw", range = "bytes=10-19")
        assertTrue(mid.inputStream.readBytes().contentEquals(data.copyOfRange(10, 20)))
        assertEquals(416, get("/secret/f/VID_1/VID_1.rbraw", range = "bytes=2000000-").responseCode)
    }

    @Test fun headHasLengthButNoBody() {
        val c = get("/secret/f/VID_1/VID_1.rbraw", method = "HEAD")
        assertEquals(200, c.responseCode)
        assertEquals(data.size.toLong(), c.getHeaderField("Content-Length").toLong())
    }

    @Test fun unknownFilesAndPathTricksAreNotFound() {
        assertEquals(404, get("/secret/f/VID_1/other.rbraw").responseCode)
        assertEquals(404, get("/secret/f/VID_2/VID_1.rbraw").responseCode)
        assertEquals(404, get("/secret/f/../../etc/passwd").responseCode)
        assertEquals(404, get("/secret/f/VID_1/..%2F..%2Fetc%2Fpasswd").responseCode)
    }

    @Test fun onlyReadsAreAllowed() {
        assertEquals(405, get("/secret/", method = "DELETE").responseCode)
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

    @Test fun tokensAreLongAndVary() {
        val a = TransferRules.newToken()
        assertEquals(12, a.length)
        assertTrue(a != TransferRules.newToken())
        assertEquals("http://10.0.0.5:8765/abc/", TransferRules.url("10.0.0.5", 8765, "abc"))
        assertTrue(TransferRules.idleExpired(1000, 0, 0, 500))
        assertFalse(TransferRules.idleExpired(1000, 0, 1, 500))
    }
}
