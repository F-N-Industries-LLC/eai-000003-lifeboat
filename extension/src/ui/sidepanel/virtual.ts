/**
 * Windowing for the tab list: only the rows on screen (plus a few either
 * side) are in the page, so 500 open tabs cost the same as 30 (F4 requirement
 * 11). Rows have one fixed height, which keeps the arithmetic exact.
 */
import type { RefObject } from 'preact';
import { useCallback, useEffect, useLayoutEffect, useState } from 'preact/hooks';

export interface VirtualWindow {
  /** First and one-past-last row to render. */
  start: number;
  end: number;
  totalHeight: number;
  /** Scrolls the least distance that brings a row fully into view. */
  reveal(index: number): void;
}

const FALLBACK_VIEWPORT = 800;

export function visibleRange(scrollTop: number, viewport: number, rowHeight: number, count: number, overscan: number): { start: number; end: number } {
  const first = Math.floor(Math.max(0, scrollTop) / rowHeight);
  const visible = Math.ceil((viewport || FALLBACK_VIEWPORT) / rowHeight) + 1;
  const start = Math.max(0, Math.min(count, first) - overscan);
  const end = Math.min(count, first + visible + overscan);
  return { start, end };
}

export function useVirtual(ref: RefObject<HTMLElement | null>, count: number, rowHeight: number, overscan = 8): VirtualWindow {
  const [scrollTop, setScrollTop] = useState(0);
  const [viewport, setViewport] = useState(0);

  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    setViewport(el.clientHeight);
    setScrollTop(el.scrollTop);
  }, [ref]);

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    let frame = 0;
    const onScroll = (): void => {
      if (frame) return;
      // At most one update per frame, however fast the wheel turns.
      frame = requestAnimationFrame(() => {
        frame = 0;
        setScrollTop(el.scrollTop);
      });
    };
    el.addEventListener('scroll', onScroll, { passive: true });
    const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(() => setViewport(el.clientHeight)) : null;
    observer?.observe(el);
    return () => {
      el.removeEventListener('scroll', onScroll);
      observer?.disconnect();
      if (frame) cancelAnimationFrame(frame);
    };
  }, [ref]);

  const reveal = useCallback(
    (index: number) => {
      const el = ref.current;
      if (!el) return;
      const top = index * rowHeight;
      const height = el.clientHeight || FALLBACK_VIEWPORT;
      if (top < el.scrollTop) el.scrollTop = top;
      else if (top + rowHeight > el.scrollTop + height) el.scrollTop = top + rowHeight - height;
      setScrollTop(el.scrollTop);
    },
    [ref, rowHeight],
  );

  const { start, end } = visibleRange(scrollTop, viewport, rowHeight, count, overscan);
  return { start, end, totalHeight: count * rowHeight, reveal };
}

/** The element's width, kept up to date as the panel is resized. */
export function useWidth(ref: RefObject<HTMLElement | null>, fallback = 360): number {
  const [width, setWidth] = useState(fallback);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const measure = (): void => setWidth(el.clientWidth || fallback);
    measure();
    const observer = typeof ResizeObserver === 'function' ? new ResizeObserver(measure) : null;
    observer?.observe(el);
    return () => observer?.disconnect();
  }, [ref, fallback]);
  return width;
}
