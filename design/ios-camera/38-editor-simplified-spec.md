# Photo editor, simplified: coding spec

Source of truth: page **38 Editor simplified** in `RawBoy PhotoCam.figcraft` (export: `screens/38-editor-simplified.png`).
Page 37 is the editor as built today; page 38 replaces its layout, not its features. Both pages were later removed from the design file (replaced by page 40).
Scope: iOS RawBoy Camera, `ios/Camera/edit/`. Decisions by Alex on 2026-12-25.

This was checked by an expert review (heuristics, cognitive walkthrough, Apple HIG), not by a test with real users.

## Rules

1. One thing is constant on screen: top bar, photo, one row of names, one ruler, tabs. Nothing else is permanent.
2. The top centre shows **what is edited** as plain text, not a button: `Whole photo` (white 72%) or the layer's name / `After film` (yellow `#FFD64F`).
3. The **layers button** sits left of the ruler in every tab, also in Look and Crop. Dark when the whole photo is edited, yellow with a black icon when a layer is. Landscape: under the ruler, left.
4. The row above the ruler holds three kinds of labels:
   - plain name = a dial the ruler turns, always with its number, 0 included. Selected: name and number yellow. Changed: white. Untouched (at its default): name white 72%, number white 40%, regular weight. No underline.
   - dark pill = an action done by one tap (Auto, Reset, Aspect, Rotate, Flip, Invert, Brush, Show).
   - dark pill with `›` = opens a mode (`Mask ›`, `Curve ›`). In a mode the row starts with a `‹ back` chip named after where it returns to.
   - a thin vertical line separates groups.
5. Every dial shows its number at all times; brightness tells what was changed.
6. Unavailable things are dimmed, never hidden (tabs while a layer is edited, Redo).

## Sizes (portrait, 440 pt wide frame)

| Element | Position and size |
| --- | --- |
| Top bar | y 56, height 44. Back, Undo, Redo left; name centred (12 pt semibold); Export and `⋯` right |
| Photo | x 4, y 104, 432 × 576. It never moves or resizes when controls change |
| Counter `3 / 8 · RAW ⌄` | on the photo, top left (x 16, y 116), height 24, touch area 44 |
| Row of names | y 708, cell 84 × 48 at a 76 pt pitch, label 11 pt semibold, number 15 pt semibold |
| Action pill | height 32, radius 16, 11 pt semibold, fill `#292929` |
| Pinned `Curve ›` | x 376, y 716, 60 × 32, a divider at x 370 |
| Ruler | y 770, height 72 |
| Layers button | x 12, y 786, 36 pt circle, touch area 44 |
| Reset value `↺` | x 388, y 786, 36 pt circle; shown only while the selected value differs from its default |
| Tabs | y 846, height 56, six tabs of 70 pt |

Landscape (956 × 440): photo left, a 212 pt column at x 662 with the name on top (y 23), rows of values, the ruler at y 292, then at y 382 the layers button (x 664) and the pills (`Curve ›`, `Auto`); tab column at x 884.

## What moves where (against today's code)

| Today | Becomes |
| --- | --- |
| File badge (RAW / JPEG) in the top bar | part of the counter on the photo: `3 / 8 · RAW` |
| Photo strip always under the photo | hidden; a tap on the counter drops it over the photo's top edge. Swipe on the photo still changes photos |
| Histogram always on the photo | off by default; `Show histogram` in `⋯` |
| Segment Basic / Levels / Curve | gone. `Curve ›` is pinned at the right end of the Light row and stays while the names scroll. A dot on it says the curve is changed. Inside, a `Curve · Levels` switch sits on the photo, top right |
| Segment Sharp & noise / Effects in Detail | gone. One row: Sharpening, Noise, Color noise, divider, Grain, Vignette, Bloom, **Halation** |
| Segment Mask / Basic / Levels / Curve on a layer | `Mask ›` is the first pill of the layer's row; `Curve ›` pinned as for the whole photo |
| `AutoButton` right of the ruler | `Auto` pill, first in the row |
| `LayersButton` left of the ruler | stays there, now in every tab, and turns yellow while a layer is edited |
| `LayerLabel` (yellow pill with ✕ on the photo) | gone. The name is in the top bar |
| Reset by double tap only | double tap stays; the `↺` button right of the ruler is added |
| Redo appears after an undo | always in place, dimmed when there is nothing to redo |
| Finish as its own place | a row `After film` at the top of the layer list, with a `⋯` menu like any layer |
| Retouch groups as a segment | a group chip at the row's start (Skin ⌄, Eyes & teeth, Heal) |
| Crop's row of buttons | three dials (Straighten, Vertical, Horizontal), divider, pills Aspect, Rotate, Flip |

## Layers

