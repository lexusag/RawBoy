package app.rawboy.camera.timelapse

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import app.rawboy.auto.AutoAnalysis
import app.rawboy.auto.analysis.MeterArea
import app.rawboy.camera.ShotSaver
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.film.FilmData
import app.rawboy.gl.BloomSources
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ThumbnailRenderer
import app.rawboy.lens.LensInfo
import app.rawboy.lens.LensTransform
import app.rawboy.lut.LutData
import app.rawboy.raw.RawImage
import app.rawboy.session.PhotoSession
import app.rawboy.session.RenderContext
import java.io.File
import java.io.IOException
import java.util.concurrent.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * The develop of a whole series as text: what the photo editor stores of a photo, and the look it was picked with. The same develop
 * always gives the same text, by which a finished export is known.
 */
internal data class SeriesState(val params: DevelopParams, val look: String? = null) {
    fun encode(): String = Edits.encodeFull(params).also { o -> look?.let { o.put(LOOK, it) } }.toString()

    companion object {
        private const val LOOK = "look"

        fun decode(text: String, defaults: DevelopParams): SeriesState {
            val o = JSONObject(text)
            val params = Edits.decodeFull(o, defaults) ?: throw IOException("Unreadable edits")
            return SeriesState(params, o.optString(LOOK).takeIf { it.isNotEmpty() })
        }
    }
}

/**
 * The frames of a series and their develop. One state holds for every frame; what differs from frame to frame is only its own
 * as-shot white (the camera held one) and, with smooth exposure, the little the shutter and ISO missed the ramp's aim by
 * ([IntervalFrame.ev]). Nothing here meters a frame by itself: that is what makes a timelapse flicker. Only a series of finished
 * photos, which the phone has processed one by one, is evened out ([SeriesLevel]). Thread-safe. Port of iOS `SeriesSource.swift`.
 */
