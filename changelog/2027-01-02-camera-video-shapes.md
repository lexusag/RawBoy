**Video shapes in RawBoy Camera (Android, 2027-01-02)**

- Video can be recorded in 16:9, 4:3, 1:1, 4:5, 3:2, 2.39:1 or 65:24, from FRAME in the manual controls or Settings › Video. Enhanced stabilization still records 16:9.
- In video from RAW, a tap to focus now lands where it was made on the cropped viewfinder.
- Code: `CameraSettings.videoAspect`, `RawVideoFormat.shapeSize`, `VideoCaptureEngines.crop`, `CameraController.rawViewCrop`; Tests: `RawVideoFormatTest`, `VideoCaptureEngineTest`.
