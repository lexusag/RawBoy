package app.rawboy.camera.edit

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.camera.i18n.tr
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.LayerAdjust
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks
import kotlin.math.hypot
import kotlin.math.max
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The local edits: what is being edited (the whole photo or a part of it), a mask under the fingers, the brush, the panels, and
 * moving all the masks at once. The layers themselves are the photo's params, which stay with [PhotoEditorModel]; the newest is
 * last. Places are in pixels of the view. Main thread. Port of iOS `LayerEditor.swift`.
 */
internal class LayerEditor(private val model: PhotoEditorModel) {
    /** What has risen over the controls. */
    enum class Panel { LIST, ADD, PRESETS }

    /** The part whose values are changed; null: the whole photo. Undo may take it away and bring it back. */
    private var target by mutableStateOf<String?>(null)
    var panel by mutableStateOf<Panel?>(null)
        private set

    /** The part's mask is open, not its values. */
    var maskPart by mutableStateOf(false)
        private set

    /** The mask of a part just picked shows for a moment: a painted one has no handles to be seen by. */
    private var flashing by mutableStateOf(false)
    private var flash: Job? = null

    /** The mask is tinted blue: on something red or orange, red wouldn't show. */
    var tintsBlue by mutableStateOf(false)
        private set

    /** A radial, a gradient or the whole photo is being painted on. */
    var brushing by mutableStateOf(false)
        private set
    var tip by mutableStateOf(BrushTip())
        private set
    private var maskDial by mutableStateOf(MaskDial.FEATHER)
    private var layerDial by mutableStateOf(LayerDial.EXPOSURE)
    var movingAll by mutableStateOf(false)
        private set

    /** How many layers a paste just brought: the card that offers to move them. */
    var pasted by mutableStateOf<Int?>(null)
        private set

    /** Pasted with something painted, and not looked at yet: paint rarely fits another photo. */
    var unchecked by mutableStateOf<Set<String>>(emptySet())
        private set

    /** What a finger holds; the canvas shows it alone. */
    var held by mutableStateOf<MaskGrip?>(null)
        private set

    /** Where the brush shows. */
    var brushAt by mutableStateOf<Vec?>(null)
        private set
    var findingFace by mutableStateOf(false)
        private set

    /** The masks as they were when Move all began. */
    private var before: List<MaskLayer> = emptyList()

    val layers: List<MaskLayer> get() = model.state?.params?.masks.orEmpty()
    val layer: MaskLayer? get() = target?.let { id -> layers.firstOrNull { it.id == id } }
    val onPhoto: Boolean get() = layer == null
    private val isFull: Boolean get() = layers.size >= Masks.MAX_LAYERS
    private val adjusting: Boolean get() = model.tab == EditTab.ADJUST

    /** The part is in hand, whichever side of the switch is open: its handles are on the photo. */
    val hasHandles: Boolean get() = layer != null && adjusting && !model.tone.active && panel == null && !paints

    /** The other parts are marked on the photo: in the list, and while one of them is in hand. */
    val showsPins: Boolean
        get() = adjusting && !movingAll && !paints && held == null && !model.turning &&
            (panel == Panel.LIST || layer != null && panel == null && !model.tone.active)

    /** The mask's values are open. */
    val onMask: Boolean get() = layer != null && maskPart && adjusting && panel == null
    val paints: Boolean get() = onMask && (brushing || layer?.let { LayerKind.of(it) } == LayerKind.BRUSH)

    /** Fingers on the photo belong to the masks. */
    val takesFingers: Boolean get() = (hasHandles || paints || movingAll) && model.state != null

    /** A layer, the panel or all the masks have the editor: nothing is offered for the photo as a whole. */
    val busy: Boolean get() = !onPhoto || panel != null || movingAll

    /** The layer whose mask is tinted on the photo: while a finger is on it, and for a moment when it was picked. */
    val shownMask: String?
        get() {
            val l = layer ?: return null
            if (movingAll || !adjusting) return null
            // Paint that changes nothing yet would be invisible.
            return l.id.takeIf { flashing || held != null || (paints && l.adjust.isZero) }
        }

    private fun showForAMoment() {
        flash?.cancel()
        flash = model.scope.launch {
            findTint()
            flashing = true
            delay(FLASH_MS)
            flashing = false
        }
    }

    private fun stopFlash() {
        flash?.cancel()
        flashing = false
    }

    /** By what is under the mask now. */
    private suspend fun findTint() {
        val mean = model.colourUnder(layer ?: return) ?: return
        tintsBlue = MaskTint.isWarm(mean[0], mean[1], mean[2])
    }

    // ---- Choosing ----

    fun tapButton() {
        if (model.state == null || model.turning) return
        if (movingAll) doneMoving()
        // With nothing to choose from yet it asks at once what to change.
        open(if (panel == null || panel == Panel.PRESETS) (if (layers.isEmpty()) Panel.ADD else Panel.LIST) else null)
    }

