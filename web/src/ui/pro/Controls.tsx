import { Fragment, useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { PrimariesTrack, type PrimariesSlider } from '../../engine/color/PrimariesTrack';
import { WhiteBalance } from '../../engine/color/WhiteBalance';
import { anySide, CROP_ASPECTS, cropAspectLabel, cropOf, isFullCrop, type CropAspect, type ExtendSides } from '../../engine/develop/CropMath';
import { ExtendChips } from '../common/ExtendChips';
import { FILM_STOCKS } from '../../engine/auto/looks/FilmLooks';
import { LOOK_GROUP_LABELS, LOOK_GROUPS, lutGroup } from '../../engine/auto/looks/Look';
import { ANAMORPHIC_COLORS, TONE_MAPPERS, effectiveColorDenoise, type DevelopParams, type SliderKey } from '../../engine/develop/DevelopParams';
import { TAB_SECTIONS, sectionHasEdits, withSectionsEnabled } from '../../engine/develop/EditSections';
import type { LensInfo } from '../../engine/lens/LensInfo';
import type { LutEntry } from '../../engine/lut/LutData';
import { LutRepository } from '../../engine/lut/LutRepository';
import type { BlemishState, SessionState, SkinState } from '../../engine/session/PhotoSession';
import type { DepthMapData } from '../../worker/protocol';
import { pickFiles } from '../common/files';
import {
  INITIAL_WHEEL_STATE,
  ParamSlider,
  formatDegrees,
  formatEv,
  formatPlain,
  stepWheel,
  type WheelStepState,
  isTrackpadWheel,
} from '../common/ParamSlider';
import { useTabScroll } from '../common/useTabScroll';
import { CurvesPanel } from './CurvesPanel';
import { LensfunPanel } from './LensfunPanel';
import { AI_MODELS, type AiDenoiseModel } from '../../engine/retouch/AiDenoiser';
import type { AiDenoiseController } from './useAiDenoisePreview';
import type { LensfunStore } from './LensfunStore';
import { CONTROLS_TABS as TABS, type ControlsTab as Tab } from './ProStore';

interface Props {
  params: DevelopParams;
  defaults: DevelopParams;
  onChange: (p: DevelopParams) => void;
  lutLoading: boolean;
  onSelectLut: (id: string | null) => void;
  filmLoading: boolean;
  onToneMapper: (t: DevelopParams['toneMapper']) => void;
  onFilm: () => void;
  onSelectFilm: (id: string) => void;
  onStepFilm: (delta: number) => void;
  lens: LensInfo;
  lensfun: LensfunStore;
  skin: SkinState;
  blemish: BlemishState;
  /** Portrait retouch: its map is being made / there is one (none on a ready mask = no face to size it by). */
  retouch: { working: boolean; ready: boolean };
  /** Portrait blur's depth map (the file's, or estimated), or null when there is none yet. */
  depthMap?: DepthMapData | null;
  /** Where [depthMap] comes from (PhotoSession's `depth`). */
  depthSource?: SessionState['depth'];
  /** Focus depth picker armed: the next click on the photo sets depthFocus. */
  pickingDepth?: boolean;
  onPickDepth?: () => void;
  /** White balance picker armed: the next click on the photo sets temperature and tint. */
  pickingWhite: boolean;
  onPickWhite: () => void;
  /** Auto white balance armed: draggable extendable rectangle sets temperature and tint. */
  autoWb: boolean;
  onAutoWb: () => void;
  /** Reset white balance (temperature and tint) to as-shot defaults. */
  onResetWb: () => void;
  /** Lens tab: saves its settings as the lens preset for this lens. */
  onSaveLensPreset: (name: string) => void;
  /** Exposure- and shadows-aware auto denoise is active. */
  autoDenoise?: boolean;
  onToggleAutoDenoise?: () => void;
  /** Prototype AI denoise model switcher (Normal / RawNIND / NAFNet / DRUNet). */
  aiDenoise?: AiDenoiseController;
  /** Visual check aid active from Portrait Retouch (0 = off, -1 = skin mask, -2 = tone, -3 = colour). */
  portraitCheckView?: number;
  onPortraitCheckView?: (code: number) => void;
  /** The tab the user chose, kept by the store so it survives this panel leaving (Auto, Presets, a photo loading). */
  chosenTab: Tab;
  onTab: (tab: Tab) => void;
}

/** The editor's tabs Light, Color, Detail, LUTs, Lens (port of app-pro's Controls.kt). */
export function ControlsPanel({
  params, defaults, onChange, lutLoading, onSelectLut, filmLoading, onToneMapper, onFilm, onSelectFilm, onStepFilm,
  lens, lensfun, skin, blemish, retouch, depthMap = null, depthSource = 'none', pickingDepth = false, onPickDepth,
  pickingWhite, onPickWhite, autoWb, onAutoWb, onResetWb, onSaveLensPreset,
  autoDenoise = false, onToggleAutoDenoise, aiDenoise,
  portraitCheckView = 0, onPortraitCheckView, chosenTab, onTab: setTab,
}: Props) {
  // Film replaces the tone mapper and the user LUT (kept, but not rendered), so the LUTs tab hides while Film is on.
  const filmOn = params.film != null;
  const tab: Tab = filmOn && chosenTab === 'LUTs' ? 'Light' : chosenTab;
  const shownTabs = TABS.filter((t) => !(filmOn && t === 'LUTs'));
  const scroll = useTabScroll(tab);
  useEffect(() => {
    if (tab === 'LUTs') void LutRepository.rescan(); // pick up changes in the user's folder
  }, [tab]);

  const filmButtonRef = useRef<HTMLButtonElement | null>(null);
  const stockRef = useRef<HTMLLabelElement | null>(null);
  const wheelState = useRef<WheelStepState>(INITIAL_WHEEL_STATE);
  const wheelingStock = useRef(false);

  useEffect(() => {
    const button = filmButtonRef.current;
    const stock = stockRef.current;
    const elements: HTMLElement[] = [];
    if (button) elements.push(button);
    if (stock) elements.push(stock);
    if (elements.length === 0) return;

    const body = scroll.ref.current;
    let lastBodyScrollTop = body?.scrollTop ?? 0;
    let lastBodyScrollAt = -Infinity;

    const onBodyScroll = (e: Event) => {
      if (!body) return;
      const top = body.scrollTop;
      if (top !== lastBodyScrollTop) {
        lastBodyScrollTop = top;
        if (!wheelingStock.current) lastBodyScrollAt = e.timeStamp;
      }
    };

    const onWheel = (e: WheelEvent) => {
      if (isTrackpadWheel(e) && !e.altKey) return;
      const canScrollBody =
        body != null &&
        ((e.deltaY < 0 && body.scrollTop > 0) ||
          (e.deltaY > 0 && body.scrollTop + body.clientHeight < body.scrollHeight - 1));
      if (!wheelingStock.current && canScrollBody && e.timeStamp - lastBodyScrollAt < 200) return;
      wheelingStock.current = true;
      e.preventDefault();
      const res = stepWheel(wheelState.current, e);
      wheelState.current = res.state;
      if (res.steps !== 0) {
        onStepFilm(res.steps);
      }
    };
    const onLeave = () => {
      wheelingStock.current = false;
      wheelState.current = INITIAL_WHEEL_STATE;
    };

    body?.addEventListener('scroll', onBodyScroll, { passive: true });
    for (const el of elements) {
      el.addEventListener('wheel', onWheel, { passive: false });
      el.addEventListener('mouseleave', onLeave);
    }
    return () => {
      body?.removeEventListener('scroll', onBodyScroll);
      for (const el of elements) {
        el.removeEventListener('wheel', onWheel);
        el.removeEventListener('mouseleave', onLeave);
      }
    };
  }, [tab, filmOn, scroll.ref, onStepFilm]);

  const slider = (label: string, key: SliderKey, min: number, max: number, format?: (v: number) => string, def = defaults[key]) => (
    <ParamSlider key={key} label={label} value={params[key]} min={min} max={max} defaultValue={def} format={format} onChange={(v) => onChange({ ...params, [key]: v })} />
  );

  /** A primaries slider whose track shows the colour it gives at each position. */
  const primaries = (label: string, key: PrimariesSlider, min: number, max: number, format?: (v: number) => string) => (
    <ParamSlider
      key={key}
      label={label}
      value={params[key]}
      min={min}
      max={max}
      defaultValue={0}
      format={format}
      trackGradient={PrimariesTrack.colors(params, key, min, max).map((c) => `rgb(${c.map((v) => Math.round(v * 255)).join(' ')})`)}
      onChange={(v) => onChange({ ...params, [key]: v })}
    />
  );

  const anyPortraitRetouch =
    (params.retouchBlemishes ?? 0) > 0 ||
    (params.retouchSkinEven ?? 0) > 0 ||
    (params.retouchRedness ?? 0) > 0 ||
    (params.retouchUnderEye ?? 0) > 0 ||
    (params.retouchLines ?? 0) > 0 ||
    (params.retouchShine ?? 0) > 0 ||
    (params.portraitRetouch ?? 0) > 0;
  const skinNote = (active: boolean) => {
    if (!active) return null;
    if (skin.kind === 'computing') return 'Finding skin…';
    if (skin.kind === 'failed') return 'Skin detection failed';
    if (skin.kind === 'ready' && !skin.mask.hasSkin) return 'No skin found in this photo';
    return null;
  };
  // Skin retouch left the panel for the modular sliders, but older edits and Auto's looks still set it: it shows (as
  // legacy) while set. Auto spots / Auto bumps heal what the detector finds on each photo, so a Healing preset carries
  // them to every photo of the same face.
  const autoHeal = params.blemishRemoval > 0 || params.bumpRemoval > 0;
  const blemishNote =
    skinNote(autoHeal) ??
    (!autoHeal ? null : blemish.working ? 'Healing…' : blemish.healed === 1 ? '1 spot healed' : `${blemish.healed} spots healed`);
  const retouchNote =
    skinNote(anyPortraitRetouch || portraitCheckView === -1) ??
    (!anyPortraitRetouch ? null : retouch.working ? 'Analyzing portrait…' : skin.kind === 'ready' && !retouch.ready ? 'No face found to size the retouch by' : null);

  // A tab's edits can be switched off (values kept, the defaults render); the switch shows once the tab has edits.
  const tabSections = TAB_SECTIONS[tab] ?? [];
  const tabOff = tabSections.length > 0 && tabSections.every((s) => params.disabledSections?.includes(s));
  const tabEdited = tabSections.some((s) => sectionHasEdits(params, defaults, s));

  return (
    <div className="controls">
      <nav className="tabs small">
        {shownTabs.map((t) => (
          <button
            key={t}
            type="button"
            className={t === tab ? 'active' : ''}
            style={(TAB_SECTIONS[t] ?? []).every((s) => params.disabledSections?.includes(s)) ? { opacity: 0.55 } : undefined}
            onClick={() => setTab(t)}
          >
            {t}
          </button>
        ))}
      </nav>
      <div className={`controls-body${tabOff ? ' edits-off' : ''}`} ref={scroll.ref} onScroll={scroll.onScroll}>
        {tabEdited && (
          <label className="switch-row edits-switch" title={tabOff ? `${tab} edits are off: the values are kept` : `Switch ${tab} edits off to compare; the values are kept`}>
            <span>{tab} edits</span>
            <input type="checkbox" checked={!tabOff} onChange={(e) => onChange(withSectionsEnabled(params, tabSections, e.target.checked))} />
          </label>
        )}
        {tab === 'Light' && (
          <>
            <SectionLabel>Tone mapper</SectionLabel>
            <div className="chips">
              {TONE_MAPPERS.map((m) => (
                <button key={m.key} type="button" className={!params.film && m.key === params.toneMapper ? 'active' : ''} onClick={() => onToneMapper(m.key)}>
                  {m.label}
                </button>
              ))}
              <button
                ref={filmButtonRef}
                type="button"
                className={params.film ? 'active' : ''}
                onClick={onFilm}
                title="Film tone mapper (mouse wheel scrolls stocks)"
              >
                Film
              </button>
            </div>
            {params.film && (
              <>
                <label ref={stockRef} className="film-stock" title="Film stock (mouse wheel scrolls stocks)">
                  <span>Stock</span>
                  <select value={params.film} onChange={(e) => onSelectFilm(e.target.value)}>
                    {FILM_STOCKS.map((l) => (
                      <option key={l.id} value={l.id}>{l.name}</option>
                    ))}
                  </select>
                  {filmLoading && <span className="note">Loading…</span>}
                </label>
                {params.lut && <Note>Your LUT is off while Film is on; it returns with another tone mapper.</Note>}
                {slider('Film strength', 'filmAmount', 0, 100, formatPlain, 100)}
                {slider('Film grain', 'filmGrain', 0, 200, formatPlain, 75)}
                {slider('Halation', 'halation', 0, 200, formatPlain, 100)}
              </>
            )}
            {slider('Exposure', 'exposure', -5, 5, formatEv)}
            {slider('Contrast', 'contrast', -100, 100)}
            {slider('Luma contrast', 'lumaContrast', -100, 100)}
            {slider('Highlights', 'highlights', -100, 100)}
            {slider('Shadows', 'shadows', -100, 100)}
            {slider('Whites', 'whites', -100, 100)}
            {slider('Blacks', 'blacks', -100, 100)}
            <SectionLabel>Curves</SectionLabel>
            <CurvesPanel curves={params.curves} onChange={(curves) => onChange({ ...params, curves })} />
          </>
        )}
        {tab === 'Color' && (
          <>
            <div className="chips">
              <button type="button" className={pickingWhite ? 'active' : ''} onClick={onPickWhite}>
                {pickingWhite ? 'Click something neutral grey' : 'Pick white balance'}
              </button>
              <button type="button" className={autoWb ? 'active' : ''} onClick={onAutoWb}>
                Auto WB
              </button>
              <button
                type="button"
                onClick={onResetWb}
                disabled={params.temperature === defaults.temperature && params.tint === defaults.tint}
              >
                Reset WB
              </button>
            </div>
            <TemperatureSlider kelvin={params.temperature} defaultKelvin={defaults.temperature} onChange={(t) => onChange({ ...params, temperature: t })} />
            {slider('Tint', 'tint', -WhiteBalance.MAX_TINT, WhiteBalance.MAX_TINT)}
            {slider('Saturation', 'saturation', -100, 100)}
            <SectionLabel>RGB primaries</SectionLabel>
            {primaries('Red hue', 'redHue', -45, 45, formatDegrees)}
            {primaries('Red purity', 'redPurity', -200, 200)}
            {primaries('Green hue', 'greenHue', -45, 45, formatDegrees)}
            {primaries('Green purity', 'greenPurity', -200, 200)}
            {primaries('Blue hue', 'blueHue', -45, 45, formatDegrees)}
            {primaries('Blue purity', 'bluePurity', -200, 200)}
            {primaries('Tint hue', 'tintHue', -180, 180, formatDegrees)}
            {primaries('Tint purity', 'tintPurity', 0, 100, formatPlain)}
            <Note>Hue: red → yellow, green → cyan, blue → magenta for positive values.</Note>
          </>
        )}
        {tab === 'Detail' && (
          <>
            {aiDenoise && (
              <>
                <SectionLabel>Denoise engine</SectionLabel>
                <div className="chips">
                  {(['normal', 'rawnind', 'nafnet', 'drunet'] as AiDenoiseModel[]).map((m) => (
                    <button
                      key={m}
                      type="button"
                      className={aiDenoise.model === m ? 'active' : ''}
                      title={m === 'normal' ? 'Wavelet + shader denoise (default)' : AI_MODELS[m].hint}
                      onClick={() => aiDenoise.setModel(m)}
                    >
                      {m === 'normal' ? 'Normal' : AI_MODELS[m].label}
                    </button>
                  ))}
                </div>
                {aiDenoise.model !== 'normal' && (
                  <>
                    <div className="chips">
                      {([
                        ['after', 'After Auto', 'Run Wavelet/Auto denoise first, then AI on top'],
                        ['before', 'Before Auto', 'Run AI first, then Wavelet/Auto denoise on top'],
                        ['only', 'AI only', 'Run AI alone (bypasses Wavelet/Auto denoise)'],
                      ] as const).map(([id, label, tip]) => (
                        <button
                          key={id}
                          type="button"
                          className={aiDenoise.stack === id ? 'active' : ''}
                          title={tip}
                          onClick={() => aiDenoise.setStack(id)}
                        >
                          {label}
                        </button>
                      ))}
                    </div>
                    <ParamSlider
                      key="aiDenoiseStrength"
                      label="AI strength"
                      value={aiDenoise.strength}
                      min={0}
                      max={100}
                      defaultValue={100}
                      format={formatPlain}
                      onChange={aiDenoise.setStrength}
                    />
                    {AI_MODELS[aiDenoise.model].hasSigma && (
                      <ParamSlider
                        key="aiDenoiseSigma"
                        label="DRUNet σ"
                        value={aiDenoise.sigma}
                        min={1}
                        max={60}
                        defaultValue={15}
                        format={formatPlain}
                        onChange={aiDenoise.setSigma}
                      />
                    )}
                    <Note>
                      {aiDenoise.status.kind === 'running'
                        ? aiDenoise.status.provider === 'loading'
                          ? `Loading ${AI_MODELS[aiDenoise.model].label} model…`
                          : `${AI_MODELS[aiDenoise.model].label} (${aiDenoise.status.provider}) ${aiDenoise.status.target === 'detail' ? '100% tile' : 'preview'}: ${aiDenoise.status.done}/${aiDenoise.status.total} tiles…`
                        : aiDenoise.status.kind === 'ready'
                          ? `${AI_MODELS[aiDenoise.model].label} (${aiDenoise.status.provider}) ${aiDenoise.status.target === 'detail' ? '100% tile' : 'preview'}: ${(aiDenoise.status.elapsedMs / 1000).toFixed(2)} s (${aiDenoise.status.tiles} tiles${aiDenoise.status.cached ? ', cached' : ''})`
                          : aiDenoise.status.kind === 'error'
                            ? `AI denoise error: ${aiDenoise.status.message} (run web/scripts/fetch-denoise-models.sh if models are missing)`
                            : AI_MODELS[aiDenoise.model].hint}
                    </Note>
                  </>
                )}
              </>
            )}
            {/* Colour denoise follows luma until set (edits and presets from before the split); moving luma pins it. */}
            <div className="slider-with-action">
              <ParamSlider
                key="denoise"
                label="Luma denoise"
                value={params.denoise}
                min={0}
                max={100}
                defaultValue={defaults.denoise}
                format={formatPlain}
                onChange={(v) => onChange({ ...params, denoise: v, colorDenoise: effectiveColorDenoise(params) })}
              />
              {onToggleAutoDenoise && (
                <button
                  type="button"
                  className={`slider-action${autoDenoise ? ' active' : ''}`}
                  aria-pressed={autoDenoise}
                  disabled={defaults.displaySource}
                  title={defaults.displaySource ? 'Auto denoise is for RAW files' : 'Auto denoise (follows Exposure and Shadows)'}
                  onClick={onToggleAutoDenoise}
                >
                  Auto
                </button>
              )}
            </div>
            <ParamSlider
              key="colorDenoise"
              label="Color denoise"
              value={effectiveColorDenoise(params)}
              min={0}
              max={100}
              defaultValue={effectiveColorDenoise(defaults)}
              format={formatPlain}
              onChange={(v) => onChange({ ...params, colorDenoise: v })}
            />
            {slider('Sharpening', 'sharpening', 0, 100, formatPlain)}
            {slider('Local contrast', 'localContrast', -100, 100)}
            {slider('High-pass contrast', 'highpassContrast', -100, 100)}
            {params.skinRetouch > 0 && slider('Skin retouch (legacy)', 'skinRetouch', 0, 100, formatPlain)}
            {params.skinRetouch > 0 && skinNote(true) && <Note>{skinNote(true)}</Note>}
            <SectionLabel>Auto healing</SectionLabel>
            {slider('Auto spots', 'blemishRemoval', 0, 100, formatPlain)}
            {slider('Auto bumps', 'bumpRemoval', 0, 100, formatPlain)}
            {blemishNote && <Note>{blemishNote}</Note>}
            <SectionLabel>Portrait retouch</SectionLabel>
            {onPortraitCheckView && (
              <div className="chips">
                <button
                  type="button"
                  className={portraitCheckView === -1 ? 'active' : ''}
                  onClick={() => onPortraitCheckView(portraitCheckView === -1 ? 0 : -1)}
                  title="Overlay detected skin mask in red"
                >
                  Skin mask
                </button>
                <button
                  type="button"
                  className={portraitCheckView === -2 ? 'active' : ''}
                  onClick={() => onPortraitCheckView(portraitCheckView === -2 ? 0 : -2)}
                  title="High-contrast luminance check view for spotting blotchy tone"
                >
                  Tone check
                </button>
                <button
                  type="button"
                  className={portraitCheckView === -3 ? 'active' : ''}
                  onClick={() => onPortraitCheckView(portraitCheckView === -3 ? 0 : -3)}
                  title="Amplified colour check view for spotting redness and colour casts"
                >
                  Colour check
                </button>
              </div>
            )}
            {slider('Blemishes', 'retouchBlemishes', 0, 100, formatPlain)}
            {slider('Skin even', 'retouchSkinEven', 0, 100, formatPlain)}
            {slider('Redness', 'retouchRedness', 0, 100, formatPlain)}
            {slider('Under-eyes', 'retouchUnderEye', 0, 100, formatPlain)}
            {slider('Lines', 'retouchLines', 0, 100, formatPlain)}
            {slider('Shine', 'retouchShine', 0, 100, formatPlain)}
            {(params.portraitRetouch ?? 0) > 0 && slider('Portrait (legacy)', 'portraitRetouch', 0, 100, formatPlain)}
            {retouchNote && <Note>{retouchNote}</Note>}
            <DepthBlurSliders
              params={params}
              defaults={defaults}
              onChange={onChange}
              depthMap={depthMap}
              depthSource={depthSource}
              pickingDepth={pickingDepth}
              onPickDepth={onPickDepth}
            />
            {slider('Bloom', 'bloom', 0, 100, formatPlain)}
            <AnamorphicSliders params={params} defaults={defaults} onChange={onChange} />
            <GrainSliders params={params} defaults={defaults} onChange={onChange} />
            <Note>Denoise and grain are sized in full-resolution pixels: judge them in the 100% view (double-click the photo).</Note>
          </>
        )}
        {tab === 'LUTs' && <LutPanel params={params} loading={lutLoading} onChange={onChange} onSelect={onSelectLut} />}
        {tab === 'Lens' && (
          <>
            <SectionLabel>Lens profile</SectionLabel>
            <div>{lens.lensName.trim() || 'Unknown lens'}</div>
            <Note>
              {lens.lensfunLabel
                ? `Lensfun: ${lens.lensfunLabel}`
                : lens.profileSummary ? `Embedded in file: ${lens.profileSummary}` : 'No lens correction data in this file'}
            </Note>
            <label className="switch-row">
              <span>{lens.lensfunLabel ? 'Use Lensfun / embedded profile' : 'Use embedded profile'}</span>
              <input
                type="checkbox"
                checked={params.lensProfile && lens.hasProfile}
                disabled={!lens.hasProfile}
                onChange={(e) => onChange({ ...params, lensProfile: e.target.checked })}
              />
            </label>
            <LensfunPanel store={lensfun} params={params} onChange={onChange} hasFileProfile={lens.lensfunLabel != null && lens.profileSummary != null && lens.profileSummary !== ''} />
            <SectionLabel>Manual</SectionLabel>
            {slider('Distortion', 'lensDistortion', -100, 100)}
            {slider('Horizontal distortion', 'lensAnamorphic', -100, 100)}
            {slider('Crop', 'lensCrop', -100, 100)}
            <FisheyeSliders params={params} defaults={defaults} onChange={onChange} lens={lens} />
            {slider('Vignetting', 'vignetteAmount', -100, 100)}
            {slider('Vignette radius', 'vignetteMidpoint', 0, 100, formatPlain)}
            <Note>At Crop 0, distortion crops automatically so no empty edges show; negative shows the curved edges, positive crops tighter.</Note>
            <SectionLabel>Chromatic aberration</SectionLabel>
            {slider('Red/Cyan', 'caRed', -100, 100)}
            {slider('Blue/Yellow', 'caBlue', -100, 100)}
            <Note>Line up the colour fringes on edges near the corners, in the 100% view (double-click the photo).</Note>
            <SectionLabel>Lens preset</SectionLabel>
            <LensPresetSave key={lens.lensName} lensName={lens.lensName} onSave={onSaveLensPreset} />
          </>
        )}
      </div>
    </div>
  );
}

function LutPanel({ params, loading, onChange, onSelect }: { params: DevelopParams; loading: boolean; onChange: (p: DevelopParams) => void; onSelect: (id: string | null) => void }) {
  const lib = useSyncExternalStore(LutRepository.subscribe, LutRepository.library);
  const row = (name: string, id: string | null) => (
    <label key={id ?? 'none'} className="lut-row">
      <input type="radio" name="lut" checked={params.lut === id} onChange={() => onSelect(id)} />
      <span>{name}</span>
      {loading && params.lut === id && id != null && <span className="spinner small" />}
    </label>
  );
  const canPickFolder = 'showDirectoryPicker' in window;
  return (
    <>
      {params.lut != null && (
        <ParamSlider label="Strength" value={params.lutAmount} min={0} max={100} defaultValue={100} format={formatPlain} onChange={(v) => onChange({ ...params, lutAmount: v })} />
      )}
      {row('No LUT', null)}
      {LOOK_GROUPS.map((group) => {
        const list = lib.bundled.filter((e) => lutGroup(e.id) === group);
        return list.length === 0 ? null : (
          <Fragment key={group}>
            <SectionLabel>Included · {LOOK_GROUP_LABELS[group]}</SectionLabel>
            {list.map((e: LutEntry) => row(e.name, e.id))}
          </Fragment>
        );
      })}
      <SectionLabel>Your LUTs{lib.folder ? ` · ${lib.folder}` : ''}</SectionLabel>
      {lib.user.length === 0 && <Note>Add your own .cube and HaldCLUT .png files.</Note>}
      {lib.user.map((e: LutEntry) => row(e.name, e.id))}
      <div className="button-row">
        <button type="button" onClick={async () => LutRepository.addFiles(await pickFiles(true, '.cube,.png'))}>
          Add files
        </button>
        {canPickFolder && (
          <button type="button" onClick={() => LutRepository.chooseFolder().catch(() => undefined)}>
            {lib.folder ? 'Change folder' : 'Choose folder'}
          </button>
        )}
      </div>
    </>
  );
}

/** Log-scaled Kelvin slider: equal travel per ratio of temperature. */
function TemperatureSlider({ kelvin, defaultKelvin, onChange }: { kelvin: number; defaultKelvin: number; onChange: (k: number) => void }) {
  const min = WhiteBalance.MIN_KELVIN;
  const max = WhiteBalance.MAX_KELVIN;
  const ratio = Math.log(max / min);
  const toPosition = (k: number) => Math.log(Math.min(max, Math.max(min, k)) / min) / ratio;
  const fromPosition = (t: number) => min * (max / min) ** t;
  return (
    <ParamSlider
      label="Temperature"
      value={toPosition(kelvin)}
      min={0}
      max={1}
      defaultValue={toPosition(defaultKelvin)}
      format={(t) => `${Math.round(fromPosition(t) / 10) * 10} K`}
      onChange={(t) => onChange(t === toPosition(defaultKelvin) ? defaultKelvin : fromPosition(t))}
    />
  );
}

interface GeometryProps {
  params: DevelopParams;
  onChange: (p: DevelopParams) => void;
  onRotate: (q: number) => void;
  onFlip: (vertical: boolean) => void;
  aspect: CropAspect;
  portrait: boolean;
  onAspect: (aspect: CropAspect, portrait: boolean) => void;
  /** Extend: the sides the crop may reach past; the new canvas is filled from the picture's edges. */
  sides: ExtendSides;
  onSides: (sides: ExtendSides) => void;
  onResetCrop: () => void;
  onDone: () => void;
}

/**
 * Rotate in 90 degree steps, flip, straighten the horizon, correct perspective (both auto-cropped) and crop, optionally to a fixed aspect ratio.
 */
export function GeometryPanel({ params, onChange, onRotate, onFlip, aspect, portrait, onAspect, sides, onSides, onResetCrop, onDone }: GeometryProps) {
  return (
    <div className="controls geometry">
      <div className="geometry-head">
        <strong>Crop &amp; rotate</strong>
        <span>
          <button type="button" className="text" onClick={onResetCrop} disabled={isFullCrop(cropOf(params)) && aspect === 'free' && !anySide(sides)}>
            Reset crop
          </button>
          <button type="button" className="text" onClick={onDone}>
            Done
          </button>
        </span>
      </div>
      <div className="button-row">
        <button type="button" onClick={() => onRotate(-1)}>↺ Left</button>
        <button type="button" onClick={() => onRotate(1)}>Right ↻</button>
        <button type="button" onClick={() => onFlip(false)} title="Flip horizontally (mirror left-right)">⇆ Flip</button>
        <button type="button" onClick={() => onFlip(true)} title="Flip vertically (mirror top-bottom)">⇅ Flip</button>
        <button type="button" onClick={() => onAspect(aspect, !portrait)} disabled={aspect === 'free' || aspect === '1:1'}>
          {portrait ? 'Portrait' : 'Landscape'}
        </button>
      </div>
      <div className="chips">
        {CROP_ASPECTS.map((a) => (
          <button key={a} type="button" className={a === aspect ? 'active' : ''} onClick={() => onAspect(a, portrait)}>
            {cropAspectLabel(a, portrait)}
          </button>
        ))}
      </div>
      <ExtendChips sides={sides} onSides={onSides} />
      <ParamSlider
        label="Straighten"
        value={params.straighten}
        min={-45}
        max={45}
        step={0.01}
        defaultValue={0}
        format={formatDegrees}
        onChange={(v) => onChange({ ...params, straighten: Math.round(v * 100) / 100 })}
      />
      <ParamSlider
        label="Vertical"
        value={params.perspectiveVertical}
        min={-100}
        max={100}
        defaultValue={0}
        onChange={(v) => onChange({ ...params, perspectiveVertical: Math.round(v) })}
      />
      <ParamSlider
        label="Horizontal"
        value={params.perspectiveHorizontal}
        min={-100}
        max={100}
        defaultValue={0}
        onChange={(v) => onChange({ ...params, perspectiveHorizontal: Math.round(v) })}
      />
      <ParamSlider
        label="Scale"
        value={params.scale}
        min={100}
        max={200}
        step={1}
        defaultValue={100}
        format={(v) => `${Math.round(v)}%`}
        onChange={(v) => onChange({ ...params, scale: Math.round(v) })}
      />
      <Note>Drag the corners, edges or inside of the frame to crop. Vertical and Horizontal correct perspective: Vertical below 0 widens the top (buildings shot looking up), Horizontal above 0 widens the right side. Straightening and perspective crop automatically so no empty corners show. Resets for each new photo.</Note>
    </div>
  );
}

export const SectionLabel = ({ children }: { children: React.ReactNode }) => <div className="section-label">{children}</div>;
export const Note = ({ children }: { children: React.ReactNode }) => <div className="note">{children}</div>;

/**
 * Portrait / depth blur controls using the depth map embedded in a RawBoy Camera DNG (`"RBDP"` trailer).
 * Opens Focus depth, Depth falloff and the click-to-focus picker when raised or when its label is clicked.
 */
function DepthBlurSliders({
  params,
  defaults,
  onChange,
  depthMap,
  depthSource,
  pickingDepth,
  onPickDepth,
}: {
  params: DevelopParams;
  defaults: DevelopParams;
  onChange: (p: DevelopParams) => void;
  depthMap: DepthMapData | null;
  depthSource: SessionState['depth'];
  pickingDepth: boolean;
  onPickDepth?: () => void;
}) {
  const [open, setOpen] = useState<boolean | null>(null);
  const active =
    params.depthBlur > 0 ||
    params.depthFocus !== defaults.depthFocus ||
    params.depthFalloff !== defaults.depthFalloff ||
    params.depthEdge !== defaults.depthEdge;
  const shown = open ?? active;
  return (
    <>
      <ParamSlider
        key="depthBlur"
        label={shown ? 'Portrait blur ▾' : 'Portrait blur ▸'}
        value={params.depthBlur}
        min={0}
        max={100}
        defaultValue={defaults.depthBlur}
        format={formatPlain}
        onLabelClick={() => setOpen(!shown)}
        onChange={(v) => {
          if (v === 0 && open === false) setOpen(null);
          onChange({ ...params, depthBlur: v });
        }}
      />
      {shown && (
        <div className="slider-details">
          {depthMap ? (
            <>
              {onPickDepth && (
                <div className="chips">
                  <button type="button" className={pickingDepth ? 'active' : ''} onClick={onPickDepth}>
                    {pickingDepth ? 'Click subject to focus' : 'Pick focus depth'}
                  </button>
                </div>
              )}
              <ParamSlider
                key="depthFocus"
                label="Focus depth"
                value={params.depthFocus}
                min={0}
                max={100}
                defaultValue={defaults.depthFocus}
                format={formatPlain}
                onChange={(v) => onChange({ ...params, depthFocus: v })}
              />
              <ParamSlider
                key="depthFalloff"
                label="Depth falloff"
                value={params.depthFalloff}
                min={0}
                max={100}
                defaultValue={defaults.depthFalloff}
                format={formatPlain}
                onChange={(v) => onChange({ ...params, depthFalloff: v })}
              />
              <ParamSlider
                key="depthEdge"
                label="Edge softness"
                value={params.depthEdge}
                min={0}
                max={100}
                defaultValue={defaults.depthEdge}
                format={formatPlain}
                onChange={(v) => onChange({ ...params, depthEdge: v })}
              />
              <Note>
                {depthSource === 'ai'
                  ? 'Depth estimated from the photo (Depth Anything V2)'
                  : depthMap.millimetres
                    ? 'Camera depth map from the DNG, with distances: Pick focus depth shows them'
                    : 'Camera depth map from the DNG'}
              </Note>
            </>
          ) : (
            <Note>
              {depthSource === 'estimating'
                ? 'Estimating depth from the photo…'
                : depthSource === 'failed'
                  ? 'The depth estimate failed'
                  : 'No depth map in this file: raising Portrait blur estimates one from the photo'}
            </Note>
          )}
        </div>
      )}
    </>
  );
}

/**
 * The Lens tab's lens preset name (the lens by default) and Save button. Manual lenses record no lens name: their
 * presets are named here and picked by name in the Auto tab.
 */
function LensPresetSave({ lensName, onSave }: { lensName: string; onSave: (name: string) => void }) {
  const [name, setName] = useState(lensName.trim());
  const manual = !lensName.trim();
  return (
    <>
      <div className="lens-preset-save">
        <input
          type="text"
          aria-label="Lens preset name"
          placeholder={manual ? 'Name, e.g. Helios 44-2' : lensName}
          value={name}
          onChange={(e) => setName(e.target.value)}
          onKeyDown={(e) => e.key === 'Enter' && onSave(name)}
        />
        <button type="button" onClick={() => onSave(name)}>Save lens preset</button>
      </div>
      <Note>
        {manual
          ? 'This photo records no lens (a manual lens?): in the Auto tab, pick the preset by name for the photos taken with it.'
          : `The Auto tab applies these settings to every photo taken with ${lensName.trim()}, on top of its look; only the lens settings change.`}
      </Note>
    </>
  );
}

/**
 * Anamorphic lens flare, whose colour choices (Neutral, Blue, Golden, Magenta) and Ghosts open when the slider is raised or when a
 * non-default colour is picked, and can also be toggled from the slider's label. Port of Controls.kt's AnamorphicSliders.
 */
function AnamorphicSliders({
  params,
  defaults,
  onChange,
}: {
  params: DevelopParams;
  defaults: DevelopParams;
  onChange: (p: DevelopParams) => void;
}) {
  const [open, setOpen] = useState<boolean | null>(null);
  const active = params.anamorphic > 0 || params.anamorphicColor !== defaults.anamorphicColor || params.anamorphicGhosts !== defaults.anamorphicGhosts;
  const shown = open ?? active;
  return (
    <>
      <ParamSlider
        key="anamorphic"
        label={shown ? 'Anamorphic ▾' : 'Anamorphic ▸'}
        value={params.anamorphic}
        min={0}
        max={100}
        defaultValue={defaults.anamorphic}
        format={formatPlain}
        onLabelClick={() => setOpen(!shown)}
        onChange={(v) => {
          if (v === 0 && open === false) setOpen(null);
          onChange({ ...params, anamorphic: v });
        }}
      />
      {shown && (
        <div className="slider-details">
          <div className="chips" role="group" aria-label="Anamorphic flare color">
            {ANAMORPHIC_COLORS.map((c) => (
              <button
                key={c.key}
                type="button"
                className={params.anamorphicColor === c.key ? 'active' : ''}
                onClick={() => onChange({ ...params, anamorphicColor: c.key })}
              >
                {c.label}
              </button>
            ))}
            <button
              type="button"
              className={params.anamorphicGhosts ? 'active' : ''}
              aria-pressed={params.anamorphicGhosts}
              title="Faint lens reflections of the bright lights, mirrored through the middle of the frame. Needs small, blown-out lights; strength follows the Anamorphic slider"

              onClick={() => onChange({ ...params, anamorphicGhosts: !params.anamorphicGhosts })}
            >
              Ghosts
            </button>
          </div>
        </div>
      )}
    </>
  );
}

/**
 * Grain, whose name opens Size, Roughness and Color under it (shown open while any of them is changed, so an edit
 * is never hidden). Port of Controls.kt's GrainSliders.
 */
function GrainSliders({ params, defaults, onChange }: { params: DevelopParams; defaults: DevelopParams; onChange: (p: DevelopParams) => void }) {
  const [open, setOpen] = useState(false);
  const changed =
    params.grainSize !== defaults.grainSize || params.grainRoughness !== defaults.grainRoughness || params.grainColor !== defaults.grainColor;
  const shown = open || changed;
  const slider = (label: string, key: 'grain' | 'grainSize' | 'grainRoughness' | 'grainColor', onLabelClick?: () => void) => (
    <ParamSlider
      key={key}
      label={label}
      value={params[key]}
      min={0}
      max={100}
      defaultValue={defaults[key]}
      format={formatPlain}
      onLabelClick={onLabelClick}
      onChange={(v) => onChange({ ...params, [key]: v })}
    />
  );
  return (
    <>
      {slider(shown ? 'Grain ▾' : 'Grain ▸', 'grain', () => setOpen(!shown))}
      {shown && (
        <div className="slider-details">
          {slider('Size', 'grainSize')}
          {slider('Roughness', 'grainRoughness')}
          {slider('Color', 'grainColor')}
        </div>
      )}
    </>
  );
}

/**
 * Straighten fisheye, whose name opens the lens's field of view, image circle size and centre under it (shown open
 * while any of them is changed, so an edit is never hidden). Same pattern as GrainSliders; port of Controls.kt's.
 */
function FisheyeSliders({ params, defaults, onChange, lens }: { params: DevelopParams; defaults: DevelopParams; onChange: (p: DevelopParams) => void; lens: LensInfo }) {
  const [open, setOpen] = useState(false);
  const changed =
    params.lensFisheyeFov !== defaults.lensFisheyeFov || params.lensFisheyeCircle !== defaults.lensFisheyeCircle ||
    params.lensFisheyeX !== defaults.lensFisheyeX || params.lensFisheyeY !== defaults.lensFisheyeY ||
    params.lensFisheyeAuto !== defaults.lensFisheyeAuto;
  const found = params.lensFisheyeAuto ? lens.fisheyeCircle : null;
  const shown = open || changed;
  type Key = 'lensFisheye' | 'lensFisheyeFov' | 'lensFisheyeCircle' | 'lensFisheyeX' | 'lensFisheyeY';
  const slider = (label: string, key: Key, min: number, max: number, format: (v: number) => string, onLabelClick?: () => void) => (
    <ParamSlider
      key={key}
      label={label}
      value={params[key]}
      min={min}
      max={max}
      defaultValue={defaults[key]}
      format={format}
      onLabelClick={onLabelClick}
      onChange={(v) => onChange({ ...params, [key]: v })}
    />
  );
  return (
    <>
      {slider(shown ? 'Fisheye ▾' : 'Fisheye ▸', 'lensFisheye', 0, 100, formatPlain, () => setOpen(!shown))}
      {shown && (
        <div className="slider-details">
          {slider('Lens field of view', 'lensFisheyeFov', 90, 220, (v) => `${Math.round(v)}°`)}
          <label className="switch-row">
            <span>Find the circle automatically</span>
            <input
              type="checkbox"
              checked={params.lensFisheyeAuto}
              onChange={(e) => onChange({ ...params, lensFisheyeAuto: e.target.checked })}
            />
          </label>
          {found ? (
            <Note>
              Circle found: size {Math.round(found.radius * 100)}, centre {Math.round(found.offsetX * 100)} / {Math.round(found.offsetY * 100)}.
              Switch the finder off to set it by hand.
            </Note>
          ) : (
            <>
              {params.lensFisheyeAuto && <Note>No circle found in this photo (it fills the frame or isn't round): set it by hand.</Note>}
              {slider('Image circle size', 'lensFisheyeCircle', 20, 100, formatPlain)}
              {slider('Circle centre X', 'lensFisheyeX', -50, 50, formatPlain)}
              {slider('Circle centre Y', 'lensFisheyeY', -50, 50, formatPlain)}
            </>
          )}
          <Note>Assumes an equidistant fisheye. For a circular fisheye, set the circle size and centre so the lens's real picture is the circle; Crop below 0 shows more of it.</Note>
        </div>
      )}
    </>
  );
}
