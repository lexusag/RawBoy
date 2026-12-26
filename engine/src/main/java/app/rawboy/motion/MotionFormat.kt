package app.rawboy.motion

import java.io.ByteArrayInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.LinkedBlockingQueue

/**
 * The `.motion` file written next to a video when Settings › Experimental › *Save motion data with videos* is on: what
 * a stabilizer needs to steady the video afterwards (video-stabilization plan, Phase 0). Pure JVM, no Android types,
 * so the JVM tests and later readers (web, desktop, `tools/motion/dump.py`) share one definition.
 *
 * Layout, little-endian:
 * - `RBMOTION` (8 bytes), u16 [VERSION], u32 header length, the header: UTF-8 JSON (lens, stream, sensors, device).
 * - Records, each a u8 tag then its fields ([GYRO], [ACCEL], [FRAME], [ENCODED], [ZOOM], [END]). Times are ns on the
 *   camera's sensor clock (CLOCK_BOOTTIME where the camera's timestamp source is REALTIME, as SensorEvent's).
 *   Unknown longs are -1, unknown floats NaN. A file cut short (the app was killed) still reads up to its last whole
 *   record; [MotionData.ended] tells.
 */
object MotionFormat {
    const val VERSION = 1
    val MAGIC = "RBMOTION".toByteArray(Charsets.US_ASCII)

    /** t, angular rate x y z (rad/s, device axes), the uncalibrated sensor's drift estimate x y z (NaN if calibrated). */
    const val GYRO: Int = 1

    /** t, acceleration x y z (m/s², device axes, gravity included). */
    const val ACCEL: Int = 2

    /** One camera frame's metadata ([Frame]). */
    const val FRAME: Int = 3

    /** A frame that went into the file: its sensor timestamp and its presentation time in the MP4 (ns). */
    const val ENCODED: Int = 4

    /** From the encoded frame with this sensor timestamp on, the file shows the centre 1 / zoom of the frame (1 before the first). */
    const val ZOOM: Int = 5

    /** The recording ended normally: t (elapsedRealtimeNanos), the recording's start (its PTS 0) and the clock offset. */
    const val END: Int = 255
}

/** One camera frame (a preview result of the streamed lens). */
class MotionFrame(
    /** SENSOR_TIMESTAMP: start of exposure of the first row. */
    val t: Long,
    val exposureNs: Long,
    val frameDurationNs: Long,
    /** SENSOR_ROLLING_SHUTTER_SKEW: first row to last row. */
    val skewNs: Long,
    /** LENS_FOCUS_DISTANCE in diopters (0 = infinity). */
    val focusDiopters: Float,
    /** LENS_FOCAL_LENGTH in mm. */
    val focalLengthMm: Float,
    /** LENS_OPTICAL_STABILIZATION_MODE the camera applied (0 off, 1 on, -1 unknown). */
    val oisMode: Int,
    /** LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID, or "" when not reported. */
    val physicalId: String,
    /** SCALER_CROP_REGION left, top, right, bottom (active array pixels), or all -1. */
    val crop: IntArray,
    /** LENS_INTRINSIC_CALIBRATION (fx, fy, cx, cy, s) of this frame, or empty. */
    val intrinsics: FloatArray,
    /** STATISTICS_OIS_SAMPLES: (t, x shift, y shift in active array pixels) triples, flattened as t in [oisT]. */
    val oisT: LongArray,
    val oisX: FloatArray,
    val oisY: FloatArray,
)

/**
 * Thread-safe writer of a `.motion` stream. Every call writes one whole record. When [async] is true, serialized
 * records are handed to a dedicated writer thread so callers on the GL or camera thread never block on disk flushes.
 */
class MotionWriter(private val out: OutputStream, headerJson: String, private val async: Boolean = false) {
    private val buf = ByteBuffer.allocate(64 * 1024).order(ByteOrder.LITTLE_ENDIAN)
    private val queue = if (async) LinkedBlockingQueue<ByteArray>(ASYNC_QUEUE_CAPACITY) else null
    private val writerThread: Thread? = if (async) {
        Thread({
            try {
                while (true) {
                    val chunk = queue!!.take()
                    if (chunk === STOP_MARKER) break
                    out.write(chunk)
                }
            } catch (e: Exception) {
                failed = e
            } finally {
                runCatching { out.flush() }
                runCatching { out.close() }
            }
        }, "RawBoy-motion-io").also { it.start() }
    } else null

    @Volatile
    var failed: Throwable? = null
        private set

    init {
        val header = headerJson.toByteArray(Charsets.UTF_8)
        record {
            put(MotionFormat.MAGIC)
            putShort(MotionFormat.VERSION.toShort())
            putInt(header.size)
        }
        emit(header)
    }

