// Zips dist/chrome for the Chrome Web Store. Run through `npm run package`,
// which first makes a release build: minified, and with no "key" in the
// manifest, because the store rejects a package that has one (the store
// assigns its own id).
import { existsSync, readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { zip } from './zip.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const dist = resolve(root, 'dist/chrome');
if (!existsSync(join(dist, 'manifest.json'))) {
  console.error('dist/chrome has no manifest. Run `npm run package`, not this script on its own.');
  process.exit(1);
}
const manifest = JSON.parse(readFileSync(join(dist, 'manifest.json'), 'utf8'));
if ('key' in manifest) {
  console.error('The manifest still has a "key". Build with --release before packaging.');
  process.exit(1);
}

function walk(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return walk(path);
    // Source maps and macOS droppings do not belong in a store package.
    if (name.endsWith('.map') || name === '.DS_Store') return [];
    return [{ name: relative(dist, path).split('\\').join('/'), data: readFileSync(path) }];
  });
}

const files = walk(dist);
const out = resolve(root, `dist/lifeboat-chrome-${manifest.version}.zip`);
const archive = zip(files);
writeFileSync(out, archive);
console.log(`${out}  (${files.length} files, ${(archive.length / 1024).toFixed(0)} kB)`);
