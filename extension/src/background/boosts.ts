/**
 * Boosts in the browser (E4). The document holds the Boosts; this file keeps
 * three things in step with it, all of them derived and safe to rebuild:
 *
 *   - `lifeboat.boost:<site>` in storage: each active Boost compiled to CSS,
 *     which the page script reads at document start, before the page paints;
 *   - one registered content script (content/boost.js) that runs at document
 *     start on exactly the sites that have an active Boost and that Lifeboat
 *     has been given access to;
 *   - one registered user script per Boost whose JavaScript is switched on,
 *     where the browser's own user-scripts switch allows it.
 *
 * `syncBoosts` is idempotent and is run whenever the document, the pause
 * switch or the granted sites change.
 */
import { compileBoost, wantedScheme } from '../core/boost-css';
import { boostHasEffect } from '../core/boosts';
import type { Boost, LifeboatDocument } from '../core/model';
import { isModuleOn } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { siteOrigins } from '../platform/permissions';
import { BOOST_KEY_PREFIX, boostKey, KEYS } from '../storage/keys';
import { loadDocument, readKey, updateKey, withLock } from '../storage/store';
import { coveredBy, grantedOrigins, injectIntoOpenTabs, registeredMatches, syncPageScript } from './page-scripts';

/** What this device remembers about Boosts; none of it travels in the backup. */
export interface BoostsDevice {
  /** "Switch all Boosts off": every Boost stays as it is, and none is applied. */
  paused: boolean;
  /** Per site: the page was measured and has to be inverted to show in the wanted colour scheme. */
  invert: Record<string, boolean>;
  /** The sites that have a compiled entry in storage, so stale ones can be removed. */
  compiled: string[];
}

/** What the page script reads. */
export interface CompiledBoost {
  css: string;
  scheme: 'light' | 'dark' | null;
  invert: boolean;
}

export const emptyBoostsDevice = (): BoostsDevice => ({ paused: false, invert: {}, compiled: [] });

export function loadBoostsDevice(): Promise<BoostsDevice> {
  return readKey<BoostsDevice>(KEYS.boosts, emptyBoostsDevice).then((state) => ({ ...emptyBoostsDevice(), ...state }));
}

export const BOOST_SCRIPT_ID = 'lifeboat.boost';
const BOOST_SCRIPT_FILE = 'content/boost.js';
const USER_SCRIPT_PREFIX = 'lifeboat-boost-';

/** The Boosts that are applied right now. */
export function activeBoosts(doc: LifeboatDocument, device: Pick<BoostsDevice, 'paused'>): Boost[] {
  if (device.paused || !isModuleOn(doc.settings, 'boosts')) return [];
  return doc.boosts.filter((boost) => boost.enabled && boost.site);
}

/** Whether a Boost is changing the page at this address right now. For the mark on a tab's row. */
export function isBoosted(doc: LifeboatDocument, device: Pick<BoostsDevice, 'paused'>, site: string | null): boolean {
  return site !== null && activeBoosts(doc, device).some((boost) => boost.site === site && boostHasEffect(boost));
}

// ───────────────────────────── user JavaScript ─────────────────────────────

export type UserScriptStatus =
  /** The browser has no user-scripts API (Safari). */
  | 'unsupported'
  /** Lifeboat has not been given the permission yet. */
  | 'needsPermission'
  /** The user has not switched on the browser's own "Allow User Scripts". */
  | 'needsToggle'
  | 'ready';

interface UserScriptsApi {
  getScripts(filter?: { ids?: string[] }): Promise<{ id: string; matches?: string[]; js?: { code?: string }[] }[]>;
  register(scripts: unknown[]): Promise<void>;
  update(scripts: unknown[]): Promise<void>;
  unregister(filter?: { ids?: string[] }): Promise<void>;
}

function userScriptsApi(): UserScriptsApi | undefined {
  return (chrome as unknown as { userScripts?: UserScriptsApi }).userScripts;
}

export async function userScriptStatus(): Promise<UserScriptStatus> {
  if (!capabilities().userScripts) return 'unsupported';
  try {
    if (!(await chrome.permissions.contains({ permissions: ['userScripts'] }))) return 'needsPermission';
  } catch {
    return 'unsupported';
  }
  try {
    // The documented check: the namespace is missing, or this call throws, until the user's own switch is on.
    const api = userScriptsApi();
    if (!api) return 'needsToggle';
    await api.getScripts();
    return 'ready';
  } catch {
    return 'needsToggle';
  }
}

