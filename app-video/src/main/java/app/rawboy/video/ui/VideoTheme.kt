package app.rawboy.video.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

/** Darkroom Bench palette matching DESIGN.md. */
object VideoColors {
    val InkBlack = Color(0xFF121212)
    val GraphiteSurface = Color(0xFF1C1C1E)
    val GraphiteRaised = Color(0xFF26262A)
    val Hairline = Color(0xFF333338)
    val PaperWhite = Color(0xFFECECEC)
    val AshMuted = Color(0xFF9A9AA2)
    val SafelightAmber = Color(0xFFE8A33D)
    val AmberInk = Color(0xFF1A1206)
    val RecordRed = Color(0xFFFF5252)
    val WarningRed = Color(0xFFFF6B6B)
    val HealthyGreen = Color(0xFF6FCF73)
    val Scrim = Color(0xCC121212)
    val SubtleAmber = Color(0x29E8A33D)
}

private val RawBoyVideoColorScheme = darkColorScheme(
    primary = VideoColors.SafelightAmber,
    onPrimary = VideoColors.AmberInk,
    background = VideoColors.InkBlack,
    onBackground = VideoColors.PaperWhite,
    surface = VideoColors.GraphiteSurface,
    onSurface = VideoColors.PaperWhite,
    surfaceVariant = VideoColors.GraphiteRaised,
    // Neutral graphite for sheets, menus and dialogs (Help, Licences): M3's own dark containers are violet-tinted.
    surfaceContainerLowest = VideoColors.InkBlack,
    surfaceContainerLow = VideoColors.GraphiteSurface,
    surfaceContainer = VideoColors.GraphiteSurface,
    surfaceContainerHigh = VideoColors.GraphiteRaised,
    surfaceContainerHighest = VideoColors.GraphiteRaised,
    surfaceBright = VideoColors.GraphiteRaised,
    surfaceDim = VideoColors.InkBlack,
    surfaceTint = VideoColors.GraphiteSurface,
    onSurfaceVariant = VideoColors.AshMuted,
    outline = VideoColors.Hairline,
    error = VideoColors.WarningRed,
)

@Composable
fun RawBoyVideoTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = RawBoyVideoColorScheme,
        content = content,
    )
}
