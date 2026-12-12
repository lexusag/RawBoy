# RawBoy Camera design system (iOS)

`RawBoy PhotoCam.figcraft` is the design file, made with FigCraft (an interface design app: pages, frames,
components, variables). Open it in FigCraft. PNG exports are `00-design-system.png` and `screens/`, icons in `assets/`.
The source of truth is the code in `ios/Camera`; the file follows it.

Pages:

| Page | Content |
|---|---|
| 00 Design System | colours, type, components |
| 01 Viewfinder | photo, stock tray, video recording, manual panel |
| 02 Settings (зараз у коді) | the old one-list Settings, until page 16 is coded |
| 03 Screens | frames, licences, help, gallery, info |
| 04 Flow | flow between screens |
| 07 Notifications | message levels and placement |
| 08 UX principles | layout and interaction rules |
| 09 Manual row | manual panel states |
| 14 Help | proposal: Help sheet split into six topics |
| 15 Info panel | readout, histogram and lock pill: rules, sizes, worst case |
| 16 Settings | approved: short root list with subpages; row names and hints come from the code |
| 17 Swipes | approved: vertical swipe (EV; shutter in full manual), film swipe with the animated name |
| 18 Fixed zones | the controls keep their places whatever the frame is (photo 4:3, video 16:9) |
| 19 Idle | idle power saving: dimmed and sleeping viewfinder, the Tripod mark, two new switches |

Not committed: local backup copies of the file and `ref/` (reference screenshots from a phone).
