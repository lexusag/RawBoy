package app.rawboy.video.raw

import java.nio.ByteBuffer

/**
 * JNI bridge to `librawboyvideo.so` (`app-video/src/main/cpp/`): ring-buffered .rbraw v1 writer,
 * random-access reader, and sequential storage write benchmark.
 */
object RawVideoNative {
    init {
        System.loadLibrary("rawboyvideo")
    }

    const val PIXEL_PACKED10 = 1
    const val PIXEL_RAW16 = 2
    const val PIXEL_LOSSLESS10 = 3
    const val PIXEL_LOSSLESS10_2D = 4
    const val PIXEL_COMPAND8 = 5
    const val PIXEL_WAVELET10 = 6

    const val FLAG_AE_LOCKED = 1 shl 0
    const val FLAG_MANUAL_EXPOSURE = 1 shl 1
    const val FLAG_HAS_SHADING = 1 shl 2

    @JvmStatic
    external fun writerOpen(
        path: String,
        headerInts: IntArray,
        headerFloats: FloatArray,
        cameraModel: String,
        lensLabel: String,
        ringCapacity: Int,
        packThreads: Int,
    ): Long

    /**
     * As [writerOpen], on a detached read-write descriptor (`ParcelFileDescriptor.detachFd()` of an external drive's
     * file opened through the Storage Access Framework). The writer owns [fd] from here on, also on failure.
     */
    @JvmStatic
    external fun writerOpenFd(
        fd: Int,
        headerInts: IntArray,
        headerFloats: FloatArray,
        cameraModel: String,
        lensLabel: String,
        ringCapacity: Int,
        packThreads: Int,
    ): Long

    @JvmStatic
    external fun writerSubmit(
        handle: Long,
        rawBuffer: ByteBuffer,
        rawWidth: Int,
        rawHeight: Int,
        rowStride: Int,
        metaLongs: LongArray,
        metaInts: IntArray,
        metaFloats: FloatArray,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
    ): Boolean

    /** Submits a MIPI RAW10 (`ImageFormat.RAW10`) plane to the `.rbraw` writer. */
    @JvmStatic
    external fun writerSubmitRaw10(
        handle: Long,
        rawBuffer: ByteBuffer,
        rawWidth: Int,
        rawHeight: Int,
        rowStride: Int,
        metaLongs: LongArray,
        metaInts: IntArray,
        metaFloats: FloatArray,
        shading: FloatArray?,
        shadingCols: Int,
        shadingRows: Int,
    ): Boolean

    /** Unpacks a full MIPI RAW10 plane into a 16-bit `RAW_SENSOR`-layout direct buffer for the GPU viewfinder. */
    @JvmStatic
    external fun unpackMipiRaw10(
        raw10Buffer: ByteBuffer,
        width: Int,
        height: Int,
        rowStride: Int,
        outRaw16Buffer: ByteBuffer,
    ): Boolean

    @JvmStatic
    external fun writerStats(handle: Long, outLongs: LongArray, outDoubles: DoubleArray): Boolean

    @JvmStatic
    external fun writerFinish(handle: Long, audioOffsetUs: Long, outLongs: LongArray, outDoubles: DoubleArray): Boolean

    @JvmStatic
    external fun writerLastError(handle: Long): String

    @JvmStatic
    external fun writerDestroy(handle: Long)

    @JvmStatic
    external fun readerOpen(
        path: String,
        outInts: IntArray,
        outFloats: FloatArray,
        outLongs: LongArray,
        outStrings: Array<String>,
    ): Long

    /** As [readerOpen], on a detached read-only descriptor (owned by the reader from here on). */
    @JvmStatic
    external fun readerOpenFd(
        fd: Int,
        outInts: IntArray,
        outFloats: FloatArray,
        outLongs: LongArray,
        outStrings: Array<String>,
    ): Long

    @JvmStatic
    external fun readerFrameTimestamp(handle: Long, index: Int): Long

    @JvmStatic
    external fun readerReadFrame(
        handle: Long,
        index: Int,
        outRaw16: ByteBuffer,
        outMetaLongs: LongArray,
        outMetaInts: IntArray,
        outMetaFloats: FloatArray,
    ): FloatArray?

    @JvmStatic
    external fun readerClose(handle: Long)

    @JvmStatic
    external fun benchmarkWrite(tempFilePath: String, sizeMb: Int): Double

    /** Sequential write benchmark on a detached writable descriptor (closed by it); the caller deletes the file. */
    @JvmStatic
    external fun benchmarkWriteFd(fd: Int, sizeMb: Int): Double

    /** The file system's `statfs` magic number behind [fd] (not taken over), or 0 if unknown. */
    @JvmStatic
    external fun fileSystemType(fd: Int): Long
}

