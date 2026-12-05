import { defineConfig } from 'vitest/config';

// `npm run capture`: the marketing captures, taken from the real extension in Chrome for Testing.
export default defineConfig({
  test: {
    include: ['e2e/capture/**/*.capture.ts'],
    environment: 'node',
    testTimeout: 600_000,
    hookTimeout: 180_000,
    fileParallelism: false,
    retry: 0,
  },
});
