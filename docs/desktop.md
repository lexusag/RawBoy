# RawBoy Desktop (macOS, in development)

RawBoy's editor as a native Mac app (SwiftUI + Metal, the iOS engine). Phase 1 is "RawBoy at iOS level + edits in sidecars + keyboard and mouse". Needs Apple Silicon (the Swift engine uses `Float16`) and macOS 15.

## Photos and sidecars
- Open with ⌘O, drop a file on the window, or Finder's Open With (which opens Browse). RAW, HEIC, JPEG, PNG and TIFF open in place (never copied).
- Edits are written to the photo's XMP sidecar as you work: `rawboy:Develop`, the same JSON as RawBoy on the web. The file is NAME.xmp next to the photo, else darktable's NAME.EXT.xmp, else a new NAME.xmp. Only that field changes; everything else in an existing sidecar is kept. Writes happen 800 ms after the last change, when another photo opens, when the app goes to the background and on quit. Quitting (or closing the window) while an export, Auto Dev, Auto's batch or the Packer is running, or after a sidecar write failed, asks first (Cancel / Quit Anyway; `QuitWork`).
- A photo with a sidecar reopens with its edits. One without opens as shot; Copy (⇧C) takes the previous photo's edits. RawBoy Viewer's rotation (`tiff:Orientation`) and crop are read; RawBoy's own turn wins.
- Healing brush strokes are saved in the sidecar too; web-only values (portrait retouch and others the Mac app doesn't know) are kept untouched.

## Export
⌘E: JPEG or TIFF, into the photo's folder or a folder you choose, named NAME-rawboy.jpg / .tif (an existing file of that name is replaced).

**Batch export from Pro** (Desktop only): pick photos in the filmstrip with ⌘-click or ⇧-click (⌘A or Photo › Select All in Filmstrip for the whole folder), then ⌘E: the sheet says "Export N Photos" and each photo is exported one after another with its own saved edits (its sidecar's `rawboy:Develop`; as shot without one), the open photo with its edits as they are on screen. Same options as the one-photo export (format, quality, size, frame, film scan for photos with a film stock, folder). A bar over the filmstrip shows "Exporting 3 of 12", the time left and Stop (finishes the photo being written); a failure skips to the next and is counted. The editor stays usable meanwhile: each photo is decoded in a session of its own (`Desktop/ProBatchExport.swift`, `PhotoSession.open` + `healNow` + `export`, as Auto's edited photos), so the Mac holds a second full-resolution image while it runs. A Lensfun profile chosen in the Lens section is not part of the edits and is left out. The pick: `Desktop/FilmstripSelection.swift` (tested in `FilmstripSelectionTests`).

## Window
One bar over the photo (the photo's name and exposure; Crop, Masks, Light, Heal, Presets, **Looks** (click it, then the photo: every LUT and film stock over that spot as labelled stripes, click one to use it, as on the web); Auto Dev, To Auto, Reset, Undo, Redo, Export) and the slider panel on the right: sections that open and close (Light, Curve, Colour, Primaries, Detail, Portrait, Effects, LUT, Lens; Curve starts closed, like Primaries, Portrait, Effects, LUT and Lens), each with an amber dot when it has edits and a reset for that section only. Under the photo, a **filmstrip** of the other photos in its folder (name order, a RAW + JPEG pair once): click one, or ← / →, to open the next. The phones keep their tabs.
- **Several at once.** File › New Instance (⇧⌘N), also in the Dock icon's menu, starts another RawBoy Desktop with its own window, photo and batch; its window opens a step down and right of the last. Settings, presets and caches are shared, and presets are re-read when you switch to an instance. Don't edit the same photo in two instances: the edits saved last win.

## Keys and mouse
Z 100% at the pointer, Tab or F photo only (hides the bar and the panel; Tab stays with Full Keyboard Access when that is on), D frame colour, C Crop & rotate (drag outside the frame to rotate), \ Compare, Y before/after slider (drag the divider: as shot on the left, the edit on the right), B healing brush (inside Masks: brush), E send back to Auto (inside Masks: erase), V moves masks (inside Masks), [ ] brush size, Delete removes the selected healing stroke, Esc or Return closes the tool, Space pans, ⌘Z / ⇧⌘Z, ⌘O, ⌘E, ⌘/ help. Keys are matched by physical position. The wheel zooms around the pointer; over a slider the mouse wheel moves it (Shift big, ⌘ fine; a trackpad scrolls the panel, ⌥ + scroll moves the slider); double-click resets a slider.

**Your own keys:** Settings (⌘,) › **Shortcuts** lists every command of Pro and Video, and those that work everywhere, with their keys; also the ones that have none from the start (Presets, Looks, Auto Dev, Freeze frame…). **Add**, then press the keys; a command can have several. If another command has them, it says which and offers **Use It Here Instead**. Click a key to remove it, **Reset** brings back a command's own, **Reset All** every one. Menus and tooltips show the keys as they are now, and the help (⌘/) starts with the ones you changed. Commands that work everywhere need ⌘, ⌃, ⌥ or a function key; Esc, Return and the system's keys can't be given away. Auto, Browse and Pack keep their own.

## Displays and accessibility
- **Displays.** The window's frame is restored at launch; if its display is gone, or one is unplugged or changes resolution while RawBoy is open, the window moves onto the main screen (cut down to fit if the screen is smaller; `WindowPlacement`). Full screen and Zoom are the system's and use the window's own screen. The photo is drawn tagged **sRGB**, so macOS converts it for whichever display the window is on (wide-gamut or not) and for each one as the window is dragged between them; it redraws when the window changes screen, backing scale or colour profile. The preview is SDR: no EDR/HDR output (an HDR display shows it at SDR white).
- **VoiceOver.** Sliders say their name and value ("Exposure, +0.50 EV"), with a Reset action and a hint; value readouts are buttons ("Reset Exposure, now +0.50 EV"); the tone mapper, mask, leak, effect, look and LUT choices are buttons that say selected; section titles are headings; grid photos say name, status and look, with Select/Deselect actions; the photo is "Developed photo"; messages (toasts) are announced. The mouse-only handles (masks, curve) are described as groups and the sliders do the same from the keyboard.
- **Keyboard.** With Full Keyboard Access (System Settings › Keyboard), Tab moves through the controls with a focus ring and Space presses one. Auto's grid keeps its own arrows + Return focus.
- **Reduce Motion** turns the few fades and scrolls off; **Increase Contrast** gives chips a firmer outline and fill. Not done: the mouse handles can't be moved from the keyboard (the sliders can), the VoiceOver wording was not heard on a real VoiceOver, and Differentiate Without Colour isn't handled (selected chips differ by outline and fill, and say "selected" to VoiceOver).

## Masks: Lens blur
The Masks panel's **Lens blur** slider (Adjust tab, 0..100): a round, lens-like defocus inside the layer's mask, up to 3% of the long side, where small bright lights become clean bokeh discs and the sharp part next to the mask is never smeared. The same two Metal passes as the web's two GL passes (mask radius, then disc gather) on a highlight-boosted 1536 px copy; preview, 100% and export agree. See [rawboy.md](rawboy.md), Masks.

## Film scan 1.5×
The export sheets (Pro's and Auto's) offer **Film scan** (Off / 1.5× size) when a film look is on: the photo is rendered 1.5× larger, upscaled by iterative back-projection and lightly sharpened before the grain, which is generated at the finer pitch (`ScanScale.grain` 0.86 keeps its print-size strength); the size setting then doesn't apply. It is the web's and Android's feature, ported: `shaders/scan.frag` (the very same shader, built into `scan.metal` by `gen.sh`), `metal/ScanUpscaler.swift` (six passes in float targets), `ScanScale`, `OffscreenDeveloper.render(scale:)`, `Exporter.renderBands(scale:)`. The setting belongs to the export settings, remembered with them (not stored per photo or in the `rawboy:Auto` sidecar, as on the web). Same on the iPhone.

## Packer
**Pack** (the fifth mode: the Pack tab in the bar, Mode › Pack, ⌘5, or File › Pack Raws… ⇧⌘P) is RawBoy Packer in the main window, no longer a window of its own: camera raws and DNGs re-saved as DNGs, with the same code (`dng_pack.cpp`, the Adobe DNG SDK, LibRaw), presets, formats, summary text and "Opens in" table as the web's Packer (see [packer.md](packer.md)). Drop or add raws and folders (grouped by folder, folders in the order added); **Sort** switches each folder between shoot date and file name (remembered, `packer.sort`), a click on a folder's header folds it to one line with its progress ("2 packing… · 1 done", "all done"), Collapse all / Expand all do every folder and ✕ removes one (as the web's Packer); each is read when added (camera and lens, raw data line, lens corrections in the file). **Pack as** Smallest files (Small raw), Maximum compatibility (Lossless) or Tiny copies (Micro, longest side), with Lens corrections, Keep location and Settings-in-the-file-name; Advanced: file type, quality, compression effort, preview and files at once (Auto: a third of the cores, one under 8 GB). It saves next to each file or into a folder, never over an existing file (`-1`, `-2` are added; every output is named `-packed`, or the settings with that option; the name is reserved and the DNG written to a hidden `.partial` file that replaces it when finished), copies a raw's XMP sidecar next to the output (Copy sidecars), keeps the source folders under a chosen output folder and the source's dates, can put the outputs in a remembered **Subfolder** (relative to each raw's folder), can **Move source raws to the Trash** once their DNGs are written (off by default), and otherwise never touches the originals. Online-only cloud files are listed as failed without being read. Files run in parallel, each on its own big-stack thread; each row shows its progress, the run bar the megabytes saved and the time left, the Dock icon the files left, and Stop cancels the files being packed (partial output removed). Files added during a run join it. The list takes multi-selection with a context menu (Show in Finder, Quick Look, Retry, Pack Again, Remove), Space for Quick Look, ⌘⌫ to remove, Esc / ⌘. to stop, ⇧⌘R to show the output, Clear Done, and a notification when a run ends in the background. Sizes on the same files match the web's within 4% (the preview JPEG differs: ImageIO here, jpegli there), and the packed DNGs decode to the same picture as the web's. macOS slice only: the iPhone libraries don't include the Packer.

## Auto mode
The **Pro | Auto** switch in the title bar (⌘1, ⌘2) turns the window into RawBoy Auto, the batch app of the iPhone (its SwiftUI screens are shared: `ios/Auto/`): add photos with ⌘O, a folder with ⇧⌘O, by dropping them on the window, or `RawBoy Desktop --auto a.RAF folder/` (`--import-as looks|film|plain` for how; RawBoy Viewer's Send to RawBoy Auto uses the `rawboy-desktop://auto?as=…&path=…` link and asks Looks, Film or As is); each is analysed and developed automatically with a suggested look (Looks or Film), shown in a grid of even cells with each photo whole and its name and look under it, beside a sidebar with the batch settings (New photos as Looks, Film or **As is** (no auto develop and no look; raws get their measured denoise, other files nothing), Order, Preset, **Lens preset** (a menu: By lens, None or one of the lens presets saved in Pro's Lens tab; the selection's own is the toolbar's Lens preset menu, one photo's is the photo panel's Lens preset section), a **Filter** by camera, lens, ISO range, shoot day and Unedited that the grid, the photo view's arrows and Export all follow, Auto denoise all, and the batch's count); open one for Pro's layout: a one-row bar (Grid, the photo's name and place in the batch, Previous / Next, Crop, Heal, Preset, Edit in Pro, **Copy** previous, **Apply to All**, Remove, Undo, Redo, Export) and a panel of sections that open and close (Look: Looks / Film, Strength and the looks as thumbnails; Light; Colour; Detail; **Retouch**, the web's natural portrait retouch on top of the look or preset, kept as the sidecar's `retouch` adjustment and copied by Apply to All and Copy), with the photo on its own (no pager) and its ISO in the bottom-left corner (the grid shows it beside each name);  a RawBoy preset from the ones saved in Pro (Preset; files are imported in Pro's Presets, which works with no photo open) and lens presets; **Export all** (⌘E) writes JPEG or TIFF next to each photo or into the folder you choose, named by the export sheet's **File name** template (the web's `NameTemplate`: `{name}`, `{camera}`, `{lens}`, `{iso}`, `{look}`, `{date}`, `{time}`, `{year}`…, `#` counters; default `{name}-auto`, remembered as `auto.nameTemplate`), never over an existing file (`-001`, `-002` are added); the progress shows the time elapsed and an estimate of the time left. Photos are used in place, never copied; "Remove" only takes a photo out of the batch. Keys: arrows move through the grid and between photos (Space and ⌫ too in a photo, as on the web), Return opens, ⌦ (fn-Delete) takes the open photo out of the batch, C Crop & rotate (C, Return or Esc put it down), B the healing brush (below), ⇧C Copy previous, `=` / `-` / `0` brighter / darker / reset Brightness (1/10 EV a press, ⇧ 1/3 EV, ⌥ 1/30 EV; the open photo or the grid's selection), ⌘C copies the photo's edits (preset-default groups; ⌘C twice asks which) and ⌘V pastes them onto the open photo or the grid's selection (Pro and Auto share them), the wheel zooms the photo and moves the slider under the pointer, ⌘A selects all, ⌘-click toggles, ⇧-click selects the range from the last clicked photo (with nothing selected, it selects that photo and starts a new range), Esc clears the selection (then goes back from a photo); a preset or lens preset applied to a selection keeps it selected, ⌘Z / ⇧⌘Z undo, E (on an opened photo) or ⌘↩ **Edit in Pro** (the open or selected photo opens in the editor with its Auto develop as the starting edits, as the web's Edit in RawBoy; a batch photo that Pro has no saved edits for opens that way from anywhere in Pro too), E (outside Masks) or ⇧⌘A **Send to Auto** (also the **To Auto** button in the editor's bar: the photo goes back to Auto with Pro's edits, which develop it there in place of its look, Auto's sliders on top, **Use a look** drops them; kept in `rawboy:Auto` as the web's `edits`, and exported through the session so masks, lens blur and healing strokes come out). Applying a preset, Apply to All or Copy previous onto photos that carry RawBoy edits asks "Replace the RawBoy edits…?" first. **Clear batch** (button, Mode menu) asks first and only takes photos out of the batch. A photo handed over by RawBoy Viewer always opens in the editor, even when Auto is showing. A photo or folder from the Finder (Open With, a Dock drop) always opens in Browse, whichever mode was showing; editing starts there (E, Send to Auto). Desktop's document types are rank Alternate: listed under Open With and selectable as the default, but never the default on its own. Each photo's settings are kept in its XMP sidecar, `rawboy:Auto` (800 ms after a change; the web's `AutoSidecar` JSON, `AutoSidecar.swift`), next to `rawboy:Develop`; adding the photo again restores them, RawBoy Web and the Browser read the same field. Parts of the web's Auto JSON this engine has no counterpart for are kept and written back. Paging is quick on the Mac: once a photo is open, the next one is decoded ahead at full resolution and the cached previews of the next three and previous two are read ahead with their LUT or film stock (the web's `NeighbourPreload` and `prefetchNext`; machines that analyse in one lane, such as iPhones, decode only the photo shown). Skin analysis uses the Vision-based mask (below). Differences from the iPhone app: no Photos library (files only); exports go to a folder.

