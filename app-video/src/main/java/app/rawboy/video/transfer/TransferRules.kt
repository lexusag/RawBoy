package app.rawboy.video.transfer

import java.security.SecureRandom

/** Pure rules for the Send to PC feature (JVM-tested). */
object TransferRules {
    /** A network interface and its IPv4 address, as `NetworkInterface` reports them. */
    data class Candidate(val interfaceName: String, val address: String)

    /**
     * Lower is better, -1 = never offer. Wi-Fi first, then the phone's own hotspot, then USB/Ethernet adapters;
     * mobile data, VPNs and loopback are left out (the PC cannot reach them).
     */
    fun rank(interfaceName: String): Int {
        val n = interfaceName.lowercase()
        return when {
            n.startsWith("wlan") -> 0
            n.startsWith("ap") || n.startsWith("swlan") || n.startsWith("softap") -> 1
            n.startsWith("eth") || n.startsWith("rndis") || n.startsWith("usb") || n.startsWith("ncm") -> 2
            else -> -1
        }
    }

    /** True for 10/8, 172.16/12 and 192.168/16 (what a router or a hotspot hands out). */
    fun isPrivateIpv4(address: String): Boolean {
        val p = address.split('.').mapNotNull { it.toIntOrNull() }
        if (p.size != 4) return false
        return p[0] == 10 || (p[0] == 172 && p[1] in 16..31) || (p[0] == 192 && p[1] == 168)
    }

    /** The address to show, or null when the phone is on no local network. */
    fun pickHost(candidates: List<Candidate>): String? = candidates
        .filter { rank(it.interfaceName) >= 0 && isPrivateIpv4(it.address) }
        .minByOrNull { rank(it.interfaceName) }
        ?.address

    private const val ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"

    /** 4 characters of a 31-letter alphabet (~923k combinations), without look-alikes (0/o, 1/l/i). */
    fun newToken(random: SecureRandom = SecureRandom()): String =
        buildString { repeat(TOKEN_LENGTH) { append(ALPHABET[random.nextInt(ALPHABET.length)]) } }

    const val TOKEN_LENGTH = 4

    /** Full clickable URL (for QR code and clipboard); the server redirects `/<token>` to `/<token>/`. */
    fun url(host: String, port: Int, token: String): String = "http://$host:$port/$token"

    /** Shorter form to type into a browser address bar (without `http://`). */
    fun displayUrl(url: String): String = url.removePrefix("http://")

    /** Sharing stops by itself after [timeoutMs] with no request and no download running (battery, and an open port). */
    fun idleExpired(nowMs: Long, lastActivityMs: Long, activeTransfers: Int, timeoutMs: Long): Boolean =
        activeTransfers == 0 && nowMs - lastActivityMs >= timeoutMs
}
