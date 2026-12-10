**RawBoy Montage smart edit (web, 2026-12-10)**

- Montage's new **Edit › Smart** picks the shots, their order, length, transitions and moves. A vision model on your computer (Ollama) describes each shot; only those words go to Claude (your own API key, about $0.05-0.15 a montage, estimate on the button), or local rules edit without a key. Pictures never leave the computer. **Beat only** stays as before ([docs/montage.md](../docs/montage.md)).
- Code: `web/src/montage/smart/` (`notes.ts`, `analyse.ts`, `edit.ts`, `claude.ts`), planner overrides in `plan.ts`, `kenBurnsOn` in `motion.ts`, `notePicture` in `media.ts`; dependency `@anthropic-ai/sdk` (loaded only when used). Tests: `web/src/montage/__tests__/smart.test.ts`.
