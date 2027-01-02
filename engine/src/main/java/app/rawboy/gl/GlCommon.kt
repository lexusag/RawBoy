package app.rawboy.gl

import android.opengl.GLES30
import app.rawboy.develop.BrushRaster
import app.rawboy.develop.ClipLevels
import app.rawboy.develop.FilmLeakUniforms
import app.rawboy.develop.FinishTable
import app.rawboy.develop.FxData
import app.rawboy.develop.FxUniforms
import app.rawboy.develop.LeakUniforms
import app.rawboy.develop.LightEffects
import app.rawboy.develop.LightLeaks
import app.rawboy.develop.Masks
import app.rawboy.develop.ToneCurves
import app.rawboy.develop.ToneTable
import app.rawboy.export.DepthMap
import app.rawboy.film.FilmData
import app.rawboy.color.Mat3
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import app.rawboy.retouch.RetouchMap
import app.rawboy.retouch.SkinMask
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Linear Rec.2020 half-float RGB pixels, row 0 = top of the image. */
class PreviewImage(
    val width: Int,
    val height: Int,
    val pixels: ByteBuffer,
    /** Size of the full-resolution image this preview was made from. */
    val fullWidth: Int,
    val fullHeight: Int,
)

/**
 * Where the bound texture ([input], in full-resolution pixels) and the rendered
 * quad ([output]) sit in the full-resolution image. They differ when lens
 * correction moves pixels, and in tiled export. Spatial effects (denoise radius,
 * grain) are sized in full-resolution pixels.
 */
internal class SampleGeometry(
    val textureWidth: Int,
    val textureHeight: Int,
    val input: PixelRect,
    val output: PixelRect,
    /** Full-resolution image size, which sets the grain size. */
    val imageWidth: Int,
    val imageHeight: Int,
    /** Smallest grain cell in full-resolution pixels: more than 1 when the export is saved smaller. */
    val minGrainPx: Float = 1f,
    /**
     * Output pixels per full-resolution pixel: 1.5 in a film scan export ([output] is then in output pixels, the texture
     * is [textureWidth] = scale x the input's), else 1.
     */
    val renderScale: Float = 1f,
    /**
     * [output] in full-resolution pixels with fractional edges, [x, y, width, height]: a pinch zoom's view
     * (ZoomMath.viewRectF), or a scaled render's tile.
     */
    val outputF: FloatArray = floatArrayOf(
        output.x / renderScale, output.y / renderScale, output.width / renderScale, output.height / renderScale,
    ),
) {
    /** Grain cell in full-resolution pixels: ~1/3200 of the long edge (fine-grain film). */
    val grainSize: Float get() = maxOf(minGrainPx, maxOf(imageWidth, imageHeight) / 3200f)
}

/**
 * Persistent disk cache for linked OpenGL ES 3.0 shader binaries (`glProgramBinary`).
 * Keyed by shader sources plus the GPU driver's vendor/renderer/version and OS build fingerprint, so any driver
 * or shader change falls back cleanly to compiling from source. Cuts cold-start shader compilation from ~1 s to
 * ~20 ms on Android phones.
 */
object GlProgramCache {
    @Volatile
    internal var dir: java.io.File? = null
        private set

    internal val hits = java.util.concurrent.atomic.AtomicInteger(0)
    internal val misses = java.util.concurrent.atomic.AtomicInteger(0)

    internal val writer: java.util.concurrent.ExecutorService = java.util.concurrent.Executors.newSingleThreadExecutor { r ->
        Thread(r, "RawBoy-glcache").apply { isDaemon = true }
    }

    /** Enables binary caching under [cacheDir]/gl_programs. Safe to call repeatedly. */
    fun init(cacheDir: java.io.File) {
        val target = java.io.File(cacheDir, "gl_programs")
        dir = target
    }

    /** Returns `(hits, misses)` since the last [resetStats] call. */
    fun stats(): Pair<Int, Int> = hits.get() to misses.get()

    fun resetStats() {
        hits.set(0)
        misses.set(0)
    }
}

internal object GlUtil {
    private const val TAG = "RawBoyGl"

    fun createProgram(vertexSource: String, fragmentSource: String): Int {
        val canCache = canCache()
        val cacheFile = if (canCache) cacheFile(vertexSource, fragmentSource) else null

        if (cacheFile != null && cacheFile.isFile) {
            val cached = tryLoadBinary(cacheFile)
            if (cached != 0) {
                GlProgramCache.hits.incrementAndGet()
                return cached
            }
            runCatching { cacheFile.delete() }
        }

        val vs = compile(GLES30.GL_VERTEX_SHADER, vertexSource)
        val fs = compile(GLES30.GL_FRAGMENT_SHADER, fragmentSource)
        val program = GLES30.glCreateProgram()
        GLES30.glAttachShader(program, vs)
        GLES30.glAttachShader(program, fs)
        if (canCache) {
            GLES30.glProgramParameteri(program, GLES30.GL_PROGRAM_BINARY_RETRIEVABLE_HINT, GLES30.GL_TRUE)
        }
        GLES30.glLinkProgram(program)
        GLES30.glDeleteShader(vs)
        GLES30.glDeleteShader(fs)
        val status = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES30.glGetProgramInfoLog(program)
            GLES30.glDeleteProgram(program)
            throw IllegalStateException("Program link failed: $log")
        }
        if (cacheFile != null) {
            GlProgramCache.misses.incrementAndGet()
            saveBinaryAsync(program, cacheFile)
        }
        return program
    }

    /** Whether programs can be kept as files: a folder ([GlProgramCache.init]) and a driver that gives them out. */
    fun canCache(): Boolean {
        if (GlProgramCache.dir == null) return false
        val formats = IntArray(1)
        GLES30.glGetIntegerv(GLES30.GL_NUM_PROGRAM_BINARY_FORMATS, formats, 0)
        return formats[0] > 0
    }

    /** Whether [createProgram] would find this program's file. */
    fun isCached(vertexSource: String, fragmentSource: String): Boolean = cacheFile(vertexSource, fragmentSource).isFile

    private fun cacheFile(vertexSource: String, fragmentSource: String) =
        java.io.File(GlProgramCache.dir, "${cacheKey(vertexSource, fragmentSource)}.bin")

    private fun cacheKey(vertexSource: String, fragmentSource: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
        val env = listOf(
            android.os.Build.FINGERPRINT ?: "",
            GLES30.glGetString(GLES30.GL_VENDOR).orEmpty(),
            GLES30.glGetString(GLES30.GL_RENDERER).orEmpty(),
            GLES30.glGetString(GLES30.GL_VERSION).orEmpty(),
        ).joinToString("|")
        digest.update(env.toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(vertexSource.toByteArray(Charsets.UTF_8))
        digest.update(0)
        digest.update(fragmentSource.toByteArray(Charsets.UTF_8))
        return digest.digest().joinToString("") { "%02x".format(it) }.take(32)
    }

    private fun tryLoadBinary(file: java.io.File): Int {
        val raw = runCatching { file.readBytes() }.getOrNull() ?: return 0
        if (raw.size <= 4) return 0
        val header = ByteBuffer.wrap(raw, 0, 4).order(ByteOrder.BIG_ENDIAN)
        val format = header.int
        val len = raw.size - 4
        val buf = ByteBuffer.allocateDirect(len).order(ByteOrder.nativeOrder())
        buf.put(raw, 4, len)
        buf.position(0)
        val program = GLES30.glCreateProgram()
        GLES30.glProgramBinary(program, format, buf, len)
        val status = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, status, 0)
        if (status[0] == 0) {
            GLES30.glDeleteProgram(program)
            return 0
        }
        return program
    }

    private fun saveBinaryAsync(program: Int, file: java.io.File) {
        val len = IntArray(1)
        GLES30.glGetProgramiv(program, GLES30.GL_PROGRAM_BINARY_LENGTH, len, 0)
        if (len[0] <= 0) return
        val bytes = ByteArray(len[0])
        val written = IntArray(1)
        val format = IntArray(1)
        GLES30.glGetProgramBinary(program, len[0], written, 0, format, 0, ByteBuffer.wrap(bytes))
        val size = written[0]
        if (size <= 0) return
        val fmt = format[0]
        GlProgramCache.writer.execute {
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = java.io.File(file.parentFile, "${file.name}.tmp")
                tmp.outputStream().use { out ->
                    val hdr = ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(fmt).array()
                    out.write(hdr)
                    out.write(bytes, 0, size)
                }
                if (!tmp.renameTo(file)) tmp.delete()
            }.onFailure { android.util.Log.w(TAG, "shader cache write", it) }
        }
    }

    private fun compile(type: Int, source: String): Int {
        val shader = GLES30.glCreateShader(type)
        GLES30.glShaderSource(shader, source)
        GLES30.glCompileShader(shader)
        val status = IntArray(1)
        GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, status, 0)
        if (status[0] == 0) {
            val log = GLES30.glGetShaderInfoLog(shader)
            GLES30.glDeleteShader(shader)
            throw IllegalStateException("Shader compile failed: $log")
        }
        return shader
    }

    fun createTexture(filter: Int): Int {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, ids[0])
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, filter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, filter)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        return ids[0]
    }

    /** Uploads tightly packed RGB half floats into the currently bound texture. */
    fun uploadHalfRgb(width: Int, height: Int, pixels: ByteBuffer) {
        pixels.position(0)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 2)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGB16F, width, height, 0,
            GLES30.GL_RGB, GLES30.GL_HALF_FLOAT, pixels,
        )
    }

    /** Updates an already-allocated [width] x [height] RGB16F texture in place without reallocating storage. */
    fun uploadHalfRgbSub(width: Int, height: Int, pixels: ByteBuffer) {
        pixels.position(0)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 2)
        GLES30.glTexSubImage2D(
            GLES30.GL_TEXTURE_2D, 0, 0, 0, width, height,
            GLES30.GL_RGB, GLES30.GL_HALF_FLOAT, pixels,
        )
    }
}

