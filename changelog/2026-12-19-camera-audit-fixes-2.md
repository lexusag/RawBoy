**Camera audit fixes: timelapse keeps takes, clip plateau only for CFA raws (iOS, 2026-12-19)**

- A timelapse take whose file cannot be probed or whose manifest cannot be written is kept instead of deleted; a launch sweep no longer removes a package that holds a source or was just created.
- GIF export fills failed leading pictures from the first good one, boomerang works on one or two pictures, and cancelling an export before it starts removes nothing it did not make.
- The real-clip detection runs only on Bayer/CFA raws and no longer mistakes the scaled steps of 10/12-bit data for a clipped pile.
- Long exposure: no unaligned first frame after a failed reference, NaN-safe shadow desaturation, motion fallback resets the stability readout.
