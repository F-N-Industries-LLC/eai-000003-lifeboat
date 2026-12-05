/**
 * Runs the real service worker against the fake browser. `boot` starts it as
 * a fresh install; `restartWorker` stops it and starts it again with nothing
 * but storage carried over, which is exactly what the browser does to an idle
 * service worker.
 */
import { IDBFactory } from 'fake-indexeddb';
import { vi } from 'vitest';
import type { RequestPayload, RequestResult, RequestType } from '../../src/bus/protocol';
import type { ArchiveEntry, LifeboatDocument } from '../../src/core/model';
import type { LiveState } from '../../src/background/state';
import type { FakeOptions } from './fake-chrome';
import { FakeBrowser } from './fake-chrome';

export interface Worker {
  fake: FakeBrowser;
  /** Waits until every event handler that has started has finished. */
  settle(): Promise<void>;
  /** Sends a bus request the way a page does, and waits for the worker to go quiet. */
  ask<K extends RequestType>(type: K, payload: RequestPayload<K>): Promise<RequestResult<K>>;
  doc(): Promise<LifeboatDocument>;
  live(): Promise<LiveState>;
  archive(): Promise<ArchiveEntry[]>;
  /** Stops the worker and starts it again: memory is gone, storage stays. */
  restartWorker(): Promise<void>;
  /** Quits the browser and starts it again with the session restored. */
  restartBrowser(options?: { restore?: boolean }): Promise<void>;
  /** One minute passes: the alarm fires. */
  tick(): Promise<void>;
  /** Changes a setting or anything else in the document directly, as an import or another page would. */
  edit(mutate: (doc: LifeboatDocument, now: number) => void): Promise<void>;
}

async function start(fake: FakeBrowser): Promise<() => Promise<void>> {
  vi.resetModules();
  fake.dropListeners();
  (globalThis as { chrome?: unknown }).chrome = fake.chrome;
  await import('../../src/background/service-worker');
  const { whenIdle, busy } = await import('../../src/background/guard');
  return async () => {
    // Handlers can start other handlers (an API call fires an event), so wait
    // until the worker has been quiet across several turns of the event loop.
    let quiet = 0;
    for (let i = 0; i < 500 && quiet < 3; i++) {
      await whenIdle();
      await new Promise((resolve) => setTimeout(resolve, 0));
      quiet = busy() === 0 ? quiet + 1 : 0;
    }
  };
}

export async function boot(options: FakeOptions & { windows?: string[][]; install?: boolean } = {}): Promise<Worker> {
  (globalThis as { indexedDB?: unknown }).indexedDB = new IDBFactory();
  const fake = new FakeBrowser(options);
  for (const urls of options.windows ?? [['https://start.example.com/']]) fake.seedWindow(urls);
  let settle = await start(fake);
  if (options.install ?? true) {
    fake.events.installed.fire({ reason: 'install' });
    await settle();
  }

  const worker: Worker = {
    fake,
    settle: () => settle(),
    async ask(type, payload) {
      const { request } = await import('../../src/bus/bus');
      const result = await request(type, payload);
      await settle();
      return result;
    },
    async doc() {
      return (await import('../../src/storage/store')).loadDocument();
    },
    async live() {
      return (await import('../../src/background/state')).loadLive();
    },
    async archive() {
      return (await import('../../src/storage/archive-db')).allArchiveEntries();
    },
    async restartWorker() {
      await settle();
      settle = await start(fake);
    },
    async restartBrowser(restartOptions) {
      await settle();
      fake.dropListeners();
      fake.restart(restartOptions);
      settle = await start(fake);
      fake.events.startup.fire();
      await settle();
    },
    async tick() {
      fake.fireAlarm('lifeboat.tick');
      await settle();
    },
    async edit(mutate) {
      await (await import('../../src/storage/store')).updateDocument(mutate);
      await settle();
    },
  };
  return worker;
}

/** The Space ids of a document, by name. */
export function spaceIds(doc: LifeboatDocument): Record<string, string> {
  return Object.fromEntries(doc.spaces.map((space) => [space.name, space.id]));
}
