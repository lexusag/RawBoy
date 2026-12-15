package app.rawboy.video.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog

/** Visual role of an [ActionButton], matching DESIGN.md ("one amber thing per decision"). */
enum class ActionTone {
    PRIMARY,
    SECONDARY,
    DESTRUCTIVE,
    GHOST,
}

/**
 * Selectable option chip for segmented/choice rows (lens, shutter, ISO, film stock, format).
 * Maintains a comfortable 36 dp minimum height for reliable touch hits while staying dense.
 */
@Composable
fun CompactChip(
    label: String,
    selected: Boolean,
    enabled: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    showDot: Boolean = false,
    warning: Boolean = false,
    horizontalPadding: Dp = 11.dp,
) {
    val bg = when {
        selected -> VideoColors.SafelightAmber
        warning -> VideoColors.SubtleAmber
        else -> VideoColors.GraphiteRaised
    }
    val borderColor = when {
        selected -> VideoColors.SafelightAmber
        warning -> VideoColors.SafelightAmber
        else -> VideoColors.Hairline
    }
    val fg = when {
        selected -> VideoColors.AmberInk
        warning -> VideoColors.SafelightAmber
        !enabled -> VideoColors.AshMuted
        else -> VideoColors.PaperWhite
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
        modifier = modifier
            .defaultMinSize(minHeight = 36.dp)
            .clip(RoundedCornerShape(6.dp))
            .background(bg)
            .border(1.dp, borderColor, RoundedCornerShape(6.dp))
            .alpha(if (enabled || selected) 1f else 0.55f)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = horizontalPadding, vertical = 7.dp),
    ) {
        Text(
            text = label,
            color = fg,
            fontSize = 12.sp,
            fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (showDot && !selected) {
            Spacer(Modifier.width(5.dp))
            Box(
                modifier = Modifier
                    .size(5.dp)
                    .clip(CircleShape)
                    .background(VideoColors.SafelightAmber),
            )
        }
    }
}

/**
 * Action button styled per DESIGN.md (`8.dp` radius, `40.dp` minimum height).
 * Use [ActionTone.PRIMARY] for the single primary action in an area, [ActionTone.DESTRUCTIVE]
 * for irreversible actions like Delete, and [ActionTone.SECONDARY] / [ActionTone.GHOST] elsewhere.
 */
