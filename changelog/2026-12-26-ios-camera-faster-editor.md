**RawBoy Camera: a quicker photo editor (iOS, 2026-12-26)**

- **Share** and **Save to Photos** open and develop the photo once, not twice.
- Closing the editor or pressing **Stop** ends the work still going on instead of letting it finish.
- Painted masks are saved in the background: the screen no longer waits for them.
- **Noise** follows the finger with less work per frame and about 120 MB less memory; the exact picture comes when the finger rests.
- **Exposure** stays quick with **Clarity** or **Local contrast** on.
- Code: `ios/Engine/app/rawboy/metal/StagedDevelop.swift`, `WaveletDenoise.swift`, `ios/Camera/edit/PhotoEditStore.swift`, `PhotoExporter.swift`; Tests: `StagedDevelopTests`, `PhotoEditStoreTests`, `ExportSampleTests`.
