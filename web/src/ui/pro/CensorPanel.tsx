import { useState } from 'react';
import {
  CENSOR_BLADES,
  CENSOR_BLUR_MIN,
  CENSOR_EFFECT_NAMES,
  CENSOR_FLARES,
  CENSOR_LEAKS,
  CENSOR_RADIUS_MAX,
  CENSOR_RADIUS_MIN,
  CENSOR_SIZE_MAX,
  CENSOR_SIZE_MIN,
  CENSOR_DEFAULT_SIZES,
  DEFAULT_GLASS_COLOUR,
  DEFAULT_HALFTONE_CONTRAST,
  DEFAULT_HATCHING_CONTRAST,
  DEFAULT_KEEP_COLOUR,
  MAX_CENSOR_LAYERS,
  MAX_CENSOR_SHAPES,
  MAX_CENSOR_STROKES,
  MOSAIC_SHAPES,
  blurRadius,
  censorFlare,
  censorLeak,
  censorSoftness,
  coverRadius,
  loneStripe,
  newCensorSeed,
  parseColour,
  type CensorEffect,
  type CensorLayer,
  type CensorShapeKind,
  type MosaicShape,
  withCensorEffect,
} from '../../engine/develop/Censor';
import { FILM_LEAK_LABELS, FILM_PALETTES, FILM_PALETTE_LABELS, filmPaletteCss, newVariation, type FilmLeak, type FilmLeakType, type FilmPalette } from '../../engine/develop/FilmLeaks';
import { FLARE_DEFAULT_INTENSITY, FLARE_DEFAULT_SOFTNESS, FLARE_LABELS, flareHasDirection, newFlareVariation, type FlareType, type LensFlare } from '../../engine/develop/LensFlares';
import { ParamSlider, formatPlain } from '../common/ParamSlider';
import type { CensorBrush, CensorTool } from './CensorOverlay';
import { Note } from './Controls';
import { DiceIcon, HUE_TRACK, hueName } from './FxPanel';

/** Exponential 0..100 slider <-> a value in [lo, hi], so small sizes are easy to set. */
const logScale = (lo: number, hi: number) => ({
  to: (v: number) => (100 * Math.log(Math.min(hi, Math.max(lo, v)) / lo)) / Math.log(hi / lo),
  from: (s: number) => lo * (hi / lo) ** (s / 100),
});
export const censorBrushSize = logScale(CENSOR_RADIUS_MIN, CENSOR_RADIUS_MAX);
const effectSize = logScale(CENSOR_SIZE_MIN, CENSOR_SIZE_MAX);
const blurSize = logScale(CENSOR_BLUR_MIN, CENSOR_SIZE_MAX);
/** The disc a lens blur really has on [l]'s cover, fraction of the long side. */
const blurOf = (l: CensorLayer, size: number) => blurRadius(size, coverRadius(l) * 1e4, 1e4) / 1e4;

export const DEFAULT_CENSOR_BRUSH: CensorBrush = {
  radius: CENSOR_RADIUS_MAX,
  hardness: 5,
  smoothing: 50,
  colour: null,
  colourMix: 100,
};

