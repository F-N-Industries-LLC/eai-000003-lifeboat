/**
 * Marketing captures of the real extension (`npm run capture`).
 *
 * The built extension is loaded into Chrome for Testing; an invented data set
 * (e2e/fixtures/demo.lifeboat.json) is brought in through the extension's own
 * backup import; real local pages are opened at invented example addresses
 * (e2e/capture/site.ts, through a local proxy, so nothing leaves the machine);
 * and each surface is screenshotted at 2x, in light and in dark, into
 * marketing/captures/extension/, with a manifest.json saying what each is.
 *
 * Every pixel is the extension rendering in the browser. The one exception
 * to "one screenshot, one image" is Peek, which is a small browser window
 * over the page: a headless browser can photograph a page but not its
 * windows together, so that image puts the two real captures where the two
 * windows really are, and the manifest says so.
 *
 * The extension loaded is dist/chrome-e2e: the same code as dist/chrome, with
 * its optional permissions (site access, site icons, native messaging, user
 * scripts) granted at install, because nobody is there to answer the
 * browser's permission prompts. A user grants the same ones from settings.
 */
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import puppeteer from 'puppeteer';
import type { Browser, Frame, Page, WebWorker } from 'puppeteer';
import { afterAll, beforeAll, describe, it } from 'vitest';
import { ask, DIST_E2E, waitFor } from '../harness';
import { startDemoSite } from './site';
import type { DemoSite } from './site';

const OUT = fileURLToPath(new URL('../../../marketing/captures/extension/', import.meta.url));
const DEMO = fileURLToPath(new URL('../fixtures/demo.lifeboat.json', import.meta.url));
const WIDTH = 1440;
const HEIGHT = 900;
const PANEL = { width: 400, height: 900 };

type Theme = 'light' | 'dark';
interface Shot {
  file: string;
  theme: Theme;
  surface: string;
  description: string;
}

const pause = (ms: number): Promise<void> => new Promise((resolve) => setTimeout(resolve, ms));

