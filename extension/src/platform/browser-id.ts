/**
 * Names the browser the extension is running in, using the ids of
 * shared/schema/backup.schema.json. This is a label for data only: the
 * `homeBrowser` of a Space made here, the `browser` of an archive entry, and
 * the pairing handshake. No feature may branch on it; features ask
 * src/platform/capabilities.ts. This is the only file allowed to read the user
 * agent (see eslint.config.js).
 */

interface BrandList {
  brands?: { brand: string }[];
}

const BRAND_IDS: [RegExp, string][] = [
  [/microsoft edge/i, 'edge'],
  [/brave/i, 'brave'],
  [/vivaldi/i, 'vivaldi'],
  [/opera/i, 'opera'],
  [/google chrome/i, 'chrome'],
  [/chromium/i, 'chromium'],
];

export function browserIdFrom(brands: readonly string[], userAgent: string): string {
  // The more specific brand wins: every Chromium browser also lists "Chromium".
  for (const [pattern, id] of BRAND_IDS) {
    if (brands.some((brand) => pattern.test(brand))) return id;
  }
  if (/\bEdg\//.test(userAgent)) return 'edge';
  if (/\bOPR\//.test(userAgent)) return 'opera';
  if (/\bVivaldi\//.test(userAgent)) return 'vivaldi';
  if (/\bChrome\//.test(userAgent)) return 'chrome';
  if (/\bSafari\//.test(userAgent) && /\bVersion\//.test(userAgent)) return 'safari';
  return 'chrome';
}

let cached: string | null = null;

export function browserId(): string {
  if (cached) return cached;
  const nav = (globalThis as { navigator?: Navigator & { userAgentData?: BrandList; brave?: unknown } }).navigator;
  const brands = (nav?.userAgentData?.brands ?? []).map((entry) => entry.brand);
  // Brave removes itself from the brand list but leaves this marker.
  if (nav?.brave !== undefined) brands.push('Brave');
  cached = browserIdFrom(brands, nav?.userAgent ?? '');
  return cached;
}

const NAMES: Record<string, string> = {
  chrome: 'Google Chrome',
  'chrome-beta': 'Google Chrome Beta',
  'chrome-dev': 'Google Chrome Dev',
  'chrome-canary': 'Google Chrome Canary',
  chromium: 'Chromium',
  brave: 'Brave',
  edge: 'Microsoft Edge',
  vivaldi: 'Vivaldi',
  opera: 'Opera',
  safari: 'Safari',
  'safari-technology-preview': 'Safari Technology Preview',
};

/** A browser id as people read it; unknown ids are shown as they are. */
export function browserName(id: string | null | undefined): string {
  if (!id) return 'Unknown browser';
  return NAMES[id] ?? id;
}
