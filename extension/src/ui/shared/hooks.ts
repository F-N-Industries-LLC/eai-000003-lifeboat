/**
 * How the extension's pages see data: they read storage directly and are told
 * when it changes. Pages never write the document; they ask the service worker
 * (src/bus/bus.ts), so there is one writer.
 */
import { useCallback, useEffect, useState } from 'preact/hooks';
import type { UndoInfo } from '../../bus/protocol';
import type { LifeboatDocument } from '../../core/model';
import type { LiveState } from '../../background/state';
import { normalizeLive } from '../../background/state';
import type { OptionalAccessId } from '../../platform/permissions';
import { hasAccess, removeAccess, requestAccess } from '../../platform/permissions';
import { KEYS } from '../../storage/keys';
import { normalizeDocument } from '../../storage/store';

export interface Stored {
  doc: LifeboatDocument;
  live: LiveState;
  undo: UndoInfo[];
}

/** Reads everything a page shows, in one call. */
export async function readStored(): Promise<Stored> {
  const stored = await chrome.storage.local.get([KEYS.doc, KEYS.live, KEYS.undo]);
  return {
    doc: normalizeDocument(stored[KEYS.doc]),
    live: normalizeLive(stored[KEYS.live] as Partial<LiveState> | undefined),
    undo: (stored[KEYS.undo] as UndoInfo[] | undefined) ?? [],
  };
}

/** The stored data, kept current. `initial` lets the first paint happen without waiting. */
export function useStored(initial: Stored): Stored {
  const [stored, setStored] = useState(initial);
  useEffect(() => {
    const listener = (changes: Record<string, chrome.storage.StorageChange>, area: string): void => {
      if (area !== 'local') return;
      if (!(KEYS.doc in changes) && !(KEYS.live in changes) && !(KEYS.undo in changes)) return;
      setStored((current) => ({
        doc: KEYS.doc in changes ? normalizeDocument(changes[KEYS.doc]?.newValue) : current.doc,
        live: KEYS.live in changes ? normalizeLive(changes[KEYS.live]?.newValue as Partial<LiveState> | undefined) : current.live,
        undo: KEYS.undo in changes ? ((changes[KEYS.undo]?.newValue as UndoInfo[] | undefined) ?? []) : current.undo,
      }));
    };
    chrome.storage.onChanged.addListener(listener);
    // Anything that changed between the first read and this subscription.
    void readStored().then(setStored);
    return () => chrome.storage.onChanged.removeListener(listener);
  }, []);
  return stored;
}

/** Whether an optional permission is held, with functions to ask for it and to give it back. */
export function useAccess(id: OptionalAccessId): { granted: boolean; ask: () => Promise<boolean>; revoke: () => Promise<void> } {
  const [granted, setGranted] = useState(false);
  useEffect(() => {
    let alive = true;
    const refresh = (): void => {
      void hasAccess(id).then((value) => {
        if (alive) setGranted(value);
      });
    };
    refresh();
    chrome.permissions?.onAdded?.addListener(refresh);
    chrome.permissions?.onRemoved?.addListener(refresh);
    return () => {
      alive = false;
      chrome.permissions?.onAdded?.removeListener(refresh);
      chrome.permissions?.onRemoved?.removeListener(refresh);
    };
  }, [id]);
  const ask = useCallback(async () => {
    const ok = await requestAccess(id);
    setGranted(ok || (await hasAccess(id)));
    return ok;
  }, [id]);
  const revoke = useCallback(async () => {
    await removeAccess(id);
    setGranted(await hasAccess(id));
  }, [id]);
  return { granted, ask, revoke };
}

/** Applies the user's light or dark choice to the page. "system" leaves it to the browser. */
export function applyTheme(appearance: string | undefined): void {
  const root = document.documentElement;
  if (appearance === 'light' || appearance === 'dark') root.dataset.theme = appearance;
  else delete root.dataset.theme;
}

/** True when the user asked the system for less motion. */
export function prefersReducedMotion(): boolean {
  return typeof matchMedia === 'function' && matchMedia('(prefers-reduced-motion: reduce)').matches;
}
