**Double exposure RAW stack (Android Camera, 2026-12-21)**

- Double exposure now uses burst merge (RAW stack, including the ZSL ring buffer when active, without highlight bracketing) for both exposures according to the Burst setting, instead of forcing single frames.
- Keeps the shutter's burst badge and progress ring active in double exposure mode, combines both exposures' effective frame counts for noise scaling, and paces `ShotSaver` during the first exposure's merge.
- Code: `CameraController.kt`, `DoubleExposure.kt`, `CameraViewModel.kt`, `CameraScreen.kt`, `Help.kt`, `StringsUk.kt`; Tests: `DoubleExposureTest.kt`, `StringsTest.kt`.