/** Compiled develop shader plus uniform locations. */
internal class DevelopProgram(forExport: Boolean, fragment: String = Shaders.fragment(forExport)) {
    private val id = GlUtil.createProgram(Shaders.VERTEX, fragment)
    private val uImage = GLES30.glGetUniformLocation(id, "uImage")
    private val uScale = GLES30.glGetUniformLocation(id, "uScale")
    private val uFlipY = GLES30.glGetUniformLocation(id, "uFlipY")
    private val uUvRect = GLES30.glGetUniformLocation(id, "uUvRect")
    private val uWhiteBalance = GLES30.glGetUniformLocation(id, "uWhiteBalance")
    private val uExposure = GLES30.glGetUniformLocation(id, "uExposure")
    private val uContrast = GLES30.glGetUniformLocation(id, "uContrast")
    private val uLumaContrast = GLES30.glGetUniformLocation(id, "uLumaContrast")
    private val uSaturation = GLES30.glGetUniformLocation(id, "uSaturation")
    private val uGamutSoft = GLES30.glGetUniformLocation(id, "uGamutSoft")
    private val uToneMapper = GLES30.glGetUniformLocation(id, "uToneMapper")
    private val uDisplaySource = GLES30.glGetUniformLocation(id, "uDisplaySource")
    private val uClipLevel = GLES30.glGetUniformLocation(id, "uClipLevel")
    private val uShadows = GLES30.glGetUniformLocation(id, "uShadows")
    private val uHighlights = GLES30.glGetUniformLocation(id, "uHighlights")
    private val uBlacks = GLES30.glGetUniformLocation(id, "uBlacks")
    private val uWhites = GLES30.glGetUniformLocation(id, "uWhites")
    private val uDenoise = GLES30.glGetUniformLocation(id, "uDenoise")
    private val uDenoiseWide = GLES30.glGetUniformLocation(id, "uDenoiseWide")
    private val uColorDenoise = GLES30.glGetUniformLocation(id, "uColorDenoise")
    private val uColorDenoiseWide = GLES30.glGetUniformLocation(id, "uColorDenoiseWide")
    private val uDenoisePre = GLES30.glGetUniformLocation(id, "uDenoisePre")
    private val uLiveChroma = GLES30.glGetUniformLocation(id, "uLiveChroma")
    private val uGrain = GLES30.glGetUniformLocation(id, "uGrain")
    private val uGrainSize = GLES30.glGetUniformLocation(id, "uGrainSize")
    private val uGrainRoughness = GLES30.glGetUniformLocation(id, "uGrainRoughness")
    private val uGrainColor = GLES30.glGetUniformLocation(id, "uGrainColor")
    private val uGrainFrame = GLES30.glGetUniformLocation(id, "uGrainFrame")
    private val uSharpen = GLES30.glGetUniformLocation(id, "uSharpen")
    private val uLocalContrast = GLES30.glGetUniformLocation(id, "uLocalContrast")
    private val uClarity = GLES30.glGetUniformLocation(id, "uClarity")
    private val uBase = GLES30.glGetUniformLocation(id, "uBase")
    private val uBaseTexel = GLES30.glGetUniformLocation(id, "uBaseTexel")
    private val uImageSize = GLES30.glGetUniformLocation(id, "uImageSize")
    private val uBloom = GLES30.glGetUniformLocation(id, "uBloom")
    private val uRetouch = GLES30.glGetUniformLocation(id, "uRetouch")
    private val uSkinMask = GLES30.glGetUniformLocation(id, "uSkinMask")
    private val uSkinSigma = GLES30.glGetUniformLocation(id, "uSkinSigma")
    private val uSkinFix = GLES30.glGetUniformLocation(id, "uSkinFix")
    private val uBloomHalo = GLES30.glGetUniformLocation(id, "uBloomHalo")
    private val uBloomTail = GLES30.glGetUniformLocation(id, "uBloomTail")
    private val uBloomHaloTexel = GLES30.glGetUniformLocation(id, "uBloomHaloTexel")
    private val uBloomTailTexel = GLES30.glGetUniformLocation(id, "uBloomTailTexel")
    private val uAnamorphic = GLES30.glGetUniformLocation(id, "uAnamorphic")
    private val uAnamorphicTint = GLES30.glGetUniformLocation(id, "uAnamorphicTint")
    private val uAnamorphicLen = GLES30.glGetUniformLocation(id, "uAnamorphicLen")
    private val uAnamorphicBar = GLES30.glGetUniformLocation(id, "uAnamorphicBar")
    private val uFlare = GLES30.glGetUniformLocation(id, "uFlare")
    private val uFlareInfo = GLES30.glGetUniformLocation(id, "uFlareInfo")
    private val uLut = GLES30.glGetUniformLocation(id, "uLut")
    private val uLutSize = GLES30.glGetUniformLocation(id, "uLutSize")
    private val uLutAmount = GLES30.glGetUniformLocation(id, "uLutAmount")
    private val uCurveOn = GLES30.glGetUniformLocation(id, "uCurveOn")
    private val uCurve = GLES30.glGetUniformLocation(id, "uCurve")
    private val uTexel = GLES30.glGetUniformLocation(id, "uTexel")
    private val uPixelScale = GLES30.glGetUniformLocation(id, "uPixelScale")
    private val uInOrigin = GLES30.glGetUniformLocation(id, "uInOrigin")
    private val uInSpan = GLES30.glGetUniformLocation(id, "uInSpan")
    private val uOutOrigin = GLES30.glGetUniformLocation(id, "uOutOrigin")
    private val uOutSpan = GLES30.glGetUniformLocation(id, "uOutSpan")
    private val uOutToImage = GLES30.glGetUniformLocation(id, "uOutToImage")
    private val uToSensor = GLES30.glGetUniformLocation(id, "uToSensor")
    private val uFromSensor = GLES30.glGetUniformLocation(id, "uFromSensor")
    private val uImageCenter = GLES30.glGetUniformLocation(id, "uImageCenter")
    private val uHalfDiagonal = GLES30.glGetUniformLocation(id, "uHalfDiagonal")
    private val uZoom = GLES30.glGetUniformLocation(id, "uZoom")
    private val uManualK = GLES30.glGetUniformLocation(id, "uManualK")
    private val uAnamorphicK = GLES30.glGetUniformLocation(id, "uAnamorphicK")
    private val uFisheyeT = GLES30.glGetUniformLocation(id, "uFisheyeT")
    private val uFisheyeFe = GLES30.glGetUniformLocation(id, "uFisheyeFe")
    private val uFisheyeCenter = GLES30.glGetUniformLocation(id, "uFisheyeCenter")
    private val uClipFrame = GLES30.glGetUniformLocation(id, "uClipFrame")
    private val uFillOutside = GLES30.glGetUniformLocation(id, "uFillOutside")
    private val uMonoFx = GLES30.glGetUniformLocation(id, "uMonoFx")
    private val uWarpOn = GLES30.glGetUniformLocation(id, "uWarpOn")
    private val uWarpPlanes = GLES30.glGetUniformLocation(id, "uWarpPlanes")
    private val uWarpK = GLES30.glGetUniformLocation(id, "uWarpK")
    private val uWarpCenter = GLES30.glGetUniformLocation(id, "uWarpCenter")
    private val uWarpNorm = GLES30.glGetUniformLocation(id, "uWarpNorm")
    private val uCaShift = GLES30.glGetUniformLocation(id, "uCaShift")
    private val uVigOn = GLES30.glGetUniformLocation(id, "uVigOn")
    private val uVigK = GLES30.glGetUniformLocation(id, "uVigK")
    private val uVigCenter = GLES30.glGetUniformLocation(id, "uVigCenter")
    private val uVigNorm = GLES30.glGetUniformLocation(id, "uVigNorm")
    private val uShadingUndo = GLES30.glGetUniformLocation(id, "uShadingUndo")
    private val uShading = GLES30.glGetUniformLocation(id, "uShading")
    private val uShadingGrid = GLES30.glGetUniformLocation(id, "uShadingGrid")
    private val uShadingPoints = GLES30.glGetUniformLocation(id, "uShadingPoints")
    private val uSensorSize = GLES30.glGetUniformLocation(id, "uSensorSize")
    private val uManualVig = GLES30.glGetUniformLocation(id, "uManualVig")
    private val uManualVigMid = GLES30.glGetUniformLocation(id, "uManualVigMid")
    private val uLayerCount = GLES30.glGetUniformLocation(id, "uLayerCount")
    private val uMaskGeom = GLES30.glGetUniformLocation(id, "uMaskGeom")
    private val uMaskShape = GLES30.glGetUniformLocation(id, "uMaskShape")
    private val uMaskForm = GLES30.glGetUniformLocation(id, "uMaskForm")
    private val uLayerTone = GLES30.glGetUniformLocation(id, "uLayerTone")
    private val uLayerColor = GLES30.glGetUniformLocation(id, "uLayerColor")
    private val uLayerWb = GLES30.glGetUniformLocation(id, "uLayerWb")
    private val uMaskView = GLES30.glGetUniformLocation(id, "uMaskView")
    private val uLeakCount = GLES30.glGetUniformLocation(id, "uLeakCount")
    private val uLeakGeom = GLES30.glGetUniformLocation(id, "uLeakGeom")
    private val uLeakShape = GLES30.glGetUniformLocation(id, "uLeakShape")
    private val uLeakColor = GLES30.glGetUniformLocation(id, "uLeakColor")
    private val uLeakOuter = GLES30.glGetUniformLocation(id, "uLeakOuter")
    private val uLeakForm = GLES30.glGetUniformLocation(id, "uLeakForm")
    private val uLeakLook = GLES30.glGetUniformLocation(id, "uLeakLook")
    private val uLeakRadii = GLES30.glGetUniformLocation(id, "uLeakRadii")
    private val uFlCount = GLES30.glGetUniformLocation(id, "uFlCount")
    private val uFlBox = GLES30.glGetUniformLocation(id, "uFlBox")
    private val uFlForm = GLES30.glGetUniformLocation(id, "uFlForm")
    private val uFlTint = GLES30.glGetUniformLocation(id, "uFlTint")
    private val uFlTint2 = GLES30.glGetUniformLocation(id, "uFlTint2")
    private val uFlLook = GLES30.glGetUniformLocation(id, "uFlLook")
    private val uFlGrade = GLES30.glGetUniformLocation(id, "uFlGrade")
    private val uFx = GLES30.glGetUniformLocation(id, "uFx")
    private val uFxCount = GLES30.glGetUniformLocation(id, "uFxCount")
    private val uFxGeom = GLES30.glGetUniformLocation(id, "uFxGeom")
    private val uFxShape = GLES30.glGetUniformLocation(id, "uFxShape")
    private val uFxColor = GLES30.glGetUniformLocation(id, "uFxColor")
    private val uFxRange = GLES30.glGetUniformLocation(id, "uFxRange")
    private val uLayerBlur = GLES30.glGetUniformLocation(id, "uLayerBlur")
    private val uLayerRetouch = GLES30.glGetUniformLocation(id, "uLayerRetouch")
    private val uBokeh = GLES30.glGetUniformLocation(id, "uBokeh")
    private val uBokehScale = GLES30.glGetUniformLocation(id, "uBokehScale")
    private val uBokehTexel = GLES30.glGetUniformLocation(id, "uBokehTexel")
    private val uBokehSrc = GLES30.glGetUniformLocation(id, "uBokehSrc")
    private val uBokehSrcLod = GLES30.glGetUniformLocation(id, "uBokehSrcLod")
    private val uBokehSize = GLES30.glGetUniformLocation(id, "uBokehSize")
    private val uDepthMap = GLES30.glGetUniformLocation(id, "uDepthMap")
    private val uDepthBlur = GLES30.glGetUniformLocation(id, "uDepthBlur")
    private val uClipWarn = GLES30.glGetUniformLocation(id, "uClipWarn")
    private val uBrushMask = GLES30.glGetUniformLocation(id, "uBrushMask")
    private val uBrushSlot = GLES30.glGetUniformLocation(id, "uBrushSlot")
    private val uBrushTexel = GLES30.glGetUniformLocation(id, "uBrushTexel")
    private val uFilmAmount = GLES30.glGetUniformLocation(id, "uFilmAmount")
    private val uFilmLut = GLES30.glGetUniformLocation(id, "uFilmLut")
    private val uPrintLut = GLES30.glGetUniformLocation(id, "uPrintLut")
    private val uFilmLutSize = GLES30.glGetUniformLocation(id, "uFilmLutSize")
    private val uPrintLutSize = GLES30.glGetUniformLocation(id, "uPrintLutSize")
    private val uFilmDMin = GLES30.glGetUniformLocation(id, "uFilmDMin")
    private val uFilmDMax = GLES30.glGetUniformLocation(id, "uFilmDMax")
    private val uFilmUmPerPx = GLES30.glGetUniformLocation(id, "uFilmUmPerPx")
    private val uRenderScale = GLES30.glGetUniformLocation(id, "uRenderScale")
    private val uFilmGrain = GLES30.glGetUniformLocation(id, "uFilmGrain")
    private val uFormGrainRms = GLES30.glGetUniformLocation(id, "uFormGrainRms")
    private val uFormHalation = GLES30.glGetUniformLocation(id, "uFormHalation")
    private val uFormHaloUm = GLES30.glGetUniformLocation(id, "uFormHaloUm")
    private val uFormScatter = GLES30.glGetUniformLocation(id, "uFormScatter")
    private val uFormScatterUm = GLES30.glGetUniformLocation(id, "uFormScatterUm")
    private val uHaloPre = GLES30.glGetUniformLocation(id, "uHaloPre")
    private val uBloomPre = GLES30.glGetUniformLocation(id, "uBloomPre")

