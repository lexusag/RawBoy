**Camera: smoother white-balance changes in the viewfinder, Apple Log darker (iOS and Android, 2026-12-02)**

- The viewfinder's as-shot white balance now eases to the phone's AWB over about 1.5 s in photo mode and 3 s in video (in mireds, whatever the update rate) instead of following every swing, on Android and iOS and every lens. Shots keep the white balance of their own raw.
- iOS: Apple Log video is developed another 0.5 EV darker (1.5 EV in all) at Exposure 0.
- Code: `ios/Camera/CameraViewModel.swift`, `ios/Camera/capture/VideoFormatSelection.swift`, `app-camera/src/main/java/app/rawboy/camera/CameraViewModel.kt`.
