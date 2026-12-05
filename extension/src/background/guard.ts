import type { ModuleId } from '../core/model';
import { isModuleOn } from '../core/model';
import { loadDocument } from '../storage/store';
import { recordError } from './diagnostics';
import { ensureSynced } from './tracker';

/**
 * Wraps a browser-event listener: it runs only while its module is switched
 * on, after the live state has been reconciled with this browser session, and
 * a failure is logged, never thrown into the browser.
 */
export function guard<A extends unknown[]>(moduleId: ModuleId, listener: (...args: A) => void | Promise<void>): (...args: A) => void {
  return (...args: A): void => {
    void quietly(moduleId, async () => {
      const doc = await loadDocument();
      if (!isModuleOn(doc.settings, moduleId)) return;
      await ensureSynced();
      await listener(...args);
    });
  };
}

// How much fire-and-forget work is running right now. This is bookkeeping for
// `whenIdle`, not data: it starts at zero whenever the worker starts.
let running = 0;
let waiters: (() => void)[] = [];

/** Runs something that may fail without letting the failure escape; for fire-and-forget work. */
export function quietly(label: string, work: () => Promise<unknown>): Promise<void> {
  running++;
  const finish = (): void => {
    running--;
    if (running === 0) {
      const ready = waiters;
      waiters = [];
      for (const resolve of ready) resolve();
    }
  };
  let started: Promise<unknown>;
  try {
    started = work();
  } catch (error) {
    started = Promise.reject(error);
  }
  return started.then(
    () => finish(),
    (error: unknown) => {
      console.error(`[lifeboat] ${label}:`, error);
      // What kind of error it was goes in the diagnostics log; what it said does not (it may name a page).
      void recordError(error, label).then(finish, finish);
    },
  );
}

/** How many event handlers are running right now. */
export function busy(): number {
  return running;
}

/** Resolves once every event handler started so far has finished. Tests wait on this. */
export function whenIdle(): Promise<void> {
  if (running === 0) return Promise.resolve();
  return new Promise((resolve) => waiters.push(resolve));
}
