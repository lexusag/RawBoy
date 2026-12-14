**Video export denoise is opt-in (Android, web, 2026-12-14)**

- RawBoy Video's MP4 export and the web video page's fast export now start with **Denoise: Off**, which takes the same path as before denoise existed (no extra pass). Choose **Auto** or **Strong** in the export dialog (Android) or the **Denoise (export)** list (web) to switch it on; the last choice is remembered (app preferences, browser localStorage).
- Code: `ExportSettings.kt`, `VideoViewModel.kt`, `web/src/video/main.ts`; Docs: `docs/raw-video.md`; Help: `VideoHelp.kt`.