internal class SeriesSource private constructor(
    private val app: Context,
    private val store: TimelapseStore,
    private val id: String,
    val files: List<File>,
    val format: IntervalFormat,
    private val stored: String?,
    val context: RenderContext,
) : AutoCloseable {
    /** A frame decoded for the screen: everything its develop needs. */
    class Copy(val preview: PreviewImage, val lens: LensInfo, val defaults: DevelopParams, val base: PreviewImage, val bloom: BloomSources)

    private val log = store.frameLog(id)
    private val level = SeriesLevel.corrections(log)
    private var madeShot: String? = null
    private val copies = kept<Copy>(KEPT)
    private val light = kept<Copy>(LIGHT_KEPT)
    private val renderer = ThumbnailRenderer()

    val count: Int get() = files.size

    /** The frames that have a light copy. */
    val lightFrames: List<Int> get() = synchronized(light) { light.keys.toList() }

    /** The camera's develop of the series; worked out from the first frame when the app ended before it was noted. */
    suspend fun shot(): String {
        (stored ?: madeShot)?.let { return it }
        return withContext(Dispatchers.Default) {
            RawImage.open(app, Uri.fromFile(firstReadable()), context.extraBlack, context.black).use { img ->
                val a = AutoAnalysis.analyze(app, img, "series", 4f, 0f, detectSkin = false, meter = MeterArea.Centre(0.5f), phoneAe = true)
                Edits.encodeFull(a.autoBase).toString().also { madeShot = it }
            }
        }
    }

    private fun firstReadable(): File = files.take(SeriesGaps.IN_A_ROW + 1).firstOrNull { f ->
        runCatching { RawImage.open(app, Uri.fromFile(f), draft = true).close() }.isSuccess
    } ?: throw IOException("No frame can be read")

    /** What frame [index] is developed with, over its file's own [defaults]. */
    fun params(state: String, index: Int, defaults: DevelopParams): DevelopParams {
        val p = SeriesState.decode(state, defaults).params
        val n = IntervalFrame.numberOf(files[index].name) ?: return p
        return p.copy(exposure = p.exposure + ((log[n]?.ev ?: 0.0) + (level[n] ?: 0.0)).toFloat())
    }

    /** The shader's values for a frame with [params]. */
    suspend fun shaderParams(params: DevelopParams, defaults: DevelopParams, lens: LensInfo, base: PreviewImage, bloom: BloomSources): ShaderParams {
        val lut: LutData? = if (params.film == null) params.lut?.let { ShotSaver.loadLut(app, it) } else null
        val film: FilmData? = params.film?.let { ShotSaver.loadFilm(app, it) }
        return ShaderParams.from(
            params, defaults, lut, LensTransform(lens, params), base, bloom, null,
            grainSizeScale = context.grainSize, grainStrength = context.grainStrength, film = film,
        )
    }

    /** A frame opened from its file; [draft] at half size, where the picture wanted is small enough. Blocks. */
    fun open(index: Int, draft: Boolean): RawImage = RawImage.open(app, Uri.fromFile(files[index]), context.extraBlack, context.black, draft)

    private fun copy(index: Int, side: Int, cache: MutableMap<Int, Copy>): Copy {
        synchronized(cache) { cache[index] }?.let { return it }
        // Half of the photo's pixels are more than any screen copy has.
        val made = open(index, draft = true).use { img ->
            val (base, bloom) = PhotoSession.copiesOf(img)
            Copy(img.createPreview(side), img.lens, PhotoSession.asShotDefaults(img), base, bloom)
        }
        synchronized(cache) { cache[index] = made }
        return made
    }

    /** The first frame that opens: a broken one at the start doesn't shut the whole series ([SeriesGaps]). */
    suspend fun firstCopy(): Copy = withContext(Dispatchers.Default) {
        var failure: Throwable? = null
        for (index in 0 until minOf(files.size, SeriesGaps.IN_A_ROW + 1)) {
            try {
                return@withContext copy(index, SIDE, copies)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                failure = e
            }
        }
        throw failure ?: IOException("No frames")
    }

    /** Frame [index] with [state], at most [side] px long. */
    suspend fun image(index: Int, state: String, side: Int = SIDE): Bitmap = picture(index, state, side, SIDE, copies)

    /** Frame [index] small, from a light copy: made once, then a develop takes milliseconds. */
    suspend fun thumb(index: Int, state: String): Bitmap = picture(index, state, LIGHT_SIDE, LIGHT_SIDE, light)

    private suspend fun picture(index: Int, state: String, side: Int, copySide: Int, cache: MutableMap<Int, Copy>): Bitmap =
        withContext(Dispatchers.Default) {
            val c = copy(index, copySide, cache)
            val p = params(state, index, c.defaults)
            renderer.render(shaderParams(p, c.defaults, c.lens, c.base, c.bloom), c.preview, side)
        }

    /** The gallery's cover: the first frame, as edited. */
    suspend fun writeCover(state: String? = null) {
        val picture = image(0, state ?: shot(), COVER_SIDE)
        withContext(Dispatchers.IO) {
            val file = store.coverFile(id)
            val part = File(file.path + ".part")
            part.outputStream().use { picture.compress(Bitmap.CompressFormat.JPEG, 80, it) }
            part.renameTo(file)
        }
    }

    override fun close() = renderer.close()

    companion object {
        /** Long side of the picture under the finger. */
        const val SIDE = 1600

        /** Light copies kept for the strip and for playing (~2 MB each). */
        const val LIGHT_KEPT = 60
        private const val LIGHT_SIDE = 640
        private const val COVER_SIDE = 720

        /** Decoded previews kept (~15 MB each). */
        private const val KEPT = 4

        private fun <T> kept(limit: Int) = object : LinkedHashMap<Int, T>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Int, T>) = size > limit
        }

        /** Null when there is nothing to open: no series, or no frames. Reads the disk. */
        fun of(app: Context, store: TimelapseStore, manifest: TimelapseManifest): SeriesSource? {
            val series = manifest.series ?: return null
            val files = store.frames(manifest.id).ifEmpty { return null }
            val context = RenderContext.parse(series.context?.let { runCatching { JSONObject(it) }.getOrNull() })
            return SeriesSource(app.applicationContext, store, manifest.id, files, series.format, series.shot, context)
        }
    }
}