const SHAPE_NAMES: Record<MosaicShape, string> = {
  square: 'Squares',
  hex: 'Hexagons',
  shards: 'Shards',
};
const TOOL_NAMES: Record<CensorTool, string> = {
  paint: 'Paint',
  erase: 'Erase',
  ellipse: 'Ellipse',
  rect: 'Rectangle',
  stripe: 'Stripe',
  pick: 'Pick colour',
};
const TOOL_TITLES: Record<CensorTool, string> = {
  paint: 'Paint the effect on (P)',
  erase: 'Take it away again (E, or hold Alt; a pen’s eraser end)',
  ellipse: 'Drag out an ellipse, the quickest cover (O; Shift: a circle)',
  rect: 'Drag out a rectangle from corner to corner (R; Shift: a square)',
  stripe: 'Drag out a stripe from end to end (S; Shift: steps of 15°); its square bends it',
  pick: 'Pick the brush colour from the photo (I)',
};
/** The looks, plainest first: optics and light, then painted and printed ones. */
const EFFECT_GROUPS: readonly { label: string; effects: readonly CensorEffect[] }[] = [
  { label: 'Light', effects: ['blur', 'leak', 'flare'] },
  { label: 'Texture', effects: ['wash', 'smear', 'glass', 'mosaic'] },
  { label: 'Drawn', effects: ['paint', 'halftone', 'hatching', 'brush'] },
];
/** The light looks: they have a size, a pattern and colours of their own. */
const LIGHT_LOOKS: readonly CensorEffect[] = ['leak', 'flare'];
const RECENT_KEY = 'rawboy.censor.recentColours';
const RECENT_MAX = 8;

const loadRecent = (): string[] => {
  try {
    const v = JSON.parse(localStorage.getItem(RECENT_KEY) ?? '[]');
    return Array.isArray(v) ? v.filter((c): c is string => typeof c === 'string' && parseColour(c) != null).slice(0, RECENT_MAX) : [];
  } catch {
    return [];
  }
};

/** Remembers [colour] at the front of the recent colours (this browser). */
export function rememberCensorColour(colour: string) {
  const list = [colour, ...loadRecent().filter((c) => c !== colour)].slice(0, RECENT_MAX);
  try {
    localStorage.setItem(RECENT_KEY, JSON.stringify(list));
  } catch {
    // Storage full or off: recent colours just aren't kept.
  }
}

interface Props {
  layers: readonly CensorLayer[];
  selectedId: string | null;
  tool: CensorTool;
  brush: CensorBrush;
  onSelect: (id: string | null) => void;
  onTool: (tool: CensorTool) => void;
  onBrush: (brush: CensorBrush) => void;
  onAdd: (effect: CensorEffect) => void;
  onUpdate: (id: string, change: (l: CensorLayer) => CensorLayer, force?: boolean) => void;
  onRemove: (id: string) => void;
  onUndoStroke: (id: string) => void;
  onClear: (id: string) => void;
  shapeId: string | null;
  /** Adds a shape in the middle of the view. */
  onAddShape: (kind: CensorShapeKind) => void;
  onRemoveShape: (shapeId: string) => void;
  /** Whether a layer can take [effect] now (the light looks share the Light tool's leaks and flares). */
  hasRoom: (effect: CensorEffect) => boolean;
  /** Show cover: the covered area marked on the photo. */
  showCover: boolean;
  onShowCover: (on: boolean) => void;
  onDone: () => void;
}

/**
 * Censor: cover parts of the photo (nudity, for posting) with a look that hides what is under it: a lens blur, a light
 * leak, a lens flare, or a painted, printed or drawn one. Each layer is one look over its ellipses, rectangles, stripes and what is
 * painted on it (CensorOverlay). A top-bar mode like Healing brush.
 */
