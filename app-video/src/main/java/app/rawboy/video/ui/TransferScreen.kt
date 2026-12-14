package app.rawboy.video.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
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
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.video.transfer.TransferPage
import app.rawboy.video.transfer.TransferSession
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter

/**
 * Send to PC: the address (and QR code) of the read-only page that lists the RAW takes. The takes are served from
 * where they are, so no storage is used; sharing stops when this screen is left.
 */
@Composable
fun TransferScreen(state: TransferSession.State, onBack: () -> Unit) {
    BackHandler { onBack() }
    Surface(color = VideoColors.InkBlack, modifier = Modifier.fillMaxSize()) {
        Column(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .background(VideoColors.GraphiteSurface)
                    .padding(horizontal = 12.dp, vertical = 10.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                ActionButton(
                    label = if (state.running) "Stop" else "Back",
                    icon = Icons.AutoMirrored.Filled.ArrowBack,
                    tone = ActionTone.SECONDARY,
                    onClick = onBack,
                )
                Text("Send to PC", color = VideoColors.PaperWhite, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            }
            HorizontalDivider(color = VideoColors.Hairline, thickness = 1.dp)

            Column(
                modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (state.url != null) {
                    Text(
                        "On the PC, open this address in a browser (same Wi-Fi, or the phone's hotspot):",
                        color = VideoColors.PaperWhite,
                        fontSize = 14.sp,
                    )
                    Text(
                        state.url,
                        color = VideoColors.SafelightAmber,
                        fontFamily = FontFamily.Monospace,
                        fontSize = 17.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    QrCode(state.url, modifier = Modifier.size(200.dp))
                    Text(
                        "Or scan the code with another device to get the address (for example to send it to the PC).",
                        color = VideoColors.AshMuted,
                        fontSize = 12.sp,
                    )
                    val summary = "${state.takeCount} take${if (state.takeCount == 1) "" else "s"} · " +
                        TransferPage.size(state.totalBytes)
                    Text(summary, color = VideoColors.PaperWhite, fontFamily = FontFamily.Monospace, fontSize = 13.sp)
                    if (state.currentFile != null) {
                        Text(
                            "Sending ${state.currentFile}" +
                                if (state.activeDownloads > 1) " (+${state.activeDownloads - 1} more)" else "",
                            color = VideoColors.PaperWhite,
                            fontFamily = FontFamily.Monospace,
                            fontSize = 12.sp,
                        )
                        LinearProgressIndicator(
                            progress = { state.currentFraction },
                            modifier = Modifier.fillMaxWidth(),
                            color = VideoColors.SafelightAmber,
                            trackColor = VideoColors.GraphiteRaised,
                        )
                    }
                    if (state.sentBytes > 0) {
                        Text("Sent so far: ${TransferPage.size(state.sentBytes)}", color = VideoColors.AshMuted, fontSize = 12.sp)
                    }
                    Text(
                        "Keep this screen open while files download; sharing stops when you leave it, or after 10 minutes " +
                            "without use. Takes are sent from where they are: nothing is copied, moved or deleted on the phone. " +
                            "Anyone on the same network who has the address can download, so use a network you trust.",
                        color = VideoColors.AshMuted,
                        fontSize = 12.sp,
                    )
                } else {
                    Text(
                        state.notice ?: "Starting…",
                        color = if (state.notice != null) VideoColors.WarningRed else VideoColors.AshMuted,
                        fontSize = 14.sp,
                    )
                }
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
    Canvas(modifier = modifier.clip(RoundedCornerShape(8.dp)).background(Color.White).padding(12.dp)) {
        val cell = size.minDimension / matrix.width
        for (y in 0 until matrix.height) for (x in 0 until matrix.width) {
            if (matrix[x, y]) drawRect(Color.Black, Offset(x * cell, y * cell), Size(cell + 0.5f, cell + 0.5f))
        }
    }
}
