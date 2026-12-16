**Random light leak now shows when zoomed in (Android and iOS Camera, 2026-12-16)**

- With digital zoom, the saved JPEG is a centre crop, and the random light leak was placed on the whole frame, so edge, rebate, sprocket and start-of-roll leaks could fall in the cropped-off border: "Every shot" looked like it skipped shots. The leak is now moved into the crop (`FilmLeaks.fitToZoom`).
- Code: `FilmLeaks.kt/.swift`, `ShotSaver.kt`, `CameraViewModel.swift`; tests `FilmLeaksTest.kt`, `FilmLeaksTests.swift`.
