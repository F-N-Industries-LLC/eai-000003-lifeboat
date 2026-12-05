import { defineConfig } from 'vitest/config';

// End-to-end: the built extension (dist/chrome) loaded into Chrome for Testing.
// `npm run e2e` builds first. One browser at a time.
export default defineConfig({
  test: {
    include: ['e2e/**/*.e2e.ts'],
    environment: 'node',
    testTimeout: 90_000,
    hookTimeout: 90_000,
    fileParallelism: false,
    retry: 0,
  },
});
