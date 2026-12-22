import { getCurrentWebview } from '@tauri-apps/api/webview';

/** Settings › Interface size: the Mac app's choices. */
export const INTERFACE_SIZES = [0.85, 1, 1.15, 1.3, 1.5];
const KEY = 'rawboy.desktop.interfaceSize';

/** The size chosen, or 1. */
export function interfaceSize(): number {
  const saved = Number(localStorage.getItem(KEY));
  return INTERFACE_SIZES.includes(saved) ? saved : 1;
}

/**
 * Shows the page at [size] from now on, by WebView2's own zoom: text and buttons are laid out larger, and a photo's canvas keeps
 * a pixel for each of the screen's, so it stays sharp.
 */
export async function setInterfaceSize(size: number): Promise<void> {
  localStorage.setItem(KEY, String(size));
  await getCurrentWebview().setZoom(size);
}