    // The photo editor's version only (Shaders.fragment(editor = true)); -1, which GL ignores, in the others.
    private val uToneTable = GLES30.glGetUniformLocation(id, "uToneTable")
    private val uToneParts = GLES30.glGetUniformLocation(id, "uToneParts")
    private val uLayerToneParts = GLES30.glGetUniformLocation(id, "uLayerToneParts")
    private val uFinishParts = GLES30.glGetUniformLocation(id, "uFinishParts")
    private val uHaloMap = GLES30.glGetUniformLocation(id, "uHaloMap")
    private val uFilmHalo = GLES30.glGetUniformLocation(id, "uFilmHalo")
    private val uClipWhite = GLES30.glGetUniformLocation(id, "uClipWhite")
    private val uClipBlack = GLES30.glGetUniformLocation(id, "uClipBlack")

    fun bind(
        p: ShaderParams,
        g: SampleGeometry,
        scaleX: Float,
        scaleY: Float,
        flipY: Boolean,
        uvRect: FloatArray = FULL_UV_RECT,
        lens: app.rawboy.lens.LensTransform = p.lens,
    ) {
        GLES30.glUseProgram(id)
        GLES30.glUniform1i(uImage, 0)
        GLES30.glUniform2f(uScale, scaleX, scaleY)
        GLES30.glUniform1f(uFlipY, if (flipY) 1f else 0f)
        GLES30.glUniform4f(uUvRect, uvRect[0], uvRect[1], uvRect[2], uvRect[3])
        GLES30.glUniformMatrix3fv(uWhiteBalance, 1, false, p.whiteBalance, 0)
        GLES30.glUniform1f(uExposure, p.exposure)
        GLES30.glUniform1f(uContrast, p.contrast)
        GLES30.glUniform1f(uLumaContrast, p.lumaContrast)
        GLES30.glUniform1f(uSaturation, p.saturation)
        GLES30.glUniform1f(uGamutSoft, p.gamutSoft)
        GLES30.glUniform1i(uToneMapper, p.toneMapper)
        GLES30.glUniform1f(uDisplaySource, p.displaySource)
        GLES30.glUniform1f(uClipLevel, p.clipLevel)
        GLES30.glUniform1f(uMonoFx, p.monoFx)
        GLES30.glUniform1f(uShadows, p.shadows)
        GLES30.glUniform1f(uHighlights, p.highlights)
        GLES30.glUniform1f(uBlacks, p.blacks)
        GLES30.glUniform1f(uWhites, p.whites)
        GLES30.glUniform1f(uDenoise, p.denoise)
        GLES30.glUniform1f(uDenoiseWide, p.denoiseWide)
        GLES30.glUniform1f(uColorDenoise, p.colorDenoise)
        GLES30.glUniform1f(uColorDenoiseWide, p.colorDenoiseWide)
        GLES30.glUniform1f(uDenoisePre, 0f)
        GLES30.glUniform1f(uHaloPre, 0f)
        GLES30.glUniform1f(uBloomPre, 0f)
        GLES30.glUniform2f(uLiveChroma, p.liveChroma, p.liveChromaFootprint)
        GLES30.glUniform1f(uGrain, p.grain)
        GLES30.glUniform1f(uGrainSize, g.grainSize * p.grainSizeScale)
        GLES30.glUniform1f(uGrainRoughness, p.grainRoughness)
        GLES30.glUniform1f(uGrainColor, p.grainColor)
        GLES30.glUniform1f(uSharpen, p.sharpening)
        GLES30.glUniform1f(uLocalContrast, p.localContrast)
        GLES30.glUniform1f(uClarity, if (p.base != null) p.highpassContrast else 0f)
        GLES30.glUniform1i(uBase, ImageTexture.BASE_UNIT)
        val skin = p.skinMask
        GLES30.glUniform1f(uRetouch, if (skin?.hasSkin == true) p.skinRetouch else 0f)
        GLES30.glUniform1i(uSkinMask, MaskTexture.UNIT)
        GLES30.glUniform1f(uSkinSigma, skin?.sigmaPx ?: 3f)
        GLES30.glUniform1f(uSkinFix, if (p.retouchMap != null) p.skinFix else 0f)
        val bloomReady = p.bloomHalo != null && p.bloomTail != null
        GLES30.glUniform1f(uBloom, if (bloomReady) p.bloom else 0f)
        val flare = p.flareSource
        GLES30.glUniform1f(uAnamorphic, if (flare != null) p.anamorphic else 0f)
        GLES30.glUniform4fv(uAnamorphicTint, 1, p.anamorphicTint, 0)
        GLES30.glUniform4fv(uAnamorphicLen, 1, p.anamorphicLength, 0)
        GLES30.glUniform4fv(uAnamorphicBar, 1, p.anamorphicBar, 0)
        GLES30.glUniform1i(uFlare, ImageTexture.FLARE_UNIT)
        val flareRows = if (flare != null) FlareSource.rows(flare) else 1
        GLES30.glUniform4f(
            uFlareInfo, (flare?.width ?: 1).toFloat(), flareRows.toFloat(), FlareSource.coarseRows(flareRows).toFloat(), 0f,
        )
        GLES30.glUniform1i(uBloomHalo, ImageTexture.BLOOM_HALO_UNIT)
        GLES30.glUniform1i(uBloomTail, ImageTexture.BLOOM_TAIL_UNIT)
        GLES30.glUniform2f(uBloomHaloTexel, 1f / (p.bloomHalo?.width ?: 1), 1f / (p.bloomHalo?.height ?: 1))
        GLES30.glUniform2f(uBloomTailTexel, 1f / (p.bloomTail?.width ?: 1), 1f / (p.bloomTail?.height ?: 1))
        GLES30.glUniform2f(uBaseTexel, 1f / (p.base?.width ?: 1), 1f / (p.base?.height ?: 1))
        GLES30.glUniform2f(uImageSize, g.imageWidth.toFloat(), g.imageHeight.toFloat())
        GLES30.glUniform1i(uLut, LutTexture.UNIT)
        GLES30.glUniform1f(uLutSize, (p.lut?.size ?: 2).toFloat())
        GLES30.glUniform1f(uLutAmount, if (p.lut != null) p.lutAmount else 0f)
        GLES30.glUniform1f(uCurveOn, if (p.curve != null) 1f else 0f)
        p.curve?.let { GLES30.glUniform3fv(uCurve, ToneCurves.SIZE, it, 0) }
        GLES30.glUniform2f(uTexel, 1f / g.textureWidth, 1f / g.textureHeight)
        GLES30.glUniform1f(uPixelScale, g.textureWidth.toFloat() / g.input.width)
        GLES30.glUniform2f(uInOrigin, g.input.x.toFloat(), g.input.y.toFloat())
        GLES30.glUniform2f(uInSpan, g.input.width.toFloat(), g.input.height.toFloat())
        GLES30.glUniform2f(uOutOrigin, g.outputF[0], g.outputF[1])
        GLES30.glUniform2f(uOutSpan, g.outputF[2], g.outputF[3])
        GLES30.glUniform1f(uRenderScale, g.renderScale)
        bindLens(lens)
        bindLayers(p.layers, p.checkView)
        bindLeaks(p.leaks)
        bindFilmLeaks(p.filmLeaks)
        bindFx(p.fx)
        GLES30.glUniform1i(uBokeh, BokehTexture.UNIT)
        val bokeh = BokehTexture.geometry(p)
        GLES30.glUniform1f(uBokehScale, bokeh?.scale ?: 0f)
        GLES30.glUniform2f(uBokehTexel, 1f / (bokeh?.width ?: 1), 1f / (bokeh?.height ?: 1))
        GLES30.glUniform1i(uDepthMap, DepthTexture.UNIT)
        GLES30.glUniform4f(uDepthBlur, p.depthBlurPx, p.depthFocus, p.depthFalloff, p.depthEdge)
        bindFilm(p, g)
        bindEditor(p)
    }

