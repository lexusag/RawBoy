**DR shows more in the photo (iOS Camera, 2026-12-19)**

- The DR curve pulls highlights down twice as much per EV (−20, was −10), so the extra headroom shows as softer highlights in the JPEG.
- Local tone is on by default for DR shots, and now also opens a dark scene with a small very bright spot (a lamp or chandelier), where the wide-range gate never fired.

- Auto DR and local tone now count a small bright spot by absolute area (about 26 px of the 512 px copy, measured 0.015% for a chandelier in a dark room), so a lamp is no longer missed; DR Auto keeps working in low light when the spot is there.
- DR Auto no longer jumps: it steps down only after the scene has stopped asking for the level for about 3 s, a lamp's pixel count is held with more slack, and the low-light flag cannot drop it on one frame. In dim light a clearly bright area (0.5%) keeps +1 too.
