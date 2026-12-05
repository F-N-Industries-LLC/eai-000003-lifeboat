import Ajv2020 from 'ajv/dist/2020';
import addFormats from 'ajv-formats';
import { describe, expect, it } from 'vitest';
import type { BackupCounts } from '../../src/core/backup';
import {
  applyMerge,
  applyReplace,
  backupFileName,
  backupSchema,
  exportBackup,
  NEWER_VERSION_MESSAGE,
  previewImport,
  readBackup,
  serializeBackup,
  validateBackup,
} from '../../src/core/backup';
import { pinnedTree, spacesInOrder } from '../../src/core/document';
import { assertSupported } from '../../src/core/json-schema';
import type { BackupFile, Item, LifeboatDocument } from '../../src/core/model';
import { emptyDocument } from '../../src/core/model';
import { clone, sortedByOrder } from '../../src/core/util';
import { BACKUP_DIR, backupFiles, readBytes, readJson } from '../helpers/fixtures';

const NOW = Date.parse('2026-12-04T10:00:00Z');

interface Verdict {
  file: string;
  schemaValid: boolean | null;
  result: 'ok' | 'refused';
  reason: string | null;
  counts: BackupCounts | null;
  javascriptTurnedOff: string[] | null;
}

const expectedResults = readJson<{ newerVersionMessage: string; files: Verdict[] }>(`${BACKUP_DIR}expected-results.json`);

function load(name: string): BackupFile {
  const outcome = readBackup(readBytes(`${BACKUP_DIR}${name}`));
  if (!outcome.ok) throw new Error(`${name} should be readable: ${outcome.reason}`);
  return outcome.file;
}

function deviceFrom(name: string): LifeboatDocument {
  return applyReplace(emptyDocument(), load(name), NOW).doc;
}

describe('backup schema reader', () => {
  it('implements every keyword the shared schema uses', () => {
    expect(() => assertSupported(backupSchema)).not.toThrow();
  });

  it('agrees with a full JSON Schema implementation on every fixture', () => {
    const ajv = new Ajv2020({ allErrors: true, strict: false });
    addFormats(ajv);
    const validate = ajv.compile(backupSchema);
    for (const name of backupFiles()) {
      let value: unknown;
      try {
        value = JSON.parse(new TextDecoder().decode(readBytes(`${BACKUP_DIR}${name}`)));
      } catch {
        continue;
      }
      expect(validateBackup(value).length === 0, name).toBe(validate(value));
    }
  });

  it('agrees with the fixtures on which files are schema-valid', () => {
    for (const verdict of expectedResults.files) {
      if (verdict.schemaValid === null) continue;
      const value: unknown = readJson(`${BACKUP_DIR}${verdict.file}`);
      expect(validateBackup(value).length === 0, verdict.file).toBe(verdict.schemaValid);
    }
  });

  it('rejects each kind of mistake the schema describes', () => {
    const good = readJson<BackupFile>(`${BACKUP_DIR}valid-v1.lifeboat.json`);
    const broken = (change: (file: BackupFile) => void): number => {
      const copy = clone(good);
      change(copy);
      return validateBackup(copy).length;
    };
    expect(broken(() => undefined)).toBe(0);
    expect(broken((f) => ((f.spaces[0] as { id: string }).id = 'NOT-A-UUID'))).toBeGreaterThan(0);
    expect(broken((f) => ((f.spaces[0] as { color: string }).color = 'blue'))).toBeGreaterThan(0);
    expect(broken((f) => ((f.spaces[0] as { name: string }).name = ''))).toBeGreaterThan(0);
    expect(broken((f) => ((f.spaces[0] as { archivePeriod: string }).archivePeriod = '1h'))).toBeGreaterThan(0);
    expect(broken((f) => ((f.items[0] as { kind: string }).kind = 'note'))).toBeGreaterThan(0);
    expect(broken((f) => ((f.items[0] as { order: unknown }).order = '1'))).toBeGreaterThan(0);
    expect(broken((f) => ((f as { exportedAt: string }).exportedAt = 'yesterday'))).toBeGreaterThan(0);
    expect(broken((f) => delete (f as Partial<BackupFile>).settings)).toBeGreaterThan(0);
    expect(broken((f) => ((f.routingFallback as { kind: string }).kind = 'nowhere'))).toBeGreaterThan(0);
    expect(broken((f) => ((f.items[0] as { spaceId: unknown }).spaceId = 7))).toBeGreaterThan(0);
  });
});

