// Browser-side Noise_XX_25519_ChaChaPoly_BLAKE2s session for ecosys /web.
//
// This module mirrors the shared Rust core (core/src/noise.rs, session.rs,
// pairing.rs, frame.rs, ble_fragment.rs and message.rs) for the operations the
// browser needs. Cryptographic primitives come from audited @noble libraries;
// no primitive is implemented here. The Noise protocol state machine, HKDF
// wiring and ecosys framing follow the documented ecosys/1 protocol exactly and
// are cross-checked against an independent Noise implementation in the tests.
//
// Fail-closed rules: no plaintext application fallback exists, non-empty
// handshake payloads are rejected, malformed fragments/lengths and any
// decryption or envelope validation error permanently close the session.

import { x25519, ed25519 } from '@noble/curves/ed25519.js';
import { chacha20poly1305 } from '@noble/ciphers/chacha.js';
import { blake2s, blake2b } from '@noble/hashes/blake2.js';
import { sha256 } from '@noble/hashes/sha2.js';
import { randomBytes, bytesToHex, hexToBytes, utf8ToBytes } from '@noble/hashes/utils.js';

export const PROTOCOL_V1 = 'ecosys/1';
export const PROJECT_PUBLIC_KEY_HEX = '34bac4f74c176229ed8fa8bab42838301bf59700483b8cfd123b1ebe02ab6d4d';
export const FILE_SIGNATURE_DOMAIN = 'ecosys/file-sha256/1';
export const BUILD_ATTESTATION_DOMAIN = 'ecosys/build-attestation/1';
export const DEVICE_SIGNING_KEY_DOMAIN = 'ecosys/device-signing-key/1';
export const DEVICE_ANNOUNCE_DOMAIN = 'ecosys/device-announce/1';
export const DEVICE_SIGNING_KEY_MAX_HEX = 64;
export const PROTOCOL_NAME = 'Noise_XX_25519_ChaChaPoly_BLAKE2s';
export const SAS_INFO = 'ecosys/sas/1';
export const SERVICE_UUID = '6e6f4d4f-0002-4d4f-4d4f-45434f595300';
export const ECOSYS_SERVICE_UUID_BYTES = hexToBytes('6e6f4d4f00024d4f4d4f45434f595300');

export const MAX_MESSAGE_SIZE = 65535;
export const MAX_HANDSHAKE_MESSAGE = 65535;
export const MAX_ENVELOPE_BYTES = 60 * 1024;
export const MAX_IDENTIFIER_BYTES = 128;
export const MAX_TEXT_BYTES = 16 * 1024;
export const MAX_DEVICE_NAME_BYTES = 64;
export const MAX_FILE_BYTES = 100 * 1024 * 1024;
export const MAX_FILE_CHUNK_BYTES = 32 * 1024;
export const MAX_FILE_CHUNKS = 3200;
export const MAX_FILE_NAME_BYTES = 255;
export const MAX_RECENT_MESSAGE_IDS = 4096;
export const MAX_BLE_FRAME_BYTES = 65535;
export const MIN_BLE_PACKET_BYTES = 4;
export const MAX_BLE_PACKET_BYTES = 4096;
export const FILE_ERROR_CODES = Object.freeze([
  'busy', 'declined', 'cancelled', 'no_space', 'io_failure', 'invalid_transfer',
  'invalid_chunk', 'hash_mismatch', 'size_mismatch', 'timeout', 'protocol_error', 'unsupported',
]);

const HASHLEN = 32;
const TAGLEN = 16;
const HMAC_BLOCK = 64;
const MAX_NONCE = (1n << 64n) - 1n;
const PROLOGUE = concat(utf8ToBytes('ecosys/1'), ECOSYS_SERVICE_UUID_BYTES);

export class NoiseError extends Error {
  constructor(message, code = 'noise_error') {
    super(message);
    this.name = 'NoiseError';
    this.code = code;
  }
}

const subtleCrypto = typeof globalThis !== 'undefined' ? globalThis.crypto : undefined;

export function randomBytes32() {
  if (!subtleCrypto || typeof subtleCrypto.getRandomValues !== 'function') {
    throw new NoiseError('Secure random source is not available.', 'no_secure_random');
  }
  return randomBytes(32);
}

export function randomId(prefix = '') {
  const hex = bytesToHex(randomBytes(16));
  return prefix ? `${prefix}${prefix.endsWith('-') ? '' : '-'}${hex}` : hex;
}

export function concat(...arrays) {
  let length = 0;
  for (const array of arrays) length += array.length;
  const out = new Uint8Array(length);
  let offset = 0;
  for (const array of arrays) {
    out.set(array, offset);
    offset += array.length;
  }
  return out;
}

function equalBytes(a, b) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

function wipe(...arrays) {
  for (const array of arrays) {
    if (array instanceof Uint8Array) array.fill(0);
  }
}

function readU32BE(bytes, offset = 0) {
  return ((bytes[offset] << 24) >>> 0) + (bytes[offset + 1] << 16) + (bytes[offset + 2] << 8) + bytes[offset + 3];
}

function writeU16BE(value) {
  if (!Number.isInteger(value) || value < 0 || value > 0xffff) {
    throw new NoiseError('Invalid frame length.', 'invalid_frame');
  }
  return new Uint8Array([(value >>> 8) & 0xff, value & 0xff]);
}

function hex32(key) {
  if (!(key instanceof Uint8Array) || key.length !== 32) {
    throw new NoiseError('Expected a 32-byte key.', 'invalid_key');
  }
  return key;
}

// ---------------------------------------------------------------------------
// Keys, device IDs and SAS derivation
// ---------------------------------------------------------------------------

export function generateStaticKeypair() {
  const privateKey = randomBytes32();
  const publicKey = x25519.getPublicKey(privateKey);
  return { privateKey, publicKey };
}

export function derivePublicKey(privateKey) {
  return x25519.getPublicKey(hex32(privateKey));
}

/** `noise-` + lowercase hex BLAKE2b-256 of the 32-byte Noise static public key. */
export function deviceIdFromStaticKey(publicKey) {
  hex32(publicKey);
  return `noise-${bytesToHex(blake2b(publicKey, { dkLen: 32 }))}`;
}

// RFC 2104 HMAC with BLAKE2s-256 (64-byte block, 32-byte digest), matching
// core/src/pairing.rs. The blake2 crate does not expose BLAKE2s through the
// generic hmac traits, so the Rust core uses the same small construction.
function hmacBlake2s(key, ...parts) {
  const keyBlock = new Uint8Array(HMAC_BLOCK);
  if (key.length > HMAC_BLOCK) {
    keyBlock.set(blake2s(key), 0);
  } else {
    keyBlock.set(key, 0);
  }
  const innerPad = new Uint8Array(HMAC_BLOCK);
  const outerPad = new Uint8Array(HMAC_BLOCK);
  for (let i = 0; i < HMAC_BLOCK; i++) {
    innerPad[i] = 0x36 ^ keyBlock[i];
    outerPad[i] = 0x5c ^ keyBlock[i];
  }
  const inner = blake2s(concat(innerPad, ...parts));
  const outer = blake2s(concat(outerPad, inner));
  wipe(keyBlock, innerPad, outerPad, inner);
  return outer;
}