describe('marketing captures', () => {
  let site: DemoSite;
  let browser: Browser;
  let profile: string;
  let extensionId: string;
  let panel: Page;
  let windowId: number;
  const shots: Shot[] = [];

  const worker = async (): Promise<WebWorker> => {
    const target = await browser.waitForTarget((candidate) => candidate.type() === 'service_worker' && candidate.url().startsWith(`chrome-extension://${extensionId}/`), { timeout: 30_000 });
    return (await target.worker()) as WebWorker;
  };
  const inWorker = async <T, A extends unknown[]>(fn: (...args: A) => Promise<T> | T, ...args: A): Promise<T> => (await worker()).evaluate(fn as never, ...(args as unknown as never[])) as Promise<T>;
  const tabs = (): Promise<{ id: number; url: string; active: boolean; windowId: number; audible: boolean }[]> =>
    inWorker(async () => (await chrome.tabs.query({})).map((tab) => ({ id: tab.id as number, url: tab.url ?? tab.pendingUrl ?? '', active: tab.active, windowId: tab.windowId, audible: tab.audible === true })));
  const tabAt = async (url: string): Promise<{ id: number; url: string }> => {
    let found: { id: number; url: string } | undefined;
    await waitFor(async () => Boolean((found = (await tabs()).find((tab) => tab.url === url))), `a tab at ${url}`, 20_000);
    return found as { id: number; url: string };
  };
  const pageAt = async (url: string): Promise<Page> => {
    const target = await browser.waitForTarget((candidate) => candidate.type() === 'page' && candidate.url() === url, { timeout: 20_000 });
    return (await target.asPage()) as Page;
  };
  const docSpaces = async (): Promise<{ id: string; name: string }[]> => inWorker(async () => ((await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'] as { spaces: { id: string; name: string }[] }).spaces);
  const docItems = async (): Promise<{ id: string; title: string; url?: string | null; kind: string }[]> => inWorker(async () => ((await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'] as { items: { id: string; title: string; url?: string | null; kind: string }[] }).items);
  const spaceId = async (name: string): Promise<string> => ((await docSpaces()).find((space) => space.name === name) as { id: string }).id;
  const itemId = async (title: string): Promise<string> => ((await docItems()).find((item) => item.title === title) as { id: string }).id;
  const focus = async (url: string): Promise<void> => {
    const tab = await tabAt(url);
    await ask(panel, 'tab.focus', { tabId: tab.id });
    await (await pageAt(url)).bringToFront();
  };
  const pressShortcut = async (command: string, tabId: number): Promise<void> => {
    await inWorker(
      async (name, id) => {
        (chrome.commands.onCommand as unknown as { dispatch(name: string, tab: chrome.tabs.Tab): void }).dispatch(name, await chrome.tabs.get(id));
      },
      command,
      tabId,
    );
  };
  const allPages = async (): Promise<Page[]> => (await Promise.all(browser.targets().filter((target) => target.type() === 'page').map((target) => target.asPage().catch(() => null)))).filter((page): page is Page => page !== null);
  const setTheme = async (theme: Theme): Promise<void> => {
    await ask(panel, 'settings.set', { patch: { appearance: theme } });
    for (const page of await allPages()) await page.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: theme }]).catch(() => undefined);
    await pause(400);
  };
  const save = async (page: Page, name: string, theme: Theme, surface: string, description: string): Promise<void> => {
    const file = `${name}-${theme}.png`;
    await page.screenshot({ path: join(OUT, file) });
    shots.push({ file, theme, surface, description });
  };
  const showView = async (view: string, action?: string): Promise<void> => {
    await ask(panel, 'panel.show', { view, ...(action ? { action } : {}), windowId });
    await pause(500);
  };
  const back = async (): Promise<void> => {
    const button = await panel.$('[aria-label="Back to the sidebar"]');
    if (button) await button.click();
    await pause(300);
  };
  const dismissToasts = (): Promise<void> => panel.evaluate(() => document.querySelectorAll<HTMLElement>('.toast [aria-label="Dismiss"]').forEach((button) => button.click()));

  beforeAll(async () => {
    rmSync(OUT, { recursive: true, force: true });
    mkdirSync(OUT, { recursive: true });
    site = await startDemoSite();
    profile = mkdtempSync(join(tmpdir(), 'lifeboat-capture-'));
    browser = await puppeteer.launch({
      headless: true,
      pipe: true,
      protocolTimeout: 60_000,
      userDataDir: profile,
      enableExtensions: [DIST_E2E],
      defaultViewport: null,
      ignoreDefaultArgs: ['--mute-audio'],
      args: [
        '--no-first-run',
        '--no-default-browser-check',
        // In device pixels: with a device scale of 2 this is a 1920 by 1200 screen.
        '--screen-info={3840x2400}',
        '--force-device-scale-factor=2',
        `--proxy-server=http://${site.proxy}`,
        '--proxy-bypass-list=<-loopback>',
        '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
        '--disable-background-networking',
        '--disable-component-update',
        '--disable-sync',
        '--autoplay-policy=no-user-gesture-required',
        '--hide-scrollbars',
        // The invented sites are served over plain HTTP on this machine; the browser would otherwise try HTTPS first and refuse.
        '--disable-features=HttpsUpgrades,HttpsFirstModeV2ForTypicallySecureUsers,HttpsFirstBalancedModeAutoEnable,HttpsFirstBalancedMode,HttpsFirstModeIncognito,HttpsFirstModeV2',
      ],
    });
    const first = await browser.waitForTarget((target) => target.type() === 'service_worker' && target.url().endsWith('/service-worker.js'), { timeout: 30_000 });
    extensionId = new URL(first.url()).host;
    await waitFor(async () => Boolean(await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'])), 'the first-run document');

    // A first page, and the side panel opened on it by the toolbar button, as a person opens it.
    const start = (await browser.pages())[0] ?? (await browser.newPage());
    // The browser keeps a site icon only for a page it has visited, so each saved address is visited once
    // first, in this tab, before anything of Lifeboat's has asked for an icon it would then remember as missing.
    const demo = JSON.parse(readFileSync(DEMO, 'utf8')) as { items: { url?: string | null }[]; archive: { url: string }[] };
    for (const url of [...demo.items.map((item) => item.url), ...demo.archive.map((entry) => entry.url), 'http://shop.example.com/jackets', 'http://podcast.example.org/episode-112', 'http://news.example.org/city/harbour-bridge', 'http://docs.example.com/launch-checklist']) {
      if (!url) continue;
      await start.goto(url, { waitUntil: 'load' });
      await pause(250); // The icon is fetched after the page loads.
    }
    await start.goto('http://tracker.example.com/issue/1042');
    await pause(1000);
    const session = await browser.target().createCDPSession();
    const { targetInfos } = await session.send('Target.getTargets', { filter: [{ type: 'tab' }] });
    const tab = targetInfos.find((info) => info.url === 'http://tracker.example.com/issue/1042');
    await session.send('Extensions.triggerAction', { id: extensionId, targetId: tab?.targetId as string });
    await session.detach();
    const target = await browser.waitForTarget((candidate) => candidate.url() === `chrome-extension://${extensionId}/sidepanel.html`, { timeout: 15_000 });
    panel = (await target.asPage()) as Page;
    await panel.setViewport({ ...PANEL, deviceScaleFactor: 2 });
    await panel.waitForSelector('.app');
    windowId = (await tabs()).find((entry) => entry.url === 'http://tracker.example.com/issue/1042')?.windowId as number;

    // The window's size is set through the browser rather than on the command line, where it would apply to every window, Peek's included.
    await inWorker((id, width, height) => chrome.windows.update(id, { left: 0, top: 0, width, height }), windowId, WIDTH, HEIGHT);
    await pause(500);

    // The invented data set, through Lifeboat's own import.
    await ask(panel, 'backup.apply', { text: readFileSync(DEMO, 'utf8'), mode: 'replace' });
    await ask(panel, 'guide.dismiss', {});
    await pause(800);
    await dismissToasts();
  }, 180_000);

  afterAll(async () => {
    writeFileSync(join(OUT, 'manifest.json'), `${JSON.stringify({ generatedBy: 'extension: npm run capture', browser: 'Chrome for Testing (headless), device scale 2', extension: 'dist/chrome-e2e: the code of dist/chrome, with its optional permissions granted at install because no one can answer the browser’s prompts', data: 'e2e/fixtures/demo.lifeboat.json, brought in through the extension’s own backup import; pages are invented and served on this machine', captures: shots }, null, 2)}\n`);
    await browser?.close();
    await site?.close();
    if (profile) rmSync(profile, { recursive: true, force: true, maxRetries: 5 });
  });

  it('captures every surface in light and dark', async () => {
    // ── Work, with a few of its pinned tabs and some ordinary tabs open ──
    const work = await spaceId('Work');
    await ask(panel, 'space.activate', { id: work, windowId });
    for (const title of ['Roadmap 2027', 'Issue tracker', 'Team wiki']) await ask(panel, 'item.open', { id: await itemId(title), windowId });
    for (const url of ['http://docs.example.com/launch-checklist', 'http://shop.example.com/jackets']) {
      await inWorker((address, win) => chrome.tabs.create({ url: address, windowId: win, active: false }), url, windowId);
      await tabAt(url);
    }
    // The wiki tab the panel was opened on was an ordinary tab; the pinned "Wiki" item has its own now.
    await pause(1500);
    await focus('http://docs.example.com/roadmap');
    // Expand the Engineering folder's tree but keep Reference closed, as people do.
    await pause(800);

    // ── Personal: the paper with a Boost, and two players ──
    const personal = await spaceId('Personal');
    await ask(panel, 'space.activate', { id: personal, windowId });
    for (const url of ['http://news.example.org/city/harbour-bridge', 'http://music.example.net/player', 'http://podcast.example.org/episode-112']) {
      await inWorker((address, win) => chrome.tabs.create({ url: address, windowId: win, active: false }), url, windowId);
      await tabAt(url);
    }
    await ask(panel, 'item.open', { id: await itemId('Weeknight dinners'), windowId });
    // Entering a Space with no tab in it gave it a new tab; the Space has pages of its own now.
    const blank = (await tabs()).filter((entry) => entry.url.startsWith('chrome://newtab')).map((entry) => entry.id);
    if (blank.length > 0) await inWorker((ids) => chrome.tabs.remove(ids), blank);
    // A background tab may hold its media back until it has been shown once.
    for (const url of ['http://music.example.net/player', 'http://podcast.example.org/episode-112']) {
      await focus(url);
      await pause(800);
    }
    await waitFor(async () => (await tabs()).filter((entry) => entry.audible).length === 2, 'both players to be audible', 30_000);
    // Media Session handlers set before Lifeboat was looking show after one reload.
    for (const url of ['http://music.example.net/player', 'http://podcast.example.org/episode-112']) await (await pageAt(url)).reload({ waitUntil: 'load' });
    await waitFor(async () => (await tabs()).filter((entry) => entry.audible).length === 2, 'both players to be audible again', 30_000);
    await ask(panel, 'space.activate', { id: work, windowId });
    await focus('http://docs.example.com/roadmap');
    await pause(1000);

    for (const theme of ['light', 'dark'] as const) {
      await setTheme(theme);
      await dismissToasts();

      // The sidebar.
      await ask(panel, 'space.activate', { id: work, windowId });
      await focus('http://docs.example.com/roadmap');
      await pause(900);
      await save(panel, 'sidebar', theme, 'side panel', 'The sidebar in the Work Space: favorites, pinned tabs in folders, open tabs, the Space switcher and the players at the bottom.');

      // The command bar, over the page.
      const roadmap = await tabAt('http://docs.example.com/roadmap');
      const roadmapPage = await pageAt('http://docs.example.com/roadmap');
      await pressShortcut('commandBar.open', roadmap.id);
      await roadmapPage.waitForSelector('lifeboat-command-bar', { timeout: 15_000 });
      let bar: Frame | undefined;
      await waitFor(() => Boolean((bar = roadmapPage.frames().find((frame) => frame.url().includes('/commandbar.html') && !frame.detached))), 'the command bar frame');
      const barFrame = bar as Frame;
      await barFrame.waitForSelector('[role="combobox"]');
      await pause(400);
      await roadmapPage.bringToFront();
      await (await barFrame.$('[role="combobox"]'))?.click();
      await roadmapPage.keyboard.type('docs', { delay: 40 });
      await barFrame.waitForFunction(() => (document.querySelector('[role="combobox"]') as HTMLInputElement | null)?.value === 'docs');
      await pause(700);
      await save(roadmapPage, 'command-bar', theme, 'page with overlay', 'The command bar over a page: one search across open tabs, pinned tabs, the archive and commands.');
      // Escape clears what was typed, a second Escape closes the bar.
      for (let i = 0; i < 3 && (await roadmapPage.$('lifeboat-command-bar')); i++) {
        await roadmapPage.keyboard.press('Escape').catch(() => undefined);
        await pause(400);
      }

      // The archive and settings.
      await showView('archive');
      await save(panel, 'archive', theme, 'side panel', 'The archive: tabs closed by hand, by Clear or for being idle, searchable and restored in place.');
      await back();
      await showView('settings');
      await save(panel, 'settings', theme, 'side panel', 'Settings, in plain words, including what the browser decides instead of Lifeboat.');
      await back();

      // Peek over the pinned wiki page.
      await focus('http://wiki.example.com/');
      // The pinned item's tab is the one on screen; the page it shows is the visible one of that address.
      const candidates = (await allPages()).filter((page) => page.url() === 'http://wiki.example.com/');
      const visibility = await Promise.all(candidates.map((page) => page.evaluate(() => document.visibilityState === 'visible').catch(() => false)));
      const wikiPage = candidates[visibility.indexOf(true)] ?? (candidates[0] as Page);
      await wikiPage.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: theme }]);
      await wikiPage.evaluate(() => document.getElementById('outbound')?.scrollIntoView({ block: 'center' }));
      await wikiPage.click('#outbound');
      const peekPage = await pageAt('http://blog.example.org/2026/calm-interfaces');
      await peekPage.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: theme }]);
      await pause(1200);
      const bounds = await inWorker(async () => {
        const all = await chrome.windows.getAll({ populate: true });
        const peek = all.find((win) => win.tabs?.some((entry) => (entry.url ?? '').includes('calm-interfaces')));
        const main = all.find((win) => win.tabs?.some((entry) => (entry.url ?? '') === 'http://wiki.example.com/' && entry.active));
        return { peek: { left: peek?.left ?? 0, top: peek?.top ?? 0, width: peek?.width ?? 0, height: peek?.height ?? 0 }, main: { left: main?.left ?? 0, top: main?.top ?? 0, width: main?.width ?? 0, height: main?.height ?? 0 } };
      });
      // Where each page's content sits inside its window: the browser's own bars are above it.
      const mainInner = await wikiPage.evaluate(() => ({ width: innerWidth, height: innerHeight }));
      const peekInner = await peekPage.evaluate(() => ({ width: innerWidth, height: innerHeight }));
      const offset = {
        x: bounds.peek.left + (bounds.peek.width - peekInner.width) / 2 - bounds.main.left,
        y: bounds.peek.top + (bounds.peek.height - peekInner.height) - (bounds.main.top + (bounds.main.height - mainInner.height)),
      };
      const under = join(profile, `peek-under-${theme}.png`);
      const over = join(profile, `peek-over-${theme}.png`);
      await wikiPage.screenshot({ path: under });
      await peekPage.screenshot({ path: over });
      await composePeek(under, over, offset, join(OUT, `peek-${theme}.png`), theme);
      shots.push({ file: `peek-${theme}.png`, theme, surface: 'page and Peek window (two real captures placed where the two windows are)', description: 'Peek: a link from a pinned page opens in a preview over the dimmed page, without leaving it.' });
      await peekPage.bringToFront();
      await peekPage.keyboard.press('Escape');
      await waitFor(async () => !(await tabs()).some((entry) => entry.url.includes('calm-interfaces')), 'the preview to close');

      // A Boost being edited, for the newspaper in Personal.
      await ask(panel, 'space.activate', { id: personal, windowId });
      await focus('http://news.example.org/city/harbour-bridge');
      const news = await tabAt('http://news.example.org/city/harbour-bridge');
      await ask(panel, 'command.run', { id: 'boosts.open', tabId: news.id, windowId });
      await panel.waitForSelector('[data-boost-site="news.example.org"]', { timeout: 15_000 });
      await pause(800);
      await save(panel, 'boost-editor', theme, 'side panel', 'A Boost being edited: tint, font, text size and Zap for one site, applied as the page loads.');
      await save(await pageAt('http://news.example.org/city/harbour-bridge'), 'boosted-page', theme, 'page', 'The same site with its Boost on: warmer tint, a serif face, slightly larger text, the subscription banner zapped.');
      await back();

      // The players.
      await pause(500);
      await save(panel, 'media', theme, 'side panel', 'Media rows at the foot of the sidebar: what plays in which tab, with play, pause, mute, next and go to tab.');

      // The recent-tab picker, drawn over the page.
      await ask(panel, 'space.activate', { id: work, windowId });
      for (const url of ['http://tracker.example.com/board', 'http://wiki.example.com/', 'http://docs.example.com/roadmap']) {
        await focus(url);
        await pause(300);
      }
      const from = await tabAt('http://docs.example.com/roadmap');
      const fromPage = await pageAt('http://docs.example.com/roadmap');
      await fromPage.keyboard.down('Alt');
      await pressShortcut('tab.showRecent', from.id);
      await pause(150);
      const landed = (await tabs()).find((entry) => entry.active && entry.windowId === windowId) as { id: number; url: string };
      await pressShortcut('tab.showRecent', landed.id);
      const host = await pageAt(landed.url);
      await host.emulateMediaFeatures([{ name: 'prefers-color-scheme', value: theme }]);
      await host.waitForSelector('lifeboat-recent-tabs', { timeout: 15_000 });
      let picker: Frame | undefined;
      await waitFor(() => Boolean((picker = host.frames().find((frame) => frame.url().includes('/recent.html') && !frame.detached))), 'the picker frame');
      await (picker as Frame).waitForSelector('[role="option"][aria-selected="true"]');
      await pause(600);
      await save(host, 'recent-picker', theme, 'page with overlay', 'The recent-tab picker: tap to go back one tab, hold and repeat to walk further, let go to switch.');
      await (picker as Frame).page().keyboard.press('Escape').catch(() => undefined);
      // Alt goes up where it went down too: the walk ends, and the page object forgets the key.
      await host.keyboard.up('Alt');
      if (host !== fromPage) await fromPage.keyboard.up('Alt');
      await pause(800);
    }
  }, 600_000);
});

