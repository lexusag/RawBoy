package app.rawboy.camera.edit

import app.rawboy.auto.looks.Adjustments
import app.rawboy.auto.looks.LookApplier
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.CameraViewModel
import app.rawboy.camera.platform.CameraPlatform
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.Edits

/** What the editor changes: every value of the develop, and the look picked in place of the shot's own ([LookPick.text]; null: the shot's). */
data class EditState(val params: DevelopParams, val look: String? = null)

/**
 * One photo as each look develops it, before anything was turned by hand: where the dials stand at 0. Everything the camera
 * worked out for the shot is in its [recipe], so a look, or a step of its strength, is only sums. Main thread. Port of iOS
 * `LookBases.swift`.
 */
internal class LookBases(
    override val shot: DevelopParams,
    private val defaults: DevelopParams,
    private val recipe: CaptureRecipe,
    private val platform: CameraPlatform,
) : PhotoLooks {
    override val raw: Boolean = recipe.baked == null
    override val baked: Set<BakedEffect> = recipe.baked.orEmpty()

    /** The look the photo was shot with; null for a JPEG or HEIC, whose look is in its pixels. */
    val shotLook: LookPick? = if (raw) recipe.pick.look else null

    private val scene = recipe.scene
    private val base = scene?.let { Edits.decodeFull(it.base, defaults) } ?: defaults

    /** The camera's develop with the photo's own look, worked out as the others are. */
    private val own: DevelopParams = developed(recipe.pick.settings(), base)

    /** The latest bases: a turn of the strength leaves many behind. */
    private val made = object : LinkedHashMap<String, DevelopParams>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, DevelopParams>) = size > 60
    }

    private fun developed(s: CameraSettings, from: DevelopParams): DevelopParams {
        if (raw) return CaptureRecipe.develop(s, from, scene?.hasFace == true, scene?.floors ?: app.rawboy.camera.ShotDevelop.Floors(), platform)
        return defaults
    }

    /** The look a state is developed with; null: a JPEG as it is. */
    override fun look(text: String?): LookPick? = LookPick.parse(text) ?: shotLook

    /** [pick] as it is kept: null for the photo's own look at the strength it was shot with, so that going back to it is no edit. */
    override fun text(pick: LookPick?): String? = if (pick == shotLook) null else pick?.text

    private fun settings(text: String?): CameraSettings {
        val shot = recipe.pick.settings()
        return LookPick.parse(text)?.applied(shot) ?: shot
    }

    /** The photo with [text]'s look and nothing else changed. */
    override fun base(text: String?): DevelopParams {
        val pick = LookPick.parse(text) ?: return shot
        return made.getOrPut(pick.text) {
            val new = if (raw) {
                developed(settings(text), base)
            } else {
                // Toned and cleaned already: the look alone, without what the camera adds for its raws.
                val p = LookApplier.apply(defaults, pick.look, pick.strength, Adjustments.NONE, hasFace = false)
                LookBase.without(baked, p.copy(monoFx = pick.kind == LookPick.Kind.MONO))
            }
            LookBase.with(shot, own, new, hasSkin = scene?.hasFace == true)
        }
    }

    /** [state]'s look at another strength or another look altogether, with what was turned by hand; [saturation] as in [LookBase.carry]. */
    override fun carry(state: EditState, to: String?, saturation: Float): EditState =
        EditState(LookBase.carry(state.params, base(state.look), base(to), saturation), to)

    /**
     * Light and white balance as the camera sets them on its own, without an exposure, a warmth or a white that was set by
     * hand in it; null for a JPEG, which has no raw light to work with.
     */
    fun auto(state: EditState): EditState? {
        if (!raw) return null
        val s = settings(state.look)
        val free = scene?.free?.let { Edits.decodeFull(it, defaults) } ?: base
        val was = developed(s, base)
        val now = developed(s.copy(exposureEv = 0f, warmth = 0f), free)
        val home = base(state.look)
        var p = state.params
        for (d in EditDial.LIGHT + EditDial.TINT) p = d.store(p, (d.stored(home) + (d.stored(now) - d.stored(was))).coerceIn(d.limits))
        val white = if (now.temperature == was.temperature) home.temperature else home.temperature * now.temperature / was.temperature
        return state.copy(params = p.copy(temperature = white))
    }

    /** The grain's size and strength factors ([app.rawboy.session.RenderContext]) with [text]'s look, for a photo saved [small] or not. */
    fun grain(text: String?, small: Boolean): Pair<Float, Float> {
        val s = (if (raw || text != null) settings(text) else CameraSettings()).copy(smallExport = small)
        return CameraViewModel.grainSizeScale(s) to CameraViewModel.grainStrength(s)
    }
}
