import { memo, useEffect, useLayoutEffect, useRef, useSyncExternalStore } from 'react';
import type { Filmstrip, StripPhoto } from './Filmstrip';
import { BatchProgress } from '../ui/common/BatchProgress';
import type { ProBatchExport } from './ProBatchExport';
import './desktop.css';

/** The strip under Pro's photo (nothing when the folder has only that one), below the export of the photos picked in it. */
export function FilmstripBar({ strip, batch }: { strip: Filmstrip; batch: ProBatchExport }) {
  const progress = useSyncExternalStore(batch.subscribe, () => batch.progress);
  return (
    <div className="strip-area">
      {progress && <BatchProgress batch={progress} onStop={batch.stop} />}
      <Strip strip={strip} />
    </div>
  );
}

function Strip({ strip }: { strip: Filmstrip }) {
  const { photos, at, selection } = useSyncExternalStore(strip.subscribe, () => strip.state);
  const bar = useRef<HTMLDivElement>(null);
  const shown = photos.length > 1;

  useEffect(() => {
    const el = bar.current;
    if (!shown || !el) return;
    const seen = new IntersectionObserver((entries) => {
      for (const e of entries) strip.inView((e.target as HTMLElement).dataset.path!, e.isIntersecting);
    }, { root: el, rootMargin: '0px 200px' });
    for (const cell of el.children) seen.observe(cell);
    return () => seen.disconnect();
  }, [strip, photos, shown]);

  // The wheel turns the strip; the listener can't be React's, which may not keep the event from the page.
  useEffect(() => {
    const el = bar.current;
    if (!shown || !el) return;
    const onWheel = (e: WheelEvent) => {
      if (e.ctrlKey || Math.abs(e.deltaX) > Math.abs(e.deltaY)) return;
      e.preventDefault();
      el.scrollLeft += e.deltaY;
    };
    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [shown]);

  const placed = useRef(false);
  useLayoutEffect(() => {
    const cell = bar.current?.querySelector('[aria-current]');
    const still = !placed.current || matchMedia('(prefers-reduced-motion: reduce)').matches;
    cell?.scrollIntoView({ inline: 'center', block: 'nearest', behavior: still ? 'instant' : 'smooth' });
    placed.current = cell != null;
  }, [at, photos]);

  if (!shown) return null;
  return (
    <div ref={bar} className="filmstrip" role="group" aria-label="Photos in this folder">
      {photos.map((p) => <Cell key={p.path} strip={strip} photo={p} current={p.path === at} picked={selection.has(p.path)} />)}
    </div>
  );
}

const Cell = memo(function Cell({ strip, photo, current, picked }: { strip: Filmstrip; photo: StripPhoto; current: boolean; picked: boolean }) {
  const thumbnail = useSyncExternalStore(strip.subscribe, () => strip.thumbnail(photo.path));
  const label = photo.onlineOnly ? `${photo.name} (only in the cloud: opening it downloads it)` : photo.name;
  return (
    <button type="button" data-path={photo.path} title={label} aria-label={label} aria-current={current || undefined} aria-pressed={picked}
      tabIndex={current ? 0 : -1} onClick={(e) => strip.click(photo.path, e.shiftKey ? 'shift' : e.ctrlKey ? 'ctrl' : 'plain')}>
      {thumbnail && <img src={thumbnail} alt="" draggable={false} />}
      {picked && (
        <svg className="picked" viewBox="0 0 16 16" width="16" height="16" aria-hidden="true">
          <circle cx="8" cy="8" r="7" />
          <path d="M4.8 8.2l2.2 2.2 4.2-4.6" />
        </svg>
      )}
      {photo.onlineOnly && (
        <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinejoin="round" aria-hidden="true">
          <path d="M7 18.5a4.5 4.5 0 0 1-.6-8.96 6 6 0 0 1 11.5 1.2A3.9 3.9 0 0 1 17.5 18.5z" />
        </svg>
      )}
    </button>
  );
});
