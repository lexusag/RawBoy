**RawBoy Video (web): export range and optional stabilisation (Web, 2026-12-09)**

- **From** / **To** sliders and **Start here** / **End here** buttons choose the part of a clip or RAW take to export, for the fast and the real-time export (sound is cut to match). The sliders show the frame at that end.
- **Stabilise** (off by default, fast export only) steadies hand shake without gyro data: a first pass measures the picture's own motion, the path is smoothed over 0.5 s and each frame is shifted back onto it, behind a 1.1 zoom (about 9 % of the frame is cropped). It corrects translation only, not rolling shutter or tilt, and adds roughly 30 % to the export time.
- Code: `web/src/video/range.ts`, `stab.ts`, `exportWorker.ts`, `rawExportWorker.ts`, `render.ts` (`uStab`), `main.ts`; tests `range.test.ts`, `stab.test.ts`.