@Composable
fun ActionButton(
    label: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    tone: ActionTone = ActionTone.SECONDARY,
    enabled: Boolean = true,
    icon: ImageVector? = null,
) {
    val bg = when (tone) {
        ActionTone.PRIMARY -> VideoColors.SafelightAmber
        ActionTone.SECONDARY -> VideoColors.GraphiteRaised
        ActionTone.DESTRUCTIVE -> VideoColors.GraphiteRaised
        ActionTone.GHOST -> Color.Transparent
    }
    val borderColor = when (tone) {
        ActionTone.PRIMARY -> VideoColors.SafelightAmber
        ActionTone.SECONDARY -> VideoColors.Hairline
        ActionTone.DESTRUCTIVE -> VideoColors.WarningRed.copy(alpha = 0.65f)
        ActionTone.GHOST -> Color.Transparent
    }
    val fg = when {
        !enabled -> VideoColors.AshMuted
        tone == ActionTone.PRIMARY -> VideoColors.AmberInk
        tone == ActionTone.DESTRUCTIVE -> VideoColors.WarningRed
        tone == ActionTone.GHOST -> VideoColors.SafelightAmber
        else -> VideoColors.PaperWhite
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center,
        modifier = modifier
            .defaultMinSize(minHeight = 40.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(if (enabled) bg else bg.copy(alpha = 0.5f))
            .then(
                if (borderColor != Color.Transparent) {
                    Modifier.border(1.dp, if (enabled) borderColor else VideoColors.Hairline, RoundedCornerShape(8.dp))
                } else {
                    Modifier
                },
            )
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
            .padding(horizontal = 13.dp, vertical = 8.dp),
    ) {
        if (icon != null) {
            Icon(
                imageVector = icon,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(16.dp),
            )
            Spacer(Modifier.width(6.dp))
        }
        Text(
            text = label,
            color = fg,
            fontSize = 13.sp,
            fontWeight = if (tone == ActionTone.PRIMARY) FontWeight.Bold else FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Compact square icon button (40 dp visual / clickable) for top bars and transport controls. */
@Composable
fun SmallIconButton(
    icon: ImageVector,
    contentDescription: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    active: Boolean = false,
    enabled: Boolean = true,
) {
    val bg = if (active) VideoColors.SafelightAmber else VideoColors.GraphiteRaised
    val border = if (active) VideoColors.SafelightAmber else VideoColors.Hairline
    val tint = when {
        !enabled -> VideoColors.AshMuted
        active -> VideoColors.AmberInk
        else -> VideoColors.PaperWhite
    }
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(40.dp)
            .clip(RoundedCornerShape(8.dp))
            .background(bg)
            .border(1.dp, border, RoundedCornerShape(8.dp))
            .alpha(if (enabled) 1f else 0.5f)
            .clickable(enabled = enabled, role = Role.Button, onClick = onClick),
    ) {
        Icon(
            imageVector = icon,
            contentDescription = contentDescription,
            tint = tint,
            modifier = Modifier.size(18.dp),
        )
    }
}

/** Translucent dark HUD pill laid over the viewfinder; pass [onClick] to make it interactive. */
@Composable
fun HudPill(
    text: String,
    accent: Boolean,
    modifier: Modifier = Modifier,
    subtext: String? = null,
    subtextAccent: Boolean = false,
    onClick: (() -> Unit)? = null,
) {
    val shape = RoundedCornerShape(6.dp)
    Column(
        modifier = modifier
            .clip(shape)
            .background(VideoColors.Scrim)
            .border(1.dp, if (accent) VideoColors.SafelightAmber else VideoColors.Hairline, shape)
            .then(if (onClick != null) Modifier.clickable(role = Role.Button, onClick = onClick) else Modifier)
            .padding(horizontal = 9.dp, vertical = 5.dp),
        verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        Text(
            text = text,
            color = if (accent) VideoColors.SafelightAmber else VideoColors.PaperWhite,
            fontFamily = FontFamily.Monospace,
            fontSize = 11.sp,
            fontWeight = if (accent) FontWeight.SemiBold else FontWeight.Normal,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        if (subtext != null) {
            Text(
                text = subtext,
                color = if (subtextAccent) VideoColors.SafelightAmber else VideoColors.AshMuted,
                fontFamily = FontFamily.Monospace,
                fontSize = 11.sp,
                fontWeight = if (subtextAccent) FontWeight.SemiBold else FontWeight.Normal,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
    }
}

/** Confirmation dialog for destructive actions (e.g. deleting a RAW take). */
@Composable
fun ConfirmDeleteDialog(
    title: String,
    message: String,
    confirmLabel: String = "Delete",
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
) {
    Dialog(onDismissRequest = onDismiss) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(VideoColors.GraphiteSurface)
                .border(1.dp, VideoColors.Hairline, RoundedCornerShape(12.dp))
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(
                text = title,
                color = VideoColors.PaperWhite,
                fontSize = 17.sp,
                fontWeight = FontWeight.SemiBold,
            )
            Text(
                text = message,
                color = VideoColors.AshMuted,
                fontSize = 13.sp,
                lineHeight = 19.sp,
            )
            HorizontalDivider(color = VideoColors.Hairline)
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End),
            ) {
                ActionButton(label = "Cancel", tone = ActionTone.GHOST, onClick = onDismiss)
                ActionButton(label = confirmLabel, tone = ActionTone.DESTRUCTIVE, onClick = onConfirm)
            }
        }
    }
}

/** Material vector icons not bundled in `material-icons-core` (Apache 2.0 paths). */
object VideoIcons {
    val Pause: ImageVector by lazy {
        ImageVector.Builder("Pause", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes("M6,19h4V5H6v14zM14,5v14h4V5h-4z"),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    /** Material "flashlight_on" (Apache 2.0). */
    val Torch: ImageVector by lazy {
        ImageVector.Builder("Torch", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes(
                    "M6,2h12v3H6V2zM6,7v1l2,3v11h8V11l2-3V7H6zM12,15.5c-0.83,0-1.5-0.67-1.5-1.5s0.67-1.5,1.5-1.5s1.5,0.67,1.5,1.5S12.83,15.5,12,15.5z",
                ),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    val GridOn: ImageVector by lazy {
        ImageVector.Builder("GridOn", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes(
                    "M20,2H4C2.9,2 2,2.9 2,4v16c0,1.1 0.9,2 2,2h16c1.1,0 2,-0.9 2,-2V4C22,2.9 21.1,2 20,2z" +
                        "M8,20H4v-4h4V20zM8,14H4v-4h4V14zM8,8H4V4h4V8z" +
                        "M14,20h-4v-4h4V20zM14,14h-4v-4h4V14zM14,8h-4V4h4V8z" +
                        "M20,20h-4v-4h4V20zM20,14h-4v-4h4V14zM20,8h-4V4h4V8z",
                ),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    val SkipPrevious: ImageVector by lazy {
        ImageVector.Builder("SkipPrevious", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes("M6,6h2v12H6zM9.5,12l8.5,6V6z"),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    val SkipNext: ImageVector by lazy {
        ImageVector.Builder("SkipNext", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes("M6,18l8.5,-6L6,6v12zM16,6v12h2V6h-2z"),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    val Speed: ImageVector by lazy {
        ImageVector.Builder("Speed", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes(
                    "M20.38,8.57l-1.23,1.85a8,8 0,0 1,-0.22 7.58H5.07A8,8 0,0 1,15.58 6.85l1.85,-1.23A10,10 0,0 0,3.35 19a2,2 0,0 0,1.72 1h13.85a2,2 0,0 0,1.74,-1 10,10 0,0 0,-0.27,-10.44z" +
                        "M10.59,15.41a2,2 0,0 0,2.83 0l5.66,-8.49l-8.49,5.66a2,2 0,0 0,0 2.83z",
                ),
                fill = SolidColor(Color.Black),
            )
            .build()
    }

    /** Material "content_copy" (Apache 2.0). */
    val ContentCopy: ImageVector by lazy {
        ImageVector.Builder("ContentCopy", 24.dp, 24.dp, 24f, 24f)
            .addPath(
                pathData = addPathNodes(
                    "M16,1H4C2.9,1 2,1.9 2,3v14h2V3h12V1z" +
                        "M19,5H8C6.9,5 6,5.9 6,7v14c0,1.1 0.9,2 2,2h11c1.1,0 2,-0.9 2,-2V7C21,5.9 20.1,5 19,5z" +
                        "M19,21H8V7h11V21z",
                ),
                fill = SolidColor(Color.Black),
            )
            .build()
    }
}
