**Auto: crash on emptying the batch fixed (Android, 2026-12-07)**

- Clear batch, and selecting all photos and removing them, no longer crash the app.
- Code: `GridScreen.kt` (the grid's rows and the list they index are one snapshot); Tests: by hand on a Pixel 9 Pro.
