**RawBoy Camera: luma denoise follows the shot's noise on iPhones nobody has tuned (iOS, 2026-12-09)**

- An iPhone 17 shot (Bayer RAW, ISO 640, exposure lifted +2 EV) got luma denoise 40 from the ISO table at a learned scale of 7.6, while its measured luma noise asks for 14: it came out over-smoothed. The microwave grid and dark glass don't inflate the noise estimate (it is flat across brightness bands).
- On Bayer RAW lenses no tester's zip has fitted, luma now comes from the measured noise (Auto's calibration, at the develop's exposure); LUT looks keep their luma floor. Fitted lenses (iPhone 11 Pro), ProRAW and the iPhone 17 Pro Max are unchanged; the learned scale is still kept for the device report. Colour denoise is unchanged.
- Code: `NoiseSelfTuning.swift` (`followsMeasuredLuma`, `lumaDenoise`), `CameraViewModel.swift`, `NoiseSelfTuningTests`. Not built here (no Swift toolchain), not tested on a device.
