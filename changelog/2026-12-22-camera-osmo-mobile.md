**Osmo Mobile 7 gimbal: buttons and subject tracking (RawBoy Camera, Android, 2026-12-22)**

- Settings › Viewfinder › **Osmo Mobile gimbal** (off by default) connects a DJI Osmo Mobile 7 over Bluetooth, without DJI Mimo. Its red button takes photos and starts or stops recordings, the zoom slider steps the zoom with a push and changes the exposure gradually while held (or only one of them: **Gimbal's zoom slider**), the switch button changes to the selfie camera (three presses: photo or video).
- Press the trigger to track the largest face, or what is in the middle; the gimbal turns to keep the subject where it was in the picture, also for a subject tracked with a double-tap. The gimbal's stick moves the subject in the picture.
- The first time it tracks, the gimbal wiggles for a second to learn which way it turns. A face is followed as a whole.
- Asks for the Nearby devices permission (location on Android 11 and older) when switched on.
- Code: `camera/gimbal/`, `CameraViewModel`; Tests: `DumlTest`, `OsmoHandleTest`, `GimbalFollowTest`, `ExposureGlideTest`.
