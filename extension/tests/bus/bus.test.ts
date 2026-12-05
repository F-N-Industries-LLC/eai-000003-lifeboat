/** The message bus between the service worker, the extension's pages and content scripts. */
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { LifeboatError } from '../../src/core/errors';
import { installFakeBrowser } from '../helpers/fake-chrome';
import type { FakeBrowser } from '../helpers/fake-chrome';
import type * as Bus from '../../src/bus/bus';

let fake: FakeBrowser;
let bus: typeof Bus;

beforeEach(async () => {
  vi.resetModules();
  fake = installFakeBrowser();
  bus = await import('../../src/bus/bus');
});

describe('requests', () => {
  it('carry a typed payload to the worker and bring back its answer', async () => {
    bus.handle({ 'routing.test': ({ url }) => ({ ruleId: null, kind: 'miniWindow', value: url }) });
    expect(await bus.request('routing.test', { url: 'https://a.example.com/' })).toEqual({ ruleId: null, kind: 'miniWindow', value: 'https://a.example.com/' });
  });

  it('bring back a refusal as an error with its code and its plain-language message', async () => {
    bus.handle({
      'space.delete': () => {
        throw new LifeboatError('lastSpace', 'This is your only Space.');
      },
    });
    await expect(bus.request('space.delete', { id: 'x' })).rejects.toMatchObject({ code: 'lastSpace', message: 'This is your only Space.' });
  });

  it('never leak an internal error to the page', async () => {
    const quiet = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    bus.handle({
      'archive.clear': () => {
        throw new TypeError('secret internals at /path/file.ts:12');
      },
    });
    await expect(bus.request('archive.clear', {})).rejects.toMatchObject({ code: 'internal', message: 'Something went wrong. Nothing was changed.' });
    expect(quiet).toHaveBeenCalled();
  });

  it('say so when nothing answers, as when the worker is restarting', async () => {
    await expect(bus.request('state.sync', {})).rejects.toMatchObject({ code: 'noAnswer' });
  });

  it('are refused from another extension', async () => {
    const handler = vi.fn(() => undefined);
    bus.handle({ 'state.sync': handler });
    const answers: unknown[] = [];
    const results = fake.events.message.fire({ lifeboat: 1, kind: 'request', type: 'state.sync', payload: {} }, { id: 'some-other-extension' } as chrome.runtime.MessageSender, (r) => answers.push(r));
    expect(results).toEqual([false]);
    expect(handler).not.toHaveBeenCalled();
  });

  it('ignore messages that are not Lifeboat\'s', () => {
    bus.handle({ 'state.sync': () => undefined });
    expect(fake.events.message.fire({ type: 'state.sync' }, {} as chrome.runtime.MessageSender, () => undefined)).toEqual([false]);
    expect(fake.events.message.fire('hello', {} as chrome.runtime.MessageSender, () => undefined)).toEqual([false]);
  });

  it('refuse a second handler for the same request, so two modules cannot both claim it', () => {
    bus.handle({ 'state.sync': () => undefined });
    expect(() => bus.handle({ 'state.sync': () => undefined })).toThrow(/already has a handler/);
  });

  it('can be carried out inside the worker without a message', async () => {
    bus.handle({ 'undo.run': ({ id }) => id === 'yes' });
    expect(await bus.dispatch('undo.run', { id: 'yes' })).toBe(true);
    await expect(bus.dispatch('archive.clear', {})).rejects.toMatchObject({ code: 'unknownRequest' });
  });
});

describe('events', () => {
  it('reach every listener of that type, until it stops listening', () => {
    const seen: string[] = [];
    const stop = bus.on('panel.navigate', ({ view }) => seen.push(view));
    const other = vi.fn();
    bus.on('panel.notice', other);
    bus.emit('panel.navigate', { view: 'archive' });
    stop();
    bus.emit('panel.navigate', { view: 'settings' });
    expect(seen).toEqual(['archive']);
    expect(other).not.toHaveBeenCalled();
  });

  it('are harmless when nobody is listening, in a page or in a tab', () => {
    expect(() => bus.emit('panel.notice', { text: 'hello' })).not.toThrow();
    expect(() => bus.emitToTab(12345, 'commandBar.dismiss', {})).not.toThrow();
  });
});
