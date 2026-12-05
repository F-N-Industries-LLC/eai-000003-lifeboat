// Renders assets/icon.svg, Lifeboat's own ring-buoy mark, to the PNG sizes
// the manifest and the stores ask for. The PNGs are kept in the repository so
// a build does not depend on the renderer; run this only after changing the SVG.
import { Resvg } from '@resvg/resvg-js';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const svg = readFileSync(resolve(root, 'assets/icon.svg'), 'utf8');
const out = resolve(root, 'assets/icons');
mkdirSync(out, { recursive: true });

for (const size of [16, 32, 48, 128]) {
  const png = new Resvg(svg, { fitTo: { mode: 'width', value: size } }).render().asPng();
  writeFileSync(resolve(out, `icon-${size}.png`), png);
  console.log(`icon-${size}.png  ${png.length} bytes`);
}
