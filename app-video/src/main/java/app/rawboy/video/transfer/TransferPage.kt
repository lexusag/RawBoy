package app.rawboy.video.transfer

import java.util.Locale

/** The page a browser shows: the takes and one download link per file. Plain HTML, no scripts, works offline. */
object TransferPage {
    fun index(takes: List<ShareTake>): String {
        val total = takes.sumOf { t -> t.files.sumOf { it.length } }
        val rows = if (takes.isEmpty()) {
            "<p class=note>No RAW takes on the phone yet.</p>"
        } else {
            takes.joinToString("\n") { t ->
                val links = t.files.joinToString("") { f ->
                    "<a href=\"f/${TransferServer.encode(t.title)}/${TransferServer.encode(f.name)}\" download>" +
                        "${esc(f.name)}<span>${size(f.length)}</span></a>"
                }
                "<section><h2>${esc(t.title)}</h2><p class=meta>${esc(t.subtitle)}</p><div class=files>$links</div></section>"
            }
        }
        return """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>RawBoy Video takes</title>
<style>
body{margin:0;background:#121212;color:#ececec;font:15px/1.45 system-ui,sans-serif;padding:24px;max-width:760px}
h1{font-size:20px;margin:0 0 4px}h2{font-size:16px;margin:0;font-family:ui-monospace,monospace}
p{margin:4px 0}.meta,.note,.foot{color:#9a9aa2}.foot{margin-top:28px;font-size:13px}
section{background:#1c1c1e;border:1px solid #333338;border-radius:12px;padding:14px;margin:14px 0}
.files{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}
a{color:#e8a33d;border:1px solid #333338;background:#26262a;border-radius:8px;padding:8px 12px;text-decoration:none;
font-family:ui-monospace,monospace;font-size:13px}a:hover{border-color:#e8a33d}a span{color:#9a9aa2;margin-left:10px}
</style></head><body>
<h1>RawBoy Video takes</h1>
<p class=meta>${takes.size} take${if (takes.size == 1) "" else "s"} · ${size(total)}. Click a file to download it.</p>
$rows
<p class=foot>Download the <b>.rbraw</b> and its <b>.wav</b> of a take (keep the names). Open them with Open RAW take… on
RawBoy Video's web page to play and export, or unpack them to CinemaDNG with tools/rbraw/unpack_cdng.py. This page only
reads: nothing on the phone is changed or deleted. Stop sharing on the phone when you are done.</p>
</body></html>"""
    }

    fun size(bytes: Long): String = when {
        bytes >= 1L shl 30 -> String.format(Locale.US, "%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0))
        bytes >= 1L shl 20 -> String.format(Locale.US, "%.1f MB", bytes / (1024.0 * 1024.0))
        else -> String.format(Locale.US, "%.1f KB", bytes / 1024.0)
    }

    private fun esc(s: String) = s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")
}
