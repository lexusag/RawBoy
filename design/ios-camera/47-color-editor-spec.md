# Colors (Color Editor): coding spec for page 47

Source of truth: page **47 Color Editor** in `RawBoy PhotoCam.figcraft` (export: `screens/47-color-editor.png`). Scope: the photo editor of iOS RawBoy Camera, `ios/Camera/edit/`.
**Approved on 2026-12-30 and in code.** It follows the rules of pages 40 and 41 and adds no new kind of screen. Checked by expert review only, not with real users.

## What it does

Pick a colour in the photo, then change the hue, saturation and lightness of that colour only. The model is the Color Editor of Capture One (desktop); what its iPhone app offers could not be confirmed.

## Where it is

- `Colors` is the first cell of the Adjust › `More ›` row, so it is in view without scrolling. It reads `Pick ›`, or the number of colours when there are any. Landscape: the first row of the COLOR group.
- In a local edit it is the last cell of the part's row and works only inside the mask. While it is open the mask's handles are hidden, because a touch belongs to the picker.

## How it works

1. **Pick** (frames `pick`, `land_pick`). With no colours yet the dropper is on at once. A finger on the photo shows the loupe above it; the loupe's wide ring is the colour that will be taken (the mean of the sample square, never one pixel). Letting go takes it: the dropper turns off, a chip appears, Hue is selected. The dropper button at the row's right picks the next colour.
2. **Change** (frame `hue`). One row, one ruler, as everywhere: Hue (-60° to +60°), Saturation, Lightness (-100 to +100), Range (0 to 100, default 40), Feather (0 to 100, default 50). For the first three a thin strip under the ruler shows where the colour goes. The ranges and defaults are to be tuned on the phone.
3. **Check the range** (frames `range_80`, `range_40`). Everything the colour doesn't reach turns grey. It shows by itself while Range or Feather is dragged and for a second after a pick; the eye keeps it on. Never while Hue, Saturation or Lightness is dragged. Grey and not the red mask tint: a tint would hide the colour being judged.
4. **Several colours** (frame `three`). Chips stand on the photo, as the faces do in Retouch. Each is split: left before, right after. The selected one has a ring and its colour's name in words. A ring on the photo marks where the colour was taken; dragging the ring takes it again elsewhere. Overlapping ranges add up smoothly.
5. **`⋯` of the selected chip** (frame `menu`): Turn off, Reset, Delete. A colour that is off has a slash through its chip. All of it can be undone.
6. **No colour there** (frame `grey_spot`): white, grey and black have no hue to pick; the dropper stays on and says so.
7. The photos are not paged while Colors is open. Touch and hold still compares. `‹` goes back to the More row.
8. A black and white look has no colours: the cell is dimmed and a tap says so (not drawn).

## Names

Ukrainian: Colors = Кольори, Hue = Колірний тон, Saturation = Насиченість, Lightness = Світлота, Range = Діапазон, Feather = Розтушовка. Hue is not `Відтінок`, because that is already Tint in the same row, and not `Тон`, because that is Tone in Effects.

## Apple's guidelines it was checked against

- Sliders: minimum at the leading side, tick marks for precision, live feedback, the track may show the meaning.
- Color: nothing is told by colour alone (names in words, numbers, slash for off, ring for selected); wide colour.
- Gestures and accessibility: every action has a button; the 36 pt round buttons shared with page 41 need a touch area of 44. The dropper needs a VoiceOver way to pick: offer the photo's main colours as actions (not drawn).
- Context menus: a short menu, Delete last and red. It opens from a visible `⋯`, not only by touch and hold.

## What the shared engine needs

It has nothing like this today. The engine is shared with Desktop and the web, so this is a pull request for its owner to review.

