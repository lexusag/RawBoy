package app.rawboy.ui

import app.rawboy.view.HelpItem
import app.rawboy.view.HelpSection

/** RawBoy's "?" sheet. Keep it in step with the controls (Readme's Controls table) and RawBoy Web's `ui/pro/help.ts`. */
internal val PRO_HELP = listOf(
    HelpSection(
        "Basics",
        listOf(
            HelpItem("Open", "Opens a RAW file, or a JPEG, HEIC, PNG or TIFF (lower quality than RAW); or open one with RawBoy from another app."),
            HelpItem("Tabs", "Light, Color, Detail, LUTs and Lens hold the sliders. Edits carry over to the next photo; crop, rotation, flips and scale don't."),
            HelpItem("Lens preset", "Lens tab: name it (the lens by default) and Save lens preset keeps its settings for this photo's lens; Send to Auto also hands it to RawBoy Auto, which corrects every photo taken with that lens on top of its look. Manual lenses record no lens: Auto lets you pick their presets by name."),
            HelpItem("Top bar", "Crop & rotate (turn, flip, straighten, Vertical and Horizontal perspective, scale, crop), Masks, Light (leaks and effects), Heal (healing & clone brush), Presets, Auto Dev (automatic light and colour, keeps the LUT) and Export; Undo, Redo and Reset all under them. Long-press a tool for its full name."),
        ),
    ),
    HelpSection(
        "Photo",
        listOf(
            HelpItem("Double-tap", "100% view at that point; drag to pan, double-tap again to go back."),
            HelpItem(
                "Pinch",
                "Two fingers zoom around their middle, up to 400% (stops once at 100%), and pan with it; the finger left keeps panning. Out past the whole photo (it stops once there) shrinks it to a quarter, leaving room around it for masks, light leaks and effects; double-tap goes back to the whole photo.",
            ),
            HelpItem("Press and hold", "Compare with the as-shot render (including before healing)."),
            HelpItem("Tap outside the photo", "Change the frame around it: grey, white or black."),
            HelpItem("Histogram", "Above the tabs: red, green and blue levels of the developed photo, with the share of crushed shadows (left) and clipped highlights (right). Tap it to mark clipped highlights red and crushed shadows blue on the photo."),
        ),
    ),
    HelpSection(
        "Sliders and tools",
        listOf(
            HelpItem("Double-tap a slider", "Reset it (tapping its value does too)."),
            HelpItem("Pick white balance", "Color tab: tap something neutral grey and Temperature and Tint make it grey. Auto WB solves them for a draggable extendable rectangle; Reset WB returns to as-shot defaults."),
            HelpItem("Channel order", "Color tab: which of the photo's channels red, green and blue show. BGR swaps red and blue, for infrared colour: set the white balance first."),
            HelpItem("Curves", "Light tab: touch the curve to add a point, drag it, double-tap it to remove; elsewhere the box scrolls. RGB, then Red, Green and Blue."),
            HelpItem("Detail", "Luma and Color denoise work separately; tap Auto beside Luma denoise (RAW) to keep both and Sharpening following Exposure and Shadows live (adjusting any of the three turns it off; Undo keeps it). Local contrast brings out texture; High-pass contrast is wider clarity. Fake anamorphic flare adds horizontal cinema streaks (Neutral, Blue, Golden or Magenta, with an optional Ghosts switch: faint reflections of the lights mirrored through the middle of the frame, like the internal reflections of a real lens; big lit windows and signs do not flare). Tap Grain's name for its size, roughness and color."),
            HelpItem("Portrait retouch", "Detail tab: six live modular controls (Blemishes, Skin even, Redness, Under-eyes, Lines and Shine) composed in real time from a cached per-photo analysis with head-roll-aware anatomical regions, colour-guided skin refinement and Skin mask, Tone and Colour check views. Also available per layer in the Masks panel."),
            HelpItem("Healing brush", "Heal in the top bar: tap or drag continuous strokes (up to 512 per photo) in Heal (smooth surrounding tone + nearby clean texture) or Clone (edge-safe direct copy) mode with Size, Feather and Opacity. Use Pick source to sample a donor point, drag any pin or dashed source circle to adjust it, and toggle Visualize spots to inspect dust and blemishes. For automatic spots and shadowed skin bumps, use Auto spots and Auto bumps in the Detail tab."),
            HelpItem("Lens", "Embedded profile, Distortion, Horizontal distortion (bows verticals like an anamorphic lens), Crop (0 auto-crops empty edges; negative shows the curved edges, positive crops tighter), Fisheye (tap its name: straightens a fisheye lens towards rectilinear; set the lens field of view, and for a circular fisheye the size and centre of its image circle), Vignetting and Chromatic aberration."),
            HelpItem("Masks", "Brush, linear, radial and stripe layers with their own light, colour, lens blur and portrait retouch. Brush or Erase paints on any layer."),
            HelpItem("Light leaks", "Film-style light (up to 4: streaks, glows, triangles), made like a Photoshop light leak: a white shape with an orange and a red glow, in Screen mode, so the photo shows through and the grain stays on top. Drag one anywhere inside to move it, the dots to resize, the round knob to turn it, the square to bend it; Bend, Taper and Warp reshape it, Softness blurs the core, Glow sets how far the colour reaches. At 100% intensity its white middle (inside the dashed line) hides what is under it, a tasteful way to cover part of a nude. Generated leaks turn with their round knob or Rotation too. Leaks belong to the photo: presets don't keep them."),
            HelpItem("Light effects", "Effects (the Effects switch at the top of the Light leaks panel): up to 4 \"lomo\" light effects, like light double-exposed onto film: + Lightning, + Sparks, + Trails or + Swirl, a new random one each press. It glows into the photo and the grain stays on top. Drag inside it to move it, the dots to size it, the round knob to turn it; New random draws a new pattern with the same settings, and the switch changes its kind. Effects belong to the photo: presets don't keep them."),
            HelpItem("Presets", "Save the edits by group, apply, import and export .rawboy.json files, or Send to Auto for a whole batch. Select (or long-press) to batch-delete or export."),
            HelpItem("Send to Auto (this photo)", "Export › Send to Auto adds this photo to RawBoy Auto's batch with every edit, crop, masks, lens blur, healing strokes and light leaks included, so Auto's Export all renders it as here. For the same look on a whole batch, use a preset instead: the photo's own crop, brush strokes, healing and leaks don't fit other photos."),
        ),
    ),
)
