**Camera no longer crashes when switching video and photo (iOS, 2026-12-09)**

- Fixed an abort in `setSessionPreset` reported from TestFlight 1.26.2 (24): the old input is now removed and its device put back on sRGB before the session preset changes.
- Code: `ios/Camera/capture/CameraController.swift` (`configure`, `resetColorSpace`); untested on a device (Camera is not built by CI).