/** HKDF-BLAKE2s-256 (RFC 5869) yielding two 32-byte keys. */
function hkdf2(chainingKey, ikm) {
  const tempKey = hmacBlake2s(chainingKey, ikm);
  const out1 = hmacBlake2s(tempKey, new Uint8Array([1]));
  const out2 = hmacBlake2s(tempKey, out1, new Uint8Array([2]));
  wipe(tempKey);
  return [out1, out2];
}

/** Derive the numeric SAS (0..99999999) from the Noise handshake hash. */
export function deriveSasValue(handshakeHash) {
  if (!(handshakeHash instanceof Uint8Array) || handshakeHash.length !== HASHLEN) {
    throw new NoiseError('Invalid handshake hash.', 'invalid_state');
  }
  const zeroSalt = new Uint8Array(HASHLEN);
  const prk = hmacBlake2s(zeroSalt, handshakeHash);
  const block = hmacBlake2s(prk, utf8ToBytes(SAS_INFO), new Uint8Array([1]));
  const value = readU32BE(block, 0) % 100000000;
  wipe(prk, block);
  return value;
}

export function formatSas(value) {
  const text = String(value).padStart(8, '0');
  return `${text.slice(0, 4)} ${text.slice(4)}`;
}

export function deriveSasDisplay(handshakeHash) {
  return formatSas(deriveSasValue(handshakeHash));
}

// ---------------------------------------------------------------------------
// CipherState / SymmetricState / Noise XX handshake
// ---------------------------------------------------------------------------

function encodeNonce(counter) {
  const nonce = new Uint8Array(12);
  const view = new DataView(nonce.buffer);
  view.setBigUint64(4, counter, true);
  return nonce;
}

class CipherState {
  constructor(key = null) {
    this.key = key ? new Uint8Array(key) : null;
    this.nonce = 0n;
  }

  hasKey() {
    return this.key !== null;
  }

  initializeKey(key) {
    if (this.key) wipe(this.key);
    this.key = new Uint8Array(key);
    this.nonce = 0n;
  }

  encryptWithAd(ad, plaintext) {
    if (!this.key) return plaintext.slice();
    if (this.nonce > MAX_NONCE) throw new NoiseError('Nonce exhausted.', 'nonce_exhausted');
    const ciphertext = chacha20poly1305(this.key, encodeNonce(this.nonce), ad).encrypt(plaintext);
    this.nonce += 1n;
    return ciphertext;
  }

  decryptWithAd(ad, ciphertext) {
    if (!this.key) return ciphertext.slice();
    if (this.nonce > MAX_NONCE) throw new NoiseError('Nonce exhausted.', 'nonce_exhausted');
    if (ciphertext.length < TAGLEN) throw new NoiseError('Ciphertext is too short.', 'decrypt_failed');
    const plaintext = chacha20poly1305(this.key, encodeNonce(this.nonce), ad).decrypt(ciphertext);
    this.nonce += 1n;
    return plaintext;
  }

  clear() {
    if (this.key) wipe(this.key);
    this.key = null;
    this.nonce = 0n;
  }
}

class SymmetricState {
  constructor(protocolName) {
    const name = utf8ToBytes(protocolName);
    this.h = new Uint8Array(HASHLEN);
    if (name.length <= HASHLEN) {
      this.h.set(name, 0);
    } else {
      this.h.set(blake2s(name), 0);
    }
    this.ck = this.h.slice();
    this.cipher = new CipherState();
  }

  mixKey(inputKeyMaterial) {
    const [chainingKey, tempKey] = hkdf2(this.ck, inputKeyMaterial);
    wipe(this.ck);
    this.ck = chainingKey;
    this.cipher.initializeKey(tempKey);
    wipe(tempKey);
  }

  mixHash(data) {
    const next = blake2s(concat(this.h, data));
    wipe(this.h);
    this.h = next;
  }

  encryptAndHash(plaintext) {
    const ciphertext = this.cipher.encryptWithAd(this.h, plaintext);
    this.mixHash(ciphertext);
    return ciphertext;
  }

  decryptAndHash(ciphertext) {
    const plaintext = this.cipher.decryptWithAd(this.h, ciphertext);
    this.mixHash(ciphertext);
    return plaintext;
  }

  split() {
    const [k1, k2] = hkdf2(this.ck, new Uint8Array(0));
    return [k1, k2];
  }

  clear() {
    wipe(this.h, this.ck);
    this.cipher.clear();
  }
}

class Reader {
  constructor(buffer) {
    this.buffer = buffer;
    this.offset = 0;
  }

  take(count) {
    if (this.offset + count > this.buffer.length) {
      throw new NoiseError('Handshake message is truncated.', 'invalid_handshake');
    }
    const out = this.buffer.subarray(this.offset, this.offset + count);
    this.offset += count;
    return out;
  }

  rest() {
    return this.take(this.buffer.length - this.offset);
  }
}

function dh(privateKey, publicKey) {
  try {
    return x25519.getSharedSecret(privateKey, publicKey);
  } catch {
    throw new NoiseError('X25519 key agreement failed.', 'invalid_handshake');
  }
}

/**
 * Noise XX handshake (initiator or responder), identical to the Rust core:
 * prologue = "ecosys/1" || 16-byte service UUID, empty handshake payloads.
 */
export class NoiseHandshake {
  constructor(role, localStaticPrivateKey) {
    if (role !== 'initiator' && role !== 'responder') {
      throw new NoiseError('Unknown Noise role.', 'invalid_state');
    }
    this.role = role;
    this.failed = false;
    this.finished = false;
    this.step = 0; // number of handshake messages written or read
    this.localStaticPrivateKey = new Uint8Array(hex32(localStaticPrivateKey));
    this.localStaticPublicKey = x25519.getPublicKey(this.localStaticPrivateKey);
    this.ephemeralPrivateKey = null;
    this.remoteEphemeralPublicKey = null;
    this.remoteStaticKey = null;
    this.symmetric = new SymmetricState(PROTOCOL_NAME);
    this.symmetric.mixHash(PROLOGUE);
  }

  _fail() {
    this.failed = true;
    this.finished = false;
    this.close();
  }

  _expectWritingStep() {
    if (this.failed) throw new NoiseError('Noise handshake is closed.', 'handshake_closed');
    if (this.finished) throw new NoiseError('Noise handshake is already finished.', 'handshake_closed');
    const allowed = this.role === 'initiator' ? [0, 2] : [1];
    if (!allowed.includes(this.step)) {
      throw new NoiseError('Unexpected Noise handshake step.', 'invalid_handshake');
    }
  }

  _expectReadingStep() {
    if (this.failed) throw new NoiseError('Noise handshake is closed.', 'handshake_closed');
    if (this.finished) throw new NoiseError('Noise handshake is already finished.', 'handshake_closed');
    const allowed = this.role === 'initiator' ? [1] : [0, 2];
    if (!allowed.includes(this.step)) {
      throw new NoiseError('Unexpected Noise handshake step.', 'invalid_handshake');
    }
  }

