@file:OptIn(ExperimentalMaterial3Api::class)

package app.rawboy.ui

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.rawboy.develop.HealMode
import app.rawboy.develop.HealSpot
import app.rawboy.develop.HealSpots
import java.util.Locale
import kotlin.math.roundToInt

enum class HealPinVisibility { AUTO, ALWAYS, HIDDEN }

enum class RetouchCheckMode {
    OFF, SPOTS, TONE, CHROMA;

    fun shaderCode(spotSensitivity: Float): Int = when (this) {
        OFF -> 0
        SPOTS -> -10 - spotSensitivity.coerceIn(0f, 100f).roundToInt()
        TONE -> -2
        CHROMA -> -3
    }
}

/** What new healing strokes start with when no existing spot is selected. */
data class HealBrush(
    val radius: Float = 0.008f,
    val feather: Float = HealSpots.DEFAULT_FEATHER,
    val opacity: Float = HealSpots.DEFAULT_OPACITY,
    val mode: HealMode = HealSpots.DEFAULT_MODE,
    /** New strokes sample from a manual source instead of smart auto-source. */
    val chooseSource: Boolean = false,
    /** Where a new stroke's source lies relative to its start (image fractions), when [chooseSource]. */
    val offsetX: Float = 0.04f,
    val offsetY: Float = 0f,
    /** Absolute source point picked via Pick source (used to derive offset on the next stroke start). */
    val pickedSource: Pair<Float, Float>? = null,
)

class HealPanelActions(
    val onSelect: (String?) -> Unit,
    val onBrush: (HealBrush) -> Unit,
    val onPinVisibility: (HealPinVisibility) -> Unit,
    val onCheckMode: (RetouchCheckMode) -> Unit,
    val onSpotSensitivity: (Float) -> Unit,
    val onTogglePickSource: () -> Unit,
    val onUpdate: (String, Boolean, (HealSpot) -> HealSpot) -> Unit,
    val onRemove: (String) -> Unit,
    val onClear: () -> Unit,
    val onToggleZoom: () -> Unit,
    val onDone: () -> Unit,
)

/**
 * Professional Healing & Clone panel (port of web's HealPanel & iOS's HealPanel): supports Heal (seamless Poisson),
 * Clone (edge-safe feathered copy), and Spot modes, opacity, live selected-spot editing, touch Pick source,
 * pin visibility, and visual check overlays (Visualize Spots, Tone Check, Colour Check).
 */
