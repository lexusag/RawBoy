**Auto no longer runs out of memory on large batches (Android, 2026-12-04)**

- Sending 259 photos to RawBoy Auto crashed the app: every analysed photo kept its 512 px copies, bloom sources and skin mask in memory (3-4 MB each, about 1 GB for 259) on top of the grid thumbnails. The copies now live in a cache file per photo with about 48 MB of them in memory at a time, so memory no longer grows with the batch. Batches over 100 photos also get 384 px grid thumbnails instead of 512 px.
- Code: `CopiesStore`, `AnalysisCopies` (`Analysis.withCopies`), `AutoViewModel`; Tests: `CopiesStoreTest`.
