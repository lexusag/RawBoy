package app.rawboy.camera.edit

import app.rawboy.auto.looks.Look
import app.rawboy.auto.looks.LookApplier
import app.rawboy.auto.looks.Looks
import app.rawboy.camera.CameraSettings
import app.rawboy.camera.Edition
import app.rawboy.color.BwFilter
import app.rawboy.develop.DevelopParams
import app.rawboy.gl.ShaderParams

/**
 * A film or look picked in the editor in place of the one the photo was shot with. Kept in the photo's edit as text
 * ("film:portra400@80.0"): the ids of film stocks and LUT looks overlap, and at strength 0 the develop's own fields no longer
 * say which it was. Port of iOS `LookPick.swift`; pure, so the rules are tested without a screen.
 */
data class LookPick(val kind: Kind, val id: String, val strength: Float = LookApplier.DEFAULT_STRENGTH) {
    enum class Kind(val key: String) { FILM("film"), LUT("lut"), MONO("mono") }

    val text: String get() = "${kind.key}:$id@$strength"

    fun same(o: LookPick?): Boolean = o != null && kind == o.kind && id == o.id

    internal val look: Look get() = when (kind) {
        Kind.FILM -> Edition.filmLook(id)
        Kind.LUT -> Edition.look(id)
        Kind.MONO -> Edition.monoLook(id)
    }

    /** Natural is the develop alone: there is nothing whose strength could be set. */
    internal val hasStrength: Boolean get() = look.film != null || look.lutFile != null

    /**
     * The camera's settings with this look: exposure, warmth and grain stay, a colour filter only from one black and white
     * look to another.
     */
    internal fun applied(shot: CameraSettings): CameraSettings {
        val wasMono = shot.monoMode
        val s = shot.copy(
            strength = strength,
            mono = kind == Kind.MONO,
            film = kind == Kind.FILM || (kind == Kind.MONO && wasMono && shot.film),
            filter = if (wasMono && kind == Kind.MONO) shot.filter else BwFilter.NONE,
        )
        return when (kind) {
            Kind.FILM -> s.copy(filmLookId = id)
            Kind.LUT -> s.copy(lookId = id)
            Kind.MONO -> s.copy(monoLookId = id)
        }
    }

    companion object {
        /** null when [text] isn't one. */
        fun parse(text: String?): LookPick? {
            val t = text ?: return null
            val colon = t.indexOf(':')
            val at = t.lastIndexOf('@')
            if (colon < 0 || at <= colon + 1) return null
            val kind = Kind.entries.firstOrNull { it.key == t.substring(0, colon) } ?: return null
            val strength = t.substring(at + 1).toFloatOrNull()?.takeIf { it.isFinite() } ?: return null
            return LookPick(kind, t.substring(colon + 1, at), strength.coerceIn(0f, 100f))
        }

        /** The look a photo was shot with. */
        internal fun of(s: CameraSettings): LookPick = when {
            s.monoMode -> LookPick(Kind.MONO, s.look.id, s.strength)
            s.filmMode -> LookPick(Kind.FILM, s.look.id, s.strength)
            else -> LookPick(Kind.LUT, s.look.id, s.strength)
        }
    }
}

/**
 * What a change of film does to the numbers. A new film is the difference between two develops laid over the saved one: the
 * saved photo with its own film gives the saved photo, to the last digit.
 */
object LookBase {
    private class Added(val read: (DevelopParams) -> Float, val write: (DevelopParams, Float) -> DevelopParams, val limits: ClosedFloatingPointRange<Float>)

    /** Values a look adds to, with their limits. */
    private val ADDED: List<Added> = listOf(
        Added({ it.exposure }, { p, v -> p.copy(exposure = v) }, -5f..5f),
        Added({ it.contrast }, { p, v -> p.copy(contrast = v) }, -100f..100f),
        Added({ it.lumaContrast }, { p, v -> p.copy(lumaContrast = v) }, -100f..100f),
        Added({ it.highlights }, { p, v -> p.copy(highlights = v) }, -100f..100f),
        Added({ it.shadows }, { p, v -> p.copy(shadows = v) }, -100f..100f),
        Added({ it.whites }, { p, v -> p.copy(whites = v) }, -100f..100f),
        Added({ it.blacks }, { p, v -> p.copy(blacks = v) }, -100f..100f),
        Added({ it.saturation }, { p, v -> p.copy(saturation = v) }, -100f..100f),
        Added({ it.tint }, { p, v -> p.copy(tint = v) }, -150f..150f),
        Added({ it.grain }, { p, v -> p.copy(grain = v) }, 0f..100f),
        Added({ it.bloom }, { p, v -> p.copy(bloom = v) }, 0f..100f),
        Added({ it.highpassContrast }, { p, v -> p.copy(highpassContrast = v) }, -100f..100f),
        Added({ it.vignetteAmount }, { p, v -> p.copy(vignetteAmount = v) }, -100f..100f),
        Added({ it.skinRetouch }, { p, v -> p.copy(skinRetouch = v) }, 0f..100f),
        Added({ it.sharpening }, { p, v -> p.copy(sharpening = v) }, 0f..100f),
        Added({ it.localContrast }, { p, v -> p.copy(localContrast = v) }, -100f..100f),
        Added({ it.denoise }, { p, v -> p.copy(denoise = v) }, 0f..100f),
        Added({ it.filmGrain }, { p, v -> p.copy(filmGrain = v) }, 0f..200f),
    )