export function CensorPanel(props: Props) {
  const { layers, selectedId, tool, brush, onSelect, onTool, onBrush, onAdd, onUpdate, onRemove } = props;
  const layer = layers.find((l) => l.id === selectedId) ?? null;
  const [recent, setRecent] = useState(loadRecent);
  const [hexText, setHexText] = useState<string | null>(null);
  const full = layers.length >= MAX_CENSOR_LAYERS;
  const stripe = layer?.shapes.find((s) => s.id === props.shapeId && s.kind === 'stripe') ?? null;

  const set = (change: (l: CensorLayer) => CensorLayer, force = false) => layer && onUpdate(layer.id, change, force);
  const pickColour = (c: string | null) => {
    onBrush({ ...brush, colour: c });
    if (c) {
      rememberCensorColour(c);
      setRecent(loadRecent());
    }
  };

  return (
    <div className="controls geometry censor-panel">
      <div className="geometry-head">
        <strong className="heal-title">Censor</strong>
        <button type="button" className="text" onClick={props.onDone}>
          Done
        </button>
      </div>
      {layers.length === 0 && (
        <Note>
          Cover parts of the photo before you post it: drag out an ellipse, a rectangle or a stripe on the photo, or paint over the area, then choose a look. What
          is underneath is averaged away before any other edit, so nothing (sharpening, clarity, bloom) can bring it back. It changes only what you
          export; the original file is untouched.
        </Note>
      )}
      {layers.map((l) => (
        <div key={l.id} className={`preset-row mask-row${l.id === selectedId ? ' active' : ''}`}>
          <input
            type="checkbox"
            checked={l.enabled}
            title={l.enabled ? 'Hide layer' : 'Show layer'}
            onChange={(e) => onUpdate(l.id, (x) => ({ ...x, enabled: e.target.checked }), true)}
          />
          <button type="button" className="preset-apply" onClick={() => onSelect(l.id)}>
            <span className="preset-name">{l.name}</span>
            <span className="preset-groups">
              {CENSOR_EFFECT_NAMES[l.effect]} · {l.strokes.length} {l.strokes.length === 1 ? 'stroke' : 'strokes'}
              {l.shapes.length > 0 ? ` · ${l.shapes.length} ${l.shapes.length === 1 ? 'shape' : 'shapes'}` : ''}
              {l.strength < 100 ? ` · ${Math.round(l.strength)}%` : ''}
            </span>
          </button>
          <button
            type="button"
            className="icon"
            title="Delete layer"
            onClick={() => {
              if (window.confirm(`Delete “${l.name}”?`)) onRemove(l.id);
            }}
          >
            ×
          </button>
        </div>
      ))}
      <div className="button-row">
        <button
          type="button"
          className="text"
          disabled={full}
          onClick={() => onAdd(layer && props.hasRoom(layer.effect) ? layer.effect : 'blur')}
          title={full ? `Up to ${MAX_CENSOR_LAYERS} layers` : undefined}
        >
          + Layer
        </button>
        <button
          type="button"
          className={`text${props.showCover ? ' active' : ''}`}
          aria-pressed={props.showCover}
          disabled={layers.length === 0}
          onClick={() => props.onShowCover(!props.showCover)}
          title="Mark the covered area on the photo (M): red is fully covered, yellow is the soft edge"
        >
          Show cover
        </button>
      </div>

      {layer && (
        <>
          {EFFECT_GROUPS.map((g) => (
            <div key={g.label} className="chips" role="group" aria-label={`${g.label} looks`}>
              {g.effects.map((e) => {
                const blocked = layer.effect !== e && !props.hasRoom(e);
                return (
                  <button
                    key={e}
                    type="button"
                    className={`chip${layer.effect === e ? ' active' : ''}`}
                    aria-pressed={layer.effect === e}
                    disabled={blocked}
                    title={blocked ? `The photo already has as many ${e === 'leak' ? 'generated light leaks' : 'lens flares'} as it takes` : undefined}
                    onClick={() => set((l) => withCensorEffect(l, e), true)}
                  >
                    {CENSOR_EFFECT_NAMES[e]}
                  </button>
                );
              })}
            </div>
          ))}
          {layer.effect === 'leak' && layer.light && <LeakLook leak={layer.light} alongStripe={layer.light.type === 'streak' && loneStripe(layer) != null} onChange={(f, force) => set((l) => (l.light ? { ...l, light: f(l.light) } : l), force)} />}
          {layer.effect === 'flare' && layer.flare && <FlareLook flare={layer.flare} onChange={(f, force) => set((l) => (l.flare ? { ...l, flare: f(l.flare) } : l), force)} />}
          {LIGHT_LOOKS.includes(layer.effect) && layer.shapes.length > 1 && (
            <Note>One light covers all of the layer’s shapes. Put shapes far apart on layers of their own.</Note>
          )}
          {layer.effect === 'blur' && (
            <div className="censor-iris">
              <span className="leak-inline-label">Iris</span>
              <div className="segmented" role="group" aria-label="Iris blades">
                {CENSOR_BLADES.map((n) => (
                  <button
                    key={n}
                    type="button"
                    className={layer.blades === n ? 'active' : ''}
                    title={n === 0 ? 'Round blur discs' : `Blur discs of a ${n}-bladed iris`}
                    onClick={() => set((l) => ({ ...l, blades: n }), true)}
                  >
                    {n === 0 ? 'Round' : n}
                  </button>
                ))}
              </div>
            </div>
          )}
          {layer.effect === 'mosaic' && (
            <div className="segmented" role="group" aria-label="Mosaic shape">
              {MOSAIC_SHAPES.map((s) => (
                <button
                  key={s}
                  type="button"
                  className={layer.mosaicShape === s ? 'active' : ''}
                  onClick={() => set((l) => ({ ...l, mosaicShape: s }), true)}
                >
                  {SHAPE_NAMES[s]}
                </button>
              ))}
            </div>
          )}
          <>
            {layer.effect === 'blur' && (
              <ParamSlider
                label="Blur"
                value={blurSize.to(layer.size)}
                min={0}
                max={100}
                defaultValue={blurSize.to(CENSOR_DEFAULT_SIZES.blur)}
                format={(v) => `${(blurOf(layer, blurSize.from(v)) * 100).toFixed(1)}%`}
                onChange={(v) => set((l) => ({ ...l, size: blurSize.from(v) }))}
              />
            )}
            {layer.effect === 'blur' && layer.size < CENSOR_SIZE_MIN * 0.999 && <Note>A blur this light leaves what is underneath recognisable. Raise Blur for a cover that hides it.</Note>}
            {!LIGHT_LOOKS.includes(layer.effect) && layer.effect !== 'wash' && layer.effect !== 'blur' && <ParamSlider
              label="Effect size"
              value={effectSize.to(layer.size)}
              min={0}
              max={100}
              defaultValue={effectSize.to(CENSOR_DEFAULT_SIZES[layer.effect])}
              format={(v) => `${(effectSize.from(v) * 100).toFixed(1)}%`}
              onChange={(v) => set((l) => ({ ...l, size: effectSize.from(v) }))}
            />}
            {stripe && (
              <ParamSlider
                label="Bend"
                value={stripe.bend ?? 0}
                min={-100}
                max={100}
                defaultValue={0}
                format={formatPlain}
                onChange={(v) => set((l) => ({ ...l, shapes: l.shapes.map((s) => (s.id === stripe.id ? { ...s, bend: v } : s)) }))}
              />
            )}
            {layer.shapes.length > 0 && (
              <ParamSlider
                label="Edge softness"
                value={layer.softness}
                min={0}
                max={100}
                defaultValue={censorSoftness(layer)}
                format={formatPlain}
                onChange={(v) => set((l) => ({ ...l, softness: v }))}
              />
            )}
            <ParamSlider
              label="Strength"
              value={layer.strength}
              min={0}
              max={100}
              defaultValue={100}
              format={(v) => `${Math.round(v)}`}
              onChange={(v) => set((l) => ({ ...l, strength: v }))}
            />
            {layer.strength < 100 && <Note>Below 100 some of what is underneath shows through. Keep Strength at 100 for a cover that hides it.</Note>}
            {layer.effect === 'mosaic' && (
              <ParamSlider
                label="Glass colour"
                value={layer.glassColour}
                min={0}
                max={100}
                defaultValue={DEFAULT_GLASS_COLOUR}
                format={(v) => `${Math.round(v)}`}
                onChange={(v) => set((l) => ({ ...l, glassColour: v }))}
              />
            )}
            {(layer.effect === 'halftone' || layer.effect === 'hatching') && (
              <ParamSlider
                label="Contrast"
                value={layer.contrast}
                min={0}
                max={100}
                defaultValue={layer.effect === 'hatching' ? DEFAULT_HATCHING_CONTRAST : DEFAULT_HALFTONE_CONTRAST}
                format={(v) => `${Math.round(v)}`}
                onChange={(v) => set((l) => ({ ...l, contrast: v }))}
              />
            )}
            {layer.effect === 'hatching' && (
              <ParamSlider
                label="Keep colour"
                value={layer.keepColour}
                min={0}
                max={100}
                defaultValue={DEFAULT_KEEP_COLOUR}
                format={(v) => `${Math.round(v)}`}
                onChange={(v) => set((l) => ({ ...l, keepColour: v }))}
              />
            )}
            <div className="button-row">
              {layer.effect !== 'blur' && layer.effect !== 'wash' && !LIGHT_LOOKS.includes(layer.effect) && (
                <button
                  type="button"
                  className="text"
                  onClick={() => set((l) => ({ ...l, seed: newCensorSeed() }), true)}
                  title="The same effect laid out anew"
                >
                  New pattern
                </button>
              )}
              {(['ellipse', 'rect', 'stripe'] as const).map((k) => (
                <button
                  key={k}
                  type="button"
                  className="text"
                  disabled={layer.shapes.length >= MAX_CENSOR_SHAPES}
                  onClick={() => props.onAddShape(k)}
                  title={layer.shapes.length >= MAX_CENSOR_SHAPES ? `Up to ${MAX_CENSOR_SHAPES} shapes on a layer` : 'Put one in the middle of the view'}
                >
                  + {TOOL_NAMES[k]}
                </button>
              ))}
              {layer.shapes.some((x) => x.id === props.shapeId) && (
                <button type="button" className="text" onClick={() => props.shapeId && props.onRemoveShape(props.shapeId)} title="Remove the selected shape (Delete)">
                  Remove shape
                </button>
              )}
            </div>
          </>

          <div className="segmented mask-tools" role="group" aria-label="Tool">
            {(['ellipse', 'rect', 'stripe', 'paint', 'erase'] as const).map((t) => (
              <button key={t} type="button" className={tool === t ? 'active' : ''} onClick={() => onTool(t)} title={TOOL_TITLES[t]}>
                {TOOL_NAMES[t]}
              </button>
            ))}
          </div>
          <ParamSlider
            label="Brush size"
            value={censorBrushSize.to(brush.radius)}
            min={0}
            max={100}
            defaultValue={censorBrushSize.to(DEFAULT_CENSOR_BRUSH.radius)}
            format={(v) => `${(censorBrushSize.from(v) * 200).toFixed(1)}%`}
            onChange={(v) => onBrush({ ...brush, radius: censorBrushSize.from(v) })}
          />
          {
            <ParamSlider
              label="Hardness"
              value={brush.hardness}
              min={0}
              max={100}
              defaultValue={DEFAULT_CENSOR_BRUSH.hardness}
              format={(v) => `${Math.round(v)}`}
              onChange={(v) => onBrush({ ...brush, hardness: v })}
            />
          }
          <ParamSlider
            label="Smoothing"
            value={brush.smoothing}
            min={0}
            max={100}
            defaultValue={DEFAULT_CENSOR_BRUSH.smoothing}
            format={(v) => `${Math.round(v)}`}
            onChange={(v) => onBrush({ ...brush, smoothing: v })}
          />

          {!LIGHT_LOOKS.includes(layer.effect) && (
            <div className="censor-colour">
              <div className="censor-colour-row">
                <span className="censor-colour-label">Colour</span>
                <button
                  type="button"
                  className={`chip${brush.colour == null ? ' active' : ''}`}
                  onClick={() => pickColour(null)}
                  title="The area’s own colours"
                >
                  Auto
                </button>
                <input
                  type="color"
                  aria-label="Brush colour"
                  value={brush.colour ?? '#c8a088'}
                  onChange={(e) => onBrush({ ...brush, colour: e.target.value.toLowerCase() })}
                  onBlur={(e) => brush.colour && pickColour(e.target.value.toLowerCase())}
                />
                <input
                  className="censor-hex"
                  aria-label="Colour as hex"
                  spellCheck={false}
                  value={hexText ?? brush.colour ?? ''}
                  placeholder="#rrggbb"
                  onChange={(e) => {
                    const v = e.target.value.trim();
                    setHexText(v);
                    const c = v.startsWith('#') ? v : `#${v}`;
                    if (parseColour(c)) onBrush({ ...brush, colour: c.toLowerCase() });
                  }}
                  onBlur={() => {
                    setHexText(null);
                    if (brush.colour) pickColour(brush.colour);
                  }}
                />
                <button
                  type="button"
                  className={`text${tool === 'pick' ? ' active' : ''}`}
                  onClick={() => onTool(tool === 'pick' ? 'paint' : 'pick')}
                  title={TOOL_TITLES.pick}
                >
                  Pick
                </button>
              </div>
              {recent.length > 0 && (
                <div className="censor-recent" role="group" aria-label="Recent colours">
                  {recent.map((c) => (
                    <button
                      key={c}
                      type="button"
                      className={`censor-swatch${brush.colour === c ? ' active' : ''}`}
                      style={{ background: c }}
                      title={c}
                      aria-label={c}
                      onClick={() => pickColour(c)}
                    />
                  ))}
                </div>
              )}
              {brush.colour && (
                <ParamSlider
                  label="Colour mix"
                  value={brush.colourMix}
                  min={0}
                  max={100}
                  defaultValue={100}
                  format={(v) => `${Math.round(v)}`}
                  onChange={(v) => onBrush({ ...brush, colourMix: v })}
                />
              )}
            </div>
          )}

          <div className="button-row">
            <button
              type="button"
              className="text"
              onClick={() => props.onUndoStroke(layer.id)}
              disabled={layer.strokes.length === 0}
              title="Ctrl/⌘ Z"
            >
              Undo stroke
            </button>
            <button type="button" className="text" onClick={() => props.onClear(layer.id)} disabled={layer.strokes.length === 0 && layer.shapes.length === 0}>
              Clear
            </button>
          </div>
          {layer.strokes.length >= MAX_CENSOR_STROKES && <Note>That is the most strokes a layer takes; add another layer to paint more.</Note>}
          <Note>
            Drag a shape by its middle, pull its dots to size it and its round knob to turn it (Shift: steps of 15°). A stripe’s square bends it; widen one over the photo’s side and it fades in from there like a gradient. Brush settings and colour apply to
            new strokes. O, R and S draw shapes, P paints, E erases, [ and ] change the brush size, I picks a colour, M shows the cover; a pen’s pressure
            changes the brush size. Zoom (double-click or Z) for edges; Space pans.
          </Note>
        </>
      )}
    </div>
  );
}

