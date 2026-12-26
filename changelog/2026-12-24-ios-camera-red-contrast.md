**Camera (iOS): reds that are easier to read (iOS, 2026-12-24)**

- The recording timer above the picture and the unsaved photos' Retry are a lighter red, the unsaved count's badge a darker one, so text and digits reach a contrast of 4.5:1. *Turn off* in the double exposure menu is white like the other lines.
- Code: `ios/Camera/ui/CameraScreen.swift`, `ios/Camera/ui/DoubleExposureControls.swift`, `ios/Engine/app/rawboy/view/Notices.swift`; design: `design/ios-camera` (`color/danger`, new `color/badge-red`).
