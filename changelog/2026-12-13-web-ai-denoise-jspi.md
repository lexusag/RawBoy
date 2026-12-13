**AI denoise on the web: Chrome and Edge (Web, 2026-12-13)**

- AI denoise now uses ONNX Runtime's JSPI build, whose 18 MB WASM fits Cloudflare Pages' 25 MiB file limit (the WebGPU build's was 27 MB and stopped the site from deploying). The slider shows in Chrome and Edge 137+ with WebGPU; in other browsers a photo with AI denoise exports without it.