  /** Write the next handshake message (always an empty payload). */
  writeMessage() {
    try {
      this._expectWritingStep();
      const s = this.symmetric;
      const parts = [];
      if (this.role === 'initiator' && this.step === 0) {
        // -> e
        this.ephemeralPrivateKey = randomBytes32();
        const ePublic = x25519.getPublicKey(this.ephemeralPrivateKey);
        parts.push(ePublic);
        s.mixHash(ePublic);
        parts.push(s.encryptAndHash(new Uint8Array(0)));
        this.step = 1;
      } else if (this.role === 'responder' && this.step === 1) {
        // <- e, ee, s, es
        this.ephemeralPrivateKey = randomBytes32();
        const ePublic = x25519.getPublicKey(this.ephemeralPrivateKey);
        parts.push(ePublic);
        s.mixHash(ePublic);
        s.mixKey(dh(this.ephemeralPrivateKey, this.remoteEphemeralPublicKey));
        parts.push(s.encryptAndHash(this.localStaticPublicKey));
        s.mixKey(dh(this.localStaticPrivateKey, this.remoteEphemeralPublicKey));
        parts.push(s.encryptAndHash(new Uint8Array(0)));
        this.step = 2;
      } else if (this.role === 'initiator' && this.step === 2) {
        // -> s, se
        parts.push(s.encryptAndHash(this.localStaticPublicKey));
        s.mixKey(dh(this.localStaticPrivateKey, this.remoteEphemeralPublicKey));
        parts.push(s.encryptAndHash(new Uint8Array(0)));
        this.step = 3;
        this.finished = true;
      } else {
        throw new NoiseError('Unexpected Noise handshake step.', 'invalid_handshake');
      }
      const message = concat(...parts);
      if (message.length === 0 || message.length > MAX_HANDSHAKE_MESSAGE) {
        throw new NoiseError('Invalid handshake message length.', 'invalid_handshake');
      }
      return message;
    } catch (error) {
      this._fail();
      throw error instanceof NoiseError
        ? error
        : new NoiseError(`Noise handshake failed: ${error.message}`, error.code || 'invalid_handshake');
    }
  }

  /** Read one handshake message. Only empty handshake payloads are accepted. */
  readMessage(message) {
    try {
      this._expectReadingStep();
      if (!(message instanceof Uint8Array) || message.length === 0 || message.length > MAX_HANDSHAKE_MESSAGE) {
        throw new NoiseError('Invalid handshake message length.', 'invalid_handshake');
      }
      const reader = new Reader(message);
      const s = this.symmetric;
      let payload;
      if (this.role === 'initiator' && this.step === 1) {
        // Initiator receives responder message 2: e, ee, s, es, payload.
        if (message.length !== 32 + 48 + 16) {
          throw new NoiseError('Invalid responder handshake length.', 'invalid_handshake');
        }
        const remoteE = reader.take(32).slice();
        this.remoteEphemeralPublicKey = remoteE;
        s.mixHash(remoteE);
        s.mixKey(dh(this.ephemeralPrivateKey, remoteE));
        this.remoteStaticKey = s.decryptAndHash(reader.take(48)).slice();
        s.mixKey(dh(this.ephemeralPrivateKey, this.remoteStaticKey));
        payload = s.decryptAndHash(reader.rest());
        this.step = 2;
      } else if (this.role === 'responder' && this.step === 0) {
        // Responder receives initiator message 1: e.
        if (message.length !== 32) {
          throw new NoiseError('Invalid initiator handshake length.', 'invalid_handshake');
        }
        const remoteE = reader.take(32).slice();
        this.remoteEphemeralPublicKey = remoteE;
        s.mixHash(remoteE);
        // Message 1 has no payload token, but Noise still hashes the empty
        // encrypted payload (EncryptAndHash of an empty plaintext).
        payload = s.decryptAndHash(reader.rest());
        this.step = 1;
      } else if (this.role === 'responder' && this.step === 2) {
        // Responder receives initiator message 3: s, se, payload.
        if (message.length !== 48 + 16) {
          throw new NoiseError('Invalid final handshake length.', 'invalid_handshake');
        }
        const remoteStatic = s.decryptAndHash(reader.take(48)).slice();
        this.remoteStaticKey = remoteStatic;
        s.mixKey(dh(this.ephemeralPrivateKey, remoteStatic));
        payload = s.decryptAndHash(reader.rest());
        this.step = 3;
        this.finished = true;
      } else {
        throw new NoiseError('Unexpected Noise handshake step.', 'invalid_handshake');
      }
      // Validate the finished state's remote static key and the empty payload policy.
      if (this.finished && (!this.remoteStaticKey || this.remoteStaticKey.length !== 32)) {
        throw new NoiseError('Missing remote static key.', 'invalid_handshake');
      }
      if (payload.length !== 0) {
        throw new NoiseError('Handshake payloads must be empty.', 'invalid_handshake');
      }
      return payload;
    } catch (error) {
      this._fail();
      throw error instanceof NoiseError
        ? error
        : new NoiseError(`Noise handshake failed: ${error.message}`, error.code || 'invalid_handshake');
    }
  }

  isFinished() {
    return this.finished && !this.failed;
  }

  /** Complete the handshake and return a PendingSession (not yet authorized). */
  finish() {
    if (this.failed || !this.finished) {
      throw new NoiseError('Noise handshake is not finished.', 'invalid_state');
    }
    try {
      const remoteStaticKey = this.remoteStaticKey.slice();
      const handshakeHash = this.symmetric.h.slice();
      const [k1, k2] = this.symmetric.split();
      const initiator = this.role === 'initiator';
      const txKey = initiator ? k1 : k2;
      const rxKey = initiator ? k2 : k1;
      const pending = new PendingSession(txKey, rxKey, remoteStaticKey, handshakeHash);
      this.close();
      return pending;
    } catch (error) {
      this.close();
      throw error;
    }
  }

  /** Wipe handshake secrets and make this handshake unusable. */
  close() {
    this.failed = true;
    this.finished = false;
    if (this.ephemeralPrivateKey) wipe(this.ephemeralPrivateKey);
    if (this.localStaticPrivateKey) wipe(this.localStaticPrivateKey);
    if (this.symmetric) this.symmetric.clear();
    this.ephemeralPrivateKey = null;
    this.localStaticPrivateKey = null;
  }
}

// ---------------------------------------------------------------------------
// Pending pairing session (SAS comparison + encrypted mutual CONFIRM_PAIR)
// ---------------------------------------------------------------------------

export class PendingSession {
  constructor(txKey, rxKey, remoteStaticKey, handshakeHash) {
    this.tx = new CipherState(txKey);
    this.rx = new CipherState(rxKey);
    wipe(txKey, rxKey);
    this.remoteStaticKey = remoteStaticKey;
    const value = deriveSasValue(handshakeHash);
    wipe(handshakeHash);
    this.pairingCodeValue = value;
    this.pairingCode = formatSas(value);
    this.localConfirmed = false;
    this.remoteConfirmed = false;
    this.localRejected = false;
    this.remoteRejected = false;
    this.closed = false;
  }

  _assertOpen() {
    if (this.closed) throw new NoiseError('Pairing session is closed.', 'session_closed');
  }

  /** Encrypted CONFIRM_PAIR after the local user compared and approved the SAS. */
  sendPairConfirmation() {
    this._assertOpen();
    if (this.localConfirmed || this.localRejected || this.remoteRejected) {
      throw new NoiseError('Pairing cannot be confirmed.', 'pairing_not_confirmed');
    }
    const ciphertext = this.tx.encryptWithAd(new Uint8Array(0), new Uint8Array([0x02]));
    this.localConfirmed = true;
    return ciphertext;
  }

