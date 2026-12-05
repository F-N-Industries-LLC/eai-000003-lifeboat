/**
 * The other ways in (build document X2): a bookmarks file exported by any
 * browser, into a Space the user chooses, and a Spaces file exported by the
 * Search browser. Each starts from a file picker and goes through the same
 * steps as Arc import: the file is read and checked here in the page, a
 * refused file never reaches the service worker, the preview says exactly
 * what will be added before anything changes, and importing again adds
 * nothing.
 */
import { useRef, useState } from 'preact/hooks';
import { request } from '../../bus/bus';
import type { BookmarksParsed, BookmarksPreview } from '../../core/bookmarks-import';
import { BOOKMARKS_PART_MESSAGES, bookmarksPreviewText, bookmarksSkippedLines, parseBookmarksHtml, previewBookmarksInto } from '../../core/bookmarks-import';
import { spacesInOrder } from '../../core/document';
import type { PlanCounts } from '../../core/import-plan';
import { IMPORT_MAX_BYTES, previewText } from '../../core/import-plan';
import type { SearchSpacesParsed } from '../../core/search-spaces-import';
import { parseSearchSpaces, SEARCH_SPACES_PART_MESSAGES, searchSpacesResult, searchSpacesSkippedLines } from '../../core/search-spaces-import';
import { browserId } from '../../platform/browser-id';
import { plural, readFileBytes } from '../shared/files';
import { CheckIcon, UploadIcon } from '../shared/icons';
import type { PanelContext } from './slots';
import { SpaceGlyph } from './Spaces';

/** A hidden file input and the button that opens it. */
function FilePicker({ label, accept, buttonText, onFile }: { label: string; accept: string; buttonText: string; onFile(file: File): void }) {
  const ref = useRef<HTMLInputElement>(null);
  return (
    <>
      <input
        ref={ref}
        class="sr-only"
        type="file"
        accept={accept}
        aria-label={label}
        tabIndex={-1}
        onChange={(event) => {
          const input = event.currentTarget as HTMLInputElement;
          const file = input.files?.[0];
          input.value = '';
          if (file) onFile(file);
        }}
      />
      <button type="button" class="btn primary" onClick={() => ref.current?.click()}>
        <UploadIcon /> {buttonText}
      </button>
    </>
  );
}

