**Camera: smoother white-balance changes in the viewfinder (iOS and Android, 2026-12-02)**

- The viewfinder's as-shot white balance now eases to the phone's AWB over about 1.5 s in photo mode and 3 s in video (in mireds, whatever the update rate) instead of following every swing, on Android and iOS and every lens. Shots keep the white balance of their own raw.
- Code: `ios/Camera/CameraViewModel.swift`, `ios/Camera/capture/VideoFormatSelection.swift`, `app-camera/src/main/java/app/rawboy/camera/CameraViewModel.kt`.
