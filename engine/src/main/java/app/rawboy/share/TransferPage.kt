package app.rawboy.share

import java.util.Locale

/** The page a browser shows: the takes, ZIP downloads (one take or all), and one download link per file. Plain HTML, no scripts, works offline. */
object TransferPage {
    /** What differs between the apps: the page title, the word for one entry, and the closing paragraph (HTML). */
    data class Text(
        val title: String,
        val noun: String,
        val nounPlural: String,
        val empty: String,
        val footer: String,
    ) {
        companion object {
            val VIDEO = Text(
                title = "RawBoy Video takes",
                noun = "take",
                nounPlural = "takes",
                empty = "No RAW takes on the phone yet.",
                footer = """Download a take's <b>.zip</b> (uncompressed, streams at full Wi-Fi speed) or its <b>.rbraw</b> and <b>.wav</b>
separately (keep the names). Open them with Open RAW take… on RawBoy Video's web page to play and export, or unpack them
to CinemaDNG with tools/rbraw/unpack_cdng.py. This page only reads: nothing on the phone is changed or deleted. Stop sharing
on the phone when you are done.""",
            )
            val CAMERA = Text(
                title = "RawBoy Camera shots",
                noun = "shot",
                nounPlural = "shots",
                empty = "Nothing selected.",
                footer = "Download a shot's <b>.zip</b> (uncompressed, streams at full Wi-Fi speed) or its files separately. " +
                    "This page only reads: nothing on the phone is changed or deleted. Stop sharing on the phone when you are done.",
            )
        }
    }

    fun index(takes: List<ShareTake>, text: Text = Text.VIDEO): String {
        val total = takes.sumOf { t -> t.files.sumOf { it.length } }
        val allZip = if (takes.isNotEmpty()) {
            "<a class=all href=\"${TransferServer.ALL_ZIP_NAME}\" download=\"${TransferServer.ALL_ZIP_DOWNLOAD_NAME}\">" +
                "Download all (.zip)<span>${size(total)}</span></a>"
        } else ""
        val rows = if (takes.isEmpty()) {
            "<p class=note>${esc(text.empty)}</p>"
        } else {
            takes.joinToString("\n") { t ->
                val takeTotal = t.files.sumOf { it.length }
                val zipHref = "z/${TransferServer.encode(t.title)}.zip"
                val links = t.files.joinToString("") { f ->
                    "<a href=\"f/${TransferServer.encode(t.title)}/${TransferServer.encode(f.name)}\" download>" +
                        "${esc(f.name)}<span>${size(f.length)}</span></a>"
                }
                "<section><div class=head><div><h2>${esc(t.title)}</h2><p class=meta>${esc(t.subtitle)}</p></div>" +
                    "<a class=zip href=\"$zipHref\" download>Download .zip<span>${size(takeTotal)}</span></a></div>" +
                    "<div class=files>$links</div></section>"
            }
        }
        return """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>${esc(text.title)}</title>
<style>
body{margin:0;background:#121212;color:#ececec;font:15px/1.45 system-ui,sans-serif;padding:24px;max-width:760px}
h1{font-size:20px;margin:0 0 4px}h2{font-size:16px;margin:0;font-family:ui-monospace,monospace}
p{margin:4px 0}.meta,.note,.foot{color:#9a9aa2}.foot{margin-top:28px;font-size:13px}
.top{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px;margin-bottom:8px}
section{background:#1c1c1e;border:1px solid #333338;border-radius:12px;padding:14px;margin:14px 0}
.head{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:10px}
.files{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}
a{color:#e8a33d;border:1px solid #333338;background:#26262a;border-radius:8px;padding:8px 12px;text-decoration:none;
font-family:ui-monospace,monospace;font-size:13px;white-space:nowrap}a:hover{border-color:#e8a33d}a span{color:#9a9aa2;margin-left:10px}
a.all{background:#e8a33d;color:#121212;border-color:#e8a33d;font-family:system-ui,sans-serif;font-weight:600}
a.all span{color:#3a280a;font-weight:500}a.all:hover{filter:brightness(1.08)}
a.zip{font-family:system-ui,sans-serif;font-weight:600;border-color:#5a4320}
</style></head><body>
<div class=top><div><h1>${esc(text.title)}</h1>
<p class=meta>${takes.size} ${if (takes.size == 1) text.noun else text.nounPlural} · ${size(total)}. Download a ZIP or individual files.</p></div>$allZip</div>
$rows
<p class=foot>${text.footer}</p>
</body></html>"""
    }

    fun size(bytes: Long): String = when {
        bytes >= 1L shl 30 -> String.format(Locale.US, "%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0))
        bytes >= 1L shl 20 -> String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
        else -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    }

    private fun esc(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
}
