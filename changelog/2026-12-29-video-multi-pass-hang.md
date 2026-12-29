**Video mode: exports that stopped near the end (Desktop, 2026-12-29)**

- Multi-pass exports, which **For sites** always uses, could stop for good, seen at the end of the second pass. The later passes now read the timeline in a different way that leaves out the step it stopped in.
- An export that gets no frame for a minute is started again by itself, once. If that stands still too, it fails with a message and the next one in the queue runs.
- **Cancel** also works on an export that is stuck.
