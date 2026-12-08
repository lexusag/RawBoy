**RawBoy Camera: Ukrainian and a language setting (iOS, 2026-12-08)**

- Settings › Language › Interface language: Phone (default, follows the phone), English or Українська, switching at once, as on Android. The viewfinder, Settings, Frames, the gallery, the help sheet, accessibility labels and messages are translated; look and film stock names, QR code contents and the tuning report stay as they are.
- The iPhone's permission prompts (camera, microphone, location, Photos) also appear in Ukrainian on a phone set to it.
- Code: `ios/Camera/i18n/Strings.swift`, `StringsUk.swift` (Android's table plus the iPhone's own lines), `tr(…)` across `ui/`, `gallery/` and `CameraViewModel.swift`, `uk.lproj/InfoPlist.strings`; Tests: `StringsTests`, `node tools/ios_camera_strings/check.mjs`.
