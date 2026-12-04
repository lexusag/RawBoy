**Edge-to-edge and large-screen fixes for Play's recommendations (Android, 2026-12-04)**

- Updated `androidx.activity` (1.10.1) and `androidx.core` (1.16.0): their `enableEdgeToEdge()` no longer calls the deprecated status/navigation bar colour APIs on Android 15+, which Play Console flagged.
- Calibrate dual-pixel distances (Camera): no longer locked to portrait (Android 16 ignores orientation locks on large screens); it keeps running when turned or resized and keeps its text and button clear of the system bars and display cutout.
