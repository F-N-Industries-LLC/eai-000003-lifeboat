/**
 * The message bus between the service worker, the extension's pages (side
 * panel, command bar, mini window) and content scripts.
 *
 *   request(type, payload)   page or content script → service worker, with a typed answer
 *   handle(handlers)         service worker: answers requests
 *   emit(type, payload)      anyone → every extension page
 *   emitToTab(tabId, …)      service worker → the content scripts of one tab
 *   on(type, listener)       pages and content scripts: hear events
 *
 * All data changes happen in the service worker, so there is one writer; pages
 * read storage directly and ask the worker for everything else.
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
let listening = false;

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
  if (listening) return;
  listening = true;
  chrome.runtime.onMessage.addListener((message: unknown, sender, sendResponse) => {
    if (!isEnvelope(message) || message.kind !== 'request') return false;
    // Only our own pages and content scripts may ask.
    if (sender.id !== undefined && sender.id !== chrome.runtime.id) return false;
    if (!handlers.has(message.type)) return false;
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
  listening = false;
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

/** Hears an event. Returns a function that stops listening. */
export function on<K extends EventType>(type: K, listener: (payload: Events[K]) => void): () => void {
  const wrapped = (message: unknown): undefined => {
    if (isEnvelope(message) && message.kind === 'event' && message.type === type) listener(message.payload as Events[K]);
    return undefined;
  };
  chrome.runtime.onMessage.addListener(wrapped);
  return () => chrome.runtime.onMessage.removeListener(wrapped);
}

export type { Events, Requests } from './protocol';
