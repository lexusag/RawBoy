package app.rawboy.camera.share

/** Pure naming rules for the Wi-Fi share page (JVM-tested). */
object WifiShareRules {
    /**
     * One page title per item, from the primary file's name without its extension. The server finds an item by its
     * title, so duplicates (the same name in two folders) get ` (2)`, ` (3)`… and a blank name becomes `item`.
     */
    fun titles(displayNames: List<String>): List<String> {
        val used = HashSet<String>(displayNames.size)
        return displayNames.map { raw ->
            val base = raw.substringBeforeLast('.', raw).trim().ifEmpty { "item" }
            var title = base
            var n = 1
            while (!used.add(title)) {
                n++
                title = "$base ($n)"
            }
            title
        }
    }

    /** A file name unique among [used] (the server finds a file by name within its item), `/` and `\` replaced. */
    fun uniqueName(displayName: String, used: MutableSet<String>): String {
        val clean = displayName.replace('/', '_').replace('\\', '_').ifBlank { "file" }
        var name = clean
        var n = 1
        while (!used.add(name)) {
            n++
            val dot = clean.lastIndexOf('.')
            name = if (dot > 0) "${clean.substring(0, dot)}-$n${clean.substring(dot)}" else "$clean-$n"
        }
        return name
    }
}