const degrees = (v: number) => `${Math.round(v)}°`;
const percent = (v: number) => `${Math.round(v)}%`;

/** The light leak a cover is made of: its place and size follow the cover. */
function LeakLook({ leak, alongStripe, onChange }: { leak: FilmLeak; alongStripe: boolean; onChange: (f: (l: FilmLeak) => FilmLeak, force?: boolean) => void }) {
  return (
    <>
      <div className="leak-gen-row">
        <select
          aria-label="Light leak type"
          value={leak.type}
          onChange={(e) => onChange((l) => ({ ...censorLeak(e.target.value as FilmLeakType, l.seed), palette: l.palette, angle: l.angle }), true)}
        >
          {CENSOR_LEAKS.map((t) => (
            <option key={t} value={t}>
              {FILM_LEAK_LABELS[t]}
            </option>
          ))}
        </select>
        <select aria-label="Light leak colours" value={leak.palette} onChange={(e) => onChange((l) => ({ ...l, palette: e.target.value as FilmPalette }), true)}>
          {FILM_PALETTES.map((p) => (
            <option key={p} value={p}>
              {FILM_PALETTE_LABELS[p]}
            </option>
          ))}
        </select>
        <span className="leak-swatch" style={{ background: filmPaletteCss(leak.palette) }} />
      </div>
      <div className="button-row">
        <button type="button" onClick={() => onChange(() => censorLeak(), true)} title="Another leak, of any type">
          <DiceIcon /> Random
        </button>
        <button type="button" onClick={() => onChange((l) => newVariation(l, Math.random()), true)} title="The same type and colours, drawn anew">
          New variation
        </button>
      </div>
      {!alongStripe && <ParamSlider label="Rotation" value={leak.angle} min={-180} max={180} defaultValue={0} format={degrees} onChange={(v) => onChange((l) => ({ ...l, angle: v }))} />}
      <ParamSlider label="Brightness" value={leak.intensity} min={0} max={100} defaultValue={90} format={percent} onChange={(v) => onChange((l) => ({ ...l, intensity: v }))} />
      <ParamSlider label="Softness" value={leak.softness} min={0} max={100} defaultValue={50} format={formatPlain} onChange={(v) => onChange((l) => ({ ...l, softness: v }))} />
      <ParamSlider label="Texture" value={leak.texture} min={0} max={100} defaultValue={65} format={formatPlain} onChange={(v) => onChange((l) => ({ ...l, texture: v }))} />
    </>
  );
}

