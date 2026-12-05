/**
 * Boosts in the sidebar (E4): the view where a site's Boost is made and
 * edited, and the mark on the rows of tabs a Boost is changing.
 */
import { useEffect, useRef, useState } from 'preact/hooks';
import { request } from '../../../bus/bus';
import type { BoostsDevice } from '../../../background/boosts';
import type { BoostsStatus } from '../../../background/features/boosts';
import { BOOST_FONTS, MAX_TEXT_SIZE, MIN_TEXT_SIZE } from '../../../core/boost-css';
import type { BoostPatch } from '../../../core/boosts';
import { boostHasEffect, boostSite, findBoost } from '../../../core/boosts';
import { userMessage } from '../../../core/errors';
import type { Boost, LifeboatDocument } from '../../../core/model';
import { requestAccess, requestSites } from '../../../platform/permissions';
import { KEYS } from '../../../storage/keys';
import { readFileBytes, saveTextFile } from '../../shared/files';
import { BoltIcon, DownloadIcon, TrashIcon, UploadIcon } from '../../shared/icons';
import { Switch } from '../SettingsView';
import type { PanelContext } from '../slots';
import { contribute, registerModuleInfo, registerView } from '../slots';
import { hostAllowed, useKey, useOrigins } from './shared';

const noDevice = (): BoostsDevice => ({ paused: false, invert: {}, compiled: [] });

export const JAVASCRIPT_RISK =
  'JavaScript in a Boost runs on every page of this site with everything the page itself can do: it can read what you type there, see what the page shows you, and act as you on that site. Only use code you wrote yourself or have read and understood.';

function boosted(doc: LifeboatDocument, device: BoostsDevice, url: string | null | undefined): boolean {
  if (device.paused) return false;
  const boost = findBoost(doc, boostSite(url));
  return Boolean(boost && boost.enabled && boostHasEffect(boost));
}

/** The mark on a tab's row: a Boost is changing this page (E4 requirement 4). */
function BoostMark({ context, url }: { context: PanelContext; url: string | null | undefined }) {
  const device = useKey<BoostsDevice>(KEYS.boosts, noDevice);
  if (!boosted(context.doc, device, url)) return null;
  return (
    <button type="button" class="icon-btn always boost-mark" tabIndex={-1} aria-label="Boosted: open this site’s Boost" title="A Boost is changing this page" onClick={() => context.go('boosts')}>
      <BoltIcon />
    </button>
  );
}

function useStatus(): [BoostsStatus | null, () => void] {
  const [status, setStatus] = useState<BoostsStatus | null>(null);
  const refresh = (): void => void request('boosts.status', {}).then(setStatus, () => undefined);
  useEffect(() => {
    refresh();
    // The user flips "Allow User Scripts" on another page: look again when they come back.
    const onFocus = (): void => refresh();
    window.addEventListener('focus', onFocus);
    document.addEventListener('visibilitychange', onFocus);
    return () => {
      window.removeEventListener('focus', onFocus);
      document.removeEventListener('visibilitychange', onFocus);
    };
  }, []);
  return [status, refresh];
}

/** A text box that saves a moment after typing stops, so the page follows along. */
function CodeBox({ value, label, disabled, placeholder, onSave }: { value: string; label: string; disabled?: boolean; placeholder?: string; onSave(text: string): void }) {
  const [text, setText] = useState(value);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const mine = useRef(value);
  useEffect(() => {
    // Follow changes made elsewhere, but never overwrite what is being typed.
    if (value !== mine.current) {
      mine.current = value;
      setText(value);
    }
  }, [value]);
  return (
    <textarea
      class="field code"
      rows={7}
      spellcheck={false}
      aria-label={label}
      placeholder={placeholder}
      disabled={disabled}
      value={text}
      onInput={(event) => {
        const next = (event.currentTarget as HTMLTextAreaElement).value;
        setText(next);
        mine.current = next;
        clearTimeout(timer.current);
        timer.current = setTimeout(() => onSave(next), 250);
      }}
      onBlur={() => {
        clearTimeout(timer.current);
        // What was typed last, which may be newer than what has been drawn.
        if (mine.current !== value) onSave(mine.current);
      }}
    />
  );
}

