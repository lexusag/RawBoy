**RawBoy Camera: safer private photos, timelapses and lock screen (Android, 2026-12-28)**

- Over the lock screen the camera no longer shows how much is kept **Only in RawBoy** nor **Move all to Photos**, your presets, or the cover, messages and finished exports of timelapses shot before it was opened.
- **To Photos** and **Move all to Photos** delete a photo in RawBoy only after its copy is checked to be whole, and wait while a DNG is being compressed.
- A timelapse can't get lost or lose edits when the editor, an export and the camera write to it at the same time.
- A timelapse that a crash interrupted before its first frame was developed takes looks and crop shapes in the editor like any other.
- The export notification goes away also when an export ends right after it starts.
- Code: `gallery/PrivatePhotos.kt`, `gallery/SessionScope.kt`, `timelapse/TimelapsePackage.kt`, `timelapse/SeriesExports.kt`, `timelapse/SeriesEditorModel.kt`, `CameraViewModel.kt`; Tests: `PrivatePhotosTest`, `TimelapsePackageTest`, `SeriesLooksTest`.
