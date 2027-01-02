import { useEffect, useState } from 'react';
import { SettingsPanel, type AppModel } from '@rawboy/viewer/ui';
import { INTERFACE_SIZES, interfaceSize, setInterfaceSize } from './interfaceSize';
import './desktop.css';

/** File › Settings: applied as they are chosen. */
export function SettingsDialog({ browse, onDismiss, onHotkeys }: { browse: AppModel; onDismiss: () => void; onHotkeys: () => void }) {
  const [size, setSize] = useState(interfaceSize);
  useEffect(() => {
    // Before the page's own keys, which shouldn't work behind it.
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Tab' || e.key === 'Enter' || e.key === ' ') return;
      e.stopPropagation();
      if (e.key === 'Escape') onDismiss();
    };
    window.addEventListener('keydown', key, true);
    return () => window.removeEventListener('keydown', key, true);
  }, [onDismiss]);
  const choose = (s: number) => {
    setSize(s);
    void setInterfaceSize(s);
  };
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog settings" role="dialog" aria-label="Settings" onClick={(e) => e.stopPropagation()}>
        <h2>Settings</h2>
        <div className="settings-row">
          <span id="interface-size">Interface size</span>
          <div className="segmented" role="radiogroup" aria-labelledby="interface-size">
            {INTERFACE_SIZES.map((s) => (
              <button key={s} type="button" role="radio" aria-checked={s === size} className={s === size ? 'active' : ''} autoFocus={s === size} onClick={() => choose(s)}>
                {Math.round(s * 100)}%
              </button>
            ))}
          </div>
          <span className="hint">Sizes text and controls in every mode. Photos stay sharp.</span>
        </div>
        <div className="settings-row">
          <span>Keyboard shortcuts</span>
          <div><button type="button" onClick={onHotkeys}>Change keys…</button></div>
        </div>
        <h3>Browse</h3>
        <SettingsPanel app={browse} sizesItself={false} />
        <div className="dialog-actions">
          <button type="button" className="primary" onClick={onDismiss}>Done</button>
        </div>
      </div>
    </div>
  );
}
