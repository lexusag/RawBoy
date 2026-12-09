**Camera: viewfinder output back to 8-bit before leaving video (iOS, 2026-12-09)**

- Switching from video back to photo now puts the viewfinder output back on 8-bit BGRA before the camera is re-added, so the session no longer re-picks a photo format while the output still asks for 10-bit video frames. Belt and braces for the video → photo abort; the TestFlight build that crashed (1.26.6 (26)) predates the earlier fix.
- Code: `ios/Camera/capture/CameraController.swift` (`configure`); untested on a device (Camera is not built by CI).