    fun gyro(t: Long, x: Float, y: Float, z: Float, driftX: Float, driftY: Float, driftZ: Float) = record {
        put(MotionFormat.GYRO.toByte()); putLong(t)
        putFloat(x); putFloat(y); putFloat(z); putFloat(driftX); putFloat(driftY); putFloat(driftZ)
    }

    fun accel(t: Long, x: Float, y: Float, z: Float) = record {
        put(MotionFormat.ACCEL.toByte()); putLong(t)
        putFloat(x); putFloat(y); putFloat(z)
    }

    fun frame(f: MotionFrame) = record {
        put(MotionFormat.FRAME.toByte())
        putLong(f.t); putLong(f.exposureNs); putLong(f.frameDurationNs); putLong(f.skewNs)
        putFloat(f.focusDiopters); putFloat(f.focalLengthMm)
        put(f.oisMode.toByte())
        val id = f.physicalId.toByteArray(Charsets.UTF_8)
        putShort(id.size.toShort()); put(id)
        for (i in 0 until 4) putInt(f.crop.getOrElse(i) { -1 })
        put(f.intrinsics.size.toByte()); f.intrinsics.forEach { putFloat(it) }
        val n = minOf(f.oisT.size, MAX_OIS_SAMPLES)
        putShort(n.toShort())
        for (i in 0 until n) { putLong(f.oisT[i]); putFloat(f.oisX[i]); putFloat(f.oisY[i]) }
    }

    fun encoded(sensorT: Long, ptsNs: Long) = record {
        put(MotionFormat.ENCODED.toByte()); putLong(sensorT); putLong(ptsNs)
    }

    fun zoom(sensorT: Long, zoom: Float) = record {
        put(MotionFormat.ZOOM.toByte()); putLong(sensorT); putFloat(zoom)
    }

    fun end(t: Long, recordingStartNs: Long, clockOffsetNs: Long) = record {
        put(MotionFormat.END.toByte()); putLong(t); putLong(recordingStartNs); putLong(clockOffsetNs)
    }

    fun close() {
        val q = queue
        if (q != null) {
            q.put(STOP_MARKER)
            runCatching { writerThread?.join(10_000) }
        } else {
            synchronized(this) { runCatching { out.flush() }; runCatching { out.close() } }
        }
    }

    private fun emit(bytes: ByteArray) {
        val q = queue
        if (q != null) {
            if (failed != null) return
            if (!q.offer(bytes)) failed = java.io.IOException("motion writer queue full")
        } else {
            try {
                out.write(bytes)
            } catch (e: Exception) {
                failed = e
            }
        }
    }

    private inline fun record(fill: ByteBuffer.() -> Unit) {
        synchronized(this) {
            if (failed != null) return
            try {
                buf.clear()
                buf.fill()
                val n = buf.position()
                val q = queue
                if (q != null) {
                    if (!q.offer(buf.array().copyOf(n))) failed = java.io.IOException("motion writer queue full")
                } else {
                    out.write(buf.array(), 0, n)
                }
            } catch (e: Exception) {
                failed = e // a full disk: the video goes on, the motion file just ends here
            }
        }
    }

    private companion object {
        /** Far more than a 33 ms frame has (the Pixel's tele reports a handful); keeps a record inside [buf]. */
        const val MAX_OIS_SAMPLES = 2000
        const val ASYNC_QUEUE_CAPACITY = 8192
        val STOP_MARKER = ByteArray(0)
    }
}