**Reset all photos…** (toolbar next to Clear batch, and Mode menu) puts every photo back to one look, one film stock or **As is** (the Natural look: the automatic exposure and tone only), asking first with the photo count. It clears each photo's Strength, brightness, warmth, tint, contrast, saturation, grain, denoise, rotation, straighten, crop, healing brush strokes and any RawBoy preset; the file list, the lens preset choice and the auto develop stay, each photo gets its own undo step (Undo in its photo view) and its sidecar is written as for any edit. The look or stock a photo has is named on its grid cell (hover for the whole text) and in bold above the look strip in the photo view.

Auto analyses up to three photos side by side (a third of the cores, one lane per 6 GB of memory), and keeps each photo's analysis (small copies, lens data, noise, faces) in `~/Library/Caches/<app id>/analysis` (up to 1 GB, keyed by file path, size and modified time), so a folder added again isn't decoded again; the develop itself is worked out again each time. `RAWBOY_NO_ANALYSIS_CACHE=1` turns the cache off. A photo restored from it has no big detail preview until it is opened (the grid thumbnail stands in).

## Browse mode

The third mode, ⌘3 (Pro | Auto | Browse), is the one RawBoy Desktop starts in on every launch (the last mode is not remembered): RawBoy Viewer's browser (grid, sidebar, culling) and viewer inside the window,
from the Viewer's libraries (`lexusag/RawBoyImageViewer`: RawBoyBrowseKit, ViewerFiles, ViewerImaging, ViewerUI; see "Where the Viewer's libraries come from" below). Desktop owns the
`AppModel` (`DesktopModel.browse`) with `ViewerOptions`: the menu bar and Dock stay (`hidesDockAndMenuBar` off), the viewer is
a view over the grid (`viewerInHostWindow`), and its preferences are kept under `desktop.browse.` (`ViewerSettings.store`).
ViewerUI installs its own key monitor while Browse shows; Desktop's `KeyboardShortcuts` only takes ⌘1/⌘2 there. The Browse
menu is the Viewer's Photo menu (`ViewerPhotoCommands`), on while Browse shows. Browse's settings (the Viewer's Settings window, `ViewerSettingsRoot`) are the app's Settings… (⌘,); they apply to Browse only, except **Interface size** (85–150 %), which sizes the whole app: Pro's bar, panel and filmstrip, Auto's grid, sidebar, bar and panel, Video's bars, panel, timeline and sheets, and the Pack tab follow it as soon as it changes (`DesktopModel.interfaceScale` → `EnvironmentValues.interfaceScale` → `interfaceScaled()`, the Viewer's own lay-out-smaller-then-scale method). The photo is never scaled, so it stays sharp at every size. `Desktop/DesktopHandOff.swift`
implements the Viewer's `PhotoHandOff` in-process: E in the viewer opens the photo in Pro (whichever mode was showing; Auto's
batch is kept), Send to RawBoy Auto adds photos or folders to Auto's batch as Looks, Film or As is. **As is** from Browse
(and from standalone RawBoy Viewer via `rawboy-desktop://auto?as=plain`) brings each photo with its sidecar and nothing else: its `rawboy:Auto` settings if it has them, else its RawBoy edits
(`rawboy:Develop`: the Viewer's crop and turn, Pro's edits including healing brushes) developing it in place of a look, else the file as it is;
no measured denoise, batch preset or lens preset is added (`AutoViewModel.add(sidecarOnly:)`, `SidecarEdits.develop`). Real previews (R, and Compare's) are the
engine's as-shot develop (`Desktop/EngineRealPreview.swift`, a `RealPreviewProvider` given to ViewerUI through
`ViewerHost.realPreview` before the model is made): `RawImage.open`, the as-shot `DevelopParams` with no edits, then
`Exporter.renderCGImage` (full-resolution bands developed on the GPU and area-downscaled to the requested size), so the
picture is Pro's and pixel-identical to a `PhotoSession` export at that size; 8-bit sRGB (Core Image's is Display P3). One develop at
a time, the GPU developer dropped 20 s after the last request, a sidecar's orientation applied once afterwards
(`ImageLoader.oriented`), Core Image for anything the engine refuses and for non-raws. Timings at 3440 px on this Mac
(cold / warm, engine vs Core Image): Sony 24 MP DNG 1.1 / 1.0 s vs 1.9 / 1.8 s; Sony 24 MP ARW 0.55 / 0.55 s vs 0.34 / 0.19 s;
Sony 33 MP ARW 0.75 / 0.70 s vs 0.33 / 0.18 s; Fujifilm GFX 102 MP RAF 2.4 / 2.2 s vs 0.9 / 0.6–1.6 s. The engine decodes the
whole raw (no half-size draft decode in the Swift API), Core Image develops ARW/RAF at a reduced scale; `EngineRealPreviewTests.testTimings`
(`RAWBOY_PREVIEW_TIMING=<files>`) measures it again.
Ratings, picks, turns and crops are the same `xmp:Rating` / `rawboy:Pick` / `tiff:Orientation` / `rawboy:Develop` fields Pro and
Auto use, through the Kit's `XmpSidecar`. The viewer is in this window by default; **Mode › Full-Screen Viewer in Browse** (remembered as `desktop.browse.viewer.immersive`)
opens the Viewer's screen-filling borderless window instead, with its edge panels, press-and-hold peek and the menu bar and
Dock hidden while it is the key window (`ViewerOptions.hidesDockAndMenuBar` is on for those windows only; the in-window viewer
never hides anything), and ⌥⌘↩ (Open Selection in the Other Viewer) opens one selection the other way. Both open on the display
this window is on (`opensOnHostScreen`); Compare follows the same choice (`CompareView` in the window, or its own window).
E in the full-screen viewer hands the photo to Pro (`DesktopHandOff`), closes that window and brings the window and the menu
bar back; leaving Browse (⌘1/⌘2) closes any window of Browse's own (`AppModel.closeOwnWindows`). The presentation options
are restored when the window closes, the app resigns active or quits, and when a display is unplugged the window moves to
the display it overlaps most, else the main one, and fills it (`ScreenWatch`). The Desktop window itself is untouched. Needs
a human on real displays: a second display, unplugging one while the viewer is full screen, "Displays have separate Spaces"
on and off (the menu bar of the other display), and Mission Control. Debug `RAWBOY_BROWSE_PROBE=immersive` (calls ViewerUI directly through its `#if DEBUG` helpers; it never posts key events, which go through the system and can reach other apps).
Launch with `--browse <folder or photo>`; debug `RAWBOY_BROWSE_PROBE=1` (copies
only) selects all, rates, and exercises both hand-offs. The Kit also replaced the engine's own `XmpSidecar`, `PhotoOrder`
(`CaptureDate` stays in `auto/CaptureDate.swift`) and the filmstrip's folder scan and thumbnails (`Desktop/ProFilmstrip.swift`).

