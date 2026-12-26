# RawBoy Camera design system (iOS)

`RawBoy PhotoCam.figcraft` is the design file, made with FigCraft (an interface design app: pages, frames,
components, variables). Open it in FigCraft. PNG exports are `00-design-system.png` and `screens/`, icons in `assets/`.
The source of truth is the code in `ios/Camera`; the file follows it.

Pages:

| Page | Content |
|---|---|
| 00 Design System | colours, type, components |
| 01 Viewfinder | photo, film list, video recording, manual controls |
| 03 Screens | frames, licences, about, gallery, viewer, info |
| 04 Flow | flow between screens |
| 07 Notifications | message levels, placement, the message catalogue |
| 08 UX principles | layout and interaction rules |
| 09 Manual row | manual controls: the dial, its values, auto and locks |
| 15 Info panel | readout, histogram and lock chip: rules, sizes, iPhone SE, worst case |
| 16 Settings | short root list with subpages; row names and hints come from the code; "How to use". Not in code: "Save to" at the top of Saving (page 39) |
| 17 Swipes | vertical swipe (EV; shutter in full manual), film swipe with the animated name |
| 18 Fixed zones | the controls keep their places whatever the frame is (photo 4:3, video 16:9) |
| 19 Idle | idle power saving: the Tripod mark, dimmed and sleeping viewfinder |
| 20 Landscape & video | landscape: picture at full height, two narrow columns; portrait video: 9:16 under the controls |
| 21 B&W toggle | B&W beside the shutter; sideways a chip beside the film name |
| 22 Timelapse | partly in code: quick timelapse, editor, export, gallery, free space. Not in code: Interval, RAW, SSD, JPEG XL frames. Tile 6b: the line about the iPhone backup. The Interval screens here are the first sketch: see page 43 |
| 23 Tracking | subject tracking: tap to track, states and settings |
| 24 Photo editing | earlier proposal, replaced by page 37: Edit in the gallery viewer, Look / Light / Color / Crop, RAW only |
| 25 Film effects | FX button beside the shutter: light leak and frame panel, dots, Effects section in Settings; landscape chips |
| 26 Video stabilization | stabilization button: on / off / recording, both orientations |
| 27 Manual panel | manual panel over the picture, video and photo |
| 28 Merge button | Burst merge button beside the flash (On, Auto, Off, capturing, stacking: the sheets spring together and open beside the frame count, unsaved), seconds on the shutter, "Hold still"; a long save shows on the gallery button |
| 29 LONG controls | LONG mode: preset and duration in the film name row, both orientations |
| 30 LONG sharp subject | LONG: tracking chip and the result sheet; screen 4 asks before a swipe throws an unsaved exposure away |
| 31 Night photo | partly in code: capsule, series, messages. Not in code: landscape button, Settings section, Help topic, moon mark on the thumbnail |
| 32 Deeper RAW (DR) | partly in code: DR column and pill, Off / Auto / +1 / +2. Not in code: notices, badge, Night + DR, Settings and Help |
| 33 Double exposure | chip in the lens row, hold menu with four blend modes |
| 34 Stacking ring | how many frames are merged: ring and badge on the shutter |
| 35 QR code | QR bar above the lens row: link and email variants, rules; how a link's real domain is kept in view |
| 36 Overlays | grid, focus loupe, photo shape shading |
| 37 Photo editor | in code since 2026-12-25 in the simpler form of page 40; no PNG export, open the page in FigCraft: RAW and JPEG editor from the gallery, photo strip, layers, Levels and Curve (on the photo), copy and paste of edits, Revert to original (as shot, any time), saving a copy with format, dimensions, quality and estimated file size, landscape. Face retouch (skin, eyes, teeth, heal, several faces), Keep / Reject, own presets, clipping view. White balance picker, series matching on paste, iCloud / offline / deleted states, one-tap export, restore after a crash, Lab curves, Display P3 or sRGB export. The page is split into build stages (1 to 11, with 1б for the wide colour base), including layers with radial, gradient and brush masks, copying edits with all layers, and the Finish step after film, top to bottom, with an overview strip; screen numbers are the same as before. Faces are drawn, never photos. Color Editor is the second step |
| 38 Editor simplified | approved 2026-12-25, in code together with page 40: the whole photo editor of page 37 with less on screen at once, about 80 screens, portrait and landscape. The name of what is edited (the whole photo or a layer) at the top, the layers button left of the ruler in every tab, names above one ruler, a number only where a value was changed, «Curve ›» pinned in the Light row with Levels inside, the photo strip behind the «3 / 8» counter, rare actions in ⋯, Export always opens its sheet, «Whole photo» as the base row of the layer list, a first-open hint for before and after, Halation in Detail. Page 37 is unchanged. For coding: [38-editor-simplified-spec.md](38-editor-simplified-spec.md) |
| 39 Лише в RawBoy | approved 2026-12-25, in code: "Save to" Photos or only in RawBoy for photos and video, the box mark on the viewfinder thumbnail and in the gallery, To Photos, deleting, storage used, no Photos access. For coding: [39-only-in-rawboy-spec.md](39-only-in-rawboy-spec.md) |
| 40 Editor simpler, round 2 | choices settled by Alex 2026-12-25, in code; spec: [40-editor-simpler-spec.md](40-editor-simpler-spec.md): the editor of page 38 simplified further. Four tabs (Look, Adjust, Retouch, Crop), six main dials in Adjust and the rest grouped behind More, parts of the photo named by purpose, mask handles live as soon as a part is selected, Effects in Look in place of After film, no `RAW | JPEG` switch (a pair is edited as its RAW; the label beside the counter and in the gallery names the file on screen), a tap count for seven tasks and an assessment of each idea. Page 38 stays as the state to compare with |
| 41 Editor, fewer taps | approved 2026-12-26, in code: six changes to page 40 after a usability review. Sky and Ground as separate rows and the layers button opening "What to change?" at once while there are no local edits (two taps), no photo paging while a local edit is selected, Auto and More as icons so more dials fit, Skin / Eyes & teeth / Heal and Adjust / Mask as a switch on the photo, the number of local edits on the layers button, tabs that open directly from a local edit, Retouch without a face opening Heal. Also iPhone SE, landscape, one yellow in the export sheet, no gradient lines in Crop after a paste |
| 42 Grid, level, frame | approved 2026-12-26, in code. The grid, the level and the frame shapes are already in code, but only in Settings; new is quick access: a FRAME column (КАДР) in the manual panel with the shape chips, the grid switch on the left and the level switch on the right. The grid divides the chosen shape, not the whole viewfinder; only the JPEG is cropped, the DNG stays whole |
| 43 RAW timelapse | approved 2026-12-26, in code except reduced RAW, JPEG XL and the ZIP of originals: the Interval mode from setup to export. Section 5 (`43-fast-export.png`), in code: a fast 1080p and a final 4K video, the time they take, the iPhone's share menu. Section 6 (`43-one-screen-setup.png`), in code: interval, duration and format side by side with a live summary (frames, video, size, free space), a blocked start when it does not fit, HEIC and JPEG frames; it replaces the RAW button and the space widget of section 1. Replaces the interval sketches of page 22. Interval, duration, a Smooth exposure switch (off by default, set before the start; a closable hint says what it does), RAW format with the size of the series, SSD, too little space, shooting, dimmed screen, early endings, library, editing the whole series, export. Sizes and hours are estimates. Section 7 (`43-ux-review.png`, drawn 2026-12-26 after a UX review, approved 2026-12-26, in code): a warning that locking or leaving ends the series (before and during it, and on the dark screen), a missing charger, a format the lens lacks, why Smooth exposure is off, Minimise and a confirmed stop of an export, clearer delete texts |

PNG exports in `screens/` are named after the page numbers.

Setting up FigCraft and its MCP server for Claude Code (macOS, Windows): [FIGCRAFT_SETUP.md](FIGCRAFT_SETUP.md) (in Ukrainian).

## Rule: keep the design system current

A change to how RawBoy Camera on iOS looks (a new screen, a new component, a new look for an existing one) is drawn here first, then coded. Bug fixes, crashes, heat, texts and anything else that leaves the look alone need no design step.

Ask before editing the `.figcraft`: it is an archive, so git can't merge two versions.

Any new or changed UI first becomes (or updates) a component on page 00 Design System; screens then use instances of it, with fills bound to the RB Tokens variables and text bound to the RB text styles. No one-off copies. Update this file's page table and the `.figcraft` in the same change as the code.

Not committed: local backup copies of the file and `ref/` (reference screenshots from a phone).

## Still open

- Pages marked "partly in code" or "proposal" above show UI that is not built; captions on those frames say so.