function Done({ title, text, skipped, onAgain, context }: { title: string; text: string; skipped: string[]; onAgain(): void; context: PanelContext }) {
  return (
    <div class="card" role="status">
      <h2>
        <span class="ok-mark" aria-hidden="true">
          <CheckIcon />
        </span>
        {title}
      </h2>
      <p>{text}</p>
      {skipped.length > 0 ? (
        <>
          <h3>Not imported</h3>
          <ul class="plain-list">
            {skipped.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
        </>
      ) : null}
      <div class="dialog-actions">
        <button type="button" class="btn" onClick={onAgain}>
          Import another file
        </button>
        <span class="spacer" />
        <button type="button" class="btn primary" onClick={() => context.go('sidebar')}>
          Show my sidebar
        </button>
      </div>
    </div>
  );
}

// ───────────────────────────── a bookmarks file ─────────────────────────────

type BookmarksStage = { step: 'pick'; error?: string } | { step: 'preview'; fileName: string; parsed: BookmarksParsed } | { step: 'done'; outcome: BookmarksPreview; spaceName: string };

function BookmarksImport({ context }: { context: PanelContext }) {
  const { doc, model, run } = context;
  const [stage, setStage] = useState<BookmarksStage>({ step: 'pick' });
  const spaces = spacesInOrder(doc);
  const [spaceId, setSpaceId] = useState<string | null>(null);
  const target = spaces.find((space) => space.id === spaceId) ?? model.space ?? spaces[0];
  const [busy, setBusy] = useState(false);

  const read = async (file: File): Promise<void> => {
    if (file.size > IMPORT_MAX_BYTES) {
      setStage({ step: 'pick', error: BOOKMARKS_PART_MESSAGES.size });
      return;
    }
    const outcome = parseBookmarksHtml(await readFileBytes(file));
    setStage(outcome.ok ? { step: 'preview', fileName: file.name, parsed: outcome.parsed } : { step: 'pick', error: outcome.message });
  };

  if (stage.step === 'done') {
    const added = stage.outcome.added;
    const nothing = added.folders + added.pinnedTabs === 0;
    return (
      <Done
        context={context}
        title={nothing ? 'Already up to date' : 'Import finished'}
        text={nothing ? `Everything in this file was already pinned in ${stage.spaceName}, so nothing was added.` : `Added ${bookmarksPreviewText(added)} to ${stage.spaceName}. They appear closed until you click them.`}
        skipped={bookmarksSkippedLines(stage.outcome.skipped)}
        onAgain={() => setStage({ step: 'pick' })}
      />
    );
  }

  if (stage.step === 'pick') {
    return (
      <section class="card" aria-labelledby="bookmarks-title" id="import-bookmarks">
        <h2 id="bookmarks-title">A bookmarks file</h2>
        <p>Every browser can save its bookmarks as one HTML file: look for Export bookmarks in its bookmark manager. Lifeboat brings the file’s folders and links into one Space, as folders and pinned tabs, in the same order. Nothing is opened.</p>
        {stage.error ? (
          <p class="callout error" role="alert">
            {stage.error}
          </p>
        ) : null}
        <FilePicker label="Bookmarks file" accept=".html,.htm,text/html" buttonText="Choose a bookmarks file…" onFile={(file) => void read(file)} />
      </section>
    );
  }

  if (!target) return <p class="hint">Make a Space first: the bookmarks go into one.</p>;
  const preview = previewBookmarksInto(doc, stage.parsed, target.id, { now: Date.now(), homeBrowser: browserId() });
  const added = preview?.added ?? { folders: 0, pinnedTabs: 0 };
  const skipped = preview ? bookmarksSkippedLines(preview.skipped) : [];
  return (
    <section class="card" aria-labelledby="bookmarks-ready">
      <h2 id="bookmarks-ready">Ready to import</h2>
      <p class="file-name">{stage.fileName}</p>
      <label class="form-row">
        <span class="form-label">Into the Space</span>
        <select class="field" value={target.id} onChange={(event) => setSpaceId((event.currentTarget as HTMLSelectElement).value)}>
          {spaces.map((space) => (
            <option key={space.id} value={space.id}>
              {space.name}
            </option>
          ))}
        </select>
      </label>
      <p class="preview-line" role="status">
        <strong>{added.folders + added.pinnedTabs === 0 ? 'Nothing new: all of it is already pinned there' : bookmarksPreviewText(added)}</strong>
      </p>
      {skipped.length > 0 ? <p class="hint">Not imported: {skipped.join(', ')}.</p> : null}
      <p class="hint">Folders deeper than three levels give their links to the third. Importing the same file again adds nothing.</p>
      <div class="dialog-actions">
        <button type="button" class="btn" onClick={() => setStage({ step: 'pick' })}>
          Choose another file
        </button>
        <span class="spacer" />
        <button
          type="button"
          class="btn primary"
          disabled={busy || added.folders + added.pinnedTabs === 0}
          onClick={() => {
            setBusy(true);
            void run(async () => {
              const outcome = await request('bookmarks.apply', { parsed: stage.parsed, spaceId: target.id });
              setStage({ step: 'done', outcome, spaceName: target.name });
            }).finally(() => setBusy(false));
          }}
        >
          Import into {target.name}
        </button>
      </div>
    </section>
  );
}

// ───────────────────────────── a Search spaces file ─────────────────────────────

type SearchStage = { step: 'pick'; error?: string } | { step: 'preview'; fileName: string; parsed: SearchSpacesParsed; ticked: Set<string> } | { step: 'done'; added: PlanCounts; skipped: string[] };

function SearchSpacesImport({ context }: { context: PanelContext }) {
  const { run } = context;
  const [stage, setStage] = useState<SearchStage>({ step: 'pick' });
  const [busy, setBusy] = useState(false);

  const read = async (file: File): Promise<void> => {
    if (file.size > IMPORT_MAX_BYTES) {
      setStage({ step: 'pick', error: SEARCH_SPACES_PART_MESSAGES.size });
      return;
    }
    const outcome = parseSearchSpaces(await readFileBytes(file));
    if (!outcome.ok) {
      setStage({ step: 'pick', error: outcome.message });
      return;
    }
    setStage({ step: 'preview', fileName: file.name, parsed: outcome.parsed, ticked: new Set(outcome.parsed.spaces.map((space) => space.info.name)) });
  };

  if (stage.step === 'done') {
    const nothing = stage.added.spaces + stage.added.folders + stage.added.pinnedTabs + stage.added.favorites === 0;
    return (
      <Done
        context={context}
        title={nothing ? 'Already up to date' : 'Import finished'}
        text={nothing ? 'Everything in this file was already in Lifeboat, so nothing was added.' : `Added ${previewText(stage.added, stage.added.spaces > 0)}. They appear closed until you click them.`}
        skipped={stage.skipped}
        onAgain={() => setStage({ step: 'pick' })}
      />
    );
  }

  if (stage.step === 'pick') {
    return (
      <section class="card" aria-labelledby="search-title" id="import-search-spaces">
        <h2 id="search-title">A Spaces file from Search</h2>
        <p>The Search browser saves its Spaces with File › Export Spaces…. Lifeboat brings in each Space with its pins and folders; the pins every Space shows become favorites. Open tabs are not brought in.</p>
        {stage.error ? (
          <p class="callout error" role="alert">
            {stage.error}
          </p>
        ) : null}
        <FilePicker label="Search spaces file" accept=".json,application/json" buttonText="Choose a Spaces file…" onFile={(file) => void read(file)} />
      </section>
    );
  }

  const all = searchSpacesResult(stage.parsed, null);
  const chosen = searchSpacesResult(stage.parsed, stage.ticked);
  const manyProfiles = new Set(all.spaces.map((space) => space.searchProfile)).size > 1;
  const toggle = (name: string): void => {
    const ticked = new Set(stage.ticked);
    if (ticked.has(name)) ticked.delete(name);
    else ticked.add(name);
    setStage({ ...stage, ticked });
  };
  const skipped = searchSpacesSkippedLines(chosen.skipped);
  return (
    <section class="card" aria-labelledby="search-ready">
      <h2 id="search-ready">Ready to import</h2>
      <p class="file-name">{stage.fileName}</p>
      <p class="preview-line" role="status">
        <strong>{previewText(chosen.counts)}</strong>
      </p>
      <fieldset class="tick-list">
        <legend>Spaces to import</legend>
        {all.spaces.map((space) => {
          const pins = all.items.filter((item) => item.space === space.name && item.kind === 'pin').length;
          return (
            <label key={space.name} class="tick">
              <input type="checkbox" checked={stage.ticked.has(space.name)} onChange={() => toggle(space.name)} />
              <SpaceGlyph space={{ name: space.name, color: space.color, icon: space.icon }} />
              <span class="tick-name">{space.name}</span>
              <span class="hint">
                {plural(pins, 'pinned tab')}
                {manyProfiles ? ` · ${space.searchProfile}` : ''}
              </span>
            </label>
          );
        })}
      </fieldset>
      <p class="hint">
        Importing again later is safe: what you already have is not duplicated.
        {skipped.length > 0 ? ` Not imported: ${skipped.join(', ')}.` : ''}
      </p>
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
              const { added } = await request('searchSpaces.apply', { result: chosen });
              setStage({ step: 'done', added, skipped });
            }).finally(() => setBusy(false));
          }}
        >
          Import
        </button>
      </div>
    </section>
  );
}

export function OtherImportsView({ context }: { context: PanelContext }) {
  return (
    <div class="view padded">
      <BookmarksImport context={context} />
      <SearchSpacesImport context={context} />
    </div>
  );
}
