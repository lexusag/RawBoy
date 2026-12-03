**Internal gallery standard swipes (Android, iOS, 2026-12-02)**

- Added standard Photos-style gestures to RawBoy Camera's internal gallery on both iOS and Android:
  - **Swipe down** on a photo or video (at 1× zoom) interactively drags the frame down and opens the **All Photos** grid.
  - **Swipe up** on a photo or video opens the **EXIF Info** sheet.
  - **Pull down from the top** of the All Photos grid (or drag the grid header bar down) dismisses the gallery back to the camera.
  - **Long-press** any tile in the grid enters multi-select mode with haptic feedback and selects it.
- Code: `ios/Camera/gallery/{GalleryPairing,GalleryView}.swift`, `app-camera/src/main/java/app/rawboy/camera/gallery/{GalleryPairing,GalleryScreen}.kt`; Tests: `GalleryPairingTest`, `GalleryPairingTests`.
