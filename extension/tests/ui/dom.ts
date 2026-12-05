/**
 * Mounts the extension's pages in happy-dom against the fake browser and the
 * real service worker, so a click or a key press in a test goes the whole way:
 * page, message bus, worker, storage, and back into the page.
 */
import type { ComponentChild } from 'preact';
import type { boot } from '../helpers/worker';

type Worker = Awaited<ReturnType<typeof boot>>;

export interface Mounted {
  root: HTMLElement;
  /** Lets effects, storage events and the worker finish, then the page redraw. */
  settle(): Promise<void>;
  unmount(): void;
}

export async function flush(worker: Worker): Promise<void> {
  for (let i = 0; i < 4; i++) {
    await worker.settle();
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
}

export async function mount(worker: Worker, view: () => Promise<ComponentChild>): Promise<Mounted> {
  const { render } = await import('preact');
  const root = document.createElement('div');
  root.id = 'app';
  document.body.append(root);
  render(await view(), root);
  await flush(worker);
  return {
    root,
    settle: () => flush(worker),
    unmount() {
      render(null, root);
      root.remove();
    },
  };
}

/** Mounts the sidebar exactly as src/ui/sidepanel/main.tsx does. */
export async function mountSidebar(worker: Worker, windowId: number): Promise<Mounted> {
  return mount(worker, async () => {
    const { h } = await import('preact');
    const { App } = await import('../../src/ui/sidepanel/App');
    const { registerFeatures } = await import('../../src/ui/sidepanel/features');
    const { readStored } = await import('../../src/ui/shared/hooks');
    registerFeatures();
    return h(App, { initial: await readStored(), windowId, surface: 'panel' });
  });
}

export function press(target: Element | null, key: string, options: KeyboardEventInit = {}): void {
  if (!target) throw new Error(`Nothing to press ${key} on`);
  target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...options }));
}

export function click(target: Element | null | undefined): void {
  if (!target) throw new Error('Nothing to click');
  (target as HTMLElement).click();
}

export function type(input: Element | null, value: string): void {
  if (!input) throw new Error('Nothing to type into');
  (input as HTMLInputElement).value = value;
  input.dispatchEvent(new Event('input', { bubbles: true }));
}

export const rowTitles = (root: HTMLElement): string[] => [...root.querySelectorAll('.tree [role="treeitem"]')].map((row) => row.getAttribute('aria-label') ?? '');
export const byLabel = (root: ParentNode, label: string): HTMLElement | null => [...root.querySelectorAll<HTMLElement>('[aria-label]')].find((el) => el.getAttribute('aria-label') === label) ?? null;
export const byText = (root: ParentNode, selector: string, text: string): HTMLElement | null => [...root.querySelectorAll<HTMLElement>(selector)].find((el) => el.textContent?.trim() === text) ?? null;
