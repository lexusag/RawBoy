**Camera: amber shutter ring shows the merge and your shake (Android, iOS, 2026-12-20)**

- The shutter's ring turns amber while the next shot will merge frames, with no text, haptic or sound. It is a closed circle while the phone is steady and opens into three jittering arcs when it shakes; steady your hand and it closes. With Reduce Motion it stays a circle and fades.
- Code: `ios/Camera/capture/ShakeMeter.swift`, `ui/CameraScreen.swift`; `app-camera/.../capture/ShakeMeter.kt`, `ui/ShakeRing.kt`; Tests: `ShakeMeterTests`, `ShakeMeterTest`.
