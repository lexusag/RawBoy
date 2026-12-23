import { useEffect, useState } from 'react';

/** A batch export on its way (AutoStore's, and Pro's in the Windows app). */
export interface BatchState {
  /** Photos finished, whether saved or failed. */
  done: number;
  total: number;
  /** 0..1 of the photo being exported. */
  current: number;
  /** Stop was pressed: ends after the photo being exported. */
  stopping?: boolean;
  /** When the batch started (`Date.now()`). */
  startedAt?: number;
}

/** How far a batch export is, how long it still takes, and Stop. */
export function BatchProgress({ batch, onStop }: { batch: BatchState; onStop: () => void }) {
  const at = Math.min(batch.done + 1, batch.total);
  return (
    <div className="batch-progress">
      <div className="batch-progress-row">
        <span>{batch.stopping ? `Stopping after photo ${at}…` : `Exporting ${at} of ${batch.total}`}</span>
        {batch.total > 1 && <button type="button" className="text" disabled={batch.stopping} onClick={onStop}>Stop</button>}
      </div>
      <progress value={Math.min(1, (batch.done + batch.current) / batch.total)} max={1} />
      <BatchTime batch={batch} />
    </div>
  );
}

/** "1:05 elapsed · about 2:30 left" The estimate waits for a first photo (or a tenth of the work). */
function BatchTime({ batch }: { batch: BatchState }) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, []);
  if (batch.startedAt == null) return null;
  const elapsed = Math.max(0, now - batch.startedAt);
  const fraction = Math.min(1, (batch.done + batch.current) / batch.total);
  const left = (fraction >= 0.1 || batch.done >= 1) && fraction > 0 && !batch.stopping ? elapsed * (1 - fraction) / fraction : null;
  return (
    <span className="batch-time" aria-live="off">
      {formatDuration(elapsed)} elapsed{left != null ? ` · about ${left < 5000 ? 'a few seconds' : formatDuration(left)} left` : ''}
    </span>
  );
}

/** m:ss, or h:mm:ss from an hour. */
function formatDuration(ms: number): string {
  const total = Math.round(ms / 1000);
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const sec = String(total % 60).padStart(2, '0');
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${sec}` : `${m}:${sec}`;
}
