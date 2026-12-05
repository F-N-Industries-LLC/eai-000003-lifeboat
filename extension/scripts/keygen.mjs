// Gives the unpacked extension a stable id.
//
// Chrome derives an extension's id from the public key in its manifest. This
// script makes an RSA key pair once: the private key stays on this machine in
// keys/ (ignored by git), the public key goes into src/manifest-key.json (kept
// in the repository), and the id that follows from it is written to
// shared/schema/extension-id.json, where the desktop apps read it for the
// native messaging host manifest (shared/schema/pairing-protocol.md).
//
// Run again and nothing changes. Pass --force to make a new pair and a new id.
import { createHash, createPublicKey, generateKeyPairSync } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const privatePath = resolve(root, 'keys/lifeboat-extension.pem');
const publicPath = resolve(root, 'src/manifest-key.json');
const idPath = resolve(root, '../shared/schema/extension-id.json');
const force = process.argv.includes('--force');

/** The id Chrome gives an extension with this public key: SHA-256 of the key, first 16 bytes, written with the letters a to p. */
export function extensionId(publicKeyBase64) {
  const digest = createHash('sha256').update(Buffer.from(publicKeyBase64, 'base64')).digest();
  return [...digest.subarray(0, 16)].map((byte) => String.fromCharCode(97 + (byte >> 4)) + String.fromCharCode(97 + (byte & 15))).join('');
}

function main() {
  let key;
  if (!force && existsSync(publicPath)) {
    key = JSON.parse(readFileSync(publicPath, 'utf8')).key;
    console.log('Keeping the existing public key in src/manifest-key.json.');
  } else if (!force && existsSync(privatePath)) {
    key = createPublicKey(readFileSync(privatePath)).export({ type: 'spki', format: 'der' }).toString('base64');
    console.log('Derived the public key from keys/lifeboat-extension.pem.');
  } else {
    const pair = generateKeyPairSync('rsa', { modulusLength: 2048 });
    mkdirSync(dirname(privatePath), { recursive: true });
    writeFileSync(privatePath, pair.privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600 });
    key = pair.publicKey.export({ type: 'spki', format: 'der' }).toString('base64');
    console.log('Made a new key pair. The private key is in keys/ and must never be committed.');
  }
  const id = extensionId(key);
  writeFileSync(publicPath, `${JSON.stringify({ key }, null, 2)}\n`);

  const ids = existsSync(idPath) ? JSON.parse(readFileSync(idPath, 'utf8')) : {};
  ids.chrome = id;
  mkdirSync(dirname(idPath), { recursive: true });
  writeFileSync(idPath, `${JSON.stringify(ids, null, 2)}\n`);
  console.log(`Extension id: ${id}`);
  console.log(`Written to ${idPath}`);
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main();
