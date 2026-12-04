package app.rawboy.auto

import org.json.JSONArray
import org.json.JSONObject

/**
 * What Auto keeps of its batch on disk so a killed process can pick the batch up again: which photos, and the look
 * picks per photo. Everything else (analysis, thumbnails, slider adjustments) is made again on restore.
 */
data class BatchSnapshot(val photos: List<Entry>) {
    data class Entry(
        val uri: String,
        val name: String,
        val date: String?,
        /** `LookMode` name. */
        val mode: String,
        val lookId: String,
        val filmLookId: String,
        val strength: Float,
        /** The user (or "Apply to all") chose the looks: keep them instead of the analysis's suggestions. */
        val looksApplied: Boolean,
    )

    fun toJson(): String = JSONObject().put("version", VERSION).put("photos", JSONArray().also { a ->
        photos.forEach { e ->
            a.put(
                JSONObject().put("uri", e.uri).put("name", e.name).put("date", e.date ?: JSONObject.NULL)
                    .put("mode", e.mode).put("look", e.lookId).put("film", e.filmLookId)
                    .put("strength", e.strength.toDouble()).put("applied", e.looksApplied),
            )
        }
    }).toString()

    companion object {
        const val VERSION = 1

        /** The snapshot in [json], or an empty one if it is missing or unreadable. */
        fun parse(json: String?): BatchSnapshot {
            if (json.isNullOrBlank()) return BatchSnapshot(emptyList())
            return runCatching {
                val root = JSONObject(json)
                if (root.optInt("version") != VERSION) return BatchSnapshot(emptyList())
                val a = root.getJSONArray("photos")
                val seen = HashSet<String>()
                BatchSnapshot(
                    (0 until a.length()).mapNotNull { i ->
                        val o = a.getJSONObject(i)
                        val uri = o.optString("uri")
                        if (uri.isEmpty() || !seen.add(uri)) return@mapNotNull null
                        Entry(
                            uri = uri,
                            name = o.optString("name"),
                            date = if (o.isNull("date")) null else o.optString("date"),
                            mode = o.optString("mode"),
                            lookId = o.optString("look"),
                            filmLookId = o.optString("film"),
                            strength = o.optDouble("strength", 100.0).toFloat(),
                            looksApplied = o.optBoolean("applied"),
                        )
                    },
                )
            }.getOrDefault(BatchSnapshot(emptyList()))
        }
    }
}
