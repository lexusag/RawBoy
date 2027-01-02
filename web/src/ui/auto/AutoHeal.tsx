import { useEffect, useRef, useState } from 'react';
import { HEAL_RADIUS_MAX, HEAL_RADIUS_MIN, newHealSpot } from '../../engine/develop/HealSpots';
import type { LensTransform } from '../../engine/lens/LensTransform';
import type { SessionState } from '../../engine/session/PhotoSession';
import { shortcutKey } from '../common/shortcutKey';
import { isTabShown } from '../common/tabs';
import { HealOverlay } from '../pro/HealOverlay';
import { checkViewCode, defaultHealBrush, HealPanel, healSize, rememberHealRadius, type HealBrush, type HealPinVisibility, type RetouchCheckMode } from '../pro/HealPanel';
import { healSpotsIn, type AutoPhoto, type AutoStore } from './AutoStore';

/** The brush as last set: kept until the page is closed, also while the grid shows. Its size is the one Pro's brush shares. */
let sessionBrush: HealBrush | null = null;

const isTyping = (t: EventTarget | null) =>
  t instanceof HTMLTextAreaElement || t instanceof HTMLSelectElement || (t instanceof HTMLInputElement && t.type !== 'range' && t.type !== 'checkbox');

const clamp = (v: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, v));

/**
 * Auto's healing brush: Pro's tool (its panel, overlay and keys) on the open photo of the batch. The strokes belong to
 * the photo, whatever look or preset develops it (see AutoPhoto.healSpots). [usable]: the photo is decoded and
 * nothing is being exported.
 */