## Where the Viewer's libraries come from

`ios/project.yml`'s `packages:` block (between the `viewer-package` markers) says, and `ios/viewer-source.sh` switches it:

- `ios/viewer-source.sh local [path]`: a sibling checkout, `../../RawBoyImageViewer/Packages`. For
  development, with the Viewer branch you are working on; the libraries are built with `-O` even in Debug.
- `ios/viewer-source.sh git` (**the committed default**): `https://github.com/lexusag/RawBoyImageViewer` `exactVersion: 1.0.0` (the pin is `VIEWER_FROM` in the script; exact, so a new Viewer tag never changes a RawBoy build by itself). SwiftPM
  needs a `Package.swift` at the root of the repository: v0.2.0 has none, **v0.2.1 is the first tag that has**. A git checkout cannot use
  `unsafeFlags`, so Debug builds run the Viewer's libraries unoptimised (Release is optimised; measured). To try the git route before a
  tag: `VIEWER_URL=file:///path/to/RawBoyImageViewer VIEWER_BRANCH=<branch> ios/viewer-source.sh git` (done once: the Desktop build resolves it).

Run `xcodegen` after switching. The project has been on `git` since v0.2.1 was tagged: CI (`ci.yml` desktop job) and the release job
(`release.yml`) let SwiftPM fetch the tag and cache `SourcePackages` by the pin; their "RawBoy Viewer libraries" step clones
`VIEWER_REF` beside the repository only if project.yml is `local`. To raise the pin, change `VIEWER_FROM` in the script, run it, commit
`ios/project.yml`. Develop against a local Viewer with `ios/viewer-source.sh local` (do not commit it).

