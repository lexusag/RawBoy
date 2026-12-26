package app.rawboy.camera.edit

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.util.Log
import androidx.exifinterface.media.ExifInterface
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.Edition
import app.rawboy.camera.ShotDevelop
import app.rawboy.camera.ShotSaver
import app.rawboy.camera.StackedNames
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.platform.ActivePlatform
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits
import app.rawboy.export.ExportFormat
import app.rawboy.export.ExportSettings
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
        val shot = recipe.scene?.let { Edits.decodeFull(it.shot, defaults) } ?: defaults
        bases = LookBases(shot, defaults, recipe, platform)
        val state = withContext(Dispatchers.IO) { store.edit(key, defaults) } ?: EditState(shot)
        apply(state)
        return state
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

    /** Keeps the edited photo at screen size for the gallery. */
    suspend fun keepPreview(state: EditState) {
        val preview = session.preview.value ?: return
        if (state.params.skinRetouch > 0f) session.skinMask()
        val bitmap = render(shaderParams(state), preview, PREVIEW_SIZE)
        withContext(Dispatchers.IO) {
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
            ),
            OutputNaming(folder = Edition.FOLDER, suffix = COPY_SUFFIX),
            onProgress,
        )
        withContext(Dispatchers.IO) {
            val pick = bases.look(state.look)?.let { recipe.pick.copy(look = it) } ?: recipe.pick
            store.putRecipe(PhotoEditStore.key(done.name), CaptureRecipe(pick, baked = bases.baked + BakedEffect.of(state.params)))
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
        private const val COPY_SUFFIX = "edit"
        private val COPY_END = Regex("-$COPY_SUFFIX(-\\d{3})?$", RegexOption.IGNORE_CASE)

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
