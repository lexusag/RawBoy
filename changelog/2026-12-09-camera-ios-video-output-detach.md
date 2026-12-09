**Camera: no crash switching from video back to photo (iOS, 2026-12-09)**

- Switching from video back to photo aborted the app on the iPhone 17 Pro Max (TestFlight 1.26.9 (27), with #629 and #633 in). The console gave the reason: `Unsupported format ((null))` from `addInput`: the viewfinder output still asked for video mode's 10-bit x420, so the session found no `.photo` format for it. The output now leaves the session while the camera is re-added and comes back on 8-bit BGRA.
- Code: `ios/Camera/capture/CameraController.swift` (`configure`). Builds for the device; untested on the phone.