    /** Levels, curves, Finish and the Halation effect: their textures go on their units right before the draw ([ToneTexture], [FilmHalo], [setFilmHalo]). */
    private fun bindEditor(p: ShaderParams) {
        if (uHaloMap >= 0) {
            GLES30.glUniform1i(uHaloMap, FilmHalo.UNIT)
            GLES30.glUniform4fv(uFilmHalo, 1, NO_PARTS, 0)
        }
        if (uToneTable < 0) return
        GLES30.glUniform1i(uToneTable, ToneTexture.UNIT)
        GLES30.glUniform4fv(uToneParts, 1, p.tone?.parts ?: NO_PARTS, 0)
        val layers = FloatArray(Masks.MAX_LAYERS * 4)
        p.layers.tones.forEachIndexed { i, t -> t?.parts?.copyInto(layers, i * 4) }
        GLES30.glUniform4fv(uLayerToneParts, Masks.MAX_LAYERS, layers, 0)
        GLES30.glUniform4fv(uFinishParts, 1, p.finish?.parts ?: NO_PARTS, 0)
    }

    /** After [bind], with the program in use: [FilmHalo] has the map of [p] on its unit. */
    fun setFilmHalo(p: ShaderParams) = GLES30.glUniform4fv(uFilmHalo, 1, p.filmHalo, 0)

