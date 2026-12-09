**RawBoy Video: UI review fixes (Android, 2026-12-09)**

- Player: SSD takes offer Copy to phone instead of exports that only work on the phone's copy.
- Capture: the recording badge says WAV, AAC (Log HEVC/AV1, no dead level bars) or MIC OFF; guides sit on the recorded picture; Restore defaults moved to the bottom of the Format tray and asks first; the record button stays centred; trays open over the picture instead of shrinking it; the landscape rail is wider.
- Mon EV now only brightens the viewfinder: the player's Exposure is its own setting and is what MP4 exports use.
- Export and Diagnostics dialogs scroll in landscape; Clips explains where Log HEVC/AV1 MP4s go; less amber, larger touch targets, neutral sheet colours.
- Code: `app-video/.../ui/` (`CaptureScreen`, `PlayerScreen`, `ClipsScreen`, `ExportDialog`, `DiagnosticsSheet`, `VideoComponents`, `VideoTheme`, `VideoHelp`, `VideoUiHelpers`), `VideoViewModel`, `VideoActivity`; Tests: `VideoUiHelpersTest`.
