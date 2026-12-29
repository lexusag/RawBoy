**Compress RAW with JPEG XL, simpler Saving settings (RawBoy Camera, iOS, 2026-12-29)**

- **Settings › Saving › RAW › Compress (JPEG XL)** (off by default) saves a photo's DNG smaller, with a slight loss (in one test shot of each: ProRAW 20.5 → 5.7 MB, Bayer RAW 10.4 → 6.9 MB). It works with Bayer RAW and 12 MP ProRAW; some apps can't open such files. It covers single shots, Burst merge and Night, long and double exposures and RAW alone with the preview off; timelapse and 48 MP ProRAW are saved as before.
- The top bar reads **RAW JXL** when the next photo will be compressed. Touch and hold it for **RAW** / **RAW · JXL**.
- **Saving settings are simpler:** what to keep (**Photo** / **RAW** / **Photo + RAW**), a **RAW** page, and the photo's format. **Burst merge**, **Range (DR)** and **Night hint** moved to **Settings › Photo**.
- Compressed DNGs reopen in the editor with the same colours and highlights.
- Code: `ios/Camera/ui/SettingsSheet.swift`, `ios/Camera/ui/CameraScreen.swift`, `CameraViewModel.swift`, `CameraSettings.swift`, `capture/PhotoSaver.swift`, `engine/src/main/cpp/{dng_transcode,decoder_dng}.cpp`, `dng_camera_negative.h`; Tests: `DngRewriteTests`, `StringsTests`, `tools/dng_decode_test`.
