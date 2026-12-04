import { useEffect, useState } from 'react';
import { AUTO_PARTS, DEFAULT_PRESET_GROUPS, PRESET_GROUPS, presetSections, type AutoPart, type Preset, type PresetAuto, type PresetGroup } from '../../engine/develop/Presets';
import { ParamSlider } from '../common/ParamSlider';
import { pickFiles } from '../common/files';
import { Note, SectionLabel } from './Controls';

/** What the Presets panel can do (port of app-pro's PresetActions). */
export interface PresetActions {
  apply: (p: Preset) => void;
  save: (name: string, groups: PresetGroup[], auto?: PresetAuto) => void;
  update: (p: Preset) => void;
  rename: (p: Preset, name: string) => void;
  delete: (p: Preset) => void;
  deleteBatch?: (list: Preset[]) => void;
  export: (list: Preset[]) => void;
  import: (file: File) => void;
}

/** The preset's groups, "(auto)" after measured ones, then its finds: "Light (auto) · LUT · Finds bumps". */
export const groupSummary = (p: Preset) =>
  [
    ...PRESET_GROUPS.filter((g) => p.groups.includes(g.key)).map((g) =>
      p.auto?.parts.includes(g.key as AutoPart) ? `${g.label} (auto)` : g.label,
    ),
    ...(p.auto?.bumps != null || p.auto?.spots != null
      ? [`Finds ${[p.auto?.bumps != null ? 'bumps' : '', p.auto?.spots != null ? 'spots' : ''].filter(Boolean).join(' and ')}`]
      : []),
  ].join(' · ');

const AUTO_KEYS: readonly PresetGroup[] = AUTO_PARTS.map((a) => a.key);
const AUTO_HINTS: Record<AutoPart, string> = {
  light: 'Exposure, contrast, highlights, shadows, whites and blacks measured on each photo, as the Auto button does',
  whiteBalance: 'Temperature and tint measured on each photo',
  color: 'Saturation measured on each photo (the primaries stay as saved)',
  denoise: 'Denoise, colour denoise and sharpening measured on each photo’s noise',
};

/**
 * Opened from the top bar in place of the slider tabs: saved presets (click to apply, menu to update, rename, export
 * or delete) and saving the current edits (port of app-pro's PresetsPanel.kt).
 */
