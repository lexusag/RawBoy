**RawBoy Camera: Portrait blur in the FX panel (Android, 2026-12-25)**

- **Portrait blur** is the first switch in the FX panel, in place of the old button in the top bar. As that button did, it switches Save depth map in DNG and Generate portrait in camera on and off together; Depth from stays in Settings › Experimental.
- A third white dot under FX shows that it is on. Phones under 6 GB of memory don't get the switch, as before.
- Code: `CameraSettings.withPortrait`, `CameraViewModel.setPortrait`, `EffectsPanel` and `FxButton` in `ui/CameraScreen.kt`, `ui/Help.kt`, `i18n/StringsUk.kt`; Tests: `CameraSettingsTest`.
