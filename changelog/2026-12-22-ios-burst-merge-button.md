**Burst merge button, seconds badge and light tiers (Camera iOS, 2026-12-22)**

- **Burst merge button** in the top row beside the flash: a tap steps On → Auto → Off. Amber when the next photo merges frames, grey when it won't, a small A on Auto, struck through when Off. **RAW ×N** is gone from the RAW button.
- The button's place shows the frame count while a burst is taken (3/8), then just a loader while it merges and saves, instead of "Saving 2…". Nothing in the top row moves any more.
- A tap says how many frames the next photo merges, or **why it merges none** (enough light, flash, no Bayer RAW on the lens). With **Night** on, Night decides: the icon has no A or strike and the note says so.
- **Seconds on the shutter**: a merged shot's badge shows how long its frames take together and counts down while they are taken, as on Android (it was ×8, then 3/8). A single photo has no badge.
- **Auto picks 1, 4 or 8 frames by the light** (it was one or Burst frames), with Android's thresholds; not tuned on an iPhone yet.
- Code: `ios/Camera/ui/CameraScreen.swift`, `CameraViewModel.swift`, `capture/BurstCapturePlan.swift`, `capture/CaptureDuration.swift`, `capture/StackProgress.swift`; Tests: `BurstCapturePlanTests`, `StackProgressTests`.
