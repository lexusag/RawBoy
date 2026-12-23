/** WebView2's reasons (`COREWEBVIEW2_PROCESS_FAILED_REASON`) in words; for the others the exit code has to do. */
const REASONS: Record<number, string> = { 1: 'it took too long', 3: 'it crashed', 4: 'it didn’t start', 5: 'out of memory' };

interface Stopped {
  reason: number;
  exitCode: number;
}

/** How long (ms) the graphics get to come back before the user is told that they didn't. */
const PATIENCE_MS = 10_000;

const canDraw = () => new OffscreenCanvas(1, 1).getContext('webgl2') != null;

/** What the user is told; the code helps to find out why. */
export function stoppedMessage({ reason, exitCode }: Stopped, isBack: boolean): string {
  const why = `${REASONS[reason] ?? 'no reason given'}, code ${exitCode}`;
  return isBack ? `Windows stopped the graphics and started them again (${why})` : `Windows stopped the graphics (${why}). Restart RawBoy to see photos again`;
}

/** Tells through [show] when WebView2's graphics process ended (`graphics.rs`). The pictures come back by themselves. */
export function onGraphicsStopped(show: (text: string) => void): () => void {
  let timer = 0;
  const stopped = (e: Event) => {
    const { detail } = e as CustomEvent<Stopped>;
    clearTimeout(timer);
    timer = window.setTimeout(() => show(stoppedMessage(detail, canDraw())), PATIENCE_MS);
  };
  window.addEventListener('rawboy-graphics-stopped', stopped);
  return () => {
    clearTimeout(timer);
    window.removeEventListener('rawboy-graphics-stopped', stopped);
  };
}
