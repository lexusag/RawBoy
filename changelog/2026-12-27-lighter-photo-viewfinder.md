**A lighter photo viewfinder for looks that aren't film (RawBoy Camera and RawBoy Video, Android, 2026-12-27)**

- The graphics chip does 74% less work to develop the photo viewfinder with a colour look and 61% less with no look (Pixel 9 Pro). The picture looks the same, and saved photos are developed as before. Film looks were already this light.
- Viewfinder from RAW stays at 30 frames a second. It started at 16 to 17 before, until the app gave up its colour denoise.
- RAW video with a look that has bloom takes about half the time to develop each frame.
- Fixed: RAW video with a look that has bloom had a faint, stretched copy of the picture laid over it.
- Code: `gl/BloomPrepass.kt`, `gl/GrainField.kt`, `gl/ViewfinderRenderer.kt`, `gl/RawVideoFrameRenderer.kt`; Tests: `BloomPrepassTest`, `LiveShaderTest`, `ViewfinderQualityTest`, `CameraSettingsTest`.
