#!/usr/bin/env node
/**
 * The Lifeboat app, as far as the extension can tell: a native messaging host
 * that speaks version 1 of shared/schema/pairing-protocol.md. The end-to-end
 * tests register it in the test browser's profile (see harness.ts), so the
 * extension's real `connectNative('com.lifeboat.host')` starts this script.
 *
 * It behaves like the host and the app in one process:
 *   - answers `hello` with `welcome`, and, for an unknown token, says yes for
 *     its user and sends `pair.confirmed`;
 *   - answers `data.changed` with `data.replace` carrying the merged document
 *     (the extension's document, plus any edit the test has made "in the app");
 *   - writes every message it receives, with the time it arrived, to
 *     received.jsonl, and sends the extension whatever the test drops in
 *     outbox/, so the test can play the app's user;
 *   - exits when the test writes outbox/quit, which is the app being quit;
 *   - while the file `down` exists, is the host with no app behind it: it
 *     answers `hello` with `host.appNotRunning` and nothing else, as the real
 *     host does while it waits for the app's socket;
 *   - while the file `decline` exists, its user says no to pairing.
 */
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const dir = process.env.LIFEBOAT_FAKE_APP_DIR;
if (!dir) {
  console.error('LIFEBOAT_FAKE_APP_DIR is not set.');
  process.exit(2);
}
const outbox = join(dir, 'outbox');
mkdirSync(outbox, { recursive: true });
appendFileSync(join(dir, 'starts'), '.');

const LIMIT = 900_000;
const tokenFile = join(dir, 'token');
const knownToken = () => (existsSync(tokenFile) ? readFileSync(tokenFile, 'utf8') : null);

function write(message) {
  const body = Buffer.from(JSON.stringify(message), 'utf8');
  const head = Buffer.alloc(4);
  head.writeUInt32LE(body.length);
  process.stdout.write(Buffer.concat([head, body]));
}

/** Sends one message, in `data.chunk` slices when it is over the protocol's limit. */
function send(message) {
  const text = JSON.stringify(message);
  if (Buffer.byteLength(text) <= LIMIT) return write(message);
  const transfer = `${Date.now()}-${Math.random().toString(16).slice(2)}`;
  const slices = [];
  // Slices are cut by characters, small enough that even a slice of four-byte, escaped characters fits.
  for (let at = 0; at < text.length; at += 100_000) slices.push(text.slice(at, at + 100_000));
  slices.forEach((data, index) => write({ v: 1, type: 'data.chunk', payload: { transfer, index, count: slices.length, data } }));
}

const chunks = new Map();

function handle(message) {
  appendFileSync(join(dir, 'received.jsonl'), `${JSON.stringify({ at: Date.now(), message })}\n`);
  const payload = message.payload ?? {};
  switch (message.type) {
    case 'hello': {
      if (existsSync(join(dir, 'down'))) {
        send({ v: 1, type: 'host.appNotRunning' });
        return;
      }
      const paired = payload.token !== null && payload.token === knownToken();
      send({ v: 1, type: 'welcome', payload: { appVersion: '1.0.0', product: 'mac', paired, needsConfirmation: !paired } });
      if (!paired && existsSync(join(dir, 'decline'))) {
        setTimeout(() => send({ v: 1, type: 'pair.declined', payload: {} }), 30);
        return;
      }
      if (!paired) {
        // The app's user says yes.
        const token = Buffer.from(Array.from({ length: 32 }, () => Math.floor(Math.random() * 256))).toString('base64url');
        writeFileSync(tokenFile, token);
        setTimeout(() => send({ v: 1, type: 'pair.confirmed', payload: { token } }), 30);
      }
      return;
    }
    case 'data.changed':
      // The merge: this app holds nothing the extension lacks, so the merged result is the extension's document.
      writeFileSync(join(dir, 'document.json'), JSON.stringify(payload.document));
      send({ v: 1, type: 'data.replace', payload: { document: payload.document } });
      return;
    case 'data.chunk': {
      const parts = chunks.get(payload.transfer) ?? [];
      parts[payload.index] = payload.data;
      chunks.set(payload.transfer, parts);
      if (parts.filter((part) => part !== undefined).length === payload.count) {
        chunks.delete(payload.transfer);
        handle(JSON.parse(parts.join('')));
      }
      return;
    }
    default:
  }
}

let buffer = Buffer.alloc(0);
process.stdin.on('data', (data) => {
  buffer = Buffer.concat([buffer, data]);
  while (buffer.length >= 4) {
    const length = buffer.readUInt32LE(0);
    if (buffer.length < 4 + length) break;
    const text = buffer.subarray(4, 4 + length).toString('utf8');
    buffer = buffer.subarray(4 + length);
    try {
      handle(JSON.parse(text));
    } catch (error) {
      appendFileSync(join(dir, 'errors.log'), `${String(error)}\n`);
    }
  }
});
// The browser closed the port (the extension disconnected, or the browser quit): the host exits.
process.stdin.on('end', () => process.exit(0));

setInterval(() => {
  for (const name of readdirSync(outbox).sort()) {
    const path = join(outbox, name);
    if (name === 'quit') {
      rmSync(path, { force: true });
      process.exit(0);
    }
    if (!name.endsWith('.json')) continue;
    const message = JSON.parse(readFileSync(path, 'utf8'));
    rmSync(path, { force: true });
    send(message);
  }
}, 15);
