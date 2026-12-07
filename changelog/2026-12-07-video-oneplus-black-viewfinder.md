**RawBoy Video: picture on OnePlus (Android, 2026-12-07)**

- On OnePlus phones the viewfinder and recorded takes were black: without a processed stream next to the raw one, the phone's camera ran no auto exposure or white balance and delivered empty raw frames. RawBoy Video now adds the preview stream there, so exposure, white balance and the picture work; the Pixel keeps its RAW-only session.
- Other phones (not Pixel) that report no white balance for about a second switch to the same session by themselves (and back, if the phone refuses it), and a frame reporting no white balance keeps the last good one instead of turning the picture black.
- Code: `RawVideoCameraController` (`needsPreviewStream`, `setSurfaceTexture`, `onCaptureCompleted`).
