/**
 * Loads dist/chrome into Chrome for Testing and gives the tests a handle on
 * the extension's service worker, its real side panel and its other pages.
 *
 * The side panel is opened the way a person opens it: by the toolbar button,
 * which the DevTools protocol can press (`Extensions.triggerAction`). The
 * protocol cannot press a browser-level keyboard shortcut, so a test delivers
 * the command to the service worker's `chrome.commands.onCommand` listeners,
 * which is the browser's own next step after the key press.
 *
 * Web pages in the tests come from two servers started here, one reached as
 * 127.0.0.1 and one as localhost on another port, so "a different site" is
 * real and a run touches no outside network.
 *
 * The in-page features (Peek, Split View, Boosts, media controls, pairing)
 * are tested on the `e2e` build, dist/chrome-e2e, which is the same code with
 * the optional permissions granted at install: nobody is there to answer the
 * browser's permission prompt. That those prompts are asked, for one site at
 * a time and at the moment of need, is covered by the unit tests.
 */
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import puppeteer from 'puppeteer';
import type { Browser, Page, WebWorker } from 'puppeteer';

export const DIST = fileURLToPath(new URL('../dist/chrome', import.meta.url));
export const DIST_E2E = fileURLToPath(new URL('../dist/chrome-e2e', import.meta.url));
const FAKE_APP = fileURLToPath(new URL('./fake-app.mjs', import.meta.url));
export const SHARED = fileURLToPath(new URL('../../shared/', import.meta.url));
export const EXTENSION_ID_FILE = `${SHARED}schema/extension-id.json`;

/** Set LIFEBOAT_SHOTS to a folder to keep screenshots of what the tests saw. */
const SHOTS = process.env.LIFEBOAT_SHOTS;

/**
 * Set LIFEBOAT_E2E_BROWSER to the executable of another Chromium-family browser (Brave, Edge,
 * Vivaldi, Opera...) to run the suite against it instead of Chrome for Testing. Every run still
 * gets a fresh temporary profile, never the browser's own. The extension is loaded the same way
 * for every browser: over the DevTools pipe (`Extensions.loadUnpacked`), which needs no
 * `--load-extension` and no feature switch.
 */
export const BROWSER = process.env.LIFEBOAT_E2E_BROWSER || undefined;
if (BROWSER && !existsSync(BROWSER)) throw new Error(`LIFEBOAT_E2E_BROWSER is ${BROWSER}, which does not exist.`);
/** Set LIFEBOAT_E2E_HEADFUL=1 to run with real windows on screen, to tell a headless quirk from a real difference. */
const HEADLESS = process.env.LIFEBOAT_E2E_HEADFUL !== '1';
/**
 * How the side panel is opened. By default the toolbar button is pressed through the DevTools
 * protocol (`Extensions.triggerAction`), as a person presses it. Vivaldi 8.3 draws its own toolbar
 * and its browser process exits on that call (with or without a side panel behind the button), so
 * LIFEBOAT_E2E_PANEL=gesture opens the same real side panel with `chrome.sidePanel.open()` from a
 * trusted click in a page of the extension instead.
 */
const PANEL_ROUTE = process.env.LIFEBOAT_E2E_PANEL === 'gesture' ? 'gesture' : 'button';

export interface LaunchOptions {
  /** `e2e` loads dist/chrome-e2e, where the optional permissions are already granted. */
  build?: 'chrome' | 'e2e';
  /** Lets the browser play sound (very quietly), so `tabs.audible` is real. */
  sound?: boolean;
  /** Registers a native messaging host in the test profile that plays the Lifeboat app. */
  app?: boolean;
}

/** One message the fake app received from the extension, and when. */
export interface Received {
  at: number;
  message: { v: number; type: string; id?: string; replyTo?: string; payload?: Record<string, unknown> };
}

