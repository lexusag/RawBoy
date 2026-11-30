**Auto frame colour for Pentax / Contax 645 frames (Android, iOS, web, Desktop; RawBoy Camera, Pro and Auto, 2026-11-30)**

- New **Auto colour** switch beside the frame's Color (off by default): the shoot-info imprint takes the complement of the photo's main colour, picked from the whole spectrum, so a blue photo gets a warm imprint and a green one a magenta-red. Pictures with no clear colour, and black and white, keep the chosen Color. Date stamp is unchanged.
- The colour is picked from a 128 px develop of the photo with its own look, so a Redscale or Film look is judged by what it shows. It may differ from shot to shot.
- Code: `FrameColorPicker` (Kotlin, Swift, TS), `Pentax645Info.ledOverride/autoColor`, `Exporter` (all ports), `ExportFrameControls` / `ExportFrameSections` / `ExportFrameControls.tsx`, Camera settings; Tests: `FrameColorPickerTest`, `FrameColorPickerTests`, `frameColorPicker.test.ts`.
