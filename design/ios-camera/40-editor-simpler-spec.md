# Photo editor, simpler still: coding spec for page 40

Source of truth: page **40 Editor simpler, round 2** in `RawBoy PhotoCam.figcraft` (export: `screens/40-editor-simpler.png`). It replaces page 38's layout. Page 38 is no longer in the design file; its spec (`38-editor-simplified-spec.md`) stays, and where the two differ, this file wins.
Scope: iOS RawBoy Camera, `ios/Camera/edit/`. All choices were settled by Alex on 2026-12-25. **No code until he says so.**
Checked by expert review only (heuristics, walkthrough, one iOS guideline checklist), not with real users.

## The idea

The first level holds what most photos need. Everything else is one step deeper and always in the same place. No function is removed.

## Rules

1. **Four tabs**: Look, Adjust, Retouch, Crop (104 pt each). Light, Color and Detail are merged into Adjust. A tab that holds edits has a small yellow dot.
2. The editor always opens on Adjust (Alex 2026-12-26), whatever tab was used last.
3. **One row, one ruler.** The row holds dial names with their numbers; the ruler turns the selected one. Every dial always shows its number: at its default the name is white 72% and the number white 40%, regular; changed is white; selected is yellow, name and number. No underline.
4. **Only dial names scroll.** Pills that act (Auto, Invert, Brush, Erase, Reset, More ›) are pinned at the row's ends and never leave the screen. The scrolling edge fades.
5. **Every ruler says what it turns**: the row's selected name, or, where there is no row (Look: `Strength`; Curve: `Out 204`; Levels: `Black 13`), a label by the ruler or in its bubble.
6. **One rule for everything on the photo**: touch to select, drag to change, `⋯` for the rare. Gradient, radial, brush, face.
7. **One name per thing**: Look (not Film), Effects (not After film, Finish or Fine-tune), Warmth (not Temperature), White balance (not White point), Feather (not Softness, also for the brush), JPEG (not JPG), Eye whites, Choose parts. The list is `Local edits` and each thing in it is a local edit: never layer or mask in what the user reads, except `Edit mask` and `Invert mask`, which act on the shape. No `Base`; `Luma` becomes `Light` in the channel bar; the `2.5×` tag in Lab gets a magnifier icon (not drawn).
8. The layers button stays left of the ruler in every tab and state. Panels (Presets) end above the ruler strip, so it stays visible; only Local edits itself and its `What to change?` step may cover it. Landscape: under the ruler. A tip names it once, the first time Adjust is opened (frame `tip_layers`).
9. A selected dial is always in view: the row scrolls to it. Where the row is cut, the last name is half shown and fades.

## Look

Cards of looks, the `Strength` ruler, and **`Effects ›`** right of the ruler (frame `look`), on RAW and on JPEG.

### Effects: the one place for every effect

Alex's model (2026-12-25): every effect is here, can be turned on and off, also one the shot was not taken with, and the result shows at once. The name follows the camera's `FX` / "Film effects" panel, and `Frame` and `Light leak` keep its names and order.

`Effects ›` turns the row into `‹ Look` and six cells; the photo stays whole (frame `fx_main`):

| Cell | Shows | Ruler / tap |
| --- | --- | --- |
| Grain | `Off` or its strength | ruler |
| Bloom | `Off` or its strength | ruler |
| Halation | `Off` or its strength | ruler |
| Frame | `Off`, `Film`, `Date` | a tap opens `‹ Effects` with the choices None, Film frame, Date stamp (frame `fx_frame`); date format and style follow the camera's settings |
| Light leak | `Off` or its strength | ruler 0 to 100; pinned `Another` gives a new random one (frame `fx_leak`) |
| Tone | `Off` or `On` | a tap opens `‹ Effects` with Exposure, Contrast, Warmth, Saturation, pinned `Reset` and `Curve ›` (frames `fx_tone`, `all_s_finish_curve`): what After film / Finish was |

