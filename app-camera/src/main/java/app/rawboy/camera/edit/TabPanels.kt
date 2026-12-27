package app.rawboy.camera.edit

import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.rawboy.camera.i18n.tr
import app.rawboy.camera.ui.HeldYellow
import app.rawboy.camera.ui.PanelLine
import app.rawboy.camera.ui.PanelNote
import app.rawboy.camera.ui.PanelText
import app.rawboy.camera.ui.PlateFill
import app.rawboy.develop.CropAspect
import app.rawboy.export.PhotoFrame

// ---- Adjust ----

/** The first tab: light and colour, Levels and Curve, and the local edits. */
@Composable
internal fun AdjustPanel(model: PhotoEditorModel) {
    val layers = model.layers
    when {
        layers.movingAll -> MoveMasksControls(model)
        model.tone.active -> ToneControls(model)
        !layers.onPhoto -> LayerControls(model)
        else -> PhotoDials(model)
    }
}

@Composable
private fun PhotoDials(model: PhotoEditorModel) {
    val p = model.state?.params ?: return
    val home = model.home
    val picking = model.pickingWhite
    val more = model.onMore
    val dial = model.dial
    Column {
        DialRow(
            start = {
                when {
                    picking -> PlateButton(tr("Done"), picked = true) { model.pickingWhite = false }
                    more -> PlateButton("‹ " + tr("Adjust")) { model.showMain() }
                    else -> PlateButton(tr("Auto")) { model.auto() }
                }
            },
            end = {
                when {
                    picking -> Unit
                    more -> PlateButton(tr("Curve") + " ›", dot = model.tone.isEdited) { model.tone.show(LightSection.CURVE) }
                    else -> PlateButton(tr("More") + " ›", dot = model.moreEdited) { model.showMore() }
                }
            },
        ) {
            for (d in model.row) {
                DialButton(tr(d.title), d.text(d.value(p, home)), d == dial, !d.isHome(p, home)) { model.pick(d) }
                if (more && !picking && d == EditDial.TINT) {
                    DialButton(tr("White balance"), tr("Pick"), picked = false, changed = false) { model.pickingWhite = true }
                }
            }
        }
        DialRuler(model, dial)
    }
}

// ---- Look ----

/** The looks with their strength, and the effects over them. */
@Composable
internal fun LookPanel(model: PhotoEditorModel) {
    when (model.effects.page) {
        LookPage.LOOKS -> Looks(model)
        LookPage.EFFECTS -> Effects(model)
        LookPage.FRAME -> Frames(model)
        LookPage.TONE -> if (model.tone.active) ToneControls(model) else FinishTone(model)
    }
}

@Composable
private fun Looks(model: PhotoEditorModel) {
    val state = model.state ?: return
    val look = model.bases.look(state.look)
    Column {
        val at = LookCard.ALL.indexOfFirst { model.isPicked(it) }.coerceAtLeast(0)
        val list = rememberLazyListState(initialFirstVisibleItemIndex = (at - 1).coerceAtLeast(0))
        LazyRow(state = list, modifier = Modifier.fillMaxWidth().height(100.dp).padding(horizontal = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            itemsIndexed(LookCard.ALL, key = { _, c -> c.id }) { _, card -> LookCardView(model, card) }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.weight(1f)) {
                if (look != null && look.hasStrength) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.padding(start = 12.dp).width(64.dp)) {
                            Text(tr("Strength"), color = PanelNote, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(StrengthScale.text(look.strength), color = HeldYellow, style = TextStyle(fontSize = 13.sp, fontFeatureSettings = "tnum"))
                        }
                        EditRuler(
                            StrengthScale, tr("Strength"), look.strength, 0f, StrengthScale.RANGE, true, model::startTurn,
                            { v, _ -> model.setStrength(v) }, model::endTurn, Modifier.weight(1f),
                        )
                    }
                }
            }
            PlateButton(tr("Effects") + " ›", dot = PhotoEffect.entries.any(model.effects::isChanged)) { model.effects.show(LookPage.EFFECTS) }
        }
    }
}

@Composable
private fun Effects(model: PhotoEditorModel) {
    val p = model.state?.params ?: return
    val effects = model.effects
    val e = effects.effect
    Column {
        DialRow(start = { PlateButton("‹ " + tr("Look")) { effects.show(LookPage.LOOKS) } }) {
            for (x in PhotoEffect.entries) DialButton(tr(x.title), effects.text(x), x == e, effects.isChanged(x), !effects.isBaked(x)) { effects.pick(x) }
        }
        val on = effects.isOn(e)
        val eye: @Composable () -> Unit = {
            if (!effects.isBaked(e)) IconPlate(if (on) EditIcons.Eye else EditIcons.EyeOff, tr(if (on) "Switch %s off" else "Switch %s on", tr(e.title)), onClick = { effects.toggle(e) })
        }
        val dial = e.dial(model.home)
        when {
            effects.isBaked(e) -> Words(tr("Already in this JPEG"))
            dial != null -> RulerRow(
                model, dial, tr(dial.title), dial.value(p, model.home), dial.home(model.home), dial.range(model.home), changed = false,
                onReset = { model.reset(dial) }, end = eye,
            ) { v, stepped -> model.set(dial, v, stepped) }
            e == PhotoEffect.LEAK -> {
                RulerRow(
                    model, StrengthScale, tr(e.title), if (p.hasLeak) p.leakStrength else 0f, effects.homeLeak, StrengthScale.RANGE, changed = false,
                    onReset = {}, end = eye,
                ) { v, _ -> effects.turnLeak(v) }
                if (p.hasLeak) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { PlateButton(tr("Another"), onClick = effects::anotherLeak) }
            }
            e == PhotoEffect.TONE -> Words(tr("Light and color over the finished look"))
            else -> Words(tr("A film frame or the date"))
        }
    }
}

