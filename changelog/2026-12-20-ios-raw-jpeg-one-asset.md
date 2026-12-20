**Camera: RAW + JPEG saved as one Photos asset, so the look survives editing in Photos (iOS, 2026-12-20)**

- With Keep raw and Also save JPEG on, the JPEG and the DNG now go into Photos as one asset (the JPEG as the picture, the DNG as its RAW alternate), as the system camera saves RAW+JPEG. Before, they were two assets, and a DNG opened in Photos' Edit came back with Apple's own flat RAW render after Cancel; now Photos keeps showing the JPEG with the film look, and Edit › Use RAW as Original still reaches the DNG. The asset is in both the `RawBoy Camera` and `RawBoy Camera RAW` albums.
- If Photos refuses a pair, the two files are saved as separate assets as before. Retry puts a kept JPEG and DNG of one shot back in as a pair.
- The in-app gallery shows such an asset as one `RAW+JPG` entry; Share RAW hands out the DNG, and Info shows both sizes.
- RAW-only and JPEG-only saves are unchanged. Not yet checked on an iPhone.