  /** Encrypted REJECT_PAIR; terminal for this pairing attempt. */
  sendPairRejection() {
    this._assertOpen();
    if (this.localConfirmed || this.localRejected || this.remoteRejected) {
      throw new NoiseError('Pairing cannot be rejected.', 'invalid_state');
    }
    const ciphertext = this.tx.encryptWithAd(new Uint8Array(0), new Uint8Array([0x03]));
    this.localRejected = true;
    return ciphertext;
  }

  /** Accept only an authenticated CONFIRM_PAIR (0x02) or REJECT_PAIR (0x03). */
  receivePairConfirmation(ciphertext) {
    this._assertOpen();
    if (this.remoteConfirmed || this.remoteRejected) {
      throw new NoiseError('Unexpected pairing confirmation.', 'invalid_state');
    }
    if (!(ciphertext instanceof Uint8Array) || ciphertext.length === 0 || ciphertext.length > 64) {
      this._abort();
      throw new NoiseError('Invalid pairing confirmation length.', 'pairing_not_confirmed');
    }
    let plaintext;
    try {
      plaintext = this.rx.decryptWithAd(new Uint8Array(0), ciphertext);
    } catch {
      this._abort();
      throw new NoiseError('Pairing confirmation authentication failed.', 'pairing_not_confirmed');
    }
    if (plaintext.length !== 1) {
      wipe(plaintext);
      this._abort();
      throw new NoiseError('Malformed pairing confirmation.', 'pairing_not_confirmed');
    }
    const kind = plaintext[0];
    wipe(plaintext);
    if (kind === 0x02) {
      this.remoteConfirmed = true;
      return;
    }
    if (kind === 0x03) {
      this.remoteRejected = true;
      this._wipeTransport();
      this.closed = true;
      throw new NoiseError('Pairing was rejected by the peer.', 'pairing_rejected');
    }
    this._abort();
    throw new NoiseError('Unknown pairing confirmation.', 'pairing_not_confirmed');
  }

  _abort() {
    this._wipeTransport();
    this.closed = true;
  }

  _wipeTransport() {
    if (this.tx) this.tx.clear();
    if (this.rx) this.rx.clear();
  }

  /**
   * Authorize the session. The browser has no persistent trusted-key store, so
   * both local and remote SAS confirmations are always required.
   */
  authorize() {
    this._assertOpen();
    if (this.localRejected || this.remoteRejected) {
      this._abort();
      throw new NoiseError('Pairing was rejected.', 'pairing_rejected');
    }
    if (!(this.localConfirmed && this.remoteConfirmed)) {
      throw new NoiseError('Pairing requires confirmation by both users.', 'pairing_not_confirmed');
    }
    const session = new SecureSession(this.tx, this.rx, this.remoteStaticKey);
    this.tx = null;
    this.rx = null;
    this.closed = true;
    return session;
  }

  /** Discard pending secrets (for example on disconnect or timeout). */
  close() {
    this._abort();
  }
}

// ---------------------------------------------------------------------------
// Authorized secure session (encrypted frames + validated envelopes)
// ---------------------------------------------------------------------------

export class SecureSession {
  constructor(tx, rx, remoteStaticKey) {
    this.tx = tx;
    this.rx = rx;
    this.remoteStaticKey = new Uint8Array(remoteStaticKey);
    this.closed = false;
    this.seenMessageIds = new Set();
    this.messageOrder = [];
  }

  isActive() {
    return !this.closed;
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    if (this.tx) this.tx.clear();
    if (this.rx) this.rx.clear();
    wipe(this.remoteStaticKey);
    this.seenMessageIds.clear();
    this.messageOrder.length = 0;
  }

  /** Encrypt an application payload with the Noise transport cipher. */
  encrypt(plaintext) {
    if (this.closed) throw new NoiseError('Secure session is closed.', 'session_closed');
    if (!(plaintext instanceof Uint8Array) || plaintext.length === 0 || plaintext.length > MAX_MESSAGE_SIZE - TAGLEN) {
      throw new NoiseError('Message is empty or too large.', 'message_too_large');
    }
    return this.tx.encryptWithAd(new Uint8Array(0), plaintext);
  }

  /** Authenticate and decrypt one Noise transport message. Terminal on failure. */
  decrypt(ciphertext) {
    if (this.closed) throw new NoiseError('Secure session is closed.', 'session_closed');
    if (!(ciphertext instanceof Uint8Array) || ciphertext.length < TAGLEN || ciphertext.length > MAX_MESSAGE_SIZE) {
      this.close();
      throw new NoiseError('Invalid ciphertext length.', 'invalid_frame');
    }
    try {
      return this.rx.decryptWithAd(new Uint8Array(0), ciphertext);
    } catch {
      this.close();
      throw new NoiseError('Noise authentication failed.', 'decrypt_failed');
    }
  }

  /** Encrypt and wrap in the bounded two-byte big-endian stream frame. */
  encryptFrame(plaintext) {
    const ciphertext = this.encrypt(plaintext);
    return concat(writeU16BE(ciphertext.length), ciphertext);
  }

  /** Decode exactly one encrypted frame and authenticate it. Terminal on failure. */
  decryptFrame(frame) {
    if (this.closed) throw new NoiseError('Secure session is closed.', 'session_closed');
    let ciphertext;
    try {
      ciphertext = decodeFrame(frame);
    } catch (error) {
      this.close();
      throw error;
    }
    return this.decrypt(ciphertext);
  }

  /**
   * Validate a decrypted ecosys/1 envelope, bind `sender` to the authenticated
   * Noise key and reject duplicate message IDs. Invalid input closes the session.
   */
  validateEnvelope(plaintext) {
    if (this.closed) throw new NoiseError('Secure session is closed.', 'session_closed');
    try {
      const envelope = parseEnvelope(plaintext);
      if (envelope.sender !== deviceIdFromStaticKey(this.remoteStaticKey)) {
        throw new NoiseError('Envelope sender does not match the authenticated peer.', 'invalid_message');
      }
      if (this.seenMessageIds.has(envelope.messageId)) {
        throw new NoiseError('Replayed message ID.', 'invalid_message');
      }
      this.seenMessageIds.add(envelope.messageId);
      this.messageOrder.push(envelope.messageId);
      if (this.messageOrder.length > MAX_RECENT_MESSAGE_IDS) {
        const expired = this.messageOrder.shift();
        this.seenMessageIds.delete(expired);
      }
      return envelope;
    } catch (error) {
      this.close();
      if (error instanceof NoiseError) throw error;
      throw new NoiseError('Invalid application message.', 'invalid_message');
    }
  }
}

// ---------------------------------------------------------------------------
// Stream frame + BLE transport framing (mirrors core/src/frame.rs and ble_fragment.rs)
// ---------------------------------------------------------------------------

export function decodeFrame(frame) {
  if (!(frame instanceof Uint8Array) || frame.length < 3) {
    throw new NoiseError('Frame is truncated.', 'invalid_frame');
  }
  const length = (frame[0] << 8) | frame[1];
  if (length === 0 || length > MAX_MESSAGE_SIZE || frame.length !== length + 2) {
    throw new NoiseError('Frame length is invalid.', 'invalid_frame');
  }
  return frame.subarray(2);
}

