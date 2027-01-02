import {
  DEFAULT_HEAL_FEATHER,
  DEFAULT_HEAL_MODE,
  DEFAULT_HEAL_OPACITY,
  DEFAULT_HEAL_RADIUS,
  HEAL_RADIUS_MAX,
  HEAL_RADIUS_MIN,
  MAX_HEAL_SPOTS,
  type HealMode,
  type HealSpot,
} from '../../engine/develop/HealSpots';
import { ParamSlider } from '../common/ParamSlider';
import { Note } from './Controls';

/** Brush size slider 0..100 <-> radius, exponential so small spots are easy to set. */
export const healSize = {
  to: (r: number) => (100 * Math.log(Math.min(HEAL_RADIUS_MAX, Math.max(HEAL_RADIUS_MIN, r)) / HEAL_RADIUS_MIN)) / Math.log(HEAL_RADIUS_MAX / HEAL_RADIUS_MIN),
  from: (v: number) => HEAL_RADIUS_MIN * (HEAL_RADIUS_MAX / HEAL_RADIUS_MIN) ** (v / 100),
};

export type HealPinVisibility = 'auto' | 'always' | 'hidden';
export type RetouchCheckMode = 'off' | 'spots' | 'tone' | 'chroma';

/** Maps the UI check view mode + spot sensitivity to the negative uMaskView shader code (0 = off). */
export function checkViewCode(mode: RetouchCheckMode, spotSensitivity: number): number {
  if (mode === 'spots') return -10 - Math.round(Math.min(100, Math.max(0, spotSensitivity)));
  if (mode === 'tone') return -2;
  if (mode === 'chroma') return -3;
  return 0;
}

/** What new strokes start with when no existing spot is selected. */
export interface HealBrush {
  radius: number;
  feather: number;
  opacity: number;
  mode: HealMode;
  /** New spots sample from a manual source (Alt+click or remembered offset) instead of smart auto-source. */
  chooseSource: boolean;
  /** Where a new stroke's source lies relative to its start (image fractions), when [chooseSource]. */
  offset: readonly [number, number];
  /** Absolute source point picked via Alt/Option+click (used to derive offset on the next stroke start). */
  pickedSource: readonly [number, number] | null;
}

interface Props {
  spots: readonly HealSpot[];
  selectedId: string | null;
  brush: HealBrush;
  resolvedSources: ReadonlyMap<string, readonly [number, number]>;
  pinVisibility: HealPinVisibility;
  checkMode: RetouchCheckMode;
  spotSensitivity: number;
  working: boolean;
  /** Where to find automatic healing, at the end of the first note (null where there is none). */
  autoHint?: string | null;
  onSelect: (id: string | null) => void;
  onBrush: (brush: HealBrush) => void;
  onPinVisibility: (v: HealPinVisibility) => void;
  onCheckMode: (m: RetouchCheckMode) => void;
  onSpotSensitivity: (v: number) => void;
  onUpdate: (id: string, change: (s: HealSpot) => HealSpot, force?: boolean) => void;
  onRemove: (id: string) => void;
  onClear: () => void;
  onDone: () => void;
}

const MODE_LABELS: Record<HealMode, string> = {
  heal: 'Heal',
  clone: 'Clone',
  spot: 'Heal',
  relief: 'Bump',
};

const MODE_HINTS: Record<HealMode, string> = {
  heal: 'Fills tone from the surroundings and borrows fine texture from a nearby clean area.',
  clone: 'Direct feathered copy: exact pixels, zero edge bleed near eyelids, jawlines, or collars.',
  spot: 'Fills tone from the surroundings and borrows fine texture from a nearby clean area.',
  relief: 'Flattens a raised bump\'s highlight and shadow under side light, keeping colour and fine texture.',
};

/**
 * Healing brush: click or drag over a dust spot, blemish, hair or small object. Heal uses high-pass donor texture
 * over a smooth harmonic tone fill (no donor shading bleed); Clone copies pixels directly for hard edges.
 */