/** Puts the Peek window's capture over the page's, where the two windows really are, in a plain browser with no extension. */
async function composePeek(under: string, over: string, offset: { x: number; y: number }, out: string, theme: Theme): Promise<void> {
  const composer = await puppeteer.launch({ headless: true, pipe: true, args: ['--force-device-scale-factor=2', '--host-resolver-rules=MAP * ~NOTFOUND'] });
  try {
    const page = await composer.newPage();
    const data = (path: string): string => `data:image/png;base64,${readFileSync(path).toString('base64')}`;
    // Each capture is at device scale 2: shown at half its pixel size, it is drawn pixel for pixel.
    const size = (path: string): { width: number; height: number } => {
      const png = readFileSync(path);
      return { width: png.readUInt32BE(16) / 2, height: png.readUInt32BE(20) / 2 };
    };
    const base = size(under);
    const top = size(over);
    await page.setViewport({ width: base.width, height: base.height, deviceScaleFactor: 2 });
    const x = Math.round(offset.x);
    const y = Math.round(offset.y);
    await page.setContent(
      `<!doctype html><html><body style="margin:0;background:${theme === 'dark' ? '#000' : '#fff'}">
        <img src="${data(under)}" style="position:absolute;left:0;top:0;width:${base.width}px;height:${base.height}px">
        <img src="${data(over)}" style="position:absolute;left:${x}px;top:${y}px;width:${top.width}px;height:${top.height}px;border-radius:12px;box-shadow:0 24px 70px rgba(0,0,0,.35),0 0 0 1px rgba(0,0,0,.12)">
      </body></html>`,
      { waitUntil: 'load' },
    );
    await page.screenshot({ path: out });
  } finally {
    await composer.close();
  }
}
