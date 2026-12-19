# RawBoy Camera design system (iOS)

`RawBoy PhotoCam.figcraft` is the design file, made with FigCraft (an interface design app: pages, frames,
components, variables). Open it in FigCraft. PNG exports are `00-design-system.png` and `screens/`, icons in `assets/`.
The source of truth is the code in `ios/Camera`; the file follows it.

Pages:

| Page | Content |
|---|---|
| 00 Design System | colours, type, components |
| 01 Viewfinder | photo, film list, video recording, manual controls |
| 03 Screens | frames, licences, about, gallery, info |
| 04 Flow | flow between screens |
| 07 Notifications | message levels and placement |
| 08 UX principles | layout and interaction rules |
| 09 Manual row | manual controls: the dial, its values, auto and locks |
| 14 Help | Help split into six topics, the texts as in the app (Ukrainian and English) |
| 15 Info panel | readout, histogram and lock chip: rules, sizes, worst case |
| 16 Settings | approved: short root list with subpages; row names and hints come from the code |
| 17 Swipes | approved: vertical swipe (EV; shutter in full manual), film swipe with the animated name |
| 18 Fixed zones | the controls keep their places whatever the frame is (photo 4:3, video 16:9) |
| 19 Idle | idle power saving: the Tripod mark, dimmed and sleeping viewfinder (its switches are on page 16) |
| 20 Landscape & video | landscape: picture at full height, two narrow columns; portrait video: 9:16 under the controls |
| 21 B&W toggle | quick B&W switch: C approved and built (beside the shutter; sideways beside the film button); A, B rejected |
| 22 Timelapse | decided 2026-12-19 for code: v1 = quick TIMELAPSE mode (4th mode, scrolling strip), free-space widget (also in video), editor (speed, trim, loop, crop, GIF), export, gallery chip with package tiles (one `.rbtl` package = one item; RAW frames later, never in Photos) |
| 23 Tracking | subject tracking: tap to track, focus box follows; states and settings |
| 24 Photo editing | proposal (future, not in code): Edit in the gallery viewer, Look / Light / Color / Crop, RAW only |
| 25 Film effects quick | FX button beside the shutter: light leak + frame panel, dots, Effects section in Settings; landscape: centred chips film · B&W · FX (row 3 = built; A/B/C rows above = options) |
| 26 Video stabilization | video stabilization button: on / off / recording states, both orientations |
| 27 Manual panel | manual panel faded while idle |

Not committed: local backup copies of the file and `ref/` (reference screenshots from a phone).
