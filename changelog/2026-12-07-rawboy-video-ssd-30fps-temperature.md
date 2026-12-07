**RawBoy Video: record to a USB-C SSD, 30 fps, temperature (Android, 2026-12-07)**

- Takes can be recorded straight to an external USB-C SSD: tap **SSD** on the capture screen and choose a folder on the drive once. Each take is a `VID_…` folder with `take.rbraw`, `take.wav` and `take.json`, as on the phone. FAT32 drives are refused (4 GB per file); format the SSD exFAT.
- Diagnostics › **Test SSD speed (1 GB)** measures the drive and says which modes keep up. The phone's USB-C port tops out around 180 MB/s, so 4K, Scope and 2K lossless (L10) fit and 4K packed (P10) and Open Gate don't; the HUD warns before such a take and shows the drive's free space.
- Clips lists the SSD's takes with Play, Copy to phone and Delete; export them on a computer with the RawBoy Video web page, or copy them to the phone first.
- **24p / 30p** chip: takes at 30 fps, with shutter angles following the rate (180° = 1/60 s at 30p).
- The HUD shows the phone's temperature (battery sensor) and thermal headroom, amber when warm and red when the phone is about to throttle; each take keeps its hottest reading, shown in Clips.
