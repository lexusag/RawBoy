**RawBoy Video: W10 Wavelet keeps 24 fps at Open Gate 4:3 (Android, 2026-12-21)**

- Open Gate 4:3 with the W10 Wavelet codec fell to about 17 fps while recording, with "0 drop" shown: packing ran on the camera's image thread and stalled it. Packing now runs on its own thread, so the camera keeps its full rate; a frame the packer cannot take is counted as a drop.
- The Wavelet encoder is faster (no per-strip allocations, cheaper Rice coder, pack threads report to the performance-hint API so the big cores clock up): 55-61 ms → about 30 ms a 4080×3072 frame on the Pixel 9 Pro. The files are byte-identical to before.
