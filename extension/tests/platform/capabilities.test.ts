/** The capability module: answers come from the APIs present, never from the browser's name. */
import { readdirSync, readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { availableCommands } from '../../src/core/commands';
import { browserIdFrom, browserName } from '../../src/platform/browser-id';
import { capabilities, capabilityNotes, spaceLayout, userScriptsAvailable } from '../../src/platform/capabilities';
import { canRequest, hasAccess, OPTIONAL_ACCESS, removeAccess, requestAccess, requestSite, hasSite } from '../../src/platform/permissions';
import { installFakeBrowser } from '../helpers/fake-chrome';

describe('capabilities()', () => {
  it('sees a side panel, tab groups and tab moving where the browser has them', () => {
    installFakeBrowser();
    expect(capabilities()).toMatchObject({ sidePanel: true, sidePanelClose: true, tabGroups: true, tabsMove: true, windows: true, sessionStorage: true, contextMenus: true, commands: true, alarms: true, favicons: true, scripting: true });
    // The fake has no Split View: it is reported missing, not assumed.
    expect(capabilities().splitView).toBe(false);
  });

  it('reports Split View once the browser has the API, with no code change', () => {
    const fake = installFakeBrowser();
    Object.assign(fake.chrome.tabs, { createSplit: async () => 1, unsplit: async () => undefined });
    expect(capabilities().splitView).toBe(true);
  });

  it('reports what a browser without those APIs lacks, and says so in one sentence each', () => {
    installFakeBrowser({ target: 'safari', without: ['tabGroups', 'tabs.move', 'storage.session'] });
    const caps = capabilities();
    expect(caps).toMatchObject({ sidePanel: false, tabGroups: false, tabsMove: false, sessionStorage: false, userScripts: false, favicons: false, downloads: false });
    const notes = capabilityNotes(caps);
    for (const key of ['sidePanel', 'tabGroups', 'tabsMove', 'splitView', 'userScripts', 'favicons', 'downloads'] as const) {
      expect(notes[key], key).toMatch(/^This browser .+\.$/);
    }
    expect(capabilityNotes(installAndRead())).toEqual({ splitView: expect.any(String) });
  });

  it('never throws outside an extension', () => {
    (globalThis as { chrome?: unknown }).chrome = undefined;
    expect(capabilities().sidePanel).toBe(false);
  });

  it('chooses the layout: groups where they exist, a window per Space otherwise or when asked', () => {
    installFakeBrowser();
    expect(spaceLayout(false)).toBe('groups');
    expect(spaceLayout(true)).toBe('windows');
    installFakeBrowser({ without: ['tabGroups'] });
    expect(spaceLayout(false)).toBe('windows');
  });

  it('checks user scripts the way Chrome documents: by calling the API', async () => {
    const fake = installFakeBrowser();
    expect(await userScriptsAvailable()).toBe(false);
    Object.assign(fake.chrome, { userScripts: { getScripts: async () => [] } });
    expect(await userScriptsAvailable()).toBe(true);
    Object.assign(fake.chrome, { userScripts: { getScripts: async () => { throw new Error('The user has not enabled user scripts'); } } });
    expect(await userScriptsAvailable()).toBe(false);
  });

  it('hides commands the browser cannot carry out', () => {
    const fake = installFakeBrowser();
    expect(availableCommands({}, capabilities()).some((c) => c.id === 'miniWindow.open')).toBe(true);
    delete (fake.chrome.windows as { create?: unknown }).create;
    expect(availableCommands({}, capabilities()).some((c) => c.id === 'miniWindow.open')).toBe(false);
    expect(availableCommands({ modules: { quickKeys: false } }, capabilities()).some((c) => c.module === 'quickKeys')).toBe(false);
  });
});

function installAndRead() {
  installFakeBrowser();
  return capabilities();
}

describe('no feature tests the browser by name', () => {
  it('only src/platform/browser-id.ts reads the user agent', () => {
    const offenders: string[] = [];
    const walk = (dir: URL): void => {
      for (const entry of readdirSync(dir, { withFileTypes: true })) {
        const child = new URL(entry.name + (entry.isDirectory() ? '/' : ''), dir);
        if (entry.isDirectory()) walk(child);
        else if (/\.(ts|tsx)$/.test(entry.name) && !child.pathname.endsWith('/platform/browser-id.ts')) {
          const source = readFileSync(child, 'utf8');
          if (/\.userAgent\b|userAgentData|navigator\.vendor|\bbrowserId\(\)\s*===|\bbrowserId\(\)\s*!==/.test(source)) offenders.push(child.pathname);
        }
      }
    };
    walk(new URL('../../src/', import.meta.url));
    expect(offenders).toEqual([]);
  });

  it('labels data with the shared browser ids', () => {
    expect(browserIdFrom(['Chromium', 'Google Chrome', 'Not.A/Brand'], '')).toBe('chrome');
    expect(browserIdFrom(['Chromium', 'Microsoft Edge'], '')).toBe('edge');
    expect(browserIdFrom(['Chromium', 'Brave'], '')).toBe('brave');
    expect(browserIdFrom(['Chromium'], '')).toBe('chromium');
    expect(browserIdFrom([], 'Mozilla/5.0 (Macintosh) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15')).toBe('safari');
    expect(browserIdFrom([], 'Mozilla/5.0 Chrome/158.0.0.0 Safari/537.36 Vivaldi/7.9')).toBe('vivaldi');
    expect(browserName('edge')).toBe('Microsoft Edge');
  });
});

describe('optional access', () => {
  it('is not held until asked for, comes with one sentence of reason, and can be given back', async () => {
    const fake = installFakeBrowser();
    for (const access of Object.values(OPTIONAL_ACCESS)) {
      expect(access.reason.split('. ').length).toBeLessThanOrEqual(2);
      expect(access.reason).toMatch(/^Lets Lifeboat /);
    }
    expect(await hasAccess('overlay')).toBe(false);
    expect(canRequest('overlay')).toBe(true);
    expect(await requestAccess('overlay')).toBe(true);
    expect([...fake.granted].sort()).toEqual(['activeTab', 'scripting']);
    expect(await hasAccess('overlay')).toBe(true);
    await removeAccess('overlay');
    expect(await hasAccess('overlay')).toBe(false);
  });

  it('asks for host access one site at a time', async () => {
    const fake = installFakeBrowser();
    expect(await hasSite('example.com')).toBe(false);
    await requestSite('example.com');
    expect([...fake.granted]).toEqual(['*://example.com/*', '*://www.example.com/*']);
    expect(await hasSite('example.com')).toBe(true);
    expect(await hasSite('example.org')).toBe(false);
  });

  it('cannot be requested in a build whose browser lacks the API', async () => {
    installFakeBrowser({ target: 'safari' });
    expect(canRequest('siteIcons')).toBe(false);
    expect(await requestAccess('siteIcons')).toBe(false);
    expect(await hasAccess('userScripts')).toBe(false);
  });
});
