import { useState, type ReactNode, type RefObject } from 'react';
import type { DevelopParams } from '../../engine/develop/DevelopParams';
import { EDIT_SECTIONS, restoreSection, sectionHasEdits, withSectionsEnabled, type EditSectionId } from '../../engine/develop/EditSections';

const TITLES: Record<EditSectionId, string> = {
  light: 'Light', curve: 'Curve', colour: 'Colour', primaries: 'Primaries', detail: 'Detail', portrait: 'Portrait', effects: 'Effects', lut: 'LUT', lens: 'Lens',
};

const CLOSED_KEY = 'rawboy.closedSections';
/** As the Mac app starts. */
const CLOSED_AT_FIRST: EditSectionId[] = ['curve', 'primaries', 'portrait', 'effects', 'lut', 'lens'];

/** The closed sections as they were kept; the first ones where nothing (readable) was. */
export function closedSectionsFrom(kept: string | null): ReadonlySet<EditSectionId> {
  const ids = kept?.split(',');
  return new Set(ids ? EDIT_SECTIONS.filter((s) => ids.includes(s)) : CLOSED_AT_FIRST);
}

/** Which sections are closed, kept for the next start. */
export function useClosedSections(): [ReadonlySet<EditSectionId>, (closed: ReadonlySet<EditSectionId>) => void] {
  const [closed, setClosed] = useState(() => {
    try {
      return closedSectionsFrom(localStorage.getItem(CLOSED_KEY));
    } catch {
      return closedSectionsFrom(null);
    }
  });
  return [closed, (next) => {
    setClosed(next);
    try {
      localStorage.setItem(CLOSED_KEY, [...next].join());
    } catch {
      // not remembered
    }
  }];
}

/** [params] with [section] back at the photo's defaults, and switched on. */
export const resetSection = (params: DevelopParams, defaults: DevelopParams, section: EditSectionId): DevelopParams =>
  withSectionsEnabled(restoreSection(params, defaults, section), [section], true);

/**
 * Every control in one column of sections that open and close, as the Mac app's inspector (`Controls.swift`). A section with
 * edits has an amber dot, a switch that turns them off with their values kept, and a reset for itself only. A section
 * without content (null) is left out.
 */
export function Inspector({ sections, params, defaults, onChange, closed, onClosed, scroll }: {
  sections: Record<EditSectionId, (() => ReactNode) | null>;
  params: DevelopParams;
  defaults: DevelopParams;
  onChange: (p: DevelopParams) => void;
  closed: ReadonlySet<EditSectionId>;
  onClosed: (closed: ReadonlySet<EditSectionId>) => void;
  scroll: RefObject<HTMLDivElement | null>;
}) {
  const toggle = (id: EditSectionId) => {
    const next = new Set(closed);
    if (!next.delete(id)) next.add(id);
    onClosed(next);
  };
  return (
    <div className="controls">
      <div className="controls-body inspector" ref={scroll}>
        {EDIT_SECTIONS.filter((id) => sections[id]).map((id) => {
          const title = TITLES[id];
          const open = !closed.has(id);
          const on = !params.disabledSections?.includes(id);
          const edited = sectionHasEdits(params, defaults, id);
          return (
            <section key={id} className={`inspector-section${on ? '' : ' edits-off'}`}>
              <h3>
                <button type="button" className="inspector-title" aria-expanded={open} onClick={() => toggle(id)}>
                  <svg viewBox="0 0 12 12" width="10" height="10" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" aria-hidden="true">
                    <path d="M4 2l4 4-4 4" />
                  </svg>
                  {title}
                  {edited && <span className="edited" role="img" aria-label="edited" title={`${title} has edits`} />}
                </button>
                {edited && (
                  <>
                    <input
                      type="checkbox"
                      checked={on}
                      aria-label={`${title} edits`}
                      title={on ? `Switch ${title} edits off to compare; the values are kept` : `${title} edits are off: the values are kept`}
                      onChange={(e) => onChange(withSectionsEnabled(params, [id], e.target.checked))}
                    />
                    <button type="button" className="text" title={`Reset ${title}`} aria-label={`Reset ${title}`} onClick={() => onChange(resetSection(params, defaults, id))}>
                      Reset
                    </button>
                  </>
                )}
              </h3>
              {open && <div className="inspector-content">{sections[id]!()}</div>}
            </section>
          );
        })}
      </div>
    </div>
  );
}
