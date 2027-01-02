**Fix Android release startup crash from WorkManager/Room (Android, 2027-01-02)**

- Fixed an immediate crash on launch in `v1.35.0` release builds (`Failed to create an instance of class androidx.work.impl.WorkDatabase.canonicalName` in `WorkManagerInitializer`), caused by `mediapipe:tasks-vision:1.5.0` transitively pulling in unused `play:ai-delivery` → `work-runtime:2.9.1` → `room-runtime:2.5.0`.
- Excluded `com.google.android.play:ai-delivery` from `mediapipe-tasks-vision` since all models are bundled in assets.
- Code: `engine/build.gradle.kts`; Tests: verified `:app-video:assembleRelease` R8 build and launch on Pixel 9 Pro.
