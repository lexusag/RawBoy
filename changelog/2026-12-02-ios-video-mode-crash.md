**iOS Camera: fixed a crash when switching to video on an iPhone 13 Pro Max (iOS, 2026-12-02)**

- Video mode asked the camera output for 10-bit video before the camera's video format was set, which the output refuses on phones whose current format doesn't offer it (the app aborted in `setVideoSettings`). The format is now set first, the output's offered pixel formats are checked, and the camera falls back to SDR if 10-bit isn't offered.
- Code: `ios/Camera/capture/CameraController.swift`.
