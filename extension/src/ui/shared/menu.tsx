/** A small pop-up menu: right-click, the "more" button, or the Menu key. Fully keyboard operable. */
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks';

export interface MenuItem {
  label: string;
  run(): void | Promise<void>;
  danger?: boolean;
  disabled?: boolean;
  /** Draws a line above this entry. */
  separated?: boolean;
  /** The key that does the same thing, shown at the right. */
  hint?: string;
  /** A second, quieter line: why an entry cannot be used, for instance. */
  note?: string;
}

export interface MenuState {
  x: number;
  y: number;
  items: MenuItem[];
  label: string;
}

export function Menu({ menu, onClose }: { menu: MenuState; onClose: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  const [place, setPlace] = useState({ left: menu.x, top: menu.y });
  const enabled = menu.items.map((item, index) => (item.disabled ? -1 : index)).filter((index) => index >= 0);
  const [current, setCurrent] = useState(enabled[0] ?? 0);

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    // Keep the whole menu on screen.
    const width = el.offsetWidth || 220;
    const height = el.offsetHeight || menu.items.length * 30;
    const maxLeft = Math.max(4, (window.innerWidth || 360) - width - 4);
    const maxTop = Math.max(4, (window.innerHeight || 600) - height - 4);
    setPlace({ left: Math.min(Math.max(4, menu.x), maxLeft), top: Math.min(Math.max(4, menu.y), maxTop) });
  }, [menu]);

  useEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    ref.current?.querySelector<HTMLElement>(`[data-index="${current}"]`)?.focus();
    return () => previous?.focus?.();
    // Focus moves in once, when the menu opens; deliberately not re-run.
  }, []);

  useEffect(() => {
    ref.current?.querySelector<HTMLElement>(`[data-index="${current}"]`)?.focus();
  }, [current]);

  useEffect(() => {
    const away = (event: Event): void => {
      if (!ref.current?.contains(event.target as Node)) onClose();
    };
    document.addEventListener('pointerdown', away, true);
    window.addEventListener('blur', onClose);
    return () => {
      document.removeEventListener('pointerdown', away, true);
      window.removeEventListener('blur', onClose);
    };
  }, [onClose]);

  const step = (by: number): void => {
    if (enabled.length === 0) return;
    const at = enabled.indexOf(current);
    setCurrent(enabled[(at + by + enabled.length) % enabled.length] as number);
  };

  const choose = (item: MenuItem): void => {
    if (item.disabled) return;
    onClose();
    void item.run();
  };

  return (
    <div
      ref={ref}
      class="menu"
      role="menu"
      aria-label={menu.label}
      style={{ left: `${place.left}px`, top: `${place.top}px` }}
      onKeyDown={(event) => {
        if (event.key === 'ArrowDown') step(1);
        else if (event.key === 'ArrowUp') step(-1);
        else if (event.key === 'Home') setCurrent(enabled[0] ?? 0);
        else if (event.key === 'End') setCurrent(enabled[enabled.length - 1] ?? 0);
        else if (event.key === 'Escape' || event.key === 'Tab') onClose();
        else return;
        event.preventDefault();
        event.stopPropagation();
      }}
      onContextMenu={(event) => event.preventDefault()}
    >
      {menu.items.map((item, index) => (
        <button
          key={`${index}:${item.label}`}
          type="button"
          role="menuitem"
          data-index={index}
          tabIndex={index === current ? 0 : -1}
          class={`menu-item${item.danger ? ' danger' : ''}${item.separated ? ' separated' : ''}`}
          aria-disabled={item.disabled ? 'true' : undefined}
          onClick={() => choose(item)}
          onPointerEnter={() => !item.disabled && setCurrent(index)}
        >
          {item.note ? (
            <span class="menu-text">
              <span>{item.label}</span>
              <small class="menu-note">{item.note}</small>
            </span>
          ) : (
            <span>{item.label}</span>
          )}
          {item.hint ? <kbd>{item.hint}</kbd> : null}
        </button>
      ))}
    </div>
  );
}
