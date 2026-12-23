import type { ReactNode, RefObject } from 'react';
import type { DevelopParams } from '../../engine/develop/DevelopParams';
import { EDIT_SECTIONS, restoreSection, sectionHasEdits, withSectionsEnabled, type EditSectionId } from '../../engine/develop/EditSections';
import { closedFrom, InspectorSection, useKeptClosed } from '../common/InspectorSection';

const TITLES: Record<EditSectionId, string> = {
  light: 'Light', curve: 'Curve', colour: 'Colour', primaries: 'Primaries', detail: 'Detail', portrait: 'Portrait', effects: 'Effects', lut: 'LUT', lens: 'Lens',
};

const CLOSED_KEY = 'rawboy.closedSections';
/** As the Mac app starts. */
const CLOSED_AT_FIRST: EditSectionId[] = ['curve', 'primaries', 'portrait', 'effects', 'lut', 'lens'];

/** The closed sections as they were kept; the first ones where nothing (readable) was. */
export const closedSectionsFrom = (kept: string | null): ReadonlySet<EditSectionId> => closedFrom(kept, EDIT_SECTIONS, CLOSED_AT_FIRST);

/** Which sections are closed, kept for the next start. */
export const useClosedSections = () => useKeptClosed(CLOSED_KEY, EDIT_SECTIONS, CLOSED_AT_FIRST);

/** [params] with [section] back at the photo's defaults, and switched on. */
export const resetSection = (params: DevelopParams, defaults: DevelopParams, section: EditSectionId): DevelopParams =>
  withSectionsEnabled(restoreSection(params, defaults, section), [section], true);

/**
 * Every control in one column of sections that open and close, as the Mac app's inspector (`Controls.swift`). A section with
 * edits has an amber dot, a switch that turns them off with their values kept, and a reset for itself only. A section
 * without content (null) is left out.
 */
export function Inspector({ sections, params, defaults, onChange, closed, onToggle, scroll }: {
  sections: Record<EditSectionId, (() => ReactNode) | null>;
  params: DevelopParams;
  defaults: DevelopParams;
  onChange: (p: DevelopParams) => void;
  closed: ReadonlySet<EditSectionId>;
  onToggle: (section: EditSectionId) => void;
  scroll: RefObject<HTMLDivElement | null>;
}) {
  return (
    <div className="controls">
      <div className="controls-body inspector" ref={scroll}>
        {EDIT_SECTIONS.filter((id) => sections[id]).map((id) => {
          const title = TITLES[id];
          const on = !params.disabledSections?.includes(id);
          return (
            <InspectorSection
              key={id}
              title={title}
              open={!closed.has(id)}
              onToggle={() => onToggle(id)}
              edited={sectionHasEdits(params, defaults, id)}
              off={!on}
              between={
                <input
                  type="checkbox"
                  checked={on}
                  aria-label={`${title} edits`}
                  title={on ? `Switch ${title} edits off to compare; the values are kept` : `${title} edits are off: the values are kept`}
                  onChange={(e) => onChange(withSectionsEnabled(params, [id], e.target.checked))}
                />
              }
              onReset={() => onChange(resetSection(params, defaults, id))}
            >
              {sections[id]!()}
            </InspectorSection>
          );
        })}
      </div>
    </div>
  );
}
