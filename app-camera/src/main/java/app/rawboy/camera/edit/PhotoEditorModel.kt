package app.rawboy.camera.edit

import android.content.Context
import android.graphics.Bitmap
import android.net.Uri
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.auto.looks.LookApplier
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.ShotSaver
import app.rawboy.camera.gallery.GalleryItemGroup
import app.rawboy.camera.i18n.tr
import app.rawboy.color.WhitePicker
import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Histogram
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import app.rawboy.develop.withoutCrop
import app.rawboy.film.FilmData
import app.rawboy.gl.ShaderParams
import app.rawboy.lut.LutData
import app.rawboy.view.EditHistory
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The gallery's photo editor behind its screen: what the photo looks like now, undo, saving as you go, and the copy it is
 * exported to. The scope is its own, so what is left to save is saved after the screen is gone. Main thread.
 */
internal class PhotoEditorModel(
    private val app: Context,
    val item: GalleryItemGroup,
    settings: CameraSettings,
    private val onExported: (Uri) -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val photo = OpenPhoto(app, scope, item, settings) { message = it }
    val session get() = photo.session

    /** null while the photo opens. */
    var state by mutableStateOf<EditState?>(null)
        private set
    var failed by mutableStateOf(false)
        private set
    var message by mutableStateOf<String?>(null)
    var canUndo by mutableStateOf(false)
        private set
    var canRedo by mutableStateOf(false)
        private set

    /** 0..1 while a copy is made. */
    var exporting by mutableStateOf<Float?>(null)
        private set
    var aspect by mutableStateOf(CropAspect.FREE)
        private set
    private var portrait: Boolean? = null

    /** The film strip's pictures by card id. */
    val cards = mutableStateMapOf<String, Bitmap>()
    var histogram by mutableStateOf<Histogram?>(null)
        private set

    val bases get() = photo.bases
    val defaults get() = photo.defaults
    val shot: DevelopParams get() = photo.bases.shot

    /** The photo with its look and nothing turned by hand: where the dials stand at 0. */
    val home: DevelopParams get() = bases.base(state?.look)

    private var shotLut: LutData? = null
    private var shotFilm: FilmData? = null
    private val history = EditHistory<EditState>()

    /** How far the saturation was turned before a black and white look hid it. */
    private var hiddenSaturation = 0f
    private var saved: EditState? = null
    private val saveLock = Mutex()
    private var saveJob: Job? = null
    private val cardLock = Mutex()
    private var exportJob: Job? = null
    private var closing = false

    private val opening = scope.launch { open() }

    private suspend fun open() {
        try {
            val opened = photo.open()
            saved = opened
            state = opened
            shotFilm = shot.film?.let { ShotSaver.loadFilm(app, it) }
            shotLut = shot.lut?.takeIf { shot.film == null }?.let { ShotSaver.loadLut(app, it) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            // Native decoders and big allocations fail with Errors too.
            Log.w(TAG, "could not open ${item.primary.displayName} for editing", e)
            failed = true
        }
    }

    // ---- Changes ----

    private fun show(to: EditState) {
        state = to
        photo.apply(to) { message = it }
        canUndo = history.canUndo
        canRedo = history.canRedo
        saveSoon()
    }

    /** [force]: a step of its own; else quick changes in a row are one. */
    fun change(to: EditState, force: Boolean = true) {
        val from = state ?: return
        if (to == from || exporting != null) return
        history.record(from, force)
        show(to)
    }

    private fun params(force: Boolean = true, edit: (DevelopParams) -> DevelopParams) {
        val s = state ?: return
        change(s.copy(params = edit(s.params)), force)
    }

    /** What the photo was when a finger came down on a ruler: the whole turn is one step back. */
    private var turnedFrom: EditState? = null

    fun startTurn() {
        turnedFrom = state
    }

    private fun turn(to: EditState) {
        val from = state ?: return
        if (to == from || exporting != null) return
        val start = turnedFrom
        if (start == null || start == from) history.record(start ?: from, force = true)
        show(to)
    }

    fun endTurn() {
        turnedFrom = null
    }

    fun set(dial: EditDial, value: Float, stepped: Boolean) {
        val s = state ?: return
        turn(s.copy(params = dial.set(value, s.params, home, stepped)))
    }

    fun set(dial: CropDial, value: Float, stepped: Boolean) {
        val s = state ?: return
        turn(s.copy(params = dial.set(value, s.params, stepped)))
    }

    /** The strength of the look: from where the turn began, so that nothing is lost at a limit on the way. */
    fun setStrength(value: Float) {
        val s = turnedFrom ?: state ?: return
        val look = bases.look(s.look) ?: return
        turn(bases.carry(s, bases.text(look.copy(strength = StrengthScale.snapped(value))), hiddenSaturation))
    }

    fun reset(dial: EditDial) = params { dial.set(dial.home(home), it, home) }

    fun reset(dial: CropDial) = params { dial.set(dial.value(shot), it) }

    fun resetStrength() {
        val s = state ?: return
        val look = bases.look(s.look) ?: return
        val own = bases.shotLook?.takeIf { it.same(look) }?.strength ?: LookApplier.DEFAULT_STRENGTH
        change(bases.carry(s, bases.text(look.copy(strength = own)), hiddenSaturation))
    }

    fun pick(card: LookCard) {
        val s = state ?: return
        val to = bases.text(card.pick)
        if (to == s.look) return
        val old = bases.base(s.look)
        if (!LookBase.isGrey(old)) hiddenSaturation = s.params.saturation - old.saturation
        change(bases.carry(s, to, hiddenSaturation))
    }

    /** Whether [card] is the photo's look now; a photo with its own look has the first card. */
    fun isPicked(card: LookCard): Boolean {
        val now = LookPick.parse(state?.look) ?: return card.pick == null
        return now.same(card.pick)
    }

    fun auto() {
        val s = state ?: return
        val to = bases.auto(s)
        when (to) {
            null -> message = tr("AUTO works with RAW photos")
            s -> message = tr("Light and color are already automatic")
            else -> change(to)
        }
    }

    fun pickWhite(x: Float, y: Float) {
        if (state == null || exporting != null) return
        scope.launch {
            val pick = try {
                session.pickWhite(x, y, 0, defaults)
            } catch (_: IllegalStateException) {
                null
            } ?: return@launch
            when (pick) {
                is WhitePicker.Pick.White -> params { it.copy(temperature = pick.kelvin, tint = pick.tint) }
                WhitePicker.Pick.Clipped -> message = tr("That spot is blown out: tap a grey that isn't")
                WhitePicker.Pick.NotNeutral -> message = tr("No white balance makes that spot grey")
            }
        }
    }

    // ---- Crop ----

    /** The photo's shape before the crop. */
    private fun frame(p: DevelopParams): Pair<Int, Int> = session.lensFor(p.withoutCrop()).let { it.frameWidth to it.frameHeight }

    fun isPortrait(p: DevelopParams): Boolean = portrait ?: frame(p).let { (w, h) -> h > w }

    fun ratio(p: DevelopParams): Double? = frame(p).let { (w, h) -> aspect.ratio(w, h, isPortrait(p)) }

    fun setCrop(r: CropRect) = params(force = false) { it.withCrop(r) }

    /** The chosen shape again turns it from lying to standing. */
    fun pickAspect(a: CropAspect) {
        val p = state?.params ?: return
        portrait = if (a == aspect && a != CropAspect.SQUARE && a != CropAspect.FREE) !isPortrait(p) else isPortrait(p)
        aspect = a
        val (w, h) = frame(p)
        val ratio = a.ratio(w, h, isPortrait(p)) ?: return
        params { it.withCrop(CropMath.withAspect(it.crop, ratio, w, h)) }
    }

    fun rotate() {
        if (exporting != null) return
        portrait = portrait?.not()
        params { it.turned(1) }
    }

    fun flip() = params { CropMath.flip(it, vertical = false) }

    /** After a change by other means than the frame itself: it is held to its shape only if it still has it. */
    private fun followCrop(p: DevelopParams) {
        val (w, h) = frame(p)
        val standing = CropDial.standing(p.crop, aspect, w, h)
        if (standing != null) {
            portrait = standing
        } else {
            aspect = CropAspect.FREE
            portrait = null
        }
    }

    // ---- Steps ----

    fun undo() = step { history.undo(it) }

    fun redo() = step { history.redo(it) }

    private fun step(to: (EditState) -> EditState?) {
        if (exporting != null) return
        val next = to(state ?: return) ?: return
        show(next)
        followCrop(next.params)
    }

    val isEdited: Boolean get() = state?.let { it != EditState(shot) } ?: false

    fun revert() {
        change(EditState(shot))
        state?.let { followCrop(it.params) }
    }

    /** Whether a tab changes the photo; its name has a dot then. */
    fun isEdited(tab: EditTab): Boolean {
        val s = state ?: return false
        val base = home
        return when (tab) {
            EditTab.LOOK -> s.look != null || EditDial.effects(base).any { !it.isHome(s.params, base) }
            EditTab.ADJUST -> (EditDial.main(bases.raw, base) + EditDial.REST).any { !it.isHome(s.params, base) }
            EditTab.CROP -> !s.params.sameGeometry(shot)
        }
    }

    // ---- Pictures ----

    fun shaderParams(p: DevelopParams, lut: LutData?, film: FilmData?): ShaderParams = session.shaderParams(p, defaults, lut, film = film)

    /** The photo as it was shot, in the frame it has now. */
    fun shotParams(frame: DevelopParams): ShaderParams =
        photo.shaderParams(EditState(shot.withGeometry(frame)), shotLut, shotFilm)

    /** Makes [card]'s picture once. */
    suspend fun loadCard(card: LookCard) = cardLock.withLock {
        if (closing || card.id in cards) return@withLock
        val from = session.base.value ?: return@withLock
        val look = bases.text(card.pick)
        try {
            cards[card.id] = photo.render(photo.shaderParams(EditState(bases.base(look).withGeometry(shot), look)), from, CARD_SIZE)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "no picture for ${card.id}", e)
        }
    }

    suspend fun loadHistogram(params: ShaderParams) {
        val from = session.base.value ?: return
        try {
            val bitmap = photo.render(params, from, HISTOGRAM_SIZE)
            val pixels = IntArray(bitmap.width * bitmap.height)
            bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
            bitmap.recycle()
            histogram = withContext(Dispatchers.Default) { Histogram.fromArgb(pixels) }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            Log.w(TAG, "histogram failed", e)
        }
    }

    // ---- Saving ----

    private fun saveSoon() {
        saveJob?.cancel()
        saveJob = scope.launch {
            delay(SAVE_DELAY_MS)
            save()
        }
    }

    private suspend fun save() = saveLock.withLock {
        val now = state ?: return@withLock
        if (now == saved) return@withLock
        // Not cancelled halfway by the next change: what is on disk and what is remembered stay the same.
        val ok = withContext(NonCancellable + Dispatchers.IO) { photo.store.putEdit(photo.key, now, shot) }
        if (ok) saved = now else message = tr("Could not save the edit")
    }

    /** The gallery's picture of the edit, unless it has it already. */
    private suspend fun keepPreview() {
        val now = state ?: return
        if (now != EditState(shot) && withContext(Dispatchers.IO) { photo.store.previewFile(photo.key) } == null) photo.keepPreview(now)
    }

    /** The app goes to the background, from where it may not come back. */
    fun saveNow() {
        if (closing || exporting != null) return
        scope.launch {
            try {
                save()
                keepPreview()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                Log.w(TAG, "no preview of the edit", e)
            }
        }
    }

    fun export() {
        val s = state ?: return
        if (exporting != null) return
        exporting = 0f
        exportJob = scope.launch {
            try {
                save()
                val uri = photo.export(s) { f -> scope.launch { if (exporting != null) exporting = f } }
                onExported(uri)
                message = tr("Saved as a new photo")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.w(TAG, "export of an edit failed", e)
                message = tr("Export failed: %s", e.message ?: e.javaClass.simpleName)
            } finally {
                exporting = null
            }
        }
    }

    /** The screen is gone: saves what is left and the gallery's picture of the edit, then lets the photo go. */
    fun close() {
        if (closing) return
        closing = true
        scope.launch {
            try {
                // A decode can't be broken off, and its photo has to be let go.
                opening.join()
                exportJob?.join()
                saveJob?.cancel()
                save()
                keepPreview()
            } catch (e: Throwable) {
                Log.w(TAG, "no preview of the edit", e)
            } finally {
                photo.close()
                scope.cancel()
            }
        }
    }

    private companion object {
        const val TAG = "RawBoyCamera"
        const val SAVE_DELAY_MS = 300L
        const val CARD_SIZE = 192
        const val HISTOGRAM_SIZE = 256
    }
}
