**Camera instant capture (iOS, 2026-12-01)**

- New Settings › Capture › Instant capture (on by default): you can keep pressing the shutter without waiting for the previous photo; it uses responsive capture and fast-capture prioritisation where the iPhone supports them (first step of Street mode on iOS).
- Code: `capture/CameraController.swift` (`applyInstantCapture`), `CameraSettings.swift`, `CameraViewModel.swift`, `ui/CameraScreen.swift`.
