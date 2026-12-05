/**
 * The empty mini window: one field that takes an address or a search
 * (F5 requirement 5). The page it goes to replaces this one, in the same
 * window, so the mini window stays a mini window.
 */
import { loadDocument } from '../../storage/store';
import { settingValue } from '../../core/model';
import { addressFromInput, searchUrl } from '../../core/url';
import { applyTheme } from '../shared/hooks';
import '../shared/theme.css';
import './mini.css';

async function start(): Promise<void> {
  const root = document.getElementById('app');
  if (!root) return;
  const doc = await loadDocument();
  applyTheme(settingValue(doc.settings, 'appearance'));

  const form = document.createElement('form');
  form.className = 'mini';
  form.setAttribute('role', 'search');

  const mark = document.createElement('img');
  mark.className = 'mini-mark';
  mark.src = 'icons/icon-128.png';
  mark.alt = '';
  mark.width = 56;
  mark.height = 56;

  const title = document.createElement('h1');
  title.textContent = 'Mini window';

  const input = document.createElement('input');
  input.className = 'field mini-field';
  input.type = 'text';
  input.placeholder = 'Search, or type an address';
  input.autocomplete = 'off';
  input.spellcheck = false;
  input.setAttribute('aria-label', 'Search, or type an address');

  const hint = document.createElement('p');
  hint.className = 'mini-hint';
  hint.textContent = 'For a quick look. This window is not part of any Space; when you want to keep the page, choose “Open in Space” from the right-click menu or the command bar.';

  form.append(mark, title, input, hint);
  form.addEventListener('submit', (event) => {
    event.preventDefault();
    const typed = input.value.trim();
    if (!typed) return;
    location.assign(addressFromInput(typed) ?? searchUrl(settingValue(doc.settings, 'searchEngine'), typed));
  });
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !input.value) window.close();
  });
  root.append(form);
  input.focus();
}

void start();
