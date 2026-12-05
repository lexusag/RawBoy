**RawBoy Video viewfinder aspect ratio, boost monitoring, and Release APK (Android, 2026-12-05)**

- Fixed stretched viewfinder and playback aspect ratio on rotated sensors (`90°`/`270°` on Pixel 9 Pro) by passing upright `fullWidth`/`fullHeight` to `ViewfinderRenderer.Frame` in `RawVideoCameraController` and `RawClipPlayer`.
- Applied Camera2's `CONTROL_POST_RAW_SENSITIVITY_BOOST` gain to live monitor and playback shader exposure so indoor AE scenes display at metered brightness while keeping untouched sensor RAW on disk.
- Added `:app-video` (`RawBoy-Video-<TAG>.apk`) to `.github/workflows/release.yml` so GitHub Releases build/reuse and attach the signed RawBoy Video APK directly alongside Pro, Auto, and Camera.
