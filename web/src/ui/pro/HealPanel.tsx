import { useState } from 'react';
import {
  DEFAULT_HEAL_FEATHER,
  DEFAULT_HEAL_MODE,
  DEFAULT_HEAL_OPACITY,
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
  onSelect: (id: string | null) => void;
  onBrush: (brush: HealBrush) => void;
  onPinVisibility: (v: HealPinVisibility) => void;
  onCheckMode: (m: RetouchCheckMode) => void;
  onSpotSensitivity: (v: number) => void;
  onUpdate: (id: string, change: (s: HealSpot) => HealSpot, force?: boolean) => void;
  onRemove: (id: string) => void;
  onClear: () => void;
  onDone: () => void;
  /** Adds a Bump spot on each shadowed bump found on skin at a sensitivity 0..100; resolves to how many, or null when there's no skin. */
  onFindBumps: (sensitivity: number) => Promise<number | null>;
  /** As onFindBumps, for dark or red spots (Spot spots). */
  onFindSpots: (sensitivity: number) => Promise<number | null>;
}

const MODE_LABELS: Record<HealMode, string> = {
  heal: 'Heal',
  clone: 'Clone',
  spot: 'Spot',
  relief: 'Bump',
};

const MODE_HINTS: Record<HealMode, string> = {
  heal: 'Seamless Poisson clone: preserves donor texture & shading while matching surrounding tone.',
  clone: 'Direct feathered copy: exact pixels, zero edge bleed near eyelids, jawlines, or collars.',
  spot: 'Smooth tone fill + donor micro-texture: ideal for isolated blemishes on even skin.',
  relief: 'Flattens a raised bump\'s highlight and shadow under side light, keeping colour and fine texture: ideal for patches of bumpy skin.',
};

