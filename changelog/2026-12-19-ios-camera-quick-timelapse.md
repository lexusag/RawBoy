**Quick timelapse in RawBoy Camera (iOS, 2026-12-19)**

- A fourth mode, **TIMELAPSE**, beside PHOTO, LONG and VIDEO. The mode strip scrolls and keeps the active mode in the middle. A take is video without sound, up to 5 minutes, and stops by itself when free space falls under 1 GB, on critical heat or on a low battery.
- Takes are kept in the app as one package each (never in Photos) and shown on a new **Timelapse** page of the gallery. The editor sets speed (2× to 30×), trim, Loop and Crop (9:16, 1:1, 4:5) and exports an MP4 to Photos, a GIF (up to 30 s), a share, or the original to Files.
- A free-space widget on the viewfinder in VIDEO and TIMELAPSE shows how much is free and how long a take can be.
- Code: `ios/Camera/timelapse/`, `ui/FreeSpaceWidget.swift`, `CameraViewModel` timelapse mode, `GalleryView` Timelapse page; Tests: `TimelapsePackageTests`, `TimelapseRenderTests`.