@Composable
fun HealPanel(
    spots: List<HealSpot>,
    selectedId: String?,
    brush: HealBrush,
    resolvedSources: Map<String, Pair<Float, Float>>,
    pinVisibility: HealPinVisibility,
    checkMode: RetouchCheckMode,
    spotSensitivity: Float,
    pickingSource: Boolean,
    working: Boolean,
    zoomed: Boolean,
    actions: HealPanelActions,
    modifier: Modifier = Modifier,
) {
    val spotIndex = spots.indexOfFirst { it.id == selectedId }.takeIf { it >= 0 }
    val spot = spotIndex?.let { spots[it] }
    val mode = spot?.mode ?: brush.mode
    val radius = spot?.radius ?: brush.radius
    val feather = spot?.feather ?: brush.feather
    val opacity = spot?.opacity ?: brush.opacity
    val chooseSource = spot?.let { it.source != null } ?: brush.chooseSource
    val resolved = spot?.let { resolvedSources[it.id] }

    Column(modifier) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(start = 16.dp, end = 4.dp)) {
            Text("Heal & Clone", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            TextButton(onClick = actions.onToggleZoom) { Text(if (zoomed) "Fit" else "100%") }
            TextButton(onClick = actions.onDone) { Text("Done") }
        }
        Column(
            Modifier
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 4.dp),
        ) {
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                val modes = HealMode.entries
                modes.forEachIndexed { i, m ->
                    SegmentedButton(
                        selected = mode == m,
                        onClick = {
                            actions.onBrush(brush.copy(mode = m, chooseSource = if (m == HealMode.CLONE) true else brush.chooseSource))
                            if (spot != null) actions.onUpdate(spot.id, true) { it.copy(mode = m) }
                        },
                        shape = SegmentedButtonDefaults.itemShape(i, modes.size),
                        modifier = Modifier.height(36.dp),
                        label = { Text(m.label, style = MaterialTheme.typography.labelMedium) },
                    )
                }
            }

            if (spotIndex != null && spot != null) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                    Text(
                        "Editing ${if (spot.path.isEmpty()) "Spot" else "Stroke"} ${spotIndex + 1}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { actions.onSelect(null) }) { Text("New stroke") }
                }
            }

            ParamSlider(
                label = "Size",
                value = HealSpots.sizeValue(radius),
                range = 0f..100f,
                default = HealSpots.sizeValue(0.008f),
                format = { v -> String.format(Locale.ROOT, "%.1f%%", HealSpots.sizeRadius(v) * 200f) },
            ) { v ->
                val r = HealSpots.sizeRadius(v)
                actions.onBrush(brush.copy(radius = r))
                if (spot != null) actions.onUpdate(spot.id, false) { it.copy(radius = r) }
            }
            ParamSlider(
                label = "Feather",
                value = feather,
                range = 0f..100f,
                default = HealSpots.DEFAULT_FEATHER,
                format = ::formatPlain,
            ) { v ->
                actions.onBrush(brush.copy(feather = v))
                if (spot != null) actions.onUpdate(spot.id, false) { it.copy(feather = v) }
            }
            ParamSlider(
                label = "Opacity",
                value = opacity,
                range = 5f..100f,
                default = HealSpots.DEFAULT_OPACITY,
                format = { "${it.roundToInt()}%" },
            ) { v ->
                actions.onBrush(brush.copy(opacity = v))
                if (spot != null) actions.onUpdate(spot.id, false) { it.copy(opacity = v) }
            }

            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                val options = listOf(false to "Auto source", true to "Manual source")
                options.forEachIndexed { i, (manual, label) ->
                    SegmentedButton(
                        selected = chooseSource == manual,
                        onClick = {
                            actions.onBrush(brush.copy(chooseSource = manual))
                            if (spot != null) {
                                val fallback = resolved?.let { listOf(it.first, it.second) }
                                    ?: listOf((spot.x + brush.offsetX).coerceIn(0f, 1f), (spot.y + brush.offsetY).coerceIn(0f, 1f))
                                actions.onUpdate(spot.id, true) { it.copy(source = if (manual) fallback else null) }
                            }
                        },
                        shape = SegmentedButtonDefaults.itemShape(i, options.size),
                        modifier = Modifier.height(36.dp),
                        label = { Text(label, style = MaterialTheme.typography.labelMedium) },
                    )
                }
            }

            Row(
                Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                FilterChip(
                    selected = pickingSource,
                    onClick = actions.onTogglePickSource,
                    label = { Text(if (pickingSource) "Tap photo to pick source" else "Pick source") },
                )
                if (spot != null && spot.source == null && resolved != null) {
                    OutlinedButton(onClick = {
                        actions.onBrush(
                            brush.copy(
                                chooseSource = true,
                                offsetX = resolved.first - spot.x,
                                offsetY = resolved.second - spot.y,
                                pickedSource = null,
                            ),
                        )
                        actions.onUpdate(spot.id, true) { it.copy(source = listOf(resolved.first, resolved.second)) }
                    }) {
                        Text("Nudge auto source")
                    }
                }
            }

            Text(
                "Check view",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 6.dp),
            )
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                val checks = listOf(
                    RetouchCheckMode.OFF to "Off",
                    RetouchCheckMode.SPOTS to "Spots",
                    RetouchCheckMode.TONE to "Tone",
                    RetouchCheckMode.CHROMA to "Colour",
                )
                checks.forEachIndexed { i, (c, label) ->
                    SegmentedButton(
                        selected = checkMode == c,
                        onClick = { actions.onCheckMode(c) },
                        shape = SegmentedButtonDefaults.itemShape(i, checks.size),
                        modifier = Modifier.height(36.dp),
                        label = { Text(label, style = MaterialTheme.typography.labelMedium) },
                    )
                }
            }
            if (checkMode == RetouchCheckMode.SPOTS) {
                ParamSlider("Spot sensitivity", spotSensitivity, 0f..100f, 55f, ::formatPlain, onChange = actions.onSpotSensitivity)
            }

            Text(
                "Pins",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = 4.dp),
            )
            SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth().padding(vertical = 4.dp)) {
                val pins = listOf(
                    HealPinVisibility.AUTO to "Auto",
                    HealPinVisibility.ALWAYS to "Always",
                    HealPinVisibility.HIDDEN to "Hidden",
                )
                pins.forEachIndexed { i, (p, label) ->
                    SegmentedButton(
                        selected = pinVisibility == p,
                        onClick = { actions.onPinVisibility(p) },
                        shape = SegmentedButtonDefaults.itemShape(i, pins.size),
                        modifier = Modifier.height(36.dp),
                        label = { Text(label, style = MaterialTheme.typography.labelMedium) },
                    )
                }
            }

            if (working) {
                HealNote("Updating…")
            }
            if (spots.size >= HealSpots.MAX_SPOTS) {
                HealNote("Limit of ${HealSpots.MAX_SPOTS} strokes reached; delete one to add another.")
            }

            if (spots.isEmpty()) {
                HealNote(
                    modeHint(mode) + " Tap or drag on the photo to heal. Use Pick source to sample a donor point, and pinch to zoom in.",
                )
            } else {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(top = 4.dp)) {
                    Text(
                        "${spots.size} ${if (spots.size == 1) "stroke" else "strokes"}",
                        style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = actions.onClear) { Text("Clear all") }
                }
                spots.forEachIndexed { i, s ->
                    SpotRow(
                        spot = s,
                        index = i,
                        selected = s.id == selectedId,
                        onSelect = { actions.onSelect(if (s.id == selectedId) null else s.id) },
                        onRemove = { actions.onRemove(s.id) },
                    )
                }
                HealNote(
                    "Tap any pin to select or drag it, drag its dashed source circle to adjust the donor, or use Pick source to sample a new donor point.",
                )
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