The web and Windows builds take the Viewer's TypeScript package, `@rawboy/viewer` (file and window hosts), the same way:
`web/viewer-source.sh git` (the committed default) installs the tarball attached to the Viewer release pinned there
(`VIEWER_FROM`), `windows/src-tauri/Cargo.toml` its Rust crates by the same tag, `web/viewer-source.sh local [path]` builds and links a sibling checkout.
**Raise all the pins together** (both scripts and `Cargo.toml`), so the apps have the same Viewer.
Do not commit `package.json` and `package-lock.json` while they are on `local`: CI has no checkout beside it.

## Skin & Portrait retouch
MediaPipe has no macOS build, so the Mac finds faces and skin with Apple's Vision framework refined by a 3-channel RGB colour guided filter (`Filters.guidedFilterColor`), plus an optional 512×512 Core ML semantic face parser (`FaceParser.swift`, exported via `tools/face_parsing/export_model.py`) that replaces Vision's heuristic mask inside each face with pixel-accurate hairline/glasses/lip boundaries when bundled. The Portrait section provides six live modular controls (**Blemishes**, **Skin even**, **Redness**, **Under-eyes**, **Lines**, **Shine**) composed synchronously (< 5 ms) from a cached per-photo `PortraitBasis` with head-roll-aware anatomical regions, plus **Skin mask**, **Tone** and **Colour** check toggles (also available per layer in the Masks panel). Legacy `skinRetouch` and `blemishRemoval` sidecar values remain supported without cluttering the inspector.