    /** The editor's clipping warning goes by the look's own white and black. After [bind], with the program in use. */
    fun setClipLevels(l: ClipLevels) {
        GLES30.glUniform3f(uClipWhite, l.white[0], l.white[1], l.white[2])
        GLES30.glUniform3f(uClipBlack, l.black[0], l.black[1], l.black[2])
    }

    /**
     * Video: moves every grain seed with the frame counter (0 = the fixed, position-only grain of photos). Call after
     * [bind], while this program is in use.
     */
    fun setGrainFrame(frame: Float) = GLES30.glUniform1f(uGrainFrame, frame)

    /**
     * Live renderers: the bloom-halo unit holds [HalationPrepass]'s gathered halation, not the boosted copy. Call after
     * [bind], while this program is in use; [bind] turns it off again.
     */
    fun setHaloPre(on: Boolean) = GLES30.glUniform1f(uHaloPre, if (on) 1f else 0f)

    /** Mask layer uniforms (positions in image pixels of an [imageWidth] x [imageHeight] image); uses this program. */
    fun bindMasks(p: ShaderParams, imageWidth: Int, imageHeight: Int) {
        GLES30.glUseProgram(id)
        GLES30.glUniform2f(uImageSize, imageWidth.toFloat(), imageHeight.toFloat())
        bindLayers(p.layers)
        GLES30.glUniform1i(uDepthMap, DepthTexture.UNIT)
        GLES30.glUniform4f(uDepthBlur, p.depthBlurPx, p.depthFocus, p.depthFalloff, p.depthEdge)
    }

    /**
     * The lens blur's mask pass (bokeh_prep.glsl): after [bindMasks]; [sourceUnit] holds the boosted copy, sampled at
     * [lod]. Every sampler gets its own unit as in [bind]: samplers of different types left on unit 0 fail the draw.
     */
    fun bokehPrep(sourceUnit: Int, lod: Float, g: BokehTexture.Geometry) {
        GLES30.glUniform1i(uImage, 0)
        GLES30.glUniform1i(uLut, LutTexture.UNIT)
        GLES30.glUniform1i(uShading, ShadingTexture.UNIT)
        GLES30.glUniform1i(uBase, ImageTexture.BASE_UNIT)
        GLES30.glUniform1i(uBloomHalo, ImageTexture.BLOOM_HALO_UNIT)
        GLES30.glUniform1i(uBloomTail, ImageTexture.BLOOM_TAIL_UNIT)
        GLES30.glUniform1i(uSkinMask, MaskTexture.UNIT)
        GLES30.glUniform1i(uBrushMask, BrushTexture.UNIT)
        GLES30.glUniform1i(uFilmLut, FilmTextures.FILM_UNIT)
        GLES30.glUniform1i(uPrintLut, FilmTextures.PRINT_UNIT)
        GLES30.glUniform1i(uDepthMap, DepthTexture.UNIT)
        GLES30.glUniform1i(uBokeh, BokehTexture.UNIT)
        GLES30.glUniform1i(uFlare, ImageTexture.FLARE_UNIT)
        GLES30.glUniform2f(uScale, 1f, 1f) // the whole target (develop.vert)
        GLES30.glUniform1f(uFlipY, 0f)
        GLES30.glUniform4f(uUvRect, 0f, 0f, 1f, 1f)
        GLES30.glUniform1i(uBokehSrc, sourceUnit)
        GLES30.glUniform1f(uBokehSrcLod, lod)
        GLES30.glUniform2f(uBokehSize, g.width.toFloat(), g.height.toFloat())
        GLES30.glUniform1f(uBokehScale, g.scale)
    }

    /** After [bind], with the program in use: the bound image went through the wavelet denoise pre-pass (WaveletDenoise). */
    fun setDenoisePre(on: Boolean) {
        GLES30.glUniform1f(uDenoisePre, if (on) 1f else 0f)
    }

    /** Preview only (the export shader has no warning): after [bind], with the program in use. */
    fun setClipWarning(on: Boolean) {
        GLES30.glUniform1f(uClipWarn, if (on) 1f else 0f)
    }

    /**
     * Film look (shaders/film_form.glsl); programs without it find no locations (-1, ignored). Everything 0 = off
     * without one.
     */
    private fun bindFilm(p: ShaderParams, g: SampleGeometry) {
        GLES30.glUniform1i(uFilmLut, FilmTextures.FILM_UNIT)
        GLES30.glUniform1i(uPrintLut, FilmTextures.PRINT_UNIT)
        val f = p.film
        val amount = if (f != null) p.filmAmount else 0f
        GLES30.glUniform1f(uFilmAmount, amount)
        if (f == null) {
            GLES30.glUniform1f(uFilmUmPerPx, 0f)
            GLES30.glUniform1f(uFilmGrain, 0f)
            GLES30.glUniform3f(uFormHalation, 0f, 0f, 0f)
            GLES30.glUniform3f(uFormScatter, 0f, 0f, 0f)
            return
        }
        val s = f.stock
        fun vec3(loc: Int, v: FloatArray, k: Float = 1f) = GLES30.glUniform3f(loc, v[0] * k, v[1] * k, v[2] * k)
        GLES30.glUniform1f(uFilmLutSize, f.film.size.toFloat())
        GLES30.glUniform1f(uPrintLutSize, f.print.size.toFloat())
        vec3(uFilmDMin, s.densityMin)
        vec3(uFilmDMax, s.densityMax)
        GLES30.glUniform1f(uFilmUmPerPx, FilmTextures.FRAME_WIDTH_UM / maxOf(g.imageWidth, g.imageHeight))
        // Halation and scatter happen before the film, so Strength fades them with the film render.
        val optics = p.halation * amount
        // A film scan export (finer pixels) matches the grain's strength at print size, not per pixel (see ScanScale).
        GLES30.glUniform1f(uFilmGrain, p.filmGrain * (if (g.renderScale > 1f) ScanScale.GRAIN else 1f))
        val form = s.formation
        vec3(uFormGrainRms, form.grainRms)
        vec3(uFormHalation, p.channelOrder.before(form.halation), optics)
        GLES30.glUniform1f(uFormHaloUm, form.haloRadiusUm)
        vec3(uFormScatter, p.channelOrder.before(form.scatter), optics.coerceAtMost(1f))
        GLES30.glUniform1f(uFormScatterUm, form.scatterUm)
    }

