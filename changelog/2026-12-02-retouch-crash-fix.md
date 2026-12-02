**Portrait retouch crash fix and crash reports (Android, 2026-12-02)**

- Moving any Portrait retouch slider no longer closes RawBoy: on a close portrait the face analysis needed over 512 MB and ran Android out of memory. It now works on at most 0.7 MP of skin (a big face is analysed at half or a third of the preview's scale), the retouch map is kept as half floats, and RawBoy and RawBoy Auto may use Android's large heap.
- Slider moves compose the retouch off the main thread, one at a time, so dragging stays smooth.
- A Portrait retouch or healing failure now shows a message instead of closing the app.
- Status line under the Portrait retouch sliders: Finding skin, Analysing portrait, applied, no face found, or failed.
- Crash reports without a cable: after a crash, RawBoy and RawBoy Auto offer to share a text report on the next start (phone model, app version, the error and the last steps, plus Android's own record of native crashes and out-of-memory kills). It can also be shared later from the "?" help sheet (Share crash report).