## Healing & Clone brush
Heal in the top bar, or B: click or drag continuous strokes (up to 512 per photo) solved as a unified multi-grid Poisson/Clone/Spot domain in full-resolution linear Rec.2020 pixels (`rb_sync_heal`) with incremental dirty-rect preview/tile updates. Modes: **Heal** (`1`), **Clone** (`2`, edge-safe direct copy) and **Spot** (`3`), plus per-stroke **Opacity**, **Size** and **Feather**. Option-click samples a donor source directly on canvas with a live synchronized reticle; click any pin on canvas to select, move, or edit its sliders live; **H** cycles pin visibility, **V** toggles Visualize Spots (plus Tone and Colour check modes), `[` / `]` changes size, `Shift+[` / `]` changes feather, `Delete` removes the selected stroke, `Esc` deselects or finishes, and Compare (`\`, `Y` split, or press-and-hold) shows the unhealed original. Zooming works with the brush out (wheel/pinch around pointer, `Z`, Space/middle-drag to pan). Strokes undo one at a time with ⌘Z and are saved in the XMP sidecar. The iPhone build has the engine but no button yet (its top bar is full).

Auto's photo view has the same brush (Heal in its bar, or B; `Auto/ui/AutoHeal.swift` puts Pro's `HealPanel` and `HealOverlay` over Auto's photo): the same keys, with `\` for the photo before healing, and the batch's keys rest until it is put down (Return, B, or Esc with no stroke selected). The strokes are the photo's own (`AutoPhoto.healSpots`, `healSpots` in `rawboy:Auto`): a look or preset change keeps them, Apply to All and Copy never copy them, Reset all photos clears them, Edit in Pro takes them along, and a photo with RawBoy edits keeps them in those. Photos with strokes are exported through the session, as the ones with RawBoy edits are. The brush stays as it was left until the app quits.

## Lens corrections
Lens section › **Use Lensfun profile**: distortion, chromatic aberration and vignetting from the Lensfun database for raws with no embedded profile, as on the web (Auto match from EXIF, Pick lens, Generic). See [rawboy.md](rawboy.md), Lens corrections. The database is inside the app; nothing is downloaded.

## Light leaks: outline dots
A glow leak (Light tool) shows 8 hollow dots on its outline: drag one with the mouse to reshape the outline around what it should hide (0.1–4 shape radii, a closed spline through the 8 points, as on the web); the size dots then sit on the reshaped outline. **Round outline** in the panel puts the ellipse back. The radii are saved in the sidecar like the rest of the leak.

## Censor
**Censor** in the top bar, or X: covers parts of a photo before you post it, with the web's looks and keys (O ellipse, R rectangle, S stripe, P paint, E erase, I pick a colour, M show cover, [ and ] brush size, Return finishes; ⌥ erases while held, ⇧ keeps a shape even or turns it in steps of 15°, Delete removes the selected shape). **Comic stripes** and **Sticky tape** have buttons that put stripes through the middle of the photo, along a side or all round it. A drawing tablet's pen pressure changes the brush size. The covers are saved in the photo's sidecar, so the web and Windows apps open them too. See [rawboy.md](rawboy.md), Censor.

## Lens flares
**Light** in the top bar has three tools: **Leaks**, **Flares** and **Effects**. Flares are the web's twelve kinds: drag the white dot onto a lamp or the sun, and the round knob to point and size the flare. Generated leaks turn with a round knob or **Rotation**, and **Hide what’s under** averages the photo away beneath a leak's or a flare's bright parts.

## Video mode

The clip editor has its own page: [video-editor.md](video-editor.md). Its **Generate Music…** runs Stable Audio 3 Small in
MLX; the model is downloaded on first use into `~/Library/Application Support/RawBoy Desktop/Music`.

## Claude / MCP helper

RawBoy Desktop bundles a stdio MCP helper at `RawBoy Desktop.app/Contents/Helpers/rawboy-mcp` so Claude Code or Claude
Desktop on the same Mac can work on the open video project and the photo open in Pro over a private Unix socket
(`~/Library/Application Support/RawBoy Desktop/Assistant/<pid>.sock`, mode `0600`, peer UID checked; no network port).
Everything stays off by default until switched on in **Settings › Claude** (*Let Claude edit*, available in Release
builds too), which also provides Copy buttons for Claude Code and Claude Desktop using the running app's path, the
**Approved folders** list with **Remove**, a Download / Remove control for the optional local vision model
(`Qwen3.5 4B (4-bit)`, ~3.05 GB, Apache 2.0, downloaded from Hugging Face on request into
`~/Library/Application Support/RawBoy Desktop/Describe`, checked by SHA-256, requires a Mac with >= 16 GB RAM),
and the **Describe freely** switch (off by default: leaves free-text notes out whenever Auto Cover is on or a clip has covers),
and **Pictures** (*Never* by default, or *Clips and photos marked OK for Claude*).
When enabled, Claude can inspect the project structure, transcripts and detected moments (`rawboy_status`,
`video_timeline`, `video_catalog`, `video_transcript`, `video_moments`), manage background jobs (`rawboy_jobs`, at most
4 running at once), ask the local vision model to describe frames in structured words (`video_describe`, up to 40 frames
per call, one call without `clip` covers the whole timeline; `video_describe` sends only the short text descriptions),
transcribe clips locally, find faces/private parts to add covers (strictly additive, never removing or changing existing
covers, never placing covers by coordinates, signs and other things covered by hand) or follow a subject in a clip
(`video_analyse` with `transcribe`, `find_covers`, `follow`), edit the open video timeline atomically in one labelled undo
step (`video_edit`: `keep_ranges`, `split`, `trim`, `move`, `remove`, `hide`, `speed`, `transition`, `grade`, `title`,
`sound`, `framing`, `version`, `captions`, `marker`, `auto_cover` to switch Auto Cover on or widen its parts, with revision
checks and strict cover protection across every version), undo its own newest step (`video_undo`, refused whenever going
back would weaken covers or Auto Cover), select/seek to a clip for inspection (`video_show`), find media in approved folders
(`rawboy_find_media`), import clips/photos/takes/sounds in one labelled undo step (`video_import`), create/open/save-as
projects without panels or discarding unsaved work (`video_project`), export for sites or custom settings without ever
overwriting existing files (`video_export`, picking free names like `Name 2.mp4` for videos and extras alike, listing any
visible clips that aren't marked OK for Claude in that version in both the job result and the Export queue row), look at up to 12 rendered frames as one sRGB JPEG contact sheet with timecodes and no metadata or file names (`video_look`) ONLY when
**Settings › Claude › Pictures** is set to *Clips and photos marked OK for Claude* and EVERY clip and overlay visible at every
requested time (including both sides of a transition) has a valid owner-confirmed **OK for Claude** mark for that version
and this Mac, build an auto montage (`video_montage`, never discarding unsaved work, failing on unreadable songs, Auto Cover
off with a warning if the replaced project had it on), and add music, generate instrumental music locally when the music
model is already downloaded, or align cuts on the main edit to the beat (`video_music`: `add`, `generate`, `align`, with
full cover protection). Marks for video clips are set only by the owner via the clip's (or overlay's) Cover panel (**Check…**, which plays unsure
stretches and the whole clip by itself, or **Mark Every Clip…** after confirmation), are saved in the `.rbvideo` file
keyed to this Mac's id and the exact file size/modification time, framing, covers and Auto Cover state, and are never
reachable by any tool or undo step. A mark doesn't stop Claude from changing a clip's grade or a photo's light/colour, so something hidden only by
darkness can become visible: cover it, don't rely on the shadows. Any path outside approved
folders (other than files already in the project or Auto's batch) returns `needs_approval` and shows a non-modal one-line request in the
window (*Allow* / *Don't Allow*, with the full path in its tooltip); `/`, the home folder, `/Users`, `/Volumes`,
`~/Library`, `/System`, `/Library`, `/Applications`, libraries (such as Photos') and hidden folders can never be approved. While Claude is working, a shared banner at the top of the window (visible in Pro, Auto, Browse, Video and Pack without moving under the mouse during a drag) shows `"Claude: …"` with
a **Stop** button that cancels Claude's jobs and active `video_look` / `photo_look` calls, clears waiting folder requests and refuses further calls until you click
**Allow Again** (in the window banner or Settings › *Claude*). What Claude reads (the open photo's name and settings, Auto's batch, project metadata, photo names, dates and ratings and file names in approved
folders, transcripts, text frame descriptions, and — only when enabled and marked — frames/photos you marked OK for
Claude) is sent to Anthropic (a Claude that can run commands or read files on the Mac, such as Claude Code, can still
open your photos and videos itself: RawBoy asks it not to and can't prevent it).

#### Claude and photos

**The photo open in Pro.** Claude reads its name, size, lens, ISO and changed settings, never its location or serial
numbers (`photo_state`, `photo_catalog`), and changes light, colour, white balance, curves, detail, grain, film stock,
LUT, crop, rotation, straightening, Auto and your presets (`photo_edit`). One request is one undo step, *Undo Claude: …*
in the Edit menu; Claude can take back only its own last one (`photo_undo`). It can't touch Censor, healing, masks,
retouch, light leaks, flares, light effects, imprint, depth blur, scale or switched-off sections: a preset's parts with
these are left out and named.

**Folders you allowed.** `photo_list` gives names, dates, stars, picks and rejects, and which photos are edited; RAW+JPEG
counts as one photo, and nothing is downloaded from the cloud. `photo_describe` describes up to 100 photos in words with
the model on this Mac; no picture leaves it. `photo_rate` writes stars and flags into the `.xmp` files beside the photos.
It leaves your own ratings alone unless you ask to change them, and `photo_rate_undo` takes back Claude's last ones. After
a restart, ratings Claude gave count as yours. `photo_open` opens a photo in Pro (the only photo tool that changes the
window's mode). Claude can't delete, move or rename a photo.

**Auto.** Claude sees the batch, adds photos, and sets looks, film looks, strength and the sliders except Retouch
(`photo_batch`, `photo_batch_add`, `photo_batch_edit`); each photo gets one undo step of its own. A photo edited in Pro
keeps its edits: only the sliders work on it. A look replaces a preset the photo had. Claude can't take photos out of the
batch.

**Export.** `photo_export` and `photo_batch_export` write new files into an allowed folder and never replace one. They say
which photos weren't marked OK for Claude.

**Looking at a photo** (`photo_look`) works only with *Pictures* on and the photo marked by you: **OK Claude** in Pro's and
Auto's top bar, **OK for Claude** for the photos selected in Auto's grid (marked ones get a small green shield), or the
Photo menu; the same button takes the mark back. The mark belongs to this file, its crop, lens settings, Censor, healing,
masks and retouch: change one of them, show more of the picture, or replace the file, and it is gone. Light and colour can
change, and a tighter crop is fine. Marks are kept on this Mac (`photo-checks.json` in Application Support), not in the
`.xmp` file.

## Not in yet
a folder browser, Intel Macs and sandboxing (the app writes next to your photos, so it is not sandboxed).

## The DMG
Publishing a release builds `RawBoy-Desktop-<tag>.dmg` (the `desktop` job of `.github/workflows/release.yml`, on a macOS runner: macOS native slice with `ios/native/build.sh macos`, xcodegen, `xcodebuild` Release, app + an Applications link packed with `hdiutil`) and attaches it to the release; if nothing in the app changed since the last DMG, that one is attached instead, under its old name. When the macOS signing secrets are configured (see [Signing and notarizing RawBoy Desktop](macos-release.md)), the app and DMG are signed with a Developer ID Application certificate (Hardened Runtime), notarised with Apple and stapled; without those secrets, it falls back to an ad-hoc signed, unnotarised DMG (first launch: right-click > Open, or System Settings > Privacy & Security > Open Anyway). To rebuild only the DMG for an existing release, run the workflow by hand as [Releasing via CI](macos-release.md#releasing-via-ci) says; **Skip building RawBoy Desktop's DMG** leaves it out. The job uses the newest non-beta Xcode on the `macos-26` runner.
**Version.** The Help sheet (the "?" button, ⌘/) starts with "RawBoy Desktop <version> (<build>)", and the Help menu has a disabled "About RawBoy Desktop <version> (<build>)" line above the Help item (the standard About panel is still in the app menu). The numbers are the bundle's: the release workflow passes the tag as `MARKETING_VERSION` and its run number as `CURRENT_PROJECT_VERSION`, and `Desktop-Info.plist` follows them (before, it held a literal 1.0 (1), so a DMG always said 1.0); a local build says 1.0 (1).
