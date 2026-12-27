**Film stock tone mapper chip (Android, iOS, Desktop, web, Windows, 2026-12-27)**

- Renamed Pro's Film tone mapper chip/segment to **Film stock** so it stands apart from **Filmic**; updated Pro's help sheets and `docs/rawboy.md` to match.
- iOS Pro uses `FittedSegments` (proportional `UISegmentedControl`) for the tone mapper row so the longer label fits narrow portrait and landscape panels without widening the panel.
- Code: `app-pro/src/main/java/app/rawboy/ui/Controls.kt`, `ios/Pro/ui/Controls.swift`, `ios/Engine/app/rawboy/view/FittedSegments.swift`, `web/src/ui/pro/Controls.tsx`, `ios/Pro/ui/Help.swift`, `web/src/ui/pro/help.ts`, `docs/rawboy.md`.