    private fun bindLeaks(l: LeakUniforms) {
        val n = LightLeaks.MAX_LEAKS
        GLES30.glUniform1i(uLeakCount, l.count)
        GLES30.glUniform4fv(uLeakGeom, n, l.geom, 0)
        GLES30.glUniform4fv(uLeakShape, n, l.shape, 0)
        GLES30.glUniform4fv(uLeakColor, n, l.color, 0)
        GLES30.glUniform4fv(uLeakOuter, n, l.outer, 0)
        GLES30.glUniform4fv(uLeakForm, n, l.form, 0)
        GLES30.glUniform4fv(uLeakLook, n, l.look, 0)
        GLES30.glUniform4fv(uLeakRadii, n * 2, l.radii, 0)
    }

    private fun bindFilmLeaks(fl: FilmLeakUniforms) {
        val n = app.rawboy.develop.FilmLeaks.MAX_LEAKS
        GLES30.glUniform1i(uFlCount, fl.count)
        GLES30.glUniform4fv(uFlBox, n, fl.box, 0)
        GLES30.glUniform4fv(uFlForm, n, fl.form, 0)
        GLES30.glUniform4fv(uFlTint, n, fl.tint, 0)
        GLES30.glUniform4fv(uFlTint2, n, fl.tint2, 0)
        GLES30.glUniform4fv(uFlLook, n, fl.look, 0)
        GLES30.glUniform4fv(uFlGrade, n, fl.grade, 0)
    }

    /** Light effects (shaders/light_fx.glsl): their uniforms; the segment data is on [FxTexture.UNIT]. */
    private fun bindFx(f: FxUniforms) {
        val n = LightEffects.MAX_EFFECTS
        GLES30.glUniform1i(uFx, FxTexture.UNIT)
        GLES30.glUniform1i(uFxCount, f.count)
        GLES30.glUniform4fv(uFxGeom, n, f.geom, 0)
        GLES30.glUniform4fv(uFxShape, n, f.shape, 0)
        GLES30.glUniform4fv(uFxColor, n, f.color, 0)
        GLES30.glUniform4fv(uFxRange, n, f.range, 0)
    }

    private val brushSlots = FloatArray(Masks.MAX_LAYERS * 4)
    private val warpK = FloatArray(18)
    private val vigK = FloatArray(5)
    private val matBuf = FloatArray(9)

    private fun glMat3(m: DoubleArray): FloatArray {
        // Row-major DoubleArray(9) -> GL column-major FloatArray(9).
        matBuf[0] = m[0].toFloat(); matBuf[1] = m[3].toFloat(); matBuf[2] = m[6].toFloat()
        matBuf[3] = m[1].toFloat(); matBuf[4] = m[4].toFloat(); matBuf[5] = m[7].toFloat()
        matBuf[6] = m[2].toFloat(); matBuf[7] = m[5].toFloat(); matBuf[8] = m[8].toFloat()
        return matBuf
    }

    private fun bindLayers(l: LayerUniforms, checkView: Int = 0) {
        val n = Masks.MAX_LAYERS
        GLES30.glUniform1i(uLayerCount, l.count)
        GLES30.glUniform4fv(uMaskGeom, n, l.geom, 0)
        GLES30.glUniform4fv(uMaskShape, n, l.shape, 0)
        GLES30.glUniform4fv(uMaskForm, n, l.form, 0)
        GLES30.glUniform4fv(uLayerTone, n, l.tone, 0)
        GLES30.glUniform4fv(uLayerColor, n, l.color, 0)
        GLES30.glUniformMatrix3fv(uLayerWb, n, false, l.whiteBalance, 0)
        GLES30.glUniform1i(uMaskView, if (l.view > 0) l.view else checkView)
        GLES30.glUniform1fv(uLayerBlur, n, l.blur, 0)
        GLES30.glUniform1fv(uLayerRetouch, n, l.retouch, 0)
        // Painted masks: slot i of the 2x2 brush atlas (see BrushTexture); zero size = no strokes.
        GLES30.glUniform1i(uBrushMask, BrushTexture.UNIT)
        brushSlots.fill(0f)
        var w = 1
        var h = 1
        l.brush.forEachIndexed { i, r ->
            if (r == null) return@forEachIndexed
            val base = i * 4
            brushSlots[base] = (i % 2) * 0.5f
            brushSlots[base + 1] = (i / 2) * 0.5f
            brushSlots[base + 2] = 0.5f
            brushSlots[base + 3] = 0.5f
            w = r.width
            h = r.height
        }
        GLES30.glUniform4fv(uBrushSlot, n, brushSlots, 0)
        GLES30.glUniform2f(uBrushTexel, 1f / (2 * w), 1f / (2 * h))
    }

    /**
     * The live renderers' whole-image copies: textures they render from the current frame and bind to the base and
     * bloom units themselves, instead of [ShaderParams.base] / [ShaderParams.bloomHalo] / [ShaderParams.bloomTail]
     * (copies made from a readback lag the live image; bloom then trails behind moving lights). With bloom on, the tail's
     * unit holds [BloomPrepass]'s texture. Call after [bind].
     */
    fun bindLiveCopies(p: ShaderParams, baseWidth: Int, baseHeight: Int) {
        GLES30.glUniform1f(uClarity, p.highpassContrast)
        GLES30.glUniform1f(uBloom, p.bloom)
        // No anamorphic flare in the viewfinder (no flare source; Pro only): uAnamorphic stays as [bind] set it.
        GLES30.glUniform2f(uBaseTexel, 1f / baseWidth, 1f / baseHeight)
        GLES30.glUniform2f(uBloomHaloTexel, 1f / baseWidth, 1f / baseHeight)
        GLES30.glUniform1f(uBloomPre, 1f)
    }

