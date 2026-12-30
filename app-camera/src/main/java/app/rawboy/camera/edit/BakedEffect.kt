package app.rawboy.camera.edit

import app.rawboy.develop.DevelopParams
import app.rawboy.develop.FilmLeaks
import app.rawboy.export.PhotoFrame

/**
 * An effect that is in a finished JPEG or HEIC already: it is in the pixels, so it can't be taken off and mustn't be put on
 * twice. Kept in the app's own record of the shot ([CaptureRecipe.baked]). Port of iOS `BakedEffect`.
 */
enum class BakedEffect(val key: String) {
    /** Any look: a film, a LUT, black and white. */
    FILM("film"),
    GRAIN("grain"),
    BLOOM("bloom"),
    HALATION("halation"),
    LEAK("leak"),
    FRAME("frame"),
    DATE("date");

    companion object {
        /** What a picture developed with [p] has in it. */
        fun of(p: DevelopParams): Set<BakedEffect> = buildSet {
            val film = p.film != null && p.filmAmount > 0f
            if (film || (p.film == null && p.lut != null && p.lutAmount > 0f) || p.monoFx || p.saturation <= -100f) add(FILM)
            if ((if (p.film != null) p.filmGrain else p.grain) > 0f) add(GRAIN)
            if (p.bloom > 0f) add(BLOOM)
            if (p.filmHalo > 0f || p.extremeHalation || (film && p.halation > 0f)) add(HALATION)
            if (p.filmLeaks.any { !FilmLeaks.isIdentity(it) } || p.leaks.isNotEmpty()) add(LEAK)
            p.imprint?.takeIf { it.on }?.let { add(if (it.kind == PhotoFrame.DATE_STAMP) DATE else FRAME) }
        }

        fun byKey(key: String): BakedEffect? = entries.firstOrNull { it.key == key }
    }
}
