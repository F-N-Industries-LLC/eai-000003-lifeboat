/**
 * Boosts (E4): one restyle per site. See ../boosts.ts for how a Boost reaches
 * the page, ../../content/boost.ts for the page script and
 * ../../content/zap.ts for Zap.
 */
import { emit, fromOwnPage } from '../../bus/bus';
import type { UndoInfo } from '../../bus/protocol';
import type { BoostImport, BoostPatch } from '../../core/boosts';
import { boostFileName, boostSite, deleteBoost, exportBoostFile, findBoost, hideElement, importBoost, readBoostFile, saveBoost, showElement } from '../../core/boosts';
import { LifeboatError } from '../../core/errors';
import type { Boost, Id } from '../../core/model';
import { isModuleOn } from '../../core/model';
import { canScript } from '../../platform/permissions';
import { loadDocument, updateDocument } from '../../storage/store';
import { approveBoostScript, boostApprovals, isApproved, revokeBoostScript } from '../../storage/trusted-db';
import { siteOf } from '../../core/url';
import type { CompiledBoost, UserScriptStatus } from '../boosts';
import { awaitingApproval, compiledBoostFor, loadBoostsDevice, rememberInvert, setBoostsPaused, syncBoosts, userScriptStatus } from '../boosts';
import { tabUrl } from '../browser';
import type { FeatureModule } from '../feature';
import { quietly } from '../guard';
import { showPanel } from '../panel';
import { pushUndo } from '../undo';

export interface BoostsStatus {
  paused: boolean;
  userScripts: UserScriptStatus;
  /**
   * Boosts whose JavaScript is switched on in the data but whose code the user
   * has not approved on this device (it came by sync, import or another
   * device): it does not run here until approved in the editor.
   */
  awaitingApproval: Id[];
}

declare module '../../bus/protocol' {
  interface PanelViews {
    boosts: true;
  }
  interface Requests {
    'boosts.save': { req: { site: string; patch: BoostPatch }; res: Boost };
    'boosts.delete': { req: { id: Id }; res: UndoInfo | null };
    /** Shows every element Zap has hidden on a site again. */
    'boosts.restoreZaps': { req: { site: string }; res: UndoInfo | null };
    'boosts.status': { req: Record<string, never>; res: BoostsStatus };
    'boosts.setPaused': { req: { paused: boolean }; res: void };
    'boosts.export': { req: { id: Id }; res: { name: string; text: string } };
    'boosts.import': { req: { text: string }; res: BoostImport };
    /** Starts Zap in a tab: the next click on the page hides what was clicked. */
    'boosts.startZap': { req: { tabId: number }; res: void };
    /** From the page: this element was zapped. */
    'boosts.zap': { req: { selector: string }; res: void };
    /** From the page, or the editor: show a zapped element again. */
    'boosts.unzap': { req: { selector: string; site?: string }; res: void };
    /** From the page: whether it has to be inverted to show in the wanted colour scheme. */
    'boosts.measured': { req: { invert: boolean }; res: void };
    /** Access to sites or the user-scripts switch changed: bring the browser in step. */
    'boosts.sync': { req: Record<string, never>; res: void };
    /** From the page script at document start: its own site's compiled Boost (the site it names is not asked; the sender's is used). */
    'boosts.compiled': { req: Record<string, never>; res: CompiledBoost | null };
  }
}

function siteOfSender(sender: chrome.runtime.MessageSender, given?: string): string {
  // A page's own script speaks for its own site only; the site it names is not believed (build document X9.9).
  const named = fromOwnPage(sender) ? given : undefined;
  const site = boostSite(named ?? sender.tab?.url ?? sender.url ?? null);
  if (!site) throw new LifeboatError('noSite', 'This page has no site a Boost can belong to.');
  return site;
}

