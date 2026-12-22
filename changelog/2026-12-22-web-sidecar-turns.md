**RawBoy Browser: photos turned in RawBoy Viewer open turned (web, 2026-12-22)**

- With Edits in sidecars on, a photo that RawBoy Viewer (or another app) turned in its sidecar (`tiff:Orientation`) opens turned in RawBoy, as in the Mac app; a turn saved by RawBoy itself wins.
- Edits that couldn't be written to a sidecar are no longer lost when another photo opens: they are kept, tried again with the next save, and the page asks before it closes.
- Code: `ProStore.ts`, `BrowserStore.ts`; Tests: `proSidecars.test.ts`.
