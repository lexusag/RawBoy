**Osmo Mobile 7 gimbal in RawBoy Video (RawBoy Video, Android, 2026-12-23)**

- Format tray › **Gimbal** › Osmo Mobile (off by default, remembered) connects a DJI Osmo Mobile 7 over Bluetooth, without DJI Mimo. Its red button starts and stops recording, the zoom slider changes the exposure (a push by a third of a stop, held gradually; the ISO when the shutter is set by hand), the switch button goes to the next lens between takes.
- Press the trigger to track what is in the middle, or double-tap the subject while the gimbal is connected: focus and exposure stay on it and the gimbal turns to keep it where it was in the picture. **TRACKING ✕**, a tap on the picture or the trigger stops it. The gimbal's stick moves the subject in the picture.
- A tap focuses and meters where the picture was tapped in cropped formats too: it was taken as a place on the whole sensor, so it was off towards the edges with 16:9, 3K, 2K and Scope.
- Asks for the Nearby devices permission (location on Android 11 and older) when switched on.
- Code: engine `gimbal/` (moved from RawBoy Camera), `capture/SubjectFollower`, `VideoViewModel`; Tests: `SubjectFollowerTest`, `ExposureGlideTest`, `VideoUiHelpersTest`.
