**RawBoy Video: clips open in about a second and no longer stay black (Android, 2026-12-11)**

- RAW takes went black from the third one opened: each closed player kept one of the player's two frame buffers. They are handed back now (the Capture viewfinder lost one the same way on every trip to Clips).
- Opening a clip waited ~2.5-3 s for the develop shader to compile every time: RawBoy Video now keeps compiled shaders on disk like the other apps, so a take shows within ~1 s on a Pixel 9 Pro.
- A video the phone can't decode (Log AV1 at Open Gate, 3072×4080, beyond the Pixel 9 Pro's AV1 decoders) showed a green frame forever; Clips now says the phone has no decoder for it.