/** The lens flare a cover is made of: its light (or its ghost) lies on the cover. */
function FlareLook({ flare, onChange }: { flare: LensFlare; onChange: (f: (l: LensFlare) => LensFlare, force?: boolean) => void }) {
  return (
    <>
      <div className="leak-gen-row">
        <select
          aria-label="Lens flare type"
          value={flare.type}
          onChange={(e) => onChange((f) => ({ ...censorFlare(e.target.value as FlareType, f.seed), hue: f.hue, tint: f.tint, angle: f.angle }), true)}
        >
          {CENSOR_FLARES.map((t) => (
            <option key={t} value={t}>
              {FLARE_LABELS[t]}
            </option>
          ))}
        </select>
        <button type="button" onClick={() => onChange(() => censorFlare(), true)} title="Another flare, of any type">
          <DiceIcon /> Random
        </button>
        <button type="button" onClick={() => onChange((f) => newFlareVariation(f, Math.random()), true)} title="The same type, drawn anew">
          New variation
        </button>
      </div>
      {flareHasDirection(flare.type) && (
        <ParamSlider label="Direction" value={flare.angle} min={-180} max={180} defaultValue={0} format={degrees} onChange={(v) => onChange((f) => ({ ...f, angle: v }))} />
      )}
      <ParamSlider label="Brightness" value={flare.intensity} min={0} max={100} defaultValue={FLARE_DEFAULT_INTENSITY} format={percent} onChange={(v) => onChange((f) => ({ ...f, intensity: v }))} />
      <ParamSlider label="Softness" value={flare.softness} min={0} max={100} defaultValue={FLARE_DEFAULT_SOFTNESS} format={formatPlain} onChange={(v) => onChange((f) => ({ ...f, softness: v }))} />
      <ParamSlider label="Colour" value={flare.hue} min={0} max={360} defaultValue={30} format={hueName} trackGradient={HUE_TRACK} onChange={(v) => onChange((f) => ({ ...f, hue: v, tint: f.tint || 60 }))} />
      <ParamSlider label="Colour mix" value={flare.tint} min={0} max={100} defaultValue={0} format={formatPlain} onChange={(v) => onChange((f) => ({ ...f, tint: v }))} />
    </>
  );
}
