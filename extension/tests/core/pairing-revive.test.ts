/**
 * A child changed after its Space was deleted on the other side brings the Space back
 * (pairing-protocol.md, Data; shared/fixtures/backup/paired-revive.json).
 */
import { describe, expect, it } from 'vitest';
import type { BackupFile, LifeboatDocument } from '../../src/core/model';
import { adoptDocument, mergeFromApp } from '../../src/core/pairing-merge';
import { PAIRED_REVIVE, readJson } from '../helpers/fixtures';

interface Case {
  name: string;
  device: LifeboatDocument;
  incoming: BackupFile;
  expect: { spaces: string[]; items: string[]; tombstones: string[]; spaceUpdatedAt?: string };
}

const fixture = readJson<{ cases: Case[] }>(PAIRED_REVIVE);
const NOW = Date.parse('2026-12-01T02:00:00Z');

function check(doc: LifeboatDocument, wanted: Case['expect']): void {
  expect(doc.spaces.map((space) => space.id).sort()).toEqual([...wanted.spaces].sort());
  expect(doc.items.map((item) => item.id).sort()).toEqual([...wanted.items].sort());
  const buried = doc.tombstones.map((tombstone) => tombstone.id);
  for (const id of wanted.tombstones) expect(buried, `${id} is tombstoned`).toContain(id);
  for (const id of wanted.spaces) expect(buried, `${id} is not tombstoned`).not.toContain(id);
  for (const id of wanted.items) expect(buried, `${id} is not tombstoned`).not.toContain(id);
  if (wanted.spaceUpdatedAt !== undefined) {
    for (const space of doc.spaces) expect(Date.parse(space.updatedAt as string), space.id).toBe(Date.parse(wanted.spaceUpdatedAt));
  }
}

describe('paired merge revives a Space: shared/fixtures/backup/paired-revive.json', () => {
  it('has cases', () => {
    expect(fixture.cases.length).toBeGreaterThan(0);
  });

  for (const c of fixture.cases) {
    it(`mergeFromApp: ${c.name}`, () => {
      const result = mergeFromApp(c.device, c.incoming, NOW);
      check(result.doc, c.expect);
      // A revived Space is not reported as deleted, so its open tabs are not archived.
      for (const id of c.expect.spaces) expect(result.deletedSpaceIds).not.toContain(id);
      // An item that goes with its Space is tombstoned at the Space's deletion time.
      const spaceTombstones = [...(c.device.tombstones ?? []), ...(c.incoming.tombstones ?? [])];
      for (const id of c.expect.tombstones) {
        const owner = [...c.device.items, ...c.incoming.items].find((item) => item.id === id)?.spaceId;
        const deletion = spaceTombstones.find((tombstone) => tombstone.id === owner);
        if (deletion) expect(result.doc.tombstones.find((tombstone) => tombstone.id === id)?.deletedAt, id).toBe(deletion.deletedAt);
      }
    });
  }

  // At first pairing the app's document is adopted whole; what this side changed since it last
  // told the app is kept. The cases whose tombstone comes from the app hold the same there.
  for (const c of fixture.cases.filter((one) => (one.incoming.tombstones ?? []).length > 0)) {
    it(`adoptDocument: ${c.name}`, () => {
      const sentAt = Date.parse('2026-12-01T00:00:00Z');
      check(adoptDocument(c.device, c.incoming, NOW, sentAt).doc, c.expect);
    });
  }

  it('a revived Space is restored from the newer of the two copies', () => {
    const c = fixture.cases[0] as Case;
    const theirs = structuredClone(c.incoming);
    const space = { ...(c.device.spaces[0] as LifeboatDocument['spaces'][number]), name: 'Work (renamed there)', updatedAt: '2026-12-01T00:20:00Z' };
    theirs.spaces = [space];
    const doc = mergeFromApp(c.device, theirs, NOW).doc;
    expect(doc.spaces.map((one) => [one.name, one.updatedAt])).toEqual([['Work (renamed there)', '2026-12-01T00:50:00Z']]);
  });

  it('the children that go are tombstoned at the Space’s deletion time', () => {
    const c = fixture.cases[4] as Case;
    const doc = mergeFromApp(c.device, c.incoming, NOW).doc;
    expect(doc.tombstones).toEqual([{ id: 'eeeeeeee-0002-4000-8000-000000000002', deletedAt: '2026-12-01T00:33:20Z' }]);
  });
});
