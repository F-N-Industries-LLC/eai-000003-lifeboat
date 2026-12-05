/** A modal dialog: focus moves in, Tab stays inside, Escape closes, and focus returns where it was. */
import type { ComponentChildren } from 'preact';
import { useLayoutEffect, useRef } from 'preact/hooks';

const FOCUSABLE = 'button:not([disabled]), [href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])';

export function Dialog({ title, onClose, children, describedBy, variant }: { title: string; onClose(): void; children: ComponentChildren; describedBy?: string; /** `drawer` hangs from the top of the page instead of sitting in the middle. */ variant?: 'drawer' }) {
  const ref = useRef<HTMLDivElement>(null);
  const closer = useRef(onClose);
  closer.current = onClose;
  // Escape closes the topmost dialog even when focus has slipped out of it (to the page body, say).
  useLayoutEffect(() => {
    const onKey = (event: KeyboardEvent): void => {
      if (event.key !== 'Escape' || event.defaultPrevented) return;
      const open = document.querySelectorAll('[role="dialog"]');
      if (open[open.length - 1] !== ref.current) return;
      event.preventDefault();
      closer.current();
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, []);
  useLayoutEffect(() => {
    const previous = document.activeElement as HTMLElement | null;
    const first = ref.current?.querySelector<HTMLElement>('[data-autofocus]') ?? ref.current?.querySelector<HTMLElement>(FOCUSABLE);
    first?.focus();
    return () => previous?.focus?.();
  }, []);
  return (
    <div
      class={`scrim${variant ? ` ${variant}-scrim` : ''}`}
      onPointerDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <div
        ref={ref}
        class={`dialog${variant ? ` ${variant}` : ''}`}
        role="dialog"
        aria-modal="true"
        aria-label={title}
        aria-describedby={describedBy}
        onKeyDown={(event) => {
          if (event.key === 'Escape') {
            event.preventDefault();
            event.stopPropagation();
            onClose();
            return;
          }
          if (event.key !== 'Tab') return;
          const all = [...(ref.current?.querySelectorAll<HTMLElement>(FOCUSABLE) ?? [])];
          const first = all[0];
          const last = all[all.length - 1];
          if (!first || !last) return;
          if (event.shiftKey && document.activeElement === first) {
            event.preventDefault();
            last.focus();
          } else if (!event.shiftKey && document.activeElement === last) {
            event.preventDefault();
            first.focus();
          }
        }}
      >
        <h2 class="dialog-title">{title}</h2>
        {children}
      </div>
    </div>
  );
}
