import type { GraphicsStop, ShellHost, Unsubscribe } from '@rawboy/viewer/host';

/** WebView2's reasons (`COREWEBVIEW2_PROCESS_FAILED_REASON`) in words; for the others the exit code has to do. */
const REASONS: Record<number, string> = { 1: 'it took too long', 3: 'it crashed', 4: 'it didn’t start', 5: 'out of memory' };

/** How long (ms) the graphics get to come back before the user is told that they didn't. */
const PATIENCE_MS = 10_000;

const canDraw = () => new OffscreenCanvas(1, 1).getContext('webgl2') != null;

/** What the user is told; the code helps to find out why. */
export function stoppedMessage({ reason, exitCode }: GraphicsStop, isBack: boolean): string {
  const why = `${REASONS[reason] ?? 'no reason given'}, code ${exitCode}`;
  return isBack ? `Windows stopped the graphics and started them again (${why})` : `Windows stopped the graphics (${why}). Restart RawBoy to see photos again`;
}

/** Tells through [show] when WebView2's graphics process ended (the shell). The pictures come back by themselves. */
export function onGraphicsStopped(shell: ShellHost, show: (text: string) => void): Unsubscribe {
  let timer = 0;
  const stop = shell.onGraphicsStopped((stopped) => {
    clearTimeout(timer);
    timer = window.setTimeout(() => show(stoppedMessage(stopped, canDraw())), PATIENCE_MS);
  });
  return () => {
    clearTimeout(timer);
    stop();
  };
}
