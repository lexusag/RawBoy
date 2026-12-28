**Video frame jobs run one at a time (RawBoy Desktop, 2026-12-28)**

- Drawing, blending and patching frames now run one after another instead of all at once. The running job says how many more wait behind it.
- Clips that need the very same frames get them made once.
- A job that wouldn't fit on the disk it writes to, with 2 GB to spare, isn't started. You're told what it needs and what is free.
- **Settings › Video › Scratch folder** sends frame copies, patches, cleaned voices and proxies to a folder of your choice. Converted RAW takes stay beside the take.