async function startZap(tabId: number): Promise<void> {
  const tab = await chrome.tabs.get(tabId).catch(() => null);
  if (!tab || !(await canScript(tabUrl(tab)))) throw new LifeboatError('noAccess', 'Lifeboat needs access to this site before it can hide things on it.');
  // The Boost's own page script too: a tab that was open before the Boost existed does not have it yet.
  await chrome.scripting.executeScript({ target: { tabId }, files: ['content/boost.js', 'content/zap.js'] });
}

/** Shows again everything Zap has hidden on a site. The list comes back with Undo. */
async function restoreZaps(site: string | null): Promise<UndoInfo | null> {
  const before = await updateDocument((doc, now) => {
    const boost = findBoost(doc, site);
    if (!boost || (boost.hiddenElements ?? []).length === 0) return null;
    const earlier = { ...boost, hiddenElements: [...(boost.hiddenElements ?? [])] };
    saveBoost(doc, boost.site, { hiddenElements: [] }, now);
    return earlier;
  });
  if (!before) return null;
  await syncBoosts();
  const count = (before.hiddenElements ?? []).length;
  return pushUndo({ label: `Showing ${count} hidden ${count === 1 ? 'element' : 'elements'} on ${before.site} again`, boosts: [before] });
}

/**
 * The user switched a Boost's JavaScript on, or edited code that already runs
 * here, in Lifeboat's own page: that exact code may run on this device. Switching it off forgets
 * the approval. Code that changes any other way (sync, import, a write to
 * storage) no longer matches and stays off until approved again.
 */
async function recordApproval(boost: Boost, patch: BoostPatch, wasApproved: boolean): Promise<void> {
  if (patch.javascriptEnabled === false) {
    await revokeBoostScript(boost.id);
    return;
  }
  if (!boost.javascriptEnabled || !boost.javascript?.trim()) return;
  // Switching it on approves the code on show. Editing code that already runs here keeps it running;
  // editing code that is waiting for approval does not approve it.
  if (patch.javascriptEnabled === true || (typeof patch.javascript === 'string' && wasApproved)) await approveBoostScript(boost.id, boost.javascript);
}

async function setEnabled(id: Id, enabled: boolean): Promise<void> {
  await updateDocument((doc, now) => {
    const boost = doc.boosts.find((b) => b.id === id);
    if (!boost) throw new LifeboatError('noBoost', 'That Boost no longer exists.');
    saveBoost(doc, boost.site, { enabled }, now);
  });
}

