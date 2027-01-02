import { useEffect, useState, useSyncExternalStore } from 'react';
import { Keys } from '../ui/common/HelpDialog';
import { isApple } from '../ui/common/isApple';
import { chordLabel, chordOf, type Chord } from './chord';
import { SCOPES, type HotkeyCommand } from './commands';
import { hotkeys } from './Hotkeys';
import type { Refusal } from './KeyMap';

const REFUSALS: Record<Refusal, string> = {
  reserved: 'is kept for the system or for closing things',
  needsModifier: `needs ${isApple ? '⌘ or ⌥' : 'Ctrl or Alt'} with it, as this works in every mode`,
};

/** What is being chosen: keys for [id], or what to do with [chord] now that it was pressed. */
interface Choosing {
  id: string;
  chord?: Chord;
  /** Why it can't be used. */
  refused?: string;
  /** Who has it. */
  taken?: HotkeyCommand[];
}

/** Every command with its keys: add one, take one away, or go back to those from the start. Applied as they are chosen. */
export function HotkeysDialog({ onDismiss }: { onDismiss: () => void }) {
  const map = useSyncExternalStore(hotkeys.subscribe, () => hotkeys.map);
  const [search, setSearch] = useState('');
  const [choosing, setChoosing] = useState<Choosing | null>(null);
  const waitingFor = choosing && choosing.taken == null ? choosing.id : null;

  useEffect(() => {
    if (!waitingFor) return;
    hotkeys.record((e) => {
      if (e.key === 'Escape') return setChoosing(null);
      const chord = chordOf(e);
      if (!chord || e.repeat) return;
      const now = hotkeys.map;
      const refusal = now.refusal(waitingFor, chord);
      if (refusal) return setChoosing({ id: waitingFor, refused: `${chordLabel(chord, isApple)} ${REFUSALS[refusal]}.` });
      const taken = now.conflicts(waitingFor, chord);
      if (taken.length) return setChoosing({ id: waitingFor, chord, taken });
      hotkeys.set(now.adding(waitingFor, chord));
      setChoosing(null);
    });
    return () => hotkeys.record(null);
  }, [waitingFor]);

  // The page's own keys shouldn't work behind it.
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Tab' || e.key === 'Enter' || e.key === ' ') return;
      e.stopPropagation();
      if (e.key !== 'Escape') return;
      e.preventDefault();
      if (choosing) setChoosing(null);
      else onDismiss();
    };
    window.addEventListener('keydown', key, true);
    return () => window.removeEventListener('keydown', key, true);
  }, [choosing, onDismiss]);

  const wanted = search.trim().toLowerCase();
  const matches = (c: HotkeyCommand, title: string) =>
    !wanted || `${title} ${c.label}`.toLowerCase().includes(wanted) || map.keys(c.id).some((k) => chordLabel(k, isApple).toLowerCase() === wanted);
  const groups = SCOPES.map(({ scope, title }) => ({ title, commands: map.commands.filter((c) => c.scope === scope && matches(c, title)) })).filter((g) => g.commands.length);

  const row = (c: HotkeyCommand) => {
    const mine = choosing?.id === c.id ? choosing : null;
    return (
      <li key={c.id} data-hotkey={c.id}>
        <span className="hotkey-name">{c.label}</span>
        <span className="hotkey-keys">
          {mine && !mine.taken ? (
            <span className="hotkey-waiting" role="status">{mine.refused ?? ''} Press the keys, or Esc</span>
          ) : (
            map.keys(c.id).map((k) => (
              <button key={k} type="button" className="hotkey-chip" title="Remove this key" aria-label={`Remove ${chordLabel(k, isApple)} from ${c.label}`}
                onClick={() => hotkeys.set(map.removing(c.id, k))}>
                <Keys combos={[k]} /><span aria-hidden="true">×</span>
              </button>
            ))
          )}
          <button type="button" className="text" aria-label={mine && !mine.taken ? 'Cancel' : `Add a key for ${c.label}`}
            onClick={(e) => {
              e.currentTarget.blur(); // Space and Enter are for the key being chosen
              setChoosing(mine && !mine.taken ? null : { id: c.id });
            }}>{mine && !mine.taken ? 'Cancel' : 'Add'}</button>
          {map.isChanged(c.id) && (
            <button type="button" className="text" aria-label={`Reset the keys for ${c.label}`} onClick={() => hotkeys.set(map.resetting(c.id))}>Reset</button>
          )}
        </span>
        {mine?.taken && mine.chord && (
          <span className="hotkey-taken" role="status">
            {chordLabel(mine.chord, isApple)} is already {mine.taken.map((t) => `“${t.label}”`).join(' and ')}.
            <button type="button" className="text" autoFocus onClick={() => {
              hotkeys.set(map.adding(c.id, mine.chord!));
              setChoosing(null);
            }}>Use it here instead</button>
            <button type="button" className="text" onClick={() => setChoosing(null)}>Cancel</button>
          </span>
        )}
      </li>
    );
  };

  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog help hotkeys" role="dialog" aria-label="Keyboard shortcuts" onClick={(e) => e.stopPropagation()}>
        <div className="help-header">
          <h2>Keyboard shortcuts</h2>
          <button type="button" className="text" onClick={onDismiss}>Done</button>
        </div>
        <input type="text" value={search} autoFocus placeholder="Search by name or key" aria-label="Search by name or key" onChange={(e) => setSearch(e.target.value)} />
        <div className="help-body">
          {groups.map((g) => (
            <section key={g.title}>
              <h3>{g.title}</h3>
              <ul>{g.commands.map(row)}</ul>
            </section>
          ))}
          {!groups.length && <p className="muted">Nothing has that name or key.</p>}
        </div>
        <div className="dialog-actions">
          <span className="muted">Esc and Enter always close what is open. {map.command('app.modePack') ? 'Auto, Browse and Pack' : 'Auto and Browser'} keep their own keys.</span>
          <button type="button" className="text" disabled={!map.changed.length} onClick={() => {
            setChoosing(null);
            hotkeys.set(map.reset());
          }}>Reset all</button>
        </div>
      </div>
    </div>
  );
}