const KIND_SINGLE = 0x01;
const KIND_FIRST = 0x02;
const KIND_CONTINUE = 0x03;
const KIND_LAST = 0x04;

export class BleFrameWriter {
  constructor(frame) {
    if (!(frame instanceof Uint8Array) || frame.length < 3 || frame.length > MAX_BLE_FRAME_BYTES) {
      throw new NoiseError('BLE frame length is invalid.', 'invalid_frame');
    }
    this.frame = frame;
    this.offset = 0;
    this.first = true;
    this.done = false;
  }

  /** Next packet for the given ATT payload limit (complete packet size), or null. */
  nextPacket(maxPacket) {
    if (this.done) return null;
    if (!Number.isInteger(maxPacket) || maxPacket < MIN_BLE_PACKET_BYTES || maxPacket > MAX_BLE_PACKET_BYTES) {
      throw new NoiseError('Invalid BLE packet limit.', 'invalid_frame');
    }
    const remaining = this.frame.length - this.offset;
    if (this.first && remaining + 1 <= maxPacket) {
      const packet = new Uint8Array(remaining + 1);
      packet[0] = KIND_SINGLE;
      packet.set(this.frame.subarray(this.offset), 1);
      this.offset = this.frame.length;
      this.first = false;
      this.done = true;
      return packet;
    }
    const header = this.first ? 3 : 1;
    const take = Math.min(remaining, maxPacket - header);
    if (take <= 0) throw new NoiseError('BLE packet limit is too small.', 'invalid_frame');
    const isLast = take === remaining;
    const packet = new Uint8Array(header + take);
    if (this.first) {
      packet[0] = KIND_FIRST;
      packet[1] = (this.frame.length >>> 8) & 0xff;
      packet[2] = this.frame.length & 0xff;
    } else if (isLast) {
      packet[0] = KIND_LAST;
    } else {
      packet[0] = KIND_CONTINUE;
    }
    packet.set(this.frame.subarray(this.offset, this.offset + take), header);
    this.offset += take;
    this.first = false;
    if (isLast) this.done = true;
    return packet;
  }

  isDone() {
    return this.done;
  }
}

export class BleFrameReassembler {
  constructor() {
    this.buffer = new Uint8Array(0);
    this.expected = null;
  }

  reset() {
    wipe(this.buffer);
    this.buffer = new Uint8Array(0);
    this.expected = null;
  }

  isInProgress() {
    return this.expected !== null;
  }

  /** Feed one BLE packet; returns a complete frame or null. Fails closed on error. */
  push(packet) {
    try {
      return this._push(packet);
    } catch (error) {
      this.reset();
      if (error instanceof NoiseError) throw error;
      throw new NoiseError('Invalid BLE fragment.', 'invalid_frame');
    }
  }

  _push(packet) {
    if (!(packet instanceof Uint8Array) || packet.length === 0) {
      throw new NoiseError('Empty BLE fragment.', 'invalid_frame');
    }
    const kind = packet[0];
    const rest = packet.subarray(1);
    if (kind === KIND_SINGLE) {
      if (this.expected !== null || rest.length < 3 || rest.length > MAX_BLE_FRAME_BYTES) {
        throw new NoiseError('Invalid single BLE frame.', 'invalid_frame');
      }
      return rest.slice();
    }
    if (kind === KIND_FIRST) {
      if (this.expected !== null || rest.length < 3) {
        throw new NoiseError('Invalid first BLE fragment.', 'invalid_frame');
      }
      const total = (rest[0] << 8) | rest[1];
      if (total < 3 || total > MAX_BLE_FRAME_BYTES) {
        throw new NoiseError('Invalid BLE frame length.', 'invalid_frame');
      }
      const data = rest.subarray(2);
      if (data.length === 0 || data.length >= total) {
        throw new NoiseError('Non-canonical first BLE fragment.', 'invalid_frame');
      }
      this.buffer = new Uint8Array(data);
      this.expected = total;
      return null;
    }
    if (kind === KIND_CONTINUE || kind === KIND_LAST) {
      if (this.expected === null || rest.length === 0) {
        throw new NoiseError('Unexpected BLE continuation.', 'invalid_frame');
      }
      const newLength = this.buffer.length + rest.length;
      if (newLength > this.expected) {
        throw new NoiseError('BLE fragment exceeds announced length.', 'invalid_frame');
      }
      if (kind === KIND_CONTINUE && newLength >= this.expected) {
        throw new NoiseError('Continuation fragment completed the frame.', 'invalid_frame');
      }
      if (kind === KIND_LAST && newLength !== this.expected) {
        throw new NoiseError('Last fragment has the wrong length.', 'invalid_frame');
      }
      const combined = concat(this.buffer, rest);
      wipe(this.buffer);
      this.buffer = combined;
      if (kind === KIND_LAST) {
        const frame = this.buffer;
        this.buffer = new Uint8Array(0);
        this.expected = null;
        return frame;
      }
      return null;
    }
    throw new NoiseError('Unknown BLE fragment kind.', 'invalid_frame');
  }
}

// ---------------------------------------------------------------------------
// ecosys/1 envelope validation and encoders
// ---------------------------------------------------------------------------

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder('utf-8', { fatal: true });
const utf8Length = (value) => textEncoder.encode(value).length;

function hasControl(value) {
  for (const character of value) {
    const code = character.codePointAt(0);
    if (code < 0x20 || code === 0x7f || (code >= 0x80 && code <= 0x9f)) return true;
  }
  return false;
}

function validIdentifier(value) {
  return typeof value === 'string'
    && value.length > 0
    && value.length <= MAX_IDENTIFIER_BYTES
    && /^[A-Za-z0-9_.:-]+$/.test(value);
}

function requiredString(payload, key, maxBytes) {
  const value = payload[key];
  if (typeof value !== 'string' || value.length === 0 || utf8Length(value) > maxBytes || hasControl(value)) {
    throw new NoiseError(`Invalid ${key}.`, 'invalid_message');
  }
  return value;
}

function validFileName(value) {
  return typeof value === 'string'
    && value.length > 0
    && utf8Length(value) <= MAX_FILE_NAME_BYTES
    && value !== '.'
    && value !== '..'
    && !value.startsWith('.')
    && !/[/\\:]/.test(value)
    && !hasControl(value)
    && value.trim().length > 0;
}

function validDigest(value) {
  return typeof value === 'string' && /^[0-9a-f]{64}$/.test(value);
}

function validCapabilities(payload) {
  const values = payload.capabilities;
  if (!Array.isArray(values) || values.length > 32) {
    throw new NoiseError('Invalid capabilities.', 'invalid_message');
  }
  for (const item of values) {
    if (typeof item !== 'string' || item.length === 0 || item.length > 48 || !/^[A-Za-z0-9._-]+$/.test(item)) {
      throw new NoiseError('Invalid capability.', 'invalid_message');
    }
  }
  return values;
}

function isHex(value, bytes) {
  return typeof value === 'string' && value.length === bytes * 2 && /^[0-9a-f]+$/.test(value);
}

function decodeHex(value, bytes) {
  if (!isHex(value, bytes)) throw new NoiseError('Invalid hex value.', 'invalid_message');
  return hexToBytes(value);
}

