**iOS Camera: deep shadows keep their noise below black instead of clipping it (iOS, 2026-12-19)**

- Bayer shots with a per-site BlackLevel now use the file's exact fractional black and keep noise below black (pedestal sized from the file's range, no per-model number) instead of LibRaw's integer black and clip at zero. Clipped noise lifted and tinted the darkest areas once the white balance scaled each channel; this is the fix aimed at the blue shadows in dark/Night shots. ProRAW (already linear) is unchanged. Not yet confirmed on dark test frames.
