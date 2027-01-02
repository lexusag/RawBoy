import type { HelpSection } from '../common/HelpDialog';
import { driveConfigured } from '../../drive/protocol';

/** The RawBoy tab's "?" sheet. Keep it in step with the controls (Readme's Controls table). */
export const PRO_HELP: HelpSection[] = [
  {
    title: 'Basics',
    items: [
      { how: 'RawBoy · Auto · Browser', text: 'Switch between the apps (top left; top of the screen on phones).' },
      { how: 'Open, or drop a file', text: 'Opens a RAW file, or a JPEG, HEIC, PNG or TIFF (lower quality than RAW). Dropped .cube and HaldCLUT .png files go to Your LUTs.' },
      ...(driveConfigured() ? [{ how: 'Google Drive', text: 'Open › From Google Drive picks a photo in your Drive; Export › Save to Google Drive puts the export in a Drive folder you pick. RawBoy only sees the files you pick and the ones it saves.' }] : []),
      { how: 'Tabs', text: 'Light, Color, Detail, LUTs and Lens hold the sliders. Edits carry over to the next photo; crop, rotation, flips and scale don\'t.' },
      { how: 'Lens preset', text: 'Lens tab: name it (the lens by default) and Save lens preset keeps its settings for this photo\'s lens; the Auto tab corrects every photo taken with that lens with it, on top of its look. Manual lenses record no lens: the Auto tab lets you pick their presets by name.' },
      { how: 'Top bar', text: 'Crop & rotate (turn, flip, straighten, Vertical and Horizontal perspective, scale, crop), Presets, Masks, Light leaks, Effects, Lens flares, Heal, Censor, Undo and Redo (Ctrl/⌘ Z, Shift Ctrl/⌘ Z), Reset all, Auto Dev (automatic light and colour, keeps the LUT) and Export.' },
      { how: 'Looks', text: 'Click the photo to see the area there through every LUT and film stock as vertical stripes; click a stripe to use that LUT (Film stock off) or stock (Film stock on). Drag the window to look elsewhere, also past the photo\'s edges (it shows a quick copy while moving and the exact pixels once it rests). Several pages when the looks do not fit (‹ ›, or the arrow keys), at most 8 looks a page. With a mouse, drag the grip in the window\'s bottom-right corner to make it larger or smaller (it is remembered; double-click the grip for the default size). Esc closes it.' },
      { how: 'Change keys…', text: 'Above: gives any command of RawBoy a key of your own, also those without one.' },
      { how: 'Back to Auto', text: 'Returns a photo opened from the Auto tab (Edit in RawBoy) there with these edits; Send to Auto adds any other photo to Auto\'s batch with them.' },
    ],
  },
  {
    title: 'Photo',
    items: [
      { keys: ['Z'], how: 'double-click', text: '100% view at the pointer; again to go back to the whole photo. Drag to pan.' },
      { how: 'Mouse wheel over the photo', text: 'Zoom in and out around the pointer, from a quarter of the whole photo (stops once at the whole photo, so masks and light leaks can be placed outside its edges) up to 400% (stops once at 100%). A trackpad pinch works too; double-click goes back to the whole photo.' },
      { how: 'Pinch (touch screens)', text: 'Two fingers zoom around their middle, up to 400% (stops once at 100%), and pan with it; the finger left keeps panning. Out past the whole photo shrinks it to a quarter; a double-tap goes back to the whole photo.' },
      { how: 'Press and hold', text: 'Compare with the as-shot render.' },
      { keys: ['\\'], how: 'or Compare', text: 'Show the as-shot render until pressed again.' },
      { keys: ['Y'], how: 'or Split', text: 'Before/after slider: the as-shot render left of a divider you drag (or move with the arrow keys), your edit on the right. The divider keeps its place from photo to photo; zooming in or opening a tool hides it until you are back at the whole photo.' },
      { keys: ['C'], how: 'or Crop (top bar)', text: 'Open or close Crop & rotate. Drag the corners, edges or inside of the frame to crop, or outside it to rotate (straighten, up to 45° each way). Extend canvas lets the crop reach past the photo\'s edges (the Left, Right, Top and Bottom chips choose which; the frame sticks a little to the photo\'s edges as you drag); the new area is filled from the picture.' },
      { keys: ['Ctrl/⌘ C'], how: 'Copy edits', text: 'Copies this photo\'s edits (not Lens, Masks, Denoise, Detail or generated leaks; never crop or rotation). Press it twice quickly to choose which groups.' },
      { keys: ['Ctrl/⌘ V'], how: 'Paste edits', text: 'Gives this photo the copied edits (also from Auto), as one undo step.' },
      { keys: ['Shift+C'], how: 'or Copy previous edits', text: 'Copies the previous photo\'s edits onto this photo (white balance only if changed; crop, rotation, flips, perspective, masks, light leaks, effects, lens flares, healing and censor layers stay).' },
      { keys: ['D'], how: 'or click outside the photo', text: 'Change the frame around it: grey, white or black.' },
      { how: 'Histogram', text: 'Above the tabs: red, green and blue levels of the developed photo, with the share of crushed shadows (left) and clipped highlights (right). Click it to mark them blue and red on the photo.' },
    ],
  },
  {
    title: 'Sliders and tools',
    items: [
      { how: 'Tab switch', text: 'Once a tab has edits, its switch at the top turns them off and on again: the values are kept and the photo shows the defaults, to compare.' },
      { how: 'Double-click a slider', text: 'Reset it (clicking its value does too).' },
      { how: 'Mouse wheel over a slider', text: 'Move it without clicking; with Shift in big steps, with Ctrl/⌘ in fine ones. A wheel that is scrolling the panel keeps scrolling it.' },
      { how: 'Mouse wheel over Film stock or Stock', text: 'Step through the film stocks without clicking. A wheel scrolling the panel leaves it alone.' },
      { how: 'Pick white balance', text: 'Color tab: click something neutral grey and Temperature and Tint make it grey. Auto WB solves them for a draggable extendable rectangle; Reset WB returns to as-shot defaults.' },
      { how: 'Channel order', text: 'Color tab: which of the photo\'s channels red, green and blue show. BGR swaps red and blue, for infrared colour: set the white balance first.' },
      { how: 'Curves', text: 'Light tab: click the box to add a point, drag it, double-click it to remove. On touch, press on the curve or a point; elsewhere the box scrolls. RGB, then Red, Green and Blue.' },
      { how: 'Detail', text: 'Luma and Color denoise work separately; click Auto beside Luma denoise (RAW) to keep both and Sharpening following Exposure and Shadows live (moving any of the three turns it off; Undo keeps it). AI denoise (experimental, WebGPU) runs a neural denoiser on top of Luma and Color denoise (turning on Auto denoise if both are 0); it shows at 100% and in exports, not in the fit view. Local contrast brings out texture; High-pass contrast is wider clarity. Portrait retouch provides six live modular controls (Blemishes, Skin even, Redness, Under-eyes, Lines and Shine) composed in real time from a cached per-photo analysis, plus Skin mask, Tone check and Colour check visual aids. Fake anamorphic flare adds horizontal cinema streaks (Neutral, Blue, Golden or Magenta, with an optional Ghosts switch: faint reflections of the lights mirrored through the middle of the frame, like the internal reflections of a real lens; big lit windows and signs do not flare). Tap Grain\'s name for its size, roughness and color.' },
      { how: 'Lens', text: 'Embedded profile, Distortion, Horizontal distortion (bows verticals like an anamorphic lens), Crop (0 auto-crops empty edges; negative shows the curved edges, positive crops tighter), Fisheye (straightens a fisheye lens towards rectilinear; set the lens field of view, and for a circular fisheye the size and centre of its image circle), Vignetting and Chromatic aberration. Use Lensfun profile corrects distortion, chromatic aberration and vignetting from the Lensfun lens database: Auto matches the camera and lens from the photo\'s EXIF, Pick lens searches the database, Generic takes a crop factor, focal length, aperture and lens type (incl. fisheye) for a lens that is not in it.' },
      { how: 'Presets', text: 'Save the edits by group, apply, import and export .rawboy.json files. Select to batch-delete or export. Import, export, rename and delete work with no photo open too.' },
    ],
  },
  {
    title: 'Masks',
    items: [
      { keys: ['B'], text: 'Brush (adds a brush layer if none is selected)' },
      { keys: ['E'], text: 'Erase' },
      { keys: ['V'], text: 'Move: drag a gradient\'s or stripe\'s lines and handles' },
      { keys: ['[', ']'], text: 'Smaller or larger brush' },
      { keys: ['Space'], text: 'Hold to pan while zoomed' },
      { how: 'Middle mouse button, drag', text: 'Pan the zoomed photo, also while a tool paints with the left button (Healing brush, Censor, Masks, Light leaks, Effects, Lens flares).' },
      { keys: ['Mod+Z'], text: 'Undo (each stroke is one step); with Shift, Redo' },
    ],
  },
  {
    title: 'Light leaks',
    items: [
      { how: 'Generate (🎲 Random, New variation)', text: 'Generates a procedural film leak or defect (Edge burn, Blob, Streak, Sprocket holes, Fog, Rebate glow, Flare, Start of roll, End of roll, Film tear, Dust & scratches, Chemical stain, Scratches), sharing the 4-layer budget with hand-placed leaks. Pick Any for a full roll or a type chip to reroll just that type; New variation changes only the pattern seed. Drag inside the box to move it, drag its 8 handles to stretch it, or the round knob to turn it to any angle (Shift: steps of 15°; Rotation does the same); the solid edge marks where the leak enters from (or choose ↔ Horizontal / ↕ Vertical for scratches). Hide what’s under averages the photo away beneath its bright parts, so nothing shows through. Generated leaks can be saved in presets under the Light leaks (generated) group.' },
      { how: '+ Streak, + Glow, + Triangle', text: 'Adds a film-style light leak (up to 4), made like a Photoshop one: a white shape with an orange and a red glow, in Screen mode, so the photo shows through the glow and the grain stays on top. Drag it anywhere inside to move it, the dots to resize, a glow\'s hollow dots to reshape its outline (Round outline undoes it), the round knob to turn it, the square to bend it. The switch changes the selected leak\'s shape.' },
      { how: 'Intensity, Cover', text: 'Cover at 100% hides everything in the leak\'s whitish middle (about half way out to its outline), however the light falls on it; make the leak a little larger than what it hides: a natural-looking way to cover part of a nude for social media. Cover 0 lets the photo show through the light; Intensity fades the whole leak.' },
      { how: 'Bend, Taper, Warp, Texture', text: 'Bend curves the leak into an arc, Taper narrows it towards one end, Warp makes its outline organic (it only grows). Texture burns the light in like film: white in the middle, yellow, orange and red towards the edge, mottled and streaked. New pattern picks another warp and texture.' },
      { how: 'Softness, Glow, Colour', text: 'Softness blurs the white core, Glow sets how far the coloured light reaches, Colour goes from magenta-red to amber. Hand-placed leaks belong to the photo: presets don\'t keep them.' },
    ],
  },
  {
    title: 'Healing brush',
    items: [
      { how: 'Paint on the photo', text: 'Click for one spot, drag to paint a continuous stroke over dust, blemishes, hairs or small objects (up to 512 strokes a photo). Heals incrementally in full resolution with dirty-rect preview updates; Compare (\\ or press-and-hold) shows the unhealed original. Zoom in (double-click, Z, wheel or pinch) for fine work; Space or middle-drag pans.' },
      { how: 'Heal & Clone', text: 'Heal (1) fills smooth tone from the surroundings and borrows only fine texture from a nearby clean area so donor shading never bleeds in. Clone (2) copies donor pixels directly with zero boundary bleed (ideal next to sharp hair, eyes or edges). Opacity blends partially with the original. For automatic spots and shadowed skin bumps, use Auto spots and Auto bumps in the Detail tab.' },
      { how: 'Source sampling & pins', text: 'Hold Alt and click to sample a donor source (clone-stamp workflow) with a live synchronized source reticle while painting, or drag the dashed donor pin on canvas. Click any pin to select and adjust its mode, size, feather, opacity or position; press H to cycle pin visibility (Auto / All / Off) and V to toggle Visualize Spots.' },
      { keys: ['B'], text: 'Open or close the Healing brush (inside Masks, B is that tool\'s brush)' },
      { keys: ['1', '2'], text: 'Switch between Heal and Clone modes' },
      { keys: ['[', ']'], text: 'Smaller or larger brush (with Shift: softer or harder feather)' },
      { keys: ['H'], text: 'Cycle stroke pin visibility (Auto / All / Off)' },
      { keys: ['V'], text: 'Toggle Visualize Spots relief check view' },
      { keys: ['Esc', 'Enter'], text: 'Deselect stroke (or finish healing session)' },
      { keys: ['Delete'], text: 'Removes the selected stroke' },
    ],
  },
  {
    title: 'Censor',
    items: [
      { how: 'Cover an area', text: 'Drag out an Ellipse, a Rectangle or a Stripe on the photo, or paint over the area. Drag a shape inside to move it, its dots to size it and the round knob to turn it; Shift keeps it even, or turns it in steps of 15°. A stripe\'s square bends it; move one over the photo\'s side and widen it, and it fades into the photo like a gradient. Up to 4 layers of one look each, with up to 8 shapes and your brush strokes on every layer; Erase takes away from all of them.' },
      { how: 'Looks', text: 'Lens blur (round discs, or those of an iris with 5 to 9 blades; it grows from the edge inwards like real focus), Light leak and Lens flare (with their bright part over the cover; a Streak is a beam from the photo\'s nearer side), Soft colour (one smooth patch of the area\'s own colour), Smear, Frosted glass, Mosaic, Oil paint, Halftone, Hatching, Ink brush, Comic stripes and Sticky tape. The photo under a cover is averaged away before any other edit, over an area that grows with the cover, so no slider brings it back. The exception is a Lens blur turned down below what hides: the panel says so. A large dark or light patch can still be guessed from its tone: look at the result before you post it, and make the cover a little larger than what it hides.' },
      { how: 'Comic stripes and Sticky tape', text: 'Comic stripes are flat stripes of one colour, with an Outline if you like; Sticky tape is Masking, Clear or Duct tape. Across and Down put a stripe through the middle of the photo, Top, Bottom, Left and Right along a side, Frame along all four. The width slider sets all of the layer\'s stripes, Angle and Bend the selected one. Both looks have a hard edge and one Colour for the whole layer, and work on ellipses, rectangles and brush strokes too. Very strong colours come out a little paler than picked.' },
      { how: 'Blur or Effect size, Edge softness, Strength', text: 'The size of the blur, strokes, tiles, dots or lines. Edge softness fades a shape out past its outline and never uncovers what is inside it. Keep Strength at 100: below it some of the original shows through. Mosaic\'s Glass colour tints the pieces like coloured glass; Halftone and Hatching have Contrast, and Hatching\'s Keep colour draws in the area\'s colours. New pattern lays the look out anew.' },
      { how: 'Brush', text: 'Brush size, Hardness (how wide the smooth edge is) and Smoothing (the line trails the pointer and comes out steadier) apply to new strokes. A pen\'s pressure changes the brush size; its eraser end erases.' },
      { how: 'Colour', text: 'Auto keeps the area\'s own colours; pick a colour with the swatch, a hex value, Pick (the eyedropper on the photo) or a recent colour, and Colour mix sets how far the look moves towards it. The light looks have colours of their own.' },
      { keys: ['X'], text: 'Open or close Censor' },
      { keys: ['O', 'R', 'S'], text: 'Drag out an ellipse, a rectangle, a stripe' },
      { keys: ['P', 'E', 'I'], text: 'Paint, Erase, Pick a colour' },
      { keys: ['M'], how: 'or Show cover', text: 'Mark the covered area: red is fully covered, yellow is the soft edge' },
      { keys: ['Alt'], text: 'Hold to erase while painting' },
      { keys: ['[', ']'], text: 'Smaller or larger brush' },
      { keys: ['Delete'], text: 'Removes the selected shape' },
      { keys: ['Enter'], text: 'Finish, same as Done (the layers stay)' },
    ],
  },
  {
    title: 'Lens flares',
    items: [
      { how: '+ Add', text: 'Adds a random lens flare (up to 4), of the kind you pick or any: Sun star, Ghost chain, Hoop, Veiling glare, Streak, Rainbow arc, Aperture ghost, Dirty lens, Sun ball, Crescents, Sensor dots or Light rays. New variation draws the selected one anew; its switch changes the kind.' },
      { how: 'On the photo', text: 'Drag the white dot onto a lamp or the sun, or out of the frame. The round knob points the flare and sizes it (Shift: steps of 15°).' },
      { how: 'Brightness, Softness, Colour, Hide what’s under', text: 'Colour mix sets how far the flare\'s own colours move towards Colour. Hide what’s under averages the photo away beneath the flare\'s bright parts, so nothing shows through. Flares belong to the photo: presets don\'t keep them.' },
    ],
  },
  {
    title: 'Effects',
    items: [
      { how: '+ Lightning, + Sparks, + Trails, + Swirl', text: 'Adds a lomo light effect (up to 4): a forked lightning bolt, an electric spark cluster, streaks of moving light or neon swirls, a new random one each press. It glows into the photo like light double-exposed onto film and the grain stays on top. Drag inside it to move it, the dots to size it, the round knob to turn it; the switch changes the selected effect\'s kind.' },
      { how: 'New random', text: 'Draws a new random pattern with the same size, colour and settings: press it until you like one.' },
      { how: 'Branches, Thickness, Glow, Colour, Colour mix', text: 'Branches (Sparks, Strands) sets how much there is, Thickness the line width, Glow how far the coloured glow and soft halo reach, Colour the hue and Colour mix how far each line may drift from it (sparks in blue, violet and green). Effects belong to the photo: presets don\'t keep them.' },
    ],
  },
];