/** Derived Ed25519 signing seed for a device (same derivation as Rust core). */
export function deriveDeviceSigningSeed(noisePrivateKey) {
  hex32(noisePrivateKey);
  return sha256(concat(utf8ToBytes(DEVICE_SIGNING_KEY_DOMAIN), new Uint8Array([0]), noisePrivateKey));
}

/** 64 lowercase hex characters: Ed25519 public key derived from the Noise static key. */
export function deviceSigningPublicKey(noisePrivateKey) {
  return bytesToHex(ed25519.getPublicKey(deriveDeviceSigningSeed(noisePrivateKey)));
}

/** Canonical bytes signed for one file offer (matches core/src/security.rs). */
export function fileDescriptorMessage(transferId, fileName, size, chunks, sha256) {
  return utf8ToBytes(`${FILE_SIGNATURE_DOMAIN}\n${transferId}\n${fileName}\n${size}\n${chunks}\n${sha256}`);
}

export function signFileDescriptor(noisePrivateKey, { transferId, fileName, size, chunks, sha256 }) {
  const seed = deriveDeviceSigningSeed(noisePrivateKey);
  const signer = bytesToHex(ed25519.getPublicKey(seed));
  const signature = ed25519.sign(fileDescriptorMessage(transferId, fileName, size, chunks, sha256), seed);
  return { signer, signature: bytesToHex(signature) };
}

export function verifyFileOfferSignature(signerHex, offer, signatureHex) {
  try {
    const signer = decodeHex(signerHex, 32);
    const signature = decodeHex(signatureHex, 64);
    const message = fileDescriptorMessage(offer.transferId, offer.fileName, offer.size, offer.chunks, offer.sha256);
    return ed25519.verify(signature, message, signer, { zip215: false });
  } catch {
    return false;
  }
}

function deviceAnnounceMessage(deviceId, signingKeyHex) {
  return utf8ToBytes(`${DEVICE_ANNOUNCE_DOMAIN}\n${deviceId}\n${signingKeyHex}`);
}

export function verifyDeviceAnnounce(deviceId, signingKeyHex, signatureHex) {
  try {
    if (typeof deviceId !== 'string' || !validIdentifier(deviceId)) return false;
    const signingKey = decodeHex(signingKeyHex, 32);
    const signature = decodeHex(signatureHex, 64);
    return ed25519.verify(signature, deviceAnnounceMessage(deviceId, signingKeyHex), signingKey, { zip215: false });
  } catch {
    return false;
  }
}

/** Canonical bytes signed by the project release key for an official build. */
export function buildAttestationMessage(platform, version, artifactSha256) {
  return utf8ToBytes(`${BUILD_ATTESTATION_DOMAIN}\n${platform}\n${version}\n${artifactSha256}`);
}

/** Verify an official build claim against the embedded project public key. */
export function verifyOfficialClaim(platform, version, artifactSha256, signatureHex) {
  try {
    if (typeof platform !== 'string' || platform.length === 0 || platform.length > 16) return false;
    if (typeof version !== 'string' || version.length === 0 || version.length > 32) return false;
    if (typeof artifactSha256 !== 'string' || !(artifactSha256 === '' || isHex(artifactSha256, 32))) return false;
    const key = decodeHex(PROJECT_PUBLIC_KEY_HEX, 32);
    const signature = decodeHex(signatureHex, 64);
    return ed25519.verify(signature, buildAttestationMessage(platform, version, artifactSha256), key, { zip215: false });
  } catch {
    return false;
  }
}

/** Parse and verify an `ecosys-build/1` attestation JSON object. */
export function verifyBuildAttestation(value) {
  try {
    if (!value || value.format !== 'ecosys-build/1') return null;
    const platform = value.platform;
    const version = value.version;
    const artifactSha256 = typeof value.artifactSha256 === 'string' ? value.artifactSha256 : '';
    const signature = value.signature;
    if (typeof platform !== 'string' || typeof version !== 'string' || typeof signature !== 'string') return null;
    if (!verifyOfficialClaim(platform, version, artifactSha256, signature)) return null;
    return { platform, version, artifactSha256, signature };
  } catch {
    return null;
  }
}

function validateFilePayload(type, payload) {
  const transferId = requiredString(payload, 'transferId', MAX_IDENTIFIER_BYTES);
  if (!validIdentifier(transferId)) throw new NoiseError('Invalid transferId.', 'invalid_message');
  if (type === 'file.offer' || type === 'file.start') {
    const name = requiredString(payload, 'fileName', MAX_FILE_NAME_BYTES);
    if (!validFileName(name)) throw new NoiseError('Invalid fileName.', 'invalid_message');
    const size = payload.size;
    const chunks = payload.chunks;
    const digest = payload.sha256;
    if (!Number.isSafeInteger(size) || size < 0 || size > MAX_FILE_BYTES
      || !Number.isSafeInteger(chunks) || chunks < 0 || chunks > MAX_FILE_CHUNKS) {
      throw new NoiseError('Invalid offer size or chunks.', 'invalid_message');
    }
    if (chunks !== Math.ceil(size / MAX_FILE_CHUNK_BYTES)) {
      throw new NoiseError('Chunk count does not match size.', 'invalid_message');
    }
    if (!validDigest(digest)) throw new NoiseError('Invalid sha256.', 'invalid_message');
    const signer = payload.signer;
    const signature = payload.signature;
    if (!isHex(signer, 32) || !isHex(signature, 64)) {
      throw new NoiseError('File offer is missing a valid device signature.', 'invalid_message');
    }
    if (!verifyFileOfferSignature(signer, { transferId, fileName: name, size, chunks, sha256: digest }, signature)) {
      throw new NoiseError('File offer signature is invalid.', 'invalid_message');
    }
  } else if (type === 'file.chunk') {
    const index = payload.index;
    const data = payload.data;
    if (!Number.isSafeInteger(index) || index < 0 || index >= MAX_FILE_CHUNKS) {
      throw new NoiseError('Invalid chunk index.', 'invalid_message');
    }
    if (typeof data !== 'string' || data.length === 0 || data.length > 44 * 1024
      || data.length % 4 !== 0 || !/^[A-Za-z0-9+/]+={0,2}$/.test(data)) {
      throw new NoiseError('Invalid chunk data.', 'invalid_message');
    }
  } else if (type === 'file.ack') {
    const index = payload.index;
    if (!Number.isSafeInteger(index) || index < 0 || index >= MAX_FILE_CHUNKS) {
      throw new NoiseError('Invalid ack index.', 'invalid_message');
    }
  } else if (type === 'file.finish' || type === 'file.complete') {
    if (!validDigest(payload.sha256)) throw new NoiseError('Invalid sha256.', 'invalid_message');
  } else if (type === 'file.error') {
    const code = requiredString(payload, 'code', 32);
    if (!FILE_ERROR_CODES.includes(code)) throw new NoiseError('Unknown file error code.', 'invalid_message');
    if (payload.message !== undefined) {
      const message = payload.message;
      if (typeof message !== 'string' || message.length === 0 || utf8Length(message) > 200 || hasControl(message)) {
        throw new NoiseError('Invalid error message.', 'invalid_message');
      }
    }
  }
}