- The layer list rises from the layers button and covers the row and the ruler. Header: `Layers`, `4 of 16`, `+`, `✕`.
- Order from the top: `After film` (Finish), the mask layers, then **`Whole photo · Base`** at the bottom. Today `LayersPanel` lists only mask layers: the base row is new and is always there.
- A tap on a row selects it for editing and closes the list. The row being edited has a yellow outline; this is the only selection style.
- The main photo is the base layer: it can be selected and edited at any time, however many layers lie above.
- Leaving a layer takes two taps: the layers button, then `Whole photo`. In code this is `LayerEditor.leave()` called from the base row, replacing the ✕ on `LayerLabel`.
- While a layer is edited, the tabs it has no controls for are dimmed. A tap on a dimmed tab should say `Only for the whole photo`.
- `Add layer` (the `+`) keeps its list of types; the type without a mask is named `Full frame`.

## Export

The Export button **always opens the export sheet**. Today `PhotoExporter.tap` saves at once with the last choice after the first time; it must call `openSheet(photo)` every time. The `Export settings…` line in `⋯` goes away.

## `⋯` menu

Five items: Copy edits, Paste edits, Presets…, Show histogram, Revert to original (asks to confirm).

- `Copy some edits…` is gone: `Paste edits` pastes everything at once except the crop and the healing spots, and the card shown after it has `Choose parts`, which opens the parts sheet (button `Paste N parts`). No extra tap on the usual path. The card stays 8 s when no layers came with the paste, and until `✕`, `Move` or the next edit when they did.
- `Move all masks` is gone from the menu. It is only the `Move` button on the `Pasted with N layers` card. A photo that got layers pasted from the gallery grid shows that card the first time it is opened in the editor.
- `Edit the JPEG instead` is gone. Only a real RAW + JPEG pair shows a small `RAW | JPEG` switch next to the counter (frame `v_pair`); a RAW alone shows nothing.

## First-open hint

Shown once, the first time the editor opens: a card over the photo's lower edge, `Touch and hold to compare` / `Hold the photo to see it before your edits.`, with a `✕`. It goes away on the `✕` or on the first touch-and-hold of the photo, and never comes back. TipKit fits.

## Halation

New dial `Halation`, 0–100, default 0, in Detail right after Bloom (page 38, frame `a_detail_fx`). The engine side is on the local branch `claude/project-thread-1sqwxg`. With it the effects group is four names and still fits one screen width.

## Checked against Apple's rules

Touch areas are at least 44 pt, text at least 11 pt, selection is never shown by colour alone (underline, number, name), Export opens a standard sheet, Revert asks to confirm. One deviation, kept on purpose: six tabs.

## Still weak, not solved here

- A newcomer looks for "mask" or "select", not "layers", to edit a part of the photo.
- Crop has no Reset of its own.
- `After film` and `Finish` are clear to the owner, less so to a newcomer.

## Masks (round 2, after Alex tried the build on 2026-12-25)

What the build does today (simulator): a new gradient opens in mask mode with three dots and a turn knob, Rotate and Bend dials, and the way back is the small `Mask ›` pill or the layer list. Alex barely found that entry.

Decided by Alex: **`Edit mask` is the first item of every layer's `⋯` menu** in the layer list, the same words for gradient, radial and brush (frame `v_layer_menu`). The other items of that menu stay as the code has them; Rename, Duplicate, Delete in the frame are placeholders.

Proposed with it (frames `a_sky`, `a_mask`, `s_radial`), waits for his yes:

1. **Handles are on the photo as soon as a layer is selected**, not only in mask mode, and can be dragged at once (`MaskPlace.grip` already hit-tests them; `takesFingers` has to hold for a selected layer when the finger lands on a handle). A finger elsewhere on the photo behaves as for the whole photo: swipe, hold to compare, pinch.
2. Handles are 30 pt white discs with an icon, touch area 44: two arrows = start and end of a gradient or a side of an ellipse, a cross = move, the round arrow = turn.
3. A start or end handle follows the finger freely while the other end stays, so a sideways drag turns the gradient. Today it only slides along the axis.
4. A handle stops 22 pt inside the photo's edge on screen, so it can always be grabbed again; the mask itself may reach past the edge.
5. While a mask is edited (mask mode, or a handle is held) the mask lies in red over the photo, also for a new layer with no adjustments yet. Tags `No effect` and `Full effect` sit on a gradient's two lines.
6. Gradient softness is the distance between the lines: the row shows it as `Feather`, as Radial has. Row in mask mode: back chip, Strength, Feather, Bend (gradient) or Feather, Strength (radial), divider, Invert, Brush. `Rotate` leaves the row (the knob and two fingers turn), `Show` leaves it (the mask is always shown while edited).
7. The top bar says `Bottom · mask` in mask mode.

## Open choices (frames in section 19 of the page)

- **Retouch, show the face** (decided by Alex 2026-12-25): a small eye button by the face chips tints the skin area like a mask and draws the outline of the face (`v_face_b`); features left out are dashed.
- **After film**: A (`v_film_a`): stays in the layer list as `Final touches` / `Over film`. B (`v_film_b`): a `Fine-tune ›` pill in the Look tab, and the row leaves the layer list. Recommended: B.

## Coding can start on

Decided: numbers at every dial and no underline; the five-item `⋯`; Move only on the pasted card (and on first open after a gallery paste); the RAW | JPEG switch for pairs only; `Edit mask` in the layer's `⋯`.
Waits for Alex: live handles and the rest of the mask list above, the face display, After film.