export function PresetsPanel({ presets, actions, onDone, hasStrokes = false, hasImage = true }: {
  presets: Preset[];
  actions: PresetActions;
  onDone: () => void;
  /** The photo has brush strokes (which presets don't keep): the save dialog says so. */
  hasStrokes?: boolean;
  /** A photo is open: without one, presets can be imported, exported, renamed and deleted, not applied or saved. */
  hasImage?: boolean;
}) {
  const [saving, setSaving] = useState(false);
  const [renaming, setRenaming] = useState<Preset | null>(null);
  const [menu, setMenu] = useState<string | null>(null);
  const [selecting, setSelecting] = useState(false);
  const [selected, setSelected] = useState<Set<string>>(new Set());

  useEffect(() => {
    const ids = new Set(presets.map((p) => p.id));
    setSelected((prev) => {
      let changed = false;
      for (const id of prev) {
        if (!ids.has(id)) {
          changed = true;
          break;
        }
      }
      if (!changed) return prev;
      const next = new Set<string>();
      for (const id of prev) if (ids.has(id)) next.add(id);
      return next;
    });
    if (presets.length === 0) setSelecting(false);
  }, [presets]);

  const importFile = async () => {
    const [file] = await pickFiles(false, '.json,application/json');
    if (file) actions.import(file);
  };

  const toggleSelect = (id: string) => {
    const next = new Set(selected);
    if (next.has(id)) next.delete(id); else next.add(id);
    setSelected(next);
  };

  return (
    <div className="controls geometry presets">
      {selecting ? (
        <>
          <div className="geometry-head">
            <strong>{selected.size === 0 ? 'Select presets' : `${selected.size} selected`}</strong>
            <div style={{ display: 'flex', gap: '8px' }}>
              <button
                type="button"
                className="text"
                onClick={() => setSelected(selected.size === presets.length ? new Set() : new Set(presets.map((p) => p.id)))}
              >
                {selected.size === presets.length ? 'Deselect all' : 'Select all'}
              </button>
              <button
                type="button"
                className="text"
                onClick={() => {
                  setSelecting(false);
                  setSelected(new Set());
                }}
              >
                Cancel
              </button>
            </div>
          </div>
          <div className="button-row">
            <button
              type="button"
              disabled={selected.size === 0}
              onClick={() => {
                const target = presets.filter((p) => selected.has(p.id));
                const count = target.length;
                if (count === 0) return;
                if (window.confirm(count === 1 ? `Delete “${target[0].name}”?` : `Delete ${count} presets?`)) {
                  if (actions.deleteBatch) {
                    actions.deleteBatch(target);
                  } else {
                    target.forEach((p) => actions.delete(p));
                  }
                  setSelecting(false);
                  setSelected(new Set());
                }
              }}
            >
              Delete selected{selected.size > 0 ? ` (${selected.size})` : ''}
            </button>
            <button
              type="button"
              className="text"
              disabled={selected.size === 0}
              onClick={() => actions.export(presets.filter((p) => selected.has(p.id)))}
            >
              Export selected
            </button>
          </div>
        </>
      ) : (
        <>
          <div className="geometry-head">
            <strong>Presets</strong>
            <div style={{ display: 'flex', gap: '8px' }}>
              {presets.length > 0 && (
                <button type="button" className="text" onClick={() => setSelecting(true)}>
                  Select
                </button>
              )}
              <button type="button" className="text" onClick={onDone}>
                Done
              </button>
            </div>
          </div>
          <div className="button-row">
            {hasImage && <button type="button" onClick={() => setSaving(true)}>Save current…</button>}
            <button type="button" className="text" onClick={importFile}>Import</button>
            <button type="button" className="text" onClick={() => actions.export(presets)} disabled={presets.length === 0}>
              Export all
            </button>
          </div>
        </>
      )}
      {!hasImage && <Note>Open a photo to apply a preset or save its edits as one. Import and export work without one.</Note>}
      {presets.length === 0 && (
        <Note>
          No presets yet. Save the current edits (any groups of sliders) to reuse them on other photos. Rotation, flips, straightening and crop are never
          part of a preset.
        </Note>
      )}
      {presetSections(presets).map((section) => (
        <div key={section.label ?? 'all'}>
          {section.label && <SectionLabel>{section.label}</SectionLabel>}
          {section.presets.map((p) => (
            <div key={p.id} className="preset-row">
              {selecting && (
                <input
                  type="checkbox"
                  checked={selected.has(p.id)}
                  onChange={() => toggleSelect(p.id)}
                  style={{ marginRight: '8px' }}
                />
              )}
              <button
                type="button"
                className="preset-apply"
                onClick={() => (selecting ? toggleSelect(p.id) : hasImage && actions.apply(p))}
                title={selecting ? 'Toggle selection' : hasImage ? 'Apply' : 'Open a photo to apply'}
              >
                <span className="preset-name">{p.name}</span>
                <span className="preset-groups">{groupSummary(p)}</span>
              </button>
              {!selecting && (
                <div className="preset-menu">
                  <button type="button" className="icon" title="Preset options" onClick={() => setMenu(menu === p.id ? null : p.id)}>⋮</button>
                  {menu === p.id && (
                    <div className="menu" onMouseLeave={() => setMenu(null)}>
                      {hasImage && <button type="button" onClick={() => { setMenu(null); actions.update(p); }}>Update from current</button>}
                      <button type="button" onClick={() => { setMenu(null); setRenaming(p); }}>Rename</button>
                      <button type="button" onClick={() => { setMenu(null); actions.export([p]); }}>Export</button>
                      <button
                        type="button"
                        onClick={() => {
                          setMenu(null);
                          if (window.confirm(`Delete “${p.name}”?`)) actions.delete(p);
                        }}
                      >
                        Delete
                      </button>
                    </div>
                  )}
                </div>
              )}
            </div>
          ))}
        </div>
      ))}
      {saving && (
        <PresetDialog
          title="Save preset"
          confirm="Save"
          initialName=""
          withGroups
          hasStrokes={hasStrokes}
          onDismiss={() => setSaving(false)}
          onConfirm={(name, groups, auto) => {
            setSaving(false);
            actions.save(name, groups, auto);
          }}
        />
      )}
      {renaming && (
        <PresetDialog
          title="Rename preset"
          confirm="Rename"
          initialName={renaming.name}
          withGroups={false}
          onDismiss={() => setRenaming(null)}
          onConfirm={(name) => {
            actions.rename(renaming, name);
            setRenaming(null);
          }}
        />
      )}
    </div>
  );
}

