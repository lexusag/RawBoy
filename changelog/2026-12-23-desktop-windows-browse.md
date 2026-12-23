**RawBoy Desktop for Windows: Browse is RawBoy Viewer (Windows, 2026-12-23)**

- Browse (Ctrl+3) now has the whole of RawBoy Viewer: sidebar with places and favourites, grid and list, a viewer in the window or filling the screen with details, histogram and filmstrip, stars and picks, turning, cropping, Compare, slideshow, renaming, copying and moving, collages, export and the Recycle Bin.
- RawBoy starts in Browse with the last folder, and photos opened from Explorer open there. E edits a photo in Pro; Ctrl+Shift+A or a right-click sends photos to Auto as Looks, Film or As is. As is brings only what is saved beside the photos, as on the Mac. Auto shows its grid then, also if a photo was open there.
- R shows a raw developed by RawBoy. Raws without a camera preview inside are always developed, for the grid and the viewer.
- Decoding leaves the processor to the window and to other programs first, in every mode.
- When Windows stops the graphics (a driver reset, a drawing that takes too long), photos come back by themselves in Browse, Pro, Auto and exports, and a message says why it happened. Before, raws failed with “Framebuffer incomplete: 0x8cdd” and Pro stayed white until a restart. Raws in Browse are drawn in smaller steps where graphics are slow.
- Browse's settings are in Settings (Ctrl+,), its keys in Help (F1).
- Code: `web/src/desktop/browse.tsx`, `web/src/desktop/RawPictures.ts`, `web/src/desktop/DesktopShell.tsx`.
