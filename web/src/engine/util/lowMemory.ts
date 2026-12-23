/** How long (ms) memory counts as short after the last word about it; the shell repeats it every half a minute. */
const LASTS_MS = 60_000;

let until = 0;

/** The computer has little memory left. Only the Windows app tells. */
export function noteLowMemory(): void {
  until = Date.now() + LASTS_MS;
}

/** Whether to work on one photo at a time for now. */
export const isMemoryLow = (): boolean => Date.now() < until;
