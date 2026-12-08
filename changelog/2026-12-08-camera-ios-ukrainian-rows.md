**RawBoy Camera: Ukrainian Settings rows (iOS, 2026-12-08)**

- The Settings rows Instant capture, Random light leak, Short-side sprockets, QR codes, Video stabilization, Shutter speed and ISO, and the hints under Save as HEIC, Keep raw and Shutter sound were still in English; they are in Ukrainian now.
- Code: `ios/Camera/i18n/StringsUk.swift`; `tools/ios_camera_strings/check.mjs` now also reads the text passed to the Settings rows, which it missed before.
