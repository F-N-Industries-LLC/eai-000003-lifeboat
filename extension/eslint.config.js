import js from '@eslint/js';
import globals from 'globals';
import tseslint from 'typescript-eslint';

export default tseslint.config(
  { ignores: ['dist/', 'node_modules/', '.cache/', 'keys/', 'coverage/'] },
  js.configs.recommended,
  ...tseslint.configs.recommended,
  {
    files: ['src/**/*.{ts,tsx}', 'tests/**/*.{ts,tsx}', 'e2e/**/*.ts'],
    languageOptions: {
      globals: { ...globals.browser, ...globals.serviceworker, chrome: 'readonly' },
    },
    rules: {
      '@typescript-eslint/no-unused-vars': ['error', { argsIgnorePattern: '^_', varsIgnorePattern: '^_' }],
      '@typescript-eslint/consistent-type-imports': 'error',
      'no-console': ['error', { allow: ['warn', 'error'] }],
      eqeqeq: ['error', 'always', { null: 'ignore' }],
      // Constitution 6: no network calls of our own. Nothing in the extension
      // may reach for the network APIs.
      'no-restricted-globals': [
        'error',
        { name: 'fetch', message: 'Lifeboat makes no network calls of its own (constitution 6).' },
        { name: 'XMLHttpRequest', message: 'Lifeboat makes no network calls of its own (constitution 6).' },
        { name: 'WebSocket', message: 'Lifeboat makes no network calls of its own (constitution 6).' },
        { name: 'EventSource', message: 'Lifeboat makes no network calls of its own (constitution 6).' },
      ],
      'no-restricted-properties': [
        'error',
        { object: 'navigator', property: 'sendBeacon', message: 'No telemetry (constitution 6).' },
      ],
    },
  },
  {
    // Constitution: no feature tests the browser's name. Only the two platform
    // modules below may look at the user agent, and only to label data.
    files: ['src/**/*.{ts,tsx}'],
    ignores: ['src/platform/browser-id.ts'],
    rules: {
      'no-restricted-syntax': [
        'error',
        {
          selector: "MemberExpression[property.name=/^(userAgent|userAgentData|vendor|appVersion)$/]:matches([object.name='navigator'], [object.property.name='navigator'])",
          message: 'Do not test the browser by name. Ask src/platform/capabilities.ts instead.',
        },
      ],
    },
  },
  {
    files: ['scripts/**/*.mjs', '*.config.{js,ts}', 'e2e/**/*.ts', 'e2e/**/*.mjs', '.puppeteerrc.cjs'],
    languageOptions: { globals: { ...globals.node } },
    rules: { 'no-console': 'off', 'no-restricted-globals': 'off', '@typescript-eslint/no-require-imports': 'off' },
  },
);