    fun open(p: Panel?) {
        panel = p
    }

    /** The values of a part, or its mask. */
    fun edit(id: String, mask: Boolean = false) {
        if (!turnTo(id)) return
        unchecked = unchecked - id
        showForAMoment()
        maskPart = mask
        layer?.let { if (maskDial !in maskDials) maskDial = MaskDial.of(it, false)[0] }
    }

    /** Back to the whole photo. */
    fun leave() {
        turnTo(null)
    }

    private fun turnTo(to: String?): Boolean {
        if (model.turning) return false
        if (to != null) model.pick(EditTab.ADJUST)
        if (to != target) model.tone.show(LightSection.BASIC)
        if (to != null) model.pickingWhite = false
        target = to
        pasted = null
        brushing = false
        maskPart = false
        stopFlash()
        panel = null
        model.tone.turned()
        return true
    }

    /** The user's presets, which belong to the whole photo. */
    fun openPresets() {
        if (model.state == null || !turnTo(null)) return
        if (model.tab == EditTab.ADJUST) model.tone.show(LightSection.BASIC) else model.pick(EditTab.LOOK)
        panel = Panel.PRESETS
    }

    /** Into the mask of the layer, or back to its values. */
    fun showMask(on: Boolean) {
        if (model.turning || on == maskPart) return
        maskPart = on
        brushing = false
        if (on) layer?.let { maskDial = MaskDial.of(it, false)[0] }
        model.tone.turned()
    }

    fun brush(on: Boolean) {
        brushing = on
        tip = tip.copy(erase = false)
        layer?.let { maskDial = MaskDial.of(it, on)[0] }
    }

    fun erase(on: Boolean) {
        tip = tip.copy(erase = on)
    }

    fun toggleAuto() {
        tip = tip.copy(auto = !tip.auto)
    }

    // ---- Layers ----

    private fun change(edit: (List<MaskLayer>) -> List<MaskLayer>) {
        val p = model.state?.params ?: return
        model.changeParams(p.copy(masks = edit(p.masks)))
    }

    private fun change(id: String, edit: (MaskLayer) -> MaskLayer) = change { all -> all.map { if (it.id == id) edit(it) else it } }

    /** "Spot", then "Spot 2": two of one kind are told apart. */
    private fun name(wanted: String): String = LayerNames.free(wanted, layers.map { it.name })

    fun add(way: LayerWay) {
        val place = model.place() ?: return
        if (isFull) sayFull() else add(place.new(way, name(tr(way.label))))
    }

    private fun add(new: MaskLayer) {
        change { it + new }
        // There is nothing to change of a brush's part before it is painted.
        edit(new.id, mask = LayerKind.of(new) == LayerKind.BRUSH)
    }

    /** A soft circle around the face the photo has, the largest if there are more. */
    fun addFace() {
        if (model.state == null || findingFace) return
        if (isFull) return sayFull()
        findingFace = true
        model.scope.launch {
            val found = try {
                model.retouch.largestFace()
            } finally {
                findingFace = false
            }
            if (panel != Panel.ADD) return@launch
            val math = math
            if (found == null || math == null) {
                model.message = tr("No faces found")
            } else {
                add(math.around(found.box, Vec(found.upX, found.upY), name(tr("Face"))))
            }
        }
    }

    private fun sayFull() {
        model.message = tr("A photo can have %s local edits", Masks.MAX_LAYERS)
    }

    fun toggle(id: String) = change(id) { it.copy(enabled = !it.enabled) }
    fun invert(id: String) = change(id) { it.copy(invert = !it.invert) }
    fun resetAdjustments(id: String) = change(id) { it.copy(adjust = LayerAdjust()) }

    fun rename(id: String, to: String) {
        val name = to.trim().take(40)
        if (name.isNotEmpty()) change(id) { it.copy(name = name) }
    }

    fun duplicate(id: String) {
        if (isFull) return sayFull()
        val i = layers.indexOfFirst { it.id == id }
        if (i < 0) return
        change { it.toMutableList().apply { add(i + 1, it[i].copy(id = Masks.newId(), name = name(it[i].name))) } }
    }

    fun delete(id: String) {
        if (target == id) {
            // The list stays: there may be more to do in it.
            target = null
            maskPart = false
            brushing = false
            model.tone.turned()
        }
        change { all -> all.filter { it.id != id } }
    }

    /** One place up in the list, whose top is the newest, or down. */
    fun move(id: String, up: Boolean) = change { all ->
        val i = all.indexOfFirst { it.id == id }
        val to = i + if (up) 1 else -1
        if (i < 0 || to !in all.indices) all else all.toMutableList().apply { add(to, removeAt(i)) }
    }