export const boostsFeature: FeatureModule = {
  id: 'boosts',

  register() {
    if (chrome.permissions?.onAdded) {
      chrome.permissions.onAdded.addListener(() => void quietly('boosts access', syncBoosts));
      chrome.permissions.onRemoved.addListener(() => void quietly('boosts access', syncBoosts));
    }
  },

  handlers: {
    // Privileged: only Lifeboat's own pages reach it (bus.ts), so a JavaScript switch turned on here is the user's.
    'boosts.save': async ({ site, patch }) => {
      const clean = boostSite(site);
      if (!clean) throw new LifeboatError('noSite', 'A Boost belongs to one site, such as example.com.');
      const before = findBoost(await loadDocument(), clean);
      const wasApproved = before?.javascript ? await isApproved(await boostApprovals(), before.id, before.javascript) : false;
      const boost = await updateDocument((doc, now) => saveBoost(doc, clean, patch, now));
      await recordApproval(boost, patch, wasApproved);
      await syncBoosts(); // The page must not wait for the change notice to reach the worker.
      return boost;
    },
    'boosts.delete': async ({ id }) => {
      const removed = await updateDocument((doc, now) => deleteBoost(doc, id, now));
      await syncBoosts();
      // Deleting can be undone for 10 seconds, like every other delete (constitution 8).
      return removed ? pushUndo({ label: `Deleted the Boost for ${removed.site}`, boosts: [removed] }) : null;
    },
    'boosts.restoreZaps': ({ site }) => restoreZaps(boostSite(site)),
    'boosts.status': async () => ({ paused: (await loadBoostsDevice()).paused, userScripts: await userScriptStatus(), awaitingApproval: await awaitingApproval((await loadDocument()).boosts) }),
    'boosts.setPaused': ({ paused }) => setBoostsPaused(paused),
    'boosts.export': async ({ id }) => {
      const doc = await loadDocument();
      const boost = doc.boosts.find((b) => b.id === id);
      if (!boost) throw new LifeboatError('noBoost', 'That Boost no longer exists.');
      return { name: boostFileName(boost), text: exportBoostFile(boost, Date.now()) };
    },
    'boosts.import': async ({ text }) => {
      const outcome = readBoostFile(text);
      if (!outcome.ok) throw new LifeboatError('boostFile', outcome.message);
      const result = await updateDocument((doc, now) => importBoost(doc, outcome.boost, now));
      await syncBoosts();
      return result;
    },
    'boosts.startZap': ({ tabId }) => startZap(tabId),
    'boosts.sync': () => syncBoosts(),
  },

  // What Zap's and the Boost's own page scripts report. Each changes the Boost of the sender's own site only.
  contentHandlers: {
    'boosts.zap': async ({ selector }, sender) => {
      const site = siteOfSender(sender);
      const doc = await loadDocument();
      if (!isModuleOn(doc.settings, 'boosts')) throw new LifeboatError('moduleOff', 'Boosts are switched off.');
      await updateDocument((draft, now) => {
        if (!hideElement(draft, site, selector, now)) throw new LifeboatError('badSelector', 'That element could not be described.');
      });
      await syncBoosts();
    },
    'boosts.unzap': async ({ selector, site }, sender) => {
      const target = siteOfSender(sender, site);
      await updateDocument((doc, now) => {
        showElement(doc, target, selector, now);
      });
      await syncBoosts();
    },
    // The page script's own site only, taken from what the browser says about the sender.
    'boosts.compiled': (_payload, sender) => compiledBoostFor(siteOf(sender.url ?? sender.tab?.url ?? null)),
    'boosts.measured': async ({ invert }, sender) => {
      const site = boostSite(sender.tab?.url ?? null);
      if (site) await rememberInvert(site, invert === true);
    },
  },

  commands: {
    'boosts.open': ({ windowId }) => showPanel('boosts', undefined, windowId),
    'boosts.zap': async ({ tab, windowId }) => {
      const url = tab ? tabUrl(tab) : '';
      const doc = await loadDocument();
      // Zap needs the site's access, which only a click in the sidebar can ask for.
      if (tab?.id !== undefined && findBoost(doc, boostSite(url)) && (await canScript(url))) await startZap(tab.id);
      else await showPanel('boosts', 'zap', windowId);
    },
    'boosts.restore': async ({ tab }) => {
      const site = boostSite(tab ? tabUrl(tab) : null);
      if (!(await restoreZaps(site))) emit('panel.notice', { text: site ? `Nothing is hidden on ${site}.` : 'Open a page of the site first.', tone: 'info' });
    },
    'boosts.disableAll': async () => {
      await setBoostsPaused(true);
      emit('panel.notice', { text: 'All Boosts are switched off. “Switch all Boosts on” brings them back.', tone: 'info' });
    },
    'boosts.enableAll': async () => {
      await setBoostsPaused(false);
      emit('panel.notice', { text: 'Boosts are back on.', tone: 'info' });
    },
  },

  remote: {
    'boosts.setEnabled': async (args) => {
      if (typeof args.id !== 'string' || typeof args.enabled !== 'boolean') throw new LifeboatError('badArguments', '"id" and "enabled" are required.');
      await setEnabled(args.id, args.enabled);
      await syncBoosts();
      return {};
    },
    'boosts.setAllEnabled': async (args) => {
      if (typeof args.enabled !== 'boolean') throw new LifeboatError('badArguments', '"enabled" is required.');
      await setBoostsPaused(!args.enabled);
      return {};
    },
  },

  onStart: () => syncBoosts(),
  onSwitch: () => syncBoosts(),
  onDocumentChanged: async (doc, previous) => {
    if (!previous || JSON.stringify(doc.boosts) !== JSON.stringify(previous.boosts)) await syncBoosts();
  },
};
