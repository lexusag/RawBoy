package app.rawboy.camera.edit

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import app.rawboy.develop.CropMath
import app.rawboy.develop.CropRect
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FaceRetouch
import app.rawboy.develop.FaceValues
import app.rawboy.develop.FilmLeak
import app.rawboy.develop.FilmLeaks
import app.rawboy.develop.Finish
import app.rawboy.develop.HealSpot
import app.rawboy.develop.Imprint
import app.rawboy.develop.MaskLayer
import app.rawboy.develop.Masks
import app.rawboy.develop.Tone
import app.rawboy.develop.crop
import app.rawboy.export.PhotoFrame
import kotlin.math.max
import org.json.JSONArray
import org.json.JSONObject

/** What can be copied of a photo's edits (iOS `EditPart`). [key]: in files. */
enum class EditPart(val key: String, /** English; the screen translates it. */ val title: String) {
    LOOK("look", "Look"),
    FINISH("finish", "Effects"),
    LIGHT("light", "Light"),
    TONE("tone", "Levels & Curve"),
    COLOR("color", "Color"),
    DETAIL("detail", "Detail"),
    RETOUCH("retouch", "Face retouch"),
    HEAL("heal", "Healing spots"),
    LAYERS("layers", "Local edits"),
    CROP("crop", "Crop");

    /** Spots, masks and the cut are places in one photo. */
    val inPresets: Boolean get() = this != HEAL && this != LAYERS && this != CROP

    companion object {
        val ALL: Set<EditPart> = entries.toSet()

        /** What Copy edits takes: the cut and the healed spots belong to the one photo. */
        val USUAL: Set<EditPart> = ALL - CROP - HEAL

        /** Ticked in a new preset: noise and faces differ from photo to photo. */
        val NEW_PRESET: Set<EditPart> = ALL.filter { it.inPresets }.toSet() - DETAIL - RETOUCH
    }
}

/** Local edits with the frame they were placed in. */
internal class CopiedLayers(
    val layers: List<MaskLayer>,
    private val frame: MaskFrame?,
    /** One of them alone: added to those the other photo has, not put in their place. */
    val added: Boolean = false,
) {
    /** For a photo framed as [to] that has [now]. */
    fun pasted(now: List<MaskLayer>, to: MaskFrame?): List<MaskLayer> {
        val here = if (frame != null && to != null) frame.carried(layers, to) else layers
        if (!added) return here
        // The same layer can be pasted twice, and never past what a photo can have.
        return now + here.take(max(Masks.MAX_LAYERS - now.size, 0)).map { it.copy(id = Masks.newId()) }
    }
}

/**
 * The light leak and the frame or stamp among copied effects, where they were changed; the others go back to how the photo was
 * shot. The leak is laid into the other photo's crop, and a frame says what is known of that photo, never what it said on this
 * one.
 */