export function useAutoHeal(store: AutoStore, photo: AutoPhoto | undefined, usable: boolean) {
  const id = photo?.id;
  const [wanted, setOpen] = useState(false);
  const open = wanted && usable;
  const [brush, setBrushState] = useState<HealBrush>(() => sessionBrush ?? defaultHealBrush());
  const setBrush = (b: HealBrush) => {
    sessionBrush = { ...b, pickedSource: null }; // a sampled point is a place on this photo
    setBrushState(b);
  };
  const [selected, setSelected] = useState<string | null>(null);
  const [pins, setPins] = useState<HealPinVisibility>('auto');
  const [check, setCheck] = useState<RetouchCheckMode>('off');
  const [sensitivity, setSensitivity] = useState(55);
  /** \ shows the photo as it was before healing. */
  const [unhealed, setUnhealed] = useState(false);
  const [spaceHeld, setSpaceHeld] = useState(false);
  const [altHeld, setAltHeld] = useState(false);
  /** The pointer over the photo (device pixels), where Z zooms in. */
  const pointer = useRef<[number, number] | null>(null);

  const spots = photo ? healSpotsIn(photo) : [];
  const selectedId = spots.some((s) => s.id === selected) ? selected : null;

  useEffect(() => {
    setOpen(false);
    setSelected(null);
    setBrushState((b) => (b.pickedSource ? { ...b, pickedSource: null } : b));
  }, [id]);
  useEffect(() => {
    if (open) {
      setBrushState((b) => ({ ...b, radius: defaultHealBrush().radius })); // the size last chosen, in Pro too
      return;
    }
    store.flushHeal();
    setCheck('off');
    setUnhealed(false);
    setSpaceHeld(false);
    setAltHeld(false);
  }, [open, store]);

  // Pro's keys: [ ] size, Shift+[ ] feather, 1/2 mode, H pins, V spots, \ before healing, Z 100%, Alt source, Delete,
  // Space pans. Esc lets go of the selected stroke first, then, like Enter and B, puts the brush down.
  const keyState = useRef({ id, spots, selectedId, brush, pins, setBrush });
  keyState.current = { id, spots, selectedId, brush, pins, setBrush };
  useEffect(() => {
    if (!open) return;
    const down = (e: KeyboardEvent) => {
      if (e.key === 'Alt') {
        setAltHeld(true);
        return;
      }
      const k = keyState.current;
      if (!k.id || !isTabShown('auto') || isTyping(e.target) || e.metaKey || e.ctrlKey || e.altKey || document.querySelector('.dialog')) return;
      // With Shift, Latin layouts give { and } for the bracket keys: match those by the physical key.
      const key = e.shiftKey && (e.code === 'BracketLeft' || e.code === 'BracketRight') ? (e.code === 'BracketLeft' ? '[' : ']') : shortcutKey(e);
      const spot = k.spots.find((s) => s.id === k.selectedId) ?? null;
      const once = !e.shiftKey && !e.repeat;
      if (key === ' ') {
        setSpaceHeld(true);
      } else if ((key === '[' || key === ']') && e.shiftKey) {
        const feather = clamp((spot ?? k.brush).feather + (key === ']' ? 10 : -10), 0, 100);
        k.setBrush({ ...k.brush, feather });
        if (spot) store.updateHeal(k.id, spot.id, (s) => ({ ...s, feather }));
      } else if (key === '[' || key === ']') {
        const size = clamp(healSize.to((spot ?? k.brush).radius) + (key === ']' ? 5 : -5), 0, 100);
        const radius = clamp(healSize.from(size), HEAL_RADIUS_MIN, HEAL_RADIUS_MAX);
        rememberHealRadius(radius);
        k.setBrush({ ...k.brush, radius });
        if (spot) store.updateHeal(k.id, spot.id, (s) => ({ ...s, radius }));
      } else if (once && (key === '1' || key === '2')) {
        const mode = key === '1' ? 'heal' : 'clone';
        k.setBrush({ ...k.brush, mode, chooseSource: mode === 'clone' || k.brush.chooseSource });
        if (spot) store.updateHeal(k.id, spot.id, (s) => ({ ...s, mode }), true);
      } else if (once && key === 'h') {
        setPins(k.pins === 'auto' ? 'always' : k.pins === 'always' ? 'hidden' : 'auto');
      } else if (once && key === 'v') {
        setCheck((c) => (c === 'spots' ? 'off' : 'spots'));
      } else if (once && key === '\\') {
        setUnhealed((u) => !u);
      } else if (once && key === 'z') {
        if (store.session.state.zoomCenter) store.session.exitZoom();
        else {
          // At the pointer, or the middle when it is off the photo (as after clicking Heal).
          if (pointer.current) store.toggleZoom(...pointer.current);
          if (!store.session.state.zoomCenter) store.toggleZoom(...store.session.viewCentre);
        }
      } else if (e.key === 'Escape') {
        if (spot) setSelected(null);
        else setOpen(false);
      } else if (once && (key === 'b' || (e.key === 'Enter' && !(e.target instanceof HTMLButtonElement)))) {
        setOpen(false);
      } else if ((e.key === 'Delete' || e.key === 'Backspace') && spot) {
        store.removeHeal(k.id, spot.id);
      } else {
        return;
      }
      e.preventDefault();
    };
    const release = () => {
      setSpaceHeld(false);
      setAltHeld(false);
    };
    const up = (e: KeyboardEvent) => {
      if (e.key === ' ') setSpaceHeld(false);
      if (e.key === 'Alt') setAltHeld(false);
    };
    window.addEventListener('keydown', down);
    window.addEventListener('keyup', up);
    window.addEventListener('blur', release);
    return () => {
      window.removeEventListener('keydown', down);
      window.removeEventListener('keyup', up);
      window.removeEventListener('blur', release);
    };
  }, [open, store]);

  /** The strokes over the photo, in the geometry [lens] of the view with a frame of [frame] CSS pixels. */
  const overlay = (lens: LensTransform, session: SessionState, frame: number) => id && open && !unhealed && (
    <HealOverlay
      lens={lens}
      spots={spots}
      selectedId={selectedId}
      resolvedSources={session.resolvedHealSources}
      radius={brush.radius}
      chooseSource={brush.chooseSource}
      sourceOffset={brush.offset}
      pickedSource={brush.pickedSource}
      pinVisibility={pins}
      frame={frame}
      zoomFrame={frame}
      zoomCenter={session.zoomCenter}
      zoomScale={session.zoomScale}
      passThrough={spaceHeld}
      altHeld={altHeld}
      onSelect={setSelected}
      onPickSource={(x, y) => {
        setBrush({ ...brush, chooseSource: true });
        setBrushState({ ...brush, chooseSource: true, pickedSource: [x, y] });
        store.showMessage('Source sampled: click or paint to heal or clone from here');
      }}
      onAdd={(x, y, source) => {
        const spot = newHealSpot(x, y, brush.radius, source, brush.feather, brush.opacity, brush.mode);
        if (!store.addHeal(id, spot)) return null;
        if (source && brush.pickedSource) setBrush({ ...brush, offset: [source[0] - x, source[1] - y], pickedSource: null });
        setSelected(spot.id);
        return spot.id;
      }}
      onExtend={(spotId, x, y) => store.extendHeal(id, spotId, [x, y])}
      onEnd={store.flushHeal}
      onCancelAdd={() => store.cancelHeal(id)}
      onSource={(spotId, x, y) => {
        const spot = spots.find((s) => s.id === spotId);
        if (spot) setBrush({ ...brush, offset: [x - spot.x, y - spot.y], pickedSource: null });
        store.updateHeal(id, spotId, (s) => ({ ...s, source: [x, y] }));
      }}
      onMove={(spotId, dx, dy) =>
        store.updateHeal(id, spotId, (s) => ({
          ...s,
          x: clamp(s.x + dx, 0, 1),
          y: clamp(s.y + dy, 0, 1),
          path: s.path.map((v, i) => clamp(v + (i % 2 === 0 ? dx : dy), 0, 1)),
        }))}
    />
  );

  /** The tool's controls, in place of the side panel's. */
  const panel = (session: SessionState) => id && (
    <HealPanel
      spots={spots}
      selectedId={selectedId}
      brush={brush}
      resolvedSources={session.resolvedHealSources}
      pinVisibility={pins}
      checkMode={check}
      spotSensitivity={sensitivity}
      working={session.blemish.working}
      autoHint={null}
      onSelect={setSelected}
      onBrush={setBrush}
      onPinVisibility={setPins}
      onCheckMode={setCheck}
      onSpotSensitivity={setSensitivity}
      onUpdate={(spotId, change, force) => store.updateHeal(id, spotId, change, force)}
      onRemove={(spotId) => store.removeHeal(id, spotId)}
      onClear={() => store.clearHeal(id)}
      onDone={() => setOpen(false)}
    />
  );

  return {
    open,
    setOpen,
    /** \ is on: the photo shows as it was before healing. */
    unhealed: open && unhealed,
    /** The shader's view for finding spots (V), 0 for the photo itself. */
    checkView: open && !unhealed ? checkViewCode(check, sensitivity) : 0,
    onPointerAt: (p: [number, number] | null) => { pointer.current = p; },
    overlay,
    panel,
  };
}
