**Video: finds dropped frames and patches them (RawBoy Desktop, Mac, 2026-12-25)**

- A clip's panel has a new section, Dropped frames: how many frames the camera left out, at how many places, and arrows to go from one to the next.
- **Patch dropped frames** also finds places where the last frame was only repeated, and puts new frames in all of them: drawn from the frames on both sides on macOS 15.4 or later with Apple silicon, mixed from them otherwise. **In All Clips** does it for every clip.
- All other frames still come from the recording. Gaps longer than 0.3 s stay as they are, and nothing is made up across a cut.
- Works together with slow motion, speed ramps and the steady picture; exports wait for the new frames.