export function HealPanel({
  spots,
  selectedId,
  brush,
  resolvedSources,
  pinVisibility,
  checkMode,
  spotSensitivity,
  working,
  autoHint = 'For automatic spots and bumps, use Auto healing in the Detail tab.',
  onSelect,
  onBrush,
  onPinVisibility,
  onCheckMode,
  onSpotSensitivity,
  onUpdate,
  onRemove,
  onClear,
  onDone,
}: Props) {
  const spotIndex = spots.findIndex((s) => s.id === selectedId);
  const spot = spotIndex >= 0 ? spots[spotIndex] : null;

  // When a spot is selected, controls edit that spot live; otherwise they configure new strokes' brush defaults.
  const rawMode = spot ? spot.mode : brush.mode;
  const uiMode: 'heal' | 'clone' = rawMode === 'clone' ? 'clone' : 'heal';
  const radius = spot ? spot.radius : brush.radius;
  const feather = spot ? spot.feather : brush.feather;
  const opacity = spot ? spot.opacity : brush.opacity;
  const chooseSource = spot ? spot.source != null : brush.chooseSource;
  const resolved = spot ? resolvedSources.get(spot.id) ?? null : null;
  const full = spots.length >= MAX_HEAL_SPOTS;

  const setMode = (m: 'heal' | 'clone') => {
    // Switching to Clone naturally turns on manual source unless the user turns it back to Auto.
    const nextChoose = m === 'clone' ? true : brush.chooseSource;
    onBrush({ ...brush, mode: m, chooseSource: nextChoose });
    if (spot) onUpdate(spot.id, (s) => ({ ...s, mode: m }), true);
  };
  const setRadius = (r: number) => {
    rememberHealRadius(r);
    onBrush({ ...brush, radius: r });
    if (spot) onUpdate(spot.id, (s) => ({ ...s, radius: r }));
  };
  const setFeather = (f: number) => {
    onBrush({ ...brush, feather: f });
    if (spot) onUpdate(spot.id, (s) => ({ ...s, feather: f }));
  };
  const setOpacity = (o: number) => {
    onBrush({ ...brush, opacity: o });
    if (spot) onUpdate(spot.id, (s) => ({ ...s, opacity: o }));
  };
  const setChoose = (choose: boolean) => {
    onBrush({ ...brush, chooseSource: choose });
    if (!spot) return;
    const fallback: readonly [number, number] = resolved ?? [
      Math.min(1, Math.max(0, spot.x + brush.offset[0])),
      Math.min(1, Math.max(0, spot.y + brush.offset[1])),
    ];
    onUpdate(spot.id, (s) => ({ ...s, source: choose ? [fallback[0], fallback[1]] : null }), true);
  };

  const nextPins = (): HealPinVisibility =>
    pinVisibility === 'auto' ? 'always' : pinVisibility === 'always' ? 'hidden' : 'auto';
  const pinsLabel = pinVisibility === 'hidden' ? 'Pins: Off' : pinVisibility === 'always' ? 'Pins: All' : 'Pins: Auto';

  return (
    <div className="controls geometry">
      <div className="geometry-head">
        <strong className="heal-title">Healing brush</strong>
        <button type="button" className="text" onClick={onDone}>
          Done
        </button>
      </div>

      <div className="segmented" role="group" aria-label="Retouch mode">
        {(['heal', 'clone'] as const).map((m) => (
          <button
            key={m}
            type="button"
            className={uiMode === m ? 'active' : ''}
            onClick={() => setMode(m)}
            title={MODE_HINTS[m]}
          >
            {MODE_LABELS[m]}
          </button>
        ))}
      </div>

      {spot && (
        <div className="button-row" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
          <span className="preset-groups">
            Editing {spot.path.length ? 'Stroke' : 'Spot'} {spotIndex + 1}
          </span>
          <button type="button" className="text" onClick={() => onSelect(null)}>
            New stroke
          </button>
        </div>
      )}

      <ParamSlider
        label="Size"
        value={healSize.to(radius)}
        min={0}
        max={100}
        defaultValue={healSize.to(DEFAULT_HEAL_RADIUS)}
        format={(v) => `${(healSize.from(v) * 200).toFixed(1)}%`}
        onChange={(v) => setRadius(healSize.from(v))}
      />
      <ParamSlider
        label="Feather"
        value={feather}
        min={0}
        max={100}
        defaultValue={DEFAULT_HEAL_FEATHER}
        format={(v) => `${Math.round(v)}`}
        onChange={setFeather}
      />
      <ParamSlider
        label="Opacity"
        value={opacity}
        min={5}
        max={100}
        defaultValue={DEFAULT_HEAL_OPACITY}
        format={(v) => `${Math.round(v)}%`}
        onChange={setOpacity}
      />

      <div className="segmented" role="group" aria-label="Texture source">
        <button
          type="button"
          className={!chooseSource ? 'active' : ''}
          onClick={() => setChoose(false)}
          title="Picks the cleanest nearby area automatically"
        >
          Auto source
        </button>
        <button
          type="button"
          className={chooseSource ? 'active' : ''}
          onClick={() => setChoose(true)}
          title="Alt/Option+click on the photo to sample, or drag the dashed source circle"
        >
          Manual source
        </button>
      </div>

      {spot && !spot.source && resolved && (
        <div className="button-row">
          <button
            type="button"
            className="text"
            onClick={() => {
              onBrush({ ...brush, chooseSource: true, offset: [resolved[0] - spot.x, resolved[1] - spot.y] });
              onUpdate(spot.id, (s) => ({ ...s, source: [resolved[0], resolved[1]] }), true);
            }}
          >
            Nudge auto source
          </button>
        </div>
      )}

      <div className="chips">
        <button
          type="button"
          className={checkMode === 'spots' ? 'active' : ''}
          onClick={() => onCheckMode(checkMode === 'spots' ? 'off' : 'spots')}
          title="Visualize Spots: high-pass relief view to find dust & blemishes (V)"
        >
          Visualize spots (V)
        </button>
        <button
          type="button"
          className={pinVisibility !== 'auto' ? 'active' : ''}
          onClick={() => onPinVisibility(nextPins())}
          title="Cycle stroke pin visibility: Auto / All / Off (H)"
        >
          {pinsLabel}
        </button>
      </div>
      {checkMode === 'spots' && (
        <ParamSlider
          label="Spot sensitivity"
          value={spotSensitivity}
          min={0}
          max={100}
          defaultValue={55}
          format={(v) => `${Math.round(v)}`}
          onChange={onSpotSensitivity}
        />
      )}

      {working && <Note>Healing…</Note>}
      {full && <Note>Limit of {MAX_HEAL_SPOTS} strokes reached; delete one to add another.</Note>}

      {spots.length === 0 ? (
        <Note>
          {MODE_HINTS[uiMode]} Click for a spot or drag to paint a stroke. Hold Alt/Option and click to pick a source. Keys: 1 Heal, 2 Clone,
          [ ] size, Shift+[ ] feather, \ compare, V visualize spots, H pins. {autoHint}
        </Note>
      ) : (
        <>
          <div className="button-row" style={{ justifyContent: 'space-between', alignItems: 'center' }}>
            <span className="preset-groups">
              {spots.length} {spots.length === 1 ? 'stroke' : 'strokes'}
            </span>
            <button type="button" className="text" onClick={onClear}>
              Clear all
            </button>
          </div>
          {spots.map((s, i) => (
            <div key={s.id} className={`preset-row mask-row${s.id === selectedId ? ' active' : ''}`}>
              <button type="button" className="preset-apply" onClick={() => onSelect(s.id === selectedId ? null : s.id)}>
                <span className="preset-name">
                  {MODE_LABELS[s.mode]} · {s.path.length ? 'Stroke' : 'Spot'} {i + 1}
                </span>
                <span className="preset-groups">
                  {`${s.source ? 'Manual' : 'Auto'} · ${(s.radius * 200).toFixed(1)}%${s.opacity < 100 ? ` · ${Math.round(s.opacity)}%` : ''}`}
                </span>
              </button>
              <button type="button" className="icon" title="Delete" onClick={() => onRemove(s.id)}>
                ×
              </button>
            </div>
          ))}
          <Note>
            Click any pin on the photo to select or drag it; Alt/Option+click samples a source; Delete removes the selected stroke; \ compares
            unhealed original.
          </Note>
        </>
      )}
    </div>
  );
}

/** The size last chosen, for as long as the page or app is open. */
let sessionRadius = DEFAULT_HEAL_RADIUS;

export const rememberHealRadius = (radius: number): void => {
  sessionRadius = radius;
};

export const defaultHealBrush = (): HealBrush => ({
  radius: sessionRadius,
  feather: DEFAULT_HEAL_FEATHER,
  opacity: DEFAULT_HEAL_OPACITY,
  mode: DEFAULT_HEAL_MODE,
  chooseSource: false,
  offset: [0.04, 0],
  pickedSource: null,
});
