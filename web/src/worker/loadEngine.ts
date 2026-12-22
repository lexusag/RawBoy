/** The Windows app serves its pages from this host (Tauri); a website never has it. */
const inWindowsApp = () => self.location.hostname === 'tauri.localhost';

/** How long the Windows app's engine may take to start; its files are on the disk, so nothing is downloaded. */
const START_MS = 20_000;

/**
 * Starts the WASM engine whose script is at [url], from a worker.
 *
 * The engine starts its threads as workers of this worker. In the Windows app they never came up and opening a raw
 * waited forever, probably because WebView2 doesn't hand a nested worker's requests to the app, which serves the files.
 * So there the threads start from a copy of the script already in memory, and a start that takes too long is an error.
 */
export async function loadEngine(url: string) {
  const { default: create } = await import(/* @vite-ignore */ url);
  if (!inWindowsApp()) return create();
  const script = await (await fetch(url)).blob();
  const errors: string[] = [];
  const onError = (e: ErrorEvent) => void errors.push(e.message);
  self.addEventListener('error', onError);
  let timer = 0;
  const tooLong = new Promise<never>((_, reject) => {
    timer = self.setTimeout(() => reject(new Error(`The raw decoder didn’t start (${errors.join('; ') || 'its threads gave no answer'})`)), START_MS);
  });
  try {
    return await Promise.race([create({ mainScriptUrlOrBlob: new Blob([script], { type: 'text/javascript' }) }), tooLong]);
  } finally {
    clearTimeout(timer);
    self.removeEventListener('error', onError);
  }
}
