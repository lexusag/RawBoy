**RawBoy Android: Luma contrast in Pro and Auto (2026-12-02)**

- **Luma contrast** (-100..+100) under Contrast in Pro's Light tab and (-50..+50) under Contrast in Auto's Adjust tab, as on the web, Desktop and iOS: the same log slope on luminance only, so colour saturation holds. It is in the Light preset group and in edits JSON (`lumaContrast`), so presets and "Send to Auto" edits carry it between apps; Auto's "Apply to all" and "Copy previous" copy it.
- Tests: `LumaContrastTest` (uniform, Auto adjustment, presets, edits). Not built or run here (Android builds only in CI); needs a look on the phone: the slider's effect on a photo with saturated colour should match the web.
