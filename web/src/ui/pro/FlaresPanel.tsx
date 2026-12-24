import { useState } from 'react';
import {
  FLARE_DEFAULT_HUE,
  FLARE_DEFAULT_INTENSITY,
  FLARE_DEFAULT_SIZE,
  FLARE_DEFAULT_SOFTNESS,
  FLARE_LABELS,
  FLARE_SIZE_MAX,
  FLARE_SIZE_MIN,
  FLARE_TYPES,
  MAX_FLARES,
  flareCss,
  flareHasDirection,
  newFlareVariation,
  type FlareType,
  type LensFlare,
} from '../../engine/develop/LensFlares';
import { ParamSlider, formatPlain } from '../common/ParamSlider';
import { Note } from './Controls';
import { DiceIcon, HUE_TRACK, hueName } from './FxPanel';

/** Exponential slider 0..100 <-> the flare's size. */
const SIZE = {
  to: (r: number) => (100 * Math.log(r / FLARE_SIZE_MIN)) / Math.log(FLARE_SIZE_MAX / FLARE_SIZE_MIN),
  from: (v: number) => FLARE_SIZE_MIN * (FLARE_SIZE_MAX / FLARE_SIZE_MIN) ** (v / 100),
};

interface Props {
  flares: readonly LensFlare[];
  /** Flares the photo's Censor layers draw: they take places from these. */
  taken: number;
  selectedId: string | null;
  onSelect: (id: string) => void;
  /** Adds a random flare of a type, or of any. */
  onAdd: (type?: FlareType) => void;
  onUpdate: (id: string, change: (f: LensFlare) => LensFlare, force?: boolean) => void;
  onRemove: (id: string) => void;
  onDone: () => void;
}

/**
 * Lens flares: the light a lens scatters when the sun or a lamp shines into it, generated and placed by its light on the
 * photo (FlareOverlay) or with these sliders. A top-bar mode like Leaks and Effects.
 */
