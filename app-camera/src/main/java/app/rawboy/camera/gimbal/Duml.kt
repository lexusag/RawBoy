package app.rawboy.camera.gimbal

import kotlin.math.roundToInt

/**
 * DUML, the framing DJI's Osmo Mobile gimbals speak over Bluetooth LE. DJI doesn't publish it; the layout is what the
 * community worked out (docs/camera.md, Osmo Mobile). A frame:
 *
 * `55 | length (10 bits) + version (6) | CRC-8 of these 3 bytes | sender | receiver | sequence (2) | flags | set | id |
 * payload | CRC-16 of everything before it`, numbers little-endian.
 *
 * The only thing ever sent is [speed]: no calibration, settings, reset or firmware command exists in this app.
 */
object Duml {
    private const val START = 0x55
    private const val VERSION = 1
    private const val APP = 0x02
    private const val GIMBAL = 0x04
    /** Header, sequence, flags and command before the payload, and the CRC after it. */
    private const val BEFORE = 11
    private const val AFTER = 2

    /** The command set of gimbals, and the commands of it that are used here. */
    const val SET_GIMBAL = 0x04
    const val ID_SPEED = 0x0C
    /** The gimbal says what model it is (first payload byte). */
    const val ID_TYPE = 0x1C
    /** The handle's stick and buttons, ~18 a second ([OsmoHandle]). */
    const val ID_HANDLE = 0x57

    /** The gimbal's own limit is higher; nothing here needs more. */
    const val MAX_SPEED = 120f

    class Frame(val set: Int, val id: Int, val payload: ByteArray)

    /**
     * Turns the gimbal at [yaw] and [pitch] degrees a second (positive: clockwise seen from above, and the back camera
     * up) for [seconds]; then it stops by itself, so an app that hangs can't leave it turning.
     */
    fun speed(yaw: Float, pitch: Float, seconds: Float, sequence: Int): ByteArray {
        val p = ByteArray(8)
        put16(p, 0, tenths(yaw))
        // Bytes 2-3 are roll: always 0, the gimbal keeps the horizon.
        put16(p, 4, tenths(pitch))
        p[6] = 0x80.toByte() // speeds are to be obeyed
        p[7] = (seconds * 10f).roundToInt().coerceIn(1, 255).toByte()
        return frame(SET_GIMBAL, ID_SPEED, p, sequence)
    }

    private fun tenths(v: Float) = if (v.isFinite()) (v.coerceIn(-MAX_SPEED, MAX_SPEED) * 10f).roundToInt() else 0

    internal fun frame(set: Int, id: Int, payload: ByteArray, sequence: Int): ByteArray {
        val size = BEFORE + payload.size + AFTER
        val b = ByteArray(size)
        b[0] = START.toByte()
        b[1] = size.toByte()
        b[2] = ((VERSION shl 2) or (size shr 8 and 3)).toByte()
        b[3] = crc8(b, 0, 3).toByte()
        b[4] = APP.toByte()
        b[5] = GIMBAL.toByte()
        put16(b, 6, sequence)
        b[8] = 0 // no answer wanted
        b[9] = set.toByte()
        b[10] = id.toByte()
        payload.copyInto(b, BEFORE)
        put16(b, size - AFTER, crc16(b, 0, size - AFTER))
        return b
    }

    private fun put16(b: ByteArray, at: Int, v: Int) {
        b[at] = v.toByte()
        b[at + 1] = (v shr 8).toByte()
    }

    private fun crc8(b: ByteArray, from: Int, count: Int) = crc(b, from, count, 0x77, 0x8C)

    private fun crc16(b: ByteArray, from: Int, count: Int) = crc(b, from, count, 0x3692, 0x8408)

    private fun crc(b: ByteArray, from: Int, count: Int, seed: Int, polynomial: Int): Int {
        var c = seed
        for (i in from until from + count) {
            c = c xor (b[i].toInt() and 0xFF)
            repeat(8) { c = if (c and 1 != 0) (c ushr 1) xor polynomial else c ushr 1 }
        }
        return c
    }

    /** Puts frames back together from Bluetooth notifications, which split and join them as they like. One thread. */
    class Parser {
        private var held = ByteArray(0)

        fun reset() {
            held = ByteArray(0)
        }

        fun feed(data: ByteArray): List<Frame> {
            val b = held + data
            val out = ArrayList<Frame>(2)
            var i = 0
            while (i < b.size) {
                if (b[i] != START.toByte()) {
                    i++
                    continue
                }
                if (b.size - i < 4) break
                val size = (b[i + 1].toInt() and 0xFF) or (b[i + 2].toInt() and 3 shl 8)
                if (size < BEFORE + AFTER || crc8(b, i, 3) != (b[i + 3].toInt() and 0xFF)) {
                    i++
                    continue
                }
                if (b.size - i < size) break
                val end = i + size
                val sum = (b[end - 2].toInt() and 0xFF) or (b[end - 1].toInt() and 0xFF shl 8)
                if (crc16(b, i, size - AFTER) != sum) {
                    i++
                    continue
                }
                out += Frame(b[i + 9].toInt() and 0xFF, b[i + 10].toInt() and 0xFF, b.copyOfRange(i + BEFORE, end - AFTER))
                i = end
            }
            // At most one unfinished frame (< 1024 bytes) is left.
            held = b.copyOfRange(i, b.size)
            return out
        }
    }
}
