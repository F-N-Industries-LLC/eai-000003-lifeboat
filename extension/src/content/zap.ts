/**
 * Zap (E4 requirement 3): click anything on the page to hide it, now and on
 * every later visit. The service worker injects this file when the user
 * starts Zap; injecting it again ends Zap, so the command toggles.
 *
 * While Zap is on, the element under the pointer is outlined and a click
 * hides it instead of doing what the page would have done. Every Zap can be
 * undone from the bar this script shows, and later from the Boost's editor.
 */
import { request } from '../bus/bus';
import { selectorFor } from '../core/selector';

interface Zap {
  stop(): void;
}

const SLOT = '__lifeboatZap';
const scope = globalThis as unknown as Record<string, Zap | undefined>;

function startZap(): Zap {
  const host = document.createElement('lifeboat-zap');
  host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;';
  const root = host.attachShadow({ mode: 'closed' });
  const style = document.createElement('style');
  style.textContent = `
    .outline { position: fixed; pointer-events: none; border: 2px solid #e5484d; background: rgba(229, 72, 77, 0.16); border-radius: 3px; display: none; box-sizing: border-box; }
    .bar {
      position: fixed; left: 50%; bottom: 20px; transform: translateX(-50%); pointer-events: auto;
      display: flex; align-items: center; gap: 10px; padding: 8px 10px 8px 14px; border-radius: 12px;
      font: 13px/1.3 system-ui, -apple-system, "Segoe UI", sans-serif; color: #f4f6f8; background: rgba(24, 28, 35, 0.96);
      box-shadow: 0 8px 30px rgba(0, 0, 0, 0.35); max-width: calc(100vw - 32px);
    }
    button { all: unset; cursor: pointer; padding: 4px 10px; border-radius: 7px; background: rgba(255, 255, 255, 0.14); color: inherit; font: inherit; }
    button:hover { background: rgba(255, 255, 255, 0.24); }
    button:focus-visible { outline: 2px solid #4c9ffe; outline-offset: 1px; }
    button[hidden] { display: none; }
  `;
  const outline = document.createElement('div');
  outline.className = 'outline';
  const bar = document.createElement('div');
  bar.className = 'bar';
  bar.setAttribute('role', 'status');
  const text = document.createElement('span');
  const undoButton = document.createElement('button');
  undoButton.type = 'button';
  undoButton.textContent = 'Undo';
  undoButton.hidden = true;
  const doneButton = document.createElement('button');
  doneButton.type = 'button';
  doneButton.textContent = 'Done';
  bar.append(text, undoButton, doneButton);
  root.append(style, outline, bar);
  document.documentElement.appendChild(host);

  const IDLE = 'Click anything on the page to hide it here from now on. Press Esc when you are done.';
  text.textContent = IDLE;

  // A Zap and its Undo reach the service worker in the order they were made, each after the one before is saved.
  let saving: Promise<unknown> = Promise.resolve();
  function inOrder<T>(work: () => Promise<T>): Promise<T> {
    const next = saving.then(work, work);
    saving = next.catch(() => undefined);
    return next;
  }

  /** What was zapped in this session, newest last, for Undo. */
  const zapped: { selector: string; element: HTMLElement; display: string; priority: string }[] = [];
  let target: Element | null = null;

  function elementAt(x: number, y: number): Element | null {
    const found = document.elementFromPoint(x, y);
    if (!found || found === host || found === document.documentElement || found === document.body) return null;
    return found;
  }

  function point(element: Element | null): void {
    target = element;
    if (!element) {
      outline.style.display = 'none';
      return;
    }
    const box = element.getBoundingClientRect();
    outline.style.display = 'block';
    outline.style.left = `${box.left}px`;
    outline.style.top = `${box.top}px`;
    outline.style.width = `${box.width}px`;
    outline.style.height = `${box.height}px`;
  }

  const inBar = (event: Event): boolean => event.composedPath().includes(host);

  function onMove(event: MouseEvent): void {
    if (inBar(event)) return point(null);
    point(elementAt(event.clientX, event.clientY));
  }

  /** Keeps the page from reacting to the press that picks an element. */
  function swallow(event: Event): void {
    if (inBar(event)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  }

  function onClick(event: MouseEvent): void {
    if (inBar(event)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    const element = elementAt(event.clientX, event.clientY) ?? target;
    if (!(element instanceof HTMLElement || element instanceof SVGElement)) return;
    const selector = selectorFor(element);
    if (!selector) {
      text.textContent = 'That cannot be hidden. Try something smaller.';
      return;
    }
    const styled = element as HTMLElement;
    const entry = { selector, element: styled, display: styled.style.getPropertyValue('display'), priority: styled.style.getPropertyPriority('display') };
    // Gone at once, and undoable at once; the saved Boost keeps it gone.
    styled.style.setProperty('display', 'none', 'important');
    point(null);
    zapped.push(entry);
    showCount();
    inOrder(() => request('boosts.zap', { selector })).catch((problem: unknown) => {
      const at = zapped.indexOf(entry);
      if (at < 0) return; // Undone meanwhile.
      zapped.splice(at, 1);
      styled.style.setProperty('display', entry.display, entry.priority);
      showCount();
      text.textContent = problem instanceof Error ? problem.message : 'That could not be saved.';
    });
  }

  function showCount(): void {
    undoButton.hidden = zapped.length === 0;
    text.textContent = zapped.length === 0 ? IDLE : zapped.length === 1 ? 'Hidden on this site from now on.' : `${zapped.length} things hidden on this site from now on.`;
  }

  function undo(): void {
    const entry = zapped.pop();
    if (!entry) return;
    entry.element.style.setProperty('display', entry.display, entry.priority);
    void inOrder(() => request('boosts.unzap', { selector: entry.selector })).catch(() => undefined);
    showCount();
    if (zapped.length > 0) text.textContent = 'Shown again.';
  }

  function onKey(event: KeyboardEvent): void {
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopImmediatePropagation();
      stop();
    } else if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === 'z' && zapped.length > 0) {
      event.preventDefault();
      event.stopImmediatePropagation();
      undo();
    }
  }

  const PRESSES = ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'auxclick', 'dblclick', 'contextmenu'] as const;

  function stop(): void {
    window.removeEventListener('mousemove', onMove, true);
    window.removeEventListener('click', onClick, true);
    window.removeEventListener('keydown', onKey, true);
    for (const name of PRESSES) window.removeEventListener(name, swallow, true);
    // Let go of the inline styles: the saved Boost hides these elements by itself.
    for (const entry of zapped) entry.element.style.setProperty('display', entry.display, entry.priority);
    host.remove();
    scope[SLOT] = undefined;
  }

  undoButton.addEventListener('click', undo);
  doneButton.addEventListener('click', stop);
  window.addEventListener('mousemove', onMove, true);
  window.addEventListener('click', onClick, true);
  window.addEventListener('keydown', onKey, true);
  for (const name of PRESSES) window.addEventListener(name, swallow, true);

  return { stop };
}

const running = scope[SLOT];
if (running) running.stop();
else scope[SLOT] = startZap();
