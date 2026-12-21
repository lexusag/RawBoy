**Shutter capture-time badge and 1/4/8-frame auto light tiers (Camera Android, 2026-12-21)**

- **Seconds badge on the shutter**: replaced the `×4` / `×8` frame-count badge with the real capture duration in seconds calculated from frame count and shutter speed (`CaptureDuration`), shown in a white pill for 1 frame and an amber pill (with the amber shutter ring) for 4 or 8 frames, counting down while a burst is captured.
- **Auto 4- vs 8-frame light estimation**: `BurstMode.AUTO` now estimates three light tiers (`LowLight.Level`) with hysteresis — 1 frame in good light, 4 frames in moderate low light (`ISO × exposure × boost ≥ 6`, exit `< 4`), and 8 frames (capped by `Burst frames`) in deep low light (`≥ 24`, exit `< 16`) — to be fine-tuned on real scenes.
