/**
 * The message bus between the service worker, the extension's pages (side
 * panel, command bar, mini window) and content scripts.
 *
 *   request(type, payload)   page or content script → service worker, with a typed answer
 *   handle(handlers)         service worker: answers requests from the extension's own pages only
 *   handleFromContent(…)     service worker: the few harmless requests a content script may make too
 *   emit(type, payload)      anyone → every extension page
 *   emitToTab(tabId, …)      service worker → the content scripts of one tab
 *   on(type, listener)       pages and content scripts: hear events
 *
 * All data changes happen in the service worker, so there is one writer; pages
 * read storage directly and ask the worker for everything else.
 *
 * Who may ask (build document X9.9). A content script runs inside a web page,
 * so it is the least trusted code Lifeboat has: if the page's process is taken
 * over, whatever a content script may ask for, the attacker may ask for. So
 * every handler is privileged unless it is registered with
 * `handleFromContent`: a privileged request is answered only when it comes
 * from one of the extension's own pages (the side panel, the command bar, the
 * mini window, the picker), and a content script that sends one is refused
 * with `forbidden` before the handler is looked at. Events are heard only
 * from the extension itself, never from a content script.
 */
import { isLifeboatError, LifeboatError } from '../core/errors';
import type {
  EventEnvelope,
  Events,
  EventType,
  RequestEnvelope,
  RequestPayload,
  RequestResult,
  RequestType,
  ResponseEnvelope,
} from './protocol';

export type Handler<K extends RequestType> = (payload: RequestPayload<K>, sender: chrome.runtime.MessageSender) => RequestResult<K> | Promise<RequestResult<K>>;
export type Handlers = { [K in RequestType]?: Handler<K> };

function isEnvelope(message: unknown): message is RequestEnvelope | EventEnvelope {
  return typeof message === 'object' && message !== null && (message as { lifeboat?: unknown }).lifeboat === 1;
}

// ───────────────────────────── who is asking ─────────────────────────────

/**
 * Where a message came from:
 *   page     one of the extension's own pages, or its service worker
 *   content  a content script of ours, running inside a web page
 *   foreign  another extension, or anything else: never answered
 */
export type SenderKind = 'page' | 'content' | 'foreign';

/**
 * Works out who sent a message from what the browser says about the sender,
 * which a web page cannot forge. A sender is one of our own pages only when
 * the browser reports an address inside this extension for it; anything else
 * that carries our id is treated as a content script, the least trusted kind.
 */
export function senderKind(sender: chrome.runtime.MessageSender | undefined): SenderKind {
  if (!sender) return 'foreign';
  if (sender.id !== undefined && sender.id !== chrome.runtime.id) return 'foreign';
  const base = chrome.runtime.getURL('');
  const ownOrigin = base.replace(/\/$/, '');
  const origin = (sender as { origin?: string }).origin;
  if (origin !== undefined && origin !== ownOrigin) return 'content';
  if (sender.url !== undefined) return sender.url.startsWith(base) ? 'page' : 'content';
  // No address at all: only the extension's own origin vouches for it.
  return origin === ownOrigin ? 'page' : 'content';
}

/** True when a request came from one of the extension's own pages (or from the worker's own code). */
export function fromOwnPage(sender: chrome.runtime.MessageSender | undefined): boolean {
  // `dispatch` inside the worker passes an empty sender: the worker asking itself.
  if (sender && Object.keys(sender).length === 0) return true;
  return senderKind(sender) === 'page';
}

export const FORBIDDEN_MESSAGE = 'That can only be asked for from Lifeboat’s own pages.';

// ───────────────────────────── requests ─────────────────────────────

/** Asks the service worker to do something. Rejects with a LifeboatError when it refuses. */
export async function request<K extends RequestType>(type: K, payload: RequestPayload<K>): Promise<RequestResult<K>> {
  const envelope: RequestEnvelope = { lifeboat: 1, kind: 'request', type, payload };
  const response = (await chrome.runtime.sendMessage(envelope)) as ResponseEnvelope | undefined;
  if (!response) throw new LifeboatError('noAnswer', 'Lifeboat is restarting. Try again in a moment.');
  if (!response.ok) throw new LifeboatError(response.error.code, response.error.message);
  return response.data as RequestResult<K>;
}

const handlers = new Map<string, Handler<RequestType>>();
/** The requests a content script may make: the allow-list of build document X9.9. */
const contentAllowed = new Set<string>();
let listening = false;
let refusalObserver: ((type: string) => void) | null = null;

/**
 * Hears every request refused because a content script sent it. The worker
 * uses this to note the refusal in the diagnostics log (the request type only,
 * never the page's address).
 */
export function onRefused(observer: ((type: string) => void) | null): void {
  refusalObserver = observer;
}