- A pinned **eye** at the row's right turns the selected effect on and off. Off = not applied; its value is remembered. Turning the ruler of an effect that is off turns it on.
- An effect the shot did not have starts at a sensible strength when turned on (frame `fx_add`): Grain 100 with a film stock (the stock's own) or 25 without, Bloom 30, Halation 25, Light leak 60 with a random leak, Frame = Film frame. Tune these on the phone.
- What the shot was taken with is prefilled and on: the leak's type, place and seed are already in the RAW recipe; the frame and date stamp have to be added to the recipe (today they are only baked into the JPEG and the preview).
- Grain, Bloom and Halation live only here. They are no longer in Adjust › More.
- The photo always shows exactly what will be exported; the export sheet has no controls for these.
- Landscape: the same six as the list, the eye under the ruler (frame `land_fx`). iPhone SE: the same row, three cells in view.
- **JPEG** (frame `fx_jpeg`; Alex 2026-12-25: an effect already in the JPEG must not be added a second time). A cell whose effect was shot into the JPEG is locked: its value reads `In photo`, dimmed, with no eye and no ruler; a tap on it shows `Already in this JPEG`. The other cells are added as on a RAW (in code the effect dials are not limited to RAW: `EditDial.effects(shot:)`; leak and frame are new for both kinds). `Tone` is always free. In Look the shot's own film is marked the same way: the `As shot` card carries `In photo`; choosing another look on top stays allowed.
- **How the app knows (code later):** at save, write the list of what was baked (film, grain, bloom, halation, light leak, frame or date) into the app's record of the shot and into the JPEG's own metadata, so it survives a reinstall. A RAW + JPEG pair already has the RAW's recipe: use it. Today a JPEG-only shot stores no recipe. A JPEG with no such record (older shots, other apps) is unknown: nothing is locked and everything can be added.
- Alex suggested the frame as a separate layer; it is a separate switchable cell here and not in Local edits, because that list is for parts of the photo with masks, and a frame has neither a mask nor the eight dials.

## Adjust

Row: `Auto` (pinned left), then Exposure, Contrast, Highlights, Shadows, Warmth, Saturation, and `More ›` pinned right (frames `adjust`, `adjust2`). A yellow dot on `More ›` says something inside is changed; the row never opens by itself.

**More (Alex picked this on 2026-12-26; the tile panel is gone).** `More ›` does not open a panel. It turns the row into `‹ Adjust` and the rest of the dials, in this order, scrolling: Whites, Blacks, Local contrast, Tint, White balance (reads `Pick`; a tap starts the picker, and while it is open the row shows Warmth and Tint, frame `all_s_picker`), Sharpening, Noise, Color noise. `Curve ›` is pinned at the right and opens the curve with the `Curve | Levels` switch on the photo; its back chip says `Adjust`. Frames `more`, `more2`.

- The photo is never covered and does not move: only the row's contents change.
- The ruler turns the selected dial at once; the row opens with its first changed dial selected, else Whites.
- `‹ Adjust` goes back to the six main dials. The yellow dot on `More ›` still says something here is changed.
- Landscape has no More: the list simply goes on after Saturation, under a small `MORE LIGHT` / `COLOR` / `DETAIL` header for each group, and `Curve ›` sits under the ruler (frame `land_more`).
- iPhone SE: the same row, three dials in view.
- Any dial the build has that is not named here goes into this row; check against `controls()` in `PhotoEditorView.swift` so that none is lost.

## A part of the photo (Local edits)

Page 41 (2026-12-26) changes this: Sky and Ground are two rows, `What to change?` opens at once while there are no local edits, the switches stand on the photo, the other tabs open with one tap and Retouch without a face opens Heal.

- The layers button opens **Local edits** (frame `layers`): the parts, then `Whole photo` at the bottom. Empty state: `No local edits yet` and one line on what `+` does (frame `empty_local`).
- `+` asks **What to change?** (frame `add`). Same five kinds as today, named by purpose, the technical word in the small line: A spot (radial), Sky or ground (gradient), Paint it (brush), Everything again (full frame), A face.
- A part's `⋯` menu (frame `x_v_layer_menu`): **`Edit mask`** first (Alex's own ask), then Invert mask, Rename, Duplicate, Copy, Reset adjustments, Delete.
- A selected part (frame `layer`): the top shows its name on a yellow pill with `✕`, one tap back to the whole photo; the list path stays too. The row starts with a persistent **`Adjust | Mask`** switch. `Adjust` shows the part's eight dials in one scrolling row (Exposure, Contrast, Highlights, Shadows, Clarity, Warmth, Tint, Saturation) and pinned `Curve ›`; a part has no More. `Mask` shows Strength, Bend (gradient; how soft it is = the distance between its lines, turning = the turn handle) or Feather, Strength (radial) or Size, Feather, Flow, Strength and the `Auto edge` switch as the last cell (brush), then pinned Invert, Brush or Paint, Erase (frames `x_a_mask`, `all_s_radial`, `all_s_brush`).
- **Handles are live as soon as a part is selected**, in both positions of the switch (frames `step1` to `step4`). 30 pt white discs with an icon, touch area 44: arrows = start and end, cross = move, round arrow = turn. A start or end handle follows the finger freely while the other end stays. A handle stops 22 pt inside the photo's edge. A finger elsewhere on the photo acts as for the whole photo.
- **The mask is tinted only while a finger is on a handle or the brush paints**, and for one second when a part is selected (so a brushed part, which has no handles, is seen). Red, with white lines at its edges; blue when the mean colour under the mask is red or orange (hue 345° to 40°, saturation over 0.35), so on an orange sky blue wins (frame `blue_tint`). Tags `No effect` and `Full effect` sit on a gradient's lines while it is tinted.
- While Local edits is open or a part is selected, every other part has a small pin on the photo; a tap on it selects that part (frame `pins`).
- The other three tabs are dimmed while a part is selected; a tap on one says `Only for the whole photo`.