/** The test's handle on the fake Lifeboat app (e2e/fake-app.mjs), which the browser starts as a native host. */
export interface FakeApp {
  /** Everything the extension has sent the app so far, oldest first. */
  received(): Received[];
  of(type: string): Received[];
  /** The app sends the extension a message. */
  send(type: string, payload?: unknown, id?: string): void;
  /** The app sends exactly this, whatever it is: for messages no well-behaved version 1 app would send. */
  sendRaw(message: unknown): void;
  /** Sends a command and waits for its result. */
  command(name: string, args: Record<string, unknown>): Promise<{ ok: boolean; data?: Record<string, unknown>; error?: string }>;
  /** The app is quit: the host exits and the extension's port closes. With `stayDown`, the app is not running when the host is started again. */
  quit(options?: { stayDown?: boolean }): void;
  /** The app is opened again after `quit({ stayDown: true })`. */
  reopen(): void;
  /** Whether the app's user says no to the next pairing question. */
  decline(on: boolean): void;
  /** The token the app gave this browser when its user said yes, or null. */
  token(): string | null;
  /** The document the app holds: the last one the extension sent it. */
  document(): Record<string, unknown> | null;
  /** How many times the browser has started the host. */
  starts(): number;
}

export interface Harness {
  browser: Browser;
  id: string;
  /** The address of a page on the second local site: another host name and another port. */
  other(path: string): string;
  /** The fake Lifeboat app; only with `app: true`. */
  app: FakeApp;
  /** Flips the browser's own "Allow User Scripts" switch for Lifeboat, as a person does on the extensions page. */
  allowUserScripts(): Promise<void>;
  /** The open page showing this address, once it exists. */
  pageAt(url: string): Promise<Page>;
  /** The service worker, woken if it had gone to sleep. */
  worker(): Promise<WebWorker>;
  /**
   * Stops the service worker the way the browser stops an idle one, from the browser's own
   * service-worker page. The next event starts a fresh worker with nothing but storage.
   * `worker()` cannot reach that new worker (the automation library keeps hold of the old one),
   * so a test that calls this looks at the extension's pages and at what the fake app received.
   */
  stopWorker(): Promise<void>;
  /** Lets a worker that has just been started again run: under automation it waits for a debugger first. */
  releaseWorker(): Promise<void>;
  /** Opens a page of the extension in a tab, for example `sidepanel.html`. */
  open(path: string, size?: { width: number; height: number }): Promise<Page>;
  /** The address of a page on the local test site; its title is made from the path. */
  site(path: string): string;
  /** Presses Lifeboat's toolbar button on a tab, which opens the side panel, and returns the panel's page. */
  sidePanel(): Promise<Page>;
  shot(page: Page, name: string): Promise<void>;
  /**
   * Quits the browser as a person does, waits, and starts it again on the same profile with its
   * windows restored. Pages and workers got before this are gone; `browser` is the new one.
   */
  restart(quitForMs?: number): Promise<void>;
  close(): Promise<void>;
}

/** A quiet 440 Hz tone, half a minute long: loud enough for the browser to call the tab audible, too quiet to bother anyone. */
function tone(): Buffer {
  const rate = 8000;
  const samples = rate * 30;
  const wav = Buffer.alloc(44 + samples * 2);
  wav.write('RIFF', 0);
  wav.writeUInt32LE(36 + samples * 2, 4);
  wav.write('WAVEfmt ', 8);
  wav.writeUInt32LE(16, 16);
  wav.writeUInt16LE(1, 20);
  wav.writeUInt16LE(1, 22);
  wav.writeUInt32LE(rate, 24);
  wav.writeUInt32LE(rate * 2, 28);
  wav.writeUInt16LE(2, 32);
  wav.writeUInt16LE(16, 34);
  wav.write('data', 36);
  wav.writeUInt32LE(samples * 2, 40);
  for (let i = 0; i < samples; i++) wav.writeInt16LE(Math.round(Math.sin((i * 2 * Math.PI * 440) / rate) * 90), 44 + i * 2);
  return wav;
}

