# RawBoy Auto

Pick or share RAW files (one or many); each is developed automatically and gets a film look. JPEG, HEIC, PNG and
TIFF work too, at lower quality (see *JPEG, HEIC, PNG and TIFF* below).

In the photo view the looks and sliders sit under the photo when the phone is upright, and in a panel on the right when
it is turned sideways (or on a tablet or a wide window). Android, iPhone and the web.

1. **Analysis** (from a 512 px copy, a fraction of a second per photo after decoding): centre-weighted
   key, luminance percentiles, clipping, colour mix, and faces via the same MediaPipe models as Pro.
2. **Auto develop**, using Pro's own sliders. Exposure follows the camera, about 0.6 EV darker (cameras
   meter a scene's key to ~0.06 of sensor clip; the target is 0.043), but never brighter than needed to
   bring the brightest 2% to about 1.3 EV under clip, so dark interiors stay dark while underexposed
   frames are lifted. Phone DNGs (Google, Apple, Samsung) keep the phone's own exposure instead: HDR+ and Smart HDR
   store their scene-aware metering in the DNG's BaselineExposure, and it beats ours (snow, sunsets, bright
   windows). Faces are metered on the skin, gradually from 0.3% of the frame to full weight at 2%. Highlights recover
   what still lands near white; Shadows lift very deep shadows; Contrast starts at +15 (more for flat
   scenes, less for very wide ones, 0..30); Saturation +30; a fine grain (5) on every photo;
   Denoise, Color denoise and Sharpening come from the noise **measured in the photo** (full resolution, ~30 ms; not
   from ISO, which says little across cameras and phones), scaled by how much the final exposure (including Brightness, looks and presets) and positive Shadows lift it (luma denoise kept gentler than colour denoise, half of (0.8 of the fit minus 10), about 1 to 2 against colour, to keep fine
   texture); JPEG/HEIC get none. Photos added "As is" are measured too, so Auto denoise on them gives the same values. When the noise can't be measured, the ISO table is used instead (shifted by exposure and positive Shadows): its value is the Color denoise and Denoise (luma) is half of it at every ISO. White balance stays as shot.
3. **Look**, suggested per photo and changeable:

