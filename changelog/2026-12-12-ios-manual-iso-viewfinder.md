**ISO and shutter by hand: steady viewfinder, clear AUTO (iOS Camera, 2026-12-12)**

- Lowering the ISO (or shortening the shutter) by hand no longer darkens the viewfinder twice as much and then brightens it back: the viewfinder follows the camera's frames and stops at what the photo will look like.
- With ISO and shutter by hand or AE LOCK, the viewfinder no longer adds scene recognition's tone changes that the photo doesn't get.
- The manual panel's **AUTO** is a filled light pill (as the zoom buttons mark the active lens) while the selected value is automatic, plain gray text otherwise; VoiceOver reads it as selected.
- Code: `ios/Camera/capture/ManualExposure.swift` (`liveEv`, `frameEv`), `ios/Camera/CameraViewModel.swift`, `ios/Camera/ui/ManualPanel.swift`, `ios/Camera/capture/CameraController.swift` (log); Tests: `ManualExposureTests`.
