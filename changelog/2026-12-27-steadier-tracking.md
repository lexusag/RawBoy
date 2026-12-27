**Steadier tracking (RawBoy Camera and RawBoy Video, Android, 2026-12-27)**

- The tracking ring stays on the head. It used to jump to the chest and back when a single look at the picture found the head in the wrong place, and a gimbal tilted after each jump. Now a second look has to agree, and a face the camera sees is never left.
- Osmo Mobile gimbal: when a subject is out of its reach, it tries again slowly and less and less often, instead of pushing on hard every 4 seconds.
- Code: `track/SubjectTracker.kt`, `track/SubjectFinder.kt`, `gimbal/GimbalFollow.kt`; Tests: `SubjectTrackerTest`, `GimbalFollowTest`.
