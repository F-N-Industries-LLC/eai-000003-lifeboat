// Pairing, for real (build document E6, shared/schema/pairing-protocol.md).
//
//   node pairing.mjs mac|windows <work folder> <report.json>
//
// The REAL built extension (extension/dist/chrome-e2e: dist/chrome with its optional permissions
// granted at install, because nobody can answer the browser's permission prompt) runs in Chrome for
// Testing with a temporary profile. The browser starts the REAL native-messaging host:
//   mac      lifeboat-host (LifeboatHostKit), relaying to the Mac model's real pairing socket
//            (shared/integration/mac pair-server: LifeboatModel, real SQLite archive, fake drivers for
//            every other browser), pointed there by LIFEBOAT_PAIRING_SOCKET;
//   windows  lifeboat-host (Lifeboat.Host, built for macOS), relaying to the Windows session's real
//            PairingServer over NamedPipePairingListener: on macOS a .NET named pipe is a Unix domain
//            socket, the stand-in for \\.\pipe. Pointed there by LIFEBOAT_PAIRING_PIPE.
// The host manifest is the one the app itself writes (NativeHostManifest / NativeHostInstaller), put in
// the temporary profile's NativeMessagingHosts folder, never in a real browser's folder.
//
// Pages come from a local server on 127.0.0.1; the browser resolves no other host name.
//
// Proven, in order (each a scenario in the report):
//   1. the extension pairs with the app (hello, the app's one question answered yes, welcome, token);
//   2. a tab opened in Chrome is in the app's model, and its sidebar, within 200 ms;
//   3. a pin created in the app appears in the extension's side panel;
//   4. tabs.focus from the app focuses the tab in Chrome;
//   5. tabs.close from the app closes it, after an archive entry was written in the app's archive;
//   6. after the app quits, the extension keeps working with the same data.
import { spawn } from 'node:child_process';
import { copyFileSync, chmodSync, cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { createRequire } from 'node:module';
import { createInterface } from 'node:readline';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compareBackups } from '../lib/compare-backups.mjs';

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const EXT = join(ROOT, 'extension');
const DIST = join(EXT, 'dist', 'chrome-e2e');
const EXTENSION_IDS = JSON.parse(readFileSync(join(ROOT, 'shared/schema/extension-id.json'), 'utf8'));
const require = createRequire(join(EXT, 'package.json'));
const puppeteer = require('puppeteer');

const [product, work, reportPath] = process.argv.slice(2);
if (!['mac', 'windows'].includes(product) || !work || !reportPath) {
  console.error('usage: node pairing.mjs mac|windows <work folder> <report.json>');
  process.exit(64);
}
const MAC_ADAPTER = process.env.LIFEBOAT_MAC_ADAPTER ?? join(ROOT, 'shared/integration/mac/.build/debug/LifeboatIntegrationMac');
const MAC_HOST = process.env.LIFEBOAT_MAC_HOST ?? join(ROOT, 'shared/integration/mac/.build/debug/lifeboat-host');
const WIN_ADAPTER = process.env.LIFEBOAT_WIN_ADAPTER; // the built LifeboatIntegrationWin.dll
const WIN_HOST_DIR = process.env.LIFEBOAT_WIN_HOST_DIR; // dotnet publish of Lifeboat.Host for osx-arm64
const DOTNET = process.env.DOTNET ?? 'dotnet';

