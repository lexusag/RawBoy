package app.rawboy.camera.edit

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import app.rawboy.auto.CaptureDate
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.Edition
import app.rawboy.camera.ShotDevelop
import app.rawboy.camera.ShotSaver
import app.rawboy.camera.StackedNames
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.platform.ActivePlatform
import app.rawboy.develop.ClipLevels
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.develop.Imprint
import app.rawboy.develop.ImprintFacts
import app.rawboy.export.ExportFormat
import app.rawboy.export.ExportSettings
import app.rawboy.export.FrameColorPicker
import app.rawboy.export.HeicSupport
import app.rawboy.export.JpegEncoder
import app.rawboy.export.MediaStoreOutput
import app.rawboy.export.OutputNaming
import app.rawboy.film.FilmData
import app.rawboy.gl.PreviewImage
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ThumbnailRenderer
import app.rawboy.lut.LutData
import app.rawboy.session.PhotoSession
import app.rawboy.session.RenderContext
import java.io.ByteArrayOutputStream
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext

/**
 * A gallery photo opened for its edit: decoded as the camera decoded it, with the record of how it was shot and the edit it
 * has. Both the editor and the gallery's Share of an edited photo work on one of these. Main thread, as [PhotoSession].
 */
internal class OpenPhoto(
    private val app: Context,
    scope: CoroutineScope,
    val item: GalleryItemGroup,
    private val settings: CameraSettings,
    onMessage: (String) -> Unit = {},
) : AutoCloseable {
    val key = PhotoEditStore.key(item)
    val store = PhotoEditStore.get(app)
    val session = PhotoSession(
        app, scope, onMessage,
        lutLoader = { ShotSaver.loadLut(app, it) },
        filmLoader = { ShotSaver.loadFilm(app, it) },
    )
    private val renderer = ThumbnailRenderer()

    lateinit var bases: LookBases
        private set
    lateinit var defaults: DevelopParams
        private set
    private lateinit var recipe: CaptureRecipe

    /** The look the session shows ([apply]): its grain goes with it. */
    private var shownLook: String? = null

    /** The file that is developed: the RAW of a pair. */
    private val source = item.raw ?: item.primary
    private val uri: Uri = Uri.parse(source.id)

    /** Decodes the photo; what it looks like now. Throws when the file can't be read. */
    suspend fun open(): EditState {
        // A shot that is still being developed needs the memory a second photo would take, and its record comes last.
        ShotSaver.pending.first { it == 0 }
        memory.lock(this)
        val platform = ActivePlatform.get(app).profile
        val kept = withContext(Dispatchers.IO) {
            store.recipe(key) ?: CaptureRecipe.unrecorded(
                description(), source.isRaw, settings,
                if (source.isRaw) RenderContext(platform.still.extraBlack, ShotDevelop.blackFix(platform.still, "", 0f, merged = false)) else RenderContext.DEFAULT,
            )
        }
        // Not broken off halfway: the decoded photo is native memory that somebody has to close.
        val opened = withContext(NonCancellable) { session.open(uri, kept.render) { it } }
        defaults = opened.defaults
        val base = session.base.value
        recipe = if (kept.baked == null && kept.scene == null && base != null) {
            withContext(Dispatchers.Default) { kept.developed(base, session.iso, defaults, session.measureNoise(), platform) }
                .also { withContext(Dispatchers.IO) { store.putRecipe(key, it) } }
        } else {
            kept
        }
        val shot = withFrameColor(recipe.scene?.let { Edits.decodeFull(it.shot, defaults) } ?: defaults)
        bases = LookBases(shot, defaults, recipe, platform)
        val state = withContext(Dispatchers.IO) { store.edit(key, defaults) } ?: EditState(shot)
        apply(state)
        return state
    }

    /**
     * A shot whose frame takes its colour from the photo: the camera picked it as it saved the photo, so it is picked again here,
     * once, and kept.
     */
    private suspend fun withFrameColor(shot: DevelopParams): DevelopParams {
        val imprint = shot.imprint?.takeIf { it.isUnsettled } ?: return shot
        val done = shot.copy(imprint = settled(imprint, shot))
        recipe.scene?.let { scene ->
            recipe = recipe.copy(scene = scene.copy(shot = Edits.encodeFull(done)))
            withContext(Dispatchers.IO) { store.putRecipe(key, recipe) }
        }
        return done
    }

    /** [imprint] with its automatic colour picked from the photo developed with [p]. */
    suspend fun settled(imprint: Imprint, p: DevelopParams): Imprint {
        val from = session.base.value
        if (!imprint.isUnsettled || from == null) return imprint
        val film = p.film?.let { ShotSaver.loadFilm(app, it) }
        val lut = p.lut?.takeIf { film == null }?.let { ShotSaver.loadLut(app, it) }
        val bitmap = render(session.shaderParams(p.copy(imprint = null, grain = 0f, filmGrain = 0f), defaults, lut, film = film), from, FRAME_COLOR_SIZE)
        val match = (imprint.content as Imprint.Content.Frame).info.matchColor
        return withContext(Dispatchers.Default) {
            val argb = bitmap.takePixels()
            val rgb = FloatArray(argb.size * 3) { i -> ((argb[i / 3] shr (16 - 8 * (i % 3))) and 0xff) / 255f }
            imprint.settled(FrameColorPicker.pick(rgb, bitmap.width, bitmap.height, match)).also { bitmap.recycle() }
        }
    }

    /** What a new frame or stamp can say of this photo: what the camera knew, or else what the file says. */
    suspend fun facts(): ImprintFacts {
        recipe.facts?.let { return it }
        val info = session.shotInfo
        fun known(v: Double?) = v?.takeIf { it.isFinite() && it > 0 }
        return ImprintFacts(
            date = withContext(Dispatchers.IO) { CaptureDate.read(app, uri) },
            exposureTime = known(info?.exposureTime) ?: 0.0,
            fNumber = known(info?.fNumber) ?: 0.0,
            focalLength = known(info?.focalLength35mm) ?: known(info?.focalLength) ?: 0.0,
            iso = known(info?.iso) ?: 0.0,
        )
    }

    private var scene: SeriesMatch.Scene? = null

    /** What the photo looks like as it was shot, to even it out with others; null when it can't be told. */
    private suspend fun scene(): SeriesMatch.Scene? = scene ?: session.base.value?.let { base ->
        withContext(Dispatchers.Default) { SeriesMatch.scene(base, defaults, bases.shot, session.iso.toFloat(), bases.raw) }
    }.also { scene = it }

    /** [parts] of [state]; [face]: whose retouch is taken when faces differ. */
    suspend fun copied(state: EditState, parts: Set<EditPart> = EditPart.ALL, face: Int? = null): CopiedEdits =
        CopiedEdits.of(state, bases, key, parts, MaskFrame(session.lensFor(state.params)), face)
            .copy(scene = scene()?.let { SeriesMatch.Source(it, state.params) })

    /** [copied] on this photo when it is [now]. */
    suspend fun pasted(copied: CopiedEdits, now: EditState): CopiedEdits.Result {
        // A new frame says what is known of this photo, and takes its colour from it: both are looked up before the paste.
        val new = copied.frame?.takeIf { it != now.params.imprint?.kind && it != bases.shot.imprint?.kind }
            ?.let { settings.imprint(it, facts()) }?.let { settled(it, now.params) }
        return copied.pasted(now, bases, { new }) { MaskFrame(session.lensFor(it)) }
    }

    /** What evens this photo out with the one [copied] came from; null for a preset, or another scene. */
    suspend fun matched(copied: CopiedEdits, pasted: DevelopParams): SeriesMatch.Change? {
        val from = copied.scene?.takeIf { copied.source != key } ?: return null
        val light = EditPart.LIGHT in copied.parts
        val color = EditPart.COLOR in copied.parts
        if (!light && !color) return null
        return scene()?.let { SeriesMatch.change(it, from, pasted, light, color) }?.takeIf { !it.isNone }
    }

    /** Makes the session show [state]. */
    fun apply(state: EditState, onError: (String) -> Unit = {}) {
        val p = state.params
        shownLook = state.look
        val (size, strength) = bases.grain(state.look, settings.smallExport)
        session.setGrain(size, strength)
        session.selectFilm(p.film, onError)
        session.selectLut(p.lut?.takeIf { p.film == null }, onError)
        session.setParams(p)
    }

    /** Uniforms for [state] with LUTs of its own, whatever the session shows; the session's grain is left as it was. */
    suspend fun shaderParams(state: EditState): ShaderParams {
        val film = state.params.film?.let { ShotSaver.loadFilm(app, it) }
        val lut = state.params.lut?.takeIf { film == null }?.let { ShotSaver.loadLut(app, it) }
        return shaderParams(state, lut, film)
    }

    fun shaderParams(state: EditState, lut: LutData?, film: FilmData?): ShaderParams {
        val small = settings.smallExport
        bases.grain(state.look, small).let { session.setGrain(it.first, it.second) }
        try {
            return session.shaderParams(state.params, defaults, lut, film = film)
        } finally {
            bases.grain(shownLook, small).let { session.setGrain(it.first, it.second) }
        }
    }

    suspend fun render(params: ShaderParams, from: PreviewImage, size: Int): Bitmap = renderer.render(params, from, size)

    /** The white and black of [state]'s look, for the clipping warning. */
    suspend fun clipLevels(state: EditState): ClipLevels {
        val film = state.params.film?.let { ShotSaver.loadFilm(app, it) }
        val lut = state.params.lut?.takeIf { film == null }?.let { ShotSaver.loadLut(app, it) }
        return ClipLevels.of(state.params, defaults, lut, film, renderer)
    }

    /** Keeps the edited photo at screen size for the gallery. */
    suspend fun keepPreview(state: EditState) {
        apply(state)
        session.retouchNow()
        val preview = session.preview.value ?: return
        if (state.params.skinRetouch > 0f) session.skinMask()
        val params = shaderParams(state)
        val plain = render(params, preview, PREVIEW_SIZE)
        withContext(Dispatchers.IO) {
            val bitmap = params.imprint?.let { withImprint(plain, it, params.isMonochrome) } ?: plain
            val out = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, PREVIEW_QUALITY, out)
            bitmap.recycle()
            store.putPreview(key, out.toByteArray())
        }
    }

    /**
     * Saves [state] as a new photo beside the original, with the size, quality and format of the camera's Settings. The copy's own
     * record says which effects are in its pixels, so that it can be edited in turn without doubling them.
     */
    suspend fun export(state: EditState, onProgress: (Float) -> Unit): Uri {
        apply(state)
        session.retouchNow()
        if (state.params.skinRetouch > 0f) session.skinMask()
        val done = session.exportFile(
            state.params, defaults, uri, copyName(source.displayName),
            ExportSettings(
                format = if (settings.saveHeic && HeicSupport.available) ExportFormat.HEIC else ExportFormat.JPEG,
                jpegQuality = settings.jpegQuality,
                jpegEncoder = JpegEncoder.JPEGLI,
                maxLongSide = settings.maxLongSide,
                downscaleSharpen = CameraSettings.SMALL_SHARPEN,
                hdrGainMap = settings.hdrGainMap,
            ).with(state.params.imprint),
            OutputNaming(folder = Edition.FOLDER, suffix = COPY_SUFFIX),
            onProgress,
        )
        withContext(Dispatchers.IO) {
            val pick = bases.look(state.look)?.let { recipe.pick.copy(look = it) } ?: recipe.pick
            store.putRecipe(PhotoEditStore.key(done.name), CaptureRecipe(pick, baked = bases.baked + BakedEffect.of(state.params), facts = recipe.facts))
            store.setExported(key, done.uri.toString())
        }
        return done.uri
    }

    override fun close() {
        renderer.close()
        session.close()
        if (memory.holdsLock(this)) memory.unlock(this)
    }

    private fun description(): String? = try {
        app.contentResolver.openInputStream(uri)?.use { ExifInterface(it).getAttribute(ExifInterface.TAG_IMAGE_DESCRIPTION) }
    } catch (e: Exception) {
        Log.w(TAG, "no description in ${source.displayName}", e)
        null
    }

    companion object {
        /** One photo is open at a time: a full-size one takes hundreds of MB. */
        private val memory = Mutex()

        private const val TAG = "RawBoyCamera"
        private const val PREVIEW_SIZE = 1600
        private const val PREVIEW_QUALITY = 90
        private const val FRAME_COLOR_SIZE = 128
        private const val COPY_SUFFIX = "edit"
        private val COPY_END = Regex("-$COPY_SUFFIX(-\\d{3})?$", RegexOption.IGNORE_CASE)

        private fun Bitmap.takePixels(): IntArray = IntArray(width * height).also { getPixels(it, 0, width, 0, 0, width, height) }

        /** [bitmap] with the frame or stamp drawn as an export draws it; the old one is let go. */
        private fun withImprint(bitmap: Bitmap, imprint: Imprint, monochrome: Boolean): Bitmap {
            val w = bitmap.width
            val h = bitmap.height
            val argb = bitmap.takePixels()
            val band = ShortArray(argb.size * 3) { i -> (((argb[i / 3] shr (16 - 8 * (i % 3))) and 0xff) * 257).toShort() }
            imprint.draw(band, w, h, 0, h, monochrome)
            fun to8(i: Int) = ((band[i].toInt() and 0xffff) + 128) / 257
            for (i in argb.indices) argb[i] = (0xff shl 24) or (to8(i * 3) shl 16) or (to8(i * 3 + 1) shl 8) or to8(i * 3 + 2)
            bitmap.recycle()
            return Bitmap.createBitmap(argb, w, h, Bitmap.Config.ARGB_8888)
        }

        /** The name a copy starts from: the shot's, without a stacked pair's tag or an earlier copy's ending. */
        fun copyName(displayName: String): String {
            val stem = StackedNames.stemOf(displayName) ?: MediaStoreOutput.baseNameOf(displayName)
            return stem.replace(COPY_END, "") + "." + displayName.substringAfterLast('.', "jpg").lowercase(Locale.ROOT)
        }

        /**
         * The edited [item] as a file to share: the copy it was last saved to if that is still there, else a new one
         * ([onSaved] tells of it).
         */
        suspend fun sharedCopy(app: Context, scope: CoroutineScope, item: GalleryItemGroup, settings: CameraSettings, onSaved: (Uri) -> Unit): Uri {
            val store = PhotoEditStore.get(app)
            val kept = withContext(Dispatchers.IO) {
                store.exported(PhotoEditStore.key(item))?.let(Uri::parse)?.takeIf { u ->
                    runCatching { app.contentResolver.openFileDescriptor(u, "r")?.use { true } }.getOrNull() == true
                }
            }
            if (kept != null) return kept
            return OpenPhoto(app, scope, item, settings).use { photo ->
                photo.export(photo.open()) {}.also(onSaved)
            }
        }
    }
}