export function FlaresPanel({ flares, taken, selectedId, onSelect, onAdd, onUpdate, onRemove, onDone }: Props) {
  const [type, setType] = useState<FlareType | 'any'>('any');
  const flare = flares.find((f) => f.id === selectedId) ?? null;
  const set = (change: (f: LensFlare) => LensFlare, force = false) => flare && onUpdate(flare.id, change, force);
  const full = flares.length + taken >= MAX_FLARES;
  return (
    <div className="controls geometry leaks-panel">
      <div className="geometry-head">
        <strong>Lens flares</strong>
        <button type="button" className="text" onClick={onDone}>
          Done
        </button>
      </div>
      <div className="leak-create">
        <div className="leak-gen-row">
          <select aria-label="Lens flare type to add" value={type} onChange={(e) => setType(e.target.value as FlareType | 'any')}>
            <option value="any">Any lens flare</option>
            {FLARE_TYPES.map((t) => (
              <option key={t} value={t}>
                {FLARE_LABELS[t]}
              </option>
            ))}
          </select>
          <button
            type="button"
            className="primary"
            disabled={full}
            title={full ? `Up to ${MAX_FLARES}${taken ? ', the Censor’s included' : ''}` : 'Add a random flare of this type'}
            onClick={() => onAdd(type === 'any' ? undefined : type)}
          >
            + Add
          </button>
        </div>
      </div>
      <div className="leak-layers">
        {flares.length === 0 ? (
          <Note>
            Add a sun star, a chain of ghosts, a hoop, veiling glare, a streak, a rainbow arc and more: each one is a new random flare. Drag its light onto
            a lamp or the sun, or out of the frame. Up to {MAX_FLARES}; flares stay on this photo and aren’t saved in presets.
          </Note>
        ) : (
          <>
            <div className="leak-section-head">
              <span className="section-label">Flares</span>
              <span className="leak-count">
                {flares.length + taken} / {MAX_FLARES}
              </span>
            </div>
            {flares.map((f, i) => (
              <div key={f.id} className={`preset-row mask-row${f.id === selectedId ? ' active' : ''}`}>
                <input
                  type="checkbox"
                  checked={f.enabled}
                  title={f.enabled ? 'Hide flare' : 'Show flare'}
                  onChange={(e) => onUpdate(f.id, (x) => ({ ...x, enabled: e.target.checked }), true)}
                />
                <button type="button" className="preset-apply" onClick={() => onSelect(f.id)}>
                  <span className="preset-name">
                    <span className="leak-swatch" style={{ background: flareCss(f.hue) }} />
                    {FLARE_LABELS[f.type]} {i + 1}
                  </span>
                  <span className="preset-groups">{`${Math.round(f.intensity)}%${f.hide ? ' · hides' : ''}`}</span>
                </button>
                <button type="button" className="icon" title="Delete flare" onClick={() => onRemove(f.id)}>
                  ×
                </button>
              </div>
            ))}
          </>
        )}
        {taken > 0 && <Note>{taken === 1 ? 'One place is' : `${taken} places are`} taken by the Censor’s lens flares.</Note>}
      </div>
      {flare && (
        <div className="leak-inspector">
          <div className="leak-inspector-head">
            <select aria-label="Selected flare type" value={flare.type} onChange={(e) => set((f) => ({ ...f, type: e.target.value as FlareType }), true)}>
              {FLARE_TYPES.map((t) => (
                <option key={t} value={t}>
                  {FLARE_LABELS[t]}
                </option>
              ))}
            </select>
            <button type="button" onClick={() => set((f) => newFlareVariation(f, Math.random()), true)} title="The same flare drawn anew">
              <DiceIcon /> New variation
            </button>
          </div>
          <ParamSlider
            label="Brightness"
            value={flare.intensity}
            min={0}
            max={100}
            defaultValue={FLARE_DEFAULT_INTENSITY}
            format={(v) => `${Math.round(v)}%`}
            onChange={(v) => set((f) => ({ ...f, intensity: v }))}
          />
          <ParamSlider
            label="Size"
            value={SIZE.to(flare.size)}
            min={0}
            max={100}
            defaultValue={SIZE.to(FLARE_DEFAULT_SIZE)}
            format={(v) => `${Math.round(SIZE.from(v) * 100)}%`}
            onChange={(v) => set((f) => ({ ...f, size: SIZE.from(v) }))}
          />
          {flareHasDirection(flare.type) && (
            <ParamSlider
              label="Direction"
              value={flare.angle}
              min={-180}
              max={180}
              defaultValue={0}
              format={(v) => `${Math.round(v)}°`}
              onChange={(v) => set((f) => ({ ...f, angle: v }))}
            />
          )}
          <ParamSlider
            label="Softness"
            value={flare.softness}
            min={0}
            max={100}
            defaultValue={FLARE_DEFAULT_SOFTNESS}
            format={formatPlain}
            onChange={(v) => set((f) => ({ ...f, softness: v }))}
          />
          <ParamSlider
            label="Colour"
            value={flare.hue}
            min={0}
            max={360}
            defaultValue={FLARE_DEFAULT_HUE}
            format={hueName}
            trackGradient={HUE_TRACK}
            onChange={(v) => set((f) => ({ ...f, hue: v, tint: f.tint || 60 }))}
          />
          <ParamSlider
            label="Colour mix"
            value={flare.tint}
            min={0}
            max={100}
            defaultValue={0}
            format={formatPlain}
            onChange={(v) => set((f) => ({ ...f, tint: v }))}
          />
          <label className="leak-option" title="What lies under the flare’s bright parts is averaged away, so nothing shows through them">
            <input type="checkbox" checked={flare.hide} onChange={(e) => set((f) => ({ ...f, hide: e.target.checked }), true)} />
            Hide what’s under
          </label>
          <Note>
            Drag the white dot to place the light, the round knob to point and size the flare (Shift: steps of 15°). Colour mix moves the flare’s own colours
            towards Colour.
          </Note>
        </div>
      )}
    </div>
  );
}
