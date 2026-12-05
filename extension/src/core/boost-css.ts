/**
 * Turns a Boost into the one stylesheet a page is given (E4 requirements 1
 * and 2). Pure: the same Boost always gives the same CSS, so it is compiled
 * once in the service worker and the page script only has to apply it.
 *
 * Order matters and is fixed: Lifeboat's own controls first (tint, colour
 * scheme, font, size, hidden elements), the user's CSS last so it can
 * override any of them.
 */
import type { Boost } from './model';

/** The fonts offered in the editor. Only fonts that are already on the device: nothing is downloaded. */
export const BOOST_FONTS: readonly { id: string; label: string; stack: string }[] = [
  { id: 'system', label: 'System', stack: 'system-ui, -apple-system, "Segoe UI", Roboto, sans-serif' },
  { id: 'sans', label: 'Sans-serif', stack: '"Helvetica Neue", Helvetica, Arial, sans-serif' },
  { id: 'serif', label: 'Serif', stack: 'Georgia, "Iowan Old Style", "Times New Roman", serif' },
  { id: 'rounded', label: 'Rounded', stack: 'ui-rounded, "SF Pro Rounded", "Arial Rounded MT Bold", "Nunito", system-ui, sans-serif' },
  { id: 'mono', label: 'Monospace', stack: 'ui-monospace, "SF Mono", Menlo, Consolas, monospace' },
];

export const MIN_TEXT_SIZE = 50;
export const MAX_TEXT_SIZE = 300;

/** The class the page script puts on the root element when the page has to be inverted to match the wanted scheme. */
export const INVERT_CLASS = 'lifeboat-boost-invert';

export function isTint(value: unknown): value is string {
  return typeof value === 'string' && /^#[0-9a-f]{6}$/i.test(value);
}

/** A font stack for what the Boost stores: one of the offered ids, or a family name the user typed. */
export function fontStack(font: string | null | undefined): string | null {
  if (!font) return null;
  const known = BOOST_FONTS.find((entry) => entry.id === font);
  if (known) return known.stack;
  // A typed family name: letters, digits, spaces and hyphens only, so it cannot end the declaration.
  const name = font.replace(/[^\p{L}\p{N} _-]/gu, '').trim().slice(0, 80);
  return name ? `"${name}", system-ui, sans-serif` : null;
}

export function clampTextSize(value: number | null | undefined): number | null {
  if (typeof value !== 'number' || !Number.isFinite(value)) return null;
  const size = Math.round(Math.min(MAX_TEXT_SIZE, Math.max(MIN_TEXT_SIZE, value)));
  return size === 100 ? null : size;
}

/**
 * A selector that is safe to put in front of a rule: it cannot close the rule
 * or open another. The page script also checks that the browser can parse it.
 */
export function isSafeSelector(selector: unknown): selector is string {
  if (typeof selector !== 'string') return false;
  const trimmed = selector.trim();
  if (!trimmed || trimmed.length > 1000) return false;
  // Outside quoted strings a selector never needs braces, semicolons, @ or comment marks. (`>` is the child combinator and stays.)
  const bare = trimmed.replace(/"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'/g, '""');
  return !/[{};@]|\/\*|\*\/|\\$/.test(bare) && !/["']/.test(bare.replace(/""/g, ''));
}

export interface CompileOptions {
  /** The page was measured and does not follow the wanted colour scheme by itself. */
  invert?: boolean;
}

/** The colour scheme a Boost asks for, or null. */
export function wantedScheme(boost: Pick<Boost, 'colorScheme'>): 'light' | 'dark' | null {
  return boost.colorScheme === 'light' || boost.colorScheme === 'dark' ? boost.colorScheme : null;
}

export function compileBoost(boost: Boost, options: CompileOptions = {}): string {
  const parts: string[] = [];
  const scheme = wantedScheme(boost);

  if (scheme) {
    // First ask the page nicely: a page that supports both schemes switches by itself.
    parts.push(`:root { color-scheme: ${scheme} !important; }`);
    if (options.invert) {
      // The page has one look only. Flip it, and flip pictures back so they look as they should.
      const base = scheme === 'dark' ? 'light' : 'dark';
      parts.push(
        `:root.${INVERT_CLASS} { color-scheme: ${base} !important; filter: invert(1) hue-rotate(180deg) !important; }`,
        `:root.${INVERT_CLASS} :is(img, picture, video, canvas, iframe, embed, object, svg image, [style*="background-image"]) { filter: invert(1) hue-rotate(180deg) !important; }`,
      );
    }
  }

  if (isTint(boost.tint)) {
    // A thin wash of the colour over the whole page, which lets every click through.
    parts.push(
      `:root { accent-color: ${boost.tint} !important; }`,
      `:root::after { content: "" !important; position: fixed !important; inset: 0 !important; z-index: 2147483646 !important; pointer-events: none !important; background: ${boost.tint} !important; opacity: 0.16 !important; mix-blend-mode: normal !important; display: block !important; }`,
    );
  }

  const stack = fontStack(boost.font);
  if (stack) {
    // Icon fonts and code keep their own face.
    parts.push(`:root, body, body *:not(pre, code, kbd, samp, tt, i, svg *, [class*="icon" i], [class*="fa-"], [class*="glyph" i], [class*="material-symbols"]) { font-family: ${stack} !important; }`);
  }

  const size = clampTextSize(boost.textSize);
  if (size !== null) parts.push(`:root { zoom: ${size / 100} !important; }`);

  for (const selector of boost.hiddenElements ?? []) {
    // One rule each: a selector a browser cannot parse then loses only itself.
    if (isSafeSelector(selector)) parts.push(`${selector.trim()} { display: none !important; }`);
  }

  const custom = typeof boost.css === 'string' ? boost.css.trim() : '';
  if (custom) parts.push(custom);
  return parts.join('\n');
}

// ───────────────────────────── does the page already look that way? ─────────────────────────────

export interface PageLook {
  /** Relative luminance (0 to 1) of the page's own background, or null when it paints none. */
  background: number | null;
  /** Relative luminance of its body text. */
  text: number;
}

/** Parses a computed colour such as `rgb(34, 34, 34)` or `rgba(0, 0, 0, 0)`. Null for fully transparent. */
export function luminanceOf(color: string): number | null {
  const match = /rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:\s*[,/]\s*([\d.]+%?))?\s*\)/.exec(color);
  if (!match) return null;
  const alpha = match[4] === undefined ? 1 : match[4].endsWith('%') ? parseFloat(match[4]) / 100 : parseFloat(match[4]);
  if (alpha < 0.5) return null;
  const channel = (raw: string): number => {
    const value = Math.min(255, Math.max(0, parseFloat(raw))) / 255;
    return value <= 0.03928 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  };
  return 0.2126 * channel(match[1] as string) + 0.7152 * channel(match[2] as string) + 0.0722 * channel(match[3] as string);
}

/**
 * Whether a page has to be inverted to show in the wanted scheme. Measured by
 * the page script with only `color-scheme` applied: a page that followed it
 * needs nothing more.
 */
export function needsInvert(wanted: 'light' | 'dark', look: PageLook): boolean {
  const looks = look.background !== null ? (look.background > 0.4 ? 'light' : 'dark') : look.text < 0.4 ? 'light' : 'dark';
  return looks !== wanted;
}
