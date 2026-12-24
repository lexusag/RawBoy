**Censor rewritten, lens flares, and light leaks that turn (Web, Desktop, 2026-12-24)**

- **Censor hides more.** Whatever the look, the photo under a cover is averaged over an area that grows with the cover, before any other
  edit. The older looks averaged over their Effect size alone, so outlines could still be made out. Covers you have already painted
  open as before, but hide more and may look smoother.
- Three new looks: **Lens blur** (the default; round discs, or those of an iris with 5 to 9 blades, and lamps turn into discs), **Light leak**
  and **Lens flare**, with their bright part over what they hide.
- Drag out an **Ellipse** (O) or a **Rectangle** (R) straight on the photo, up to 8 on a layer, or paint as before. **Show cover** (M)
  marks what is fully covered and where the edge is soft.
- **Censor is on RawBoy Desktop for the Mac**, with the same looks, keys and sidecars; a drawing tablet's pressure changes the brush size.
- **Lens flares** (web and Mac): twelve kinds (sun star, ghost chain, hoop, veiling glare, streak, rainbow arc, aperture ghost, dirty lens, sun ball,
  crescents, sensor dots, light rays), up to 4 a photo. Drag the light onto a lamp or the sun; the round knob points and sizes the flare.
- **Generated light leaks turn to any angle** (web, Mac, iPhone, Android) with a round knob or Rotation. **Hide what’s under** (not on Android) averages the
  photo away beneath a leak's or a flare's bright parts.
- Mac: **Copy previous** (⇧C) keeps this photo's own crop, masks, leaks, effects and healing. It replaced them with nothing.
- The iPhone app draws the covers and flares a sidecar brings, but has no tools for them. The Android app leaves them out.
- Code: `shaders/censor.frag`, `shaders/lens_flare.glsl`, `shaders/film_leak.glsl`, `Censor.ts/.swift`, `LensFlares.ts/.swift`, `CensorPass`, `CensorScatter`,
  `CensorPanel`, `FlaresPanel`; Tests: `censor.test.ts`, `lensflares.test.ts`, `filmleaks.test.ts`, `CensorTests`, `CensorPassTests`, `CensorDrawingTests`,
  `LensFlaresTests`, `FilmLeaksTests`, `FilmLeaksTest.kt`.