function JavascriptSection({ boost, status, refresh, save, context }: { boost: Boost; status: BoostsStatus | null; refresh(): void; save(patch: BoostPatch): void; context: PanelContext }) {
  const [understood, setUnderstood] = useState(false);
  const state = status?.userScripts ?? 'needsPermission';
  if (state === 'unsupported') {
    return (
      <div class="boost-group" data-boost-section="javascript">
        <h3>JavaScript</h3>
        <p class="limit">This browser does not run user-written scripts from extensions, so a Boost’s JavaScript does not run here. Any JavaScript this Boost has is kept with your data, untouched, for browsers that can run it.</p>
      </div>
    );
  }
  const ready = state === 'ready';
  // Switched on in the data, but this code was never approved in this browser: it does not run here (X9.9).
  const waiting = boost.javascriptEnabled === true && (status?.awaitingApproval ?? []).includes(boost.id);
  const runs = boost.javascriptEnabled === true && !waiting;
  return (
    <div class="boost-group" data-boost-section="javascript">
      <h3>JavaScript</h3>
      <p class="limit" data-testid="js-risk">
        {JAVASCRIPT_RISK}
      </p>
      {ready ? null : (
        <div class="boost-steps">
          <p class="hint">The editor stays off until the browser’s own switch for user scripts is on for Lifeboat. Two steps, both yours to take:</p>
          <ol>
            <li>
              {state === 'needsPermission' ? (
                <button
                  type="button"
                  class="btn"
                  onClick={() => {
                    void requestAccess('userScripts').then(() => {
                      refresh();
                      return request('boosts.sync', {});
                    });
                  }}
                >
                  Let Lifeboat register user scripts
                </button>
              ) : (
                <span>Lifeboat may register user scripts. Done.</span>
              )}
            </li>
            <li>
              Open Lifeboat’s page in the browser’s extension settings and switch on “Allow User Scripts”.{' '}
              <button type="button" class="link-btn" onClick={() => void chrome.tabs.create({ url: `chrome://extensions/?id=${chrome.runtime.id}` })}>
                Open that page
              </button>
            </li>
          </ol>
        </div>
      )}
      <CodeBox value={boost.javascript ?? ''} label="JavaScript for this site" disabled={!ready} placeholder={ready ? '// Runs after each page of this site has loaded.' : 'Off until “Allow User Scripts” is switched on.'} onSave={(javascript) => save({ javascript })} />
      {ready ? (
        <>
          {waiting ? (
            <p class="limit" data-testid="js-awaiting-approval">
              This JavaScript was switched on somewhere else (another device, or a file). It does not run in this browser until you read it and switch it on here.
            </p>
          ) : null}
          {runs ? null : (
            <label class="check">
              <input type="checkbox" checked={understood} onChange={(event) => setUnderstood((event.currentTarget as HTMLInputElement).checked)} /> I have read this code and the warning above.
            </label>
          )}
          <div class="boost-line">
            <span>Run this JavaScript</span>
            <Switch
              checked={runs}
              disabled={!runs && (!understood || !(boost.javascript ?? '').trim())}
              label="Run this JavaScript"
              onChange={(on) => {
                // Then ask again whether it waits for approval: switching it on here is the approval.
                void context.run(async () => {
                  await request('boosts.save', { site: boost.site, patch: { javascriptEnabled: on } });
                  refresh();
                });
                if (on) context.notify('This Boost’s JavaScript runs from the next time a page of the site loads.');
              }}
            />
          </div>
        </>
      ) : null}
    </div>
  );
}

