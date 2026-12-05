// @vitest-environment happy-dom
/**
 * Zap's page script (E4 requirement 3): what the page shows changes at the
 * click, and what is saved follows in the same order however slowly the
 * service worker answers.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

interface Sent {
  type: string;
  selector: string;
  answer(result?: { ok: false; error: { code: string; message: string } }): Promise<void>;
}

let sent: Sent[] = [];
let under: Element | null = null;

const tick = async (): Promise<void> => {
  for (let i = 0; i < 5; i++) await Promise.resolve();
  await new Promise((resolve) => setTimeout(resolve, 0));
};

beforeEach(() => {
  sent = [];
  under = null;
  document.body.innerHTML = '<main><div id="banner">Cookies</div><div id="promo">Buy</div><p id="text">Story</p></main>';
  (document as unknown as { elementFromPoint: () => Element | null }).elementFromPoint = () => under;
  (globalThis as { chrome?: unknown }).chrome = {
    runtime: {
      sendMessage: (envelope: { type: string; payload: { selector: string } }) =>
        new Promise((resolve) => {
          sent.push({
            type: envelope.type,
            selector: envelope.payload.selector,
            answer: async (result) => {
              resolve(result ?? { ok: true, data: null });
              await tick();
            },
          });
        }),
    },
  };
});

afterEach(() => {
  const running = (globalThis as unknown as Record<string, { stop(): void } | undefined>).__lifeboatZap;
  running?.stop();
  document.body.innerHTML = '';
});

/** What the service worker does when the user starts (or ends) Zap: it injects the file. */
async function inject(): Promise<void> {
  vi.resetModules();
  await import('../../src/content/zap');
}

function zap(id: string): HTMLElement {
  const element = document.getElementById(id) as HTMLElement;
  under = element;
  element.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, clientX: 10, clientY: 10 }));
  return element;
}

const undo = (): boolean => window.dispatchEvent(new KeyboardEvent('keydown', { key: 'z', ctrlKey: true, bubbles: true, cancelable: true }));
const hidden = (element: HTMLElement): boolean => element.style.getPropertyValue('display') === 'none';
const log = (): string[] => sent.map((message) => `${message.type} ${message.selector}`);

describe('Zap in the page', () => {
  it('hides the clicked element at once, keeps the page from acting on the click, and saves a selector for it', async () => {
    await inject();
    const host = document.querySelector('lifeboat-zap') as HTMLElement;
    expect(host).not.toBeNull();
    // Closed to the page.
    expect(host.shadowRoot).toBeNull();
    let pageSawClick = false;
    document.getElementById('banner')?.addEventListener('click', () => (pageSawClick = true));

    const banner = zap('banner');
    expect(hidden(banner)).toBe(true);
    expect(banner.style.getPropertyPriority('display')).toBe('important');
    expect(pageSawClick).toBe(false);
    await tick();
    expect(log()).toEqual(['boosts.zap #banner']);
  });

  it('Undo straight after a click shows the element at once, and the two requests arrive in order', async () => {
    await inject();
    const banner = zap('banner');
    await tick();
    // The service worker has not answered the Zap yet.
    undo();
    expect(hidden(banner)).toBe(false);
    await tick();
    expect(log()).toEqual(['boosts.zap #banner']);
    await sent[0]!.answer();
    expect(log()).toEqual(['boosts.zap #banner', 'boosts.unzap #banner']);
  });

  it('Undo takes back the newest Zap, also while earlier ones are still being saved', async () => {
    await inject();
    const banner = zap('banner');
    const promo = zap('promo');
    undo();
    expect(hidden(banner)).toBe(true);
    expect(hidden(promo)).toBe(false);
    await tick();
    await sent[0]!.answer();
    await sent[1]!.answer();
    expect(log()).toEqual(['boosts.zap #banner', 'boosts.zap #promo', 'boosts.unzap #promo']);
    // A second Undo takes back the first.
    undo();
    expect(hidden(banner)).toBe(false);
    await sent[2]!.answer();
    expect(log().at(-1)).toBe('boosts.unzap #banner');
  });

  it('a Zap that could not be saved comes back into view, and is not offered to Undo', async () => {
    await inject();
    const banner = zap('banner');
    await tick();
    await sent[0]!.answer({ ok: false, error: { code: 'noAccess', message: 'Lifeboat needs access to this site first.' } });
    expect(hidden(banner)).toBe(false);
    // Ctrl+Z with nothing zapped is the page's own key again.
    expect(undo()).toBe(true);
    await tick();
    expect(log()).toEqual(['boosts.zap #banner']);
  });

  it('injecting the file again, or Escape, ends Zap and lets go of the inline styles (the saved Boost hides the elements)', async () => {
    await inject();
    const banner = zap('banner');
    await tick();
    await sent[0]!.answer();
    await inject();
    expect(document.querySelector('lifeboat-zap')).toBeNull();
    expect(banner.style.getPropertyValue('display')).toBe('');
    // A click is the page's again.
    let pageSawClick = false;
    banner.addEventListener('click', () => (pageSawClick = true));
    banner.click();
    expect(pageSawClick).toBe(true);
    expect(sent).toHaveLength(1);

    await inject();
    expect(document.querySelector('lifeboat-zap')).not.toBeNull();
    window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }));
    expect(document.querySelector('lifeboat-zap')).toBeNull();
  });
});