    // ---- Values ----

    private val maskDials: List<MaskDial> get() = layer?.let { MaskDial.of(it, brushing) }.orEmpty()

    /** The value on the ruler: of the mask or the brush while its mask is open, else an adjustment. */
    val shownDials: List<RulerScale> get() = if (onMask) maskDials else LayerDial.entries.filter { it != LayerDial.SATURATION || !LookBase.isGrey(model.home) }

    val dial: RulerScale
        get() {
            val all = shownDials
            val picked: RulerScale = if (onMask) maskDial else layerDial
            return if (picked in all) picked else all.firstOrNull() ?: LayerDial.EXPOSURE
        }

    fun title(d: RulerScale): String = if (d is MaskDial) d.title else (d as LayerDial).title

    fun pick(d: RulerScale) {
        if (model.turning) return
        if (d is MaskDial) maskDial = d else layerDial = d as LayerDial
    }

    private val math: MaskMath? get() = model.state?.let { model.session.lensFor(it.params) }?.let { MaskMath(it.width.toDouble(), it.height.toDouble()) }

    fun value(d: RulerScale): Float {
        val l = layer ?: return 0f
        return if (d is MaskDial) (if (d.isTip) tip.value(d) else d.value(l)) else (d as LayerDial).read(l.adjust)
    }

    fun home(d: RulerScale): Float = (d as? MaskDial)?.home ?: 0f
    fun range(d: RulerScale): ClosedFloatingPointRange<Float> = (d as? MaskDial)?.range ?: (d as LayerDial).range

    /** The photo with the layer changed. */
    private fun with(edit: (MaskLayer) -> MaskLayer): DevelopParams? {
        val id = layer?.id ?: return null
        val p = model.state?.params ?: return null
        return p.copy(masks = p.masks.map { if (it.id == id) edit(it) else it })
    }

    private fun with(d: RulerScale, v: Float, stepped: Boolean): DevelopParams? =
        with { l -> if (d is MaskDial) d.set(v, l, stepped) else l.copy(adjust = (d as LayerDial).set(v, l.adjust, stepped)) }

    fun startDial() {
        // The brush in the middle, to see how large it gets.
        if ((dial as? MaskDial)?.isTip == true) brushAt = model.place()?.middle
        model.startTurn()
    }

    fun turn(v: Float, stepped: Boolean) {
        val d = dial
        if (d is MaskDial && d.isTip) tip = tip.with(d, v) else with(d, v, stepped)?.let(model::turnParams)
    }

    fun endDial() {
        brushAt = null
        model.endTurn()
    }

    fun reset(d: RulerScale) {
        if (d is MaskDial && d.isTip) tip = tip.with(d, d.home) else with(d, home(d), true)?.let(model::changeParams)
    }

    // ---- Fingers on the photo ----

    private sealed interface Hold {
        class Mask(val start: MaskLayer, val grip: MaskGrip, val from: Vec) : Hold

        /** Two fingers on the one mask. */
        class Pinch(val start: MaskLayer, val a: Vec, val b: Vec) : Hold

        /** One finger or two on all of them. */
        class All(val start: List<MaskLayer>, val a: Vec, val b: Vec?) : Hold
        data object Paint : Hold
    }

    private var hold: Hold? = null

    /** What the hold did so far, for what is painted: that is drawn anew only once the finger lets go. */
    var paintMove by mutableStateOf(MaskMove())
        private set

    /** Whether a finger at [at] is the mask's: on a handle, or anywhere while it paints or moves them all. */
    fun grabs(at: Vec, unit: Double): Boolean {
        if (!takesFingers) return false
        if (paints || movingAll || hold != null) return true
        return model.place()?.grip(layer ?: return false, at, unit) != null
    }

    /** One finger came down at [at]; false when it holds nothing. */
    fun touch(at: Vec, unit: Double): Boolean {
        val place = model.place()
        if (!takesFingers || place == null || hold != null || model.turning) return false
        paintMove = MaskMove()
        val l = layer
        if (movingAll) {
            hold = Hold.All(layers, at, null)
            held = MaskGrip.All
        } else if (paints) {
            val p = place.fraction(at)
            val start = with { it.copy(strokes = it.strokes + tip.stroke(p.x.toFloat(), p.y.toFloat(), place.zoom)) } ?: return false
            hold = Hold.Paint
            held = MaskGrip.All
            brushAt = at
            model.startTurn()
            model.turnParams(start)
            return true
        } else {
            val grip = l?.let { place.grip(it, at, unit) } ?: return false
            stopFlash()
            hold = Hold.Mask(l, grip, at)
            held = grip
        }
        model.startTurn()
        return true
    }

