/**
 * What the engine must know about running in the Windows app (Tauri on WebView2), also from workers, which have no
 * `platform()`. A website is never served from this host.
 */
export const inWindowsApp = () => typeof self !== 'undefined' && self.location?.hostname === 'tauri.localhost';

/**
 * Whether the app has the file at [url]. The Windows app answers a missing file with its start page, status 200 and
 * often the missing file's own content type; what gives the page away is the CSP header, which Tauri puts on pages only.
 */
export async function assetExists(url: string): Promise<boolean> {
  const head = await fetch(url, { method: 'HEAD' });
  return head.ok && !(inWindowsApp() && head.headers.has('content-security-policy'));
}

/**
 * Threads for ONNX Runtime in a worker. One in the Windows app: more are workers of that worker, and starting them never
 * ends in WebView2 (windows/probe/RESULTS.md).
 */
export const onnxThreads = () => (inWindowsApp() ? 1 : Math.max(1, Math.min(4, (navigator.hardwareConcurrency || 2) - 1)));
