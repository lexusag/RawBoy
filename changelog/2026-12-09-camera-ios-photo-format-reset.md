**Camera no longer crashes when switching from video back to photo (iOS, 2026-12-09)**

- Fixed an abort in `addInput` reported from TestFlight 1.26.4 (25), after the previous fix moved it from `setSessionPreset`: the old camera is now handed back on an 8-bit sRGB format with default frame durations, not the video mode's 10-bit Apple Log / HLG format with a pinned frame rate.
- The log line `adding input …` records the device's format and colour space just before the session takes it, in case the abort recurs.
- Code: `ios/Camera/capture/CameraController.swift` (`configure`, `resetToPhotoState`); untested on a device (Camera is not built by CI).
