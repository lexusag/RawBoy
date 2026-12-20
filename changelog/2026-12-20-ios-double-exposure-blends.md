**iOS Camera: Screen and Darken blend modes for Double exposure (iOS, 2026-12-20)**

- Double exposure on the iPhone now offers four blend modes: **Mix** (default), **Lighten**, **Screen** (soft linear-light brightening without blown highlights, `1 − (1 − a)(1 − b)`), and **Darken** (keeps the darker pixel, `min(a, b)`).
- Holding the Double exposure chip shows all four modes with a one-line explanation under each (English and Ukrainian); the remembered blend persists across launches only when "Remember settings" is on.
- Both the saved raw merge and the live viewfinder preview use the shared linear-light `HeldBlend` implementation, including across different lenses.
- Code: `ios/Engine/app/rawboy/metal/HeldBlend.swift`, `ios/Engine/app/rawboy/metal/ViewfinderRenderer.swift`, `ios/Engine/app/rawboy/metal/Helpers.metal`, `ios/Camera/capture/DoubleExposure.swift`, `ios/Camera/CameraSettings.swift`, `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/DoubleExposureControls.swift`, `ios/Camera/ui/Help.swift`, `ios/Camera/i18n/StringsUk.swift`; Tests: `DoubleExposureTests`, `ViewfinderTests`, `StringsTests`.
