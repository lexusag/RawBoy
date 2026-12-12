**Camera: a dial for the manual controls (iOS, 2026-12-12)**

- ISO, shutter, white balance and EV are set on a full-width dial at the bottom of the picture: the pointer stays at the middle with the value in a bubble on it, and the ticks move under it, fading towards both ends.
- A row of usual values under the dial (a tap jumps to one), with the lock and AUTO at its right. The selected value is yellow, other values set by hand are white.
- The swipe's ruler works the same way: its yellow mark stays at the middle and the ticks follow the finger, so higher values are now below.
- Code: `ios/Camera/ui/ManualPanel.swift`, `ui/SwipeRuler.swift`, `ui/CameraScreen.swift`, `capture/DialMath.swift`; Tests: `DialMathTests`.
