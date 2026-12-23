import { useState, type ReactNode } from 'react';

/** The closed sections among [all] as they were kept; [first] where nothing was. */
export function closedFrom<T extends string>(kept: string | null, all: readonly T[], first: readonly T[]): ReadonlySet<T> {
  const ids = kept?.split(',');
  return new Set(ids ? all.filter((s) => ids.includes(s)) : first);
}

/** Which of a panel's sections are closed, kept under [key] for the next start, and a function that opens or closes one. */
export function useKeptClosed<T extends string>(key: string, all: readonly T[], first: readonly T[] = []): [ReadonlySet<T>, (id: T) => void] {
  const [closed, setClosed] = useState(() => {
    try {
      return closedFrom(localStorage.getItem(key), all, first);
    } catch {
      return closedFrom(null, all, first);
    }
  });
  return [closed, (id) => {
    const next = new Set(closed);
    if (!next.delete(id)) next.add(id);
    setClosed(next);
    try {
      localStorage.setItem(key, [...next].join());
    } catch {
      // not remembered
    }
  }];
}

/**
 * One section of a side panel: its name opens and closes it, an amber dot tells that it has edits, and Reset takes them back.
 * [off]: its edits are switched off ([between] holds the switch).
 */
export function InspectorSection({ title, open, onToggle, edited = false, off = false, between, onReset, children }: {
  title: string;
  open: boolean;
  onToggle: () => void;
  edited?: boolean;
  off?: boolean;
  between?: ReactNode;
  onReset?: () => void;
  children: ReactNode;
}) {
  return (
    <section className={`inspector-section${off ? ' edits-off' : ''}`}>
      <h3>
        <button type="button" className="inspector-title" aria-expanded={open} onClick={onToggle}>
          <svg viewBox="0 0 12 12" width="10" height="10" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
            <path d="M4 2l4 4-4 4" />
          </svg>
          {title}
          {edited && <span className="edited" role="img" aria-label="edited" title={`${title} has edits`} />}
        </button>
        {edited && between}
        {edited && onReset && (
          <button type="button" className="text" title={`Reset ${title}`} aria-label={`Reset ${title}`} onClick={onReset}>
            Reset
          </button>
        )}
      </h3>
      {open && <div className="inspector-content">{children}</div>}
    </section>
  );
}
