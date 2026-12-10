**RawBoy Montage prototype (web, 2026-12-10)**

- New page `montage.html`: add photos (raws use their embedded JPEG) and clips, choose a song, and get a montage cut on its beats with Ken Burns moves, cuts, crossfades, pushes and dips, an optional title and a RawBoy look or film stock; exports MP4 (H.264 or HEVC) with the music. 16:9, 9:16, 1:1 or 4:5; 720p to 4K. Not linked from the app yet ([docs/montage.md](../docs/montage.md)).
- Code: `web/src/montage/` (`beats.ts`, `plan.ts`, `motion.ts`, `compose.ts`, `media.ts`, `timing.ts`, `exportWorker.ts`, `main.ts`), `web/montage.html`, `web/vite.config.ts`; Tests: `web/src/montage/__tests__/beats.test.ts`, `plan.test.ts`.
