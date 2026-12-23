import { useEffect, useLayoutEffect, useRef } from 'react';

export interface MenuPlace {
  x: number;
  y: number;
}

/** Where the menu of a right-click opens (or of the keyboard's menu key, which has the control's middle). Not for a finger held down. */
export function menuPlaceOf(e: React.MouseEvent): MenuPlace | null {
  return (e.nativeEvent as PointerEvent).pointerType === 'touch' ? null : { x: e.clientX, y: e.clientY };
}

/** A right-click menu at [at]. A press beside it only closes it. */
export function ContextMenu({ at, items, onClose }: {
  at: MenuPlace;
  items: { label: string; run: () => void }[];
  onClose: () => void;
}) {
  const menu = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    const el = menu.current!;
    el.style.left = `${Math.max(0, Math.min(at.x, window.innerWidth - el.offsetWidth - 4))}px`;
    el.style.top = `${Math.max(0, Math.min(at.y, window.innerHeight - el.offsetHeight - 4))}px`;
    const before = document.activeElement as HTMLElement | null;
    el.querySelector('button')?.focus({ preventScroll: true });
    return () => before?.focus({ preventScroll: true });
  }, [at]);
  useEffect(() => {
    // Capture phase and stopped: the page behind has keys of its own (Esc, the arrows, ratings).
    const onKey = (e: KeyboardEvent) => {
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      e.stopImmediatePropagation();
      const buttons = [...menu.current!.querySelectorAll('button')];
      const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
      if (e.key === 'Escape' || e.key === 'Tab') onClose();
      else if (step) buttons[(buttons.indexOf(document.activeElement as HTMLButtonElement) + step + buttons.length) % buttons.length].focus();
      else return; // Enter and Space press the button
      e.preventDefault();
    };
    window.addEventListener('keydown', onKey, true);
    window.addEventListener('blur', onClose);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      window.removeEventListener('blur', onClose);
    };
  }, [onClose]);
  return (
    <div
      className="context-menu"
      onClick={onClose}
      onContextMenu={(e) => {
        e.preventDefault();
        onClose();
      }}
    >
      <div className="menu" role="menu" ref={menu} onClick={(e) => e.stopPropagation()}>
        {items.map(({ label, run }) => (
          <button
            key={label}
            type="button"
            role="menuitem"
            onClick={() => {
              onClose();
              run();
            }}
          >
            {label}
          </button>
        ))}
      </div>
    </div>
  );
}
