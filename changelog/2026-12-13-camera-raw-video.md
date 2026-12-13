**Camera: video from RAW (Android, 2026-12-13)**

- Video mode records from the camera's RAW stream on lenses that offer it at 24 or 30 fps: each frame is developed with the look on the GPU and saved as 10-bit HEVC where the phone's encoder offers it (1080p, 4K with 4K video on, the whole 4:3 sensor with motion data). Other lenses and phones keep the ISP's video.
- A lens where RAW video fails (no frames, no white balance, the encoder won't start) switches to the ISP's video and stays there until the next update, with one note.
- While recording from RAW the viewfinder draws fewer frames (never under 12 a second) when the recorder falls behind or the phone is hot, so the file keeps every frame.