@Composable
private fun Words(text: String) {
    Box(Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 24.dp), contentAlignment = Alignment.Center) {
        Text(text, color = PanelNote, fontSize = 13.sp, textAlign = TextAlign.Center)
    }
}

@Composable
private fun Frames(model: PhotoEditorModel) {
    val effects = model.effects
    val film = effects.frame.takeIf { it != PhotoFrame.NONE && it != PhotoFrame.DATE_STAMP }
    Column {
        DialRow(start = { PlateButton("‹ " + tr("Effects")) { effects.show(LookPage.EFFECTS) } }) {
            PlateButton(tr("None"), picked = effects.frame == PhotoFrame.NONE) { effects.set(PhotoFrame.NONE) }
            PlateButton(tr("Film frame"), picked = film != null) { if (film == null) effects.set(model.usualFrame) }
            PlateButton(tr("Date stamp"), picked = effects.frame == PhotoFrame.DATE_STAMP) { effects.set(PhotoFrame.DATE_STAMP) }
        }
        Words(tr("The camera's settings choose how it looks"))
    }
}

@Composable
private fun FinishTone(model: PhotoEditorModel) {
    val effects = model.effects
    val f = effects.finish
    val dial = effects.finishDial
    Column {
        DialRow(
            start = { PlateButton("‹ " + tr("Effects")) { effects.show(LookPage.EFFECTS) } },
            end = {
                if (!f.isEmpty) IconPlate(Icons.Filled.Refresh, tr("Reset"), onClick = effects::resetFinish)
                PlateButton(tr("Curve") + " ›", dot = !f.tone.isIdentity) { model.tone.show(LightSection.CURVE) }
            },
        ) {
            for (d in FinishDial.entries) DialButton(tr(d.title), d.text(d.value(f)), d == dial, d.value(f) != 0f) { effects.finishDial = d }
        }
        RulerRow(
            model, dial, tr(dial.title), dial.value(f), 0f, dial.range, changed = dial.value(f) != 0f, onReset = { effects.set(dial, 0f) },
            onTurn = effects::turnFinish,
        )
    }
}

@Composable
private fun LookCardView(model: PhotoEditorModel, card: LookCard) {
    val picked = model.isPicked(card)
    LaunchedEffect(model, card.id) { model.loadCard(card) }
    val title = if (card.pick == null) tr("As shot") else card.title
    Row(verticalAlignment = Alignment.CenterVertically) {
        if (card.starts) Box(Modifier.padding(end = 8.dp).size(1.dp, 48.dp).background(PanelLine))
        Column(
            Modifier.width(72.dp).selectable(picked, role = Role.RadioButton) { model.pick(card) },
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                Modifier
                    .size(72.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(PlateFill)
                    .then(if (picked) Modifier.border(2.dp, HeldYellow, RoundedCornerShape(8.dp)) else Modifier),
            ) {
                model.cards[card.id]?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
            }
            Text(
                title, color = if (picked) HeldYellow else PanelText, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
                modifier = Modifier.padding(top = 4.dp),
            )
        }
    }
}

// ---- Crop ----

@Composable
internal fun CropPanel(model: PhotoEditorModel) {
    val p = model.state?.params ?: return
    var dial by remember { mutableStateOf(CropDial.STRAIGHTEN) }
    Column {
        DialRow {
            for (d in CropDial.entries) DialButton(tr(d.title), d.text(d.value(p)), d == dial, d.value(p) != d.value(model.shot)) { dial = d }
        }
        RulerRow(
            model, dial, tr(dial.title), dial.value(p), dial.value(model.shot), dial.range, changed = dial.value(p) != dial.value(model.shot),
            onReset = { model.reset(dial) },
        ) { v, stepped -> model.set(dial, v, stepped) }
        DialRow(
            end = {
                PlateButton(tr("Rotate")) { model.rotate() }
                PlateButton(tr("Flip")) { model.flip() }
            },
        ) {
            for (a in CropAspect.entries) {
                val label = when (a) {
                    CropAspect.FREE -> tr("Free")
                    CropAspect.ORIGINAL -> tr("Original")
                    else -> a.label(model.isPortrait(p))
                }
                PlateButton(label, picked = a == model.aspect) { model.pickAspect(a) }
            }
        }
    }
}