function PresetDialog({ title, confirm, initialName, withGroups, hasStrokes = false, onDismiss, onConfirm }: {
  title: string;
  confirm: string;
  initialName: string;
  withGroups: boolean;
  hasStrokes?: boolean;
  onDismiss: () => void;
  onConfirm: (name: string, groups: PresetGroup[], auto?: PresetAuto) => void;
}) {
  const [name, setName] = useState(initialName);
  const [groups, setGroups] = useState<PresetGroup[]>([...DEFAULT_PRESET_GROUPS]);
  const [autoParts, setAutoParts] = useState<AutoPart[]>([]);
  const [bumps, setBumps] = useState<number | null>(null);
  const [spots, setSpots] = useState<number | null>(null);
  const finds = bumps != null || spots != null;
  const valid = name.trim() !== '' && (!withGroups || groups.length > 0 || finds);
  const allGroups = groups.length === PRESET_GROUPS.length;
  const submit = () => {
    if (!valid) return;
    const parts = autoParts.filter((k) => groups.includes(k));
    const auto: PresetAuto | undefined =
      parts.length || finds ? { parts, ...(bumps != null ? { bumps } : {}), ...(spots != null ? { spots } : {}) } : undefined;
    onConfirm(name, groups, auto);
  };
  return (
    <div className="dialog-backdrop" onClick={onDismiss}>
      <div className="dialog" onClick={(e) => e.stopPropagation()} role="dialog" aria-label={title}>
        <h2>{title}</h2>
        <label className="field">
          <span>Name</span>
          <input type="text" value={name} autoFocus onChange={(e) => setName(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && submit()} />
        </label>
        {withGroups && (
          <div className="field">
            <div className="preset-include">
              <span>Include</span>
              <button type="button" className="text" onClick={() => setGroups(allGroups ? [] : PRESET_GROUPS.map((g) => g.key))}>
                {allGroups ? 'Deselect all' : 'Select all'}
              </button>
            </div>
            {PRESET_GROUPS.map((g) => (
              <div key={g.key} className="preset-include">
                <label className="preset-group">
                  <input
                    type="checkbox"
                    checked={groups.includes(g.key)}
                    onChange={(e) => setGroups(e.target.checked ? [...groups, g.key] : groups.filter((k) => k !== g.key))}
                  />
                  {g.label}
                </label>
                {AUTO_KEYS.includes(g.key) && groups.includes(g.key) && (
                  <label className="preset-group" title={AUTO_HINTS[g.key as AutoPart]}>
                    <input
                      type="checkbox"
                      checked={autoParts.includes(g.key as AutoPart)}
                      onChange={(e) =>
                        setAutoParts(e.target.checked ? [...autoParts, g.key as AutoPart] : autoParts.filter((k) => k !== g.key))
                      }
                    />
                    Auto
                  </label>
                )}
              </div>
            ))}
            {autoParts.some((k) => groups.includes(k)) && <small>Auto: measured on each photo the preset is applied to, as the Auto button does.</small>}
            <div className="preset-include">
              <span>Find on each photo</span>
            </div>
            <label className="preset-group" title="Adds a Bump heal spot on each shadowed skin bump">
              <input type="checkbox" checked={bumps != null} onChange={(e) => setBumps(e.target.checked ? 100 : null)} />
              Bumps (shadowed skin bumps)
            </label>
            {bumps != null && (
              <ParamSlider label="Bump sensitivity" value={bumps} min={0} max={100} defaultValue={100} format={(v) => `${Math.round(v)}`} onChange={setBumps} />
            )}
            <label className="preset-group" title="Adds a Spot heal spot on each dark or red spot on the skin">
              <input type="checkbox" checked={spots != null} onChange={(e) => setSpots(e.target.checked ? 100 : null)} />
              Spots (dark or red blemishes)
            </label>
            {spots != null && (
              <ParamSlider label="Spot sensitivity" value={spots} min={0} max={100} defaultValue={100} format={(v) => `${Math.round(v)}`} onChange={setSpots} />
            )}
            {hasStrokes && groups.includes('masks') && <small>Brush strokes aren’t saved in presets: they belong to this photo.</small>}
          </div>
        )}
        <div className="dialog-actions">
          <button type="button" className="text" onClick={onDismiss}>Cancel</button>
          <button type="button" className="primary" onClick={submit} disabled={!valid}>{confirm}</button>
        </div>
      </div>
    </div>
  );
}