describe('backup files: every shared fixture (F9)', () => {
  it('lists every .lifeboat.json file exactly once', () => {
    expect(expectedResults.files.map((f) => f.file).sort()).toEqual(backupFiles());
    expect(backupFiles()).toHaveLength(11);
  });

  for (const verdict of expectedResults.files) {
    it(`${verdict.file}: ${verdict.result}${verdict.reason ? ` (${verdict.reason})` : ''}`, () => {
      const outcome = readBackup(readBytes(`${BACKUP_DIR}${verdict.file}`));
      if (verdict.result === 'refused') {
        expect(outcome.ok).toBe(false);
        if (outcome.ok) return;
        expect(outcome.reason).toBe(verdict.reason);
        if (verdict.reason === 'newerVersion') expect(outcome.message).toBe(expectedResults.newerVersionMessage);
        else expect(outcome.message).toMatch(/Nothing was changed/);
        return;
      }
      expect(outcome.ok).toBe(true);
      if (!outcome.ok) return;
      expect(outcome.counts).toEqual(verdict.counts);
      expect(outcome.javascriptTurnedOff).toEqual(verdict.javascriptTurnedOff);

      // Replace: the file's records become the device's, and every Boost's JavaScript is off.
      const { doc, archive } = applyReplace(emptyDocument(), outcome.file, NOW);
      expect(doc.spaces).toEqual(outcome.file.spaces);
      expect(doc.items).toEqual(outcome.file.items);
      expect(doc.rules).toEqual(outcome.file.rules);
      expect(doc.settings).toEqual(outcome.file.settings);
      expect(doc.routingFallback).toEqual(outcome.file.routingFallback);
      expect(doc.boosts.map((b) => b.site)).toEqual((outcome.file.boosts ?? []).map((b) => b.site));
      expect(doc.boosts.every((b) => b.javascriptEnabled !== true)).toBe(true);
      for (const site of verdict.javascriptTurnedOff ?? []) {
        const boost = doc.boosts.find((b) => b.site === site);
        const original = outcome.file.boosts?.find((b) => b.site === site);
        expect(boost?.javascriptEnabled).toBe(false);
        expect(boost?.javascript).toBe(original?.javascript);
      }
      expect(archive).toHaveLength(verdict.counts?.archive ?? 0);

      // And writing it back gives a file that is valid and loses nothing.
      const written = exportBackup(doc, { now: NOW, appVersion: '1.0.0', archive: archive.length ? archive : null });
      expect(validateBackup(written)).toEqual([]);
      const reread = readBackup(serializeBackup(written));
      expect(reread.ok).toBe(true);
      if (reread.ok) {
        expect(reread.file.spaces).toEqual(outcome.file.spaces);
        expect(reread.file.items).toEqual(outcome.file.items);
        expect(reread.file.rules).toEqual(outcome.file.rules);
        expect(reread.counts).toEqual({ ...verdict.counts, tombstones: reread.counts.tombstones });
      }
    });
  }

  it('says exactly the agreed words for a newer file', () => {
    expect(NEWER_VERSION_MESSAGE).toBe(expectedResults.newerVersionMessage);
  });

  it('a refused file changes nothing: there is no document to apply', () => {
    for (const verdict of expectedResults.files.filter((f) => f.result === 'refused')) {
      const outcome = readBackup(readBytes(`${BACKUP_DIR}${verdict.file}`));
      expect(outcome.ok).toBe(false);
      expect('file' in outcome).toBe(false);
    }
  });

  it('keeps unknown properties on a round trip', () => {
    const original = readJson<Record<string, unknown>>(`${BACKUP_DIR}valid-v1-unknown-properties.lifeboat.json`);
    const { doc } = applyReplace(emptyDocument(), load('valid-v1-unknown-properties.lifeboat.json'), NOW);
    const written = JSON.parse(serializeBackup(exportBackup(doc, { now: NOW, appVersion: '1.0.0' }))) as Record<string, unknown>;
    const known = new Set(['exportedAt', 'app', 'tombstones', 'boosts']);
    for (const [key, value] of Object.entries(original)) {
      if (known.has(key)) continue;
      expect(written[key], key).toEqual(value);
    }
    // Tombstones and Boosts keep their unknown properties too.
    expect(written.tombstones).toEqual(original.tombstones);
    const boosts = (original.boosts as Record<string, unknown>[]).map((b) => (b.javascriptEnabled === true ? { ...b, javascriptEnabled: false } : b));
    expect(written.boosts).toEqual(boosts);
    expect((written.spaces as { homeBrowser: string }[]).some((s) => s.homeBrowser === 'orion')).toBe(true);
  });

  it('writes the archive only when asked', () => {
    const { doc, archive } = applyReplace(emptyDocument(), load('valid-v1-with-archive.lifeboat.json'), NOW);
    expect('archive' in exportBackup(doc, { now: NOW, appVersion: '1.0.0' })).toBe(false);
    expect(exportBackup(doc, { now: NOW, appVersion: '1.0.0', archive }).archive).toHaveLength(6);
  });

  it('names the file Lifeboat-YYYY-MM-DD.lifeboat.json', () => {
    expect(backupFileName(Date.parse('2026-12-04T10:00:00Z'))).toBe('Lifeboat-2026-12-04.lifeboat.json');
  });

  it('F9 scenario 1: export, then import with Replace elsewhere, shows the same Spaces, items and rules', () => {
    const first = deviceFrom('valid-v1.lifeboat.json');
    expect(first.spaces).toHaveLength(4);
    const file = readBackup(serializeBackup(exportBackup(first, { now: NOW, appVersion: '1.0.0' })));
    if (!file.ok) throw new Error('our own export must be readable');
    const second = applyReplace(deviceFrom('merge-device.lifeboat.json'), file.file, NOW).doc;
    expect(second.spaces).toEqual(first.spaces);
    expect(second.items).toEqual(first.items);
    expect(second.rules).toEqual(first.rules);
  });

  it('Replace remembers what it removed, so a later sync does not bring it back', () => {
    const device = deviceFrom('merge-device.lifeboat.json');
    const outcome = applyReplace(device, load('valid-v1.lifeboat.json'), NOW);
    expect(outcome.deletedSpaceIds.sort()).toEqual(device.spaces.map((s) => s.id).sort());
    const tombstoned = new Set(outcome.doc.tombstones.map((t) => t.id));
    for (const record of [...device.spaces, ...device.items, ...device.rules]) expect(tombstoned.has(record.id)).toBe(true);
  });
});