| Look | Character | Suggested for |
|---|---|---|
| Natural | none | — (the auto develop alone) |
| Clean | studio 3D-render cleanliness: zero grain, PBR Neutral–inspired tone and colour, smooth micro-surfaces, crisp edges (all platforms) | — (never suggested; pick it by hand) |
| Yellow Portrait 400 | soft colour negative, kind to skin | portraits and everyday scenes; the default |
| Yellow Portrait 800 | the same at a higher speed | low light / ISO ≥ 3200 (more grain, some bloom) |
| Yellow Vivid 100 | saturated, fine-grained negative | colourful green/blue scenes |
| Yellow Warm 200 | warm consumer negative | warm scenes |
| Green Everyday 400, Green Pastel 400 | cooler consumer negative; soft pastel negative | — |
| Yellow Cine 500T | tungsten-balanced cinema negative | — (grain and bloom) |
| Green Vivid Slide 50 | slide film, vivid | — |
| Film Flash | direct flash 35mm film scan: vivid cadmium red, warm peach skin, high-key cool background | — (never suggested; pick it by hand) |
| Movie Green | strong green-teal grade, lifted blacks (RawBoy's own, made in Affinity Photo) | — |
| Movie Green V2 | cool cyan-green grade with a bit of warmth and lifted teal blacks (RawBoy's own AgX LUT) | — |
| Redscale | Redscale | — (red/orange redscale film) |
| Redscale V2 | warm red-orange redscale grade with deep blue-violet shadows (RawBoy's own AgX LUT) | — |
| Lagoon | colour swap: skin and warm tones turquoise, blue sky amber, cream highlights, low contrast | — |
| Violet Dust | colour swap: greens violet, blue sky mint, reds kept, low contrast | — |
| Unseen | false-colour infrared: foliage and yellows crimson, magenta mids, low contrast | — |
| Yellow Mono Soft, Yellow Mono 400, Yellow Mono Push, Yellow Mono Hard | black-and-white negative on paper: soft grade; normal; developed longer; developed longer on a hard grade | — (monochrome, rising contrast) |
| Yellow Cine Mono, Yellow Cine Mono Soft | black-and-white cinema negative on print film; developed short on a soft paper grade | — (monochrome) |

Look names are RawBoy's own: "Yellow" and "Green" are two families of film character, not products.
The look strip lists them in three sections: **Color**, **Experimental** (Movie Green, Movie Green V2, Redscale, Redscale V2, Lagoon, Violet Dust and Unseen:
unusual colour looks, never suggested) and **Black & white**.

The film LUTs are generated with [spectral_film_lut](https://github.com/JanLohse/spectral_film_lut) from
each stock's datasheet (`tools/film_luts/generate.py`). Each LUT first undoes RawBoy's AgX curve, exposes the
film on the scene light, then scans and inverts the negative (colour), prints it on paper (B&W) or shows the
slide. Black, white and middle grey stay where AgX put them; the tone curve and colour become the film's.
Each stock's contrast and saturation are tuned so its look in Auto is at least as punchy as the earlier look it
replaced (measured on test photos: global contrast and mean colourfulness).

**Film** (Android, iOS and web): choose **Import as: Looks | Film** above the grid before importing (remembered;
a line under it says what each does; photos already in the batch keep their mode), or switch a photo in its detail view (the switch above the looks).
Instead of a LUT on top of AgX, the photo is developed as
film. The scene light exposes the negative, which is printed and the print scanned (slides: scanned), with the same
12 stocks as RawBoy Camera's Film mode (Yellow Portrait 400/800, Yellow Vivid 100, Yellow Warm 200, Green Pastel 400, Green
Everyday 400, Yellow Cine 250D/500T, Green Vivid Slide 100, Green Slide 100, Yellow Slide 100, Yellow Classic 64) and spektrafilm's film and print LUTs. The
grain (in film density, sized on a 36 mm frame), halation (the reddish glow around bright light) and scatter are
RawBoy's own (`shaders/film_form.glsl`). A stock is suggested per photo (tungsten
light: Yellow Cine 500T); the grain starts at 60% of the stock's; Strength blends the film with the AgX develop; Grain (±50)
scales it from none to double. Each photo keeps one pick per mode, and the Pro tab (web) shows a photo handed over in Film mode with its
stock. Whites reach the print's paper white (about 0.85), not 1.0.

Each look is a LUT plus small adjustments (grain, bloom, vignette, warmth, and skin retouch when there's a
face). **Strength** (default 100) scales all of it; 0 shows the auto develop
alone. **Brightness** shifts exposure ±3 EV. **Warmth** (±100) multiplies the temperature by up to 2 or
divides it by up to 2 (2000–25000 K), on top of the as-shot white balance; tint follows automatically (about 0.25 tint units of magenta per mired
of warming, green when cooling), so warming doesn't leave the green/teal cast of temperature alone. These three are on
the **Look** tab. The **Adjust** tab has every adjustment, Brightness next to Contrast and Warmth next to Tint, then
the other auto develop sliders (0 = as Auto set them): **Contrast** (±50),
**Saturation** (±100; −100 is black and white, the film look keeps its tone curve but loses its colour cast), **Tint** (±50, + = magenta, on top of what Warmth adds), **Grain** (±50, on top of the base
grain and the look's) and **Denoise** (±100, on top of the measured luma and colour denoise, colour first: raising it clears colour noise fast
and smooths luma later and gently, at most +60; below 0 it takes the luma denoise away first, then the colour denoise,
down to none at −100, e.g. to keep fine detail at high ISO), **AI denoise** (experimental, 0–100, RawBoy Desktop and web browsers with WebGPU: RawBoy Pro's AI denoise on top of the measured denoise; it shows in the 100% view and in exports, not in the fit view or thumbnails; saved in the photo's sidecar), then (web; RawBoy Desktop in its own Retouch section) **Retouch** (0–100, RawBoy's Portrait retouch on top of
the look, preset or edits; 40 is about Reblum's Natural at 40; photos without a face are left alone). A **white balance picker** (Pick white balance on the Adjust tab, like RawBoy Pro's) sets Warmth and Tint so a clicked or tapped neutral grey spot renders grey. Press and hold the photo to see it without the look. As in RawBoy, a thin frame around the photo (neutral
grey by default) helps judge exposure; tap (click) outside the photo to cycle it through grey, white and black.
**Swipe left or right** on the photo to move to the previous or next photo in the batch (each keeps its own
settings; swiping is off while zoomed or exporting). On the web, the ‹ › buttons and the arrow keys (also Space and Backspace; on RawBoy Desktop Space and ⌫) change the photo while zoomed too; the next one opens whole. Pinch with two fingers to zoom around them, up to 400% (iOS, Android, web on touch screens).
**Remove from batch** (the bin in the web's top bar, its ⋯ menu on phones, the ⋮ menu on Android, the … menu on iOS; **Delete** on the web, ⌦ (fn-Delete) on RawBoy Desktop) takes the open photo
out of the batch, the file stays, and goes on to the next photo (the one before it at the batch's end; back to the
grid when it was the last).
**Clear batch** (Android: the button in the grid's top bar; iOS and RawBoy Desktop: the grid's Clear batch button and menu item; not on the web, which removes photos one at a time) takes every photo out of
the batch after asking; the files and exported photos stay.
**Undo** and **Redo** (arrows in the photo view's top bar; Ctrl/⌘ Z and Shift Ctrl/⌘ Z on the web) take back the
photo's edits one step at a time: a look, a slider drag, a preset, a turn, Apply to all.
**Histogram** (web in wide windows of 1100 px or more, RawBoy Desktop): above the panel, the red, green and blue levels of
the developed photo with the share of crushed shadows and clipped highlights, as in Pro. Click it to mark those pixels
blue and red on the photo.

**Apply to all** copies the look (and the Looks/Film mode), strength, warmth, tint, contrast, saturation, grain and retouch to
every photo, including photos still being analysed, which keep it instead of their suggested look (brightness and
denoise stay per photo). **🎲 Leak** (in the Look / Adjust tab bar; web, Android, iOS, RawBoy Desktop) places a random generated film leak or defect on top of the photo's look or preset; tapping again rerolls it, and × or a long-press removes it (open in the RawBoy tab to move, stretch or fine-tune it). **Copy previous** (at the end of the Look / Adjust tabs) copies the same settings, plus
brightness, from the photo before this one in the batch to this photo only (denoise and the lens preset choice and lens corrections stay), as one undo step, like darktable's or Lightroom's "copy previous":
develop one shot of a scene, swipe to the next and tap it. **Auto denoise all** (in the grid's top row, Android, iOS
and web) is for a finished series: every photo gets the denoise, colour denoise and sharpening the auto develop measured on
it (its noise, ISO and exposure), in place of its Denoise slider and RawBoy edits' own values (and a preset's
Denoise & sharpening group, the batch preset's too). Photos added As is get the
values measured on them too (raws start with them: As is gives a raw its measured denoise from the start, web and
RawBoy Desktop; JPEG, HEIC, PNG and TIFF get none until Auto denoise). Looks, presets, lens corrections and the other sliders
stay; it is one undo step per photo. With photos selected, the selection bar's **Auto denoise** (dots icon) does the same
for those photos only (the batch preset stays as it is). **Export all** saves every photo
to `Pictures/RawBoy Auto/<name>-auto.jpg` (or `.tif`), one photo at a time, keeping the screen on. **Stop**, next to the progress bar, ends the export after the
photo being saved; photos already saved stay (on the web without a folder, the ZIP holds those).
While it runs, the grid shows the photos still to be saved in grey; each turns to colour once it's saved.
**Export all** and the photo view's **Export** ask for the format and size first (remembered for the next export),
as RawBoy's export dialog does: JPEG with a quality slider (default 92) or TIFF (8 or 16-bit, LZW,
default 16), at the original size or a long side of 5600, 4096, 2048 or 1080 px. Both keep the photo's EXIF. For Film-mode photos (Android, web, iOS and RawBoy Desktop) **Film scan** renders 1.5× larger with the grain at the finer pitch; the size choice is ignored for those. **Frame** (Android, iOS and web; off by default) adds RawBoy Camera's **Date stamp** (**Classic** or **Red LED**, in `DD MM 'YY`, `'YY MM DD` or `MM DD 'YY` from each photo's EXIF shoot date) or **Pentax 645** / **Contax 645** medium-format film rebate (drawn over the photo's edges: the picture keeps its size) (**Color**: Amber, Slide, Red, Green; **Auto colour**, off by default: **Complementary** (the opposite of each photo's main colour) or **Matching** (the same hue); **Flip info upside down**; **Date** and **Time** formats; and toggleable, reorderable **Shoot info** fields from each photo's EXIF — **Frame #** counting `1..N` across a batch export, **Shutter**, **Aperture**, **Focal length**, **ISO**, **Date**, **Time**; rendered in neutral black and white on monochrome looks or Saturation −100).
The export sheet's **Subfolder** (RawBoy Desktop and web with a folder or Google Drive) saves into `<export folder>/<name>`, made if missing; `{date}` is today's date; empty = the folder itself.
**RawBoy presets:** **Apply RawBoy preset…** next to *Import as* (Android, iOS) opens a `.rawboy.json` file, as RawBoy
exports it on any platform; RawBoy's **Send to Auto**, or opening a preset file with RawBoy Auto, does the same. The
preset develops every photo, and photos added later, in place of its look: everything it holds, lens corrections,
LUT, film, detail, retouch and gradient masks included, on top of each photo's auto develop (groups it leaves out keep
the auto values). Denoise, Color denoise and sharpening come from each photo's own auto develop (its measured
noise, so its ISO), not from the photo the preset was made on, unless the preset holds **Denoise & sharpening** (its own
group in RawBoy's Save preset, off by default). Brightness, Warmth and the Adjust sliders still work
on top; there is no Strength. **Remove** goes back to the looks (photos given another preset on a selection keep
theirs); **Use a look** in the photo view does it for one photo.
**Partial presets** (web): a preset without the Light group (only Detail, only Color, Curves and White balance...)
doesn't replace anything: it changes just the settings of its groups and leaves the rest of each photo as it was, on
top of its look (Strength stays), its RawBoy preset (shown as e.g. *Scene A + Grain*) or its RawBoy edits. Its
Denoise & sharpening group, when it has one, applies as saved too. **Remove** in the
photo view takes it off, back to the look alone. With **Edits in sidecars** on (RawBoy Browser), the result is kept
in the photo's XMP sidecar like any other Auto setting.
**RawBoy edits** (Android, web): one photo's complete RawBoy develop, sent with it, in place of its look. On Android,
RawBoy's **Export › Send to Auto** opens RawBoy Auto with the photo and its edits; on the web, **Back to Auto** / **Send to
Auto** in the RawBoy tab. Everything comes along exactly as made: crop, rotation and flips, every mask layer with its
brush strokes and Lens blur, light leaks, curves, film or LUT, denoise and sharpening. The photo shows *RawBoy edits*
in place of the look strip (with what it carries, e.g. *crop, 2 masks, lens blur, 1 light leak*); Brightness,
Warmth and the Adjust sliders work on top, **Use a look** drops the edits, and Undo brings them back. **Export all**
and the photo's **Export** render them in full, painted masks and lens blur included, so the batch comes out as RawBoy
showed each photo (grid thumbnails show them too, at thumbnail resolution). Edits belong to their photo: **Apply to
all**, **Copy previous** and a full RawBoy preset replace them instead of copying them, since another photo's crop,
strokes and leaks wouldn't fit. For one look across a batch, save the edits as a preset in RawBoy (gradient masks
can go in it; brush strokes, crop and light leaks never do) and apply that.
**Lens presets:** a preset holding only the Lens group (RawBoy's Lens tab → **Save lens preset** / **Send to Auto**) is
not applied in place of the look: Auto keeps it for photos taken with its lens (the lens name in the raw, ignoring
case) and gives them its lens corrections (embedded profile on/off, Distortion, chromatic aberration Red/Cyan and Blue/Yellow, Vignetting, Vignette radius) on top of
their look or RawBoy preset, in this batch and later ones. Nothing else changes; a look's own vignette stays on top,
and a RawBoy preset's Lens group gives way to the lens preset. Sending a new one for the same lens replaces it. The
**lens presets** button in the grid (web: the **Lens** menu, and **Manage…** to remove) picks one for every photo and
those added later: **By lens** (the default), **None**, or a named preset. Manual lenses record no lens name, so their
presets (and lens-only presets saved before RawBoy recorded the lens) never match by lens: pick them by name, for the
whole batch or for a selection (**Lens** in the selection bar), or for the open photo (the lens preset menu in the photo view; with **By lens** it names the preset the photo got, or says none is saved for its lens). **Apply to all** copies the lens preset choice too (a "By lens" photo then gets the preset of its own lens); **Copy previous** leaves each photo's lens choice and lens corrections as they are. **Remove** forgets a preset. RawBoy Desktop lists the lens presets saved in Pro's Lens tab directly (Pro and Auto share one presets file): the sidebar's **Lens preset** menu is the batch's, the toolbar's for a selection, the photo panel's **Lens preset** section for one photo; **Manage…** removes one, and **Send to Auto** in Pro switches to Auto and reports how many photos it matched. Each photo's choice is kept in its `rawboy:Auto` sidecar. **One preset per scene:** select a scene's photos and
tap **Preset** (the bookmarks icon) in the selection bar to develop just those with a preset; the rest keep theirs. In the photo view, **Apply RawBoy preset…** (or the Preset button) applies a preset to the open photo alone, and **Change** picks another.
**Order:** the grid shows photos in the order they were shot (oldest first), from each file's EXIF capture date
(read from its metadata, without decoding it; a photo without one goes by its file's modified date). **Sort: Shoot
date** next to *Import as* switches to **Sort: File name** (IMG_9 before IMG_10) and back; remembered. Swiping in
the photo view, Copy previous and Export all follow the same order (Android, iOS and web).
**Filter** (web): dropdowns above the grid filter the batch by **Camera**, **Lens**, **ISO range** (Min ISO and Max ISO) and **Shoot date** (each
showing the count of matching photos in the batch), singly or combined. When a filter is active, the grid, detail
navigation (‹ ›, Space, Backspace and arrow keys) and Export show and export only the matching photos, with a count of
visible photos; **Unedited** (a toggle beside the dropdowns) keeps only photos shown **As is**: added "As is", still Natural with no preset, lens preset, RawBoy edits or adjustment (Auto denoise, which raws added As is start with, doesn't count; settings restored from a sidecar do); **Clear filter** resets back to the whole batch.
**Opening a photo that's still waiting:** tap (web: click) a photo marked *Waiting* and it's analysed next, ahead of
the rest of the batch (its badge reads *Next*), then opens once it's ready, unless another photo was opened meanwhile.
**Healing brush (web on a computer, RawBoy Desktop):** **Heal** in the photo view's bar, or `B`, is RawBoy's healing brush
([rawboy.md](rawboy.md)): click or drag over dust and spots, with the same modes, sliders and keys. The strokes belong to their
photo: a new look or preset keeps them, Apply to all and Copy previous never copy them, and they are in Undo, the exports, the
sidecar and Edit in RawBoy. The brush keeps its size from photo to photo until the page or app is closed.

**Cropping a photo (web, Android):** the **Crop** button in the photo view's top bar (on phones and in the Android app, **Crop & rotate** in the ⋯ menu)
shows the whole frame with a crop box; drag its corners, edges or inside. The panel has the shapes (Free, Original, 1:1,
5:4, 4:3, 3:2, 16:9, 2:1, 2.39:1, with a Portrait / Landscape switch), **↺ Left** / **Right ↻**, a **Straighten** slider
(±45°, crops automatically so no empty corners show; on the web, RawBoy Desktop and the iPhone you can also drag outside the crop box to rotate, the slider follows) and **Reset** / **Done** (on the web C opens the tool, Enter confirms and Esc closes it). The shape starts on **Original** (the photo's own proportions) and the last one chosen is kept for the session, not saved. The crop and the
straighten angle are kept per photo, shown in the photo view, thumbnails, Export all and Export, and saved in the
sidecar; they are in Undo / Redo, and Apply to all and Copy previous leave them alone. Flip and perspective stay in the
RawBoy tab, which brings Auto's crop along with the rest of the develop.
**Rotating, removing and exporting photos:** long-press a photo in the grid to start selecting, tap others to add them
(or **All**), then **↺** / **↻** to turn them all 90° left or right (thumbnails, photo view and exports follow; Apply to
all leaves each photo's rotation alone), **Remove** (a bin icon), or **Export** to save only the
selected photos, with the same format and size choices as Export all. RawBoy Desktop (Mac) also has **OK for Claude** there and in the
photo view when Settings › Claude › Pictures is on: it marks the photos Claude may look at (`docs/desktop.md`). Removing only takes them out of the batch; the
raw files stay where they are. On the web, Ctrl/Cmd-click also starts a selection, Shift-click selects every photo between the last
one picked and the clicked one, and Ctrl/Cmd+A selects all.

**File names (web and RawBoy Desktop):** the export sheet's **File name** box names the files from a template, remembered, with a live preview.
Keywords: `{name}` original name, `{camera}`, `{lens}`, `{iso}`, `{look}` (look, preset or RawBoy edits), `{date}` (2026-11-11),
`{time}` (14-30-05), `{year}` `{yy}` `{month}` `{day}` `{hour}` `{minute}` `{second}` (shoot date, else the file's date), and
`#` for the photo's number in the export: `#` = 1, `##` = 01, `###` = 001. The default is `{name}-auto`; `{date}_{name}_###`
gives `2026-11-09_DSCF1234_001.jpg`. Illegal characters become `_`; a name already taken gets `-001`, `-002`. Android and iOS
keep `<name>-auto`.

## JPEG, HEIC, PNG and TIFF

These files are already developed (8 bits per channel mostly, highlights clipped, noise reduction and sharpening baked
in), so results are lower quality than from RAW: the empty grid says so, and so does a message when an import includes
them. Auto takes them back to the light RawBoy's develop would have rendered them from (the exact inverse of the
default develop: AgX, applied per channel for these files, so even saturated sRGB colours come back) and leaves them as
they are: with no look, a photo exports as itself (median dE 0.5 for JPEG, 0.25 for HEIC). The auto develop then only
adds the base grain (the camera already chose exposure, tone, noise reduction and sharpening); looks, Film mode,
Strength and the sliders work as on raws. White balance starts at the file's (shown as D65) and moves relative to it.

- JPEG is decoded by jpegli at more than 8-bit precision (the inverse stretches shadows), on every platform, with its
  ICC profile (sRGB, Display P3, Adobe RGB and other matrix profiles) and EXIF (orientation, camera, exposure, GPS).
- Ultra HDR JPEGs (Pixel, recent Android: gain map in XMP `hdrgm` or ISO 21496-1) get their highlight headroom back,
  per channel, only where a channel is within half a stop of white: it renders the same at defaults, and Highlights
  or lower Exposure bring back what the SDR picture clipped.
- HEIC and PNG go through the platform's decoder (Android's ImageDecoder, iOS ImageIO, the browser; Chrome can't
  decode HEIC, Safari can), SDR only, with EXIF read from the file.
- TIFF: RawBoy's own reader (8/16-bit RGB or gray, strips or tiles, uncompressed, LZW, Deflate or PackBits, ICC,
  orientation, EXIF), used when no raw decoder takes the file (most raws are TIFF files too). Float TIFFs aren't
  read. PNG and TIFF are untested beyond a smoke test on the web.