function validatePayload(type, payload, sender) {
  switch (type) {
    case 'device.announce': {
      requiredString(payload, 'deviceName', MAX_DEVICE_NAME_BYTES);
      requiredString(payload, 'platform', 16);
      const signingKey = payload.signingKey;
      const binding = payload.signingKeySignature;
      if (!isHex(signingKey, 32) || !isHex(binding, 64)
        || typeof sender !== 'string' || !verifyDeviceAnnounce(sender, signingKey, binding)) {
        throw new NoiseError('Invalid device announce binding.', 'invalid_message');
      }
      if (typeof payload.official !== 'boolean') {
        throw new NoiseError('Invalid official flag.', 'invalid_message');
      }
      if (payload.officialVersion !== undefined) {
        if (typeof payload.officialVersion !== 'string' || payload.officialVersion.length === 0
          || utf8Length(payload.officialVersion) > 32 || hasControl(payload.officialVersion)) {
          throw new NoiseError('Invalid officialVersion.', 'invalid_message');
        }
      }
      if (payload.officialArtifactSha256 !== undefined) {
        const artifact = payload.officialArtifactSha256;
        if (typeof artifact !== 'string' || !(artifact === '' || isHex(artifact, 32))) {
          throw new NoiseError('Invalid officialArtifactSha256.', 'invalid_message');
        }
      }
      if (payload.officialSignature !== undefined) {
        const signature = payload.officialSignature;
        if (typeof signature !== 'string' || !(signature === '' || isHex(signature, 64))) {
          throw new NoiseError('Invalid officialSignature.', 'invalid_message');
        }
      }
      if (payload.official && (payload.officialVersion === undefined || payload.officialSignature === undefined)) {
        throw new NoiseError('Official announce is missing its project signature.', 'invalid_message');
      }
      break;
    }
    case 'hello': {
      requiredString(payload, 'deviceName', MAX_DEVICE_NAME_BYTES);
      requiredString(payload, 'platform', 16);
      validCapabilities(payload);
      break;
    }
    case 'hello.ack':
      validCapabilities(payload);
      break;
    case 'ping':
    case 'pong':
      if (Object.keys(payload).length !== 0) throw new NoiseError('Ping/pong payload must be empty.', 'invalid_message');
      break;
    case 'text': {
      const text = payload.text;
      if (typeof text !== 'string' || text.length === 0 || utf8Length(text) > MAX_TEXT_BYTES) {
        throw new NoiseError('Invalid text.', 'invalid_message');
      }
      for (const character of text) {
        const code = character.codePointAt(0);
        if ((code < 0x20 && character !== '\n' && character !== '\t')
          || code === 0x7f || (code >= 0x80 && code <= 0x9f)) {
          throw new NoiseError('Invalid control character in text.', 'invalid_message');
        }
      }
      break;
    }
    case 'receipt': {
      const id = payload.receivedMessageId;
      if (!validIdentifier(id) || payload.status !== 'delivered') {
        throw new NoiseError('Invalid receipt.', 'invalid_message');
      }
      break;
    }
    case 'clipboard.state': {
      if (typeof payload.enabled !== 'boolean' || !Number.isSafeInteger(payload.maxChars)
        || payload.maxChars < 0 || payload.maxChars > 65536) {
        throw new NoiseError('Invalid clipboard state.', 'invalid_message');
      }
      break;
    }
    case 'clipboard.set': {
      const text = payload.text;
      if (typeof text !== 'string' || text.length === 0 || [...text].length > 65536) {
        throw new NoiseError('Invalid clipboard content.', 'invalid_message');
      }
      // Unknown formats stay structurally valid (forward compatibility); only
      // the required-string rules apply, like core/src/message.rs.
      requiredString(payload, 'format', 32);
      if (typeof payload.hash !== 'string' || !/^sha256:[0-9a-f]{16}$/.test(payload.hash)) {
        throw new NoiseError('Invalid clipboard hash format.', 'invalid_message');
      }
      const expectedHash = 'sha256:' + bytesToHex(sha256(utf8ToBytes(text))).slice(0, 16);
      if (payload.hash !== expectedHash || payload.bytes !== utf8Length(text)) {
        throw new NoiseError('Invalid clipboard content.', 'invalid_message');
      }
      break;
    }
    case 'file.offer':
    case 'file.start':
    case 'file.accept':
    case 'file.reject':
    case 'file.chunk':
    case 'file.ack':
    case 'file.finish':
    case 'file.complete':
    case 'file.cancel':
    case 'file.error':
      validateFilePayload(type, payload);
      break;
    default:
      throw new NoiseError('Unknown message type.', 'invalid_message');
  }
}

/** Parse and validate a decrypted ecosys/1 envelope JSON payload. */
export function parseEnvelope(input) {
  const bytes = input instanceof Uint8Array ? input : utf8ToBytes(String(input));
  if (bytes.length === 0 || bytes.length > MAX_ENVELOPE_BYTES) {
    throw new NoiseError('Envelope size is invalid.', 'invalid_message');
  }
  let envelope;
  try {
    envelope = JSON.parse(textDecoder.decode(bytes));
  } catch {
    throw new NoiseError('Envelope is not valid JSON.', 'invalid_message');
  }
  if (!envelope || typeof envelope !== 'object' || Array.isArray(envelope)) {
    throw new NoiseError('Envelope must be an object.', 'invalid_message');
  }
  if (envelope.protocol !== PROTOCOL_V1
    || typeof envelope.type !== 'string'
    || !validIdentifier(envelope.messageId)
    || !validIdentifier(envelope.sender)
    || !Number.isSafeInteger(envelope.timestamp) || envelope.timestamp < 0
    || !envelope.payload || typeof envelope.payload !== 'object' || Array.isArray(envelope.payload)) {
    throw new NoiseError('Envelope fields are invalid.', 'invalid_message');
  }
  validatePayload(envelope.type, envelope.payload, envelope.sender);
  return {
    protocol: envelope.protocol,
    type: envelope.type,
    messageId: envelope.messageId,
    sender: envelope.sender,
    timestamp: envelope.timestamp,
    payload: envelope.payload,
  };
}

/** Serialize a validated ecosys/1 envelope with the sender derived from the local key. */
export function encodeEnvelope(type, payload, localPublicKey, options = {}) {
  hex32(localPublicKey);
  const messageId = options.messageId || randomId();
  const timestamp = options.timestamp !== undefined ? options.timestamp : Date.now();
  const envelope = {
    protocol: PROTOCOL_V1,
    type,
    messageId,
    sender: deviceIdFromStaticKey(localPublicKey),
    timestamp,
    payload,
  };
  const encoded = textEncoder.encode(JSON.stringify(envelope));
  if (encoded.length > MAX_ENVELOPE_BYTES) {
    throw new NoiseError('Envelope exceeds the size limit.', 'message_too_large');
  }
  parseEnvelope(encoded);
  return encoded;
}

const BASE64_TABLE = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

/** Standard RFC 4648 Base64 with padding, identical to the Rust encoder. */
export function base64Encode(input) {
  if (!(input instanceof Uint8Array)) throw new NoiseError('Base64 input must be bytes.', 'invalid_message');
  let output = '';
  for (let i = 0; i < input.length; i += 3) {
    const first = input[i];
    const second = i + 1 < input.length ? input[i + 1] : 0;
    const third = i + 2 < input.length ? input[i + 2] : 0;
    const triple = (first << 16) | (second << 8) | third;
    output += BASE64_TABLE[(triple >>> 18) & 0x3f];
    output += BASE64_TABLE[(triple >>> 12) & 0x3f];
    output += i + 1 < input.length ? BASE64_TABLE[(triple >>> 6) & 0x3f] : '=';
    output += i + 2 < input.length ? BASE64_TABLE[triple & 0x3f] : '=';
  }
  return output;
}

