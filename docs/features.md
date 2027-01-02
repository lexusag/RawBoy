# Feature matrix: RawBoy Pro, Auto, Browse and Packer by platform

What each platform has, which release first shipped it, and **where Desktop (macOS) is behind the web**. The Camera
apps are in [features-camera.md](features-camera.md).

Written 2026-11-17 against `main` at 45bb627 (after v1.18.3; "unreleased" below means after that tag). Sources: every
entry of `CHANGELOG.md` (379), matched to the first tag that contains it with `git blame` + `git tag --contains` (163
tags, v1.0.0 to v1.18.3), the docs in `docs/`, `desktop-app/features.md` (the Phase 0 plan, 2026-11-15) and a read of the
web, Swift and Kotlin sources. No Mac, Android SDK or browser was available, so nothing was *run*: a cell says what
the code and changelog say.

## How to read it

| Mark | Meaning |
|---|---|
| ✓ | has it |
| ✓ 1.17.2 | has it, from that release (shown when later than the first release) |
| ◐ | partly: the Notes column says what is missing |
| — | missing, although the platform could have it |
| n/a | not meant to exist there (a deliberate choice, or the platform can't) |
| ? | not checked in the code; inferred from the changelog |

- **Since** = the first release of the feature on any platform. `≤1.1.1` = before the 2026-10-18 baseline: the history
  before v1.1.1 was squashed into one commit, so those features can only be dated to "October 2026, before v1.1.1".
- **Platforms.** *Web* = app.rawboy.link (Pro, Auto, Browser, Packer and Video tabs). *Desktop* = RawBoy Desktop for the
  Mac (v1.17.0 on), with three modes: Pro, Auto, Browse (⌘1 / ⌘2 / ⌘3). *iOS* = the iPhone/iPad apps. *Android* = the
  Android apps. Desktop and iOS share the Swift engine and most of `ios/Pro` and `ios/Auto`, so a Swift port
  usually lands on both ("Desktop and iOS" in the changelog); the Mac-only parts (inspector, keyboard, filmstrip,
  sidecars, Packer, Vision skin) are called out. *Windows* = RawBoy Desktop for Windows (`windows/`, Tauri 2 shell
  around RawBoy Web + native C++ engine; v1.32.0 on, see its column in each table below and
  [Desktop (Windows)](#desktop-windows)).
- Each table has the columns that make sense for its area (Pro, Auto and Browse each have their own Desktop column).
- Release dates: v1.0.0 2026-10-18, v1.5.0 10-25, v1.10.0 11-07, v1.14.0 11-11, v1.17.0 (Desktop's first) 11-15,
  v1.18.3 11-17.

## The gaps in one list

The full prioritised list is at the end ([Web features missing on Desktop](#web-features-missing-on-desktop-prioritised)).
Biggest first:

1. ~~**Auto's export file names**~~ (web 1.14.3): on Desktop too (unreleased).
2. ~~**Auto's Retouch slider**~~ (web 1.12.0): on Desktop too (unreleased).
3. ~~**Your own LUTs**~~: done 2026-11-17 (folder shown, Add files, Show in Finder, Choose folder, drop).
4. ~~**Auto's keys**~~ (web 1.1.1 to 1.15.10): Space / ⌫, ⌦ and C on Desktop too (unreleased).
5. ~~**ISO on every Auto photo**~~ (web ≤1.1.1) and ~~**time left on Export all**~~ (web 1.15.1): on Desktop too (unreleased).
6. ~~**Preset group Denoise & sharpening** (web 1.1.3)~~: done on Desktop, iOS and Android (unreleased).
7. **No update path**: the web has a "New version available" banner; Desktop is a hand-downloaded DMG.
8. **Browse** misses: photos with `rawboy:Auto` settings don't go back into Auto when a folder is reopened, "Send to
   Auto" has no picks / minimum-stars shortcut, darktable `_01` duplicates are unchecked.
9. **Packer**: "jump to top" and the done notification are web only (sort, collapse and remove folders came to Desktop, unreleased).
10. ~~**Auto's paging speed**~~: Desktop decodes the next photo ahead and reads its neighbours' previews too (unreleased).

## RawBoy Pro: develop controls

Web, Desktop, iOS and Android take every field of `DevelopParams` except where noted (checked field by field: Swift and
Kotlin lack only `filmLeaks` web-only prototype fields). So most gaps here are *UI*, not engine.

| Feature | Since | Web | Desktop | Windows | iOS | Android | Notes |
|---|---|---|---|---|---|---|---|
| Tone mapper AgX / Filmic / Sigmoid | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Tone mappers ACES / Neutral / GT / OpenDRT | unreleased | ✓ | ✓ unreleased | ✓ 1.32.0 | — | — | All middle-grey aligned to AgX (`shaders/develop.glsl`). iOS shows one only when the photo's edits or preset already use it |
| Film tone mapper (stocks, grain, halation) | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Mouse wheel steps stocks: web 1.9.0, Desktop 1.18.3 |
| Exposure, Contrast, Highlights, Shadows, Whites, Blacks | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Luma contrast | 1.12.5 | ✓ | ✓ 1.18.3 | ✓ 1.32.0 | ✓ 1.18.3 | ✓ unreleased | Android: Pro (Light tab) and Auto (Adjust tab); same shader and edits/preset field |
| Curves (RGB + channels) | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Mouse version of the touch panel |
| Temperature / Tint, Pick white balance | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Auto WB rectangle, Reset WB | 1.9.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.17.2 | ✓ | |
| Saturation, RGB primaries | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Channel order (swap red, green and blue) | after 1.34.3 | ✓ | ✓ | ✓ | ✓ | ✓ | Same field in edits, presets (Color group) and Auto |
| Luma / Colour denoise (wavelet), Sharpening | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| AI denoise, experimental (RawNIND Linear Rec.2020, after wavelet denoise) | unreleased | ✓ (Chrome/Edge, WebGPU) | ✓ unreleased | ✓ 1.32.0 (DirectML, else the processor) | — | — | Desktop (Core ML) and Web (ONNX WebGPU): 100% view and export tiles (not the fit view), seamless across tiles; switching it on with Luma/Colour at 0 turns Auto denoise on; not carried over |
| Local contrast, High-pass contrast | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Skin retouch (legacy); Blemish removal on Android/iOS (= web's Auto spots) | ≤1.1.1 | — (sidecar compat) | — (sidecar compat) | — (sidecar compat) | — (sidecar compat) | — (sidecar compat) | Legacy sliders hidden in Pro UI unless `> 0` on existing edits/Auto looks (replaced by modular Portrait retouch & Heal/Clone brush) |
| **Portrait retouch** (modular live: Blemishes, Skin even, Redness, Under-eyes, Lines, Shine + Skin/Tone/Colour check) | 1.12.0; modular unreleased | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ unreleased | ✓ unreleased | Real-time cached-basis composition, head-roll-aware anatomical regions, 3-channel colour guided skin refinement (+ optional 512×512 per-face parser `FaceParser` on Web/Desktop/iOS); also per mask layer |
| Bloom | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Anamorphic flare (colours, Ghosts) | 1.9.2 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Magenta coating and Ghosts: 1.10.1 |
| Grain (size, roughness, colour) | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Crisper grain 1.14.0 |
| LUTs: bundled | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| LUTs: your own | ≤1.1.1 | ✓ choose folder, or drop `.cube`/`.png` on the page | ✓ (after 1.18.3): Add files, Show in Finder, Choose folder (remembered), drop on the panel or window; the folder's path under the list | ✓ 1.32.0 | ✓ Files › RawBoy › LUTs | ✓ choose folder | Desktop copies added files into its folder (`~/Library/Application Support/RawBoy Desktop/LUTs` unless you choose one); a `.png` dropped on the window counts as a LUT only when HaldCLUT-shaped (square, side a whole cube), else it opens as a photo |
| Lens: embedded DNG profile, Distortion, Crop, Vignetting, CA | ≤1.1.1; CA 1.7.2 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Lens: Horizontal distortion | 1.9.4 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Lens: Fisheye, Straighten fisheye, circle finder | 1.13.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ 1.13.1 | ✓ 1.13.1 | |
| Lens: **Lensfun database** | 1.14.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.17.2 | — | |
| Lens presets (by lens; named for manual lenses) | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Crop & rotate, Straighten, Flip | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Drag outside the crop frame to rotate: web, Desktop and iOS unreleased (Android has only the Straighten slider); the shape starts on Original (Free if already cropped): Desktop and iOS unreleased, web and Android start on Free |
| Extend canvas (crop past the edges, filled from the picture's edge) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Fill fades from the mirrored picture to a blur; per-side chips (Left, Right, Top, Bottom); the crop sticks to the photo's edges; `docs/crop-extend.md` |
| Perspective (Vertical, Horizontal), Scale | 1.9.2 / 1.14.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Masks: brush, linear, radial | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Masks: stripe | 1.4.3 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ 1.4.7 | ✓ | |
| Masks: Lens blur | 1.3.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.17.2 | ✓ | |
| Portrait blur from a depth map (Detail › Portrait blur, Focus depth, Falloff, Edge softness, pick focus depth) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Reads the `RBDP` trailer of RawBoy Camera DNGs (Android, experimental). Android Pro (Detail tab, unreleased): the same sliders for DNGs that carry a map, a note on other photos; no pick-focus-depth tool and no estimate yet; Portrait blur, Falloff and Edge softness are in the Detail preset group and edits JSON like the other ports. Desktop and iOS (Portrait section) have no pick-focus-depth tool yet; Desktop estimates a map on any other photo when Portrait blur is first raised (same network as Core ML, no person mask), iOS shows the slider dimmed with a hint on photos without one; on the web any other photo gets a depth map estimated in the browser (Depth Anything V2 Small, ONNX Runtime Web) when Portrait blur is first raised, focused on the person if there is one. Camera DNGs with distances (calibrated dual pixel, trailer v2): Pick focus depth tells the distance |
| Masks: Portrait retouch inside a layer | 1.13.4 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ unreleased | ✓ unreleased | |
| Light leaks | 1.3.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ 1.4.7 | ✓ | Outline dots: web 1.11.0, Desktop and iOS 1.17.4, Android — |
| **Light leaks: procedural generator** (Generate: 13 types, 🎲 Random, colour adjustment, a box that turns freely) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | `shaders/film_leak.glsl`, `FilmLeaks.ts/.swift/.kt`: Edge burn, Blob, Streak, Sprocket holes, Fog, Rebate glow, Flare, Start/End of roll, Film tear, Dust & scratches, Chemical stain, Scratches (↔ Horizontal / ↕ Vertical); shares the `MAX_LEAKS` (4) budget. Turning (`angle`): all platforms, unreleased; **Hide what’s under** (`hide`): web, Desktop, Windows and iOS; Android only keeps it |
| Light effects (lightning, sparks, trails, swirl) | 1.11.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ 1.13.0 | ✓ 1.13.0 | |
| **Auto healing** (Auto spots, Auto bumps sliders; Healing preset group, carry-over, Auto batch export) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Found again on each photo, so one preset heals spots and shadowed bumps across a series in Pro and Auto; older Retouch presets with Blemish removal migrate into Healing |
| **Healing brush** (high-pass harmonic Heal / direct Clone, Opacity, nearby clean auto-source, Visualize spots, unhealed Compare) | 1.15.1; overhaul unreleased | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ unreleased | ✓ unreleased | Up to 512 polyline strokes, incremental dirty-rect updates, live selected-stroke editing; iOS & Android add a horizontally scrollable tool bar and touch **Pick source** |
| **Lens flares** (12 generated kinds, placed by their light; Hide what’s under) | unreleased | ✓ | ✓ unreleased | unreleased | ◐ draws, no tool | — | `LensFlares.ts/.swift`, `shaders/lens_flare.glsl`; up to 4, those of Censor included; per photo, kept in the edits sidecars |
| **Censor** (lens blur, light leak, lens flare, soft colour, smear, frosted glass, mosaic, oil paint, halftone, hatching, ink brush, comic stripes, sticky tape; ellipses, rectangles, stripes that bend and a brush; Edge softness; Show cover) | unreleased | ✓ | ✓ unreleased | ◐ 1.32.0: before lens blur, light, shapes | ◐ draws, no tool | — | Rewritten 2026-12-24: the photo under a cover is averaged over an area that grows with the cover, whatever the look. Auto renders covers from edits but can't edit them. Comic stripes and sticky tape added 2027-01-02. `Censor.ts/.swift`, `InkColour.ts/.swift`, `CensorRaster`, `CensorScatter`, `CensorPass`, `shaders/censor.frag` |
| Auto Dev button | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Histogram + clipping marks | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Undo / Redo | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Presets: groups, import / export `.rawboy.json` | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Presets: listed by type (Lens, Detail, Mixed) in Pro | unreleased | ✓ | ✓ unreleased | ✓ unreleased | ✓ unreleased | ✓ unreleased | Replaces the Colour and Black & white headings in Pro's panel; Auto's preset lists keep them |
| Presets: batch select to delete / export | 1.9.2 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ? | |
| Presets: **Denoise & sharpening group** | 1.1.3 | ✓ | ✓ unreleased | ✓ 1.32.0 | ✓ unreleased | ✓ unreleased | `PresetGroup.denoise` / `DENOISE`, off by default in Save preset; old Detail-only presets keep their denoise, ones with Light leave it to Auto (as `Presets.ts`). Auto: a preset sets denoise and sharpening only with this group; Auto denoise all drops it |
| Presets: Masks, Retouch groups | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| Pro: **Switch a section's edits off / on** (values kept) | unreleased | | ✓ | ✓ 1.32.0 | | ✓ | Desktop: a switch in each inspector section header; web: one per controls tab. `disabledSections` in the edits JSON (`disabled`), not in presets or carry-over; `EditSections.swift/.ts` |
| Presets: **Light leaks (generated) group** | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | `PresetGroup.leaks` / `LEAKS` (`filmLeaks`), off by default in Save preset; layers on top of Auto looks (`replacesLook` false) |
| **B&W leaks and effects go grey** (`uMonoFx`) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | A black and white picture (Camera's B&W mode, or a bundled mono LUT at full strength and no Film) greys the leaks and effects drawn on it: last line of the shader, `monoFx`. Pro's own Saturation −100 is not B&W here (leaks stay coloured) |
| Presets with no photo open | 1.17.8 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | ? | ? | |
| Look selector (stripes of every LUT / stock over the photo) | 1.10.11 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | ✓ (shared code) | — | Resizable window: web 1.14.2, Desktop 1.17.8 |
| Carry edits over to the next photo (Pro) | ≤1.1.1 | ✓ automatic | on demand (by design) | on demand (by design) | ✓ automatic | ✓ automatic | **Not a gap.** Web, iOS and Android open one photo at a time, so edits carry over by themselves. Desktop Pro has a filmstrip and ← / →, so it starts every photo from its own sidecar or as shot (unreleased, #399); the bar's Copy or ⇧C takes the previous photo's settings. Web also has the Copy button and ⇧C since 1.17.10. Auto never carried edits; it has Copy previous (⇧C) on every platform |
| Edits saved next to the photo (`rawboy:Develop`) | ≤1.1.1 | ◐ opt-in, Chrome/Edge folders | ✓ 1.17.0 always on | ✓ 1.32.0, always on | — | — | |
| Compare: hold, `\` toggle | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ◐ hold | ◐ hold | |
| Before/After slider (Y) | 1.18.3 | ✓ unreleased | ✓ | ✓ 1.32.0 | — | — | Web: Split button or Y; the as-shot render left of a draggable divider, shown at the whole-photo view and with no tool open. Android and iPhone still have hold-to-compare only |

## RawBoy Pro: view, files, export

| Feature | Since | Web | Desktop | Windows | iOS | Android | Notes |
|---|---|---|---|---|---|---|---|
| Open RAW, DNG 1.7 JPEG XL | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Desktop has no 4 GB WASM limit |
| Open JPEG / HEIC / PNG / TIFF, Ultra HDR input | 1.4.7 | ✓ | ✓ 1.17.0 | ◐ 1.32.0, no HEIC | ✓ | ✓ | |
| Drag and drop, file associations | ≤1.1.1 | ✓ drop | ✓ drop, Open With (opens Browse) | ✓ 1.32.0: drop, Open With, command line | ✓ | ✓ Open with | |
| Wheel zoom (also past the whole photo), `Z`, pinch | 1.3.0; 1.13.4 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ pinch 1.4.7 | ✓ pinch | |
| Wheel over a slider (Shift, ⌘ fine) | 1.2.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | n/a | n/a | Mouse wheel only; a trackpad scrolls the panel, Option + scroll moves the slider (unreleased) |
| Middle button pans, Space pans | 1.15.3 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | n/a | n/a | |
| Keyboard shortcuts + non-Latin layouts | 1.2.0 | ✓ | ✓ 1.17.0 (physical key codes) | ✓ 1.32.0 | n/a | n/a | |
| Your own keys for every command (Pro; Video on the Mac) | unreleased | ✓ help › Change keys… | ✓ Settings › Shortcuts | ✓ Help › Keyboard Shortcuts… | n/a | n/a | Also for commands without a key from the start. Auto, Browse and Pack keep theirs |
| `D` frame colour | 1.14.0 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | — | — | tap outside the photo on the phones |
| `X` Censor (O ellipse, R rectangle, S stripe, P paint, E erase, I pick colour, M show cover, `[` `]`) | unreleased | ✓ | ✓ unreleased | ✓ 1.32.0; O, R, S, M unreleased | n/a | n/a | |
| `C` Crop & rotate, `⇧C` Copy previous, Enter finishes heal | 1.15.10 | ✓ | ✓ | ✓ 1.32.0 | n/a | n/a | |
| `=` / `-` / `0` exposure keys (1/10 EV; ⇧ 1/3 EV, ⌥ 1/30 EV; Auto: Brightness of the photo or grid selection) | unreleased | n/a | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | Pro and Auto on Desktop; Windows without the 1/30 EV step |
| Help sheet, version, licences, Ko-fi link | ≤1.1.1; 1.12.2 | ✓ | ✓ 1.17.0; version 1.17.6 | ✓ 1.32.0 | ✓ | ✓ | |
| Crash report (saved on the device, offered after a crash, Share in the help sheet; Windows: Help › Crash Report…, to copy or attach) | unreleased | — | — | ✓ 1.32.0 | — | ✓ unreleased | Android Pro and Auto; includes Android's record of native crashes and out-of-memory kills |
| Zoom hint at the foot of the photo | ≤1.1.1 | ✓ | ? | ✓ 1.32.0 | ? | ✓ | |
| Export JPEG (jpegli 4:4:4), TIFF 8/16, sizes, EXIF | ≤1.1.1 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | |
| **Export HEIC** (8-bit, EXIF, quality slider) | unreleased | — | ✓ | — | ✓ | ✓ hardware encoder only | Apple: ImageIO. Android: HeifWriter, offered only with a hardware HEIC or constant-quality HEVC encoder (`HeicSupport`) |
| **Custom export long side** (Export dialog › Size › Custom…: 64–20000 px, whole pixels; Android Pro now has the Size setting too, remembered) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | `ExportSettings.parseLongSide` (Kotlin/TS/Swift), `LongSidePicker` / `LongSideSelect`; photos are never enlarged |
| **Export to a custom subfolder** (Export dialog › Subfolder: made inside the export folder when missing; `{date}`; remembered; empty = as before) | unreleased | ✓ Chrome / Edge folder export and Google Drive | ✓ | ✓ 1.32.0 | — | — | `ExportSubfolder.swift` / `Subfolder.ts`; Safari / Firefox download only, so no field; Auto's ZIP too |
| Export Frame **Auto colour** (Pentax / Contax 645 imprint in the complement of, or matching, the photo's main colour; off by default) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Same picker on every platform (`FrameColorPicker`); built without a compiler here, untested on devices |
| Export Frame (date stamp, Pentax / Contax 645) | 1.16.12 | ✓ | ✓ 1.17.0 | ✓ 1.32.0 | ✓ | ✓ | Pentax / Contax 645 rebates cover the photo's edges and keep its size (unreleased; before, they added pixels around it) |
| Film scan 1.5× | 1.10.0 | ✓ | ✓ 1.17.4 | ✓ 1.32.0 | ✓ 1.17.4 | ✓ | |
| Send to Auto (one photo) / back | ≤1.1.1 | ✓ | ✓ 1.17.8 (To Auto; E in Auto photo view and Pro outside Masks) | ✓ 1.32.0 | — | ✓ | iOS has no edits file |
| Google Drive open / save | 1.5.0 | ✓ | n/a | n/a | n/a | n/a | Drive's desktop folder covers it |
| "New version available" banner | 1.6.0 | ✓ | — | ✓ 1.32.0 (Help › Check for Updates, and at launch) | n/a | n/a (Play) | **Gap.** Desktop has no updater; releases are DMGs on GitHub |
| Warning before closing mid-work | 1.14.0 | ✓ | ✓ 1.18.3 (quit) | ✓ 1.32.0 (quit) | n/a | n/a | |
| **Batch export from Pro** (photos picked in the filmstrip, each with its own edits) | — | — | ✓ unreleased | ✓ 1.32.0 | — | — | Desktop only (Mac and Windows). ⌘-click / ⇧-click / ⌘A in the filmstrip, then ⌘E (Windows: Ctrl); progress, time left and Stop as Auto's Export all. The other platforms' Pro opens one photo; Auto's Export all covers batches there |
| **Next / previous photo in Pro** (filmstrip of the folder, ← / →) | 1.17.7 | — | ✓ | ✓ 1.32.0 | — | — | Desktop only (Mac and Windows). Web, iOS and Android Pro open a single file; to change photo you open another (web: back to the Browser tab). This is why carry-over is automatic there and on demand on Desktop |
| Several instances at once (⇧⌘N, Dock menu) | unreleased | n/a (tabs) | ✓ | — (a second start hands its files to the running app) | n/a | n/a | Desktop (Mac). Own window, photo and batch per instance; settings, presets and caches shared |
| Multi-display, VoiceOver, Reduce Motion | 1.17.4 | n/a | ✓ | ◐ 1.32.0: the window comes back when its display is gone; screen readers not checked | ✓ (iOS system) | ✓ TalkBack (Camera) | |

## RawBoy Auto

| Feature | Since | Web | Desktop | Windows | iOS | Android | Notes |
|---|---|---|---|---|---|---|---|
| Analysis, auto develop, suggested look | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | Desktop analyses up to 3 at once, with a 1 GB analysis cache (1.17.4) |
| Histogram + clipping marks in the photo view | unreleased | ✓ (wide windows) | ✓ unreleased | ✓ unreleased | — | — | As Pro's; click it to mark clipped pixels |
| Looks (Color / Experimental / B&W), Strength | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| Film mode (Import as Looks / Film) | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| **Clean** look (studio 3D-render finish) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | `tools/render3d_luts`. Adds luma contrast, shadows, local contrast, sharpening and denoise, not only a LUT. RawBoy Camera: no extra contrast/saturation punch; the viewfinder skips local contrast |
| Import as **As is** | ≤1.1.1 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | — | — | |
| Brightness, Warmth, Contrast, Saturation, Tint, Grain, Denoise | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | Luma contrast: web 1.12.5, Desktop and iOS 1.18.3, Android unreleased |
| White balance picker | 1.9.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| **Retouch** (portrait retouch adjustment) | 1.12.0 | ✓ | ✓ unreleased | ✓ 1.32.0 | — | — | Desktop: its own Retouch section in the panel. `Adjustments.retouch` is in the Swift engine too (sidecar, Apply to all, Copy previous); iOS has no slider (its MediaPipe skin mask has no face landmarks yet) |
| Crop & rotate in the photo view | 1.15.3 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.15.3 | ✓ 1.15.3 | Drag outside the frame to rotate: web 1.15.5, Desktop and iOS unreleased (open hand cursor on the Mac); Android — |
| Extend canvas in Auto's Crop & rotate | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Same fill and side chips as Pro |
| **Healing brush** in the photo view (`B`) | unreleased | ✓ (not on phones) | ✓ | ✓ unreleased | — | — | Pro's brush and panel over Auto's photo; strokes stay with their photo (never copied by Apply to all), in the sidecar's `healSpots`, Export all and Edit in Pro |
| **🎲 Leak** (random generated film leak in the photo view) | unreleased | ✓ | ✓ | ✓ 1.32.0 | ✓ | ✓ | Rolls a procedural film leak (`FilmLeaks.ts/.swift/.kt`) on top of the look, preset or RawBoy edits; Clear removes it |
| RawBoy preset for the batch / a selection | ≤1.1.1 | ✓ | ✓ 1.17.8 (list of Pro's presets) | ✓ 1.32.0 | ✓ | ✓ | Desktop and iOS keep the selection after a preset or lens preset (unreleased); web and Android clear it |
| Partial presets (only the groups they hold) | 1.1.2 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ? | Denoise & sharpening group: unreleased on Desktop, iOS and Android |
| Lens presets (by lens, per batch / selection / photo) | ≤1.1.1 | ✓ | ✓ 1.17.2; usable unreleased | ✓ 1.32.0 | ✓ | ✓ | Desktop before unreleased: Auto read its own list, which Pro's Lens tab never filled, so the picker didn't show. Now Auto lists the lens presets saved in Pro (one presets file), with a menu in the sidebar (batch), the selection's toolbar and the photo panel; iOS has no per-photo picker. Apply to all carries the lens preset choice: unreleased on all platforms. Copy previous leaves the photo's lens choice and lens corrections alone: unreleased |
| Edit in RawBoy / Back to Auto (RawBoy edits per photo) | ≤1.1.1 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | — | ✓ | |
| Copy / paste edits (Ctrl/⌘ C, Ctrl/⌘ V; C twice picks groups) | unreleased | ✓ | ✓ | ✓ 1.32.0 | — | — | Keyboard only, so not on iOS or Android. Copies the preset-default groups (not Lens, Masks, Denoise, Detail, generated leaks; never geometry); pastes onto the open photo or Auto's selection; shared between Pro and Auto |
| Apply to all, Copy previous (⇧C) | ≤1.1.1 | ✓ | ✓ 1.17.2; ⇧C 1.17.8 | ✓ 1.32.0 | ✓ | ✓ | |
| Auto denoise all / selection | 1.4.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.4.7 | ✓ | |
| Exposure- & shadows-aware auto denoise (+ Pro Auto denoise toggle) | unreleased | ✓ | ✓ unreleased | ✓ 1.32.0 | ✓ unreleased | ✓ unreleased | Auto adapts denoise to final exposure (Brightness, looks, presets) and positive Shadows; Pro adds a live **Auto** toggle button beside Luma denoise |
| AI denoise, experimental (after the measured denoise) | unreleased | ✓ (Chrome/Edge, WebGPU) | ✓ unreleased | ✓ 1.32.0 (DirectML, else the processor) | — | — | Desktop (Core ML) and Web (ONNX WebGPU): 100% view and batch export, saved in `rawboy:Auto` sidecars |
| Remove from batch, Clear batch | 1.2.1 | Remove only | ✓ 1.17.2 | ✓ 1.32.0 | ✓ 1.4.7 | ✓ | Android: Clear batch is a top-bar button that asks first (unreleased); Remove from batch since 1.2.1 |
| Batch rotate ↺ ↻ | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| Reset all photos | 1.17.5 | ? | ✓ | ✓ 1.32.0 | — | — | |
| Sort by shoot date / file name | 1.2.0 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| Filter: camera, lens, ISO, date | 1.9.0 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | — | — | |
| Filter: focal length, Unedited | 1.12.6; 1.17.10 | ✓ | ✓ 1.17.8 / 1.17.10 | ✓ 1.32.0 | — | — | |
| **ISO beside each photo** (grid and photo view) | ≤1.1.1 | ✓ | ✓ unreleased | ✓ 1.32.0 | ✓ unreleased | — | Shared SwiftUI cells and photo view |
| Select: ⌘-click, ⇧-click range, ⌘A, Esc | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ long-press | ✓ | Desktop (unreleased): after Esc or Cancel, the first ⇧-click selects only that photo and starts a new range, as on the web |
| Export all / selected, JPEG / TIFF, sizes, Frame, Film scan | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | 5600 px size ≤1.1.1; custom long side (Size › Custom…, 64–20000 px) unreleased; HEIC unreleased (Desktop, iOS, Android with a hardware encoder) |
| **Export file name template** (`{name}`, `{date}`, `{look}`, `#`…) | 1.14.3 | ✓ | ✓ unreleased | ✓ 1.32.0 | — | — | `NameTemplate.swift`, a port of `NameTemplate.ts` with its tests. Desktop never overwrites now (`-001`, `-002`), as the web; it used to replace `NAME-auto.jpg`. iOS keeps `<name>-auto` (no field in its sheet) |
| **Export progress: elapsed and time left** | 1.15.1 | ✓ | ✓ unreleased | ✓ 1.32.0 | ✓ unreleased | — | `BatchTime.swift`, the web's estimate |
| Stop a batch export | 1.1.4 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| Export to a folder / Google Drive / ZIP / Photos | ≤1.1.1; 1.5.0 | ✓ | ✓ folder only | ✓ 1.32.0, folder only | ✓ Photos | ✓ | Drive and ZIP n/a on Desktop. iOS Pro/Auto: a file Photos refuses is kept in Files › Not saved to Photos (2026-12-12) |
| Click a waiting photo to analyse it next | 1.1.2 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ? | |
| Cached preview while a photo decodes | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | ✓ | ✓ | |
| **Neighbour photos decoded ahead** | 1.15.9 | ✓ | ✓ unreleased | ✓ 1.32.0 | — | — | Next photo decoded at full resolution, cached previews of the next 3 / previous 2 read ahead (`PhotoSession.prepare` / `adopt`), when Auto analyses in more than one lane (Macs; the web's rule too). iOS decodes only the shown photo |
| Settings kept next to each photo (`rawboy:Auto`) | ≤1.1.1 | ◐ opt-in | ✓ 1.17.2 | ✓ always, 1.32.0 | — | — | |
| Keys: arrows, Return, Esc | ≤1.1.1 | ✓ | ✓ 1.17.2 | ✓ 1.32.0 | n/a | n/a | |
| **Keys: Space / Backspace** (next / previous), **Delete** (remove), **C** (Crop) | ≤1.1.1; 1.15.10 | ✓ | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | On the Mac: Space / ⌫ (the Delete key), ⌦ (fn-Delete, the web's Delete) and C; C, Return or Esc put Crop down |
| Wheel zoom and wheel over sliders in the photo view | 1.3.0 | ✓ | ✓ 1.17.8 | ✓ 1.32.0 | n/a | n/a | |
| Photo view Frame colour | ≤1.1.1 | ✓ | ? | ✓ 1.32.0 | ✓ | ✓ | |

## RawBoy Browser / Browse

Web "Browser" tab = culling; Desktop's counterpart is Browse mode, which hosts RawBoy Viewer (its own repository,
`lexusag/RawBoyImageViewer`, tags v0.1.0 to v0.2.7, pinned by Desktop at 0.2.7). iOS and Android have no browser.

| Feature | Since | Web | Desktop | Windows | Notes |
|---|---|---|---|---|---|
| Grid from the cameras' embedded previews, RAW + JPEG as one | ≤1.1.1 | ✓ | ✓ 1.18.0 | ✓ 1.32.0 | |
| Ratings (1–5, 0), Pick, Reject, Unflag, selection rating, Undo | ≤1.1.1; 1.1.7 | ✓ | ✓ 1.18.0 | ✓ 1.32.0 | XMP sidecars, `rawboy:Pick` |
| Filters (Picks / Unflagged / Rejects, stars), sort date / name | ≤1.1.1; 1.2.0 | ✓ | ✓ 1.18.0 | ✓ 1.32.0 | |
| `_bin` (Bin, restore), Trash | ≤1.1.1 | ✓ `_bin` | ✓ 1.18.0 `_bin` and Trash | ✓ 1.32.0, `_bin` and Recycle Bin | |
| Auto-advance after rating | ≤1.1.1 | ✓ | ✓ 1.18.0 | ✓ 1.32.0 | |
| 1:1 zoom, compare, slideshow, crop, rename, copy / move, export | — | ◐ 1:1 only | ✓ 1.18.0 | ✓ 1.32.0 | Viewer features. Windows exports JPEG only |
| Whole path of the folder at the top; show a photo or the folder in Finder / Explorer | — | n/a (a browser never learns paths) | ✓ 1.18.0 Show in Finder | ✓ 1.32.0 | Right-click a photo or folder; Windows also Ctrl+R |
| Real preview (`R`, develop with RawBoy) | 1.9.0 | ✓ opt-in | ✓ 1.18.0 (the engine's develop) | ✓ 1.32.0 | |
| JPEG XL DNG previews (the 6000 px one) | ≤1.1.1 | ✓ | ◐ | ✓ 1.32.0 | On the Mac the Viewer asks ImageIO to decode those DNGs, Adobe's lossy DNGs fall back; Windows decodes them with RawBoy's engine |
| **Browse: double-click in the viewer goes back to the grid; right-click Send to Pro / Auto** | Viewer 0.2.6 | n/a | ✓ unreleased | ✓ 1.32.0 | Mouse-only use. In the viewer double-click leaves the photo (zoom stays on the wheel, press-and-hold and pinch). Right-click, in the viewer (new menu), the grid and the list: **Send to RawBoy Pro** and **Send to RawBoy Auto** (Looks / Film / As is), any file type (raw, JPEG, HEIC, PNG, TIFF); with several photos selected Pro opens the first |
| **Browse: Send to RawBoy Packer** (raws and folders, several at once) | — | n/a | ✓ unreleased | ✓ 1.32.0 | A folder's right-click menu; selected folders and raws go together. The Packer takes the raws in subfolders too. Mac folders since Viewer 0.7.9 |
| **Browse: Send to RawBoy Video** (videos, RAW takes and folders) | — | n/a | ✓ unreleased | n/a | Browse shows `.rbraw` takes (RAW VIDEO badge, no still); right-click, the Photo menu or double-click adds them to the Video timeline. A take's `.wav`, `.motion` and `.json` move with it. Takes and folders since Viewer 0.7.10 |
| **Send to Auto: picks, ≥ N stars, = N stars, "what the grid shows"** | ≤1.1.1 | ✓ | ◐ 1.18.0 | ◐ 1.32.0 | **Gap.** Only the selection (and the right-click menu); Develop as Looks / Film / As is ✓ (web 1.4.4; Desktop 1.17.8). Desktop's As is carries only the sidecar (crop, turn, RawBoy edits; no measured denoise or presets; unreleased), the web's As is reads `rawboy:Auto` only |
| Edit in RawBoy (`E`) | ≤1.1.1 | ✓ | ✓ 1.18.0 in-process | ✓ 1.32.0 | |
| Edits in sidecars (`rawboy:Develop`, `rawboy:Auto`) | ≤1.1.1 | ◐ opt-in | ✓ always | ✓ always, 1.32.0 | |
| **Reopen a folder: photos with Auto settings go back into Auto** | ≤1.1.1 | ✓ | — | — (settings come back when the photos are added to Auto) | **Gap.** Browse reads sidecars for ratings only; Auto restores a photo's settings only when that photo is added to Auto again |
| Reopen last folder | 1.1.2 | ✓ | ✓ unreleased (#400, at launch; before, only through Viewer settings) | ✓ 1.32.0 | |
| darktable duplicates (`NAME_01.CR2.xmp`) | ≤1.1.1 | ✓ | ? | ✓ 1.32.0 | The Viewer's sidecar code names `NAME.xmp` and `NAME.EXT.xmp`; no `_01` handling found |
| Safari / Firefox: pick files, download sidecars as ZIP | ≤1.1.1 | ✓ | n/a | n/a | |
| Full-screen viewer, edge panels, Compare 2–4 | — | — | ✓ 1.18.0 | ✓ 1.32.0 | Viewer only |
| Interface size (Settings › Interface size: 85, 100, 115, 130, 150 %) for the whole app | — | n/a (the browser's own zoom) | ✓ unreleased | ✓ 1.32.0 | The Viewer's setting; Browse had it from 1.18.0, now Pro's bar, panel and filmstrip, Auto's grid, sidebar, bar and panel, and the Packer follow it too, live. The photo itself is never scaled |

## RawBoy Packer (raws and DNGs to smaller DNGs)

| Feature | Since | Web | Desktop | Windows | iOS | Android | Notes |
|---|---|---|---|---|---|---|---|
| Small raw / Lossless / Micro, lens corrections kept, previews | 1.8.0 | ✓ | ✓ 1.17.4 | ✓ 1.32.0 | n/a | n/a | Same C++; sizes within 4% of the web's |
| Presets, summary, "Opens in" table, Advanced settings | 1.8.3 | ✓ | ✓ 1.17.4 | ✓ 1.32.0 | n/a | n/a | |
| Group by folder, shoot order | 1.8.17 | ✓ | ✓ 1.17.4 | ✓ 1.32.0 | n/a | n/a | |
| Sort by shoot date / name, collapse a folder, remove a folder | 1.9.0 | ✓ | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | Collapse state lasts while the window is open, as on the web |
| **Jump to top, persistent Clear finished, done pop-up** | 1.8.12 / 1.8.16 | ✓ | ◐ | ✓ 1.32.0 | n/a | n/a | Mac: Clear and a result line, no jump to top |
| Raw details in the list | 1.8.15 | ✓ | ✓ 1.17.4 | ✓ 1.32.0 | n/a | n/a | Desktop: in the row's tooltip |
| Output names never share a raw's stem (`-packed`), XMP sidecars copied, source dates kept | unreleased | ✓ name | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | Web: names only (the browser can't read sidecars) |
| Safe writing: name reserved, DNG written to a hidden `.partial` and swapped in, streamed to disk | unreleased | — | ✓ unreleased | ◐ 1.32.0: a temporary file swapped in at the end | n/a | n/a | Desktop |
| Stop cancels files being packed, per-file progress, time left, Dock badge, notification | unreleased | — | ✓ unreleased | ✓ 1.32.0: on the taskbar button | n/a | n/a | Desktop |
| Output folder keeps the source folders; cloud placeholders skipped; files can join a run | unreleased | — | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | Desktop |
| Lens range, serial numbers and GPS time kept in the DNG; a DNG's own preview reused | unreleased | ✓ | ✓ unreleased | ✓ 1.32.0 | n/a | n/a | Shared C++ |
| Selection, context menu, Quick Look, Retry, Pack Again, keys | unreleased | — | ✓ unreleased | ✓ 1.32.0: Preview in place of Quick Look | n/a | n/a | Desktop |

## RawBoy Montage (web only, prototype)

Photos and clips cut to music automatically: beats found in the browser, cuts on the beat, Ken Burns moves,
transitions, a look or film stock, MP4 export (`web/src/montage/`, unreleased, not linked from the app; [montage.md](montage.md)).
**Smart edit** (unreleased): a vision model on the computer (Ollama) describes each shot, and Claude (the person's own
API key) or local rules choose, order and time the shots from those words only; no pictures leave the computer.

## RawBoy Video (web) and Desktop's Video mode

Grade clips with RawBoy's looks (`web/src/video/`; 1.13.0 added export quality and format). The web page stays for grading
flat clips quickly on a phone; editing moves to **RawBoy Desktop's Video mode** (⌘4, prototype, unreleased;
[video-editor.md](video-editor.md)):

- **Timeline:** drag to trim, move and slip, several clips at once, thumbnails and waveforms, transitions chosen at the cut, snapping,
  markers, insert / replace / duplicate / leave out / freeze frame, detect the project's frame rate from the clips or set it from one clip, J/K/L, frame grabs, undo, New Project in the title bar, a “?” help sheet with every shortcut (⌘/); projects as `.rbvideo` that save themselves, offer the last state after a
  crash and find moved files.
- **Versions:** 16:9, 9:16, 4:5, 1:1 or any size from one edit, each with its own framing; follow the subject, steady the
  picture (with the phone's motion data or without), whole picture over a blurred copy, safe areas; covers with Censor's looks (lens blur, light leaks, lens
  flares) that follow what they hide, 16 on the picture at once; **Auto Cover** finds and covers private parts, faces or both in every clip, on request only bare skin, with a **Detection** slider (0–100 %, default 70 %, 0 % covers nothing).
- **Words and sound:** titles, pictures and clips above, captions in Ukrainian and English written on the Mac (SRT / VTT),
  music that goes down under speech, aligning rough cuts to a music track's beats and bar lines (one undo step, no speed
  change), instrumental music made from a description on the Mac (Stable Audio 3 Small, an optional
  1.7 GB download), even loudness (-14 LUFS), voice clean-up, voice-over.
- **Looks and movement:** the web page's grade in Metal plus white balance, highlights, shadows, saturation; Rec.709, Apple
  Log, HLG, Sony S-Log3, Fujifilm F-Log / F-Log2, Nikon N-Log; every look shown on your own frame, matching two clips, histogram and
  clipping; speed 10-2000% with ramps, blended or drawn frames for slow motion (one job at a time, free disk space checked, a scratch folder of your choice in Settings), dropped frames found and patched, denoise per clip (Auto or manual), automatic skin retouch, nine transitions, light leaks and lens flares, photos with Ken Burns moves.
- **Export:** YouTube, Shorts, Reels, TikTok and Patreon in one go, with words moved clear of the apps' buttons, chapters, cover, preview and captions; or one file in
  H.264 / HEVC (8 or 10 bit) / ProRes 422 HQ by quality, bitrate or file size, multi-pass, presets, queue, In/Out range. One job runs at a time, the rest are listed as queued.
- An auto montage to music (the web Montage page's planner), RawBoy Video's `.rbraw` takes (developed into Apple Log
  ProRes), other formats (MKV, MPG, AVI…) through ProRes proxies made by a separately installed ffmpeg.
- **MCP assistant:** embedded `rawboy-mcp` stdio helper + private Unix socket (off by default in Settings › *Claude*,
  available in Release builds too) exposing read-only video tools (`rawboy_status`, `video_timeline`, `video_catalog`,
  `video_transcript`, `video_moments`), background job control (`rawboy_jobs`, at most 4 running at once), local frame
  descriptions in words (`video_describe`, optional on-demand Qwen3.5 4B 4-bit MLX model, text only, *Describe
  freely* off by default), local analysis (`video_analyse` with `transcribe`, additive `find_covers` for faces/private parts without coordinates, and
  `follow` for subject tracking in any version), revision-checked timeline editing (`video_edit` including additive
  `auto_cover`, `video_undo` refusing to weaken covers or Auto Cover, `video_show` — one labelled *Undo Claude: …*
  step, strict cover preservation across every operation and version, and a visible `"Claude: …"` status line with **Stop**
  / **Allow Again** in the Video window), approved-folder media discovery (`rawboy_find_media`), background media import
  (`video_import`), panel-free project management (`video_project`: `new`, `open`, `save_as` without discarding unsaved work
  or overwriting files), non-overwriting video exports (`video_export` for sites or custom settings + extras, with free
  names like `Name 2.mp4`, cover checks, unmarked-clip reporting and single-job cancel), owner-gated frame viewing
  (`video_look`: sRGB JPEG contact sheet of 1–12 frames with timecodes and zero metadata/file names, refused unless
  Settings › *Claude* › *Pictures* is *Clips and photos marked OK for Claude* and every visible clip and overlay in that version was
  checked and marked **OK for Claude** on this Mac via the Cover panel's solo Check sheet or **Mark Every Clip…**),
  auto montages (`video_montage` without discarding unsaved work), music tracks, local music generation when the model
  is installed, and beat alignment on the main edit (`video_music`: `add`, `generate`, `align`), and photos: edit, export and
  (when marked OK for Claude) look at the photo open in Pro, list, describe locally and rate the photos of allowed
  folders, and edit and export many photos in Auto (`photo_*` tools; never Censor, healing, masks or retouch, never a
  photo's file; `docs/desktop.md` › Claude and photos), with a *Claude: …* line with **Stop** and folder approval prompts
  in every mode and an *Approved folders* list with **Remove** in Settings › *Claude*.

Not yet: temporal denoise. Not planned for iOS for now (iPad later). On Android the **RawBoy Video** app (`app-video`, prototype) records and plays RAW video
([raw-video.md](raw-video.md)), and RawBoy Camera records graded video ([features-camera.md](features-camera.md)).

RAW takes from the RawBoy Video Android app (`take.rbraw` + `take.wav`, e.g. on the SSD they were recorded to) open,
play and export here too (unreleased, [raw-video.md](raw-video.md) §6c): the app's phone develop, then the same looks and
film stocks, MP4 with the take's sound. Folder access in Chrome/Edge; elsewhere pick the two files.
RAW takes also have **Warmth** (−30..30, 45 K a step around 5500 K, as on Android) and **Tint** (white balance shifted from the
as-shot one, in the preview and exports; double-click resets), and **Export all takes…** (a folder with several takes: each
one to an MP4 in a folder you choose, with the grade and export settings on screen).

Export range (**From** / **To** sliders, or **Start here** / **End here** at the frame shown; clips and RAW takes, both exports) and
**Denoise (export)** for RAW takes (Off / Auto / Strong, Auto by default): temporal where the picture holds still, colour
everywhere, from each frame's measured sensor noise; the same as the RawBoy Video app's MP4 export.
An optional **Stabilise** switch (off by default; fast export only, for clips and RAW takes): the browser has no gyro data, so it
measures the picture's own motion in a first pass, smooths it and crops about 9 %. Translation only: no rolling shutter or tilt.

## Desktop-only (no web equivalent)

One-row bar and sectioned inspector (1.17.7); Photo-only mode (Tab / F); Before/After slider (Y, 1.18.3); filmstrip
under the photo (1.17.7); Auto grid with sidebar (1.17.7); Browse and the Viewer's libraries (1.18.0); sidecars always on;
Apple Vision for skin (1.17.2); Reset all photos (1.17.5); quit guard (1.18.3); displays and accessibility (1.17.4);
analysis cache (1.17.4); one interface size for every mode (unreleased); Video mode, the clip editor (prototype, unreleased).

## Web features missing on Desktop, prioritised

Ordered by how often a web user would hit them and how cheap the port looks (the engine already has the pieces in
most cases). "Check" = confirm in the app before building, because I could only read the code.

| # | Feature | Web since | Why it matters | Cost |
|---|---|---|---|---|
| 1 | ~~**Auto: export file name template**~~ (done, unreleased) | 1.14.3 | Auto is the batch tool; fixed `NAME-auto.jpg` collides across folders and can't carry date or look | Small: `NameTemplate.ts` is pure logic (+ its test); Auto's ExportSheet takes a text field |
| 2 | ~~**Auto: Retouch slider**~~ (done, unreleased) | 1.12.0 | Desktop already has the engine (`PortraitRetouch.swift`) and Pro's slider; Auto's `Adjustments` lacks `retouch` (also in `AutoSidecar`) | Small to medium: a field in `Adjustments`, `LookApplier`, the sidecar, the batch export's `retouchMapFor`, a slider; bump `AnalysisCache` only if it touches the analysis |
| 3 | ~~Your own LUTs: a reachable folder~~ | ≤1.1.1 | Done 2026-11-17: path shown, Add files, Show in Finder, Choose folder, drop | — |
| 4 | ~~**Auto keys: Space / Backspace, Delete, C**~~ (done, unreleased) | ≤1.1.1; 1.15.10 | Muscle memory from the web; culling a batch is keyboard work | Small: `KeyboardShortcuts.handleAuto` + menu items |
| 5 | ~~**Auto: ISO on each photo; time left on Export all**~~ (done, unreleased) | ≤1.1.1; 1.15.1 | Judging noise without zooming; knowing if a 300-photo export is 4 or 40 minutes | Small |
| 6 | ~~**Preset group Denoise & sharpening**~~ (done, unreleased) | 1.1.3 | Without it a Pro preset applied in Auto either leaves noise to Auto (Detail unticked) or overrides the measured values | Small: `PresetGroup.denoise` (Swift and Kotlin), the "Detail-only presets keep theirs" migration (see `Presets.ts`) |
| 7 | **Browse: send "picks / ≥ N stars" to Auto; reopen a folder and bring Auto-edited photos back** | ≤1.1.1 | The web's Browser → Auto loop; needs a Viewer release (host hook) | Medium, in `RawBoyImageViewer` |
| 8 | **Updater** | 1.6.0 | New DMGs are easy to miss; Sparkle is already in the Viewer app | Medium (signing, appcast; notarisation is "not in yet") |
| 9 | ~~**Auto: decode neighbours ahead**~~ (done, unreleased) | 1.15.9 | Paging through a batch waits on each decode | Medium: a one-ahead prefetch in `AutoViewModel` / `PhotoSession`; web's `NeighbourPreload.ts` is the pattern |
| 10 | **Packer: jump to top** | 1.8.12 | Long lists | Small (sort, collapse and remove folders done, unreleased) |
| 11 | ~~Auto crop drag-to-rotate (1.15.5)~~ (done, unreleased: Pro's crop too, web and Desktop). Check: **next / previous photo while zoomed (1.8.13), Pro zoom hint, healing stroke shown red while painting (1.15.11)** | | Listed as ? above | Check |
| 12 | Check: **darktable `_01` duplicates in Browse** | ≤1.1.1 | Web handles `NAME_01.CR2.xmp` | Check in the Viewer |
| 13 | Carry-over to the next photo (Pro) | ≤1.1.1 | Not a gap: automatic on web, iOS and Android (they open one photo at a time), on demand on Desktop (it has a filmstrip and ← / →). Listed so the difference isn't mistaken for a bug | none |
| 14 | ~~**Procedural film leak generator** (Pro Generate, `leaks` preset group, Auto 🎲 Leak)~~ (done, unreleased) | unreleased | Web, Desktop, iOS & Android done | Medium: `film_leak.glsl` in `Shaders.kt` / `gen.sh`, `FilmLeaks.kt/.swift`, `BoxForm` / `FilmLeakOverlay` in `MaskOverlay`, `LeaksPanel`, `Presets`, Auto's button, and Android Camera's "Random light leak" setting |

Left out on purpose: Google Drive, Video, ZIP export, the web caches and lanes, Safari/Firefox rating download.

### And on the phones (not Desktop, for completeness)

- **Android** has none of: Lensfun, healing brush, Portrait retouch, Look selector, Auto filter,
  Auto As is, Auto edits in sidecars, Packer, keyboard and sidecars (no Mac-style editing).
- **iOS** has none of: healing brush UI, Portrait retouch sliders, Send to Auto / RawBoy edits in Auto, Auto filter,
  Auto As is, sidecars, Packer.

## Desktop (Windows)

Phase-level milestones from `docs/windows-port.md` (feature-by-feature porting is tracked in the `Windows` column of
each table above).

| Area | Step | Status | Notes |
|---|---|---|---|
| Tauri 2 shell (`windows/src-tauri`) embedding `web/dist` with COOP/COEP headers, strict CSP and least-privilege capabilities | W0.1 | ✓ 1.32.0 | Debug startup check logs `self.crossOriginIsolated`; `Desktop (Windows) build & tests` CI job on `windows-latest` |
| Capability probe and measurements | W0.2 | ✓ 1.32.0 | Debug-only probe in `windows/probe/` + `rbprobe://` Range, IPC binary, SSD read and WebView2 shared-buffer prototype (`--features probe`); RTX 3080 Ti WebView2 AI denoise verified (WebGPU 1t worker: 198 ms run / 1.14 s total; carry `numThreads = 1` to Phase 3) |
| Native C++ engine DLLs (`rawboy_native`, `rawboy_jpeg`), zero-copy hand-over, DirectML AI | Phase N | ✓ 1.32.0 | **WN.1**: `rawboy_native.dll` + `rawboy_jpeg.dll` built for Windows x64 (SSE4.2) & ARM64 with `clang-cl`, DNG SDK (`qWinOS=1`), all logical cores, `rb_*`-only exports, and bit-identical hash harness (`windows/native/`); **WN.2**: Rust binding; **WN.3**: decoded photos reach the page in shared memory; **WN.4**: Pro and Auto decode with it, healing, drafts and JPEG XL previews too (HEIC and PNG still in WebAssembly); **WN.5**: exports are encoded natively (jpegli, LZW TIFF) and written straight into their folder, Auto exports up to three photos at once, native packing for the Pack tab; **WN.6**: AI denoise and the depth estimate run natively on the graphics card (ONNX Runtime with DirectML), or on the processor |
| Files by path (Recycle Bin, watching, places), one window that comes back where it was, single instance, Open with and drops, command line, menu bar, quit question, taskbar progress, notifications | Phase 2 | ✓ 1.32.0 | W2.1–W2.5: the crates `rawboy-host` and `rawboy-shell` from RawBoy Viewer, `web/src/desktop` |
| Crash report (Help › Crash Report…), the page starts again after a crash, no sleep during exports and packs, sign-out shows what it would interrupt, less memory used when it runs low | W6.2 | ✓ 1.32.0 | Reports stay on the computer until the user hands them on |
| Installer (x64, ARM64) for the current user, Open with, `rawboy-desktop://` links, updates from the Help menu | Phase 2 | ◐ 1.32.0 | W2.6: `docs/windows-release.md`; not code-signed yet |
| Desktop Pro, Auto, modes, sidecars, batch export | Phase 3 | ✓ 1.32.0 | W3.1: Pro, Auto, Browse and Pack in one window (Ctrl+1 to 4), the last folder again in Browse, Help with the app's own keys, Settings with Interface size 85–150 %; W3.2: Pro saves every photo's edits in its sidecar, filmstrip and ← / →; Browse shows the folder's whole path and photos in Explorer; W3.3: in wide windows Pro has the Mac's one-row bar and its panel of sections (dot, switch and reset each), photo only (F or Tab), and the Mac's V, E, Enter and `=` / `-` / `0` keys; W3.4: export beside the photo or into a folder, batch export from the filmstrip; W3.5: Auto's grid with the batch sidebar, its photo view with the bar and sections, settings always kept in `rawboy:Auto`, whole folders, Reset all photos and Clear batch; W3.6: Edit in Pro (E, Ctrl+Enter) and To Auto (E, Ctrl+Shift+A), copied edits shared between the two |
| Browse mode and standalone RawBoy Viewer for Windows | Phase 4 | ◐ 1.32.0 | W4.1–W4.11: RawBoy Viewer for Windows (grid, viewer, culling, crop, Compare, slideshow, file actions), in its own repository; W4.12: the same screens are Browse mode here, where the app now starts, with Edit in Pro, Send to Auto and Real preview from RawBoy's engine. No videos yet |
| Pack mode: beside each raw or in a folder with the raws’ own folders, Stop at once, a list to work in, Send to Packer from Browse | Phase 5 | ✓ 1.32.0 | W5.1 |

## Keeping this file honest

When a feature lands, change its cell here in the same PR as the changelog fragment in `changelog/` (fragments are
rolled into `CHANGELOG.md`, which is the source for "Since"). To re-derive the release of an entry: `git log --diff-filter=A --format=%H -1 -- changelog/<file>.md` (or `git blame -L<line>,<line> CHANGELOG.md` for archived entries) for
the commit, then `git tag --contains <commit> --sort=creatordate | head -1`. Lines whose commit is v1.1.1 are the squashed baseline.
A cheap check for Swift parity with the web: compare `DevelopParams` fields, `PresetGroup`s and `handleAuto` /
`handleEditor` keys with their web counterparts (`web/src/engine/develop/`, `ProApp.tsx`, `AutoApp.tsx`).
