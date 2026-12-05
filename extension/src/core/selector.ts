/**
 * Zap's selector (E4 requirement 3): a CSS selector for one element that
 * still finds it on the next visit. It prefers what a site's authors gave the
 * element on purpose (an id, a test or role attribute, a named class) over
 * where the element happens to sit, and uses position only as a last resort,
 * and then as little of it as makes the selector unique.
 */

const STABLE_ATTRIBUTES = ['data-testid', 'data-test-id', 'data-test', 'data-qa', 'data-cy', 'data-component', 'data-module', 'data-section', 'data-ad-slot', 'itemprop', 'role', 'aria-label', 'name'];
const STATE_CLASS = /^(is|has|js|no)-|^(active|open|opened|closed|show|shown|hidden|visible|selected|current|focus|focused|hover|disabled|enabled|loading|loaded|collapsed|expanded|sticky|fixed)$/i;
const MAX_DEPTH = 6;

function escape(value: string): string {
  if (typeof CSS !== 'undefined' && typeof CSS.escape === 'function') return CSS.escape(value);
  return value.replace(/[^a-zA-Z0-9_-]/g, (ch) => `\\${ch}`);
}

/** A name a build tool or framework made up, which will be different next week. */
export function looksGenerated(name: string): boolean {
  if (name.length > 40) return true;
  if (/\d{3,}/.test(name)) return true; // ember1234, post-88213
  if (/^(css|sc|jsx|jss|svelte|emotion|styled|chakra|mui|ng|v|data-v)-[a-z0-9]+/i.test(name)) return true;
  if (/^[a-z]{1,3}[A-Z0-9][a-zA-Z0-9]{3,}$/.test(name) && /\d/.test(name)) return true; // aB3xYz
  if (/(^|[_-])[a-z0-9]{5,}$/i.test(name) && /\d/.test(name.slice(-6)) && /[a-z]/i.test(name.slice(-6)) && /__|--|_[a-zA-Z0-9]{5}$/.test(name)) return true; // Card_title__x8Kq2
  if (/^[0-9a-f]{6,}$/i.test(name)) return true;
  return false;
}

function stableId(element: Element): string | null {
  const id = element.getAttribute('id');
  return id && /^[A-Za-z][\w:.-]*$/.test(id) && !looksGenerated(id) ? id : null;
}

function stableClasses(element: Element): string[] {
  return [...element.classList].filter((name) => name.length > 1 && !STATE_CLASS.test(name) && !looksGenerated(name)).slice(0, 2);
}

function count(root: ParentNode, selector: string): number {
  try {
    return root.querySelectorAll(selector).length;
  } catch {
    return Number.POSITIVE_INFINITY;
  }
}

/** The element's own description, without its position. */
function describe(element: Element): string {
  const tag = element.localName.includes(':') ? '*' : escape(element.localName);
  for (const name of STABLE_ATTRIBUTES) {
    const value = element.getAttribute(name);
    if (value && value.length <= 60 && !looksGenerated(value)) return `${tag}[${name}="${value.replace(/["\\]/g, '\\$&')}"]`;
  }
  const classes = stableClasses(element);
  return classes.length > 0 ? `${tag}${classes.map((name) => `.${escape(name)}`).join('')}` : tag;
}

function withPosition(element: Element, part: string): string {
  const parent = element.parentElement;
  if (!parent) return part;
  const same = [...parent.children].filter((child) => child.localName === element.localName);
  if (same.length <= 1) return part;
  return `${part}:nth-of-type(${same.indexOf(element) + 1})`;
}

/**
 * A selector that matches `element` and nothing else under `root`. Returns
 * null for the root element and the body, which Zap never hides.
 */
export function selectorFor(element: Element, root: ParentNode = element.ownerDocument): string | null {
  const doc = element.ownerDocument;
  if (element === doc.documentElement || element === doc.body || !element.parentElement) return null;

  const own = stableId(element);
  if (own && count(root, `#${escape(own)}`) === 1) return `#${escape(own)}`;

  // Walk up, adding ancestors until the selector is unique; stop early at an ancestor with an id.
  const parts: string[] = [];
  let current: Element | null = element;
  let depth = 0;
  while (current && current !== doc.documentElement && current !== doc.body && depth < MAX_DEPTH) {
    const id = depth > 0 ? stableId(current) : null;
    if (id && count(root, `#${escape(id)}`) === 1) {
      parts.unshift(`#${escape(id)}`);
      const candidate = parts.join(' > ');
      if (count(root, candidate) === 1) return candidate;
      break;
    }
    const plain = describe(current);
    parts.unshift(plain);
    if (count(root, parts.join(' > ')) === 1) return parts.join(' > ');
    // Not unique by description: say which of its siblings it is.
    const positioned = withPosition(current, plain);
    if (positioned !== plain) {
      parts[0] = positioned;
      if (count(root, parts.join(' > ')) === 1) return parts.join(' > ');
    }
    current = current.parentElement;
    depth++;
  }

  // Last resort: the full path by position from the body.
  const path: string[] = [];
  for (let node: Element | null = element; node && node !== doc.body && node !== doc.documentElement; node = node.parentElement) {
    path.unshift(withPosition(node, escape(node.localName)));
  }
  const full = `body > ${path.join(' > ')}`;
  return count(root, full) === 1 ? full : null;
}
