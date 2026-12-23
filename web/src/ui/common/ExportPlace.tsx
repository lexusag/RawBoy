import { useEffect, useState, type ReactElement } from 'react';
import { platform, type Folder } from '../../platform/platform';

/** Where an export of photos on this computer goes. */
export interface ExportPlace {
  /** The photo's own folder. */
  beside: Folder;
  /** The folder chosen instead, or null: beside the photo. */
  folder: Folder | null;
}

const KEY = 'rawboy.exportPlace';

/**
 * The export dialog's Save to row where the platform knows the folder a photo is in ([beside]; the Windows app): that
 * one, or another, both remembered. Null and no row elsewhere, where the browser saves a download or asks for a folder.
 */
export function useExportPlace(beside: Folder | null, count: number): [ExportPlace | null, ReactElement | null] {
  const [other, setOther] = useState<Folder | null>(null);
  const [elsewhere, setElsewhere] = useState(() => localStorage.getItem(KEY) === 'other');
  const known = beside != null;
  useEffect(() => {
    if (known) void platform().reopen('exportFolder', { write: true, ask: false }).then((r) => r.result === 'opened' && setOther((o) => o ?? r.folder));
  }, [known]);
  if (!beside) return [null, null];

  const choose = (v: boolean) => {
    setElsewhere(v);
    localStorage.setItem(KEY, v ? 'other' : 'beside');
  };
  const pick = async () => {
    const folder = await platform().pickFolder('export', { write: true, startIn: other ?? beside });
    if (!folder) return;
    setOther(folder);
    choose(true);
    void platform().remember('exportFolder', folder);
  };
  const folder = elsewhere ? other : null;
  const row = (
    <div className="field">
      <span>Save to</span>
      <div className="segmented">
        <button type="button" className={folder ? '' : 'active'} aria-pressed={!folder} onClick={() => choose(false)}>
          {count > 1 ? 'Beside each photo' : 'Beside the photo'}
        </button>
        <button type="button" className={folder ? 'active' : ''} aria-pressed={folder != null} onClick={() => (other ? choose(true) : void pick())}>
          {other ? 'Another folder' : 'Another folder…'}
        </button>
      </div>
      <small className="export-place">
        <span>{(folder ?? beside).path}</span>
        {folder && <button type="button" className="text" onClick={() => void pick()}>Change…</button>}
      </small>
    </div>
  );
  return [{ beside, folder }, row];
}