internal data class CopiedExtras(
    val leakChanged: Boolean = false,
    /** Placed in the frame, not in the whole photo; null: off. */
    val leak: FilmLeak? = null,
    val frameChanged: Boolean = false,
    /** [PhotoFrame.NONE]: off. */
    val frame: PhotoFrame = PhotoFrame.NONE,
) {
    /**
     * [p] with them; [shot]: the photo as it was shot. [make] gives a new frame or stamp; null: it can't, and the photo stays as
     * it is (a stamp needs the photo's date).
     */
    fun on(p: DevelopParams, shot: DevelopParams, baked: Set<BakedEffect>, make: (PhotoFrame) -> Imprint?): DevelopParams {
        var out = p
        if (BakedEffect.LEAK !in baked) {
            out = when {
                !leakChanged -> out.copy(filmLeaks = shot.filmLeaks)
                leak != null -> out.copy(filmLeaks = listOf(placed(leak, out.crop)))
                else -> out.withLeak(false)
            }
        }
        if (BakedEffect.FRAME in baked || BakedEffect.DATE in baked) return out
        return when {
            !frameChanged -> out.copy(imprint = shot.imprint)
            frame == PhotoFrame.NONE -> out.copy(imprint = out.imprint?.copy(on = false))
            out.imprint?.kind == frame -> out.copy(imprint = out.imprint?.copy(on = true))
            else -> (shot.imprint?.takeIf { it.kind == frame } ?: make(frame))?.let { out.copy(imprint = it.copy(on = true)) } ?: out
        }
    }

    fun toJson() = JSONObject().apply {
        if (leakChanged) put("leak", FilmLeaks.toJson(listOfNotNull(leak)))
        if (frameChanged) put("frame", frame.name)
    }

    companion object {
        fun of(p: DevelopParams, shot: DevelopParams): CopiedExtras {
            val changed = p.filmLeaks != shot.filmLeaks
            val c = p.crop
            val w = max(c.right - c.left, 1e-3f)
            val h = max(c.bottom - c.top, 1e-3f)
            // The whole photo as a part of its own crop: fitToCrop the other way.
            val whole = if (w < 0.999f || h < 0.999f) CropRect(-c.left / w, -c.top / h, (1 - c.left) / w, (1 - c.top) / h) else CropMath.FULL
            val framed = p.imprint != shot.imprint
            return CopiedExtras(
                changed, if (changed && p.leakOn) p.filmLeaks.firstOrNull()?.let { placed(it, whole) } else null,
                framed, p.imprint?.takeIf { framed && it.on }?.kind ?: PhotoFrame.NONE,
            )
        }

        fun parse(o: JSONObject?): CopiedExtras? {
            if (o == null) return null
            return CopiedExtras(
                o.has("leak"), FilmLeaks.parseLeaks(o.opt("leak")).firstOrNull()?.let { placed(it, CropMath.FULL) },
                o.has("frame"), PhotoFrame.entries.firstOrNull { it.name == o.optString("frame") } ?: PhotoFrame.NONE,
            )
        }

        /** [l] of a frame in the [r] of a photo, or the other way round. */
        private fun placed(l: FilmLeak, r: CropRect): FilmLeak {
            val w = r.right - r.left
            val h = r.bottom - r.top
            // An id of its own, so that the same edit read back is the same one (Edits.decodeFull).
            return l.copy(id = "leak-0", cx = r.left + l.cx * w, cy = r.top + l.cy * h, w = l.w * w, h = l.h * h)
        }
    }
}

/**
 * Edits copied from a photo. They are kept as the ruler shows them, as distances from how that photo was shot, and are laid over
 * the other photo's own shot: +0.7 EV is +0.7 EV there too, whatever the camera had set for each. Only a raw's white is carried
 * as it is, since a series in one light should get one white; a preset ([forPreset]) carries that as a shift too, because it goes
 * on photos shot in any light. Port of iOS `CopiedEdits`; pure, so the rules are tested without a screen.
 */