describe('Merge: the shared trio (F9)', () => {
  interface ExpectedMerge {
    spaces: Record<string, unknown>[];
    items: Record<string, unknown>[];
    rules: Record<string, unknown>[];
    boosts: Record<string, unknown>[];
    routingFallback: unknown;
    settings: unknown;
    deletedDeviceIds: string[];
  }
  const expected = readJson<ExpectedMerge>(`${BACKUP_DIR}merge.expected.json`);
  const device = deviceFrom('merge-device.lifeboat.json');
  const deviceIds = new Set([...device.spaces, ...device.items, ...device.rules, ...device.boosts].map((r) => r.id));
  const outcome = applyMerge(device, load('merge-incoming.lifeboat.json'), NOW);
  const merged = outcome.doc;
  const keep = (id: string): string | null => (deviceIds.has(id) ? id : null);

  it('Spaces', () => {
    expect(
      spacesInOrder(merged).map((s) => ({
        deviceId: keep(s.id),
        name: s.name,
        color: s.color,
        icon: s.icon ?? null,
        homeBrowser: s.homeBrowser,
        profile: s.profile ?? null,
        profileName: s.profileName ?? null,
        archivePeriod: s.archivePeriod,
      })),
    ).toEqual(expected.spaces);
  });

  it('items, in order, each appearing once', () => {
    const row = (item: Item, space: string | null, folderPath: string[]) => ({
      deviceId: keep(item.id),
      space,
      kind: item.kind,
      title: item.title,
      customTitle: item.customTitle ?? null,
      url: item.url ?? null,
      secondUrl: item.secondUrl ?? null,
      folderPath,
    });
    const rows = sortedByOrder(merged.items.filter((i) => i.kind === 'favorite')).map((i) => row(i, null, []));
    for (const space of spacesInOrder(merged)) {
      for (const entry of pinnedTree(merged, space.id)) rows.push(row(entry.item, space.name, entry.folderPath));
    }
    expect(rows).toEqual(expected.items);
    expect(rows).toHaveLength(merged.items.length);
  });

  it('rules', () => {
    const names = new Map(merged.spaces.map((s) => [s.id, s.name]));
    expect(
      sortedByOrder(merged.rules).map((r) => ({
        deviceId: keep(r.id),
        matchType: r.matchType,
        matchValue: r.matchValue,
        sourceApp: r.sourceApp ?? null,
        destinationKind: r.destinationKind,
        destinationSpace: r.destinationKind === 'space' ? (names.get(r.destinationValue as string) ?? null) : null,
        destinationValue: r.destinationKind === 'space' ? null : (r.destinationValue ?? null),
        enabled: r.enabled,
      })),
    ).toEqual(expected.rules);
  });

  it('Boosts, with imported JavaScript switched off', () => {
    expect(
      merged.boosts.map((b) => ({
        deviceId: keep(b.id),
        site: b.site,
        enabled: b.enabled,
        tint: b.tint ?? null,
        css: b.css ?? '',
        javascriptEnabled: b.javascriptEnabled ?? false,
      })),
    ).toEqual(expected.boosts);
  });

  it('settings and fallback', () => {
    expect(merged.settings).toEqual(expected.settings);
    expect(merged.routingFallback).toEqual(expected.routingFallback);
  });

  it('deletes only what a later tombstone names', () => {
    expect(outcome.deletedIds).toEqual(expected.deletedDeviceIds);
    const after = new Set([...merged.spaces, ...merged.items, ...merged.rules, ...merged.boosts].map((r) => r.id));
    const gone = [...deviceIds].filter((id) => !after.has(id));
    expect(gone.sort()).toEqual([...expected.deletedDeviceIds].sort());
    expect(outcome.deletedSpaceIds).toEqual([]);
  });

  it('the result is a valid backup, and merging the same file again changes nothing', () => {
    expect(validateBackup(exportBackup(merged, { now: NOW, appVersion: '1.0.0' }))).toEqual([]);
    const again = applyMerge(merged, load('merge-incoming.lifeboat.json'), NOW + 1000);
    expect(again.doc.spaces).toEqual(merged.spaces);
    expect(again.doc.items).toEqual(merged.items);
    expect(again.doc.rules).toEqual(merged.rules);
    expect(again.doc.boosts).toEqual(merged.boosts);
    expect(again.deletedIds).toEqual([]);
  });

  it('F9 scenario 2: an item on both sides appears once', () => {
    const titles = merged.items.filter((i) => i.url === 'https://recipes.example.net/').map((i) => i.title);
    expect(titles).toEqual(['Recipes']);
    expect(merged.items.filter((i) => i.kind === 'favorite' && i.title.includes('Mail'))).toHaveLength(1);
  });

  it('previews the result without changing the device', () => {
    const before = clone(device);
    const preview = previewImport(device, load('merge-incoming.lifeboat.json'), 'merge', NOW);
    expect(device).toEqual(before);
    expect(preview.spaces).toMatchObject({ total: 4, added: 1, removed: 0 });
    expect(preview.favorites).toMatchObject({ total: 3, added: 1 });
    expect(preview.rules).toMatchObject({ total: 5, added: 3, removed: 1 });
    expect(preview.boosts).toMatchObject({ total: 3, added: 1 });
    expect(preview.javascriptTurnedOff).toEqual(['forum.example.org']);

    const replace = previewImport(device, load('valid-v1.lifeboat.json'), 'replace', NOW);
    expect(replace.spaces).toMatchObject({ total: 4, added: 4, removed: 3 });
    expect(replace.removedSpaces.sort()).toEqual(['Home', 'Reading List', 'Work']);
  });
});

