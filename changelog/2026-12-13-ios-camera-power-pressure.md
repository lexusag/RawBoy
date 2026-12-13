**Camera: battery power pressure is not called heat (iOS, 2026-12-13)**

- Critical camera pressure caused by peak battery power alone no longer shows "The phone is very hot" or pauses
  developing.
- To heat the phone less, the photo camera and viewfinder run at 24 frames a second, the viewfinder is drawn at 75%
  of the screen's pixels without colour denoise (its preview is a little softer; photos are unchanged).
- Right after opening, the viewfinder no longer stays too bright for a second or two.
- A camera that an overheated phone stops, or will not start, now says so instead of showing an error, and starts
  again by itself once the phone cools.
- The camera's log now records each change of the heat level and what caused it.
