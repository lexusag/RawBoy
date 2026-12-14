**Before/after slider (web, 2026-12-14)**

- Pro now has a **Split** button (and the **Y** key) that shows the as-shot render on the left of a draggable divider and your edit on the right, as RawBoy Desktop's Before/After slider does. Drag the divider with the mouse or a finger, or move it with the arrow keys; it keeps its place from photo to photo. Press-and-hold and `\` Compare work as before.
- The as-shot side is a second canvas clipped at the divider, so dragging only moves the clip and sliders never redevelop it. It shows at the whole-photo view with no tool open and steps aside while zoomed in or cropping.
- Code: `web/src/ui/common/SplitCompare.tsx`, `web/src/ui/pro/ProApp.tsx`; Help: `web/src/ui/pro/help.ts`; Docs: `docs/rawboy.md`, `docs/features.md`; Tests: `SplitCompare.test.ts`.
