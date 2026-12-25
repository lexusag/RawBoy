package app.rawboy.camera.gallery

import android.content.ClipData
import android.content.ClipboardManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.share.WifiShareSession
import app.rawboy.camera.ui.CameraAccent
import app.rawboy.share.TransferPage
import app.rawboy.share.TransferRules
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import kotlinx.coroutines.delay

private val ShareBg = Color(0xFF121212)
private val ShareBar = Color(0xFF1C1C1E)
private val ShareAccent = CameraAccent
private val ShareMuted = Color(0xFF9A9AA2)
private val ShareDanger = Color(0xFFFF6B6B)

/**
 * Gallery › Select › Wi-Fi: the address and QR code of a read-only page that serves the [items] to any browser on the
 * same Wi-Fi (or the phone's hotspot). Sharing starts when the screen opens and stops when it closes.
 */
@Composable
fun WifiShareScreen(items: List<GalleryItemGroup>, onClose: () -> Unit) {
    BackHandler { onClose() }
    val context = LocalContext.current
    val session = remember { WifiShareSession(context.applicationContext) }
    DisposableEffect(session) {
        session.start(items)
        onDispose { session.close() }
    }
    val state by session.state.collectAsStateWithLifecycle()

    val view = LocalView.current
    DisposableEffect(view) {
        val previous = view.keepScreenOn
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = previous }
    }
    var copied by remember { mutableStateOf(false) }
    LaunchedEffect(copied) {
        if (copied) {
            delay(2000)
            copied = false
        }
    }
    fun copyAddress(url: String) {
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("RawBoy Camera address", url))
        copied = true
    }

    Column(Modifier.fillMaxSize().background(ShareBg).safeDrawingPadding()) {
        Row(
            Modifier.fillMaxWidth().background(ShareBar).padding(horizontal = 8.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = onClose) {
                Text(if (state.running) tr("Stop") else tr("Back"), color = Color.White, fontWeight = FontWeight.SemiBold)
            }
            Text(tr("Share over Wi-Fi"), color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        }
        Column(
            Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            val url = state.url
            if (url != null) {
                Text(
                    tr("Scan the code with the other device's camera, or open this address in its browser (same Wi-Fi, or the phone's hotspot):"),
                    color = Color.White,
                    fontSize = 14.sp,
                )
                QrCode(url, Modifier.size(220.dp))
                Row(
                    Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(10.dp))
                        .background(ShareBar)
                        .border(1.dp, Color(0xFF333338), RoundedCornerShape(10.dp))
                        .clickable { copyAddress(url) }
                        .padding(horizontal = 12.dp, vertical = 10.dp),
                    horizontalArrangement = Arrangement.SpaceBetween,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        TransferRules.displayUrl(url),
                        color = ShareAccent,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.weight(1f).padding(end = 10.dp),
                    )
                    Text(if (copied) tr("Copied") else tr("Copy"), color = Color.White, fontWeight = FontWeight.SemiBold)
                }
                Text(
                    "${tr("%s selected", state.itemCount)} · ${TransferPage.size(state.totalBytes)}",
                    color = Color.White,
                    fontFamily = FontFamily.Monospace,
                    fontSize = 13.sp,
                )
                if (state.currentFile != null) {
                    Text(
                        tr("Sending %s", state.currentFile!!) +
                            if (state.activeDownloads > 1) " (+${state.activeDownloads - 1})" else "",
                        color = Color.White,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 12.sp,
                    )
                    LinearProgressIndicator(
                        progress = { state.currentFraction },
                        modifier = Modifier.fillMaxWidth(),
                        color = ShareAccent,
                        trackColor = Color(0xFF2A2A2E),
                    )
                }
                if (state.sentBytes > 0) {
                    Text(tr("Sent so far: %s", TransferPage.size(state.sentBytes)), color = ShareMuted, fontSize = 12.sp)
                }
                Text(
                    tr("The screen stays awake while this screen is open. Sharing stops when you leave it, or after 10 minutes without use. Files are sent from where they are: nothing is copied, moved or deleted. Anyone on the same network who has the address can download them, so use a network you trust."),
                    color = ShareMuted,
                    fontSize = 12.sp,
                )
            } else {
                Text(
                    state.notice ?: tr("Starting…"),
                    color = if (state.notice != null) ShareDanger else ShareMuted,
                    fontSize = 14.sp,
                )
            }
        }
    }
}

/** Dark-on-white QR (scanners need the quiet zone and the contrast), drawn as squares. */
@Composable
private fun QrCode(text: String, modifier: Modifier = Modifier) {
    val matrix = remember(text) {
        QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.MARGIN to 0))
    }
    Canvas(modifier.clip(RoundedCornerShape(8.dp)).background(Color.White).padding(12.dp)) {
        val cell = size.minDimension / matrix.width
        for (y in 0 until matrix.height) for (x in 0 until matrix.width) {
            if (matrix[x, y]) drawRect(Color.Black, Offset(x * cell, y * cell), Size(cell + 0.5f, cell + 0.5f))
        }
    }
}
