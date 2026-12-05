/**
 * The small copy window, used by the copy quick keys when the text cannot be
 * written from the page itself. A service worker has no clipboard. This page
 * copies at once when the browser allows it (the user gave Lifeboat leave to
 * copy), and otherwise on one press of Return or one click, which is the key
 * press in this page that the browser asks for.
 */
import type { Handoff } from '../../background/panel';
import { loadDocument } from '../../storage/store';
import { settingValue } from '../../core/model';
import { KEYS } from '../../storage/keys';
import { applyTheme } from '../shared/hooks';
import '../shared/theme.css';
import './copy.css';

function copyByCommand(text: string): boolean {
  const area = document.createElement('textarea');
  area.value = text;
  area.setAttribute('aria-hidden', 'true');
  area.style.cssText = 'position: fixed; left: -9999px; top: 0;';
  document.body.append(area);
  area.select();
  try {
    return document.execCommand('copy');
  } catch {
    return false;
  } finally {
    area.remove();
  }
}

async function copy(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return copyByCommand(text);
  }
}

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  void loadDocument().then((doc) => applyTheme(settingValue(doc.settings, 'appearance')));

  const found = await chrome.storage.session.get(KEYS.handoff).catch(() => ({}) as Record<string, unknown>);
  const handoff = (found[KEYS.handoff] as Handoff | undefined) ?? {};
  const waiting = handoff.copy;

  const box = document.createElement('div');
  box.className = 'copy';
  const status = document.createElement('p');
  status.className = 'copy-status';
  status.setAttribute('role', 'status');
  const preview = document.createElement('p');
  preview.className = 'copy-text';
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'btn primary';
  button.textContent = 'Copy';
  button.hidden = true;
  box.append(status, preview, button);
  root.append(box);

  if (!waiting) {
    status.textContent = 'Nothing to copy.';
    setTimeout(() => window.close(), 1200);
    return;
  }
  preview.textContent = waiting.text;

  const finish = async (): Promise<void> => {
    status.textContent = waiting.label;
    box.classList.add('done');
    button.hidden = true;
    // The text has been handed over; it does not stay in storage.
    const { copy: _spent, ...rest } = handoff;
    await chrome.storage.session.set({ [KEYS.handoff]: rest }).catch(() => undefined);
    setTimeout(() => window.close(), 700);
  };

  if (await copy(waiting.text)) {
    await finish();
    return;
  }
  // The browser wants a key press or click in this window first.
  status.textContent = 'Press Return to copy';
  button.hidden = false;
  button.focus();
  const act = async (): Promise<void> => {
    if (await copy(waiting.text)) await finish();
    else status.textContent = 'The browser did not allow copying. Select the text below and copy it yourself.';
  };
  button.addEventListener('click', () => void act());
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && event.target !== button) void act();
    else if (event.key === 'Escape') window.close();
  });
}

void start();
