**Video mode: exports that stood still (Desktop, 2026-12-29)**

- Now and then macOS stops handing out frames in the middle or at the end of an export, which then never finished. It was seen in exports with several passes, as **For sites** makes them. After 10 seconds without a frame the export now carries on by itself from the frame it had reached.
- **Cancel** also works on an export that is stuck, and one that can't be got going again fails with a message, so that the next in the queue runs.
- Frames at 23.976, 29.97 and 59.94 fps are written at their exact times; some were up to 1/600 s off.
