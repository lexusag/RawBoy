package app.rawboy.develop

import org.json.JSONArray
import org.json.JSONObject
import kotlin.math.max
import kotlin.math.min

/** A face's rectangle in fractions of the decoded picture, y down. */
data class FaceBox(val x: Double, val y: Double, val width: Double, val height: Double) {
    val midX: Double get() = x + width / 2
    val midY: Double get() = y + height / 2
    val area: Double get() = width * height

    /** The shared area over the joint area. */
    fun overlap(o: FaceBox): Double {
        val w = min(x + width, o.x + o.width) - max(x, o.x)
        val h = min(y + height, o.y + o.height) - max(y, o.y)
        if (w <= 0 || h <= 0) return 0.0
        return w * h / (area + o.area - w * h)
    }

    /** The part of it inside the picture; null when nothing is left. */
    internal fun inside(): FaceBox? {
        // Cut only when it has to be: cutting rounds, and a photo opened again must have the very same edits.
        if (x >= 0 && y >= 0 && x + width <= 1 && y + height <= 1) return takeIf { width > 0 && height > 0 }
        val l = max(x, 0.0)
        val t = max(y, 0.0)
        return FaceBox(l, t, min(x + width, 1.0) - l, min(y + height, 1.0) - t).takeIf { it.width > 0 && it.height > 0 }
    }
}

/** Where a face is in the photo. [turns]: clockwise quarter turns of the face from upright. */
data class FacePlace(val box: FaceBox, val turns: Int = 0) {
    /** Towards the top of the head, in a picture with y down. */
    val upX: Double get() = doubleArrayOf(0.0, 1.0, 0.0, -1.0)[turns]
    val upY: Double get() = doubleArrayOf(-1.0, 0.0, 1.0, 0.0)[turns]
}

/** One face of a photo. Its settings hang on [id]; [place] is where it was last seen, to know it again. [byHand]: added where the detector saw nothing. */
data class FaceRecord(val id: Int, val place: FacePlace, val byHand: Boolean = false)

/**
 * The faces of one photo, saved with its edits (port of Swift's FaceRoster.swift; the JSON is identical). The detector gives no
 * lasting identity and no fixed order, so each run's boxes are matched to the faces known before: a face keeps its number (and with
 * it its settings) when the photo is opened again. A face that isn't found this time stays in the list, and numbers are never given
 * out twice, so settings can't land on somebody else.
 */
data class FaceRoster(val faces: List<FaceRecord> = emptyList(), private val nextId: Int = 1) {
    operator fun get(id: Int): FaceRecord? = faces.firstOrNull { it.id == id }

    /** Takes in a run of the detector: the roster now, and the numbers of [places], in their order. */
    fun update(places: List<FacePlace>): Pair<FaceRoster, List<Int>> {
        class Match(val overlap: Double, val face: Int, val box: Int)
        val pairs = faces.flatMapIndexed { f, face ->
            places.mapIndexedNotNull { b, p -> face.place.box.overlap(p.box).takeIf { it >= SAME_FACE }?.let { Match(it, f, b) } }
        }.sortedWith(compareByDescending<Match> { it.overlap }.thenBy { it.face }.thenBy { it.box })
        val ids = arrayOfNulls<Int>(places.size)
        val now = faces.toMutableList()
        val taken = HashSet<Int>()
        for (p in pairs) {
            if (ids[p.box] != null || !taken.add(p.face)) continue
            ids[p.box] = faces[p.face].id
            now[p.face] = faces[p.face].copy(place = places[p.box])
        }
        // New faces are numbered from left to right.
        var next = nextId
        for (b in places.indices.sortedWith(compareBy({ places[it].box.midX }, { places[it].box.midY }))) {
            if (ids[b] != null) continue
            now += FaceRecord(next, places[b])
            ids[b] = next++
        }
        return FaceRoster(now, next) to ids.map { it!! }
    }

    /** A face the user marked, and its number. One that is known already keeps its own; the mark still counts, since the detector may miss that face. */
    fun add(place: FacePlace): Pair<FaceRoster, Int> {
        val known = faces.indices.maxByOrNull { faces[it].place.box.overlap(place.box) }
        if (known != null && faces[known].place.box.overlap(place.box) >= SAME_FACE) {
            return copy(faces = faces.toMutableList().also { it[known] = it[known].copy(byHand = true) }) to faces[known].id
        }
        return FaceRoster(faces + FaceRecord(nextId, place, byHand = true), nextId + 1) to nextId
    }

    internal fun toJson() = JSONObject().put("next", nextId).put(
        "faces",
        JSONArray(
            faces.map { f ->
                val b = f.place.box
                JSONObject().put("id", f.id).put("box", JSONArray(listOf(b.x, b.y, b.width, b.height))).put("turns", f.place.turns).put("byHand", f.byHand)
            },
        ),
    )

    companion object {
        /** How much two boxes must overlap to be the same face. */
        const val SAME_FACE = 0.25
        private const val MAX_ID = 1_000_000

        /** Faces from untrusted JSON: damaged ones are dropped, and a number comes only once. */
        internal fun parse(v: Any?): FaceRoster {
            val o = v as? JSONObject ?: return FaceRoster()
            val list = o.optJSONArray("faces") ?: return FaceRoster()
            val out = ArrayList<FaceRecord>()
            for (i in 0 until min(list.length(), 200)) {
                val f = list.optJSONObject(i) ?: continue
                val id = (f.opt("id") as? Number)?.toInt()?.takeIf { it in 1 until MAX_ID && out.none { r -> r.id == it } } ?: continue
                val a = f.optJSONArray("box")?.takeIf { it.length() == 4 } ?: continue
                val b = (0 until 4).map { (a.opt(it) as? Number)?.toDouble()?.takeIf(Double::isFinite) }
                if (b.any { it == null }) continue
                val box = FaceBox(b[0]!!, b[1]!!, b[2]!!, b[3]!!).inside() ?: continue
                val turns = (f.opt("turns") as? Number)?.toInt()?.takeIf { it in 0..3 } ?: 0
                out += FaceRecord(id, FacePlace(box, turns), f.opt("byHand") == true)
            }
            val next = (o.opt("next") as? Number)?.toInt()?.takeIf { it in 1 until MAX_ID } ?: 1
            return FaceRoster(out, max((out.maxOfOrNull { it.id } ?: 0) + 1, next))
        }
    }
}
