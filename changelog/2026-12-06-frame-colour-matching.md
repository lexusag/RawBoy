**Matching frame colour for Pentax / Contax 645 (Android, iOS, web, Desktop; RawBoy Camera, Pro and Auto, 2026-12-06)**

- With **Auto colour** on, a new choice **Complementary / Matching** sets how the imprint colour is picked: Complementary is the opposite of the photo's main colour (as before), Matching takes the same hue, so a blue photo gets a blue imprint. Same fallbacks: pictures with no clear colour, and black and white, keep the chosen Color. Existing settings keep Complementary.
- Code: `FrameColorPicker.pick(match:)` (Kotlin, Swift, TS), `Pentax645Info.matchColor`, `ExportSettings.frameColorMatch`, Camera `frameColorMatch`, the frame controls on each platform; Ukrainian lines in `StringsUk.kt`. Tests: `FrameColorPickerTest`, `FrameColorPickerTests`, `frameColorPicker.test.ts`.