    private fun bindLens(l: LensTransform) {
        val info = l.info
        GLES30.glUniformMatrix3fv(uOutToImage, 1, false, glMat3(l.outToImage), 0)
        GLES30.glUniformMatrix3fv(uToSensor, 1, false, glMat3(l.toSensor), 0)
        GLES30.glUniformMatrix3fv(uFromSensor, 1, false, glMat3(l.fromSensor), 0)
        GLES30.glUniform2f(uImageCenter, l.centerX.toFloat(), l.centerY.toFloat())
        GLES30.glUniform1f(uHalfDiagonal, l.halfDiagonal.toFloat())
        GLES30.glUniform1f(uZoom, l.zoom.toFloat())
        GLES30.glUniform1f(uManualK, l.manualK.toFloat())
        GLES30.glUniform1f(uAnamorphicK, l.anamorphicK.toFloat())
        GLES30.glUniform1f(uFisheyeT, l.fisheyeT.toFloat())
        GLES30.glUniform1f(uFisheyeFe, l.fisheyeFe.toFloat())
        GLES30.glUniform2f(uFisheyeCenter, l.fisheyeOffsetX.toFloat(), l.fisheyeOffsetY.toFloat())
        GLES30.glUniform1f(uClipFrame, if (l.clipFrame && !l.fillOutside) 1f else 0f)
        GLES30.glUniform1f(uFillOutside, if (l.fillOutside) 1f else 0f)
        val warp = l.warp
        GLES30.glUniform1f(uWarpOn, if (warp != null) 1f else 0f)
        GLES30.glUniform1f(uWarpPlanes, l.warpPlanes.toFloat())
        warpK.fill(0f)
        warp?.coefficients?.forEachIndexed { i, v -> if (i < 18) warpK[i] = v.toFloat() }
        GLES30.glUniform1fv(uWarpK, 18, warpK, 0)
        GLES30.glUniform2f(uWarpCenter, l.warpCenterX.toFloat(), l.warpCenterY.toFloat())
        GLES30.glUniform1f(uWarpNorm, l.warpNorm.toFloat())
        GLES30.glUniform2f(uCaShift, (l.caScaleRed - 1).toFloat(), (l.caScaleBlue - 1).toFloat())
        val vig = l.vignette
        GLES30.glUniform1f(uVigOn, if (vig != null) 1f else 0f)
        for (i in 0 until 5) vigK[i] = (vig?.k?.getOrNull(i) ?: 0.0).toFloat()
        GLES30.glUniform1fv(uVigK, 5, vigK, 0)
        GLES30.glUniform2f(uVigCenter, l.vignetteCenterX.toFloat(), l.vignetteCenterY.toFloat())
        GLES30.glUniform1f(uVigNorm, l.vignetteNorm.toFloat())
        val shading = info.shading
        GLES30.glUniform1f(uShadingUndo, if (l.undoShading) 1f else 0f)
        GLES30.glUniform1i(uShading, ShadingTexture.UNIT)
        GLES30.glUniform4f(
            uShadingGrid,
            (shading?.originV ?: 0.0).toFloat(), (shading?.originH ?: 0.0).toFloat(),
            (shading?.spacingV ?: 1.0).toFloat(), (shading?.spacingH ?: 1.0).toFloat(),
        )
        GLES30.glUniform2f(uShadingPoints, (shading?.pointsV ?: 1).toFloat(), (shading?.pointsH ?: 1).toFloat())
        GLES30.glUniform2f(uSensorSize, info.sensorWidth.toFloat(), info.sensorHeight.toFloat())
        GLES30.glUniform1f(uManualVig, l.manualVignette.toFloat())
        GLES30.glUniform1f(uManualVigMid, l.manualVignetteMidpoint.toFloat())
    }

    /** Makes this the program in use again, after passes of another one. */
    fun use() = GLES30.glUseProgram(id)

    fun release() = GLES30.glDeleteProgram(id)

    companion object {
        val FULL_UV_RECT = floatArrayOf(0f, 0f, 1f, 1f)
        private val NO_PARTS = FloatArray(4)
    }
}

/** A small whole-image copy (high-pass contrast, bloom) on its own unit; re-uploads when it changes. */
internal class ImageTexture(private val unit: Int) {
    private val id = GlUtil.createTexture(GLES30.GL_LINEAR)
    private var uploaded: PreviewImage? = null

    fun bind(base: PreviewImage?) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        if (base != null && base !== uploaded) {
            GlUtil.uploadHalfRgb(base.width, base.height, base.pixels)
            uploaded = base
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val BASE_UNIT = 3
        const val BLOOM_HALO_UNIT = 4
        const val BLOOM_TAIL_UNIT = 5
        const val FLARE_UNIT = 14
    }
}

/**
 * The skin mask (R16F) or Portrait retouch map (RGBA16F: R = skin mask, GBA = log2 RGB gains) on unit 6;
 * re-uploads whenever either changes.
 */
internal class MaskTexture {
    private val id = GlUtil.createTexture(GLES30.GL_LINEAR)
    private var uploadedMask: SkinMask? = null
    private var uploadedRetouch: RetouchMap? = null

    init {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, 1, 1, 0,
            GLES30.GL_RGBA, GLES30.GL_FLOAT, ByteBuffer.allocateDirect(16),
        )
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun bind(mask: SkinMask?, retouch: RetouchMap? = null) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        if (retouch != null) {
            if (retouch !== uploadedRetouch) {
                // A duplicate: the halves may be shared between maps (RetouchMap.withStrength) and other threads.
                val buf = retouch.halves.duplicate()
                buf.position(0)
                GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
                GLES30.glTexImage2D(
                    GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, retouch.width, retouch.height, 0,
                    GLES30.GL_RGBA, GLES30.GL_HALF_FLOAT, buf,
                )
                uploadedRetouch = retouch
                uploadedMask = null
            }
        } else if (mask != null && (mask !== uploadedMask || uploadedRetouch != null)) {
            mask.data.position(0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R16F, mask.width, mask.height, 0,
                GLES30.GL_RED, GLES30.GL_FLOAT, mask.data,
            )
            uploadedMask = mask
            uploadedRetouch = null
        } else if (mask == null && (uploadedMask != null || uploadedRetouch != null)) {
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, 1, 1, 0,
                GLES30.GL_RGBA, GLES30.GL_FLOAT, ByteBuffer.allocateDirect(16),
            )
            uploadedMask = null
            uploadedRetouch = null
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 6
    }
}

/**
 * The colour guided-filter depth coefficients (`RGBA16F`: `mean_a.rgb`, `mean_b`) on their own unit; re-uploads when
 * the depth map, base guide or edge softness changes. Unit 13: 10-11 hold the wavelet denoise result in the develop
 * draw, and the lens blur passes (which also read this map) moved to 12.
 */
internal class DepthTexture {
    private val id = GlUtil.createTexture(GLES30.GL_LINEAR)
    private var uploaded: DepthMap? = null
    private var uploadedBase: PreviewImage? = null
    private var uploadedEdge = -1f

    init {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, 1, 1, 0,
            GLES30.GL_RGBA, GLES30.GL_FLOAT, ByteBuffer.allocateDirect(16),
        )
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun bind(depth: DepthMap?, base: PreviewImage? = null, edge: Float = ShaderParams.DEFAULT_DEPTH_EDGE) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        if (depth != null && (depth !== uploaded || base !== uploadedBase || edge != uploadedEdge)) {
            val buf = GuidedDepth.compute(depth, base, edge)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, depth.width, depth.height, 0,
                GLES30.GL_RGBA, GLES30.GL_FLOAT, buf,
            )
            uploaded = depth
            uploadedBase = base
            uploadedEdge = edge
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 13
    }
}

/**
 * The layers' painted masks ([BrushRaster], RG8: paint, erase) in one 2x2 atlas on its own unit, one slot per packed
 * layer. A plain 2D texture rather than an array: a program that never binds it (the viewfinder) leaves the sampler
 * on unit 0 with uImage, and samplers of different types on one unit are an error. Uploads only what changed.
 */
internal class BrushTexture {
    private val id = GlUtil.createTexture(GLES30.GL_LINEAR)
    private var slotW = 0
    private var slotH = 0
    private val slotRaster = arrayOfNulls<BrushRaster>(4)
    private val slotVersion = IntArray(4)
    private val maxSize = IntArray(1).also { GLES30.glGetIntegerv(GLES30.GL_MAX_TEXTURE_SIZE, it, 0) }[0]

    init {
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RG8, 1, 1, 0, GLES30.GL_RG, GLES30.GL_UNSIGNED_BYTE,
            java.nio.ByteBuffer.allocateDirect(2),
        )
    }

    fun bind(brush: List<BrushRaster?>) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        val any = brush.firstOrNull { it != null }
        if (any != null && 2 * maxOf(any.width, any.height) <= maxSize) {
            if (any.width != slotW || any.height != slotH) {
                slotW = any.width
                slotH = any.height
                GLES30.glTexImage2D(
                    GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RG8, 2 * slotW, 2 * slotH, 0, GLES30.GL_RG, GLES30.GL_UNSIGNED_BYTE, null as java.nio.Buffer?,
                )
                slotRaster.fill(null)
            }
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
            brush.forEachIndexed { i, r ->
                if (r == null || r.width != slotW || r.height != slotH) return@forEachIndexed
                slotVersion[i] = r.upload(slotVersion[i], slotRaster[i] !== r) { pixels, rect ->
                    GLES30.glPixelStorei(GLES30.GL_UNPACK_ROW_LENGTH, r.width)
                    GLES30.glPixelStorei(GLES30.GL_UNPACK_SKIP_PIXELS, rect.x)
                    GLES30.glPixelStorei(GLES30.GL_UNPACK_SKIP_ROWS, rect.y)
                    pixels.position(0)
                    GLES30.glTexSubImage2D(
                        GLES30.GL_TEXTURE_2D, 0, (i % 2) * slotW + rect.x, (i / 2) * slotH + rect.y, rect.width, rect.height,
                        GLES30.GL_RG, GLES30.GL_UNSIGNED_BYTE, pixels,
                    )
                }
                slotRaster[i] = r
            }
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ROW_LENGTH, 0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_SKIP_PIXELS, 0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_SKIP_ROWS, 0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 7
    }
}

