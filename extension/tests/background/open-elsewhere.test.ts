/** "Open in another browser" (X3) in the worker: the link goes to the paired app, and only while paired. */
import { describe, expect, it, vi } from 'vitest';
import { KEYS } from '../../src/storage/keys';
import { boot } from '../helpers/worker';

async function setUp(paired: boolean) {
  const worker = await boot({ windows: [['https://start.example.com/', 'https://news.example.com/story']] });
  if (paired) await worker.fake.local.set({ [KEYS.pairing]: { enabled: true, status: 'paired' } });
  const windowId = [...worker.fake.windows.keys()][0] as number;
  const update = vi.spyOn(worker.fake.chrome.tabs, 'update').mockImplementation((async () => undefined) as never);
  return { worker, windowId, update };
}

describe('opening in another browser through the app (X3)', () => {
  it('hands the lifeboat://open link to the browser from the active tab, which stays where it is', async () => {
    const { worker, windowId, update } = await setUp(true);
    const active = worker.fake.activeTab(windowId)!;
    const tabsBefore = worker.fake.tabs.size;
    await worker.ask('openElsewhere.open', { url: 'https://news.example.com/story', browser: 'brave', profile: 'Profile 2', windowId });
    expect(update).toHaveBeenCalledWith(active.id, { url: 'lifeboat://open?url=https%3A%2F%2Fnews.example.com%2Fstory&browser=brave&profile=Profile%202' });
    expect(worker.fake.tabs.size).toBe(tabsBefore);
  });

  it('is refused while the app is not connected, and opens nothing', async () => {
    const { worker, windowId, update } = await setUp(false);
    await expect(worker.ask('openElsewhere.open', { url: 'https://news.example.com/', browser: 'brave', windowId })).rejects.toMatchObject({ code: 'notPaired' });
    await worker.fake.local.set({ [KEYS.pairing]: { enabled: true, status: 'disconnected' } });
    await expect(worker.ask('openElsewhere.open', { url: 'https://news.example.com/', browser: 'brave', windowId })).rejects.toMatchObject({ code: 'notPaired' });
    expect(update).not.toHaveBeenCalled();
  });

  it('refuses an address that is not a web page and a browser that does not exist', async () => {
    const { worker, windowId, update } = await setUp(true);
    await expect(worker.ask('openElsewhere.open', { url: 'chrome://settings/', browser: 'brave', windowId })).rejects.toMatchObject({ code: 'badAddress' });
    await expect(worker.ask('openElsewhere.open', { url: 'https://news.example.com/', browser: 'netscape', windowId })).rejects.toMatchObject({ code: 'unknownBrowser' });
    expect(update).not.toHaveBeenCalled();
  });

  it('is a privileged request: a web page’s content script cannot ask for it', async () => {
    const { worker, update } = await setUp(true);
    const [tab] = [...worker.fake.tabs.values()];
    const answer = await worker.fake.sendFromTab(tab!.id, { lifeboat: 1, kind: 'request', type: 'openElsewhere.open', payload: { url: 'https://evil.example/', browser: 'brave' } });
    expect(answer).toMatchObject({ ok: false, error: { code: 'forbidden' } });
    expect(update).not.toHaveBeenCalled();
  });
});
