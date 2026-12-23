import type { QuitQuestion } from '@rawboy/viewer/host';

/** What the Windows app would lose by quitting right now (port of the Mac's QuitGuard.swift, without what isn't here yet). */
export interface QuitWork {
  /** RawBoy is exporting the open photo. */
  proExporting: boolean;
  /** Photos picked in the strip that are still to be written. */
  proBatchLeft: number;
  /** Auto Dev is measuring the photo. */
  proAutoRunning: boolean;
  /** The photo whose edits are kept nowhere: not exported, and in no sidecar. */
  unsavedEditsOf: string | null;
  autoExporting: boolean;
  /** Auto photos waiting, being analysed or being exported. */
  autoPhotosInProgress: number;
  packerRunning: boolean;
}

/** One sentence per thing that would be cut short, most important first. */
function reasons(w: QuitWork): string[] {
  const out: string[] = [];
  if (w.proExporting) out.push('The photo is still exporting, and the file would not be written.');
  if (w.proBatchLeft > 0) out.push(`${w.proBatchLeft} of the picked photos ${w.proBatchLeft === 1 ? 'is' : 'are'} not exported yet.`);
  if (w.autoExporting) out.push('Auto’s batch export is still running; photos not yet written would be skipped.');
  else if (w.autoPhotosInProgress > 0) {
    out.push(`Auto is still working on ${w.autoPhotosInProgress} photo${w.autoPhotosInProgress === 1 ? '' : 's'}.`);
  }
  if (w.packerRunning) out.push('The Packer is still converting files; the ones in progress would not be written.');
  if (w.proAutoRunning) out.push('Auto Dev is still measuring the photo.');
  if (w.unsavedEditsOf) out.push(`The latest edits to ${w.unsavedEditsOf} are neither exported nor saved.`);
  return out;
}

/** What to ask before quitting, or null when nothing would be lost. */
export function quitQuestion(work: QuitWork): QuitQuestion | null {
  const message = reasons(work).join('\n');
  return message ? { message, confirmLabel: 'Quit Anyway' } : null;
}
