@file:OptIn(ExperimentalMaterial3Api::class)

package app.rawboy.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.PrimaryTabRow
import androidx.compose.material3.Tab
import androidx.compose.material3.Text
import androidx.compose.foundation.selection.selectable
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.material3.OutlinedTextField
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.size
import androidx.compose.ui.semantics.Role
import androidx.compose.material3.Switch
import androidx.compose.material3.TextButton
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.width
import androidx.compose.ui.text.style.TextAlign
import app.rawboy.lens.LensInfo
import app.rawboy.lut.LutEntry
import app.rawboy.lut.LutLibrary
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import app.rawboy.color.ChannelOrder
import app.rawboy.color.PrimariesSlider
import app.rawboy.color.PrimariesTrack
import app.rawboy.color.WhiteBalance
import app.rawboy.develop.AnamorphicColor
import app.rawboy.develop.CropAspect
import app.rawboy.develop.ExtendSides
import app.rawboy.develop.DevelopParams
import app.rawboy.develop.ToneMapper
import app.rawboy.auto.looks.FilmLooks
import app.rawboy.auto.looks.LookGroup
import app.rawboy.auto.looks.Looks
import app.rawboy.develop.crop
import app.rawboy.session.BlemishState
import app.rawboy.session.SkinState
import app.rawboy.view.CompactSlider
import app.rawboy.view.ExtendChips
import app.rawboy.view.LookDropdown
import java.util.Locale
import kotlin.math.ln
import kotlin.math.pow
import kotlin.math.roundToInt