async function syncUserScripts(boosts: readonly Boost[], origins: readonly string[]): Promise<void> {
  if ((await userScriptStatus()) !== 'ready') return; // Nothing of ours can be registered, and nothing is.
  const api = userScriptsApi() as UserScriptsApi;
  const wanted = new Map<string, { id: string; matches: string[]; js: { code: string }[]; runAt: string; world: string }>();
  for (const boost of boosts) {
    const code = boost.javascript?.trim();
    if (!boost.javascriptEnabled || !code) continue;
    const matches = siteOrigins(boost.site).filter((pattern) => coveredBy(origins, pattern.replace('*://', 'https://').replace('/*', '/')));
    if (matches.length === 0) continue;
    wanted.set(`${USER_SCRIPT_PREFIX}${boost.id}`, { id: `${USER_SCRIPT_PREFIX}${boost.id}`, matches, js: [{ code: boost.javascript as string }], runAt: 'document_idle', world: 'USER_SCRIPT' });
  }
  const existing = (await api.getScripts()).filter((script) => script.id.startsWith(USER_SCRIPT_PREFIX));
  const stale = existing.filter((script) => !wanted.has(script.id)).map((script) => script.id);
  if (stale.length > 0) await api.unregister({ ids: stale });
  const known = new Map(existing.map((script) => [script.id, script]));
  const fresh = [];
  const changed = [];
  for (const script of wanted.values()) {
    const old = known.get(script.id);
    if (!old) fresh.push(script);
    else if (old.js?.[0]?.code !== script.js[0]?.code || JSON.stringify([...(old.matches ?? [])].sort()) !== JSON.stringify([...script.matches].sort())) changed.push(script);
  }
  if (fresh.length > 0) await api.register(fresh);
  if (changed.length > 0) await api.update(changed);
}

// ───────────────────────────── keeping the browser in step ─────────────────────────────

async function syncCompiled(boosts: readonly Boost[], device: BoostsDevice): Promise<void> {
  const wanted = new Map<string, CompiledBoost>();
  for (const boost of boosts) {
    const scheme = wantedScheme(boost);
    const invert = scheme !== null && device.invert[boost.site] === true;
    wanted.set(boost.site, { css: compileBoost(boost, { invert }), scheme, invert });
  }
  const keys = [...new Set([...device.compiled, ...wanted.keys()])].map(boostKey);
  const stored = keys.length > 0 ? await chrome.storage.local.get(keys) : {};
  const write: Record<string, CompiledBoost> = {};
  const remove: string[] = [];
  for (const key of keys) {
    const next = wanted.get(key.slice(BOOST_KEY_PREFIX.length));
    if (!next) {
      if (stored[key] !== undefined) remove.push(key);
    } else if (JSON.stringify(stored[key]) !== JSON.stringify(next)) {
      write[key] = next;
    }
  }
  if (Object.keys(write).length > 0) await chrome.storage.local.set(write);
  if (remove.length > 0) await chrome.storage.local.remove(remove);
  const sites = [...wanted.keys()].sort();
  if (JSON.stringify(sites) !== JSON.stringify(device.compiled)) {
    await updateKey<BoostsDevice, void>(KEYS.boosts, emptyBoostsDevice, (state) => {
      state.compiled = sites;
    });
  }
}

/** Brings the compiled entries, the page script and the user scripts in line with the document. */
export function syncBoosts(): Promise<void> {
  return withLock('boosts.sync', async () => {
    const [doc, device, origins] = await Promise.all([loadDocument(), loadBoostsDevice(), grantedOrigins()]);
    const boosts = activeBoosts(doc, device);
    await syncCompiled(boosts, device);
    const matches = boosts.flatMap((boost) => siteOrigins(boost.site)).filter((pattern) => coveredBy(origins, pattern.replace('*://', 'https://').replace('/*', '/')));
    const script = { id: BOOST_SCRIPT_ID, js: [BOOST_SCRIPT_FILE], matches, runAt: 'document_start' as const };
    const before = await registeredMatches(BOOST_SCRIPT_ID);
    await syncPageScript(script);
    // Tabs of a site that has only now come under a Boost were loaded without the page script: give it to them,
    // so the Boost shows there without a reload. (The script itself does nothing the second time it runs.)
    const added = matches.filter((pattern) => !before.includes(pattern));
    if (added.length > 0) await injectIntoOpenTabs({ ...script, matches: added });
    await syncUserScripts(boosts, origins);
  });
}

export async function setBoostsPaused(paused: boolean): Promise<void> {
  await updateKey<BoostsDevice, void>(KEYS.boosts, emptyBoostsDevice, (state) => {
    state.paused = paused;
  });
  await syncBoosts();
}

/** The page script measured the page: remember whether it has to be inverted, so the next visit starts right. */
export async function rememberInvert(site: string, invert: boolean): Promise<void> {
  const changed = await updateKey<BoostsDevice, boolean>(KEYS.boosts, emptyBoostsDevice, (state) => {
    state.invert ??= {};
    if ((state.invert[site] === true) === invert) return false;
    if (invert) state.invert[site] = true;
    else delete state.invert[site];
    return true;
  });
  if (changed) await syncBoosts();
}
