// Builds the extension.
//
//   node scripts/build.mjs chrome            dist/chrome, loadable unpacked in any Chromium-family browser
//   node scripts/build.mjs safari            dist/safari, the same code with the manifest adjusted for Safari
//   node scripts/build.mjs chrome --watch    rebuilds on every change
//   node scripts/build.mjs chrome --release  minified, and with no "key" in the manifest (for the store)
//   node scripts/build.mjs chrome --e2e      dist/chrome-e2e, for the end-to-end tests only: the optional
//                                            permissions are granted at install, because nothing can press
//                                            "Allow" on a browser's permission prompt in an automated run
//
// The two targets share every line of code. They differ only in the manifest
// (src/manifest.ts); what a browser can do is discovered at run time
// (src/platform/capabilities.ts).
import * as esbuild from 'esbuild';
import { cpSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const args = process.argv.slice(2);
const target = args.find((arg) => !arg.startsWith('--')) ?? 'chrome';
const watch = args.includes('--watch');
const release = args.includes('--release');
const e2e = args.includes('--e2e');
if (target !== 'chrome' && target !== 'safari') {
  console.error(`Unknown target "${target}". Use chrome or safari.`);
  process.exit(1);
}

if (e2e && (release || target !== 'chrome')) {
  console.error('--e2e builds the Chrome target for tests only; it cannot be combined with --release.');
  process.exit(1);
}

const out = resolve(root, 'dist', e2e ? 'chrome-e2e' : target);
const pkg = JSON.parse(readFileSync(resolve(root, 'package.json'), 'utf8'));
const alias = { '@shared': resolve(root, '../shared') };

/** Pages and scripts, by output name. Each is one self-contained classic script. */
const entries = {
  'service-worker': 'src/background/service-worker.ts',
  sidepanel: 'src/ui/sidepanel/main.tsx',
  commandbar: 'src/ui/commandbar/main.tsx',
  mini: 'src/ui/mini/main.ts',
  copy: 'src/ui/copy/main.ts',
  recent: 'src/ui/recent/main.tsx',
  'content/commandbar-overlay': 'src/content/commandbar-overlay.ts',
  'content/recent-overlay': 'src/content/recent-overlay.ts',
  'content/peek': 'src/content/peek.ts',
  'content/boost': 'src/content/boost.ts',
  'content/zap': 'src/content/zap.ts',
  'content/media': 'src/content/media.ts',
  'content/media-main': 'src/content/media-main.ts',
};

const options = {
  absWorkingDir: root,
  entryPoints: entries,
  outdir: out,
  bundle: true,
  format: 'iife',
  platform: 'browser',
  target: ['chrome121', 'safari17'],
  jsx: 'automatic',
  jsxImportSource: 'preact',
  alias,
  loader: { '.json': 'json', '.svg': 'text' },
  minify: release,
  sourcemap: release ? false : 'linked',
  legalComments: 'none',
  logLevel: 'info',
  define: { 'process.env.NODE_ENV': release ? '"production"' : '"development"' },
};

/** Loads src/manifest.ts by bundling it to a module in memory. */
async function loadManifestBuilder() {
  const result = await esbuild.build({
    absWorkingDir: root,
    entryPoints: ['src/manifest.ts'],
    bundle: true,
    format: 'esm',
    platform: 'node',
    alias,
    write: false,
    logLevel: 'silent',
  });
  const source = Buffer.from(result.outputFiles[0].contents).toString('base64');
  return import(`data:text/javascript;base64,${source}`);
}

async function writeStatic() {
  mkdirSync(out, { recursive: true });
  for (const name of readdirSync(resolve(root, 'static'))) cpSync(resolve(root, 'static', name), resolve(out, name), { recursive: true });
  cpSync(resolve(root, 'assets/icons'), resolve(out, 'icons'), { recursive: true });

  const { buildManifest } = await loadManifestBuilder();
  const keyFile = resolve(root, 'src/manifest-key.json');
  // The key fixes the id of the unpacked extension. A store package must not carry one.
  const key = !release && target === 'chrome' && existsSync(keyFile) ? JSON.parse(readFileSync(keyFile, 'utf8')).key : undefined;
  if (!release && target === 'chrome' && !key) console.warn('No src/manifest-key.json: the unpacked extension will get an id that depends on its folder. Run `npm run keygen`.');
  const manifest = buildManifest(target, { version: pkg.version, key, grantOptional: e2e });
  writeFileSync(resolve(out, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);
}

rmSync(out, { recursive: true, force: true });
if (watch) {
  const context = await esbuild.context({
    ...options,
    plugins: [{ name: 'static', setup: (build) => build.onEnd(() => writeStatic()) }],
  });
  await context.watch();
  console.log(`Watching. Load ${out} as an unpacked extension.`);
} else {
  await esbuild.build(options);
  await writeStatic();
  console.log(`Built ${out}`);
}
