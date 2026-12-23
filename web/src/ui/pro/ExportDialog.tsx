import { useState } from 'react';
import {
  DEFAULT_EXPORT,
  EXTENSIONS,
  baseNameOf,
  exportOutputSize,
  fileName,
  type ExportSettings,
} from '../../engine/export/ExportSettings';
import { LongSideSelect } from '../common/LongSideSelect';
import { ExportFrameControls } from '../common/ExportFrameControls';
import { ParamSlider, formatPlain } from '../common/ParamSlider';
import { useExportDestination, type ExportDestination } from '../common/ExportDestination';
import { canUseSubfolder, useExportSubfolder } from '../common/ExportSubfolder';
import { useExportPlace, type ExportPlace } from '../common/ExportPlace';
import type { Folder } from '../../platform/platform';
import { cleanSubfolder } from '../../engine/export/Subfolder';

const SIZES: (number | null)[] = [null, 6000, 4000, 3000, 2048];
const SUBFOLDER_KEY = 'rawboy.exportSubfolder';

/** Where an export goes. */
export interface ExportTarget {
  destination: ExportDestination;
  /** The name of a folder to make in it; "" = none. */
  subfolder: string;
  /** Where the platform knows the photo's folder: that one, or the folder chosen instead. */
  place: ExportPlace | null;
}

/** Format, quality / bit depth, size and frame of the export (port of app-pro's ExportDialog.kt), for one photo or [count] of them. */
export function ExportDialog({ initial, sourceName, outputSize, film, count = 1, beside, onDismiss, onExport }: {
  initial: ExportSettings;
  sourceName: string;
  /** Full output size (after rotation). */
  outputSize: [number, number];
  /** A film look is on (the Film tone mapper): the Film scan option applies. */
  film: boolean;
  count?: number;
  /** The photo's own folder, where the platform knows it. */
  beside: Folder | null;
  onDismiss: () => void;
  /** Called from the Export click (Google Drive opens its folder picker from it). */
  onExport: (s: ExportSettings, target: ExportTarget) => void;
}) {
  const [s, setS] = useState(initial);
  const [destination, destinationRow] = useExportDestination(true);
  const [place, placeRow] = useExportPlace(destination === 'device' ? beside : null, count);
  const [subfolder, subfolderRow] = useExportSubfolder(SUBFOLDER_KEY, canUseSubfolder(destination), true, place ? 'that folder' : undefined);
  const folder = canUseSubfolder(destination) ? cleanSubfolder(subfolder) : '';
  const several = count > 1;
  const scan = film && s.filmScan && !several;
  const [w, h] = exportOutputSize(outputSize[0], outputSize[1], s, scan);
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="Export">
        <h2>{several ? `Export ${count} Photos` : 'Export'}</h2>
        <div className="segmented">
          {(['jpeg', 'tiff'] as const).map((f) => (
            <button key={f} type="button" className={s.format === f ? 'active' : ''} onClick={() => setS({ ...s, format: f })}>
              {f.toUpperCase()}
            </button>
          ))}
        </div>
        {s.format === 'jpeg' ? (
          <div className="field">
            <ParamSlider
              label="Quality"
              value={s.jpegQuality}
              min={1}
              max={100}
              step={1}
              defaultValue={DEFAULT_EXPORT.jpegQuality}
              format={formatPlain}
              onChange={(v) => setS({ ...s, jpegQuality: v })}
            />
            <small>jpegli, 16-bit input, 4:4:4 colour</small>
          </div>
        ) : (
          <div className="field">
            <span>Bit depth</span>
            <div className="segmented">
              {([8, 16] as const).map((b) => (
                <button key={b} type="button" className={s.tiffBits === b ? 'active' : ''} onClick={() => setS({ ...s, tiffBits: b })}>
                  {b}-bit
                </button>
              ))}
            </div>
          </div>
        )}
        {(film || several) && (
          <div className="field">
            <span>Film scan</span>
            <div className="segmented">
              {([false, true] as const).map((on) => (
                <button key={String(on)} type="button" className={s.filmScan === on ? 'active' : ''} onClick={() => setS({ ...s, filmScan: on })}>
                  {on ? '1.5× size' : 'Off'}
                </button>
              ))}
            </div>
            <small>Upscales the photo and grows the grain on a finer pitch, as a finer scan of the negative{several && '. Only for photos with a film look'}</small>
          </div>
        )}
        <label className="field">
          <span>Size</span>
          <LongSideSelect value={s.maxLongSide} presets={SIZES} fullLabel="Full resolution" disabled={scan} onChange={(v) => setS({ ...s, maxLongSide: v })} />
          {!several && <small>{w} × {h}</small>}
        </label>
        <ExportFrameControls settings={s} onChange={setS} />
        {destinationRow}
        {placeRow}
        {subfolderRow}
        <small className="muted">
          {fileName(several ? 'NAME' : baseNameOf(sourceName), EXTENSIONS[s.format], 0, { suffix: 'rawboy' })}
          {several && ', each photo with its own edits'}
          {destination === 'drive' && ', in a Google Drive folder you pick next'}
          {destination === 'device' && !place && folder && ', in a folder you pick next'}
        </small>
        <div className="dialog-actions">
          <button type="button" className="text" onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={() => onExport(s, { destination, subfolder: folder, place })}>Export</button>
        </div>
      </div>
    </div>
  );
}
