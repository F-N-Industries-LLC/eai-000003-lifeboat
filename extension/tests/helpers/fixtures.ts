import { readdirSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

// Worked out from this file's own path, so it also holds where the test environment replaces `URL`.
export const SHARED_DIR = `${resolve(dirname(fileURLToPath(import.meta.url)), '../../../shared')}/`;
export const ARC_DIR = `${SHARED_DIR}fixtures/arc/`;
export const BACKUP_DIR = `${SHARED_DIR}fixtures/backup/`;
export const ROUTING_TABLE = `${SHARED_DIR}fixtures/routing/routing-table.json`;

export function readBytes(path: string): Uint8Array {
  return new Uint8Array(readFileSync(path));
}

export function readJson<T = unknown>(path: string): T {
  return JSON.parse(readFileSync(path, 'utf8')) as T;
}

/** Every Arc sample: a `<name>.json` that has a `<name>.expected.json` beside it. */
export function arcSamples(): string[] {
  const names = readdirSync(ARC_DIR);
  return names
    .filter((name) => name.endsWith('.json') && !name.endsWith('.expected.json'))
    .map((name) => name.replace(/\.json$/, ''))
    .filter((name) => names.includes(`${name}.expected.json`))
    .sort();
}

/** Every backup file: the names ending in `.lifeboat.json`. */
export function backupFiles(): string[] {
  return readdirSync(BACKUP_DIR)
    .filter((name) => name.endsWith('.lifeboat.json'))
    .sort();
}

/** The number of Boost folders in an Arc Boosts folder, as FORMAT.md counts them. */
export function countBoostFolders(folder: string): number {
  return readdirSync(folder, { withFileTypes: true }).filter((entry) => {
    if (!entry.isDirectory()) return false;
    const inside = readdirSync(`${folder}/${entry.name}`);
    return inside.includes('boost.config.json') || inside.includes('manifest.json');
  }).length;
}