describe('Merge: points the contract leaves open', () => {
  const base = (): LifeboatDocument => deviceFrom('merge-device.lifeboat.json');
  const fileWith = (change: (file: BackupFile) => void): BackupFile => {
    const file: BackupFile = { ...clone(emptyDocument()), exportedAt: '2026-12-01T00:00:00Z' };
    change(file);
    return file;
  };

  it('a tie in updatedAt leaves the device copy as it is', () => {
    const device = base();
    const mine = device.spaces[0]!;
    const merged = applyMerge(device, fileWith((f) => f.spaces.push({ ...mine, name: 'Renamed elsewhere' })), NOW).doc;
    expect(merged.spaces.find((s) => s.id === mine.id)?.name).toBe(mine.name);
  });

  it('a tombstone for a folder keeps what is inside it, one level up', () => {
    const device = base();
    const folder = device.items.find((i) => i.kind === 'folder' && i.title === 'Papers')!;
    const inside = device.items.filter((i) => i.parentId === folder.id);
    expect(inside.length).toBeGreaterThan(0);
    const merged = applyMerge(device, fileWith((f) => (f.tombstones = [{ id: folder.id, deletedAt: '2026-12-01T00:00:00Z' }])), NOW).doc;
    expect(merged.items.some((i) => i.id === folder.id)).toBe(false);
    for (const item of inside) expect(merged.items.find((i) => i.id === item.id)?.parentId).toBe(folder.parentId);
  });

  it('a tombstone for a Space reports it, so its open tabs can be archived first', () => {
    const device = base();
    const space = device.spaces.find((s) => s.name === 'Reading List')!;
    const outcome = applyMerge(device, fileWith((f) => (f.tombstones = [{ id: space.id, deletedAt: '2026-12-01T00:00:00Z' }])), NOW);
    expect(outcome.deletedSpaceIds).toEqual([space.id]);
    expect(outcome.doc.items.some((i) => i.spaceId === space.id)).toBe(false);
  });

  it('a record deleted on the device after the file last changed it stays deleted', () => {
    const device = base();
    const pin = device.items.find((i) => i.title === 'Handbook')!;
    device.items = device.items.filter((i) => i.id !== pin.id);
    device.tombstones.push({ id: pin.id, deletedAt: '2026-11-30T00:00:00Z' });
    const merged = applyMerge(device, fileWith((f) => { f.spaces.push(device.spaces[0]!); f.items.push({ ...pin, updatedAt: '2026-11-20T00:00:00Z' }); }), NOW).doc;
    expect(merged.items.some((i) => i.id === pin.id)).toBe(false);
    const revived = applyMerge(device, fileWith((f) => { f.spaces.push(device.spaces[0]!); f.items.push({ ...pin, updatedAt: '2026-12-02T00:00:00Z' }); }), NOW).doc;
    expect(revived.items.some((i) => i.id === pin.id)).toBe(true);
    expect(revived.tombstones.some((t) => t.id === pin.id)).toBe(false);
  });

  it('shortcuts and modules merge key by key, the device winning its own keys', () => {
    const device = base();
    device.settings = { modules: { boosts: false }, shortcuts: { 'commandBar.open': 'Alt+K' } };
    const merged = applyMerge(device, fileWith((f) => (f.settings = { modules: { boosts: true, peek: false }, shortcuts: { 'commandBar.open': 'Alt+J', 'sidebar.toggle': 'Alt+S' } })), NOW).doc;
    expect(merged.settings.modules).toEqual({ boosts: false, peek: false });
    expect(merged.settings.shortcuts).toEqual({ 'commandBar.open': 'Alt+K', 'sidebar.toggle': 'Alt+S' });
  });

  it('a thirteenth favorite becomes a pinned tab in the first Space instead of being lost', () => {
    const device = base();
    const fav = (n: number): Item => ({ id: `ffffffff-0002-4000-8000-${String(n).padStart(12, '0')}`, spaceId: null, parentId: null, kind: 'favorite', title: `Fav ${n}`, url: `https://fav${n}.example.com/`, order: n });
    const merged = applyMerge(device, fileWith((f) => { for (let n = 1; n <= 12; n++) f.items.push(fav(n)); }), NOW).doc;
    expect(merged.items.filter((i) => i.kind === 'favorite')).toHaveLength(12);
    const first = spacesInOrder(merged)[0]!;
    const overflow = merged.items.filter((i) => i.kind === 'pin' && i.spaceId === first.id && /^Fav 1[12]$/.test(i.title));
    expect(overflow.map((i) => i.title)).toEqual(['Fav 11', 'Fav 12']);
  });
});
