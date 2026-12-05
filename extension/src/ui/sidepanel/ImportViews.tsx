/**
 * Arc import (F2) and the backup file (F9). Both start from a file picker
 * (E1 requirement 4). The file is read and checked here in the page; a file
 * that is refused never reaches the service worker, so nothing is changed.
 */
import { useEffect, useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import type { ImportPreview, KindDelta } from '../../core/backup';
import type { ArcImportResult, ArcParsed } from '../../core/arc-import';
import { ARC_PART_MESSAGES, arcImportResult, arcPreviewText, arcSkippedLines, parseArcSidebar } from '../../core/arc-import';
import { IMPORT_MAX_BYTES, previewText } from '../../core/import-plan';
import { userMessage } from '../../core/errors';
import { KEYS } from '../../storage/keys';
import { countBoostFolders, plural, readFileBytes, saveTextFile } from '../shared/files';
import { CheckIcon, DownloadIcon, UploadIcon } from '../shared/icons';
import type { PanelContext } from './slots';
import { SpaceGlyph } from './Spaces';

// ───────────────────────────── Arc ─────────────────────────────

type ArcStage =
  | { step: 'pick'; error?: string }
  | { step: 'preview'; fileName: string; bytes: Uint8Array; parsed: ArcParsed; ticked: Set<string>; boosts: number }
  | { step: 'done'; added: ArcImportResult['counts']; result: ArcImportResult };

export function ArcImportView({ context }: { context: PanelContext }) {
  const { run } = context;
  const [stage, setStage] = useState<ArcStage>({ step: 'pick' });
  const fileRef = useRef<HTMLInputElement>(null);
  const boostsRef = useRef<HTMLInputElement>(null);
  const [busy, setBusy] = useState(false);

  const read = async (file: File | undefined, boosts = 0): Promise<void> => {
    if (!file) return;
    // Refused by its size before a byte of it is read (X1 item 7).
    if (file.size > IMPORT_MAX_BYTES) {
      setStage({ step: 'pick', error: ARC_PART_MESSAGES.size });
      return;
    }
    const bytes = await readFileBytes(file);
    const outcome = parseArcSidebar(bytes, boosts);
    if (!outcome.ok) {
      setStage({ step: 'pick', error: outcome.message });
      return;
    }
    const all = arcImportResult(outcome.parsed, null);
    setStage({ step: 'preview', fileName: file.name, bytes, parsed: outcome.parsed, ticked: new Set(all.spaces.map((space) => space.name)), boosts });
  };

  if (stage.step === 'pick') {
    return (
      <div class="view padded">
        <div class="card">
          <h2>Bring your Arc sidebar over</h2>
          <p>Lifeboat reads Arc’s sidebar file and brings in your Spaces, pinned tabs, folders and favorites. Nothing is opened, and Arc’s file is not changed.</p>
          <ol class="steps">
            <li>
              Find <code>StorableSidebar.json</code>:
              <ul>
                <li>
                  Mac: <code>~/Library/Application Support/Arc/</code>
                </li>
                <li>
                  Windows: <code>%LOCALAPPDATA%\Packages\TheBrowserCompany.Arc…\LocalCache\Local\Arc\</code>
                </li>
              </ul>
            </li>
            <li>Choose it below. You will see what will be imported before anything changes.</li>
          </ol>
          <p class="hint" id="arc-quit-note">
            Quit Arc first if you can: Arc rewrites this file while it runs. You can also import anyway, while Arc is open; the copy you choose may then be a few seconds behind what Arc shows. Lifeboat only reads the file and never changes it.
          </p>
          {stage.error ? (
            <p class="callout error" role="alert">
              {stage.error}
            </p>
          ) : null}
          <input
            ref={fileRef}
            class="sr-only"
            type="file"
            accept=".json,application/json"
            aria-label="Arc sidebar file"
            tabIndex={-1}
            onChange={(event) => {
              const input = event.currentTarget as HTMLInputElement;
              void read(input.files?.[0]).finally(() => {
                input.value = '';
              });
            }}
          />
          <button type="button" class="btn primary" onClick={() => fileRef.current?.click()}>
            <UploadIcon /> Choose the Arc file…
          </button>
        </div>
      </div>
    );
  }

  if (stage.step === 'done') {
    const skipped = arcSkippedLines(stage.result.skipped);
    const nothing = stage.added.spaces + stage.added.folders + stage.added.pinnedTabs + stage.added.favorites === 0;
    return (
      <div class="view padded">
        <div class="card" role="status">
          <h2>
            <span class="ok-mark" aria-hidden="true">
              <CheckIcon />
            </span>
            {nothing ? 'Already up to date' : 'Import finished'}
          </h2>
          <p>{nothing ? 'Everything in this file was already in Lifeboat, so nothing was added.' : `Added ${previewText(stage.added, stage.added.spaces > 0)}. They appear closed until you click them.`}</p>
          {skipped.length > 0 ? (
            <>
              <h3>Not imported</h3>
              <ul class="plain-list">
                {skipped.map((line) => (
                  <li key={line}>{line}</li>
                ))}
              </ul>
              <p class="hint">Lifeboat has no equivalent for these, or they have no web address to open.</p>
            </>
          ) : null}
          <div class="dialog-actions">
            <span class="spacer" />
            <button type="button" class="btn primary" onClick={() => context.go('sidebar')}>
              Show my sidebar
            </button>
          </div>
        </div>
      </div>
    );
  }

  const all = arcImportResult(stage.parsed, null);
  const chosen = arcImportResult(stage.parsed, stage.ticked);
  const manyProfiles = new Set(all.spaces.map((space) => space.arcProfile)).size > 1;
  const toggle = (name: string): void => {
    const ticked = new Set(stage.ticked);
    if (ticked.has(name)) ticked.delete(name);
    else ticked.add(name);
    setStage({ ...stage, ticked });
  };
  return (
    <div class="view padded">
      <div class="card">
        <h2>Ready to import</h2>
        <p class="preview-line" role="status">
          <strong>{arcPreviewText(chosen.counts)}</strong>
        </p>
        <fieldset class="tick-list">
          <legend>Spaces to import</legend>
          {all.spaces.map((space) => {
            const pins = all.items.filter((item) => item.space === space.name && item.kind === 'pin').length;
            // The Arc profile is shown only when the file has more than one, where it tells Spaces apart.
            const profile = manyProfiles ? ` · Arc profile ${space.arcProfile}` : '';
            return (
              <label key={space.name} class="tick">
                <input type="checkbox" checked={stage.ticked.has(space.name)} onChange={() => toggle(space.name)} />
                <SpaceGlyph space={{ name: space.name, color: space.color, icon: space.icon }} />
                <span class="tick-name">{space.name}</span>
                <span class="hint">
                  {space.note === 'noPinnedSection' ? 'Comes in empty: the file does not say where its pinned tabs are' : plural(pins, 'pinned tab')}
                  {profile}
                </span>
              </label>
            );
          })}
        </fieldset>
        {all.counts.favorites > 0 ? <p class="hint">Favorites are shared by every Space and are always imported. Beyond 12, the rest become pinned tabs in the first Space of their Arc profile.</p> : null}
        <p class="hint">
          Importing again later is safe: items you already have are not duplicated.
          {arcSkippedLines(chosen.skipped).length > 0 ? ` Not imported: ${arcSkippedLines(chosen.skipped).join(', ')}.` : ''}
        </p>
        <details class="more">
          <summary>Also count your Arc Boosts</summary>
          <p class="hint">Boosts are not imported. To have them counted in the summary, choose Arc’s Boosts folder (beside the sidebar file).</p>
          <input
            ref={boostsRef}
            class="sr-only"
            type="file"
            aria-label="Arc Boosts folder"
            tabIndex={-1}
            {...{ webkitdirectory: true }}
            onChange={(event) => {
              const input = event.currentTarget as HTMLInputElement;
              const boosts = countBoostFolders([...(input.files ?? [])].map((file) => file.webkitRelativePath));
              const outcome = parseArcSidebar(stage.bytes, boosts);
              if (outcome.ok) setStage({ ...stage, parsed: outcome.parsed, boosts });
              input.value = '';
            }}
          />
          <button type="button" class="btn" onClick={() => boostsRef.current?.click()}>
            Choose the Boosts folder…
          </button>
          {stage.boosts > 0 ? <span class="hint"> {plural(stage.boosts, 'Boost')} found.</span> : null}
        </details>
        <div class="dialog-actions">
          <button type="button" class="btn" onClick={() => setStage({ step: 'pick' })}>
            Choose another file
          </button>
          <span class="spacer" />
          <button
            type="button"
            class="btn primary"
            disabled={busy || chosen.counts.spaces + chosen.counts.favorites === 0}
            onClick={() => {
              setBusy(true);
              void run(async () => {
                const { added } = await request('arc.apply', { result: chosen });
                setStage({ step: 'done', added, result: chosen });
              }).finally(() => setBusy(false));
            }}
          >
            Import
          </button>
        </div>
      </div>
    </div>
  );
}

// ───────────────────────────── backup ─────────────────────────────

interface AutomaticBackupInfo {
  date: string;
  fileName: string;
}

type BackupStage = { step: 'idle'; error?: string; done?: string } | { step: 'preview'; fileName: string; text: string; mode: 'merge' | 'replace'; preview: ImportPreview | null; error?: string };

const KINDS: [keyof ImportPreview & ('spaces' | 'favorites' | 'pins' | 'folders' | 'splitPairs' | 'rules' | 'boosts'), string][] = [
  ['spaces', 'Spaces'],
  ['favorites', 'Favorites'],
  ['pins', 'Pinned tabs'],
  ['folders', 'Folders'],
  ['splitPairs', 'Split pairs'],
  ['rules', 'Routing rules'],
  ['boosts', 'Boosts'],
];

function changes(delta: KindDelta): string {
  const parts: string[] = [];
  if (delta.added) parts.push(`${delta.added} added`);
  if (delta.changed) parts.push(`${delta.changed} updated`);
  if (delta.removed) parts.push(`${delta.removed} removed`);
  return parts.length > 0 ? parts.join(', ') : 'no change';
}

export function BackupView({ context, action }: { context: PanelContext; action?: string }) {
  const { run } = context;
  const [includeArchive, setIncludeArchive] = useState(false);
  const [stage, setStage] = useState<BackupStage>({ step: 'idle' });
  const [automatic, setAutomatic] = useState<AutomaticBackupInfo[]>([]);
  const fileRef = useRef<HTMLInputElement>(null);
  const importRef = useRef<HTMLElement>(null);

  useEffect(() => {
    void chrome.storage.local.get(KEYS.backups).then((stored) => {
      const list = (stored[KEYS.backups] as AutomaticBackupInfo[] | undefined) ?? [];
      setAutomatic(list.map(({ date, fileName }) => ({ date, fileName })).reverse());
    });
  }, []);
  useEffect(() => {
    if (action === 'import') importRef.current?.scrollIntoView?.({ block: 'start' });
  }, [action]);

  const preview = async (fileName: string, text: string, mode: 'merge' | 'replace'): Promise<void> => {
    try {
      const result = await request('backup.preview', { text, mode });
      setStage({ step: 'preview', fileName, text, mode, preview: result });
    } catch (error) {
      // A refused file changes nothing; say why in the reader's words.
      setStage({ step: 'idle', error: userMessage(error) });
    }
  };

  const exportNow = (): Promise<void> =>
    run(async () => {
      const { fileName, text } = await request('backup.export', { includeArchive });
      saveTextFile(fileName, text);
      context.notify(`Saved ${fileName}`);
    });

  return (
    <div class="view padded">
      <section class="card" aria-labelledby="export-title">
        <h2 id="export-title">Export</h2>
        <p>One file with your Spaces, favorites, pinned tabs, folders, routing rules and settings. It opens in the Lifeboat app and in this extension on any browser.</p>
        <label class="check">
          <input type="checkbox" checked={includeArchive} onChange={(event) => setIncludeArchive((event.currentTarget as HTMLInputElement).checked)} />
          <span>Include the archive</span>
        </label>
        <button type="button" class="btn primary" onClick={() => void exportNow()}>
          <DownloadIcon /> Export a backup…
        </button>
      </section>

      <section class="card" aria-labelledby="import-title" ref={importRef}>
        <h2 id="import-title">Import</h2>
        {stage.step === 'idle' ? (
          <>
            <p>Choose a Lifeboat backup file. You will see exactly what it would change before anything is changed.</p>
            {stage.error ? (
              <p class="callout error" role="alert">
                {stage.error} Nothing was changed.
              </p>
            ) : null}
            {stage.done ? (
              <p class="callout ok" role="status">
                {stage.done}
              </p>
            ) : null}
            <input
              ref={fileRef}
              class="sr-only"
              type="file"
              accept=".json,application/json"
              aria-label="Lifeboat backup file"
              tabIndex={-1}
              onChange={(event) => {
                const input = event.currentTarget as HTMLInputElement;
                const file = input.files?.[0];
                input.value = '';
                if (file) void file.text().then((text) => preview(file.name, text, 'merge'));
              }}
            />
            <button type="button" class="btn" onClick={() => fileRef.current?.click()}>
              <UploadIcon /> Choose a backup file…
            </button>
          </>
        ) : (
          <>
            <p class="file-name">{stage.fileName}</p>
            <div class="segmented" role="radiogroup" aria-label="How to import">
              {(['merge', 'replace'] as const).map((mode) => (
                <button key={mode} type="button" role="radio" aria-checked={stage.mode === mode ? 'true' : 'false'} class={stage.mode === mode ? 'on' : ''} onClick={() => void preview(stage.fileName, stage.text, mode)}>
                  {mode === 'merge' ? 'Merge' : 'Replace'}
                </button>
              ))}
            </div>
            <p class="hint">
              {stage.mode === 'merge'
                ? 'Merge adds what the file has to what is here. Something on both sides appears once, and the newer copy wins. Nothing here is deleted unless it was deleted on the other device more recently.'
                : 'Replace makes this browser match the file: Spaces, items, rules and settings here are replaced. Your archive is kept.'}
            </p>
            {stage.preview ? (
              <>
                <table class="preview-table">
                  <caption class="sr-only">What this import would do</caption>
                  <thead>
                    <tr>
                      <th scope="col">After import</th>
                      <th scope="col">Total</th>
                      <th scope="col">Change</th>
                    </tr>
                  </thead>
                  <tbody>
                    {KINDS.filter(([kind]) => (stage.preview as ImportPreview)[kind].total > 0 || (stage.preview as ImportPreview)[kind].removed > 0).map(([kind, label]) => (
                      <tr key={kind}>
                        <th scope="row">{label}</th>
                        <td>{(stage.preview as ImportPreview)[kind].total}</td>
                        <td>{changes((stage.preview as ImportPreview)[kind])}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                {stage.preview.archiveEntries > 0 ? <p class="hint">{plural(stage.preview.archiveEntries, 'archived page')} from the file will be added to your archive.</p> : null}
                {stage.preview.removedSpaces.length > 0 ? (
                  <p class="callout warn">
                    {stage.preview.removedSpaces.length === 1 ? 'The Space' : 'The Spaces'} {stage.preview.removedSpaces.map((name) => `“${name}”`).join(', ')} will be removed.
                    {stage.mode === 'merge' ? ' Open tabs there are archived first.' : ' Open tabs there stay open and join the first Space in the file.'}
                  </p>
                ) : null}
                {stage.preview.javascriptTurnedOff.length > 0 ? <p class="hint">Custom JavaScript for {stage.preview.javascriptTurnedOff.join(', ')} arrives switched off. Turn it on yourself after reading it.</p> : null}
              </>
            ) : null}
            <div class="dialog-actions">
              <button type="button" class="btn" onClick={() => setStage({ step: 'idle' })}>
                Cancel
              </button>
              <span class="spacer" />
              <button
                type="button"
                class={`btn ${stage.mode === 'replace' ? 'danger' : 'primary'}`}
                onClick={() =>
                  void (async () => {
                    try {
                      await request('backup.apply', { text: stage.text, mode: stage.mode });
                      setStage({ step: 'idle', done: stage.mode === 'merge' ? 'Merged. Your sidebar now shows the result.' : 'Replaced. Your sidebar now shows what the file holds.' });
                    } catch (error) {
                      setStage({ step: 'idle', error: userMessage(error) });
                    }
                  })()
                }
              >
                {stage.mode === 'merge' ? 'Merge' : 'Replace everything'}
              </button>
            </div>
          </>
        )}
      </section>

      <section class="card" aria-labelledby="auto-title">
        <h2 id="auto-title">Automatic backups</h2>
        <p>Lifeboat keeps one copy a day for the last 7 days, inside this browser profile. Use one to go back after a mistake. They do not protect you if the profile itself is lost; an exported file does.</p>
        {automatic.length === 0 ? (
          <p class="hint">No automatic backup yet. The first is taken within a minute of you pinning something.</p>
        ) : (
          <ul class="backup-list">
            {automatic.map((backup) => (
              <li key={backup.date}>
                <span>{new Date(`${backup.date}T12:00:00`).toLocaleDateString(undefined, { weekday: 'short', day: 'numeric', month: 'long' })}</span>
                <span class="spacer" />
                <button type="button" class="btn quiet" onClick={() => void run(async () => { const file = await request('backup.automatic', { date: backup.date }); saveTextFile(file.fileName, file.text); })}>
                  Save
                </button>
                <button type="button" class="btn quiet" onClick={() => void run(async () => { const file = await request('backup.automatic', { date: backup.date }); await preview(file.fileName, file.text, 'replace'); importRef.current?.scrollIntoView?.({ block: 'start' }); })}>
                  Restore…
                </button>
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}
