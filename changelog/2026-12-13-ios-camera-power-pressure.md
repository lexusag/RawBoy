**Camera: battery power pressure is not called heat (iOS, 2026-12-13)**

- Critical camera pressure caused by peak battery power alone no longer shows "The phone is very hot" or pauses
  developing: the viewfinder just draws at 24 fps.
- At serious or critical pressure the photo camera itself now delivers 24 frames a second, not only the screen, as
  Apple advises. Video keeps its chosen frame rate.
- The camera's log now records each change of the heat level and what caused it.
