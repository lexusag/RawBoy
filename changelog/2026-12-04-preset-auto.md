**Presets measure on each photo: Auto parts and heal finds (Web Pro, 2026-12-04)**

- Save preset has an **Auto** choice beside Light, White balance, Color and Denoise & sharpening. A preset with Light on Auto sets exposure, contrast, highlights, shadows, whites and blacks the way the Auto button does, measured on each photo it's applied to, and copies everything else as saved. White balance on Auto measures temperature and tint, Color on Auto measures saturation (the primaries stay as saved), and Denoise & sharpening on Auto measures them from each photo's noise.
- **Find on each photo:** a preset can also find **Bumps** (shadowed skin bumps → Bump heal spots) and **Spots** (dark or red blemishes → Spot heal spots), each with a sensitivity. A preset can hold only finds.
- Applying such a preset is one undo step. The preset list shows "Light (auto)" and "Finds bumps".
- Heal brush: **Find spots** next to Find bumps, and a **Find sensitivity** slider for both.
- File format: an optional `"auto": {"parts": [...], "bumps": n, "spots": n}`. Values are still saved, so Android, iOS and Desktop apply the saved numbers. In RawBoy Auto, a measured part stays the auto develop's.
- Code: `Presets.ts` (`AutoPart`, `PresetAuto`, `autoFieldsOf`, `findsHeals`), `HealSpots.ts` (`foundHealSpots`, `findMinScore`), `ProStore` (`applyPreset`, `measureAuto`, `findSpots`), `PresetsPanel.tsx`, `HealPanel.tsx`; Tests: `presetauto.test.ts`.