function Editor({ boost, tabId, allowed, status, refresh, context }: { boost: Boost; tabId: number | null; allowed: boolean; status: BoostsStatus | null; refresh(): void; context: PanelContext }) {
  const save = (patch: BoostPatch): void => void context.run(() => request('boosts.save', { site: boost.site, patch }));
  const knownFont = BOOST_FONTS.some((font) => font.id === boost.font);
  const size = boost.textSize ?? 100;
  const hidden = boost.hiddenElements ?? [];
  return (
    <div class="boost-editor" data-boost-site={boost.site}>
      <div class="boost-line">
        <span class="setting-title">Boost for {boost.site}</span>
        <Switch checked={boost.enabled} label={`Boost for ${boost.site}`} onChange={(enabled) => save({ enabled })} />
      </div>
      {allowed ? null : (
        <p class="limit" data-testid="boost-no-access">
          Lifeboat has no access to {boost.site}, so this Boost cannot change its pages yet.{' '}
          <button type="button" class="link-btn" onClick={() => void requestSites([boost.site]).then(() => request('boosts.sync', {}))}>
            Allow access to {boost.site}
          </button>
        </p>
      )}

      <div class="boost-group">
        <h3>Look</h3>
        <div class="boost-line">
          <label for="boost-tint">Colour tint</label>
          <span class="boost-controls">
            <input id="boost-tint" type="color" value={boost.tint ?? '#3B82F6'} onInput={(event) => save({ tint: (event.currentTarget as HTMLInputElement).value })} />
            <button type="button" class="btn quiet" disabled={!boost.tint} onClick={() => save({ tint: null })}>
              None
            </button>
          </span>
        </div>
        <div class="boost-line">
          <label for="boost-scheme">Light or dark</label>
          <select id="boost-scheme" class="field" value={boost.colorScheme ?? ''} onChange={(event) => save({ colorScheme: ((event.currentTarget as HTMLSelectElement).value || null) as Boost['colorScheme'] })}>
            <option value="">As the site has it</option>
            <option value="light">Always light</option>
            <option value="dark">Always dark</option>
          </select>
        </div>
        <div class="boost-line">
          <label for="boost-font">Font</label>
          <select id="boost-font" class="field" value={boost.font ? (knownFont ? boost.font : 'other') : ''} onChange={(event) => { const value = (event.currentTarget as HTMLSelectElement).value; save({ font: value === 'other' ? (knownFont || !boost.font ? 'Georgia' : boost.font) : value || null }); }}>
            <option value="">The site’s own</option>
            {BOOST_FONTS.map((font) => (
              <option key={font.id} value={font.id}>
                {font.label}
              </option>
            ))}
            <option value="other">A font on this device…</option>
          </select>
        </div>
        {boost.font && !knownFont ? (
          <div class="boost-line">
            <label for="boost-font-name">Font name</label>
            <input id="boost-font-name" class="field" type="text" value={boost.font} onChange={(event) => save({ font: (event.currentTarget as HTMLInputElement).value })} />
          </div>
        ) : null}
        <div class="boost-line">
          <label for="boost-size">Text size</label>
          <span class="boost-controls">
            <input id="boost-size" type="range" min={MIN_TEXT_SIZE} max={200} step={5} value={Math.min(200, Math.max(MIN_TEXT_SIZE, size))} aria-valuetext={`${size} percent`} onChange={(event) => save({ textSize: Number((event.currentTarget as HTMLInputElement).value) })} />
            <output for="boost-size">{Math.min(MAX_TEXT_SIZE, size)}%</output>
          </span>
        </div>
      </div>

      <div class="boost-group">
        <h3>Zap</h3>
        <p class="hint">Click anything on the page to hide it here from now on.</p>
        <button
          type="button"
          class="btn"
          disabled={tabId === null || !allowed}
          onClick={() => {
            if (tabId !== null) void context.run(() => request('boosts.startZap', { tabId }));
          }}
        >
          <BoltIcon /> Zap something on this page
        </button>
        {hidden.length > 1 ? (
          <button type="button" class="btn quiet" onClick={() => void context.run(() => request('boosts.restoreZaps', { site: boost.site }))}>
            Show all {hidden.length} again
          </button>
        ) : null}
        {hidden.length > 0 ? (
          <ul class="zap-list" aria-label="Hidden elements">
            {hidden.map((selector) => (
              <li key={selector}>
                <code title={selector}>{selector}</code>
                <button type="button" class="btn quiet" aria-label={`Show ${selector} again`} onClick={() => void context.run(() => request('boosts.unzap', { selector, site: boost.site }))}>
                  Show again
                </button>
              </li>
            ))}
          </ul>
        ) : null}
      </div>

      <div class="boost-group">
        <h3>CSS</h3>
        <CodeBox value={boost.css ?? ''} label="CSS for this site" placeholder="/* Added before the page first paints. */" onSave={(css) => save({ css })} />
      </div>

      <JavascriptSection boost={boost} status={status} refresh={refresh} save={save} context={context} />

      <div class="boost-foot">
        <button
          type="button"
          class="btn"
          onClick={() =>
            void context.run(async () => {
              const file = await request('boosts.export', { id: boost.id });
              saveTextFile(file.name, file.text);
            })
          }
        >
          <DownloadIcon /> Export this Boost
        </button>
        <button type="button" class="btn danger" onClick={() => void context.run(() => request('boosts.delete', { id: boost.id }))}>
          <TrashIcon /> Delete
        </button>
      </div>
    </div>
  );
}

