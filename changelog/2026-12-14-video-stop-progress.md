**Progress after stopping a video (Android Camera, 2026-12-14)**

- After Stop, the shutter used to stay a red stop square, looking frozen, while the file was finished. It now greys out with a spinning ring, and the status line names the step: *Finishing the video file…*, *Writing motion data…*, *Adding it to Gallery…*. A second tap during that time does nothing.
- Code: `CameraViewModel.videoSaving`, `ui/CameraScreen.kt` (`Shutter(busy)`); Ukrainian lines in `StringsUk.kt`.
