// Runs adapter.integration.ts with the extension's own test setup (its node_modules, its fake
// browser and fake IndexedDB). Started from run.sh as:
//   cd extension && npx vitest run --config ../shared/integration/ext/vitest.config.mjs
// No import of 'vitest/config' here: this file lives outside the extension's node_modules.
import { fileURLToPath } from 'node:url';

const here = fileURLToPath(new URL('.', import.meta.url));
const extension = fileURLToPath(new URL('../../../extension/', import.meta.url));

export default {
  root: extension,
  resolve: {
    alias: {
      '@shared': fileURLToPath(new URL('../../', import.meta.url)),
      vitest: `${extension}node_modules/vitest/dist/index.js`,
    },
  },
  oxc: { jsx: { runtime: 'automatic', importSource: 'preact' } },
  test: {
    dir: here,
    include: ['*.integration.ts'],
    environment: 'node',
    setupFiles: [`${extension}tests/setup.ts`],
    restoreMocks: true,
    testTimeout: 120_000,
  },
};
