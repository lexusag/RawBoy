**Camera: picking a film animates like a swipe; a full-height ruler (iOS, 2026-12-12)**

- Choosing a film or look in the list now slides its name the way it lies in the list and shows its note, as a swipe does.
- Fixed: the first change after launch printed both names over each other instead of sliding.
- The swipe's ruler has no backing and fills the viewfinder from under the histogram down: the whole range stays in place and the yellow mark follows the finger.
- Code: `ios/Camera/ui/CameraScreen.swift`, `ui/SwipeRuler.swift`, `capture/CameraOrientation.swift`, `ios/Engine/app/rawboy/auto/looks/Look.swift`; Tests: `StockSelectionTests`.