const report = { product, scenarios: [], timings: {}, notes: [] };
const scenario = (name, ok, detail = {}) => {
  report.scenarios.push({ name, ok, ...detail });
  console.log(`${ok ? 'PASS' : 'FAIL'} [${product}] ${name}${detail.summary ? ` (${detail.summary})` : ''}`);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function waitFor(check, what, timeout = 15_000) {
  const deadline = Date.now() + timeout;
  let last;
  while (Date.now() < deadline) {
    try {
      const value = await check();
      if (value) return value;
    } catch (error) {
      last = error;
    }
    await sleep(50);
  }
  throw new Error(`Timed out waiting for ${what}${last ? `: ${last.message}` : ''}`);
}

function chromeForTesting() {
  const base = join(EXT, '.cache/puppeteer/chrome');
  const version = readdirSync(base).filter((d) => d.startsWith('mac')).sort().at(-1);
  if (!version) throw new Error('Chrome for Testing is not installed: cd extension && npx puppeteer browsers install chrome');
  return join(base, version, 'chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing');
}

/** The app side, as a child process speaking one JSON object per line. */
function startApp(command, args, env) {
  const child = spawn(command, args, { stdio: ['pipe', 'pipe', 'pipe'], env: { ...process.env, ...env } });
  const pending = new Map();
  const events = [];
  let stderr = '';
  child.stderr.on('data', (d) => (stderr += d));
  createInterface({ input: child.stdout }).on('line', (line) => {
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      return;
    }
    if (message.replyTo && pending.has(message.replyTo)) {
      const { resolve, reject } = pending.get(message.replyTo);
      pending.delete(message.replyTo);
      if (message.ok) resolve(message.data);
      else reject(new Error(message.error));
    } else events.push(message);
  });
  let n = 0;
  const exited = new Promise((resolve) => child.on('exit', (code) => resolve(code)));
  return {
    child,
    events,
    exited,
    stderr: () => stderr,
    ask(cmd, payload = {}) {
      const id = `q${++n}`;
      return new Promise((resolve, reject) => {
        pending.set(id, { resolve, reject });
        child.stdin.write(`${JSON.stringify({ id, cmd, ...payload })}\n`);
      });
    },
    ready: () => waitFor(() => events.find((e) => e.event === 'ready'), 'the app to listen', 30_000),
  };
}

function startSite() {
  const server = createServer((request, response) => {
    const path = decodeURIComponent((request.url ?? '/').split('?')[0]);
    const title = path.replace(/^\//, '').replace(/[-/]/g, ' ').trim() || 'Home';
    response.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    response.end(`<!doctype html><html lang="en"><head><meta charset="utf-8"><title>${title}</title></head><body><h1>${title}</h1></body></html>`);
  });
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve({ server, base: `http://127.0.0.1:${server.address().port}` })));
}

