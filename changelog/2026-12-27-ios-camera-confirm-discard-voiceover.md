**Ask before discarding, and a gallery grid VoiceOver can read (iOS Camera, 2026-12-27)**

- Discard on a finished long exposure now asks first, as swiping the sheet down already did.
- Deleting a preset now asks first and names the preset. The Undo notice is still there.
- VoiceOver reads each photo and video in the gallery grid (what it is, when it was taken, format, Only in RawBoy, edited, kept or rejected), says when it is selected, and offers a Select action.
- Code: `ios/Camera/ui/LongExposureResultSheet.swift`, `ios/Camera/edit/PresetsPanel.swift`, `ios/Camera/gallery/GalleryView.swift`; Tests: `CullAndPresetTests`.
