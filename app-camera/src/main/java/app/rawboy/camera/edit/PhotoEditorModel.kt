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
import app.rawboy.develop.ClipLevels
import app.rawboy.develop.CropAspect
import app.rawboy.develop.CropMath
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FaceBox
import app.rawboy.develop.Histogram
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks
import app.rawboy.develop.TonePicture
import app.rawboy.develop.crop
import app.rawboy.develop.withCrop
import app.rawboy.develop.withoutCrop
import app.rawboy.export.PhotoFrame
import app.rawboy.film.FilmData
import app.rawboy.gl.ShaderParams
import app.rawboy.gl.ZoomMath
import app.rawboy.lut.LutData
import app.rawboy.view.EditHistory
import java.io.ByteArrayOutputStream
import kotlin.math.max
import kotlin.math.min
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
    val settings: CameraSettings,
    /** Outlives the screen of one photo: its steps are still there after a look at the next one. */
    private val history: EditHistory<EditState> = EditHistory(),
    private val onExported: (Uri) -> Unit,
) {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val photo = OpenPhoto(app, scope, item, settings) { message = it }
    val session get() = photo.session

    /** null while the photo opens. */
    var state by mutableStateOf<EditState?>(null)
        private set
    var failed by mutableStateOf(false)
        private set

    /** The editor always opens on Adjust, whatever tab was used last. */
    var tab by mutableStateOf(EditTab.ADJUST)
        private set

    /** The next tap on the photo says what is white. */
    var pickingWhite by mutableStateOf(false)

    /** A finger holds a value or a part of the photo: nothing else changes meanwhile. */
    var turning by mutableStateOf(false)
        private set

    /** Adjust shows the row behind More. */
    var onMore by mutableStateOf(false)
        private set

    /** The values picked last in the two rows of Adjust. */
    private var mainDial by mutableStateOf(EditDial.EXPOSURE)
    private var moreDial by mutableStateOf(EditDial.WHITES)
    var showHistogram by mutableStateOf(false)

    val tone = ToneEditor(this)
    val effects = EffectEditor(this)
    val layers = LayerEditor(this)
    val retouch = RetouchEditor(this)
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
        // Photos passed quickly aren't opened at all.
        delay(OPEN_DELAY_MS)
        try {
            val opened = photo.open()
            saved = opened
            state = opened
            canUndo = history.canUndo
            canRedo = history.canRedo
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
        if (state == null) return
        turnedFrom = state
        turning = true
    }

    /** A step of the turn that is going on, for values that aren't a dial's. */
    fun turnParams(p: DevelopParams) {
        state?.let { turn(it.copy(params = p)) }
    }

    /** A change made at once: a step of its own. */
    fun changeParams(p: DevelopParams) = params { p }

    /** The turn leaves nothing behind. */
    fun abandonTurn() {
        val from = turnedFrom
        if (from != null && state != from) {
            history.drop()
            show(from)
        }
        endTurn()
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
        turning = false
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

    // ---- Tabs ----

    fun pick(to: EditTab) {
        if (turning || layers.movingAll) return
        // A local edit is in Adjust alone: the other tabs are for the whole photo.
        if (to != EditTab.ADJUST && !layers.onPhoto) layers.leave()
        layers.open(null)
        // Back to the tab's first row: also with a tap on the tab it is in.
        layers.showMask(false)
        tone.show(LightSection.BASIC)
        effects.show(LookPage.LOOKS)
        showMain()
        if (to == tab) return
        tab = to
        if (to == EditTab.CROP) session.exitZoom()
        tone.opened()
        if (to == EditTab.RETOUCH) retouch.opened() else retouch.closed()
    }

    /** The dials of the row that Adjust shows. */
    val row: List<EditDial>
        get() = when {
            pickingWhite -> EditDial.white(bases.raw)
            onMore -> EditDial.REST
            else -> EditDial.main(bases.raw, home)
        }

    /** The one on the ruler. Another row, or a look without colour, may not have the one that was picked. */
    val dial: EditDial get() = (if (onMore || pickingWhite) moreDial else mainDial).on(bases.raw, home).let { d -> row.let { if (d in it) d else it[0] } }

    fun pick(d: EditDial) {
        if (turning) return
        if (onMore || pickingWhite) moreDial = d else mainDial = d
    }

    fun showMain() {
        if (turning) return
        onMore = false
        pickingWhite = false
    }

    /** The rest of Adjust in the row's place, with the first value that was changed. */
    fun showMore() {
        val s = state ?: return
        if (turning) return
        moreDial = EditDial.REST.firstOrNull { !it.isHome(s.params, home) } ?: EditDial.WHITES
        onMore = true
    }

    /** Something behind More was changed. */
    val moreEdited: Boolean get() = state?.params?.let { p -> EditDial.REST.any { !it.isHome(p, home) } || p.tone != shot.tone } ?: false

    // ---- The place of the photo on the screen ----

    private var viewWidth = 0
    private var viewHeight = 0

    fun setView(width: Int, height: Int) {
        viewWidth = width
        viewHeight = height
        session.setViewSize(width, height)
    }

    /** Where the photo lies in the view now; null before it has one. */
    fun place(): MaskPlace? = state?.let { MaskPlace.of(session.lensFor(it.params), viewWidth, viewHeight, session.zoomCenter.value, session.zoomScale.value) }

    /** Looks closely at a part of the photo, given in fractions of the image. */
    fun zoomTo(box: FaceBox) {
        val p = state?.params ?: return
        if (tab == EditTab.CROP || viewWidth <= 0) return
        val lens = session.lensFor(p)
        val at = lens.output(box.midX * lens.width, box.midY * lens.height)
        val fit = ZoomMath.fitScale(viewWidth, viewHeight, lens.outputWidth, lens.outputHeight, 0)
        val side = max(box.width * lens.width, box.height * lens.height) * 1.7
        val scale = (min(viewWidth, viewHeight) / max(side, 1.0)).toFloat()
        // A large face fills the screen as it is: a little closer all the same. A small one isn't blown up into squares.
        session.zoomTo(at[0].toFloat(), at[1].toFloat(), max(min(scale, 2f), fit * 1.25f))
    }

    /** A tap on the photo that nothing on it took, in pixels of the view; [unit]: pixels of a dp. */
    fun tapped(x: Float, y: Float, unit: Double) {
        val at = Vec(x.toDouble(), y.toDouble())
        val place = place() ?: return
        when {
            pickingWhite -> pickWhite(x, y)
            tone.active -> if (tone.picking && place.holds(at)) place.output(at).let { tone.pickTone(it.x.toFloat(), it.y.toFloat()) }
            tab == EditTab.RETOUCH -> retouch.tapped(at, unit)
            else -> maskPins(this, place, unit).minByOrNull { (it.second - at).length }?.takeIf { (it.second - at).length < 24 * unit }?.let { layers.edit(it.first.id) }
        }
    }

    /** Another photo can take this one's place: nothing is held, and no copy is being made. */
    val canLeave: Boolean get() = !turning && exporting == null && !layers.movingAll

    /** A finger drawn across the photo goes to the next one, not somewhere on this one. */
    val swipes: Boolean
        get() = canLeave && !pickingWhite && !tone.active && !layers.busy && tab != EditTab.CROP && !retouch.healing && session.zoomCenter.value == null

    /** The way back out of what is open; false when there is nothing to go back from. */
    fun back(): Boolean {
        when {
            turning -> Unit
            pickingWhite -> pickingWhite = false
            layers.panel != null -> layers.open(null)
            layers.movingAll -> layers.doneMoving()
            tone.active -> tone.show(LightSection.BASIC)
            layers.brushing -> layers.brush(false)
            !layers.onPhoto -> layers.leave()
            tab == EditTab.ADJUST && onMore -> showMain()
            tab == EditTab.LOOK && effects.page != LookPage.LOOKS -> effects.show(if (effects.page == LookPage.EFFECTS) LookPage.LOOKS else LookPage.EFFECTS)
            else -> return false
        }
        return true
    }

    /** Blown light red and crushed shadows blue on the photo: a tap on the histogram. */
    var clipping by mutableStateOf(false)
        private set

    /** The white and black of the photo's look, which they are lost against. */
    var clipLevels by mutableStateOf(ClipLevels.FILE)
        private set

    fun toggleClipping() {
        clipping = !clipping
    }

    // ---- Copy, paste and presets ----

    /** A paste while nothing else was changed after it: it can be done again with other parts, and evened out or not. */
    data class Paste(val edits: CopiedEdits, val before: EditState, val plain: EditState, val change: SeriesMatch.Change?) {
        val matched: EditState get() = change?.let { plain.copy(params = it.applied(plain.params)) } ?: plain
    }

    private var lastPaste by mutableStateOf<Paste?>(null)

    /** The paste whose card lies on the photo. */
    val paste: Paste? get() = lastPaste?.takeIf { state == it.plain || state == it.matched }

    /** What Copy took; every photo's editor and the gallery have the same. */
    fun copy() {
        val s = state ?: return
        scope.launch {
            EditClipboard.edits = photo.copied(s, face = retouch.face).taking(EditPart.USUAL)
            message = tr("Edits copied")
        }
    }

    /** One layer, to be added to those of another photo. */
    fun copy(layer: MaskLayer) {
        val p = state?.params ?: return
        EditClipboard.edits = CopiedEdits.of(layer, MaskFrame(session.lensFor(p)), photo.key)
        message = tr("Local edit copied")
    }

    /** Paste lies ready on a photo the edits weren't copied from, until the photo is changed by hand and while they would change it. */
    fun offersPaste(now: EditState): Boolean {
        val copied = EditClipboard.edits ?: return false
        if (history.canUndo || copied.source == photo.key) return false
        return copied.pasted(now, bases) { MaskFrame(session.lensFor(it)) }.state != now
    }

    fun paste() {
        val s = state ?: return
        EditClipboard.edits?.let { paste(it, s) }
    }

    /** Another choice of parts: over the photo as it was before the paste. */
    fun paste(parts: Set<EditPart>) {
        val last = lastPaste ?: return
        val edits = last.edits.taking(parts)
        // The next photos of the series get the same.
        if (EditClipboard.edits?.source == edits.source && EditClipboard.edits?.held == edits.held) EditClipboard.edits = edits
        paste(edits, last.before)
    }

    fun put(preset: EditPreset) {
        val s = state ?: return
        paste(preset.edits, s, preset = true)
    }

    private fun paste(copied: CopiedEdits, over: EditState, preset: Boolean = false) {
        if (turning || exporting != null) return
        scope.launch {
            val result = photo.pasted(copied, over)
            if (result.layersFull) {
                message = tr("A photo can have %s local edits", Masks.MAX_LAYERS)
                return@launch
            }
            val done = Paste(copied, over, result.state, photo.matched(copied, result.state.params))
            val to = if (EditClipboard.match(app)) done.matched else done.plain
            if (to == state) {
                message = tr(if (result.whiteSkipped) "The white balance of a JPEG stays as the camera set it" else "The photo already has these edits")
                return@launch
            }
            change(to)
            followCrop(to.params)
            if (!preset) {
                lastPaste = done
                layers.wasPasted(copied.layers?.layers?.size ?: 0)
            }
            if (result.whiteSkipped) {
                message = tr(if (preset) "Applied without the white balance: a JPEG keeps its own" else "Pasted without the white balance: a JPEG keeps its own")
            }
        }
    }

    /** Evens the pasted photo out with the one the edits came from, or not; the choice stays for the next time. */
    fun match(on: Boolean) {
        val p = paste ?: return
        EditClipboard.setMatch(app, on)
        change(if (on) p.matched else p.plain)
    }

    fun closePaste() {
        lastPaste = null
        layers.closeCard()
    }

    val presets = EditPresetStore.get(app)

    fun savePreset(name: String, parts: Set<EditPart>) {
        val s = state ?: return
        scope.launch {
            val picture = render(s, PRESET_SIZE)?.let { b ->
                val side = min(b.width, b.height)
                val square = Bitmap.createBitmap(b, (b.width - side) / 2, (b.height - side) / 2, side, side)
                ByteArrayOutputStream().also { square.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
            }
            val ok = withContext(Dispatchers.IO) { presets.save(EditPreset(name = name, edits = CopiedEdits.forPreset(s, bases, parts)), picture) }
            message = tr(if (ok) "Preset saved" else "Couldn't save the preset. Free up some space on the phone.")
        }
    }

    fun rename(preset: EditPreset, name: String) {
        scope.launch(Dispatchers.IO) { presets.save(preset.copy(name = name)) }
    }

    fun delete(preset: EditPreset) {
        scope.launch(Dispatchers.IO) { presets.remove(preset) }
        message = tr("Preset deleted")
    }

    /** The preset the photo has now; the first of them if two are the same. */
    fun presetOn(all: List<EditPreset>): String? {
        val s = state ?: return null
        if (s == EditState(shot)) return null
        return all.firstOrNull { it.edits.pasted(s, bases) { p -> MaskFrame(session.lensFor(p)) }.state == s }?.id
    }

    // ---- What the parts of the editor ask for ----

    /** [p] at the size of a thumbnail, for its tones; null when it can't be made. */
    suspend fun small(p: DevelopParams): TonePicture? {
        val s = state ?: return null
        val from = session.base.value ?: return null
        return photo.render(photo.shaderParams(EditState(p, s.look)), from, HISTOGRAM_SIZE).let {
            TonePicture(it.width, it.height, pixelsOf(it))
        }
    }

    private suspend fun render(s: EditState, size: Int): Bitmap? = session.base.value?.let { photo.render(photo.shaderParams(s), it, size) }

    private fun pixelsOf(b: Bitmap): IntArray = IntArray(b.width * b.height).also {
        b.getPixels(it, 0, b.width, 0, 0, b.width, b.height)
        b.recycle()
    }

    /** The photo as it was shot, uncut and unturned: a place in it is that place of the decoded picture. */
    suspend fun whole(size: Int = WHOLE_SIZE): Bitmap? {
        val from = (if (size > HISTOGRAM_SIZE) session.preview.value else session.base.value) ?: return null
        return photo.render(photo.shaderParams(EditState(shot.withGeometry(DevelopParams()).copy(imprint = null, filmLeaks = emptyList()))), from, size)
    }

    private var tintPixels: Triple<Int, Int, IntArray>? = null

    /** The mean colour of the shot under [layer]'s mask, 0..1; null where the mask covers nothing. */
    suspend fun colourUnder(layer: MaskLayer): DoubleArray? {
        val (w, h, argb) = tintPixels ?: whole(TINT_SIZE)?.let { b ->
            val size = b.width to b.height
            Triple(size.first, size.second, pixelsOf(b)).also { tintPixels = it }
        } ?: return null
        val lens = session.lensFor(shot)
        val math = MaskMath(lens.width.toDouble(), lens.height.toDouble())
        val sum = DoubleArray(4)
        for (y in 0 until h) for (x in 0 until w) {
            val k = math.weight(layer, Vec((x + 0.5) / w * math.width, (y + 0.5) / h * math.height))
            if (k <= 0) continue
            val c = argb[y * w + x]
            for (i in 0..2) sum[i] += k * ((c shr (16 - 8 * i)) and 0xff) / 255.0
            sum[3] += k
        }
        return if (sum[3] > 0) DoubleArray(3) { sum[it] / sum[3] } else null
    }

    fun withAnotherLeak(p: DevelopParams): DevelopParams = session.lensFor(p).let { p.anotherLeak(it.width, it.height, settings.shortSideSprockets) }

    /** The frame that the photo gets when one is switched on. */
    val usualFrame: PhotoFrame
        get() = listOf(settings.photoFrame, settings.lastPhotoFrame).firstOrNull { it == PhotoFrame.PENTAX_645 || it == PhotoFrame.CONTAX_645 } ?: PhotoFrame.PENTAX_645

    private var imprintJob: Job? = null

    /** Puts a new frame or stamp on the photo, once it is known what it says. */
    fun makeImprint(kind: PhotoFrame) {
        imprintJob?.cancel()
        imprintJob = scope.launch {
            val new = settings.imprint(kind, photo.facts())
            if (new == null) {
                message = tr("The date of this photo isn't known")
                return@launch
            }
            val p = state?.params ?: return@launch
            val done = photo.settled(new, p)
            if (!turning) params { it.copy(imprint = done) }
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
            EditTab.LOOK -> s.look != null || PhotoEffect.entries.any(effects::isChanged)
            EditTab.ADJUST -> EditDial.main(bases.raw, base).any { !it.isHome(s.params, base) } || moreEdited || s.params.masks != shot.masks
            EditTab.RETOUCH -> RetouchSection.entries.any(retouch::isEdited)
            EditTab.CROP -> !s.params.sameGeometry(shot)
        }
    }

    // ---- Pictures ----

    /** [mask]: the layer whose mask is tinted, blue where red wouldn't show. */
    fun shaderParams(p: DevelopParams, lut: LutData?, film: FilmData?, mask: String? = null, blue: Boolean = false): ShaderParams =
        session.shaderParams(p, defaults, lut, maskView = mask, maskBlue = blue, film = film)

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
            val pixels = pixelsOf(photo.render(params, from, HISTOGRAM_SIZE))
            histogram = withContext(Dispatchers.Default) { Histogram.fromArgb(pixels) }
            state?.let { clipLevels = photo.clipLevels(it) }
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
                opening.cancel()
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
        const val OPEN_DELAY_MS = 120L
        const val CARD_SIZE = 192
        const val PRESET_SIZE = 256
        const val HISTOGRAM_SIZE = 256
        const val WHOLE_SIZE = 1600
        const val TINT_SIZE = 96
    }
}