- **Maths:** OKLab in wide colour, with the matrices `saturateLab` in `shaders/wide_color.glsl` already has. For each colour: a soft weight from the distance in hue and in saturation (Range = width, Feather = fall-off), which goes to zero near grey, where hue is only noise. The weight turns and scales a and b and bends L. Then the gamut limit `saturateLab` uses.
- **Place (decided 2026-12-30):** after film / LUT and before Curves and Levels, following the agreed order. Then the range matches what is seen, but a black and white look leaves nothing to pick. Before film, colours would also steer a black and white picture, but the range would not match the screen.
- **Picking** must sample the picture at that same stage, not the finished pixel on the screen.
- **Room on the GPU:** the Metal develop block is over the 4096 bytes `setFragmentBytes` takes and goes through an `MTLBuffer`; all 16 texture units are used (from `CLAUDE.md`, not measured again). Colours go into a texture that is only fetched from. Limit: 8 for the photo and 8 for each local edit.
- **Data:** a new field in the edits JSON, copy and paste, presets (a group of its own), Reset, the edited dot; off must leave every picture bit for bit as it is. Swift and Metal only for now: Android and the web keep neither the field nor the shader.
- **Preview:** a "grey outside the range" view for the eye, never exported.
- Measure on the phone: 60 fps with 8 colours, noise in blue skies and shadows, banding at the range's edge.

## Left out on purpose

The colour wheel (too small for a finger and it would cover the photo), the eight fixed colour ranges, evening a colour out (Uniformity; for skin there is Retouch › Skin), dragging on the photo to change a colour, a local edit made from a colour. The last three can come later.

## Engine contract

**Model** (`ios/Engine/app/rawboy/develop/ColorEdit.swift`): `DevelopParams.colorEdits: [ColorEdit]` and the same in a mask layer's adjustments, up to `ColorEdit.maxCount` (8) each. The fields:

| Field | Meaning | Limits, default |
|---|---|---|
| `hue`, `chroma`, `light` | the picked colour in OKLab: hue in degrees 0..<360, chroma, lightness | required |
| `hueShift` | Hue, degrees | -60..60, 0 |
| `saturation`, `lightness` | | -100..100, 0 |
| `range`, `feather` | | 0..100, 40 and 50 |
| `on` | off keeps the values | true |
| `x`, `y` | where it was picked, fractions of the decoded image as masks have them; nil when pasted or from a preset | optional |

A colour that was only picked changes nothing in the picture, but it is kept: "the list is empty" and "nothing to draw" are different questions.

**Weight** of a pixel with OKLab `l`, chroma `C`, hue `h` for a colour picked at chroma `Cp`, hue `hp` (angles in degrees, `smoothstep` as in GLSL):

```
w  = 4 + 0.5 * range                 // 40: 24 degrees either side
s  = 2 + 0.28 * feather              // 50: 16 degrees of fall-off
c0 = max(Cp * (0.6 - 0.005 * range), 0.008)
c1 = max(c0 + (0.9 * Cp - c0) * (0.3 + 0.007 * feather), c0 + 0.006)
m  = (1 - smoothstep(w, w + s, abs(h - hp))) * smoothstep(c0, c1, C) * smoothstep(0.02, 0.15, l)
```

The hue distance is `atan(cross, dot)` of the two directions, so red is no seam. A pick needs a chroma of at least `ColorEdit.minChroma` (0.02).

**Change**, all weights of one list worked out from the colour as it comes in, then summed:

```
a, b turned by sum(m * hueShift), scaled by max(1 + sum(m * saturation / 100), 0)
l to l ^ (2 ^ -sum(m * lightness / 100))
```

then `fromLab` of `tone.glsl` with `moved = length(change of a and b) + abs(change of l)`. A pixel no colour reaches comes out as the same bits. The CPU twin (`ColorEdit.applied`) has the same numbers and also makes the "after" half of a chip.

**Order:** film / LUT, the photo's colours, each layer's colours mixed in by its mask, then curves, levels and all the rest.

**The view "grey outside":** state of the drawing, never part of `DevelopParams`, undo, thumbnails or an export. The weight is taken where the colours are, the grey is drawn last, so that curves and effects don't tint it. In a layer the weight is also the mask's.