/** A `.motion` file read back. */
class MotionData(
    val version: Int,
    val headerJson: String,
    /** Per sample: t. */
    val gyroT: LongArray,
    /** Per sample: x, y, z, driftX, driftY, driftZ. */
    val gyro: FloatArray,
    val accelT: LongArray,
    /** Per sample: x, y, z. */
    val accel: FloatArray,
    val frames: List<MotionFrame>,
    /** Pairs (sensor t, pts ns), flattened. */
    val encoded: LongArray,
    /** END's fields (t, recording start, clock offset), or null for a file cut short. */
    val ended: LongArray?,
    /** Where the digital zoom changed (sensor t of the frame, in order) and to what. */
    val zoomT: LongArray = LongArray(0),
    val zoom: FloatArray = FloatArray(0),
) {
    /** The digital zoom of the encoded frame taken at sensor time [t]. */
    fun zoomAt(t: Long): Double {
        val i = zoomT.binarySearch(t).let { if (it >= 0) it else -it - 2 }
        return if (i < 0) 1.0 else zoom[i].toDouble().coerceAtLeast(1.0)
    }

    companion object {
        /** Reads [bytes]; throws [IllegalArgumentException] when it isn't a `.motion` file this version knows. */
        fun read(bytes: ByteArray): MotionData = read(ByteArrayInputStream(bytes))

        /** Streams a `.motion` file from [input] without buffering the entire file in a single contiguous byte array. */
        fun read(input: InputStream): MotionData {
            val dis = DataInputStream(input)
            val head = ByteArray(14)
            try {
                dis.readFully(head)
            } catch (e: EOFException) {
                throw IllegalArgumentException("not a .motion file", e)
            }
            val hb = ByteBuffer.wrap(head).order(ByteOrder.LITTLE_ENDIAN)
            require(head.copyOf(8).contentEquals(MotionFormat.MAGIC)) { "not a .motion file" }
            hb.position(8)
            val version = hb.short.toInt()
            require(version == MotionFormat.VERSION) { "unknown .motion version $version" }
            val headerLen = hb.int
            require(headerLen >= 0) { "header cut short" }
            val headerBytes = ByteArray(headerLen)
            try {
                dis.readFully(headerBytes)
            } catch (e: EOFException) {
                throw IllegalArgumentException("header cut short", e)
            }
            val header = String(headerBytes, Charsets.UTF_8)

            val scratch = ByteArray(64)
            val sb = ByteBuffer.wrap(scratch).order(ByteOrder.LITTLE_ENDIAN)
            fun fill(n: Int): ByteBuffer {
                dis.readFully(scratch, 0, n)
                sb.position(0).limit(n)
                return sb
            }

            val gyroT = LongList(); val gyro = FloatList()
            val accelT = LongList(); val accel = FloatList()
            val frames = ArrayList<MotionFrame>()
            val encoded = LongList()
            val zoomT = LongList(); val zoom = FloatList()
            var ended: LongArray? = null
            while (true) {
                val rawTag = dis.read()
                if (rawTag < 0) break
                try {
                    when (rawTag and 0xff) {
                        MotionFormat.GYRO -> {
                            val b = fill(8 + 24)
                            gyroT.add(b.long)
                            repeat(6) { gyro.add(b.float) }
                        }
                        MotionFormat.ACCEL -> {
                            val b = fill(8 + 12)
                            accelT.add(b.long)
                            repeat(3) { accel.add(b.float) }
                        }
                        MotionFormat.FRAME -> frames.add(readFrame(dis, ::fill))
                        MotionFormat.ENCODED -> {
                            val b = fill(16)
                            encoded.add(b.long); encoded.add(b.long)
                        }
                        MotionFormat.ZOOM -> {
                            val b = fill(12)
                            zoomT.add(b.long); zoom.add(b.float)
                        }
                        MotionFormat.END -> {
                            val b = fill(24)
                            ended = longArrayOf(b.long, b.long, b.long)
                        }
                        else -> throw IllegalArgumentException("unknown record $rawTag")
                    }
                } catch (_: EOFException) {
                    break // the last record was cut off
                }
            }
            return MotionData(version, header, gyroT.toArray(), gyro.toArray(), accelT.toArray(), accel.toArray(), frames, encoded.toArray(), ended, zoomT.toArray(), zoom.toArray())
        }

        private fun readFrame(dis: DataInputStream, fill: (Int) -> ByteBuffer): MotionFrame {
            val b = fill(4 * 8 + 2 * 4 + 1 + 2)
            val t = b.long; val e = b.long; val d = b.long; val s = b.long
            val focus = b.float; val focal = b.float
            val ois = b.get().toInt()
            val idLen = b.short.toInt() and 0xffff
            val id = ByteArray(idLen).also { dis.readFully(it) }
            val cb = fill(16 + 1)
            val crop = IntArray(4) { cb.int }
            val intrCount = cb.get().toInt() and 0xff
            val intrinsics = if (intrCount > 0) {
                val ib = ByteBuffer.wrap(ByteArray(intrCount * 4).also { dis.readFully(it) }).order(ByteOrder.LITTLE_ENDIAN)
                FloatArray(intrCount) { ib.float }
            } else FloatArray(0)
            val n = fill(2).short.toInt() and 0xffff
            val ot = LongArray(n); val ox = FloatArray(n); val oy = FloatArray(n)
            if (n > 0) {
                val ob = ByteBuffer.wrap(ByteArray(n * 16).also { dis.readFully(it) }).order(ByteOrder.LITTLE_ENDIAN)
                for (i in 0 until n) { ot[i] = ob.long; ox[i] = ob.float; oy[i] = ob.float }
            }
            return MotionFrame(t, e, d, s, focus, focal, ois, String(id, Charsets.UTF_8), crop, intrinsics, ot, ox, oy)
        }
    }

    private class LongList {
        private var a = LongArray(1024); private var n = 0
        fun add(v: Long) { if (n == a.size) a = a.copyOf(n * 2); a[n++] = v }
        fun toArray() = a.copyOf(n)
    }

    private class FloatList {
        private var a = FloatArray(1024); private var n = 0
        fun add(v: Float) { if (n == a.size) a = a.copyOf(n * 2); a[n++] = v }
        fun toArray() = a.copyOf(n)
    }
}
