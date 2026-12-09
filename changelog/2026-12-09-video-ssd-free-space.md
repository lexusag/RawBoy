**RawBoy Video: free space on the SSD when the drive doesn't report it (Android, 2026-12-09)**

- The capture screen showed `00:00 free` with an SSD chosen: some USB drives leave the storage provider's available-bytes column empty, which counted as no space. `SsdStore.status` now asks the drive's file system (`fstatvfs` on a file of the drive, or a small temporary one it deletes at once) when the provider gives nothing.
- Code: `SsdStore.kt`. Untested on a device.
