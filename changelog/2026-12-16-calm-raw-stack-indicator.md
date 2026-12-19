**Calmer burst merge indicator (iOS Camera, 2026-12-16)**

- The always-on stability chip under the eye button is gone. While the next shot will be merged, the top bar's **RAW** button reads **RAW ×N**, the number of frames the burst asks for.
- **Hold still: merging N frames** shows only when the phone is really shaking: for 2.5 s above the lenses, at most once a minute and three times per launch, and not again after a tap.
- Code: `ios/Camera/capture/StabilityAdvisor.swift` (`ShakeDetector`, `HoldStillHint`), `BurstCapturePlan.swift`, `CameraViewModel.swift`, `ios/Camera/ui/CameraScreen.swift`, `Help.swift`, `ios/Camera/i18n/StringsUk.swift`; Tests: `ios/EngineTests/StabilityAdvisorTests.swift`, `BurstCapturePlanTests.swift`, `StringsTests.swift`.
