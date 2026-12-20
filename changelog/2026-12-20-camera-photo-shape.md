**Camera: photo shape (Android, iOS, 2026-12-20)**

- New **photo shape** choice: Full (the sensor's own shape), 1:1, 4:5, 3:2, 16:9, 2.39:1 and 65:24 panoramic. The saved JPEG (and HEIC) is cropped to it, centred and after any digital zoom, keeping the way the phone is held (16:9 held upright is 9:16). The viewfinder shades what will be cut off, so the framing you see is the photo you get and nothing has to be cropped later. Frames and date stamps sit on the cropped picture; the DNG keeps the whole sensor; a random light leak is drawn for the cropped shape.
- Android: a button beside RAW in the top bar (Easy mode too) shows the shape and opens the list; also Settings › Photo › Photo shape. iOS: Settings › Photo shape.
- Code: engine `lens/FrameAspect.kt/.swift`, `FilmLeaks.fitToCrop`, `CameraSettings.frameAspect` (both), `ShotSaver`, iOS `CameraViewModel` develop, `FrameShade` in both `CameraScreen`s; Tests: `FrameAspectTest`, `FrameAspectTests`, `FilmLeaksTest`, `FilmLeaksTests`.