## Retouch

`Skin | Eyes & teeth | Heal` is a visible switch at the row's start, not a list (frames `face`, `heal`, `all_s_eyes`). The row then holds `Auto` and the section's dials, all of them, scrolling: Skin 7, Eyes & teeth 5 (Eye whites, Iris light, Iris color, Sharpness, Teeth), Heal 3 (Size, Feather, Opacity). Heal shows `Tap a blemish` on the photo until the first spot. An eye button at the photo's lower right, in every Skin and Eyes & teeth state, tints the skin area like a mask and draws the face's outline; features left out are dashed. No face found: frame `all_s_noface`.

## Top bar, menu, counter

As page 38: Back, Undo, Redo (always there, dimmed), name, Export (always opens its sheet), `⋯` with five items (Copy edits, Paste edits, Presets…, Show histogram, Revert to original). Paste pastes everything except the crop and the healing spots; the card after it has `Choose parts` (frames `all_s_matched`, `all_s_pasted_layers`); it stays 8 s without local edits, and until `✕`, `Move` or the next edit with them. `Move` lives only on that card, also on first open after a gallery paste. The exposure switch on the card is labelled `Match exposure`. Histogram, when shown, labels its red dot: `2.7% clipped` (frame `histo`).

### Which file, and what the label says

Alex, 2026-12-25: no `RAW | JPEG` switch. A shot with a RAW is edited as its RAW, a shot without one as its JPEG or HEIC. The pair's JPEG stays in Photos as it is.

- **Editor** (component `Editor/Counter`, every frame; `x_v_file`): the counter `3 of 8 ⌄` stands alone and opens the photo strip. Beside it, in a paler pill that is no button, the file being edited: `RAW`, `JPEG` or `HEIC`. The same in Curve and Levels and in landscape.
- **Gallery viewer** (component `Gallery/Place`; pages 03, 38, 39): the label says what is on screen, the count stands apart. One file: `RAW` or `JPEG`. A pair: `JPEG + RAW`, the first (semibold) is the one shown. Without edits that is the camera's JPEG; with edits on the RAW it is `RAW + JPEG`.
- **Grid**: the same label on the tile. `JPEG` everywhere, never `JPG`.
- **A pair whose JPEG was edited before this change** keeps those edits: it opens as its JPEG, labelled so, until `Revert to original`; from then on it is its RAW.

## First open

Opens on Adjust with one tip, once: `Touch and hold to compare` (frame `first_open`).

## Landscape and small screens

Landscape (frames `land_*`, 14 of them, Look and Crop included): the tab column has the same four tabs, 72 pt each. Under the ruler, left to right: the layers button, the pinned pills (`Auto`, `More ›`, `Reset`, `Curve ›`, `Invert`, `Brush`, `Effects ›`), and `↺` at the right in every state that has a ruler value. Switches (`Adjust | Mask`, `Skin | Eyes & teeth | Heal`) sit above the list; a back chip (`‹ Adjust`, `‹ Effects`) takes the title's place at the top of the column; a selected part shows `Name ✕` there and dims the other tabs.
iPhone SE, 375 × 667 (frame `se_adjust`, a size sketch): top bar at y 20, photo 334 × 445, row of 44 pt with Auto, three names at an 84 pt pitch and `More ›`, ruler of 52 pt, tabs of 88 × 46 pt. Nothing is dropped; fewer names fit before scrolling.

## Where each control of today goes

