/** Messages as Lifeboat's content scripts send them, for tests that play the page's part. */
import type { RequestPayload, RequestResult, RequestType } from '../../src/bus/protocol';
import type { FakeBrowser } from './fake-chrome';

interface Answer<T> {
  ok: boolean;
  data?: T;
  error?: { code: string; message: string };
}

/** Sends a bus request from a tab's content script and returns what the worker answered. */
export async function fromTab<K extends RequestType>(fake: FakeBrowser, tabId: number, type: K, payload: RequestPayload<K>): Promise<RequestResult<K>> {
  const answer = (await fake.sendFromTab(tabId, { lifeboat: 1, kind: 'request', type, payload })) as Answer<RequestResult<K>> | undefined;
  if (!answer) throw new Error(`Nothing answered "${type}"`);
  if (!answer.ok) throw new Error(`${answer.error?.code}: ${answer.error?.message}`);
  return answer.data as RequestResult<K>;
}
