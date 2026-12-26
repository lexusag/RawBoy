**Exposure works in Camera's RAW video again; the gimbal reconnects more surely (Camera, Video: Android, 2026-12-26)**

- RawBoy Camera, video mode: a brighter **Exposure** changes the picture in any light, on the screen and in the file, looks and Flat alike. It was left to the camera, which in low light answers with little or nothing, and the develop took back the rest. A darker Exposure is still the camera's, which keeps more of the highlights. The Osmo Mobile's slider moves the same Exposure.
- Osmo Mobile gimbal (Camera and Video): its buttons work as soon as it is connected again; until now they waited for the gimbal to say which model it is.
- An old graphics error can no longer stop the subject tracker, which the gimbal turns after, without a word: it is written to the log.
- Code: `capture/VideoPolicy.kt` (`VideoExposure`), `CameraViewModel.videoDigitalEv`, `RawVideoTake.Request.flatGainEv`, engine `gimbal/Gimbal.kt`, `gl/ViewfinderRenderer.kt`; Tests: `VideoPolicyTest`.
