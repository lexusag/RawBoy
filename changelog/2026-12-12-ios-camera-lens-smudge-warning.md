**Smudged lens warning (iOS Camera, 2026-12-12)**

- Camera (iOS 26 and later): when the phone thinks the lens is smudged, an orange notice at the top of the viewfinder
  says "The lens looks smudged: wipe it", and goes by itself once the lens is clean. It shows after two smudged
  readings in a row (about 30 s), stays at most a minute, and the same lens gets no new one for five minutes unless it
  was wiped in between.
- The check is off in video mode and while the phone is at serious heat or hotter, so it costs no battery then.
- New setting Smudged lens warning (Settings › Viewfinder, on by default; hidden before iOS 26).
- Code: `Camera/capture/LensSmudgePolicy.swift`, `CameraController.setLensSmudgeDetection`, `CameraViewModel`; Tests: `LensSmudgePolicyTests`.
