**RawBoy Video: landscape layout, focus reticle, format tray, and Clips/Player UI polish (Android Video, 2026-12-07)**

- Added landscape layouts for Capture and Player with stable GL viewfinder hosting across rotation, plus tap-to-focus coordinate unrotation, an on-frame focus/AE-AF lock reticle, a recording tally border, and optional 3×3 / 2.39:1 framing guides.
- Replaced the crowded 10-chip Capture strip with a grouped lens selector, interactive Format summary pill & Format tray, dedicated AE/WB Lock button, interactive `MON` pill, total SSD + phone clip counter, in-app `?` help sheet, and system Back handling.
- Adopted `:engine`'s `CompactSlider` (centre-filled amber tracks with double-tap reset) across Capture and Player, added delete confirmation and SSD/Phone sections in Clips, moved secondary Player exports into a menu with `MM:SS:FF` timecode and icon transport controls, and aligned dialogs with `DESIGN.md`.
- Code: `app-video/src/main/java/app/rawboy/video/ui/{CaptureScreen,ClipsScreen,PlayerScreen,ExportDialog,DiagnosticsSheet,VideoComponents,VideoHelp,VideoTheme,VideoUiHelpers}.kt`, `VideoActivity.kt`; Tests: `VideoUiHelpersTest.kt`.
