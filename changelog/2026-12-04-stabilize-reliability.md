**Stabilized video always finishes or says why (Android Camera, 2026-12-04)**

- The stabilized copy is rendered under a foreground service, so leaving the camera no longer lets Android freeze or kill the render and silently drop the copy.
- The outcome (saved, or why not) is also left as a notification, and a quick "can't be stabilized" message is no longer overwritten by "stabilizing a copy…".
- Gallery: a **Stabilize** button on a video that still has its motion file renders the copy again.