| Today | On page 40 |
| --- | --- |
| Tab Look: looks, strength | Look, unchanged, plus `Effects ›` |
| Tab Light: Exposure, Contrast, Highlights, Shadows | Adjust, main row |
| Tab Light: Whites, Blacks, Local contrast | Adjust › `More ›` row |
| Levels, Curve (RGB, Light, R, G, B, Lab) | Adjust › `More ›` › pinned `Curve ›` |
| Tab Color: Temperature, Saturation | Adjust, main row (Temperature is named Warmth) |
| Tab Color: Tint, white balance picker | Adjust › `More ›` row |
| Tab Detail: Sharpening, Noise, Color noise | Adjust › `More ›` row |
| Tab Detail: Grain, Bloom, Halation | Look › `Effects ›` |
| Auto (per tab) | `Auto` pinned in the Adjust row; Retouch keeps its own |
| Tab Retouch: Skin, Eyes & teeth, Heal | Retouch, switch `Skin | Eyes | Heal` |
| Tab Crop | Crop, unchanged |
| Finish / After film (row in the layer list), its on/off | Look › `Effects ›` › Tone, the eye |
| Random light leak of the shot (no control today) | Look › `Effects ›` › Light leak |
| Film frame, date stamp of the shot (no control today) | Look › `Effects ›` › Frame |
| Layer ⋯: Copy this layer, Reset adjustments, Invert mask, Rename, Duplicate, Delete | the part's ⋯ menu, after `Edit mask` |
| Layers list, Add layer | Local edits, `What to change?` |
| `Mask ›` pill, `‹ layer` back chip | `Adjust | Mask` switch |
| ✕ on the layer label / two taps through the list | `✕` on the part's pill at the top; the list path stays |
| Mask dials Rotate, Show mask | the turn handle and two fingers; the tint while dragging and for a second on selecting |
| Part: Clarity, Tint, part's Curve and Levels | the part's scrolling row; pinned `Curve ›` |
| Brush: Size, Softness, Flow, Paint, Erase, Auto edge | Mask position of the switch, pills pinned |
| ⋯: Copy some edits… | `Choose parts` on the card after Paste |
| ⋯: Move all masks | `Move` on the pasted card |
| ⋯: Edit the JPEG instead | removed: a pair is edited as its RAW |
| ⋯: Export settings… | the Export button's sheet |
| ⋯: Save preset…, presets | `Presets…` in ⋯ |
| Histogram | `Show histogram` in ⋯ |
| File badge, photo strip | the counter `3 of 8 ⌄` with the strip under it, and the file's name beside it |

## Tap count (from the drawings, not measured)

Quick fix 6 → 6; darker sky 6 → 5; move an existing mask 4 → 2–3; face retouch 2 → 2; copy to a series 5 + N → 5 + N; export 2 → 2; sharpening or noise 2 → 4. Everyday tasks do not get shorter; there are fewer places to look, and rare dials are two taps further. Alex accepted this (he uses sharpening and noise rarely).

## Curve channels: RGB | Lab, no "Light" (Alex agreed on 2026-12-26)

Today the curve's row holds two groups, `RGB · Light · R · G · B` and `L · a · b`; `Light` and `L` are the same channel (OKLab lightness, `ToneChannel.luma`) and the Lab group sits beyond the row's edge.

- On the photo, left of `Curve | Levels`, a second switch `RGB | Lab` (frames `all_a_curve`, `all_s_lab_a`, `land_l_curve`, `land_l_lab`). Only in Curve; Levels has none.
- RGB: the channel bar is `RGB · R · G · B` (component `Editor/RGB Channel Bar`, Channel=RGB, Red, Green, Blue). Lab: `L · a · b` (`Editor/Lab Channel Bar`). Nothing scrolls.
- The word `Light` is not used for a channel anywhere. Levels' bar is `RGB · L · R · G · B` (frame `all_a_levels`): the same lightness, the same name as in the curve.
- Every channel is in sight on every phone and in every language: where the row is too narrow, Auto and Reset become icons (`wand.and.stars`, `arrow.counterclockwise`; not drawn), then the channels get narrower, 32 pt at least.
- The switch remembers its side per photo while the editor is open. A dot on `RGB` or `Lab` in the switch says that side has a changed curve (not drawn).
- Same on a part's curve and on Effects › Tone's curve (frames `all_s_layer_curve`, `all_s_finish_curve`).

## Export and All Photos (Alex said ok on 2026-12-26)