/**
 * The light effects' segment data (RGBA32F, [LightEffects.ROW] x rows, read with texelFetch) on its own unit; uploads
 * when it changes (the packer hands out the same [FxData] while only placement or colour change).
 */
internal class FxTexture {
    private val id = GlUtil.createTexture(GLES30.GL_NEAREST)
    private var uploaded: FxData? = null

    init {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA32F, 1, 1, 0, GLES30.GL_RGBA, GLES30.GL_FLOAT,
            java.nio.ByteBuffer.allocateDirect(16).order(java.nio.ByteOrder.nativeOrder()).asFloatBuffer(),
        )
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun bind(data: FxData?) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        if (data != null && data !== uploaded) {
            val buf = java.nio.ByteBuffer.allocateDirect(data.data.size * 4).order(java.nio.ByteOrder.nativeOrder()).asFloatBuffer()
            buf.put(data.data).position(0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA32F, LightEffects.ROW, data.rows, 0, GLES30.GL_RGBA, GLES30.GL_FLOAT, buf,
            )
            uploaded = data
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 15
    }
}

/**
 * The editor's levels, curves and Finish (RGBA32F, [ToneTable.SIZE] wide, read with texelFetch) on their own unit: the photo's
 * tone, each packed layer's, then Finish's rows ([Shaders.FINISH_ROW]). Uploads only the tables that changed. The unit is one of
 * the wavelet denoise's, so bind it after those passes, right before the draw.
 */
internal class ToneTexture {
    private var id = 0
    private val uploaded = arrayOfNulls<Any>(Masks.MAX_LAYERS + 2)

    fun bind(p: ShaderParams) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        if (id == 0) {
            id = GlUtil.createTexture(GLES30.GL_NEAREST)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA32F, ToneTable.SIZE, Shaders.FINISH_ROW + FinishTable.ROWS, 0,
                GLES30.GL_RGBA, GLES30.GL_FLOAT, null as java.nio.Buffer?,
            )
        }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
        upload(0, 0, p.tone, p.tone?.data)
        p.layers.tones.forEachIndexed { i, t -> upload(1 + i, ToneTable.ROWS * (1 + i), t, t?.data) }
        upload(Masks.MAX_LAYERS + 1, Shaders.FINISH_ROW, p.finish, p.finish?.data)
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    private fun upload(slot: Int, row: Int, table: Any?, data: FloatArray?) {
        if (table == null || data == null || table === uploaded[slot]) return
        val buf = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()
        buf.put(data).position(0)
        GLES30.glTexSubImage2D(
            GLES30.GL_TEXTURE_2D, 0, 0, row, ToneTable.SIZE, data.size / (ToneTable.SIZE * 4), GLES30.GL_RGBA, GLES30.GL_FLOAT, buf,
        )
        uploaded[slot] = table
    }

    fun release() {
        if (id != 0) GLES30.glDeleteTextures(1, intArrayOf(id), 0)
        id = 0
    }

    companion object {
        const val UNIT = 10
    }
}

/** The lens shading gain map (R16F) on its own texture unit; re-uploads when the image changes. */
internal class ShadingTexture {
    private val id: Int
    private var uploaded: LensInfo.ShadingMap? = null

    init {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        id = ids[0]
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        // A 1x1 neutral map so the sampler is always complete.
        GLES30.glTexImage2D(
            GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R16F, 1, 1, 0, GLES30.GL_RED, GLES30.GL_FLOAT,
            java.nio.FloatBuffer.wrap(floatArrayOf(1f)),
        )
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun bind(map: LensInfo.ShadingMap?) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + UNIT)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, id)
        if (map != null && map !== uploaded) {
            map.gains.position(0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
            GLES30.glTexImage2D(
                GLES30.GL_TEXTURE_2D, 0, GLES30.GL_R16F, map.pointsH, map.pointsV, 0,
                GLES30.GL_RED, GLES30.GL_FLOAT, map.gains,
            )
            uploaded = map
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 2
    }
}

/** The 3D LUT texture on its own texture unit; re-uploads only when the LUT changes. */
internal class LutTexture(private val unit: Int = UNIT) {
    private val id: Int
    private var uploaded: LutData? = null

    init {
        val ids = IntArray(1)
        GLES30.glGenTextures(1, ids, 0)
        id = ids[0]
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id)
        for (param in intArrayOf(GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_TEXTURE_MAG_FILTER)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, param, GLES30.GL_LINEAR)
        }
        for (param in intArrayOf(GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_TEXTURE_WRAP_R)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, param, GLES30.GL_CLAMP_TO_EDGE)
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    /** Binds [lut] to its unit, uploading it if it isn't the one already on the GPU. Leaves unit 0 active. */
    fun bind(lut: LutData?) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, id)
        if (lut != null && lut !== uploaded) {
            lut.data.position(0)
            GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 4)
            GLES30.glTexImage3D(
                GLES30.GL_TEXTURE_3D, 0, GLES30.GL_RGB16F, lut.size, lut.size, lut.size, 0,
                GLES30.GL_RGB, GLES30.GL_FLOAT, lut.data,
            )
            uploaded = lut
        }
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0)
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(id), 0)

    companion object {
        const val UNIT = 1
    }
}

/** The film and print LUTs of a [FilmData] (shaders/film_form.glsl), each on its own unit. */
internal class FilmTextures {
    private val film = LutTexture(FILM_UNIT)
    private val print = LutTexture(PRINT_UNIT)

    fun bind(f: FilmData?) {
        film.bind(f?.film)
        print.bind(f?.print)
    }

    fun release() {
        film.release()
        print.release()
    }

    companion object {
        const val FILM_UNIT = 8
        const val PRINT_UNIT = 9

        /** The frame the film is sized on: a 35 mm frame, 36 mm on the long side. Sizes grain and halation. */
        const val FRAME_WIDTH_UM = 36000f
    }
}

internal class FullscreenQuad {
    private val vao: Int
    private val vbo: Int

    init {
        val ids = IntArray(1)
        GLES30.glGenVertexArrays(1, ids, 0)
        vao = ids[0]
        GLES30.glGenBuffers(1, ids, 0)
        vbo = ids[0]
        val vertices = floatArrayOf(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)
        val data = ByteBuffer.allocateDirect(vertices.size * 4).order(ByteOrder.nativeOrder())
            .asFloatBuffer().apply { put(vertices); position(0) }
        GLES30.glBindVertexArray(vao)
        GLES30.glBindBuffer(GLES30.GL_ARRAY_BUFFER, vbo)
        GLES30.glBufferData(GLES30.GL_ARRAY_BUFFER, vertices.size * 4, data, GLES30.GL_STATIC_DRAW)
        GLES30.glEnableVertexAttribArray(0)
        GLES30.glVertexAttribPointer(0, 2, GLES30.GL_FLOAT, false, 0, 0)
        GLES30.glBindVertexArray(0)
    }

    fun draw() {
        GLES30.glBindVertexArray(vao)
        GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)
        GLES30.glBindVertexArray(0)
    }

    fun release() {
        GLES30.glDeleteVertexArrays(1, intArrayOf(vao), 0)
        GLES30.glDeleteBuffers(1, intArrayOf(vbo), 0)
    }
}
