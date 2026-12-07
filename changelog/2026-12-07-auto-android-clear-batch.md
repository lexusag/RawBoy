**Auto: Clear batch button, crash after emptying the batch fixed (Android, 2026-12-07)**

- A "Clear batch" button in the grid's top bar takes every photo out of the batch after asking, as on RawBoy Desktop (the files and exported photos stay).
- Fixed a crash after removing photos from the batch: a detail preview still being prepared for a photo whose analysis copies had just been deleted from disk now shows nothing instead of crashing.
- Code: `AutoViewModel.clearBatch`/`cachedShaderParams`, `GridScreen.kt`; Tests: `CopiesStoreTest`.