    /** Two fingers; false when they aren't for a mask: then they zoom the photo. */
    fun touch(a: Vec, b: Vec): Boolean {
        val place = model.place()
        if (!takesFingers || place == null || hold != null || model.turning) return false
        val l = layer
        hold = when {
            movingAll -> Hold.All(layers, a, b)
            onMask && !paints && l != null && place.isOn(l, (a + b) / 2.0) -> Hold.Pinch(l, a, b)
            else -> return false
        }
        paintMove = MaskMove()
        held = MaskGrip.All
        model.startTurn()
        return true
    }

    fun drag(a: Vec, b: Vec? = null) {
        val place = model.place() ?: return
        when (val h = hold) {
            null -> Unit
            is Hold.Mask -> {
                val from = place.image(h.from)
                val to = place.image(a)
                if (h.grip == MaskGrip.All) paintMove = MaskMove(shift = to - from)
                with { it.copy(shape = place.math.dragged(h.start, h.grip, from, to).shape) }?.let(model::turnParams)
            }
            is Hold.Pinch -> {
                paintMove = place.move(h.a, h.b, a, b ?: return)
                with { it.copy(shape = place.math.moved(h.start, paintMove).shape) }?.let(model::turnParams)
            }
            is Hold.All -> {
                paintMove = if (h.b != null && b != null) place.move(h.a, h.b, a, b) else MaskMove(shift = place.image(a) - place.image(h.a))
                val p = model.state?.params ?: return
                model.turnParams(p.copy(masks = h.start.map { place.math.moved(it, paintMove) }))
            }
            Hold.Paint -> {
                brushAt = a
                val last = layer?.strokes?.lastOrNull()?.takeIf { it.points.size >= 2 } ?: return
                val to = place.image(a)
                val n = last.points.size
                val gone = hypot(to.x - last.points[n - 2] * place.math.width, to.y - last.points[n - 1] * place.math.height)
                if (gone < max(last.radius * place.math.long * STEP, 0.5)) return
                val at = place.fraction(a)
                with { l -> l.copy(strokes = l.strokes.dropLast(1) + last.copy(points = last.points + listOf(at.x.toFloat(), at.y.toFloat()))) }?.let(model::turnParams)
            }
        }
    }

    /** What the finger did wasn't meant: as if it had never come down. */
    fun abandon() {
        if (hold == null) return
        letGo()
        model.abandonTurn()
    }

    private fun letGo() {
        hold = null
        held = null
        brushAt = null
        paintMove = MaskMove()
    }

    /** The drag ends: what is painted goes where its mask went. */
    fun lift() {
        val h = hold ?: return
        val move = paintMove
        val p = model.state?.params
        val m = math
        if (p != null && m != null && !move.isNone) {
            val start = when (h) {
                is Hold.Mask -> h.start.takeIf { h.grip == MaskGrip.All }?.let(::listOf)
                is Hold.Pinch -> listOf(h.start)
                is Hold.All -> h.start
                Hold.Paint -> null
            }.orEmpty().filter { it.strokes.isNotEmpty() }.associate { it.id to m.moved(it, move, strokes = true) }
            if (start.isNotEmpty()) model.turnParams(p.copy(masks = p.masks.map { start[it.id] ?: it }))
        }
        letGo()
        model.endTurn()
        // Another place may want the other colour, the next time.
        model.scope.launch { findTint() }
    }

    // ---- After a paste ----

    /** [n] of a paste are layers. */
    fun wasPasted(n: Int) {
        pasted = if (n > 0 && math?.middle(layers) == null) 0 else n
        target = null
        // The new ones are the last: one layer is added to those there are.
        if (n > 0) unchecked = unchecked + layers.takeLast(n).filter { it.strokes.isNotEmpty() }.map { it.id }
    }

    /** The photo changed in some other way, or the card was closed. */
    fun closeCard() {
        pasted = null
    }

    val canMoveAll: Boolean get() = math?.middle(layers) != null
    val isMoved: Boolean get() = movingAll && layers != before

    fun moveAll() {
        if (!canMoveAll) return
        leave()
        model.pick(EditTab.ADJUST)
        before = layers
        movingAll = true
    }

    fun resetPlace() {
        val to = before
        change { to }
    }

    fun doneMoving() {
        movingAll = false
        before = emptyList()
    }

    /** Another tab: a part belongs to Adjust. */
    fun closed() {
        if (movingAll) doneMoving()
        panel = null
        pasted = null
        if (target != null) turnTo(null)
    }

    private companion object {
        const val FLASH_MS = 1000L

        /** A new point of a stroke once the finger went this part of the radius. */
        const val STEP = 0.15
    }
}

/** Names of local edits. */
internal object LayerNames {
    /** [wanted], or with the first number that isn't [taken]. */
    fun free(wanted: String, taken: Collection<String>): String =
        (sequenceOf(wanted) + (2..99).asSequence().map { "$wanted $it" }).firstOrNull { it !in taken } ?: wanted
}
