/**
 * Undo toasts and short notices. An Undo toast stays for exactly as long as
 * the action can be undone (10 seconds, constitution 8) and shows the time
 * running out. Undo entries come from storage, so a toast also appears for
 * something done by a shortcut, and survives the panel being reopened.
 */
import { useEffect, useState } from 'preact/hooks';
import type { UndoInfo } from '../../bus/protocol';
import { UNDO_WINDOW_MS } from '../../core/model';
import { CloseIcon } from '../shared/icons';

export interface Notice {
  id: number;
  text: string;
  tone: 'info' | 'error';
}

export function Toasts({ undo, notices, onUndo, onDismissNotice }: { undo: UndoInfo[]; notices: Notice[]; onUndo(id: string): void; onDismissNotice(id: number): void }) {
  const [now, setNow] = useState(Date.now());
  const [hidden, setHidden] = useState<string[]>([]);
  const alive = undo.filter((entry) => entry.expiresAt > now && !hidden.includes(entry.id));

  useEffect(() => {
    if (undo.every((entry) => entry.expiresAt <= Date.now())) return;
    const timer = setInterval(() => setNow(Date.now()), 250);
    return () => clearInterval(timer);
  }, [undo]);

  const latest = alive[alive.length - 1];
  return (
    <div class="toasts">
      <div role="status" aria-live="polite" aria-atomic="true">
        {latest ? (
          <div class="toast" key={latest.id}>
            <span class="toast-text">{latest.label}</span>
            <button type="button" class="btn quiet toast-action" onClick={() => onUndo(latest.id)}>
              Undo
            </button>
            <button type="button" class="icon-btn" aria-label="Dismiss" onClick={() => setHidden((list) => [...list, latest.id])}>
              <CloseIcon />
            </button>
            <span class="toast-timer" aria-hidden="true" style={{ transform: `scaleX(${Math.max(0, Math.min(1, (latest.expiresAt - now) / UNDO_WINDOW_MS))})` }} />
          </div>
        ) : null}
      </div>
      <div role="alert" aria-live="assertive">
        {notices
          .filter((notice) => notice.tone === 'error')
          .map((notice) => (
            <NoticeToast key={notice.id} notice={notice} onDismiss={onDismissNotice} />
          ))}
      </div>
      <div role="status" aria-live="polite">
        {notices
          .filter((notice) => notice.tone === 'info')
          .map((notice) => (
            <NoticeToast key={notice.id} notice={notice} onDismiss={onDismissNotice} />
          ))}
      </div>
    </div>
  );
}

function NoticeToast({ notice, onDismiss }: { notice: Notice; onDismiss(id: number): void }) {
  useEffect(() => {
    const timer = setTimeout(() => onDismiss(notice.id), notice.tone === 'error' ? 8000 : 4000);
    return () => clearTimeout(timer);
  }, [notice, onDismiss]);
  return (
    <div class={`toast ${notice.tone}`}>
      <span class="toast-text">{notice.text}</span>
      <button type="button" class="icon-btn" aria-label="Dismiss" onClick={() => onDismiss(notice.id)}>
        <CloseIcon />
      </button>
    </div>
  );
}
