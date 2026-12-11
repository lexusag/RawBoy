**RawBoy Video: Log HEVC / AV1 takes start without skipped frames (Android, 2026-12-11)**

- The first second of a Log HEVC or Log AV1 take skipped 5-10 frames (a 0.4 s hole after the 4th frame, then single drops), while the Log pass, the frame queue and the encoder got going. The recorder now runs that warm-up first and starts the file at a key frame once frames keep pace; the sound is cut to the same moment. The file begins ~0.6 s after the tap on a Pixel 9 Pro, with no gaps (checked frame by frame on 4:3 HEVC and AV1 takes).