    /** [p] with what a look sets outright, from [o]. */
    private fun takeOver(o: DevelopParams, p: DevelopParams): DevelopParams = p.copy(
        lut = o.lut,
        lutAmount = o.lutAmount,
        film = o.film,
        filmAmount = o.filmAmount,
        monoFx = o.monoFx,
        bwFilter = o.bwFilter,
    )

    /** A look on a JPEG that has some effects already: without those, since they can't be taken off there either. */
    fun without(baked: Set<BakedEffect>, p: DevelopParams): DevelopParams {
        var out = p
        if (BakedEffect.GRAIN in baked) out = out.copy(grain = 0f, filmGrain = 0f)
        if (BakedEffect.BLOOM in baked) out = out.copy(bloom = 0f)
        if (BakedEffect.HALATION in baked) out = out.copy(halation = 0f)
        return out
    }

    /** No colour left for the Saturation dial to turn. */
    fun isGrey(p: DevelopParams): Boolean = p.saturation <= -100f || ShaderParams.isMono(p)

    /** [shot] with another look: [old] and [new] are the camera's develop of the photo with its own look and with the other. */
    fun with(shot: DevelopParams, old: DevelopParams, new: DevelopParams, hasSkin: Boolean): DevelopParams {
        var p = shot
        for (a in ADDED) {
            val was = a.read(old)
            val now = a.read(new)
            if (was != now) p = a.write(p, (a.read(shot) + (now - was)).coerceIn(a.limits))
        }
        p = p.copy(
            // The stock's own grain and glow are no sum: they are there or they aren't.
            filmGrain = new.filmGrain,
            halation = new.halation,
            // Grey before the stock is all or nothing too.
            saturation = if (new.saturation <= -100f) -100f else p.saturation,
            // Smoothing needs the mask of the skin, which only a photo with a face has.
            skinRetouch = if (hasSkin) p.skinRetouch else shot.skinRetouch,
            temperature = if (old.temperature != new.temperature) shot.temperature * new.temperature / old.temperature else p.temperature,
        )
        val was = old.colorNoise
        val now = new.colorNoise
        if (was != now || p.denoise != shot.denoise) p = p.copy(colorDenoise = (shot.colorNoise + (now - was)).coerceIn(0f, 100f))
        return takeOver(new, p)
    }

    /**
     * An edited photo taken from one look to another: what was turned by hand stays turned as far, what wasn't is the new
     * look's own. A white balance set by hand stays the white it is. [saturation]: how far it was turned before a black and
     * white look hid it.
     */
    fun carry(p: DevelopParams, old: DevelopParams, new: DevelopParams, saturation: Float = 0f): DevelopParams {
        var out = p
        for (a in ADDED) {
            val by = a.read(p) - a.read(old)
            out = a.write(out, if (by == 0f) a.read(new) else (a.read(new) + by).coerceIn(a.limits))
        }
        // The glow a stock has of its own; the Halation effect lies over any.
        out = out.copy(halation = new.halation)
        // A film stock has a grain of its own: what was turned on one is turned on the other.
        val grain = EditDial.grain(old)
        val other = EditDial.grain(new)
        if (grain != other) {
            out = grain.store(out, grain.stored(new))
            out = other.turn(grain.turned(p, old), out, new)
        }
        if (isGrey(new)) {
            out = out.copy(saturation = new.saturation)
        } else if (isGrey(old)) {
            out = out.copy(saturation = (new.saturation + saturation).coerceIn(-100f, 100f))
        }
        if (p.temperature == old.temperature) out = out.copy(temperature = new.temperature)
        out = if (p.colorDenoise == old.colorDenoise) {
            out.copy(colorDenoise = new.colorDenoise)
        } else {
            out.copy(colorDenoise = (new.colorNoise + (p.colorNoise - old.colorNoise)).coerceIn(0f, 100f))
        }
        return takeOver(new, out)
    }
}

/** A card of the film strip; [pick] null: As shot. [starts]: the first card of another kind of looks, a line stands before it. */
data class LookCard(val pick: LookPick?, val title: String, val starts: Boolean = false) {
    val id: String get() = pick?.let { "${it.kind.key}:${it.id}" } ?: "shot"

    companion object {
        /** Everything the camera has: films, looks on LUTs, the unusual ones, black and white. */
        val ALL: List<LookCard> by lazy {
            fun cards(kind: LookPick.Kind, looks: List<Look>): List<LookCard> {
                val names = looks.map { short(it.name) }
                return looks.mapIndexed { i, look ->
                    LookCard(LookPick(kind, look.id), if (names.count { it == names[i] } == 1) names[i] else look.name, starts = i == 0)
                }
            }
            val luts = Edition.looks.filter { it.id != Looks.NATURAL.id }
            listOf(LookCard(null, "As shot")) + cards(LookPick.Kind.FILM, Edition.filmLooks) +
                cards(LookPick.Kind.LUT, luts.filter { !it.experimental }) + cards(LookPick.Kind.LUT, luts.filter { it.experimental }) +
                cards(LookPick.Kind.MONO, Edition.monoLooks)
        }

        /** The name without its family, where that is enough to tell it from the others. */
        private fun short(name: String): String = name.removePrefix("Yellow ").removePrefix("Green ")
    }
}
