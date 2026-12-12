**RawBoy Camera: the viewfinder reads each frame's own ISO and shutter (iOS, 2026-12-12)**

- The live develop analysed a copy of a frame a few frames old against the ISO and shutter the camera had already moved on to. It now uses the values the camera reported for that very frame, so an ISO or shutter change (by hand or by the auto exposure) no longer reads the new values against the old frame's light, and the sunny-sky lift and the exposure of a shot by Exposure follow the right frame.