internal data class CopiedEdits(
    /** The photo they came from; null: a preset. */
    val source: String? = null,
    /** What a paste changes. */
    val parts: Set<EditPart>,
    /** All that was taken from the photo: a paste can be done again with other parts of it. */
    val held: Set<EditPart> = parts,
    /** By dial, both grains under [EditDial.GRAIN]; a zero is copied too, and puts the other photo's value back to its shot's. */
    private val values: Map<EditDial, Float> = emptyMap(),
    /** A raw's white once the temperature was changed: temperature and tint make one. Always there in a preset. */
    private val white: White? = null,
    private val tone: Tone? = null,
    private val finish: Finish? = null,
    /** The look's text; null: a photo as shot. */
    private val look: String? = null,
    private val geometry: DevelopParams? = null,
    /** One set of values for every face of the other photo: nobody is recognised there. */
    private val retouch: FaceValues? = null,
    private val spots: List<HealSpot>? = null,
    private val extras: CopiedExtras? = null,
    private val allLayers: CopiedLayers? = null,
    /** What that photo looked like, to even out a series it is pasted on; a preset has none. */
    val scene: SeriesMatch.Source? = null,
) {
    sealed interface White {
        data class Kelvin(val temperature: Float, val tint: Float) : White

        /** From the shot's own, in mireds (1e6 / K): as much warmer or colder in any light. */
        data class Shift(val mired: Float, val tint: Float) : White
    }

    /** What a paste did. */
    data class Result(
        val state: EditState,
        /** The photo is a JPEG or HEIC, and a changed white balance was left out. */
        val whiteSkipped: Boolean = false,
        /** There was no room left for the layer. */
        val layersFull: Boolean = false,
    )

    val layers: CopiedLayers? get() = allLayers?.takeIf { EditPart.LAYERS in parts }

    /** The same edits, of which a paste takes only [some]. */
    fun taking(some: Set<EditPart>): CopiedEdits = copy(parts = some intersect held)

    /** How many there are of what can be counted. */
    fun count(part: EditPart): Int? = when (part) {
        EditPart.HEAL -> spots?.size
        EditPart.LAYERS -> allLayers?.layers?.size
        else -> null
    }

    /** The frame that a paste would have to make anew. */
    val frame: PhotoFrame? get() = extras?.takeIf { EditPart.FINISH in parts && it.frameChanged }?.frame?.takeIf { it != PhotoFrame.NONE }

    private val changesWhite: Boolean
        get() = when (white) {
            is White.Shift -> white.mired != 0f || white.tint != 0f
            is White.Kelvin -> true
            null -> (values[EditDial.WARMTH] ?: 0f) != 0f || (values[EditDial.TINT] ?: 0f) != 0f
        }

    /**
     * [now] with the copied parts replaced and everything else as it was. A JPEG's white balance isn't touched: the camera has
     * already put one into the picture. A black and white photo keeps its saturation, or colour would come back. [frame] tells how
     * this photo is framed, for the masks: a pasted crop counts. [make]: a new frame or stamp ([CopiedExtras.on]).
     */
    fun pasted(now: EditState, looks: PhotoLooks, make: (PhotoFrame) -> Imprint? = { null }, frame: (DevelopParams) -> MaskFrame? = { null }): Result {
        val start = if (EditPart.LOOK in parts) looks.carry(now, looks.text(LookPick.parse(look))) else now
        val shot = looks.base(start.look)
        var p = start.params
        if (EditPart.FINISH in parts && finish != null) p = p.copy(finish = finish)
        if (EditPart.CROP in parts && geometry != null) p = p.withGeometry(geometry)
        if (EditPart.RETOUCH in parts && retouch != null) p = p.copy(faces = FaceRetouch(all = retouch, roster = p.faces.roster))
        if (EditPart.HEAL in parts && spots != null) p = p.copy(healSpots = spots)
        if (EditPart.LIGHT in parts) {
            for (d in EditDial.LIGHT) p = d.set(values[d] ?: 0f, p, shot)
            p = EditDial.LOCAL_CONTRAST.turn(values[EditDial.LOCAL_CONTRAST] ?: 0f, p, shot)
        }
        if (EditPart.DETAIL in parts) for (d in EditDial.DETAIL) p = d.set(values[d] ?: d.home(shot), p, shot)
        if (EditPart.FINISH in parts) {
            for (d in EditDial.effects(shot)) if (!d.isBaked(looks.baked)) p = d.turn(values[d.shared] ?: 0f, p, shot)
            if (extras != null) p = extras.on(p, looks.shot, looks.baked, make)
        }
        if (EditPart.TONE in parts && tone != null) p = p.copy(tone = tone)
        var full = false
        layers?.let {
            val was = p.masks.size
            p = p.copy(masks = it.pasted(p.masks, frame(p)))
            full = it.added && p.masks.size == was
        }
        if (EditPart.COLOR !in parts) return Result(EditState(p, start.look), layersFull = full)
        values[EditDial.SATURATION]?.let { if (!LookBase.isGrey(shot)) p = EditDial.SATURATION.set(it, p, shot) }
        if (!looks.raw) return Result(EditState(p, start.look), changesWhite, full)
        val range = EditDial.TEMPERATURE.range(shot)
        val tints = EditDial.TINT.limits
        p = when (white) {
            is White.Kelvin -> p.copy(temperature = white.temperature, tint = white.tint)
            is White.Shift -> p.copy(
                temperature = if (white.mired == 0f) shot.temperature else (1e6f / max(1e6f / shot.temperature + white.mired, 1f)).coerceIn(range),
                tint = if (white.tint == 0f) shot.tint else (shot.tint + white.tint).coerceIn(tints),
            )
            null -> {
                val warm = EditDial.WARMTH.set(values[EditDial.WARMTH] ?: 0f, p, shot)
                EditDial.TINT.set(values[EditDial.TINT] ?: 0f, warm.copy(temperature = warm.temperature.coerceIn(range)), shot)
            }
        }
        return Result(EditState(p, start.look), layersFull = full)
    }

    /**
     * {"parts": ["light", ...], "values": {"EXPOSURE": 0.7, ...}, "extras": [CopiedExtras]' own, "white": {"mired": -30, "tint": 5},
     * "tone": [Tone]'s own, "finish": [Finish]'s own, "retouch": [FaceValues]' own, "look": "film:portra400@80"}: a preset's.
     */
    fun toJson(): JSONObject = JSONObject().apply {
        fun num(v: Float) = v.toString().toDouble()
        put("parts", JSONArray(parts.map { it.key }.sorted()))
        put("values", JSONObject().also { o -> for ((d, v) in values) o.put(d.name, num(v)) })
        if (white is White.Shift) put("white", JSONObject().put("mired", num(white.mired)).put("tint", num(white.tint)))
        tone?.let { put("tone", it.toJson()) }
        finish?.let { put("finish", it.toJson()) }
        extras?.let { put("extras", it.toJson()) }
        retouch?.let { put("retouch", it.toJson()) }
        look?.let { put("look", it) }
    }

    companion object {
        /**
         * What [state] has, of a photo with [looks]. [frame]: how the photo is framed, for the masks; [face]: whose retouch is taken
         * when faces differ.
         */
        fun of(state: EditState, looks: PhotoLooks, source: String, parts: Set<EditPart> = EditPart.USUAL, frame: MaskFrame? = null, face: Int? = null): CopiedEdits {
            val p = state.params
            val shot = looks.base(state.look)
            val values = HashMap<EditDial, Float>()
            var white: White? = null
            if (EditPart.LIGHT in parts) {
                for (d in EditDial.LIGHT) values[d] = d.value(p, shot)
                if (!EditDial.LOCAL_CONTRAST.isHome(p, shot)) values[EditDial.LOCAL_CONTRAST] = EditDial.LOCAL_CONTRAST.turned(p, shot)
            }
            // Only what was turned, as the number it was turned to: how much noise there is depends on the photo.
            if (EditPart.DETAIL in parts) for (d in EditDial.DETAIL) if (!d.isHome(p, shot)) values[d] = d.value(p, shot)
            // As distances: another film has another grain to start from.
            if (EditPart.FINISH in parts) for (d in EditDial.effects(shot)) if (!d.isHome(p, shot)) values[d.shared] = d.turned(p, shot)
            if (EditPart.COLOR in parts) {
                for (d in EditDial.color(looks.raw, shot)) if (d != EditDial.TEMPERATURE) values[d] = d.value(p, shot)
                if (looks.raw && !EditDial.TEMPERATURE.isHome(p, shot)) white = White.Kelvin(p.temperature, p.tint)
            }
            return CopiedEdits(
                source, parts,
                values = values,
                white = white,
                tone = p.tone.takeIf { EditPart.TONE in parts },
                finish = p.finish.takeIf { EditPart.FINISH in parts },
                look = state.look.takeIf { EditPart.LOOK in parts },
                geometry = if (EditPart.CROP in parts) DevelopParams().withGeometry(p) else null,
                retouch = if (EditPart.RETOUCH in parts) p.faces.copied(face) else null,
                spots = p.healSpots.takeIf { EditPart.HEAL in parts },
                extras = if (EditPart.FINISH in parts) CopiedExtras.of(p, looks.shot) else null,
                allLayers = if (EditPart.LAYERS in parts) CopiedLayers(p.masks, frame) else null,
            )
        }

        /** One layer alone. */
        fun of(layer: MaskLayer, frame: MaskFrame?, source: String) =
            CopiedEdits(source, setOf(EditPart.LAYERS), allLayers = CopiedLayers(listOf(layer), frame, added = true))

        /**
         * [state]'s edits for a preset: free of the photo and of the light it was shot in. The look is the one the photo has, also
         * when it was shot with it: another photo was shot with another.
         */
        fun forPreset(state: EditState, looks: PhotoLooks, parts: Set<EditPart>): CopiedEdits {
            val from = of(state, looks, "", parts.filter { it.inPresets }.toSet())
            val shot = looks.base(state.look)
            val p = state.params
            return from.copy(
                source = null,
                values = from.values - setOf(EditDial.WARMTH, EditDial.TEMPERATURE, EditDial.TINT),
                white = if (EditPart.COLOR in from.parts) White.Shift(1e6f / p.temperature - 1e6f / shot.temperature, p.tint - shot.tint) else null,
                look = if (EditPart.LOOK in from.parts) looks.look(state.look)?.text else null,
            )
        }

        /** What a newer version wrote and this one doesn't know is left out; null when nothing is left. */
        fun parse(o: JSONObject?): CopiedEdits? {
            val names = o?.optJSONArray("parts") ?: return null
            val parts = (0 until names.length()).mapNotNull { i -> EditPart.entries.firstOrNull { it.key == names.opt(i) } }.filter { it.inPresets }.toSet()
            if (parts.isEmpty()) return null
            fun num(v: Any?): Float? = (v as? Number)?.toFloat()?.takeIf { it.isFinite() }
            val values = HashMap<EditDial, Float>()
            o.optJSONObject("values")?.let { v ->
                for (k in v.keys()) num(v.opt(k))?.let { n -> EditDial.entries.firstOrNull { it.name == k }?.let { values[it] = n } }
            }
            val white = o.optJSONObject("white")
            return CopiedEdits(
                parts = parts,
                values = values,
                white = if (EditPart.COLOR in parts) White.Shift(num(white?.opt("mired")) ?: 0f, num(white?.opt("tint")) ?: 0f) else null,
                tone = if (EditPart.TONE in parts) Tone.parse(o.opt("tone")) else null,
                finish = if (EditPart.FINISH in parts) Finish.parse(o.opt("finish")) else null,
                look = if (EditPart.LOOK in parts) LookPick.parse(o.optString("look"))?.text else null,
                retouch = if (EditPart.RETOUCH in parts) FaceValues.parse(o.opt("retouch")) else null,
                extras = if (EditPart.FINISH in parts) CopiedExtras.parse(o.optJSONObject("extras")) else null,
            )
        }
    }
}

/** What Copy took last, for as long as the app runs, and the choices that go with pasting it. Main thread. */
internal object EditClipboard {
    private const val PREFS = "photo_editor"
    private const val MATCH = "matchSeries"

    var edits by mutableStateOf<CopiedEdits?>(null)

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** Whether a paste evens a series out. */
    fun match(context: Context): Boolean = prefs(context).getBoolean(MATCH, true)

    fun setMatch(context: Context, on: Boolean) = prefs(context).edit().putBoolean(MATCH, on).apply()
}

/** Both grains are one to who copies them. */
private val EditDial.shared: EditDial get() = if (this == EditDial.FILM_GRAIN) EditDial.GRAIN else this

/** A photo as its looks develop it: what a paste has to know of it ([LookBases]). */
internal interface PhotoLooks {
    val shot: DevelopParams
    val raw: Boolean
    val baked: Set<BakedEffect>

    fun look(text: String?): LookPick?
    fun text(pick: LookPick?): String?
    fun base(text: String?): DevelopParams
    fun carry(state: EditState, to: String?, saturation: Float = 0f): EditState
}
