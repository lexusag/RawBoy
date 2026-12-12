**Exposure- & shadows-aware auto denoise (Android, iOS, macOS, web, 2026-12-12)**

- RawBoy Auto: auto denoise now adapts live to the final exposure (including Brightness, looks, and presets without a Denoise & sharpening group) and positive Shadows lift (+1 EV at Shadows +100), keeping the Denoise slider as a relative offset on top.
- RawBoy Pro: added a compact live **Auto** toggle button beside the Luma denoise slider (RAW files). Turning it on measures the photo's noise (cached per open photo) and keeps Luma denoise, Color denoise and Sharpening synced to Exposure and Shadows live; moving any of the three by hand turns it off, and Undo/Redo keep it on where the restored edit still has the auto values. Pressing Pro's top-bar **Auto** button enables it as well.
- RawBoy Auto: Auto denoise all also gives RawBoy edits the measured denoise at their own exposure on iOS and macOS, as on Android and the web.
