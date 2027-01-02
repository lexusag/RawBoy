/** ⌘ instead of Ctrl, as macOS and iPadOS keyboards label it. */
export const isApple = /Mac|iPhone|iPad|iPod/.test(
  (navigator as Navigator & { userAgentData?: { platform?: string } }).userAgentData?.platform || navigator.platform || navigator.userAgent,
);