/** Strict RFC 4648 Base64 decoding with padding, identical to the Rust decoder. */
export function base64Decode(text) {
  if (typeof text !== 'string' || text.length === 0 || text.length % 4 !== 0
    || !/^[A-Za-z0-9+/]+={0,2}$/.test(text)) {
    throw new NoiseError('Invalid base64 data.', 'invalid_message');
  }
  const padding = text.endsWith('==') ? 2 : text.endsWith('=') ? 1 : 0;
  const clean = padding ? text.slice(0, -padding) : text;
  if (clean.includes('=')) throw new NoiseError('Invalid base64 padding.', 'invalid_message');
  const reverse = new Map();
  for (let i = 0; i < BASE64_TABLE.length; i++) reverse.set(BASE64_TABLE[i], i);
  const output = new Uint8Array((clean.length * 3) / 4);
  let out = 0;
  for (let i = 0; i < clean.length; i += 4) {
    const a = reverse.get(clean[i]);
    const b = reverse.get(clean[i + 1]);
    const c = i + 2 < clean.length ? reverse.get(clean[i + 2]) : 0;
    const d = i + 3 < clean.length ? reverse.get(clean[i + 3]) : 0;
    if (a === undefined || b === undefined || c === undefined || d === undefined) {
      throw new NoiseError('Invalid base64 data.', 'invalid_message');
    }
    const triple = (a << 18) | (b << 12) | ((c || 0) << 6) | (d || 0);
    output[out++] = (triple >>> 16) & 0xff;
    if (i + 2 < clean.length) output[out++] = (triple >>> 8) & 0xff;
    if (i + 3 < clean.length) output[out++] = triple & 0xff;
  }
  const result = output.subarray(0, out);
  if (base64Encode(result) !== text) {
    throw new NoiseError('Non-canonical base64 data.', 'invalid_message');
  }
  return result;
}

export function encodeHello(localPublicKey, { deviceName = 'ecosys web', platform = 'web', capabilities = ['hello', 'device.announce', 'file.offer', 'file.ack', 'file.finish'] } = {}, options) {
  return encodeEnvelope('hello', { deviceName, platform, capabilities }, localPublicKey, options);
}

/** Encode the automatic post-authentication device announce message. */
export function encodeDeviceAnnounce(localPublicKey, localPrivateKey, {
  deviceName = 'ecosys web', platform = 'web', officialClaim = null,
} = {}, options) {
  hex32(localPublicKey);
  const seed = deriveDeviceSigningSeed(localPrivateKey);
  const sender = deviceIdFromStaticKey(localPublicKey);
  const signingKey = bytesToHex(ed25519.getPublicKey(seed));
  const binding = bytesToHex(ed25519.sign(deviceAnnounceMessage(sender, signingKey), seed));
  const payload = {
    deviceName,
    platform,
    signingKey,
    signingKeySignature: binding,
    official: !!officialClaim,
  };
  if (officialClaim) {
    if (!officialClaim.version || !isHex(officialClaim.signature, 64)) {
      throw new NoiseError('Invalid official build claim.', 'invalid_message');
    }
    payload.officialVersion = officialClaim.version;
    payload.officialSignature = officialClaim.signature;
    if (officialClaim.artifactSha256) payload.officialArtifactSha256 = officialClaim.artifactSha256;
  }
  return encodeEnvelope('device.announce', payload, localPublicKey, options);
}

export function encodeFileOffer(localPublicKey, localPrivateKey, offer, options) {
  hex32(localPublicKey);
  const { signer, signature } = signFileDescriptor(localPrivateKey, offer);
  return encodeEnvelope('file.offer', {
    transferId: offer.transferId,
    fileName: offer.fileName,
    size: offer.size,
    chunks: offer.chunks,
    sha256: offer.sha256,
    signer,
    signature,
  }, localPublicKey, options);
}

export function encodeFileControl(type, localPublicKey, transferId, options) {
  if (!['file.accept', 'file.reject', 'file.cancel'].includes(type)) {
    throw new NoiseError('Unsupported file control type.', 'invalid_message');
  }
  return encodeEnvelope(type, { transferId }, localPublicKey, options);
}

export function encodeFileChunk(localPublicKey, transferId, index, data, options) {
  if (!(data instanceof Uint8Array) || data.length === 0 || data.length > MAX_FILE_CHUNK_BYTES) {
    throw new NoiseError('Invalid chunk data.', 'invalid_message');
  }
  return encodeEnvelope('file.chunk', {
    transferId,
    index,
    data: base64Encode(data),
  }, localPublicKey, options);
}

export function encodeFileAck(localPublicKey, transferId, index, options) {
  return encodeEnvelope('file.ack', { transferId, index }, localPublicKey, options);
}

export function encodeFileFinish(localPublicKey, transferId, sha256, options) {
  return encodeEnvelope('file.finish', { transferId, sha256 }, localPublicKey, options);
}

export function encodeFileComplete(localPublicKey, transferId, sha256, options) {
  return encodeEnvelope('file.complete', { transferId, sha256 }, localPublicKey, options);
}

export function encodeFileError(localPublicKey, transferId, code, message, options) {
  const payload = { transferId, code };
  if (message) payload.message = message;
  return encodeEnvelope('file.error', payload, localPublicKey, options);
}

export function isValidFileName(name) {
  return validFileName(name);
}

export function utf8(text) {
  return textEncoder.encode(text);
}

export function decodeUtf8(bytes) {
  return textDecoder.decode(bytes);
}

export function bytesEqual(a, b) {
  return equalBytes(a, b);
}

export default {
  PROTOCOL_V1,
  PROTOCOL_NAME,
  SERVICE_UUID,
  MAX_MESSAGE_SIZE,
  MAX_ENVELOPE_BYTES,
  MAX_FILE_BYTES,
  MAX_FILE_CHUNK_BYTES,
  MAX_FILE_CHUNKS,
  NoiseError,
  NoiseHandshake,
  PendingSession,
  SecureSession,
  BleFrameWriter,
  BleFrameReassembler,
  generateStaticKeypair,
  derivePublicKey,
  deviceIdFromStaticKey,
  deriveSasValue,
  deriveSasDisplay,
  formatSas,
  randomId,
  parseEnvelope,
  encodeEnvelope,
  base64Encode,
  base64Decode,
  encodeHello,
  encodeDeviceAnnounce,
  encodeFileOffer,
  deriveDeviceSigningSeed,
  deviceSigningPublicKey,
  signFileDescriptor,
  verifyFileOfferSignature,
  verifyDeviceAnnounce,
  verifyOfficialClaim,
  verifyBuildAttestation,
  PROJECT_PUBLIC_KEY_HEX,
  encodeFileControl,
  encodeFileChunk,
  encodeFileAck,
  encodeFileFinish,
  encodeFileComplete,
  encodeFileError,
  decodeFrame,
  concat,
  utf8,
  decodeUtf8,
  bytesEqual,
  isValidFileName,
};