/** Static header metadata stored once at offset 0 of a `.rbraw` v1 file. */
data class RbrawHeader(
    val sensorWidth: Int,
    val sensorHeight: Int,
    val cropX: Int,
    val cropY: Int,
    val cropWidth: Int,
    val cropHeight: Int,
    val cfaPattern: Int,
    val pixelFormat: Int = RawVideoNative.PIXEL_PACKED10,
    val whiteLevel: Int = 1023,
    val sensorOrientation: Int = 90,
    val targetFpsNum: Int = 24,
    val targetFpsDen: Int = 1,
    val illuminant1: Int = 21,
    val illuminant2: Int = 17,
    val colorMatrix1: FloatArray = identity3(),
    val colorMatrix2: FloatArray = FloatArray(9),
    val calibration1: FloatArray = identity3(),
    val calibration2: FloatArray = identity3(),
    val forwardMatrix1: FloatArray = FloatArray(9),
    val forwardMatrix2: FloatArray = FloatArray(9),
    val cameraToSrgb: FloatArray = identity3(),
    val focalLengthMm: Float = 6.9f,
    val apertureF: Float = 1.68f,
    val extraBlack: Float = 1.46e-3f,
    val cameraModel: String = "",
    val lensLabel: String = "W",
    val timestampSource: Int = 1,
    val audioSampleRate: Int = 48_000,
    val audioChannels: Int = 2,
    val audioBitsPerSample: Int = 16,
    val frameCount: Int = 0,
    val droppedFrames: Int = 0,
    val audioOffsetUs: Long = 0L,
    val indexOffset: Long = 0L,
) {
    fun toIntArray(): IntArray = intArrayOf(
        sensorWidth, sensorHeight, cropX, cropY, cropWidth, cropHeight,
        cfaPattern, pixelFormat, whiteLevel, sensorOrientation,
        targetFpsNum, targetFpsDen, illuminant1, illuminant2,
        timestampSource, audioSampleRate, audioChannels, audioBitsPerSample,
    )

    fun toFloatArray(): FloatArray = FloatArray(66).also { f ->
        colorMatrix1.copyInto(f, 0, 0, 9)
        colorMatrix2.copyInto(f, 9, 0, 9)
        calibration1.copyInto(f, 18, 0, 9)
        calibration2.copyInto(f, 27, 0, 9)
        forwardMatrix1.copyInto(f, 36, 0, 9)
        forwardMatrix2.copyInto(f, 45, 0, 9)
        cameraToSrgb.copyInto(f, 54, 0, 9)
        f[63] = focalLengthMm
        f[64] = apertureF
        f[65] = extraBlack
    }

    val cameraToSrgbDoubles: DoubleArray get() = DoubleArray(9) { cameraToSrgb[it].toDouble() }

    companion object {
        fun identity3() = floatArrayOf(1f, 0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f)

        fun fromNative(ints: IntArray, floats: FloatArray, longs: LongArray, strings: Array<String>) = RbrawHeader(
            sensorWidth = ints[0],
            sensorHeight = ints[1],
            cropX = ints[2],
            cropY = ints[3],
            cropWidth = ints[4],
            cropHeight = ints[5],
            cfaPattern = ints[6],
            pixelFormat = ints[7],
            whiteLevel = ints[8],
            sensorOrientation = ints[9],
            targetFpsNum = ints[10],
            targetFpsDen = ints[11],
            illuminant1 = ints[12],
            illuminant2 = ints[13],
            colorMatrix1 = floats.copyOfRange(0, 9),
            colorMatrix2 = floats.copyOfRange(9, 18),
            calibration1 = floats.copyOfRange(18, 27),
            calibration2 = floats.copyOfRange(27, 36),
            forwardMatrix1 = floats.copyOfRange(36, 45),
            forwardMatrix2 = floats.copyOfRange(45, 54),
            cameraToSrgb = floats.copyOfRange(54, 63),
            focalLengthMm = floats[63],
            apertureF = floats[64],
            extraBlack = floats[65],
            cameraModel = strings[0],
            lensLabel = strings[1],
            timestampSource = ints[14],
            audioSampleRate = ints[15],
            audioChannels = ints[16],
            audioBitsPerSample = ints[17],
            frameCount = ints[18],
            droppedFrames = ints[19],
            audioOffsetUs = longs[0],
            indexOffset = longs[1],
        )
    }
}

/** Per-frame metadata unpacked from an `.rbraw` frame record. */
data class RbrawFrameMeta(
    val frameIndex: Int,
    val timestampNs: Long,
    val exposureTimeNs: Long,
    val frameDurationNs: Long,
    val iso: Int,
    val postRawBoost: Int,
    val focusDistance: Float,
    val blackLevel: FloatArray,
    val asShotNeutral: FloatArray,
    val noiseProfile: FloatArray,
    val flags: Int,
    val shadingCols: Int,
    val shadingRows: Int,
    val shading: FloatArray?,
)

/** Live counters reported by [RawVideoNative.writerStats] / [RawVideoNative.writerFinish]. */
data class RbrawWriterStats(
    val framesWritten: Int = 0,
    val droppedFrames: Int = 0,
    val queuedFrames: Int = 0,
    val maxQueueDepth: Int = 0,
    val ringCapacity: Int = 0,
    val bytesWritten: Long = 0L,
    val throughputMBps: Double = 0.0,
    val lastPackMs: Double = 0.0,
    val ioError: Boolean = false,
) {
    companion object {
        fun fromArrays(longs: LongArray, doubles: DoubleArray) = RbrawWriterStats(
            framesWritten = longs[0].toInt(),
            droppedFrames = longs[1].toInt(),
            queuedFrames = longs[2].toInt(),
            maxQueueDepth = longs[3].toInt(),
            ringCapacity = longs[4].toInt(),
            bytesWritten = longs[5],
            throughputMBps = doubles[0],
            lastPackMs = doubles[1],
            ioError = longs[6] != 0L,
        )
    }
}
