**Exposure works in Camera's RAW video again; the gimbal connects again (Camera, Video: Android, 2026-12-26)**

- RawBoy Camera, video mode: a brighter **Exposure** changes the picture in any light, on the screen and in the file, looks and Flat alike. It was left to the camera, which in low light answers with little or nothing, and the develop took back the rest. A darker Exposure is still the camera's, which keeps more of the highlights. The Osmo Mobile's slider moves the same Exposure.
- Osmo Mobile gimbal (Camera and Video): it is found again after Bluetooth was off or restarted. The apps called it at its remembered address, but the phone no longer knew of which kind that address is (random, not public), so the gimbal never answered and nothing searched for it. Now they listen for it first.
- Its buttons work as soon as it is connected again; until now they waited for the gimbal to say which model it is.
- RawBoy Video: the viewfinder no longer shows the picture lying down with its side smeared into stripes after some starts of the app. The develop settings made before the camera's first frame, for a guessed size, could finish last and stay.
- An old graphics error can no longer stop the subject tracker, which the gimbal turns after, without a word: it is written to the log.
- Code: `capture/VideoPolicy.kt` (`VideoExposure`), `CameraViewModel.videoDigitalEv`, `RawVideoTake.Request.flatGainEv`, engine `gimbal/GimbalLink.kt`, `gimbal/Gimbal.kt`, `gl/ViewfinderRenderer.kt`, app-video `NewestWins.kt`; Tests: `VideoPolicyTest`, `NewestWinsTest`.
