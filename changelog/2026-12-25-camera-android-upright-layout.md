**RawBoy Camera: the iPhone's upright layout and colours (Android, 2026-12-25)**

- Held upright, the buttons stand where they do on the iPhone. Top bar: flash and burst merge at the left, shutter speed · ISO · kelvin in the middle (Exposure on a second line when it isn't 0), RAW and Settings at the right. Around the shutter: a film button that opens the stock tray, B&W, FX (EV in video) and the manual controls. Under it: the last photo, PHOTO / LONG / VIDEO and the selfie switch.
- One meaning per colour: white is the chosen one, a grey capsule is the mode the camera is in, amber is merging and progress, yellow is a value you hold or the open manual controls. Chips in the stock tray, LONG and FX are smaller, with 48 dp to the finger.
- The film's name stands alone under the picture, with the frame's name after it while a frame is on. The histogram is narrower (80 dp).
- Moved: Photo shape and the experimental self-timer are in the FX panel (Easy mode keeps Photo shape beside RAW); Portrait blur and Help are in Settings only.
- Held sideways the layout stays as it was, in the new colours.
- Code: `ui/CameraTokens.kt` (new), `ui/CameraScreen.kt`, `ui/ManualPanel.kt`, `ui/Help.kt`, `i18n/StringsUk.kt`; Tests: `PortraitGeometryTest`, `StringsTest`.
