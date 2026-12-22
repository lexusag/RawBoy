# RawBoy Camera design system (iOS)

`RawBoy PhotoCam.figcraft` is the design file, made with FigCraft (an interface design app: pages, frames,
components, variables). Open it in FigCraft. PNG exports are `00-design-system.png` and `screens/`, icons in `assets/`.
The source of truth is the code in `ios/Camera`; the file follows it.

Pages:

| Page | Content |
|---|---|
| 00 Design System | colours, type, components; Merge Button (2026-12-22): On, Auto, Off, capturing, saving, unsaved. White: amber in the photo modes is the shutter's (ring and seconds badge) |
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
| 21 B&W toggle | quick B&W switch: C approved and built (beside the shutter; sideways beside the film button) |
| 22 Timelapse | in code (2026-12-20): TIMELAPSE mode (Quick / Interval, RAW or JPEG XL), free-space widget (also in video), editor, export, gallery |
| 23 Tracking | subject tracking: tap to track, focus box follows; states and settings |
| 24 Photo editing | proposal (future, not in code): Edit in the gallery viewer, Look / Light / Color / Crop, RAW only |
| 25 Film effects quick | FX button beside the shutter: light leak + frame panel, dots, Effects section in Settings; landscape: centred chips film · B&W · FX (row 3 = built; A/B/C rows above = options) |
| 26 Video stabilization | video stabilization button: on / off / recording states, both orientations |
| 27 Manual panel | manual panel faded while idle |
| 31 Night photo | proposal (future, not in code): handheld night capture. Night capsule beside the film name, Off / Auto / 2 / 4 / 8 s, ring + stop while shooting, "Hold still" only on shake, tripod, done, merge failure, landscape, Settings section, Help topic |
| 32 Deeper RAW (DR) | proposal (future, not in code): DR column in the manual row (Off / +1 / +2), state under "RAW ×N", ProRAW note, Night + DR together, option B (capsule), landscape, Settings, Help topic |
| 35 QR-код | QR bar above the lens row: link / email variants, rules (in code) |

## Rule: keep the design system current

Any new or changed UI first becomes (or updates) a component on page 00 Design System; screens then use instances of it, with fills bound to the RB Tokens variables and text bound to the RB text styles. No one-off copies. Update this file's page table and the `.figcraft` in the same change as the code.

Not committed: local backup copies of the file and `ref/` (reference screenshots from a phone).

## TODO (2026-12-20, design system still to finish)

- Not yet checked against the code, frame by frame: 15 Info panel, 17 Swipes, 03 Screens, 08, 18–35, and the video part of the gallery.
- Checked against the code and fixed: 16 Settings (all five pages), 07 notices (catalogue frames), 36 Overlays (grid, loupe), gallery empty state and the Timelapse chip.
- Pages 01–27 are mostly drawn from plain shapes. Rebuild them from page 00 components, in this order: 01, 09, 15, 16, 17, 14, 03, 07, then the rest.
- Known gap: the mode switch in the code has four items (PHOTO, LONG, VIDEO, TIMELAPSE, a scrolling strip with the active one centred, yellow active text). Viewfinder frames still draw PHOTO and VIDEO only.
- Merge button (2026-12-22): export `00-design-system.png` again from FigCraft (the component was added to the file outside the app), put instances of Merge Button on page 01, and redraw the frames of pages 31, 32 and the shutter badge page that still show “RAW ×N” or a ×N badge: the button and the seconds badge replaced both.
- Page 00 must match the code: components for the LONG result card, the manual panel, full notices and the timelapse editor parts are still missing.