/** Carries out a request in this context. The worker's own code calls this instead of messaging itself. */
export async function dispatch<K extends RequestType>(type: K, payload: RequestPayload<K>, sender: chrome.runtime.MessageSender = {}): Promise<RequestResult<K>> {
  const handler = handlers.get(type) as Handler<K> | undefined;
  if (!handler) throw new LifeboatError('unknownRequest', `Nothing handles "${type}".`);
  return handler(payload, sender);
}

function toResponse(error: unknown): ResponseEnvelope {
  if (isLifeboatError(error)) return { ok: false, error: { code: error.code, message: error.message } };
  console.error('[lifeboat]', error);
  return { ok: false, error: { code: 'internal', message: 'Something went wrong. Nothing was changed.' } };
}

/**
 * Registers request handlers. Called at the top level of the service worker,
 * so the listener exists before the event that woke the worker is delivered.
 */
export function handle(map: Handlers): void {
  for (const [type, handler] of Object.entries(map)) {
    if (handlers.has(type)) throw new Error(`"${type}" already has a handler`);
    handlers.set(type, handler as Handler<RequestType>);
  }
  listen();
}

/**
 * Registers handlers that a content script may reach as well as a page. Keep
 * this list short and harmless: each handler must act only on the sender's own
 * tab or site (taken from `sender`, never from the payload) and must give a
 * page nothing it does not already have.
 */
export function handleFromContent(map: Handlers): void {
  for (const type of Object.keys(map)) contentAllowed.add(type);
  handle(map);
}

/** The request types a content script may send, sorted. For settings, and for the tests that pin the list. */
export function contentRequestTypes(): string[] {
  return [...contentAllowed].sort();
}

/** Every request type that has a handler, sorted. */
export function handledRequestTypes(): string[] {
  return [...handlers.keys()].sort();
}

function listen(): void {
  if (listening) return;
  listening = true;
  chrome.runtime.onMessage.addListener((message: unknown, sender, sendResponse) => {
    if (!isEnvelope(message) || message.kind !== 'request') return false;
    const kind = senderKind(sender);
    // Another extension, or a page that is not ours: no answer at all.
    if (kind === 'foreign') return false;
    if (!handlers.has(message.type)) return false;
    if (kind === 'content' && !contentAllowed.has(message.type)) {
      sendResponse({ ok: false, error: { code: 'forbidden', message: FORBIDDEN_MESSAGE } } satisfies ResponseEnvelope);
      try {
        refusalObserver?.(message.type);
      } catch {
        // Noting a refusal must never turn into an answer.
      }
      return false;
    }
    dispatch(message.type as RequestType, message.payload as never, sender).then(
      (data) => sendResponse({ ok: true, data } satisfies ResponseEnvelope),
      (error: unknown) => sendResponse(toResponse(error)),
    );
    return true;
  });
}

/** For tests: forgets every handler. */
export function resetBus(): void {
  handlers.clear();
  contentAllowed.clear();
  listening = false;
  refusalObserver = null;
}

// ───────────────────────────── events ─────────────────────────────

/** Tells every open extension page. Nobody listening is fine. */
export function emit<K extends EventType>(type: K, payload: Events[K]): void {
  const envelope: EventEnvelope = { lifeboat: 1, kind: 'event', type, payload };
  try {
    void Promise.resolve(chrome.runtime.sendMessage(envelope)).catch(() => undefined);
  } catch {
    // No page is open to hear it.
  }
}

/** Tells the content scripts of one tab. */
export function emitToTab<K extends EventType>(tabId: number, type: K, payload: Events[K]): void {
  const envelope: EventEnvelope = { lifeboat: 1, kind: 'event', type, payload };
  try {
    void Promise.resolve(chrome.tabs.sendMessage(tabId, envelope)).catch(() => undefined);
  } catch {
    // The tab has no content script of ours.
  }
}

function trustedEventSender(sender: chrome.runtime.MessageSender | undefined): boolean {
  if (!sender) return true; // A browser that reports no sender for its own messages.
  const kind = senderKind(sender);
  if (kind === 'page') return true;
  if (kind === 'foreign') return false;
  // The service worker in a browser that gives it no address: it is never in a tab or a frame.
  return sender.url === undefined && (sender as { origin?: string }).origin === undefined && sender.tab === undefined && sender.frameId === undefined;
}

/** Hears an event. Returns a function that stops listening. */
export function on<K extends EventType>(type: K, listener: (payload: Events[K]) => void): () => void {
  const wrapped = (message: unknown, sender?: chrome.runtime.MessageSender): undefined => {
    if (!isEnvelope(message) || message.kind !== 'event' || message.type !== type) return undefined;
    // Events come from the worker or from a page of ours. A content script has no business sending one.
    if (!trustedEventSender(sender)) return undefined;
    listener(message.payload as Events[K]);
    return undefined;
  };
  chrome.runtime.onMessage.addListener(wrapped);
  return () => chrome.runtime.onMessage.removeListener(wrapped);
}

export type { Events, Requests } from './protocol';
