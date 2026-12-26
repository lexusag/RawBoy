**A lighter live picture (RawBoy Camera and RawBoy Video, Android, 2026-12-26)**

- The viewfinder and developed video leave out the effects your look doesn't use, instead of carrying all of them for every pixel. The picture is the same. On a Pixel 9 Pro the graphics chip does 43% (LUT looks), 51% (no look) and 66% (film looks) less work to develop the viewfinder, and 58% less for RAW video with a film look.
- The first start after an update no longer waits 4 to 5 seconds for the effects to be prepared: with a film look it takes under half a second.
- The first time you pick a look with new effects, the last look stays on the screen for a moment while the new one is prepared.
- Code: `gl/LiveShader.kt`, `gl/ViewfinderRenderer.kt`, `gl/RawVideoFrameRenderer.kt`; Tests: `LiveShaderTest`.
