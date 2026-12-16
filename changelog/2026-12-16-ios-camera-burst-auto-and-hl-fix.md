**RawBoy Camera: Auto/On/Off burst merge with ProRAW or Bayer base & highlight bracket fix (iOS, 2026-12-16)**

- **Burst merge modes (Settings › Saving › RAW):** Replaced the Bayer-only toggle with **Off / Auto / On** (off by default) available alongside either **ProRAW** or **Bayer RAW** as the base format. **Auto** automatically switches to Bayer RAW burst merge in low light (`ISO × exposure ≥ 6`, exiting below `4`, matching Android) and uses the selected base RAW format in good light; **On** always merges Bayer RAW frames (flash off, 12 MP).
- **Highlight bracket fix:** Fixed periodic 16-px purple/dark dots along high-contrast dark-to-clipped edges and grey-blue desaturation dips on warm highlight transitions in `burst_merge.cpp` (shared with Android).