@Composable
fun ControlsPanel(
    params: DevelopParams,
    defaults: DevelopParams,
    onChange: (DevelopParams) -> Unit,
    luts: LutLibrary,
    lutLoading: Boolean,
    onSelectLut: (String?) -> Unit,
    filmLoading: Boolean,
    onToneMapper: (ToneMapper) -> Unit,
    onFilm: () -> Unit,
    onSelectFilm: (String) -> Unit,
    onLutsTabShown: () -> Unit,
    onChooseLutFolder: () -> Unit,
    lens: LensInfo,
    skin: SkinState,
    blemish: BlemishState,
    retouchWorking: Boolean = false,
    retouchReady: Boolean = false,
    retouchFailed: Boolean = false,
    portraitCheckView: Int = 0,
    onPortraitCheckView: (Int) -> Unit = {},
    modifier: Modifier = Modifier,
    /** The photo has a portrait depth map (a RawBoy Camera DNG saved with Save depth map): Portrait blur is offered. */
    hasDepthMap: Boolean = false,
    /** White balance picker armed: the next tap on the photo sets temperature and tint. */
    pickingWhite: Boolean = false,
    onPickWhite: () -> Unit = {},
    /** Auto white balance armed: draggable extendable rectangle sets temperature and tint. */
    autoWb: Boolean = false,
    onAutoWb: () -> Unit = {},
    /** Reset white balance (temperature and tint) to as-shot defaults. */
    onResetWb: () -> Unit = {},
    /** Lens tab: saves its settings as the lens preset for this lens; with true, also sends it to RawBoy Auto. */
    onSaveLensPreset: (name: String, sendToAuto: Boolean) -> Unit = { _, _ -> },
    /** Exposure- and shadows-aware auto denoise is active. */
    autoDenoise: Boolean = false,
    onToggleAutoDenoise: () -> Unit = {},
    /** The tab the user chose, kept by the view model so it survives this panel leaving composition. */
    chosenTab: Int = 0,
    onTab: (Int) -> Unit = {},
) {
    // Film replaces the tone mapper and the user LUT (which is kept, but not rendered), so the LUTs tab
    // hides while Film is on. Tabs keep their index (TAB_NAMES) whether or not LUTs is shown.
    val filmOn = params.film != null
    val chosen = chosenTab.coerceIn(TAB_NAMES.indices)
    val tab = if (filmOn && chosen == TAB_LUTS) 0 else chosen
    val shownTabs = TAB_NAMES.indices.filter { !(filmOn && it == TAB_LUTS) }
    // One scroll position per tab (Light, Color, Detail, LUTs, Lens), kept across rotation.
    val scrollStates = List(TAB_NAMES.size) { rememberScrollState() }
    LaunchedEffect(tab) { if (tab == TAB_LUTS) onLutsTabShown() } // rescan the user's folder
    Column(modifier) {
        PrimaryTabRow(selectedTabIndex = shownTabs.indexOf(tab)) {
            for (i in shownTabs) {
                SmallTab(TAB_NAMES[i], tab == i) { onTab(i) }
            }
        }
        Column(
            Modifier
                .verticalScroll(scrollStates[tab])
                .padding(horizontal = 16.dp, vertical = 8.dp),
        ) {
            if (tab == 0) {
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("Tone mapper", style = MaterialTheme.typography.bodyMedium)
                    for (t in ToneMapper.entries) {
                        FilterChip(
                            selected = params.film == null && params.toneMapper == t,
                            onClick = { onToneMapper(t) },
                            label = { Text(t.label) },
                        )
                    }
                    // Film: negative + print on a stock, in place of the tone mapper (also what Auto's Film mode sets).
                    FilterChip(selected = params.film != null, onClick = onFilm, label = { Text("Film stock") })
                }
                params.film?.let { film ->
                    LookDropdown(
                        label = "Stock",
                        looks = FILM_STOCKS,
                        selected = FILM_STOCKS.firstOrNull { it.film == film },
                        onSelect = { look -> look.film?.let(onSelectFilm) },
                        loading = filmLoading,
                        labelWidth = 72.dp,
                        placeholder = film,
                    )
                    if (params.lut != null) {
                        Text(
                            "Your LUT is off while Film is on; it returns with another tone mapper.",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    ParamSlider("Film strength", params.filmAmount, 0f..100f, 100f, ::formatPlain) {
                        onChange(params.copy(filmAmount = it))
                    }
                    ParamSlider("Film grain", params.filmGrain, 0f..200f, 75f, ::formatPlain) {
                        onChange(params.copy(filmGrain = it))
                    }
                    ParamSlider("Halation", params.halation, 0f..200f, 100f, ::formatPlain) {
                        onChange(params.copy(halation = it))
                    }
                }
                ParamSlider("Exposure", params.exposure, -5f..5f, defaults.exposure, ::formatEv) {
                    onChange(params.copy(exposure = it))
                }
                ParamSlider("Contrast", params.contrast, -100f..100f, defaults.contrast) {
                    onChange(params.copy(contrast = it))
                }
                ParamSlider("Luma contrast", params.lumaContrast, -100f..100f, defaults.lumaContrast) {
                    onChange(params.copy(lumaContrast = it))
                }
                ParamSlider("Highlights", params.highlights, -100f..100f, defaults.highlights) {
                    onChange(params.copy(highlights = it))
                }
                ParamSlider("Shadows", params.shadows, -100f..100f, defaults.shadows) {
                    onChange(params.copy(shadows = it))
                }
                ParamSlider("Whites", params.whites, -100f..100f, defaults.whites) {
                    onChange(params.copy(whites = it))
                }
                ParamSlider("Blacks", params.blacks, -100f..100f, defaults.blacks) {
                    onChange(params.copy(blacks = it))
                }
                SectionLabel("Curves")
                CurvesPanel(params.curves) { onChange(params.copy(curves = it)) }
            } else if (tab == 1) {
                Row(
                    modifier = Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    FilterChip(
                        selected = pickingWhite,
                        onClick = onPickWhite,
                        label = { Text(if (pickingWhite) "Tap something neutral grey" else "Pick white balance") },
                    )
                    FilterChip(
                        selected = autoWb,
                        onClick = onAutoWb,
                        label = { Text("Auto WB") },
                    )
                    OutlinedButton(
                        onClick = onResetWb,
                        enabled = params.temperature != defaults.temperature || params.tint != defaults.tint,
                    ) {
                        Text("Reset WB")
                    }
                }
                TemperatureSlider(params.temperature, defaults.temperature) {
                    onChange(params.copy(temperature = it))
                }
                ParamSlider("Tint", params.tint, -WhiteBalance.MAX_TINT.toFloat()..WhiteBalance.MAX_TINT.toFloat(), defaults.tint) {
                    onChange(params.copy(tint = it))
                }
                ParamSlider("Saturation", params.saturation, -100f..100f, defaults.saturation) {
                    onChange(params.copy(saturation = it))
                }

                SectionLabel("Channel order")
                Row(
                    Modifier.horizontalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    for (o in ChannelOrder.entries) {
                        FilterChip(
                            selected = params.channelOrder == o,
                            onClick = { onChange(params.copy(channelOrder = o)) },
                            label = { Text(o.label) },
                        )
                    }
                }
                Text(
                    params.channelOrder.note,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )

                SectionLabel("RGB primaries")
                val degrees = { v: Float -> String.format(Locale.ROOT, "%+.1f°", v) }
                PrimariesParamSlider("Red hue", params, PrimariesSlider.RED_HUE, params.redHue, -45f..45f, degrees) { onChange(params.copy(redHue = it)) }
                PrimariesParamSlider("Red purity", params, PrimariesSlider.RED_PURITY, params.redPurity, -200f..200f) { onChange(params.copy(redPurity = it)) }
                PrimariesParamSlider("Green hue", params, PrimariesSlider.GREEN_HUE, params.greenHue, -45f..45f, degrees) { onChange(params.copy(greenHue = it)) }
                PrimariesParamSlider("Green purity", params, PrimariesSlider.GREEN_PURITY, params.greenPurity, -200f..200f) { onChange(params.copy(greenPurity = it)) }
                PrimariesParamSlider("Blue hue", params, PrimariesSlider.BLUE_HUE, params.blueHue, -45f..45f, degrees) { onChange(params.copy(blueHue = it)) }
                PrimariesParamSlider("Blue purity", params, PrimariesSlider.BLUE_PURITY, params.bluePurity, -200f..200f) { onChange(params.copy(bluePurity = it)) }
                PrimariesParamSlider("Tint hue", params, PrimariesSlider.TINT_HUE, params.tintHue, -180f..180f, degrees) { onChange(params.copy(tintHue = it)) }
                PrimariesParamSlider("Tint purity", params, PrimariesSlider.TINT_PURITY, params.tintPurity, 0f..100f, ::formatPlain) { onChange(params.copy(tintPurity = it)) }
                Text(
                    "Hue: red → yellow, green → cyan, blue → magenta for positive values.",
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else if (tab == 2) {
                // Colour denoise follows luminance until set (edits and presets from before the split); moving
                // luminance pins it, so the two sliders stay independent from then on.
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    ParamSlider(
                        "Luma denoise", params.denoise, 0f..100f, defaults.denoise, ::formatPlain,
                        modifier = Modifier.weight(1f),
                    ) {
                        onChange(params.copy(denoise = it, colorDenoise = params.effectiveColorDenoise))
                    }
                    FilterChip(
                        selected = autoDenoise,
                        onClick = onToggleAutoDenoise,
                        enabled = !defaults.displaySource,
                        label = { Text("Auto", style = MaterialTheme.typography.labelMedium) },
                        modifier = Modifier.height(30.dp),
                    )
                }
                ParamSlider("Color denoise", params.effectiveColorDenoise, 0f..100f, defaults.effectiveColorDenoise, ::formatPlain) {
                    onChange(params.copy(colorDenoise = it))
                }
                ParamSlider("Sharpening", params.sharpening, 0f..100f, defaults.sharpening, ::formatPlain) {
                    onChange(params.copy(sharpening = it))
                }
                ParamSlider("Local contrast", params.localContrast, -100f..100f, defaults.localContrast) {
                    onChange(params.copy(localContrast = it))
                }
                ParamSlider("High-pass contrast", params.highpassContrast, -100f..100f, defaults.highpassContrast) {
                    onChange(params.copy(highpassContrast = it))
                }
                // Legacy sliders seen once for this photo stay until it changes, so dragging one to 0 doesn't pull it
                // out from under the finger.
                var legacySeen by remember(lens) { mutableStateOf(LegacyRetouch()) }
                val legacyNow = legacySeen.with(params)
                LaunchedEffect(legacyNow) { legacySeen = legacyNow }
                val baseSkinNote = when {
                    skin is SkinState.Computing -> "Finding skin…"
                    skin is SkinState.Failed -> "Skin detection failed"
                    skin is SkinState.Ready && !skin.mask.hasSkin -> "No skin found in this photo"
                    else -> null
                }
                // Older edits and Auto looks may still set legacy skin/blemish sliders: shown once set (see legacySeen).
                if (legacyNow.skinRetouch) {
                    ParamSlider("Skin retouch (legacy)", params.skinRetouch, 0f..100f, defaults.skinRetouch, ::formatPlain) {
                        onChange(params.copy(skinRetouch = it))
                    }
                    if (baseSkinNote != null) {
                        Text(baseSkinNote, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                if (app.rawboy.device.DeviceMemory.heavyFeatures) {
                    SectionLabel("Auto healing")
                    ParamSlider("Auto spots", params.blemishRemoval, 0f..100f, defaults.blemishRemoval, ::formatPlain) {
                        onChange(params.copy(blemishRemoval = it))
                    }
                    ParamSlider("Auto bumps", params.bumpRemoval, 0f..100f, defaults.bumpRemoval, ::formatPlain) {
                        onChange(params.copy(bumpRemoval = it))
                    }
                    if (params.blemishRemoval > 0f || params.bumpRemoval > 0f) {
                        val blemishNote = baseSkinNote ?: when {
                            blemish.working -> "Healing…"
                            blemish.healed == 1 -> "1 spot healed"
                            else -> "${blemish.healed} spots healed"
                        }
                        Text(blemishNote, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    DepthBlurSliders(params, defaults, hasDepthMap, onChange)
                    SectionLabel("Portrait retouch")
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        FilterChip(
                            selected = portraitCheckView == -1,
                            onClick = { onPortraitCheckView(if (portraitCheckView == -1) 0 else -1) },
                            label = { Text("Skin mask") },
                        )
                        FilterChip(
                            selected = portraitCheckView == -2,
                            onClick = { onPortraitCheckView(if (portraitCheckView == -2) 0 else -2) },
                            label = { Text("Tone") },
                        )
                        FilterChip(
                            selected = portraitCheckView == -3,
                            onClick = { onPortraitCheckView(if (portraitCheckView == -3) 0 else -3) },
                            label = { Text("Colour") },
                        )
                    }
                    ParamSlider("Blemishes", params.retouchBlemishes, 0f..100f, defaults.retouchBlemishes, ::formatPlain) {
                        onChange(params.copy(retouchBlemishes = it))
                    }
                    ParamSlider("Skin even", params.retouchSkinEven, 0f..100f, defaults.retouchSkinEven, ::formatPlain) {
                        onChange(params.copy(retouchSkinEven = it))
                    }
                    ParamSlider("Redness", params.retouchRedness, 0f..100f, defaults.retouchRedness, ::formatPlain) {
                        onChange(params.copy(retouchRedness = it))
                    }
                    ParamSlider("Under-eyes", params.retouchUnderEye, 0f..100f, defaults.retouchUnderEye, ::formatPlain) {
                        onChange(params.copy(retouchUnderEye = it))
                    }
                    ParamSlider("Lines", params.retouchLines, 0f..100f, defaults.retouchLines, ::formatPlain) {
                        onChange(params.copy(retouchLines = it))
                    }
                    ParamSlider("Shine", params.retouchShine, 0f..100f, defaults.retouchShine, ::formatPlain) {
                        onChange(params.copy(retouchShine = it))
                    }
                    if (legacyNow.portraitRetouch) {
                        ParamSlider("Portrait (legacy)", params.portraitRetouch, 0f..100f, defaults.portraitRetouch, ::formatPlain) {
                            onChange(params.copy(portraitRetouch = it))
                        }
                    }
                    val anyRetouch = app.rawboy.retouch.PortraitWeights.of(params).isActive
                    if (anyRetouch || portraitCheckView == -1) {
                        val portraitNote = when {
                            baseSkinNote != null -> baseSkinNote
                            anyRetouch && retouchWorking -> "Analysing portrait…"
                            anyRetouch && retouchFailed -> "Portrait retouch failed (the report is in Help)"
                            anyRetouch && skin is SkinState.NotComputed -> "Finding skin…"
                            anyRetouch && skin is SkinState.Ready && !retouchReady -> "No face found to size the retouch by"
                            anyRetouch && retouchReady -> "Portrait retouch applied"
                            else -> null
                        }
                        if (portraitNote != null) {
                            Text(portraitNote, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
                ParamSlider("Bloom", params.bloom, 0f..100f, defaults.bloom, ::formatPlain) {
                    onChange(params.copy(bloom = it))
                }
                AnamorphicSliders(params, defaults, onChange)
                GrainSliders(params, defaults, onChange)
            } else if (tab == 4) {
                LensPanel(params, defaults, lens, onChange, onSaveLensPreset)
            } else {
                LutPanel(params, luts, lutLoading, onChange, onSelectLut, onChooseLutFolder)
            }
        }
    }
}

@Composable
private fun LensPanel(
    params: DevelopParams,
    defaults: DevelopParams,
    lens: LensInfo,
    onChange: (DevelopParams) -> Unit,
    onSaveLensPreset: (name: String, sendToAuto: Boolean) -> Unit,
) {
    SectionLabel("Lens profile")
    Text(lens.lensName.ifBlank { "Unknown lens" }, style = MaterialTheme.typography.bodyMedium)
    val summary = lens.profileSummary
    Text(
        if (summary != null) "Embedded in file: $summary" else "No lens correction data in this file",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .padding(vertical = 4.dp),
    ) {
        Text("Use embedded profile", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
        Switch(
            checked = params.lensProfile && lens.hasProfile,
            onCheckedChange = { onChange(params.copy(lensProfile = it)) },
            enabled = lens.hasProfile,
        )
    }

    SectionLabel("Manual")
    ParamSlider("Distortion", params.lensDistortion, -100f..100f, defaults.lensDistortion) {
        onChange(params.copy(lensDistortion = it))
    }
    ParamSlider("Horizontal distortion", params.lensAnamorphic, -100f..100f, defaults.lensAnamorphic) {
        onChange(params.copy(lensAnamorphic = it))
    }
    ParamSlider("Crop", params.lensCrop, -100f..100f, defaults.lensCrop) {
        onChange(params.copy(lensCrop = it))
    }
    FisheyeSliders(params, defaults, lens, onChange)
    ParamSlider("Vignetting", params.vignetteAmount, -100f..100f, defaults.vignetteAmount) {
        onChange(params.copy(vignetteAmount = it))
    }
    ParamSlider("Vignette radius", params.vignetteMidpoint, 0f..100f, defaults.vignetteMidpoint, ::formatPlain) {
        onChange(params.copy(vignetteMidpoint = it))
    }
    Text(
        "At Crop 0, distortion crops automatically so no empty edges show; negative shows the curved edges, positive crops tighter.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )

    SectionLabel("Chromatic aberration")
    ParamSlider("Red/Cyan", params.caRed, -100f..100f, defaults.caRed) {
        onChange(params.copy(caRed = it))
    }
    ParamSlider("Blue/Yellow", params.caBlue, -100f..100f, defaults.caBlue) {
        onChange(params.copy(caBlue = it))
    }
    Text(
        "Line up the colour fringes on edges near the corners, in the 100% view.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )

    SectionLabel("Lens preset")
    // Named after the lens by default; manual lenses record none, so their presets are named here and picked in Auto.
    var name by rememberSaveable(lens.lensName) { mutableStateOf(lens.lensName.trim()) }
    OutlinedTextField(
        value = name,
        onValueChange = { name = it },
        label = { Text("Name") },
        placeholder = { Text(if (lens.lensName.isBlank()) "e.g. Helios 44-2" else lens.lensName) },
        singleLine = true,
        modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
    )
    Text(
        if (lens.lensName.isNotBlank()) {
            "RawBoy Auto applies these settings to every photo taken with ${lens.lensName}, on top of its look; only the " +
                "lens settings change."
        } else {
            "This photo records no lens (a manual lens?): in RawBoy Auto, pick the preset by name for the photos taken with it."
        },
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(vertical = 8.dp)) {
        OutlinedButton(onClick = { onSaveLensPreset(name, false) }) { Text("Save lens preset") }
        OutlinedButton(onClick = { onSaveLensPreset(name, true) }) { Text("Send to Auto") }
    }
}

@Composable
private fun LutPanel(
    params: DevelopParams,
    luts: LutLibrary,
    loading: Boolean,
    onChange: (DevelopParams) -> Unit,
    onSelect: (String?) -> Unit,
    onChooseFolder: () -> Unit,
) {
    if (params.lut != null) {
        ParamSlider("Strength", params.lutAmount, 0f..100f, 100f, ::formatPlain) {
            onChange(params.copy(lutAmount = it))
        }
    }
    LutRow("No LUT", selected = params.lut == null, loading = false) { onSelect(null) }

    val byGroup = luts.bundled.groupBy { Looks.lutGroup(it.id) }
    for (group in LookGroup.entries) {
        val list = byGroup[group] ?: continue
        SectionLabel("Included · ${group.label}")
        list.forEach { LutItem(it, params, loading, onSelect) }
    }

    SectionLabel("Your LUTs · Documents/luts")
    if (!luts.userFolderGranted) {
        Text(
            "Allow access to Documents/luts to use your own .cube and HaldCLUT .png files.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        OutlinedButton(onClick = onChooseFolder, modifier = Modifier.padding(vertical = 8.dp)) {
            Text("Choose folder")
        }
    } else {
        if (luts.user.isEmpty()) {
            Text(
                "No .cube or .png LUTs found.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        luts.user.forEach { LutItem(it, params, loading, onSelect) }
        OutlinedButton(onClick = onChooseFolder, modifier = Modifier.padding(vertical = 8.dp)) {
            Text("Change folder")
        }
    }
}

@Composable
private fun LutItem(entry: LutEntry, params: DevelopParams, loading: Boolean, onSelect: (String?) -> Unit) {
    val selected = params.lut == entry.id
    LutRow(entry.name, selected, loading && selected) { onSelect(entry.id) }
}

@Composable
private fun LutRow(name: String, selected: Boolean, loading: Boolean, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .selectable(selected = selected, onClick = onClick, role = Role.RadioButton)
            .padding(vertical = 2.dp),
    ) {
        RadioButton(selected = selected, onClick = null)
        Text(name, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f).padding(start = 8.dp))
        if (loading) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
    }
}

/** A 36dp tab (Material's are 48dp): the slider panel is short on a phone. */
@Composable
internal fun SmallTab(text: String, selected: Boolean, onClick: () -> Unit) {
    Tab(
        selected = selected,
        onClick = onClick,
        modifier = Modifier.height(36.dp),
        text = { Text(text, style = MaterialTheme.typography.labelLarge) },
    )
}

@Composable
internal fun SectionLabel(text: String) {
    Spacer(Modifier.height(12.dp))
    Text(text, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.primary)
}

/**
 * Rotate in 90 degree steps, flip, straighten the horizon, correct perspective (both auto-cropped) and crop, optionally to a fixed aspect ratio.
 */
@Composable
fun GeometryPanel(
    params: DevelopParams,
    onChange: (DevelopParams) -> Unit,
    onRotate: (Int) -> Unit,
    onFlip: (vertical: Boolean) -> Unit,
    aspect: CropAspect,
    portrait: Boolean,
    onAspect: (CropAspect, Boolean) -> Unit,
    /** Extend canvas: the sides the crop may reach past; the new canvas is filled from the picture's edges. */
    sides: ExtendSides,
    onSides: (ExtendSides) -> Unit,
    onResetCrop: () -> Unit,
    onDone: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Crop & rotate", style = MaterialTheme.typography.titleSmall, modifier = Modifier.weight(1f))
            TextButton(onClick = onResetCrop, enabled = !params.crop.isFull || aspect != CropAspect.FREE || sides.any) { Text("Reset crop") }
            TextButton(onClick = onDone) { Text("Done") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(vertical = 4.dp)) {
            OutlinedButton(onClick = { onRotate(-1) }) { Text("↺  Left") }
            OutlinedButton(onClick = { onRotate(1) }) { Text("Right  ↻") }
            OutlinedButton(
                onClick = { onAspect(aspect, !portrait) },
                enabled = aspect != CropAspect.FREE && aspect != CropAspect.SQUARE,
            ) { Text(if (portrait) "Portrait" else "Landscape") }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), modifier = Modifier.padding(vertical = 4.dp)) {
            OutlinedButton(onClick = { onFlip(false) }) { Text("⇆  Flip") }
            OutlinedButton(onClick = { onFlip(true) }) { Text("⇅  Flip") }
        }
        Row(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.horizontalScroll(rememberScrollState()),
        ) {
            for (a in CropAspect.entries) {
                FilterChip(
                    selected = a == aspect,
                    onClick = { onAspect(a, portrait) },
                    label = { Text(a.label(portrait)) },
                )
            }
        }
        ExtendChips(sides, onSides)
        ParamSlider(
            "Straighten", params.straighten, -45f..45f, 0f,
            format = { String.format(Locale.ROOT, "%+.1f°", if (kotlin.math.abs(it) < 0.05f) 0f else it) },
        ) { onChange(params.copy(straighten = it)) }
        ParamSlider("Vertical", params.perspectiveVertical, -100f..100f, 0f) {
            onChange(params.copy(perspectiveVertical = it.roundToInt().toFloat()))
        }
        ParamSlider("Horizontal", params.perspectiveHorizontal, -100f..100f, 0f) {
            onChange(params.copy(perspectiveHorizontal = it.roundToInt().toFloat()))
        }
        ParamSlider(
            "Scale", params.scale, 100f..200f, 100f,
            format = { "${it.roundToInt()}%" },
        ) { onChange(params.copy(scale = it)) }
        Text(
            "Drag the corners, edges or inside of the frame to crop. Vertical and Horizontal correct perspective: " +
                "Vertical below 0 widens the top (buildings shot looking up), Horizontal above 0 widens the right " +
                "side. Straightening and perspective crop automatically so no empty corners show. Resets for each new photo.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/**
 * One compact row: label, slider, value (44dp instead of two lines). Tap the value or double-tap the slider to
 * reset it to its default.
 */
@Composable
internal fun ParamSlider(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    default: Float,
    format: (Float) -> String = ::formatSigned,
    trackBrush: Brush? = null,
    modifier: Modifier = Modifier,
    onLabelClick: (() -> Unit)? = null,
    onChange: (Float) -> Unit,
) {
    CompactSlider(
        label = label,
        value = value,
        range = range,
        default = default,
        modifier = modifier,
        onLabelClick = onLabelClick,
        rowHeight = SLIDER_ROW,
        labelWidth = SLIDER_LABEL,
        valueWidth = SLIDER_VALUE,
        format = format,
        trackBrush = trackBrush,
        onChange = onChange,
    )
}

/**
 * Portrait blur from the depth map RawBoy Camera saved in the DNG (as iOS's and web's): Focus depth, Falloff and Edge
 * softness open when the slider is raised or one of them is changed, and from the slider's label. A photo without a map
 * gets a note instead (no estimate on Android yet).
 */
@Composable
private fun DepthBlurSliders(
    params: DevelopParams,
    defaults: DevelopParams,
    hasDepthMap: Boolean,
    onChange: (DevelopParams) -> Unit,
) {
    if (!hasDepthMap) {
        Text(
            "Portrait blur needs a photo with a depth map (a RawBoy Camera DNG saved with Save depth map)",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        return
    }
    val active = params.depthBlur > 0f || params.depthFocus != defaults.depthFocus ||
        params.depthFalloff != defaults.depthFalloff || params.depthEdge != defaults.depthEdge
    var open by rememberSaveable { mutableStateOf<Boolean?>(null) }
    val shown = open ?: active
    ParamSlider(
        if (shown) "Portrait blur ▾" else "Portrait blur ▸", params.depthBlur, 0f..100f, defaults.depthBlur, ::formatPlain,
        onLabelClick = { open = !shown },
    ) {
        if (it == 0f && open == false) open = null
        onChange(params.copy(depthBlur = it))
    }
    if (!shown) return
    ParamSlider("Focus depth", params.depthFocus, 0f..100f, defaults.depthFocus, ::formatPlain) {
        onChange(params.copy(depthFocus = it))
    }
    ParamSlider("Depth falloff", params.depthFalloff, 0f..100f, defaults.depthFalloff, ::formatPlain) {
        onChange(params.copy(depthFalloff = it))
    }
    ParamSlider("Edge softness", params.depthEdge, 0f..100f, defaults.depthEdge, ::formatPlain) {
        onChange(params.copy(depthEdge = it))
    }
    Text(
        "Camera depth map from the DNG",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

/**
 * Anamorphic lens flare, whose colour choices (Neutral, Blue, Golden, Magenta) and Ghosts open when the slider is raised or when a
 * non-default colour is picked, and can also be toggled from the slider's label.
 */
@Composable
private fun AnamorphicSliders(params: DevelopParams, defaults: DevelopParams, onChange: (DevelopParams) -> Unit) {
    val active = params.anamorphic > 0f || params.anamorphicColor != defaults.anamorphicColor ||
        params.anamorphicGhosts != defaults.anamorphicGhosts
    var open by rememberSaveable { mutableStateOf<Boolean?>(null) }
    val shown = open ?: active
    ParamSlider(
        if (shown) "Anamorphic ▾" else "Anamorphic ▸", params.anamorphic, 0f..100f, defaults.anamorphic, ::formatPlain,
        onLabelClick = { open = !shown },
    ) {
        if (it == 0f && open == false) open = null
        onChange(params.copy(anamorphic = it))
    }
    if (!shown) return
    Row(
        Modifier.padding(start = 16.dp).horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (c in AnamorphicColor.entries) {
            FilterChip(
                selected = params.anamorphicColor == c,
                onClick = { onChange(params.copy(anamorphicColor = c)) },
                label = { Text(c.label) },
            )
        }
        FilterChip(
            selected = params.anamorphicGhosts,
            onClick = { onChange(params.copy(anamorphicGhosts = !params.anamorphicGhosts)) },
            label = { Text("Ghosts") },
        )
    }
}

/**
 * Grain, whose name opens Size, Roughness and Color under it (shown open while any of them is changed, so an edit
 * is never hidden).
 */
@Composable
private fun GrainSliders(params: DevelopParams, defaults: DevelopParams, onChange: (DevelopParams) -> Unit) {
    val changed = params.grainSize != defaults.grainSize || params.grainRoughness != defaults.grainRoughness ||
        params.grainColor != defaults.grainColor
    var open by rememberSaveable { mutableStateOf(false) }
    val shown = open || changed
    ParamSlider(
        if (shown) "Grain ▾" else "Grain ▸", params.grain, 0f..100f, defaults.grain, ::formatPlain,
        onLabelClick = { open = !shown },
    ) { onChange(params.copy(grain = it)) }
    if (!shown) return
    val indent = Modifier.padding(start = 16.dp)
    ParamSlider("Size", params.grainSize, 0f..100f, defaults.grainSize, ::formatPlain, modifier = indent) {
        onChange(params.copy(grainSize = it))
    }
    ParamSlider("Roughness", params.grainRoughness, 0f..100f, defaults.grainRoughness, ::formatPlain, modifier = indent) {
        onChange(params.copy(grainRoughness = it))
    }
    ParamSlider("Color", params.grainColor, 0f..100f, defaults.grainColor, ::formatPlain, modifier = indent) {
        onChange(params.copy(grainColor = it))
    }
}

/**
 * Straighten fisheye, whose name opens the lens's field of view, image circle size and centre under it (shown open
 * while any of them is changed, so an edit is never hidden). Same pattern as [GrainSliders].
 */
@Composable
private fun FisheyeSliders(params: DevelopParams, defaults: DevelopParams, lens: LensInfo, onChange: (DevelopParams) -> Unit) {
    val changed = params.lensFisheyeAuto != defaults.lensFisheyeAuto || params.lensFisheyeFov != defaults.lensFisheyeFov || params.lensFisheyeCircle != defaults.lensFisheyeCircle ||
        params.lensFisheyeX != defaults.lensFisheyeX || params.lensFisheyeY != defaults.lensFisheyeY
    var open by rememberSaveable { mutableStateOf(false) }
    val shown = open || changed
    ParamSlider(
        if (shown) "Fisheye ▾" else "Fisheye ▸", params.lensFisheye, 0f..100f, defaults.lensFisheye, ::formatPlain,
        onLabelClick = { open = !shown },
    ) { onChange(params.copy(lensFisheye = it)) }
    if (!shown) return
    val indent = Modifier.padding(start = 16.dp)
    ParamSlider(
        "Lens field of view", params.lensFisheyeFov, 90f..220f, defaults.lensFisheyeFov, { "${it.roundToInt()}°" }, modifier = indent,
    ) { onChange(params.copy(lensFisheyeFov = it)) }
    Row(verticalAlignment = Alignment.CenterVertically, modifier = indent.fillMaxWidth()) {
        Text("Find the circle automatically", style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
        Switch(checked = params.lensFisheyeAuto, onCheckedChange = { onChange(params.copy(lensFisheyeAuto = it)) })
    }
    val found = lens.fisheyeCircle
    if (params.lensFisheyeAuto && found != null) {
        Text(
            "Found a circle of ${(found.radius * 100).roundToInt()}% at ${(found.offsetX * 100).roundToInt()}, ${(found.offsetY * 100).roundToInt()}.",
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = indent,
        )
    } else {
        if (params.lensFisheyeAuto) {
            Text(
                "No circle found (the picture fills the frame), so the sliders below are used.",
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = indent,
            )
        }
        ParamSlider("Image circle size", params.lensFisheyeCircle, 20f..100f, defaults.lensFisheyeCircle, ::formatPlain, modifier = indent) {
            onChange(params.copy(lensFisheyeCircle = it))
        }
        ParamSlider("Circle centre X", params.lensFisheyeX, -50f..50f, defaults.lensFisheyeX, ::formatPlain, modifier = indent) {
            onChange(params.copy(lensFisheyeX = it))
        }
        ParamSlider("Circle centre Y", params.lensFisheyeY, -50f..50f, defaults.lensFisheyeY, ::formatPlain, modifier = indent) {
            onChange(params.copy(lensFisheyeY = it))
        }
    }
    Text(
        "Assumes an equidistant fisheye. For a circular fisheye, set the circle size and centre so the lens's real picture is the circle; Crop below 0 shows more of it.",
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = indent,
    )
}

/** A primaries slider whose track shows the colour it gives at each position ([PrimariesTrack]). */
@Composable
private fun PrimariesParamSlider(
    label: String,
    params: DevelopParams,
    slider: PrimariesSlider,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    format: (Float) -> String = ::formatSigned,
    onChange: (Float) -> Unit,
) {
    val brush = remember(slider, params.redHue, params.redPurity, params.greenHue, params.greenPurity, params.blueHue,
        params.bluePurity, params.tintHue, params.tintPurity) {
        Brush.horizontalGradient(PrimariesTrack.colors(params, slider, range).map { Color(it[0], it[1], it[2]) })
    }
    ParamSlider(label, value, range, 0f, format, brush, onChange = onChange)
}

private val SLIDER_ROW = 44.dp
private val SLIDER_LABEL = 96.dp
private val SLIDER_VALUE = 72.dp

/** Log-scaled Kelvin slider: equal travel per ratio of temperature. */
@Composable
private fun TemperatureSlider(kelvin: Float, default: Float, onChange: (Float) -> Unit) {
    val min = WhiteBalance.MIN_KELVIN
    val max = WhiteBalance.MAX_KELVIN
    val ratio = ln(max / min)
    fun toPosition(k: Float) = (ln(k.toDouble().coerceIn(min, max) / min) / ratio).toFloat()
    fun fromPosition(t: Float) = (min * (max / min).pow(t.toDouble())).toFloat()
    ParamSlider(
        label = "Temperature",
        value = toPosition(kelvin),
        range = 0f..1f,
        default = toPosition(default),
        format = { "${(fromPosition(it) / 10).roundToInt() * 10} K" },
    ) { t -> onChange(if (t == toPosition(default)) default else fromPosition(t)) }
}

internal fun formatSigned(v: Float) = String.format(Locale.ROOT, "%+d", v.roundToInt())
internal fun formatPlain(v: Float) = v.roundToInt().toString()
internal fun formatEv(v: Float) = String.format(Locale.ROOT, "%+.2f EV", v)

private val TAB_NAMES = listOf("Light", "Color", "Detail", "LUTs", "Lens")
private const val TAB_LUTS = 3

/** The Film tone mapper's stocks (Auto's film looks without Natural). */
private val FILM_STOCKS = FilmLooks.ALL.filter { it.film != null }


/** Which legacy retouch sliders have been set on this photo (shown while set, and kept after going back to 0). */
private data class LegacyRetouch(
    val skinRetouch: Boolean = false,
    val blemishRemoval: Boolean = false,
    val portraitRetouch: Boolean = false,
) {
    fun with(p: DevelopParams) = LegacyRetouch(
        skinRetouch || p.skinRetouch > 0f,
        blemishRemoval || p.blemishRemoval > 0f,
        portraitRetouch || p.portraitRetouch > 0f,
    )
}