/**
 * Professional Healing & Clone panel: supports Heal (seamless Poisson), Clone Stamp (edge-safe feathered copy),
 * and Spot modes, opacity, on-canvas selection & Alt+click source sampling, pin visibility (H), and visual
 * retouch check overlays (Visualize Spots, Tone Check, Colour Check; V).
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
  onSelect,
  onBrush,
  onPinVisibility,
  onCheckMode,
  onSpotSensitivity,
  onUpdate,
  onRemove,
  onClear,
  onDone,
  onFindBumps,
  onFindSpots,
}: Props) {
  const [bumpNote, setBumpNote] = useState<string | null>(null);
  const [finding, setFinding] = useState<'bumps' | 'spots' | null>(null);
  const [sensitivity, setSensitivity] = useState(100);
  const find = (kind: 'bumps' | 'spots') => {
    setFinding(kind);
    setBumpNote(null);
    (kind === 'bumps' ? onFindBumps : onFindSpots)(sensitivity).then(
      (n) => {
        setFinding(null);
        const one = kind === 'bumps' ? 'bump' : 'spot';
        setBumpNote(
          n == null
            ? 'No skin found on this photo.'
            : n === 0
              ? kind === 'bumps'
                ? 'No new bumps found (they need light from one side to cast a shadow).'
                : 'No new spots found.'
              : `${n} ${n === 1 ? one : `${one}s`} added.`,
        );
      },
      () => {
        setFinding(null);
        setBumpNote(`Finding ${kind} failed.`);
      },
    );
  };
  const spotIndex = spots.findIndex((s) => s.id === selectedId);
  const spot = spotIndex >= 0 ? spots[spotIndex] : null;

  // When a spot is selected, controls edit that spot live; otherwise they configure new strokes' brush defaults.
  const mode = spot ? spot.mode : brush.mode;
  const radius = spot ? spot.radius : brush.radius;
  const feather = spot ? spot.feather : brush.feather;
  const opacity = spot ? spot.opacity : brush.opacity;
  const chooseSource = spot ? spot.source != null : brush.chooseSource;
  const resolved = spot ? resolvedSources.get(spot.id) ?? null : null;
  const full = spots.length >= MAX_HEAL_SPOTS;

  const setMode = (m: HealMode) => {
    // Switching to Clone naturally turns on manual source unless the user turns it back to Auto.
    const nextChoose = m === 'clone' ? true : brush.chooseSource;
    onBrush({ ...brush, mode: m, chooseSource: nextChoose });
    if (spot) onUpdate(spot.id, (s) => ({ ...s, mode: m }), true);
  };
  const setRadius = (r: number) => {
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

  return (
    <div className="controls geometry">
      <div className="geometry-head">
        <strong className="heal-title">Heal &amp; Clone</strong>
        <button type="button" className="text" onClick={onDone}>
          Done
        </button>
      </div>

      <div className="segmented" role="group" aria-label="Retouch mode">
        {(['heal', 'clone', 'spot', 'relief'] as const).map((m) => (
          <button
            key={m}
            type="button"
            className={mode === m ? 'active' : ''}
            onClick={() => setMode(m)}
            title={MODE_HINTS[m]}
          >
            {MODE_LABELS[m]}
          </button>
        ))}
      </div>

      <div className="button-row">
        <button
          type="button"
          disabled={finding != null || full}
          onClick={() => find('bumps')}
          title="Finds small raised bumps that cast a shadow under side light and adds a Bump spot on each"
        >
          {finding === 'bumps' ? 'Finding bumps…' : 'Find bumps'}
        </button>
        <button
          type="button"
          disabled={finding != null || full}
          onClick={() => find('spots')}
          title="Finds dark or red spots on the skin and adds a Spot spot on each"
        >
          {finding === 'spots' ? 'Finding spots…' : 'Find spots'}
        </button>
      </div>
      <ParamSlider
        label="Find sensitivity"
        value={sensitivity}
        min={0}
        max={100}
        defaultValue={100}
        format={(v) => `${Math.round(v)}`}
        onChange={setSensitivity}
      />
      {bumpNote && <Note>{bumpNote}</Note>}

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
        defaultValue={healSize.to(0.008)}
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
          title="Smart search finds the cleanest matching area nearby"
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

      <div className="section-label">Check view (V)</div>
      <div className="segmented" role="group" aria-label="Visual check aid">
        {(
          [
            ['off', 'Off', 'Normal photo view'],
            ['spots', 'Spots', 'Visualize Spots: high-pass contrast relief to find dust & blemishes (V)'],
            ['tone', 'Tone', 'High-contrast B&W check to spot uneven skin shading'],
            ['chroma', 'Colour', 'Amplified colour check to spot redness & blotches'],
          ] as const
        ).map(([id, label, tip]) => (
          <button key={id} type="button" className={checkMode === id ? 'active' : ''} onClick={() => onCheckMode(id)} title={tip}>
            {label}
          </button>
        ))}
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

      <div className="section-label">Pins (H)</div>
      <div className="segmented" role="group" aria-label="Pin visibility">
        {(
          [
            ['auto', 'Auto'],
            ['always', 'Always'],
            ['hidden', 'Hidden'],
          ] as const
        ).map(([id, label]) => (
          <button key={id} type="button" className={pinVisibility === id ? 'active' : ''} onClick={() => onPinVisibility(id)}>
            {label}
          </button>
        ))}
      </div>

      {working && <Note>Updating…</Note>}
      {full && <Note>Limit of {MAX_HEAL_SPOTS} strokes reached; delete one to add another.</Note>}

      {spots.length === 0 ? (
        <Note>
          {MODE_HINTS[mode]} Click for a spot or drag to paint a continuous stroke. Hold Alt/Option and click to pick a source point. Press
          \ to compare Before/After, H to hide pins, V to visualize spots, [ ] for size, Shift+[ ] for feather, 1/2/3/4 for mode. Find bumps adds a Bump spot on every shadowed bump on the skin.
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
            unhealed original; H hides pins; V visualizes spots.
          </Note>
        </>
      )}
    </div>
  );
}

export const defaultHealBrush = (): HealBrush => ({
  radius: 0.008,
  feather: DEFAULT_HEAL_FEATHER,
  opacity: DEFAULT_HEAL_OPACITY,
  mode: DEFAULT_HEAL_MODE,
  chooseSource: false,
  offset: [0.04, 0],
  pickedSource: null,
});