private fun modeHint(m: HealMode): String = when (m) {
    HealMode.HEAL -> "Seamless Poisson clone: preserves donor texture and shading while matching surrounding tone."
    HealMode.CLONE -> "Direct feathered copy: exact pixels, zero edge bleed near eyelids, jawlines, or collars."
    HealMode.SPOT -> "Smooth tone fill + donor micro-texture: ideal for isolated blemishes on even skin."
    HealMode.RELIEF -> "Flattens a raised bump's highlight and shadow under side light, keeping colour and fine texture."
}

@Composable
private fun SpotRow(spot: HealSpot, index: Int, selected: Boolean, onSelect: () -> Unit, onRemove: () -> Unit) {
    val op = if (spot.opacity < 99.5f) " · ${spot.opacity.roundToInt()}%" else ""
    val border = if (selected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.outlineVariant
    val bg = if (selected) MaterialTheme.colorScheme.primary.copy(alpha = 0.16f) else MaterialTheme.colorScheme.surface
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = bg,
        border = BorderStroke(1.dp, border),
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 2.dp)
            .clickable(onClick = onSelect),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(start = 10.dp, end = 2.dp, top = 4.dp, bottom = 4.dp),
        ) {
            Column(Modifier.weight(1f)) {
                Text(
                    "${spot.mode.label} · ${if (spot.path.isEmpty()) "Spot" else "Stroke"} ${index + 1}",
                    style = MaterialTheme.typography.bodyMedium,
                )
                Text(
                    "${if (spot.source != null) "Manual" else "Auto"} · ${String.format(Locale.ROOT, "%.1f%%", spot.radius * 200f)}$op",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            IconButton(onClick = onRemove, modifier = Modifier.size(36.dp)) {
                Icon(Icons.Default.Close, contentDescription = "Delete", modifier = Modifier.size(18.dp))
            }
        }
    }
}

@Composable
private fun HealNote(text: String) {
    Text(
        text,
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(top = 4.dp),
    )
}