async function main() {
  rmSync(work, { recursive: true, force: true });
  mkdirSync(work, { recursive: true });
  const profile = join(work, 'profile');
  const hosts = join(profile, 'NativeMessagingHosts');
  mkdirSync(hosts, { recursive: true });
  // The host is copied out of the checkout: a process the browser starts may not read an external
  // volume (macOS would ask, and nobody can answer).
  const hostDir = join(work, 'host');
  mkdirSync(hostDir, { recursive: true });
  const appFolder = join(work, 'app');
  const env = {};
  let app;
  let hostPath;
  const manifestFile = join(work, 'com.lifeboat.host.json');
  if (product === 'mac') {
    hostPath = join(hostDir, 'lifeboat-host');
    copyFileSync(MAC_HOST, hostPath);
    chmodSync(hostPath, 0o755);
    env.LIFEBOAT_PAIRING_SOCKET = join(appFolder, 'pairing.sock');
    await run(MAC_ADAPTER, ['host-manifest', hostPath, manifestFile]);
    app = startApp(MAC_ADAPTER, ['pair-server', appFolder], {});
  } else {
    if (!WIN_ADAPTER || !WIN_HOST_DIR) throw new Error('Set LIFEBOAT_WIN_ADAPTER and LIFEBOAT_WIN_HOST_DIR.');
    cpSync(WIN_HOST_DIR, hostDir, { recursive: true });
    hostPath = join(hostDir, 'lifeboat-host');
    chmodSync(hostPath, 0o755);
    const pipe = `lifeboat-pairing-integration-${process.pid}`;
    env.LIFEBOAT_PAIRING_PIPE = pipe;
    env.DOTNET_ROOT = process.env.DOTNET_ROOT ?? '';
    await run(DOTNET, [WIN_ADAPTER, 'host-manifest', hostPath, join(ROOT, 'shared/schema/extension-id.json'), manifestFile]);
    app = startApp(DOTNET, [WIN_ADAPTER, 'pair-server', pipe, appFolder, join(ROOT, 'shared/schema/extension-id.json')], {});
  }
  copyFileSync(manifestFile, join(hosts, 'com.lifeboat.host.json'));
  await app.ready();

  const { server, base } = await startSite();
  const site = (path) => `${base}${path}`;
  const browser = await puppeteer.launch({
    executablePath: chromeForTesting(),
    headless: true,
    pipe: true,
    userDataDir: profile,
    enableExtensions: [DIST],
    env: { ...process.env, ...env },
    args: [
      '--no-first-run', '--no-default-browser-check', '--window-size=1280,900', '--screen-info={1600x1200}',
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1, EXCLUDE localhost',
      '--disable-background-networking', '--disable-component-update', '--disable-sync',
    ],
  });
  try {
    const first = await browser.waitForTarget((t) => t.type() === 'service_worker' && t.url().endsWith('/service-worker.js'), { timeout: 30_000 });
    const id = new URL(first.url()).host;
    report.extensionId = id;
    scenario('the loaded extension has the id in shared/schema/extension-id.json, which the app\'s manifest allows', id === EXTENSION_IDS.chrome && JSON.parse(readFileSync(manifestFile, 'utf8')).allowed_origins.includes(`chrome-extension://${id}/`), { summary: id });
    const worker = async () => (await browser.waitForTarget((t) => t.type() === 'service_worker' && t.url().startsWith(`chrome-extension://${id}/`), { timeout: 30_000 })).worker();
    const inWorker = async (fn, ...args) => (await worker()).evaluate(fn, ...args);
    await waitFor(() => inWorker(async () => Boolean((await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc'])), 'the first-run document');
    const pairingState = () => inWorker(async () => (await chrome.storage.local.get('lifeboat.pairing'))['lifeboat.pairing'] ?? { status: 'off' });

    // A page of the extension to send the side panel's requests from.
    const page = await browser.newPage();
    await page.goto(`chrome-extension://${id}/sidepanel.html`);
    const ask = (type, payload) =>
      page.evaluate(async (t, p) => {
        const response = await chrome.runtime.sendMessage({ lifeboat: 1, kind: 'request', type: t, payload: p });
        if (!response?.ok) throw new Error(response?.error?.message ?? 'No answer');
        return response.data;
      }, type, payload);

    // ── 1. pairing ──
    await ask('pairing.setEnabled', { on: true });
    const question = await app.ask('confirm', { timeoutMs: 15_000 });
    await app.ask('waitPaired', { timeoutMs: 15_000 });
    await waitFor(async () => (await pairingState()).status === 'paired', 'the extension to say paired');
    const state = await pairingState();
    // The extension keeps the token in its own IndexedDB database 'lifeboat-trusted' (store 'values',
    // key 'pairingToken'), out of content scripts' reach, and never in storage.local
    // (pairing-protocol.md, Handshake step 3; extension/src/storage/trusted-db.ts).
    const trustedToken = () => inWorker(() => new Promise((resolve, reject) => {
      const request = indexedDB.open('lifeboat-trusted');
      // Not there yet: abort rather than create an empty database the extension would then open as is.
      let missing = false;
      request.onupgradeneeded = () => { missing = true; request.transaction.abort(); };
      request.onerror = () => (missing ? resolve(null) : reject(request.error));
      request.onsuccess = () => {
        const db = request.result;
        if (!db.objectStoreNames.contains('values')) { db.close(); resolve(null); return; }
        const get = db.transaction('values', 'readonly').objectStore('values').get('pairingToken');
        get.onerror = () => { db.close(); reject(get.error); };
        get.onsuccess = () => { db.close(); resolve(typeof get.result === 'string' ? get.result : null); };
      };
    }));
    await waitFor(async () => typeof (await trustedToken()) === 'string', 'the extension to store the token').catch(() => {});
    const token = await trustedToken();
    const leaked = await inWorker(async () => {
      const device = (await chrome.storage.local.get('lifeboat.device'))['lifeboat.device'];
      return Boolean(device && typeof device === 'object' && 'pairingToken' in device && device.pairingToken);
    });
    const status = await app.ask('status');
    report.notes.push(`pairing question: ${question.question ?? '(Windows: IPairingConfirmation)'}; the app calls the browser "${question.browser ?? status.connections?.[0]?.browser}"`);
    scenario('the extension pairs through the real host: the app asks once, says yes, and the extension stores the token', state.status === 'paired' && typeof token === 'string' && token.length > 20 && !leaked && status.isPaired === true, { summary: `extension: ${state.status}, ${state.product} ${state.appVersion}; token in IndexedDB lifeboat-trusted: ${typeof token === 'string' ? 'yes' : 'no'}; token in storage.local: ${leaked ? 'yes' : 'no'}` });

    // The extension's first-run Space and the app's merge into one (same name).
    await waitFor(async () => {
      const doc = await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc']);
      const s = await app.ask('status');
      return doc.spaces.length === s.spaces.length && doc.spaces.every((x) => s.spaces.some((y) => y.id === x.id));
    }, 'both sides to hold the same Spaces', 20_000);
    scenario('after pairing both sides hold the same Spaces (first pairing uses the full Merge rules)', true);

    // ── 2. a tab opened in Chrome reaches the app within 200 ms ──
    const cdp = await browser.target().createCDPSession();
    const timings = [];
    for (let attempt = 1; attempt <= 7; attempt++) {
      const url = site(`/opened-in-chrome-${attempt}`);
      const seen = app.ask('waitTab', { url, timeoutMs: 5000 });
      await sleep(30);
      const t0 = Date.now();
      await cdp.send('Target.createTarget', { url });
      const result = await seen;
      timings.push({ ms: Math.round(result.seenAt - t0), inSidebar: result.inSidebar });
    }
    const sorted = timings.map((t) => t.ms).sort((a, b) => a - b);
    const median = sorted[Math.floor(sorted.length / 2)];
    report.timings.tabToAppMs = timings;
    scenario('a tab opened in Chrome appears in the app\'s model (and sidebar) within 200 ms', median < 200 && timings.every((t) => t.inSidebar), {
      summary: `median ${median} ms, best ${sorted[0]} ms, worst ${sorted.at(-1)} ms over ${timings.length} tabs, measured from the browser being asked to open the tab (includes loading the local page)`,
    });

    // ── 3. a pin created in the app appears in the side panel ──
    const pinUrl = site('/pinned-from-the-app');
    const pin = await app.ask('pin', { url: pinUrl, title: 'Pinned from the app' });
    await waitFor(async () => {
      const doc = await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc']);
      return doc.items.some((i) => i.id === pin.itemId && i.url === pinUrl);
    }, 'the pin to reach the extension\'s document');
    // The real side panel, opened by the toolbar button as a person opens it.
    const host = await browser.newPage();
    await host.goto(site('/start-page'));
    const { targetInfos } = await cdp.send('Target.getTargets', { filter: [{ type: 'tab' }] });
    const tab = targetInfos.find((t) => t.url === site('/start-page'));
    await cdp.send('Extensions.triggerAction', { id, targetId: tab.targetId });
    const panelTarget = await browser.waitForTarget((t) => t.url() === `chrome-extension://${id}/sidepanel.html` && t.type() !== 'service_worker' && t !== page.target(), { timeout: 15_000 });
    const panel = await panelTarget.asPage();
    await panel.waitForFunction(() => document.body.innerText.includes('Pinned from the app'), { timeout: 15_000 });
    scenario('a pin created in the app appears in the extension\'s side panel', true, { summary: 'item reached storage.local and the real side panel shows it' });

    // The two copies of the document, record by record (the archive is not mirrored, by the protocol).
    let differences = [];
    await waitFor(async () => {
      const mine = await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc']);
      const theirs = await app.ask('document');
      delete theirs.archive;
      differences = compareBackups(theirs, mine).filter((d) => d.kind === 'finding');
      return differences.length === 0;
    }, 'the two copies to agree', 10_000).catch(() => undefined);
    report.documentDifferences = differences;
    scenario('after the sync the app\'s and the extension\'s documents agree record by record', differences.length === 0, {
      summary: differences.length === 0 ? 'no difference beyond what the schema allows' : differences.slice(0, 6).map((d) => `${d.path}: ${d.what}`).join('; '),
    });

    // ── 4. tabs.focus from the app ──
    const a = site('/focus-me');
    const b = site('/leave-me');
    const pa = app.ask('waitTab', { url: a, timeoutMs: 5000 });
    await cdp.send('Target.createTarget', { url: a });
    await pa;
    const pb = app.ask('waitTab', { url: b, timeoutMs: 5000 });
    await cdp.send('Target.createTarget', { url: b });
    await pb;
    const activeUrl = () => inWorker(async (url) => (await chrome.tabs.query({ url })).map((t) => t.active)[0], a);
    await waitFor(async () => (await activeUrl()) === false, 'the first tab to be in the background');
    await app.ask('focus', { url: a });
    await waitFor(async () => (await activeUrl()) === true, 'the tab to be focused');
    scenario('tabs.focus from the app focuses the tab in Chrome', true);

    // ── 5. tabs.close with archive ──
    const closed = await app.ask('close', { url: b });
    await waitFor(async () => (await inWorker(async (url) => (await chrome.tabs.query({ url })).length, b)) === 0, 'the tab to close');
    const entries = await app.ask('archive', { text: '' });
    const entry = entries.find((e) => e.url === b);
    scenario('tabs.close from the app closes the tab in Chrome after writing an archive entry', Boolean(entry) && entry.reason === 'manual', { summary: entry ? `archive entry reason ${entry.reason}, browser ${entry.browser}` : `no entry; close answered ${JSON.stringify(closed)}` });

    // ── 6. the app quits; the extension carries on ──
    const before = await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc']);
    await app.ask('quit');
    const code = await Promise.race([app.exited, sleep(10_000).then(() => 'timeout')]);
    await waitFor(async () => ['waitingForApp', 'disconnected', 'connecting'].includes((await pairingState()).status), 'the extension to notice the app has gone', 15_000);
    const afterQuit = (await pairingState()).status;
    const space = await ask('space.create', { name: 'Made after the app quit' });
    const c = site('/opened-after-quit');
    await cdp.send('Target.createTarget', { url: c });
    await waitFor(async () => Object.values((await inWorker(async () => (await chrome.storage.local.get('lifeboat.live'))['lifeboat.live'])).tabs ?? {}).some((t) => t.url === c), 'the extension to track a new tab alone');
    await panel.waitForFunction(() => document.body.innerText.includes('Pinned from the app'), { timeout: 15_000 });
    const after = await inWorker(async () => (await chrome.storage.local.get('lifeboat.doc'))['lifeboat.doc']);
    const kept = before.items.every((i) => after.items.some((j) => j.id === i.id));
    scenario('after the app quits the extension keeps working alone with the same data', kept && after.spaces.some((s) => s.id === space.id), { summary: `app exit ${code}; extension status ${afterQuit}; data kept; a Space created and a tab tracked without the app` });
    await cdp.detach();
  } catch (error) {
    scenario(`the run stopped: ${error.message}`, false, { stderr: app?.stderr().slice(-2000) });
  } finally {
    await browser.close().catch(() => undefined);
    server.close();
    app.child.kill();
    rmSync(work, { recursive: true, force: true });
  }
}

function run(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { stdio: ['ignore', 'inherit', 'inherit'] });
    child.on('exit', (code) => (code === 0 ? resolve() : reject(new Error(`${command} ${args[0]} exited ${code}`))));
  });
}

main()
  .catch((error) => scenario(`the run could not start: ${error.message}`, false))
  .finally(() => {
    writeFileSync(reportPath, JSON.stringify(report, null, 2));
    process.exitCode = report.scenarios.every((s) => s.ok) && report.scenarios.length > 0 ? 0 : 1;
  });
