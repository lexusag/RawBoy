**Heavy features hidden on phones under 6 GB (Android, 2026-12-03)**

- Camera: on phones with under 6 GB of RAM the Portrait button, Save depth map, burst merge, the continuous RAW ring buffer, 4K video, motion data and stabilization are hidden and off. Settings › Experimental has *Show memory-hungry features* to bring them back (from the next start).
- Pro: Portrait retouch and Portrait blur are hidden on those phones; edits and presets that carry them are left unapplied in Pro and Auto.
- Code: `DeviceMemory`, `CameraSettings.effectiveFor`, `Controls.kt`, `PhotoSession.effectiveRetouchWeights`; Tests: `DeviceMemoryTest`; docs: `docs/low-ram.md`.
