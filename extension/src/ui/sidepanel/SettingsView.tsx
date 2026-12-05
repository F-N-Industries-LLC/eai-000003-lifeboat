/**
 * Settings. Every feature can be switched off here (constitution 13), every
 * optional permission is asked for here with one sentence saying why
 * (constitution 7), and every limit this browser puts on a feature is stated
 * beside that feature (E1 requirement 8).
 */
import type { ComponentChildren } from 'preact';
import { useEffect, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import { COMMANDS, manifestName, shortcutParts } from '../../core/commands';
import { BUILT_IN_HANDOFFS, cleanHandoffPatterns } from '../../core/handoff';
import type { MatchType, ModuleId, Rule, Settings, SidebarTextSize, Space } from '../../core/model';
import { isModuleOn, MATCH_TYPES, settingValue } from '../../core/model';
import type { RouteResult } from '../../core/routing';
import { extensionRuleSupport, REGEX_PORTABILITY_WARNING, ruleHasBrokenPattern, ruleHasUnportablePattern } from '../../core/routing';
import { sortedByOrder } from '../../core/util';
import { browserId, browserName } from '../../platform/browser-id';
import { capabilityNotes } from '../../platform/capabilities';
import type { OptionalAccessId } from '../../platform/permissions';
import { canRequest, heldFromInstall, OPTIONAL_ACCESS } from '../../platform/permissions';
import { useAccess } from '../shared/hooks';
import { ChevronIcon, PlusIcon, TrashIcon } from '../shared/icons';
import type { PanelContext } from './slots';
import { textSizeOf } from './model';
import { contributionsFor, moduleInfoList } from './slots';

const MATCH_LABELS: Record<MatchType, string> = { contains: 'Address contains', startsWith: 'Address starts with', hostIs: 'Host is', hostEndsWith: 'Host ends with', regex: 'Regular expression' };

export function Section({ id, title, children }: { id: string; title: string; children: ComponentChildren }) {
  return (
    <section class="card settings-section" aria-labelledby={`settings-${id}`}>
      <h2 id={`settings-${id}`}>{title}</h2>
      {children}
    </section>
  );
}

export function Switch({ checked, onChange, label, disabled }: { checked: boolean; onChange(on: boolean): void; label: string; disabled?: boolean }) {
  return <button type="button" role="switch" class="switch" aria-checked={checked ? 'true' : 'false'} aria-label={label} disabled={disabled} onClick={() => onChange(!checked)} />;
}

export function SettingRow({ title, note, limit, control }: { title: string; note?: string; limit?: string | null; control: ComponentChildren }) {
  return (
    <div class="setting">
      <div class="setting-text">
        <span class="setting-title">{title}</span>
        {note ? <span class="hint">{note}</span> : null}
        {limit ? <span class="limit">{limit}</span> : null}
      </div>
      <div class="setting-control">{control}</div>
    </div>
  );
}

/** One optional permission: off until asked for, with its reason, and it can be given back. */
function AccessRow({ id, title, unavailable }: { id: OptionalAccessId; title: string; unavailable?: string }) {
  const access = useAccess(id);
  const possible = canRequest(id);
  const builtIn = heldFromInstall(id);
  return (
    <SettingRow
      title={title}
      note={OPTIONAL_ACCESS[id].reason}
      limit={possible ? null : builtIn ? 'In this browser this comes with Lifeboat and cannot be switched off here.' : (unavailable ?? 'This browser does not offer this.')}
      control={<Switch checked={access.granted} disabled={!possible} label={title} onChange={(on) => void (on ? access.ask() : access.revoke())} />}
    />
  );
}

/**
 * The browser's bookmarks or history as a source of the command bar (build
 * document X9.2). Off until turned on; the browser's permission is asked for
 * at that moment, from this click, and given back when it is turned off.
 */
function SourceRow({ id, title, on, set, context }: { id: 'bookmarks' | 'history'; title: string; on: boolean; set(value: boolean): Promise<void>; context: PanelContext }) {
  const access = useAccess(id);
  const possible = canRequest(id) || heldFromInstall(id);
  const turn = (value: boolean): void => {
    if (!value) {
      void set(false).then(() => access.revoke());
      return;
    }
    // The browser only shows its question when asked straight from a click.
    void access.ask().then((granted) => {
      if (granted) void set(true);
      else context.notify(`The browser did not give Lifeboat access to your ${id}, so they stay out of the command bar.`);
    });
  };
  return (
    <SettingRow
      title={title}
      note={OPTIONAL_ACCESS[id].reason}
      limit={possible ? (on && !access.granted ? 'The browser’s permission has been taken away since. Turn this off and on again to ask for it.' : null) : `This browser gives extensions no access to its ${id}.`}
      control={<Switch checked={on && access.granted} disabled={!possible} label={title} onChange={turn} />}
    />
  );
}

/** Hand-off tabs (X9.5): the switch, what is built in, and the user's own patterns, one to a line. */
function HandoffSettings({ settings, set, context }: { settings: Settings; set(patch: Partial<Settings>): Promise<void>; context: PanelContext }) {
  const on = settingValue(settings, 'closeHandoffTabs');
  const saved = cleanHandoffPatterns(Array.isArray(settings.handoffPatterns) ? settings.handoffPatterns : []);
  return (
    <>
      <SettingRow
        title="Close leftover hand-off tabs"
        note="A tab that only exists to launch another app, such as a Zoom join link, is archived and closed 60 seconds after it opens."
        limit="Never a pinned tab, a tab that has moved on to another page, or the only tab in its window."
        control={<Switch checked={on} label="Close leftover hand-off tabs" onChange={(value) => void set({ closeHandoffTabs: value })} />}
      />
      {on ? (
        <div class="setting stacked">
          <label class="setting-title" for="handoff-patterns">
            Your own patterns
          </label>
          <span class="hint">
            One to a line: a host and the start of a path, with * for anything, such as <code>meet.example.com/launch/*</code>. Built in: {BUILT_IN_HANDOFFS.map((entry) => `${entry.name} (${entry.shown})`).join(', ')}.
          </span>
          <textarea
            id="handoff-patterns"
            class="field patterns"
            spellcheck={false}
            defaultValue={saved.join('\n')}
            onChange={(event) => {
              const field = event.currentTarget as HTMLTextAreaElement;
              const typed = field.value.split('\n').map((line) => line.trim()).filter(Boolean);
              const clean = cleanHandoffPatterns(typed);
              field.value = clean.join('\n');
              if (clean.length < typed.length) context.notify(`${typed.length - clean.length} ${typed.length - clean.length === 1 ? 'line was' : 'lines were'} not a pattern Lifeboat can use, and ${typed.length - clean.length === 1 ? 'was' : 'were'} left out.`);
              void set({ handoffPatterns: clean });
            }}
          />
        </div>
      ) : null}
    </>
  );
}

export function SettingsView({ context, action }: { context: PanelContext; action?: string | undefined }) {
  const { doc, caps, run } = context;
  // A command such as "Open link routing" names the section to show.
  useEffect(() => {
    if (!action) return;
    const heading = document.getElementById(`settings-${action}`);
    heading?.closest('section')?.scrollIntoView?.({ block: 'start' });
  }, [action]);
  const settings = doc.settings;
  const notes = capabilityNotes(caps);
  const set = (patch: Partial<Settings>): Promise<void> => run(() => request('settings.set', { patch }));
  const setModule = (id: ModuleId, on: boolean): Promise<void> => run(() => request('settings.setModule', { id, on }));
  const on = (id: ModuleId): boolean => isModuleOn(settings, id);

  return (
    <div class="view padded settings">
      <Section id="appearance" title="Appearance">
        <SettingRow
          title="Theme"
          control={
            <select class="field" aria-label="Theme" value={settingValue(settings, 'appearance')} onChange={(event) => void set({ appearance: (event.currentTarget as HTMLSelectElement).value as Settings['appearance'] })}>
              <option value="system">Match the system</option>
              <option value="light">Light</option>
              <option value="dark">Dark</option>
            </select>
          }
        />
        <AccessRow id="siteIcons" title="Show site icons" {...(notes.favicons ? { unavailable: notes.favicons } : {})} />
      </Section>

      {on('sidebar') ? (
        <Section id="sidebar" title="Sidebar">
          <SettingRow
            title="Icons only"
            note="Shows every pinned and open tab as an icon, so far more fit. Names appear on hover and are read out as before. “Switch the sidebar between full and icons only” is a command you can give a shortcut."
            control={<Switch checked={settingValue(settings, 'compactSidebar')} label="Icons only" onChange={(value) => void set({ compactSidebar: value })} />}
          />
          <SettingRow
            title="Text size"
            control={
              <select class="field" aria-label="Text size" value={textSizeOf(settings)} onChange={(event) => void set({ sidebarTextSize: (event.currentTarget as HTMLSelectElement).value as SidebarTextSize })}>
                <option value="small">Small</option>
                <option value="medium">Medium</option>
                <option value="large">Large</option>
                <option value="larger">Larger</option>
              </select>
            }
          />
          <SettingRow
            title="Preview a closed folder"
            note="Rest the pointer on a closed folder, or press V on it, to see what is inside, most recently viewed first."
            control={<Switch checked={settingValue(settings, 'folderHoverPreview')} label="Preview a closed folder" onChange={(value) => void set({ folderHoverPreview: value })} />}
          />
          <p class="limit" id="sidebar-browser-decides">
            {caps.sidePanel
              ? `${browserName(browserId())} decides where the sidebar sits and how wide it is, not Lifeboat. Choose the left or right edge in the browser’s own settings, under Appearance, “Side panel position”, and drag the panel’s inner edge to change its width. The browser sets a smallest width, so even with icons only the panel cannot shrink to a strip, and it cannot float as its own window, show when the pointer rests on the screen edge, or tap the trackpad as you drag. The Lifeboat app does those.`
              : 'This browser has no side panel, so the sidebar opens from the toolbar button at a size the browser fixes, or in a tab.'}
          </p>
        </Section>
      ) : null}

      <Section id="features" title="Features">
        <p class="hint">Switch off anything you do not use. The rest keeps working.</p>
        {moduleInfoList(caps).map((info) => (
          <SettingRow key={info.id} title={info.title} note={info.description} limit={info.limit?.(caps) ?? null} control={<Switch checked={on(info.id)} label={info.title} onChange={(value) => void setModule(info.id, value)} />} />
        ))}
      </Section>

      {on('spaces') ? (
        <Section id="spaces" title="Spaces">
          <SettingRow
            title="Give each Space its own window"
            note="Entering a Space then brings its window forward instead of collapsing tab groups."
            limit={caps.tabGroups ? (notes.tabsMove ?? null) : (notes.tabGroups ?? null)}
            control={<Switch checked={!caps.tabGroups || settingValue(settings, 'spacePerWindow')} disabled={!caps.tabGroups} label="Give each Space its own window" onChange={(value) => void set({ spacePerWindow: value })} />}
          />
          {caps.tabGroups && context.live.noSingleTabGroups && settingValue(settings, 'spacePerWindow') !== true ? (
            <p class="limit" id="spaces-browser-groups">
              This browser makes no tab group of a single tab, and rearranges tab groups on its own, so a Space’s tab can show outside the Space’s group for a while. Lifeboat keeps track of each tab’s Space itself: the sidebar, switching Spaces and Clear still go by it. A Space’s group forms when it has two tabs.
            </p>
          ) : null}
          <SettingRow
            title="Wrap around at the ends"
            note="Going past the last Space, by swipe or shortcut, comes round to the first. Off: it stops at each end."
            control={<Switch checked={settingValue(settings, 'spaceWrapAround')} label="Wrap around at the ends" onChange={(value) => void set({ spaceWrapAround: value })} />}
          />
          <p class="hint">Each Space’s colour, icon and archive time are set from the Space itself: double-click it at the foot of the sidebar, or press E on it in the list that opens from the Space’s name at the top.</p>
        </Section>
      ) : null}

      {on('autoArchive') ? (
        <Section id="archive" title="Archive">
          <SettingRow
            title="Keep archived pages for"
            control={
              <select
                class="field"
                aria-label="Keep archived pages for"
                value={String(settingValue(settings, 'archiveRetentionDays'))}
                onChange={(event) => {
                  const value = (event.currentTarget as HTMLSelectElement).value;
                  void set({ archiveRetentionDays: value === 'null' ? null : Number(value) });
                }}
              >
                {[7, 30, 90, 365].map((days) => (
                  <option key={days} value={String(days)}>
                    {days === 365 ? '1 year' : `${days} days`}
                  </option>
                ))}
                {[7, 30, 90, 365].includes(settingValue(settings, 'archiveRetentionDays') ?? 30) || settingValue(settings, 'archiveRetentionDays') === null ? null : (
                  <option value={String(settingValue(settings, 'archiveRetentionDays'))}>{settingValue(settings, 'archiveRetentionDays')} days</option>
                )}
                <option value="null">Forever</option>
              </select>
            }
          />
          <p class="hint">
            The clock is the real one: a tab left untouched for longer than its Space’s archive time is archived even if the browser was closed for part of that time, at the first check after it starts again. A tab that is playing sound is never archived, and the two tabs of a Split View are archived together or not at all.
          </p>
          <HandoffSettings settings={settings} set={set} context={context} />
          <div class="setting-links">
            <button type="button" class="btn" onClick={() => context.go('archive')}>
              Open the archive
            </button>
            <button type="button" class="btn quiet" onClick={() => void run(async () => context.notify(`Archived ${(await request('archive.runNow', {})).archived} tabs`))}>
              Run the archive check now
            </button>
          </div>
        </Section>
      ) : null}

      {on('commandBar') || on('quickKeys') ? (
        <Section id="commandbar" title="Command bar and quick keys">
          {on('commandBar') ? (
            <>
              <AccessRow id="overlay" title="Open the command bar over the page" unavailable="This browser cannot draw the command bar over a page, so it opens in a small window." />
              <SettingRow
                title="Forgive small typing mistakes"
                note="One wrong, missing or swapped letter in a word of four letters or more still finds its result, listed after the exact matches."
                control={<Switch checked={settingValue(settings, 'commandBarTypos')} label="Forgive small typing mistakes" onChange={(value) => void set({ commandBarTypos: value })} />}
              />
              <SourceRow id="bookmarks" title="Search the browser’s bookmarks" on={settingValue(settings, 'bookmarksInCommandBar')} set={(value) => set({ bookmarksInCommandBar: value })} context={context} />
              <SourceRow id="history" title="Search the browser’s history" on={settingValue(settings, 'historyInCommandBar')} set={(value) => set({ historyInCommandBar: value })} context={context} />
              <p class="hint">Bookmarks and history appear as their own groups after archived pages. While either is on, a paired Lifeboat app can search it too.</p>
              <SettingRow
                title="Search the web with"
                note="The address used for “Search the web”. %s stands for what you typed."
                control={
                  <input
                    class="field wide"
                    type="text"
                    aria-label="Search address"
                    defaultValue={settingValue(settings, 'searchEngine')}
                    onChange={(event) => {
                      const value = (event.currentTarget as HTMLInputElement).value.trim();
                      if (/^https?:\/\/.+%s/.test(value)) void set({ searchEngine: value });
                      else context.notify('A search address starts with https:// and contains %s.', 'error');
                    }}
                  />
                }
              />
            </>
          ) : null}
          {on('quickKeys') ? <AccessRow id="clipboard" title="Copy without an extra key press" /> : null}
        </Section>
      ) : null}

      {on('miniWindow') && caps.windows ? (
        <Section id="mini" title="Mini window">
          <SettingRow title="Use mini windows" note="Off: the shortcut and the right-click entry go away." control={<Switch checked={settingValue(settings, 'miniWindowEnabled')} label="Use mini windows" onChange={(value) => void set({ miniWindowEnabled: value })} />} />
          <SettingRow
            title="Archive and close an unused mini window after"
            control={
              <select class="field" aria-label="Archive and close an unused mini window after" value={String(settingValue(settings, 'miniWindowIdleHours'))} onChange={(event) => void set({ miniWindowIdleHours: Number((event.currentTarget as HTMLSelectElement).value) })}>
                {[...new Set([1, 3, 6, 12, 24, settingValue(settings, 'miniWindowIdleHours')])].sort((a, b) => a - b).map((hours) => (
                  <option key={hours} value={String(hours)}>
                    {hours} {hours === 1 ? 'hour' : 'hours'}
                  </option>
                ))}
              </select>
            }
          />
        </Section>
      ) : null}

      {on('routing') ? <RoutingSection context={context} /> : null}

      <ShortcutsSection context={context} />

      <Section id="data" title="Your data">
        <div class="setting-links">
          {on('backup') ? (
            <button type="button" class="btn" onClick={() => context.go('backup')}>
              Backup and transfer
            </button>
          ) : null}
          {on('arcImport') ? (
            <button type="button" class="btn" onClick={() => context.go('arcImport')}>
              Import from Arc
            </button>
          ) : null}
          {on('otherImports') ? (
            <button type="button" class="btn" onClick={() => context.go('otherImports')}>
              Import bookmarks or Search Spaces
            </button>
          ) : null}
        </div>
        <p class="hint">
          Lifeboat keeps everything in this browser profile. It makes no network requests of its own, collects nothing and needs no account. Private windows are never listed or stored. It asks for no access to the pages you visit unless you switch on a feature that needs it.
        </p>
        <p class="hint">Lifeboat {chrome.runtime.getManifest().version}</p>
      </Section>

      {contributionsFor('settings.sections', doc, caps).map((c) => (
        <div key={c.id}>{c.render({ context })}</div>
      ))}
    </div>
  );
}

// ───────────────────────────── shortcuts ─────────────────────────────

function ShortcutsSection({ context }: { context: PanelContext }) {
  const { caps } = context;
  const [bound, setBound] = useState<Record<string, string>>({});
  const [expanded, setExpanded] = useState(false);
  // Chromium-family browsers keep their shortcut editor at this address; others have no page for it.
  const hasShortcutPage = chrome.runtime.getURL('').startsWith('chrome-extension://');

  useEffect(() => {
    if (!caps.commands) return;
    const load = (): void => {
      void chrome.commands.getAll().then((all) => setBound(Object.fromEntries(all.map((command) => [command.name ?? '', command.shortcut ?? '']))));
    };
    load();
    // The user may come back from the browser's shortcut page with new keys.
    window.addEventListener('focus', load);
    return () => window.removeEventListener('focus', load);
  }, [caps.commands]);

  const registered = COMMANDS.filter((command) => !command.perSpace && (command.requires ?? []).every((capability) => caps[capability]) && isModuleOn(context.doc.settings, command.module));
  const withKeys = registered.filter((command) => bound[manifestName(command)]);
  const shown = expanded ? registered : withKeys;

  return (
    <Section id="shortcuts" title="Keyboard shortcuts">
      {!caps.commands ? <p class="limit">This browser does not let extensions register keyboard shortcuts.</p> : null}
      <ul class="shortcut-list">
        {shown.map((command) => {
          const keys = shortcutParts(bound[manifestName(command)]);
          return (
            <li key={command.id}>
              <span>{command.title}</span>
              <span class="keys">{keys.length > 0 ? keys.map((key, index) => <kbd key={`${key}${index}`}>{key}</kbd>) : <span class="hint">Not set</span>}</span>
            </li>
          );
        })}
      </ul>
      {registered.length > withKeys.length ? (
        <button type="button" class="btn quiet disclosure" aria-expanded={expanded ? 'true' : 'false'} onClick={() => setExpanded(!expanded)}>
          <span class={`twisty${expanded ? ' open' : ''}`} aria-hidden="true">
            <ChevronIcon />
          </span>
          {expanded ? 'Show only shortcuts that are set' : `Show all ${registered.length} commands`}
        </button>
      ) : null}
      <p class="hint">Every command can have a shortcut, and every shortcut can be changed. The browser allows an extension to suggest four; set the others yourself.</p>
      {hasShortcutPage ? (
        <button type="button" class="btn" onClick={() => void context.run(() => chrome.tabs.create({ url: 'chrome://extensions/shortcuts' }))}>
          Change shortcuts in the browser…
        </button>
      ) : (
        <p class="limit">Change them in the browser’s own settings for extensions.</p>
      )}
    </Section>
  );
}

// ───────────────────────────── routing ─────────────────────────────

const SUPPORT_NOTES = {
  needsSourceApp: 'Matches on the app a link came from. Only the Lifeboat app can apply it.',
  browserDestination: 'Sends links to another browser. Only the Lifeboat app can apply it.',
  profileDestination: 'Sends links to a browser profile. Only the Lifeboat app can apply it.',
} as const;

function describeResult(result: RouteResult, rules: Rule[], spaces: Space[]): string {
  if (result.ruleId === null) return 'No rule matches. The tab stays in the Space it opened in. (In the Lifeboat app, the fallback below decides.)';
  const position = rules.findIndex((rule) => rule.id === result.ruleId) + 1;
  if (result.kind === 'space') return `Rule ${position} matches: it opens in ${spaces.find((space) => space.id === result.value)?.name ?? 'a Space'}.`;
  if (result.kind === 'miniWindow') return `Rule ${position} matches: it opens in a mini window.`;
  return `Rule ${position} matches, but its destination is one only the Lifeboat app can reach, so here the tab stays where it opened.`;
}

function RoutingSection({ context }: { context: PanelContext }) {
  const { doc, run, caps } = context;
  const rules = sortedByOrder(doc.rules);
  const spaces = context.model.spaces;
  const [testUrl, setTestUrl] = useState('');
  const [testResult, setTestResult] = useState<string | null>(null);
  const [draft, setDraft] = useState<{ matchType: MatchType; matchValue: string; destination: string }>({ matchType: 'hostIs', matchValue: '', destination: spaces[0]?.id ?? 'miniWindow' });
  const miniAllowed = caps.windows && isModuleOn(doc.settings, 'miniWindow');

  useEffect(() => {
    if (!testUrl.trim()) {
      setTestResult(null);
      return;
    }
    let current = true;
    void request('routing.test', { url: testUrl }).then((result) => {
      if (current) setTestResult(describeResult(result, rules, spaces));
    });
    return () => {
      current = false;
    };
    // Re-tested whenever the address or the rules change.
  }, [testUrl, doc.rules]);

  const destinationOf = (value: string): { destinationKind: 'space' | 'miniWindow'; destinationValue: string | null } => (value === 'miniWindow' ? { destinationKind: 'miniWindow', destinationValue: null } : { destinationKind: 'space', destinationValue: value });
  const destinations = (
    <>
      {spaces.map((space) => (
        <option key={space.id} value={space.id}>
          {space.name}
        </option>
      ))}
      {miniAllowed ? <option value="miniWindow">A mini window</option> : null}
    </>
  );

  return (
    <Section id="routing" title="Link routing">
      <p class="hint">The first rule that matches a newly opened tab decides where it goes. Rules also apply to pages restored from the archive.</p>
      <ol class="rules">
        {rules.map((rule, index) => {
          const support = extensionRuleSupport(rule);
          const broken = ruleHasBrokenPattern(rule);
          const unportable = ruleHasUnportablePattern(rule);
          const missingSpace = rule.destinationKind === 'space' && !spaces.some((space) => space.id === rule.destinationValue);
          return (
            <li key={rule.id} class={`rule${rule.enabled === false ? ' off' : ''}`}>
              <div class="rule-head">
                <span class="rule-number" aria-hidden="true">
                  {index + 1}
                </span>
                <Switch checked={rule.enabled !== false} label={`Rule ${index + 1} on`} onChange={(value) => void run(() => request('rule.update', { id: rule.id, patch: { enabled: value } }))} />
                <span class="spacer" />
                <button type="button" class="icon-btn" aria-label={`Move rule ${index + 1} up`} title="Move up" disabled={index === 0} onClick={() => void run(() => request('rule.reorder', { id: rule.id, index: index - 1 }))}>
                  <span class="twisty up" aria-hidden="true">
                    <ChevronIcon />
                  </span>
                </button>
                <button type="button" class="icon-btn" aria-label={`Move rule ${index + 1} down`} title="Move down" disabled={index === rules.length - 1} onClick={() => void run(() => request('rule.reorder', { id: rule.id, index: index + 1 }))}>
                  <span class="twisty open" aria-hidden="true">
                    <ChevronIcon />
                  </span>
                </button>
                <button type="button" class="icon-btn" aria-label={`Delete rule ${index + 1}`} title="Delete" onClick={() => void run(async () => context.offerUndo(await request('rule.delete', { id: rule.id })))}>
                  <TrashIcon />
                </button>
              </div>
              {support === 'ok' ? (
                <div class="rule-body">
                  <select class="field" aria-label={`Rule ${index + 1}: how to match`} value={rule.matchType} onChange={(event) => void run(() => request('rule.update', { id: rule.id, patch: { matchType: (event.currentTarget as HTMLSelectElement).value as MatchType } }))}>
                    {MATCH_TYPES.map((type) => (
                      <option key={type} value={type}>
                        {MATCH_LABELS[type]}
                      </option>
                    ))}
                  </select>
                  <input
                    class="field"
                    type="text"
                    aria-label={`Rule ${index + 1}: what to match`}
                    defaultValue={rule.matchValue}
                    spellcheck={false}
                    onChange={(event) => {
                      const value = (event.currentTarget as HTMLInputElement).value.trim();
                      if (value) void run(() => request('rule.update', { id: rule.id, patch: { matchValue: value } }));
                    }}
                  />
                  <span class="rule-arrow" aria-hidden="true">
                    opens in
                  </span>
                  <select
                    class="field"
                    aria-label={`Rule ${index + 1}: where it opens`}
                    value={rule.destinationKind === 'miniWindow' ? 'miniWindow' : (rule.destinationValue ?? '')}
                    onChange={(event) => void run(() => request('rule.update', { id: rule.id, patch: destinationOf((event.currentTarget as HTMLSelectElement).value) }))}
                  >
                    {missingSpace ? <option value={rule.destinationValue ?? ''}>A Space that no longer exists</option> : null}
                    {rule.destinationKind === 'miniWindow' && !miniAllowed ? <option value="miniWindow">A mini window</option> : null}
                    {destinations}
                  </select>
                </div>
              ) : (
                <div class="rule-body readonly">
                  <span>
                    {rule.matchValue ? `${MATCH_LABELS[rule.matchType]} “${rule.matchValue}”` : 'Any address'}
                    {rule.sourceApp ? `, from ${rule.sourceApp}` : ''}
                  </span>
                  <span class="limit">{SUPPORT_NOTES[support]}</span>
                </div>
              )}
              {broken ? <span class="limit">This pattern is not a valid regular expression, so the rule never matches.</span> : null}
              {unportable ? <span class="limit">{REGEX_PORTABILITY_WARNING}</span> : null}
              {missingSpace && support === 'ok' ? <span class="limit">Its Space no longer exists, so the rule is skipped.</span> : null}
            </li>
          );
        })}
      </ol>
      {rules.length === 0 ? <p class="hint">No rules yet. Add one below: for example “Host is zoom.us” opens in Work.</p> : null}

      <form
        class="rule new"
        aria-label="New rule"
        onSubmit={(event) => {
          event.preventDefault();
          const value = draft.matchValue.trim();
          if (!value) return;
          void run(async () => {
            await request('rule.create', { matchType: draft.matchType, matchValue: value, ...destinationOf(draft.destination) });
            setDraft({ ...draft, matchValue: '' });
          });
        }}
      >
        <div class="rule-body">
          <select class="field" aria-label="New rule: how to match" value={draft.matchType} onChange={(event) => setDraft({ ...draft, matchType: (event.currentTarget as HTMLSelectElement).value as MatchType })}>
            {MATCH_TYPES.map((type) => (
              <option key={type} value={type}>
                {MATCH_LABELS[type]}
              </option>
            ))}
          </select>
          <input class="field" type="text" aria-label="New rule: what to match" placeholder={draft.matchType === 'regex' ? '^https://.*\\.example\\.com/' : 'example.com'} spellcheck={false} value={draft.matchValue} onInput={(event) => setDraft({ ...draft, matchValue: (event.currentTarget as HTMLInputElement).value })} />
          <span class="rule-arrow" aria-hidden="true">
            opens in
          </span>
          <select class="field" aria-label="New rule: where it opens" value={draft.destination} onChange={(event) => setDraft({ ...draft, destination: (event.currentTarget as HTMLSelectElement).value })}>
            {destinations}
          </select>
        </div>
        <button type="submit" class="btn" disabled={!draft.matchValue.trim()}>
          <PlusIcon /> Add rule
        </button>
      </form>

      <label class="form-row">
        <span class="form-label">Test an address</span>
        <input class="field" type="url" placeholder="Paste an address to see which rule it triggers" value={testUrl} spellcheck={false} onInput={(event) => setTestUrl((event.currentTarget as HTMLInputElement).value)} />
      </label>
      <p class="test-result" role="status">
        {testResult ?? ''}
      </p>

      <SettingRow
        title="Links no rule matches"
        note="Used by the Lifeboat app for links clicked in other apps; it travels in your backup."
        limit="Here in the browser, a tab no rule matches stays in the Space it opened in."
        control={
          <select class="field" aria-label="Links no rule matches" value={doc.routingFallback.kind} onChange={(event) => void run(() => request('routing.setFallback', { kind: (event.currentTarget as HTMLSelectElement).value as 'miniWindow' | 'activeSpace' }))}>
            <option value="miniWindow">Open in a mini window</option>
            <option value="activeSpace">Open in the current Space</option>
          </select>
        }
      />
    </Section>
  );
}
