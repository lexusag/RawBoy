**Selfies saved as the true image (Android Camera, 2026-12-07)**

- Selfies were saved mirrored, so a sign or text in the frame read backwards in the JPEG and in apps that show the DNG. They are now saved as the true image; Settings › Mirror selfies brings back the mirrored look of the viewfinder. The viewfinder is unchanged.
- Code: `CameraController.exifOrientationOf`, `CameraSettings.mirrorSelfie`; Tests: `ExifOrientationTest`.