One Export everywhere: the editor's share button, a single photo's toolbar and a multi-selection all open the same sheet (frames `ex_sheet`, `ex_sheet_multi`, `ex_sheet_raw`, `ex_progress`, `land_export`, `ex_se`).

- Title `Export`, under it `1 photo` or `4 photos`. No `This photo | All edited` switch: what is exported is what was open or selected.
- Format chips: JPEG, HEIC, PNG, TIFF, `RAW + edits`. `RAW + edits` was the `Share RAW + edits` link; it hides Dimensions, Color and Quality and says `The RAW files with your edits beside them, for RawBoy on a computer.`
- Dimensions, Color, Quality, Include location and File size apply to every selected photo; File size is the total.
- Two actions at the bottom, side by side: `Save to Photos` (primary) and `Share`. For `RAW + edits` the first is `Save to Files`, because Photos does not keep the edits file (my proposal, to confirm).
- Progress: `Exporting 2 of 4`, a bar, `Stop`. Stop ends at once; photos already exported stay.
- Landscape: a centred card in two columns. iPhone SE: the same sheet, nearly full height, nothing dropped.

Gallery (frames `ex_viewer`, `ex_select`):

- A visible `All Photos` pill at the top of the single-photo view, left of `⋯`; it replaces `⋯ › Grid view`.
- Single photo toolbar: Export, Info, Edit, Delete (Share and Save copy become Export).
- All Photos › `Select`: toolbar Export, Paste edits, Delete.
- Landscape: the single photo has its title, `All Photos`, Reject / Keep and the toolbar in a column right of the photo (frame `land_viewer`); the selection grid is five in a row with the actions in a column at the right (frame `land_select`).
- Components (page 00 Design System): `Export/Format Chip` (State=Off, On; width follows the label) and `Export/Action Button` (Kind=Primary, Secondary; any width). The editor's export frame `x_a_export` is this same sheet.

## Keep and Reject lead somewhere (Alex agreed on 2026-12-26)

Today Keep / Reject only mark a photo (kept in the app's own file, shown in the caption and on the grid, `Kept` filter); nothing uses the Reject mark. Two additions in All Photos (frames `cull_grid`, `cull_selected`, `cull_confirm`, `land_cull`):

- While any photo is marked, the grid has a standard iOS bottom toolbar (49 pt above the home indicator, hairline on top) with two text buttons, 17 pt, at the 16 pt margins: `Select Kept (3)` on the left in the accent colour and `Delete Rejected (4)` on the right in red. A button whose count is 0 is not shown; with no marks there is no toolbar. Landscape: the same toolbar, compact, inside the safe area.
- The grid's top bar is a standard navigation bar: close at the left, the title centred (`All Photos`, or `3 Selected` in Select), `Select` / `Done` at the right; in landscape inside the safe area. In Select in landscape the toolbar shows the three icons without labels.
- Marks on tiles are `Gallery/Pick Badge` (Keep, Reject) at the tile's top left, rejected tiles dimmed; the alert is `Alert/Two Buttons` with a red `Delete`. iPhone SE: the same bars, three tiles of 124 pt in a row (frame `cull_se`).
- `Select Kept` enters Select with every kept photo selected; from there the usual toolbar: Export, Paste edits, Delete.
- `Delete Rejected` deletes every rejected photo after one confirmation. For photos in Photos, iOS shows its own confirmation, so the app adds none; for photos kept inside the app, the app's alert `Delete 4 Rejected Photos?` with Cancel and Delete. Both files of a RAW + JPEG pair go. Their marks are dropped.
- The counts follow the filter chip in force (All, Photos, RAW, Video).

## Later, not in this design

- Vignette for the whole photo, Clarity for the whole photo, a Feather value for the gradient: the engine has none of them today, so they are not drawn.
- Automatic parts "Subject" and "Sky": new engine work.
- **Recipe copy inside the DNG** (Alex agreed 2026-12-25, code later, no screen): the shot's recipe (look, grain, light leak, frame) is embedded in the RAW at save and read when the app's own recipe is missing, so a photo looks as shot after a reinstall or on a new phone. New photos only; later edits made in the editor stay in the app for now.
- Not drawn, small: the magnifier on the Lab `2.5×` tag; a label for the highlight and shadow warning colours (`all_s_clip`); `✕` on the sheets (they have a grabber); a different glyph for the turn handle.
- Gallery screens are unchanged; they are section 15 at the bottom of page 40.