export function BoostsView({ context, action }: { context: PanelContext; action?: string }) {
  const { doc, live, model } = context;
  const device = useKey<BoostsDevice>(KEYS.boosts, noDevice);
  const origins = useOrigins();
  const [status, refresh] = useStatus();
  const [chosen, setChosen] = useState<string | null>(null);
  const picker = useRef<HTMLInputElement>(null);

  const tab = model.activeTabId !== null ? live.tabs[model.activeTabId] : undefined;
  const here = boostSite(tab?.url);
  const site = chosen ?? here;
  const boost = findBoost(doc, site);
  const tabId = tab && site === here ? tab.id : null;
  const allowed = hostAllowed(origins, site);

  /** Makes this site's Boost. Access to the site is asked for here, for this site and no other (E4 requirement 7). */
  const create = (thenZap: boolean): void => {
    if (!site) return;
    const asking = allowed ? Promise.resolve(true) : requestSites([site]);
    void context.run(async () => {
      const granted = await asking;
      await request('boosts.save', { site, patch: {} });
      if (!granted) context.notify(`Lifeboat was not given access to ${site}. The Boost is saved and starts working once you allow it.`);
      else if (thenZap && tabId !== null) await request('boosts.startZap', { tabId });
    });
  };

  const importFile = async (file: File): Promise<void> => {
    try {
      const text = new TextDecoder().decode(await readFileBytes(file));
      const result = await request('boosts.import', { text });
      setChosen(result.boost.site);
      const parts = [`Imported the Boost for ${result.boost.site}.`];
      if (result.replaced) parts.push('It replaced the Boost that site had.');
      if (result.javascriptOff) parts.push('It came with JavaScript, which is switched off. Read it before you turn it on.');
      if (!hostAllowed(origins, result.boost.site)) parts.push(`Allow access to ${result.boost.site} below for it to take effect.`);
      context.notify(parts.join(' '));
    } catch (error) {
      context.notify(userMessage(error), 'error');
    }
  };

  const others = doc.boosts.filter((b) => b.site !== site).sort((a, b) => a.site.localeCompare(b.site));

  return (
    <div class="view padded boosts-view">
      {device.paused ? (
        <div class="card boost-paused" role="status">
          <p>All Boosts are switched off. Nothing has been deleted.</p>
          <button type="button" class="btn primary" onClick={() => void context.run(() => request('boosts.setPaused', { paused: false }))}>
            Switch Boosts back on
          </button>
        </div>
      ) : null}

      <section class="card">
        {boost ? (
          <Editor boost={boost} tabId={tabId} allowed={allowed} status={status} refresh={refresh} context={context} />
        ) : site ? (
          <div class="boost-new">
            <h2>{site}</h2>
            <p class="hint">A Boost changes how one site looks: a colour tint, light or dark, the font, the text size, things you hide with Zap, and your own CSS.</p>
            <p class="hint">Creating it asks the browser for access to {site}, and to no other site, so the changes can be made on its pages.</p>
            <div class="boost-foot">
              <button type="button" class="btn primary" onClick={() => create(false)}>
                Boost {site}
              </button>
              <button type="button" class="btn" disabled={tabId === null} onClick={() => create(true)}>
                <BoltIcon /> Zap something on this page
              </button>
            </div>
            {action === 'zap' ? <p class="hint">Zap needs a Boost for this site first: press the button above.</p> : null}
          </div>
        ) : (
          <p class="hint">Open a web page to boost its site. The browser’s own pages cannot be changed.</p>
        )}
      </section>

      {others.length > 0 ? (
        <section class="card" aria-label="Other Boosts">
          <h2>Other sites</h2>
          {others.map((other) => (
            <div class="boost-line" key={other.id}>
              <button type="button" class="link-btn" onClick={() => setChosen(other.site)}>
                {other.site}
              </button>
              <Switch checked={other.enabled} label={`Boost for ${other.site}`} onChange={(enabled) => void context.run(() => request('boosts.save', { site: other.site, patch: { enabled } }))} />
            </div>
          ))}
        </section>
      ) : null}

      <div class="boost-foot">
        {chosen && chosen !== here ? (
          <button type="button" class="btn quiet" onClick={() => setChosen(null)}>
            Back to this tab’s site
          </button>
        ) : null}
        <button type="button" class="btn" onClick={() => picker.current?.click()}>
          <UploadIcon /> Import a Boost
        </button>
        <input
          ref={picker}
          type="file"
          accept=".json,application/json"
          hidden
          aria-label="Boost file to import"
          onChange={(event) => {
            const input = event.currentTarget as HTMLInputElement;
            const file = input.files?.[0];
            input.value = '';
            if (file) void importFile(file);
          }}
        />
        {doc.boosts.length > 0 && !device.paused ? (
          <button type="button" class="btn quiet" onClick={() => void context.run(() => request('boosts.setPaused', { paused: true }))}>
            Switch all Boosts off
          </button>
        ) : null}
      </div>
    </div>
  );
}

export function registerBoosts(): void {
  registerModuleInfo({
    id: 'boosts',
    title: 'Boosts',
    description: 'Restyle one site: a tint, light or dark, the font, the text size, hidden elements and your own CSS.',
    limit: (caps) =>
      caps.userScripts
        ? 'Styles are in place before the page first paints, on sites you allow one at a time. A Boost’s JavaScript runs only after you switch on “Allow User Scripts” for Lifeboat in the browser’s extension settings; until then its editor is off.'
        : 'Styles are in place before the page first paints, on sites you allow one at a time. This browser does not run user-written scripts from extensions, so a Boost’s JavaScript is kept with your data and never runs here.',
  });
  registerView({ id: 'boosts', module: 'boosts', title: 'Boosts', menuLabel: 'Boosts', render: ({ context, action }) => <BoostsView context={context} {...(action ? { action } : {})} /> });
  contribute({ id: 'boosts.tabMark', module: 'boosts', slot: 'tabRow.actions', render: ({ context, row }) => <BoostMark context={context} url={row.tab.url} /> });
  contribute({ id: 'boosts.itemMark', module: 'boosts', slot: 'itemRow.actions', render: ({ context, row }) => (row.tab ? <BoostMark context={context} url={row.tab.url} /> : null) });
}
