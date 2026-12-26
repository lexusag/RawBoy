**RawBoy Camera: one Export, All Photos, and an end to culling (iOS, 2026-12-26)**

- **Export** is the same sheet in the editor, in the viewer and for several selected photos: format, size, color, quality and location, then **Save to Photos** or **Share**. **RAW + edits** is one of its formats and goes to **Files** or another app.
- The sheet shows **Exporting 2 of 4** with **Stop**. Stop acts at once and keeps what is already exported.
- **All Photos** at the top of the viewer opens the grid.
- **Select Kept** and **Delete Rejected** under the grid finish what Keep and Reject began. Deleting asks once.
- The grid has iOS's bars, and the viewer, the grid and Export have a layout of their own for the phone held sideways.
- Code: `ios/Camera/edit/ExportSheet.swift`, `PhotoExporter.swift`, `ios/Camera/gallery/GalleryView.swift`; Tests: `ios/CameraUITests/ExportTests.swift`.
