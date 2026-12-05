/**
 * Boosts in the browser (E4). The document holds the Boosts; this file keeps
 * three things in step with it, all of them derived and safe to rebuild:
 *
 *   - each active Boost compiled to CSS, which the page script asks the
 *     worker for at document start (`boosts.compiled`), before the page
 *     paints, and which is pushed to the open tabs of a site when it changes
 *     (`boost.updated`). No content script reads storage (X9.9);
 *   - one registered content script (content/boost.js) that runs at document
 *     start on exactly the sites that have an active Boost and that Lifeboat
 *     has been given access to;
 *   - one registered user script per Boost whose JavaScript is switched on
 *     and whose code the user approved on this device (src/storage/trusted-db.ts),
 *     where the browser's own user-scripts switch allows it.
 *
 * `syncBoosts` is idempotent and is run whenever the document, the pause
 * switch or the granted sites change.
 */
import { compileBoost, wantedScheme } from '../core/boost-css';
import { boostHasEffect } from '../core/boosts';
import type { Boost, Id, LifeboatDocument } from '../core/model';
import { isModuleOn } from '../core/model';
import { capabilities } from '../platform/capabilities';
import { siteOrigins } from '../platform/permissions';
import { emitToTab } from '../bus/bus';
import { siteOf } from '../core/url';
import { boostKey, KEYS } from '../storage/keys';
import { boostApprovals, isApproved } from '../storage/trusted-db';
import { loadDocument, readKey, updateKey, withLock } from '../storage/store';
import { coveredBy, grantedOrigins, injectIntoOpenTabs, registeredMatches, syncPageScript } from './page-scripts';

/** What this device remembers about Boosts; none of it travels in the backup. */
export interface BoostsDevice {
  /** "Switch all Boosts off": every Boost stays as it is, and none is applied. */
  paused: boolean;
  /** Per site: the page was measured and has to be inverted to show in the wanted colour scheme. */
  invert: Record<string, boolean>;
  /** The sites that had an active Boost at the last sync, so their open tabs hear when it goes. */
  compiled: string[];
}

/** What the page script is given. */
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
    const scripts = await api.getScripts();
    // Vivaldi 8.3 lets the scripts be read with the switch off, and refuses only a registration
    // ("No changes to loaded scripts would result"). Where none of ours is registered yet, a
    // harmless script for an address that cannot exist is registered and removed again to tell.
    if (!scripts.some((script) => script.id.startsWith(USER_SCRIPT_PREFIX))) {
      await api.register([{ id: PROBE_SCRIPT_ID, matches: ['https://lifeboat-probe.invalid/*'], js: [{ code: ';' }], runAt: 'document_idle', world: 'USER_SCRIPT' }]);
      await api.unregister({ ids: [PROBE_SCRIPT_ID] }).catch(() => undefined);
    }
    return 'ready';
  } catch (error) {
    // A probe left behind by an earlier check that was cut short: the switch is on.
    if (/duplicate/i.test(String(error))) {
      await userScriptsApi()?.unregister({ ids: [PROBE_SCRIPT_ID] }).catch(() => undefined);
      return 'ready';
    }
    return 'needsToggle';
  }
}

const PROBE_SCRIPT_ID = 'lifeboat-probe';

/** The Boosts whose JavaScript is switched on in the document but whose current code the user has not approved on this device. */
export async function awaitingApproval(boosts: readonly Boost[]): Promise<Id[]> {
  const approvals = await boostApprovals();
  const waiting: Id[] = [];
  for (const boost of boosts) {
    if (boost.javascriptEnabled && boost.javascript?.trim() && !(await isApproved(approvals, boost.id, boost.javascript))) waiting.push(boost.id);
  }
  return waiting;
}

async function syncUserScripts(boosts: readonly Boost[], origins: readonly string[]): Promise<void> {
  if ((await userScriptStatus()) !== 'ready') return; // Nothing of ours can be registered, and nothing is.
  const api = userScriptsApi() as UserScriptsApi;
  const approvals = await boostApprovals();
  const wanted = new Map<string, { id: string; matches: string[]; js: { code: string }[]; runAt: string; world: string }>();
  for (const boost of boosts) {
    const code = boost.javascript?.trim();
    if (!boost.javascriptEnabled || !code) continue;
    // Only code the user approved here, in Lifeboat's own page: not code that came by sync, import or a write to storage.
    if (!(await isApproved(approvals, boost.id, boost.javascript as string))) continue;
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

function compiledFor(boost: Boost, device: Pick<BoostsDevice, 'invert'>): CompiledBoost {
  const scheme = wantedScheme(boost);
  const invert = scheme !== null && device.invert[boost.site] === true;
  return { css: compileBoost(boost, { invert }), scheme, invert };
}

/** The compiled Boost for a site as it applies right now, or null. What the page script is given. */
export async function compiledBoostFor(site: string | null): Promise<CompiledBoost | null> {
  if (!site) return null;
  const [doc, device] = await Promise.all([loadDocument(), loadBoostsDevice()]);
  const boost = activeBoosts(doc, device).find((candidate) => candidate.site === site);
  return boost ? compiledFor(boost, device) : null;
}

/**
 * Tells the open tabs of every site whose Boost may have changed what applies
 * now, so an edit, a Zap or "switch all Boosts off" shows without a reload.
 * The page script ignores a message that changes nothing.
 */
async function syncCompiled(boosts: readonly Boost[], device: BoostsDevice): Promise<void> {
  const wanted = new Map<string, CompiledBoost>();
  for (const boost of boosts) wanted.set(boost.site, compiledFor(boost, device));
  const touched = new Set([...device.compiled, ...wanted.keys()]);
  // Earlier versions left compiled Boosts in storage.local for the page to read; that copy goes.
  if (touched.size > 0) await chrome.storage.local.remove([...touched].map(boostKey));
  const sites = [...wanted.keys()].sort();
  if (JSON.stringify(sites) !== JSON.stringify(device.compiled)) {
    await updateKey<BoostsDevice, void>(KEYS.boosts, emptyBoostsDevice, (state) => {
      state.compiled = sites;
    });
  }
  if (touched.size === 0) return;
  const tabs = await chrome.tabs.query({}).catch(() => [] as chrome.tabs.Tab[]);
  for (const tab of tabs) {
    const site = siteOf(tab.url ?? tab.pendingUrl ?? null);
    if (tab.id === undefined || !site || !touched.has(site)) continue;
    emitToTab(tab.id, 'boost.updated', { site, compiled: wanted.get(site) ?? null });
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

declare module '../bus/protocol' {
  interface Events {
    /** To the page script of one tab: its site's Boost as it applies now (null: none). */
    'boost.updated': { site: string; compiled: CompiledBoost | null };
  }
}
