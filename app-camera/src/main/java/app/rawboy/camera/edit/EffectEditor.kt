package app.rawboy.camera.edit

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.camera.i18n.tr
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Finish
import app.rawboy.export.PhotoFrame

/** What the Look tab shows. */
internal enum class LookPage { LOOKS, EFFECTS, FRAME, TONE }

/** The effects of the Look tab: grain, bloom, halation, a frame or date stamp, a light leak, and Tone over all of it. Main thread. Port of the effects of iOS `LookEditor.swift`. */
internal class EffectEditor(private val model: PhotoEditorModel) {
    var page by mutableStateOf(LookPage.LOOKS)
        private set

    /** The effect the row has picked. */
    var effect by mutableStateOf(PhotoEffect.GRAIN)
        private set

    /** The value of Tone on the ruler. */
    var finishDial by mutableStateOf(FinishDial.EXPOSURE)

    /** What an effect was set to before it was switched off. */
    private val switchedOff = HashMap<EditDial, Float>()

    private val params: DevelopParams? get() = model.state?.params

    fun show(p: LookPage) {
        if (p == page || model.turning) return
        if (page == LookPage.TONE) model.tone.show(LightSection.BASIC)
        page = p
        if (p == LookPage.FRAME) effect = PhotoEffect.FRAME
        if (p == LookPage.TONE) effect = PhotoEffect.TONE
        model.tone.opened()
    }

    /** It is in the JPEG's pixels already, and mustn't be put on twice. */
    fun isBaked(e: PhotoEffect): Boolean = model.bases.baked.any { it in e.baked }

    fun pick(e: PhotoEffect) {
        if (model.turning) return
        effect = e
        when {
            isBaked(e) -> model.message = tr("Already in this JPEG")
            e == PhotoEffect.FRAME -> show(LookPage.FRAME)
            e == PhotoEffect.TONE -> show(LookPage.TONE)
        }
    }

    fun isOn(e: PhotoEffect): Boolean {
        val p = params ?: return false
        return when (e) {
            PhotoEffect.LEAK -> p.leakOn && p.leakStrength > 0
            PhotoEffect.FRAME -> frame != PhotoFrame.NONE
            PhotoEffect.TONE -> p.finish.on && !p.finish.isEmpty
            else -> e.dial(model.home)?.let { it.value(p, model.home) > 0 } ?: false
        }
    }

    /** Not as the photo was shot. */
    fun isChanged(e: PhotoEffect): Boolean {
        val p = params ?: return false
        return when (e) {
            PhotoEffect.LEAK -> p.filmLeaks != model.shot.filmLeaks
            PhotoEffect.FRAME -> p.imprint != model.shot.imprint
            PhotoEffect.TONE -> !p.finish.isEmpty
            else -> e.dial(model.home)?.let { !it.isHome(p, model.home) } ?: false
        }
    }

    /** The word or number under its name. */
    fun text(e: PhotoEffect): String {
        val p = params ?: return ""
        if (isBaked(e)) return tr("In photo")
        if (e == PhotoEffect.FRAME) {
            return when (frame) {
                PhotoFrame.NONE -> tr("Off")
                PhotoFrame.DATE_STAMP -> tr("Date")
                else -> tr("Film")
            }
        }
        if (!isOn(e)) return tr("Off")
        return when (e) {
            PhotoEffect.LEAK -> StrengthScale.text(p.leakStrength)
            PhotoEffect.TONE -> tr("On")
            else -> e.dial(model.home)?.let { it.text(it.value(p, model.home)) }.orEmpty()
        }
    }

    /** The eye: the picture without the effect, whose value comes back with it. One the photo never had starts where it shows. */
    fun toggle(e: PhotoEffect) {
        val p = params ?: return
        if (model.turning || isBaked(e)) return
        when (e) {
            // Turned down to nothing there is nothing to switch on.
            PhotoEffect.LEAK -> when {
                !p.hasLeak -> anotherLeak()
                p.leakStrength == 0f -> model.changeParams(p.withLeakStrength(NEW_LEAK_STRENGTH))
                else -> model.changeParams(p.withLeak(!p.leakOn))
            }
            PhotoEffect.FRAME -> p.imprint?.let { model.changeParams(p.copy(imprint = it.copy(on = !it.on))) } ?: set(model.usualFrame)
            PhotoEffect.TONE -> model.changeParams(p.copy(finish = p.finish.copy(on = !p.finish.on)))
            else -> {
                val d = e.dial(model.home) ?: return
                val v = d.value(p, model.home)
                val home = d.home(model.home)
                if (v > 0) switchedOff[d] = v
                val to = if (v > 0) 0f else switchedOff[d] ?: if (home > 0) home else PhotoEffect.start(d)
                model.changeParams(d.set(to, p, model.home))
            }
        }
    }

    // ---- Light leak ----

    /** Of the shot's own leak, or of a new one. */
    val homeLeak: Float get() = if (model.shot.hasLeak) model.shot.leakStrength else NEW_LEAK_STRENGTH

    /** Turning the ruler of a photo without a leak adds one. */
    private fun withLeak(v: Float): DevelopParams? = params?.let { (if (it.hasLeak) it else model.withAnotherLeak(it)).withLeakStrength(v) }

    fun turnLeak(v: Float) {
        withLeak(StrengthScale.snapped(v))?.let(model::turnParams)
    }

    fun setLeak(v: Float) {
        withLeak(StrengthScale.snapped(v))?.let(model::changeParams)
    }

    fun anotherLeak() {
        val p = params ?: return
        if (!model.turning) model.changeParams(model.withAnotherLeak(p).withLeak(true))
    }

    // ---- Frame ----

    /** On the photo now. */
    val frame: PhotoFrame get() = params?.imprint?.takeIf { it.on }?.kind ?: PhotoFrame.NONE

    fun set(kind: PhotoFrame) {
        val p = params ?: return
        if (model.turning || kind == frame) return
        // The shot's own comes back as it was, not made anew.
        val known = p.imprint?.takeIf { kind == PhotoFrame.NONE || it.kind == kind } ?: model.shot.imprint?.takeIf { it.kind == kind }
        if (known != null) model.changeParams(p.copy(imprint = known.copy(on = kind != PhotoFrame.NONE))) else model.makeImprint(kind)
    }

    // ---- Tone ----

    val finish: Finish get() = params?.finish ?: Finish.NONE

    private fun with(f: Finish): DevelopParams? = params?.copy(finish = f.tidy)

    fun turnFinish(v: Float, stepped: Boolean) {
        with(finishDial.set(v, finish, stepped))?.let(model::turnParams)
    }

    fun set(d: FinishDial, v: Float) {
        with(d.set(v, finish))?.let(model::changeParams)
    }

    fun resetFinish() {
        with(Finish.NONE)?.let(model::changeParams)
    }
}
