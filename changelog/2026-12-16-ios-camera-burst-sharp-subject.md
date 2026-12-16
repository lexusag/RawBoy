**Sharp tracked subject in burst merge (iOS Camera, 2026-12-16)**

- New experimental setting **Sharp tracked subject** (Settings › Saving › RAW, off by default). With a subject tracked at the shutter, Bayer burst merge takes the sharpest of the first frames on the subject as its reference and, after the merge, keeps the reference's own pixels over the person where it moved (Vision person mask, motion-gated), so movers do not ghost. With tracking off or the setting off, the merge is unchanged.
- Code: `ios/Engine/app/rawboy/raw/BurstSubject.swift`, `ios/Camera/capture/BurstSubjectMask.swift`, `CameraController.swift`, `CameraViewModel.swift`, `CameraSettings.swift`, `ios/Camera/ui/SettingsSheet.swift`, `ios/Camera/i18n/StringsUk.swift`; Tests: `ios/EngineTests/BurstSubjectTests.swift`.