const html = (title: string, body: string, head = ''): string => `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${title}</title>${head}</head><body>${body}</body></html>`;

/**
 * The pages of the local test sites. Both servers serve the same pages;
 * `elsewhere` is the address of the other one, for links that leave the site.
 */
function respond(request: IncomingMessage, response: ServerResponse, elsewhere: string, wav: Buffer): void {
  const [path = '/', query = ''] = (request.url ?? '/').split('?');
  const send = (body: string, headers: Record<string, string> = {}): void => {
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', ...headers });
    response.end(body);
  };
  switch (path) {
    case '/tone.wav':
      response.writeHead(200, { 'content-type': 'audio/wav', 'content-length': wav.length });
      response.end(wav);
      return;
    case '/pinned-app':
      // What a pinned web app looks like to Peek: a link within the site, one to another site, and one that opens a new tab.
      send(
        html(
          'Pinned app',
          `<h1>Pinned app</h1>
           <p><a id="same" href="/same-site-page">Same site</a></p>
           <p><a id="other" href="${elsewhere}/article">Another site</a></p>
           <p><a id="who" href="${elsewhere}/whoami">Who am I there</a></p>
           <p><a id="blank" target="_blank" href="${elsewhere}/article-in-new-tab">Another site, new tab</a></p>`,
        ),
      );
      return;
    case '/login':
      send(html('Signed in', '<h1>Signed in</h1>'), { 'set-cookie': 'session=lifeboat-user; Path=/; SameSite=Lax' });
      return;
    case '/whoami': {
      // A page that refuses to be framed, as most signed-in sites do. Peek shows it anyway, with these headers intact.
      const session = /(?:^|;\s*)session=([^;]+)/.exec(request.headers.cookie ?? '')?.[1];
      send(html('Who am I', `<h1>Who am I</h1><p id="who">${session ? `Signed in as ${session}` : 'Signed out'}</p>`), { 'x-frame-options': 'DENY', 'content-security-policy': "frame-ancestors 'none'" });
      return;
    }
    case '/boostable':
      // Records what could be seen at every frame from the first, so a test can tell whether the unboosted page ever showed.
      send(
        html(
          'Boostable page',
          `<h1 id="headline">Boostable page</h1>
           <aside id="banner" class="cookie-banner">We value your privacy. <button type="button">Accept</button></aside>
           <div id="promo" data-testid="promo">Subscribe to our newsletter</div>
           <p id="text">Body text of the page, long enough to measure.</p>
           <script>sample('parsed');</script>`,
          `<style>body { background: rgb(255, 255, 255); color: rgb(20, 20, 20); font-family: Helvetica, Arial, sans-serif; } #banner { display: block; padding: 20px; background: #fde68a; }</style>
           <script>
             window.__samples = [];
             function sample(when) {
               const root = document.documentElement;
               const banner = document.getElementById('banner');
               const rootShown = getComputedStyle(root).visibility !== 'hidden';
               window.__samples.push({
                 when,
                 rootShown,
                 bannerShown: Boolean(banner) && rootShown && getComputedStyle(banner).display !== 'none',
                 background: document.body ? getComputedStyle(document.body).backgroundColor : null,
                 boosted: Boolean(root.querySelector('style[data-lifeboat-boost]')),
               });
             }
             sample('head');
             let frames = 0;
             requestAnimationFrame(function frame() { sample('frame ' + frames); if (++frames < 40) requestAnimationFrame(frame); });
           </script>`,
        ),
      );
      return;
    case '/player': {
      // Plays a tone, and a small video drawn on a canvas. With ?session=1 it offers "next" and "previous" like a music site.
      const session = query.includes('session=1');
      send(
        html(
          'Player page',
          `<h1>Player page</h1>
           <audio id="audio" src="/tone.wav" loop autoplay></audio>
           <canvas id="canvas" width="320" height="180"></canvas>
           <video id="video" muted playsinline width="320"></video>
           <script>
             const canvas = document.getElementById('canvas');
             const paint = canvas.getContext('2d');
             let n = 0;
             setInterval(() => { paint.fillStyle = 'hsl(' + ((n++ * 7) % 360) + ', 80%, 50%)'; paint.fillRect(0, 0, 320, 180); }, 100);
             const video = document.getElementById('video');
             video.srcObject = canvas.captureStream(10);
             video.play();
             window.__track = 1;
             ${
               session
                 ? `const show = () => { navigator.mediaSession.metadata = new MediaMetadata({ title: 'Track ' + window.__track, artist: 'The Test Band' }); };
                    show();
                    navigator.mediaSession.setActionHandler('nexttrack', () => { window.__track += 1; show(); });
                    navigator.mediaSession.setActionHandler('previoustrack', () => { window.__track -= 1; show(); });`
                 : ''
             }
           </script>`,
        ),
      );
      return;
    }
    default: {
      const name = decodeURIComponent(path).replace(/^\//, '').replace(/[-/]/g, ' ').trim() || 'Home page';
      const title = name.charAt(0).toUpperCase() + name.slice(1);
      send(html(title, `<h1>${title}</h1><p><a href="/linked-page">A link</a></p>`));
    }
  }
}

/** Puts the fake app's native messaging host where this test browser looks for one. */
function installFakeApp(userDataDir: string, extensionId: string): FakeApp {
  const dir = join(userDataDir, 'lifeboat-fake-app');
  const outbox = join(dir, 'outbox');
  mkdirSync(outbox, { recursive: true });
  const hosts = join(userDataDir, 'NativeMessagingHosts');
  mkdirSync(hosts, { recursive: true });
  // The browser starts a host by path, with no arguments of ours: a small launcher carries them.
  // The script is copied into the profile first: a host process the browser starts may not be
  // allowed to read the checkout (on an external volume macOS asks the user, and nobody answers).
  const script = join(dir, 'fake-app.mjs');
  copyFileSync(FAKE_APP, script);
  const launcher = join(dir, 'lifeboat-host');
  writeFileSync(launcher, `#!/bin/sh\nexport LIFEBOAT_FAKE_APP_DIR='${dir}'\nexec '${process.execPath}' '${script}' "$@"\n`);
  chmodSync(launcher, 0o755);
  writeFileSync(
    join(hosts, 'com.lifeboat.host.json'),
    JSON.stringify({ name: 'com.lifeboat.host', description: 'Lifeboat pairing host (test double)', path: launcher, type: 'stdio', allowed_origins: [`chrome-extension://${extensionId}/`] }),
  );

  const log = join(dir, 'received.jsonl');
  let sent = 0;
  const received = (): Received[] =>
    existsSync(log)
      ? readFileSync(log, 'utf8')
          .split('\n')
          .filter(Boolean)
          .map((line) => JSON.parse(line) as Received)
      : [];
  const sendRaw = (message: unknown): void => {
    sent += 1;
    const name = `${String(Date.now()).padStart(15, '0')}-${String(sent).padStart(6, '0')}`;
    // Written under another name first, so the app never reads half a file.
    writeFileSync(join(dir, `${name}.tmp`), JSON.stringify(message));
    renameSync(join(dir, `${name}.tmp`), join(outbox, `${name}.json`));
  };
  const send = (type: string, payload: unknown = {}, id?: string): void => sendRaw({ v: 1, type, ...(id ? { id } : {}), payload });
  return {
    received,
    of: (type) => received().filter((entry) => entry.message.type === type),
    send,
    sendRaw,
    async command(name, args) {
      const id = `e2e-${Date.now()}-${++sent}`;
      send('command', { name, args }, id);
      let reply: Received | undefined;
      await waitFor(() => Boolean((reply = received().find((entry) => entry.message.type === 'result' && entry.message.replyTo === id))), `the result of ${name}`);
      return (reply as Received).message.payload as { ok: boolean; data?: Record<string, unknown>; error?: string };
    },
    quit: (options = {}) => {
      if (options.stayDown) writeFileSync(join(dir, 'down'), '');
      writeFileSync(join(outbox, 'quit'), '');
    },
    reopen: () => rmSync(join(dir, 'down'), { force: true }),
    decline: (on) => (on ? writeFileSync(join(dir, 'decline'), '') : rmSync(join(dir, 'decline'), { force: true })),
    token: () => (existsSync(join(dir, 'token')) ? readFileSync(join(dir, 'token'), 'utf8') : null),
    document: () => (existsSync(join(dir, 'document.json')) ? (JSON.parse(readFileSync(join(dir, 'document.json'), 'utf8')) as Record<string, unknown>) : null),
    starts: () => (existsSync(join(dir, 'starts')) ? readFileSync(join(dir, 'starts'), 'utf8').length : 0),
  };
}

const noApp: FakeApp = {
  received: () => [],
  of: () => [],
  send: () => {
    throw new Error('This browser was launched without the fake app.');
  },
  sendRaw: () => {
    throw new Error('This browser was launched without the fake app.');
  },
  command: () => Promise.reject(new Error('This browser was launched without the fake app.')),
  quit: () => undefined,
  reopen: () => undefined,
  decline: () => undefined,
  token: () => null,
  document: () => null,
  starts: () => 0,
};

export async function launch(options: LaunchOptions = {}): Promise<Harness> {
  const dist = options.build === 'e2e' ? DIST_E2E : DIST;
  if (!existsSync(`${dist}/manifest.json`)) throw new Error(`${dist} is missing. Run \`npm run e2e\`, which builds it first.`);
  const wav = tone();
  // Two sites: the same pages under another host name and another port.
  const addresses: string[] = [];
  const servers = [0, 1].map((index) => createServer((request, response) => respond(request, response, addresses[1 - index] as string, wav)));
  await Promise.all(servers.map((server) => new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve))));
  addresses.push(`http://127.0.0.1:${(servers[0]?.address() as AddressInfo).port}`, `http://localhost:${(servers[1]?.address() as AddressInfo).port}`);
  const at = (base: string | undefined, path: string): string => `${base}${path.startsWith('/') ? path : `/${path}`}`;
  const site = (path: string): string => at(addresses[0], path);
  const other = (path: string): string => at(addresses[1], path);

  const userDataDir = mkdtempSync(join(tmpdir(), 'lifeboat-e2e-'));
  const start = (extra: string[] = []): Promise<Browser> => puppeteer.launch({
    ...(BROWSER ? { executablePath: BROWSER } : {}),
    headless: HEADLESS,
    pipe: true,
    userDataDir,
    enableExtensions: [dist],
    ...(options.sound ? { ignoreDefaultArgs: ['--mute-audio'] } : {}),
    // Nothing outside this machine is reachable from the test browser: every name but the two local ones fails to resolve.
    args: [
      '--no-first-run',
      '--no-default-browser-check',
      '--window-size=1280,900',
      // A headless browser's screen is 800 by 600 unless told otherwise, smaller than its own window.
      '--screen-info={1600x1200}',
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost',
      '--disable-background-networking',
      '--disable-component-update',
      '--disable-sync',
      ...(options.sound ? ['--autoplay-policy=no-user-gesture-required'] : []),
      ...extra,
    ],
  });
  let browser = await start();
  const first = await browser.waitForTarget((target) => target.type() === 'service_worker' && target.url().endsWith('/service-worker.js'), { timeout: 30_000 });
  const id = new URL(first.url()).host;
  const app = options.app ? installFakeApp(userDataDir, id) : noApp;

  const worker = async (): Promise<WebWorker> => {
    const target = await browser.waitForTarget((candidate) => candidate.type() === 'service_worker' && candidate.url().startsWith(`chrome-extension://${id}/`), { timeout: 30_000 });
    const found = await target.worker();
    if (!found) throw new Error('The service worker could not be reached.');
    return found;
  };

  // The first run sets up the document; wait for it before any test acts.
  const started = await worker();
  await waitFor(async () => Boolean(await started.evaluate(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'])), 'the first-run document');

  return {
    get browser() {
      return browser;
    },
    id,
    worker,
    async restart(quitForMs = 0) {
      await browser.close();
      if (quitForMs > 0) await new Promise((resolve) => setTimeout(resolve, quitForMs));
      browser = await start(['--restore-last-session']);
      await browser.waitForTarget((target) => target.type() === 'service_worker' && target.url().startsWith(`chrome-extension://${id}/`), { timeout: 30_000 });
    },
    other,
    app,
    async stopWorker() {
      const page = await browser.newPage();
      await page.goto('chrome://serviceworker-internals/');
      const status = (): Promise<string> => page.evaluate(() => document.body.innerText.match(/Running Status: (\w+)/)?.[1] ?? '');
      const pressStop = (): Promise<void> =>
        page.evaluate(() => {
          const buttons: HTMLElement[] = [];
          const walk = (root: Document | ShadowRoot): void => {
            for (const element of root.querySelectorAll('*')) {
              if (element.tagName === 'CR-BUTTON' || element.tagName === 'BUTTON') buttons.push(element as HTMLElement);
              if (element.shadowRoot) walk(element.shadowRoot);
            }
          };
          walk(document);
          buttons.find((button) => button.textContent?.trim() === 'Stop' && button.offsetParent !== null)?.click();
        });
      await waitFor(async () => (await status()) === 'RUNNING', 'the worker to be listed as running');
      // Opening this page was itself an event for the worker: let that pass, so the stop is not undone at once.
      await new Promise((resolve) => setTimeout(resolve, 800));
      await pressStop();
      // Stopped, or already being started afresh by the next event: either way the old worker's memory is gone.
      const stopped = async (): Promise<boolean> => ['STOPPED', 'STARTING'].includes(await status());
      try {
        await waitFor(stopped, 'the worker to stop', 5000);
      } catch {
        // The page's button did not take (Vivaldi 8.3, now and then): the DevTools protocol's own
        // ServiceWorker.stopAllWorkers stops it the same way the browser stops an idle worker.
        const session = await page.createCDPSession();
        await session.send('ServiceWorker.enable');
        await session.send('ServiceWorker.stopAllWorkers');
        await session.detach();
        try {
          await waitFor(stopped, 'the worker to stop');
        } catch {
          await page.close();
          throw new WorkerNotStopped();
        }
      }
      await page.close();
    },
    async releaseWorker() {
      const session = await browser.target().createCDPSession();
      const { targetInfos } = await session.send('Target.getTargets');
      for (const info of targetInfos.filter((target) => target.type === 'service_worker' && target.url.startsWith(`chrome-extension://${id}/`))) {
        const { sessionId } = await session.send('Target.attachToTarget', { targetId: info.targetId, flatten: true });
        await session.connection()?.session(sessionId)?.send('Runtime.runIfWaitingForDebugger');
      }
      await session.detach();
    },
    async allowUserScripts() {
      const page = await browser.newPage();
      await page.goto('chrome://extensions/');
      await page.evaluate(async (extensionId) => {
        const api = (chrome as unknown as { developerPrivate: { updateExtensionConfiguration(update: { extensionId: string; userScriptsAccess: boolean }): Promise<void> } }).developerPrivate;
        await api.updateExtensionConfiguration({ extensionId, userScriptsAccess: true });
      }, id);
      await page.close();
    },
    async pageAt(url) {
      const target = await browser.waitForTarget((candidate) => candidate.type() === 'page' && candidate.url() === url, { timeout: 15_000 });
      const page = await target.asPage();
      if (!page) throw new Error(`No page at ${url}`);
      return page;
    },
    async open(path, size = { width: 380, height: 900 }) {
      const page = await browser.newPage();
      await page.setViewport({ ...size, deviceScaleFactor: 2 });
      await page.goto(`chrome-extension://${id}/${path}`);
      return page;
    },
    async shot(page, name) {
      if (!SHOTS) return;
      mkdirSync(SHOTS, { recursive: true });
      await page.screenshot({ path: `${SHOTS}/${name}.png` });
    },
    site,
    async sidePanel() {
      const page = await browser.newPage();
      await page.goto(site('/start-page'));
      let opener: Page | undefined;
      if (PANEL_ROUTE === 'gesture') {
        // A page of the extension in the same window, a button in it, and a real click: the user
        // gesture `sidePanel.open` needs. The page is closed again and the start page shown.
        opener = await browser.newPage();
        await opener.goto(`chrome-extension://${id}/sidepanel.html?e2e-opener`);
        await opener.evaluate(() => {
          const button = document.createElement('button');
          button.id = 'lifeboat-e2e-open-panel';
          button.style.cssText = 'position:fixed;top:0;left:0;width:80px;height:40px;z-index:2147483647';
          button.onclick = async () => {
            const current = await chrome.windows.getCurrent();
            if (current.id !== undefined) await chrome.sidePanel.open({ windowId: current.id });
          };
          document.body.append(button);
        });
        await opener.click('#lifeboat-e2e-open-panel');
      } else {
        const session = await browser.target().createCDPSession();
        const { targetInfos } = await session.send('Target.getTargets', { filter: [{ type: 'tab' }] });
        const tab = targetInfos.find((info) => info.url === site('/start-page'));
        if (!tab) throw new Error('The tab to open the side panel on was not found.');
        await session.send('Extensions.triggerAction', { id, targetId: tab.targetId });
        await session.detach();
      }
      const target = await browser.waitForTarget((candidate) => candidate.url() === `chrome-extension://${id}/sidepanel.html`, { timeout: 15_000 });
      if (opener) {
        await opener.close();
        await page.bringToFront();
      }
      const panel = await target.asPage();
      await panel.setViewport({ width: 380, height: 860, deviceScaleFactor: 2 });
      return panel;
    },
    async close() {
      await browser.close();
      await Promise.all(servers.map((server) => new Promise((resolve) => server.close(resolve))));
      rmSync(userDataDir, { recursive: true, force: true, maxRetries: 5 });
    },
  };
}

/**
 * Whether the browser under test looks for native messaging hosts in its own profile folder
 * (`<user-data-dir>/NativeMessagingHosts`), which is the only place the harness may put the fake
 * app. Chrome for Testing, Edge 158 and Vivaldi 8.3 do; Brave 158 and Opera 141 answer "Specified
 * native messaging host not found" for a manifest there (and for one under a temporary HOME), so
 * on them the pairing scenarios cannot run without writing into the browser's real per-user
 * folder, which a test run never does. Asked once, in a throwaway browser and profile, with a
 * probe host that is not the fake app.
 */
let hostsInProfile: Promise<boolean> | undefined;
export function nativeHostsInProfile(): Promise<boolean> {
  // Chrome for Testing, the default, is known to: a default run starts no extra browser for this.
  if (!BROWSER) return Promise.resolve(true);
  hostsInProfile ??= (async () => {
    const userDataDir = mkdtempSync(join(tmpdir(), 'lifeboat-e2e-hosts-'));
    const browser = await puppeteer.launch({
      ...(BROWSER ? { executablePath: BROWSER } : {}),
      headless: true,
      pipe: true,
      userDataDir,
      enableExtensions: [DIST_E2E],
      args: ['--no-first-run', '--no-default-browser-check', '--disable-background-networking', '--disable-component-update', '--disable-sync'],
    });
    try {
      const target = await browser.waitForTarget((candidate) => candidate.type() === 'service_worker' && candidate.url().endsWith('/service-worker.js'), { timeout: 30_000 });
      const id = new URL(target.url()).host;
      const host = join(userDataDir, 'probe-host');
      writeFileSync(host, '#!/bin/sh\nsleep 1\n');
      chmodSync(host, 0o755);
      mkdirSync(join(userDataDir, 'NativeMessagingHosts'), { recursive: true });
      writeFileSync(
        join(userDataDir, 'NativeMessagingHosts', 'com.lifeboat.e2e_probe.json'),
        JSON.stringify({ name: 'com.lifeboat.e2e_probe', description: 'Lifeboat e2e probe', path: host, type: 'stdio', allowed_origins: [`chrome-extension://${id}/`] }),
      );
      const worker = await target.worker();
      if (!worker) return false;
      const error = await worker.evaluate(
        () =>
          new Promise<string>((resolve) => {
            const port = chrome.runtime.connectNative('com.lifeboat.e2e_probe');
            port.onDisconnect.addListener(() => resolve(chrome.runtime.lastError?.message ?? ''));
            setTimeout(() => resolve(''), 3000);
          }),
      );
      return !/not found/i.test(error);
    } finally {
      await browser.close();
      rmSync(userDataDir, { recursive: true, force: true, maxRetries: 5 });
    }
  })();
  return hostsInProfile;
}

/** The browser kept the service worker running through both ways of stopping it the harness has. */
export class WorkerNotStopped extends Error {
  constructor() {
    super('this browser did not stop the extension’s service worker, neither from chrome://serviceworker-internals nor through ServiceWorker.stopAllWorkers');
  }
}

/** Polls until `check` is true. Browser state settles asynchronously; nothing here sleeps blindly. */
export async function waitFor(check: () => Promise<boolean> | boolean, what: string, timeout = 15_000): Promise<void> {
  const deadline = Date.now() + timeout;
  let lastError: unknown;
  while (Date.now() < deadline) {
    try {
      if (await check()) return;
    } catch (error) {
      lastError = error;
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`Timed out waiting for ${what}${lastError ? `: ${String(lastError)}` : ''}`);
}

/** The Lifeboat document as the service worker has stored it. */
export interface StoredDocument {
  spaces: { id: string; name: string; order: number }[];
  items: { id: string; kind: string; title: string }[];
}

export async function storedDocument(harness: Harness): Promise<StoredDocument> {
  const worker = await harness.worker();
  return worker.evaluate(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'] as StoredDocument);
}

/**
 * Gives the side panel the keyboard the way a person does, with a click on an empty part of its
 * list. Chrome delivers the protocol's key presses to the panel whatever has focus; Vivaldi 8.3
 * delivers them only to the part of the window that has it, and a tab brought forward takes it.
 */
export async function focusPanel(panel: Page): Promise<void> {
  const spot = await panel.$eval('.tree', (tree) => {
    const box = tree.getBoundingClientRect();
    const rows = [...tree.querySelectorAll('.row')];
    const below = rows.length > 0 ? (rows[rows.length - 1] as Element).getBoundingClientRect().bottom + 8 : box.top + 8;
    return { x: box.left + box.width / 2, y: Math.min(box.bottom - 4, below) };
  });
  await panel.mouse.click(spot.x, spot.y);
}

/** Asks the service worker to do something, from a page of the extension, as the pages do. */
export async function ask(page: Page, type: string, payload: unknown): Promise<unknown> {
  return page.evaluate(
    async (messageType, messagePayload) => {
      const response = await chrome.runtime.sendMessage({ lifeboat: 1, kind: 'request', type: messageType, payload: messagePayload });
      if (!response?.ok) throw new Error(response?.error?.message ?? 'No answer');
      return response.data;
    },
    type,
    payload,
  );
}
