**Decoder flags from the iPhone plumbed through (Android Camera, 2026-12-19)**

- The shared decoder's clip-plateau detection (each channel's real clip found from the pixels, so a lamp blown in a merged shot stays white) and the pedestal sized from the file's range can now be set from a phone profile: `StillProfile.clipPlateau` (merged and highlight-bracket shots only) and `BlackFix.AUTO_PEDESTAL`. No profile turns them on yet, so every phone decodes as before; each needs a merged lamp shot on that phone first.
- Code: `engine/.../raw/BlackFix.kt`, `RawNative.open`, `jni_bridge.cpp`, `app-camera/.../platform/CameraPlatform.kt`, `ShotDevelop.blackFix`, `ShotSaver.decodeBlackFix`; tests `ShotDevelopBlackTest`, `TensorLayerTest`.
