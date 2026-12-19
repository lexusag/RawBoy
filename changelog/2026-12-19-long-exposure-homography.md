**Sharper still parts in handheld Water and Night trails (iOS Camera, 2026-12-19)**

- Each frame is now lined up with the first by a sub-pixel homography (shift, turn, zoom, shear and perspective), fitted on the GPU from the whole-pixel result and resampled with a Catmull-Rom filter, so the crane and other still parts keep their edges while the water blurs. The fit ignores what moves and never ends worse than the old whole-pixel shift.
