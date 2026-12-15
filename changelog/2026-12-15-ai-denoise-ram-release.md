**AI denoise frees memory when idle (Desktop, Web, 2026-12-15)**

- The 100% view's AI denoise result is dropped when AI denoise is turned off, when you leave 100% zoom, and when the photo closes.
- The Core ML model (Desktop) and the ONNX session and worker (Web) are released after 30 s without a denoise run and reloaded on the next one.
