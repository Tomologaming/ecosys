import test from 'node:test';
import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

import * as E from '../src/ecosys-noise.js';

const require = createRequire(import.meta.url);
const here = dirname(fileURLToPath(import.meta.url));
const PROLOGUE = E.concat(E.utf8('ecosys/1'), E.ECOSYS_SERVICE_UUID_BYTES);
const PROTOCOL = 'Noise_XX_25519_ChaChaPoly_BLAKE2s';

function hex(bytes) {
  return Buffer.from(bytes).toString('hex');
}

function fromHex(value) {
  return new Uint8Array(Buffer.from(value, 'hex'));
}

function jsHandshake(initiatorKey, responderKey) {
  const initiator = new E.NoiseHandshake('initiator', initiatorKey.privateKey);
  const responder = new E.NoiseHandshake('responder', responderKey.privateKey);
  const m1 = initiator.writeMessage();
  assert.equal(m1.length, 32);
  assert.equal(responder.readMessage(m1).length, 0);
  const m2 = responder.writeMessage();
  assert.equal(m2.length, 96);
  assert.equal(initiator.readMessage(m2).length, 0);
  const m3 = initiator.writeMessage();
  assert.equal(m3.length, 64);
  assert.equal(responder.readMessage(m3).length, 0);
  assert.ok(initiator.isFinished());
  assert.ok(responder.isFinished());
  return [initiator.finish(), responder.finish()];
}

function confirmBoth(initP, respP) {
  const initConfirm = initP.sendPairConfirmation();
  const respConfirm = respP.sendPairConfirmation();
  initP.receivePairConfirmation(respConfirm);
  respP.receivePairConfirmation(initConfirm);
  return [initP.authorize(), respP.authorize()];
}

test('SAS derivation matches the Rust core reference vector', () => {
  const input = new Uint8Array(32);
  for (let i = 0; i < 32; i++) input[i] = i;
  assert.equal(E.deriveSasValue(input), 88216964);
  assert.equal(E.deriveSasDisplay(input), '8821 6964');
  assert.equal(E.formatSas(123), '0000 0123');
  assert.equal(E.formatSas(12345678), '1234 5678');
});

test('device ID is noise- plus BLAKE2b-256 of the static public key', () => {
  const key = new Uint8Array(32).fill(7);
  const id = E.deviceIdFromStaticKey(key);
  assert.match(id, /^noise-[0-9a-f]{64}$/);
  assert.equal(id, E.deviceIdFromStaticKey(key));
  assert.notEqual(id, E.deviceIdFromStaticKey(new Uint8Array(32).fill(8)));
});

test('two JS peers complete Noise XX with matching SAS and encrypted frames', () => {
  const initiatorKey = E.generateStaticKeypair();
  const responderKey = E.generateStaticKeypair();
  const [initP, respP] = jsHandshake(initiatorKey, responderKey);
  assert.equal(initP.pairingCode, respP.pairingCode);
  assert.deepEqual(initP.remoteStaticKey, responderKey.publicKey);
  assert.deepEqual(respP.remoteStaticKey, initiatorKey.publicKey);

  // Cannot authorize before both confirmations.
  assert.throws(() => initP.authorize(), /Pairing requires confirmation/);

  const [init, resp] = confirmBoth(initP, respP);
  const frame = init.encryptFrame(E.utf8('hello secret'));
  assert.notDeepEqual(frame, E.utf8('hello secret'));
  assert.equal(E.decodeUtf8(resp.decryptFrame(frame)), 'hello secret');
  assert.equal(E.decodeUtf8(init.decrypt(resp.encrypt(E.utf8('back')))), 'back');

  // Rejecting before confirming aborts both sides.
  const [p1, p2] = jsHandshake(E.generateStaticKeypair(), E.generateStaticKeypair());
  const rejection = p2.sendPairRejection();
  assert.throws(() => p1.receivePairConfirmation(rejection), /rejected/);
  assert.throws(() => p2.sendPairConfirmation(), /cannot be confirmed/);
});

test('tampered ciphertext and malformed frames close the session permanently', () => {
  const [initP, respP] = jsHandshake(E.generateStaticKeypair(), E.generateStaticKeypair());
  const [init, resp] = confirmBoth(initP, respP);
  const frame = init.encryptFrame(E.utf8('tamper test'));
  frame[10] ^= 0x80;
  assert.throws(() => resp.decryptFrame(frame), /authentication|invalid/i);
  assert.equal(resp.isActive(), false);
  assert.throws(() => resp.decryptFrame(frame), /closed/);

  const [initP2, respP2] = jsHandshake(E.generateStaticKeypair(), E.generateStaticKeypair());
  const [, resp2] = confirmBoth(initP2, respP2);
  assert.throws(() => resp2.decryptFrame(new Uint8Array([0, 0])), /invalid|truncated|length/i);
  assert.equal(resp2.isActive(), false);
});

test('handshake rejects tampering and non-empty payloads', () => {
  const a = E.generateStaticKeypair();
  const b = E.generateStaticKeypair();
  const initiator = new E.NoiseHandshake('initiator', a.privateKey);
  const responder = new E.NoiseHandshake('responder', b.privateKey);
  const m1 = initiator.writeMessage();
  assert.throws(() => responder.readMessage(m1.slice(0, 31)));

  const responder2 = new E.NoiseHandshake('responder', b.privateKey);
  responder2.readMessage(m1);
  const m2 = responder2.writeMessage();
  const tampered = m2.slice();
  tampered[40] ^= 1;
  assert.throws(() => initiator.readMessage(tampered));
  assert.throws(() => initiator.writeMessage());
});

test('envelope validation binds sender, rejects replay and invalid payloads', () => {
  const local = E.generateStaticKeypair();
  const peer = E.generateStaticKeypair();
  const [initP, respP] = jsHandshake(local, peer);
  const [init, resp] = confirmBoth(initP, respP);
  const hello = E.encodeHello(peer.publicKey);
  const plaintext = resp.decrypt(init.encrypt(hello));
  const envelope = init.validateEnvelope(plaintext);
  assert.equal(envelope.type, 'hello');
  assert.equal(envelope.sender, E.deviceIdFromStaticKey(peer.publicKey));
  // Replay of the same message ID closes the session.
  assert.throws(() => init.validateEnvelope(plaintext), /Replayed/);
  assert.equal(init.isActive(), false);

  // Sender mismatch closes the session.
  const [initP2, respP2] = jsHandshake(local, peer);
  const [init2] = confirmBoth(initP2, respP2);
  const wrongSender = E.encodeHello(E.generateStaticKeypair().publicKey);
  assert.throws(() => init2.validateEnvelope(wrongSender), /sender/);
  assert.equal(init2.isActive(), false);

  // Unsafe file names and invalid chunk data are rejected by the encoder.
  assert.throws(() => E.encodeFileOffer(local.publicKey, local.privateKey, {
    transferId: 't-1', fileName: '../secret', size: 0, chunks: 0,
    sha256: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  }));
  const offer = E.encodeFileOffer(local.publicKey, local.privateKey, {
    transferId: 't-1', fileName: 'bericht.pdf', size: 3, chunks: 1,
    sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  });
  assert.equal(E.parseEnvelope(offer).type, 'file.offer');
  // An offer without a device signature must fail closed.
  const unsigned = JSON.stringify({
    protocol: 'ecosys/1', type: 'file.offer', messageId: 'u-1',
    sender: E.deviceIdFromStaticKey(local.publicKey), timestamp: 1,
    payload: {
      transferId: 't-1', fileName: 'bericht.pdf', size: 3, chunks: 1,
      sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    },
  });
  assert.throws(() => E.parseEnvelope(unsigned), /signature/i);
  const chunk = E.encodeFileChunk(local.publicKey, 't-1', 0, E.utf8('abc'));
  assert.equal(E.parseEnvelope(chunk).payload.data, 'YWJj');
});

test('envelope validator matches the Rust rules for text and clipboard payloads', () => {
  let counter = 0;
  const raw = (type, payload) => {
    counter += 1;
    return JSON.stringify({
      protocol: 'ecosys/1', type, messageId: `m-${counter}`,
      sender: 'noise-' + 'a'.repeat(64), timestamp: 1, payload,
    });
  };
  const hashOf = text => 'sha256:' + createHash('sha256').update(text, 'utf8').digest('hex').slice(0, 16);
  const bytes = text => Buffer.byteLength(text, 'utf8');

  // Text: newline and tab are allowed, C1 controls and DEL are rejected (Rust is_control).
  assert.equal(E.parseEnvelope(raw('text', { text: 'Zeile 1\n\tZeile 2' })).type, 'text');
  assert.throws(() => E.parseEnvelope(raw('text', { text: 'bad\u0085text' })), /control/);
  assert.throws(() => E.parseEnvelope(raw('text', { text: 'bad\u0007text' })), /control/);

  // Clipboard: unknown formats stay structurally valid, hash must match the text.
  const text = 'Hallo Zwischenablage'; // contains non-ASCII characters
  const valid = { text, format: 'application/x-unknown', hash: hashOf(text), bytes: bytes(text) };
  assert.equal(E.parseEnvelope(raw('clipboard.set', valid)).type, 'clipboard.set');
  assert.throws(() => E.parseEnvelope(raw('clipboard.set', { ...valid, hash: 'sha256:' + '0'.repeat(16) })), /clipboard/);
  assert.throws(() => E.parseEnvelope(raw('clipboard.set', { ...valid, bytes: bytes(text) + 1 })), /clipboard/);
  assert.throws(() => E.parseEnvelope(raw('clipboard.set', { ...valid, hash: 'sha256:xyz' })), /clipboard/);
});

test('BLE fragmentation round-trips single and multi-packet frames', () => {
  for (const maxPacket of [4, 7, 20, 185, 512]) {
    for (const length of [3, 4, 5, 17, 18, 19, 20, 21, 64, 500]) {
      const frame = new Uint8Array(length);
      for (let i = 0; i < length; i++) frame[i] = i % 251;
      const writer = new E.BleFrameWriter(frame);
      const reassembler = new E.BleFrameReassembler();
      let packets = 0;
      let completed = null;
      while (!writer.isDone()) {
        const packet = writer.nextPacket(maxPacket);
        assert.ok(packet.length <= maxPacket);
        const result = reassembler.push(packet);
        packets++;
        if (writer.isDone()) completed = result;
        else assert.equal(result, null);
      }
      assert.equal(packets >= 1, true);
      assert.deepEqual(completed, frame);
      assert.equal(reassembler.isInProgress(), false);
    }
  }
});

test('BLE reassembler rejects malformed fragment sequences', () => {
  const bad = [
    [],
    [0x7f, 1, 2, 3],
    [0x02, 0, 3, 1, 2, 3], // first already complete
    [0x02, 0, 2, 1],       // declared length < 3
    [0x04, 1],             // orphan last
    [0x03, 1],             // orphan continue
    [0x01, 1, 2],          // single frame too short
  ];
  for (const packet of bad) {
    assert.throws(() => new E.BleFrameReassembler().push(new Uint8Array(packet)));
  }
  let r = new E.BleFrameReassembler();
  assert.equal(r.push(new Uint8Array([0x02, 0, 5, 1, 2])), null);
  assert.throws(() => r.push(new Uint8Array([0x03, 3, 4, 5])));
  assert.equal(r.isInProgress(), false);
  assert.deepEqual(r.push(new Uint8Array([0x01, 0, 3, 1, 2, 3])), new Uint8Array([0, 3, 1, 2, 3]));
});

// ---------------------------------------------------------------------------
// Independent interop test against noise-c compiled to WebAssembly (rweather/noise-c)
// ---------------------------------------------------------------------------

function loadOracle() {
  return new Promise((resolvePromise, reject) => {
    try {
      const createNoise = require('noise-c.wasm');
      createNoise((noise) => resolvePromise(noise));
    } catch (error) {
      reject(error);
    }
  });
}

test('interop: JS initiator <-> noise-c responder', async () => {
  const noise = await loadOracle();
  const jsKey = E.generateStaticKeypair();
  const oracleKey = E.generateStaticKeypair();
  const hs = new noise.HandshakeState(PROTOCOL, noise.constants.NOISE_ROLE_RESPONDER);
  try {
    hs.Initialize(PROLOGUE, oracleKey.privateKey, null, null);
    const initiator = new E.NoiseHandshake('initiator', jsKey.privateKey);
    const m1 = initiator.writeMessage();
    hs.ReadMessage(m1, false);
    const m2 = hs.WriteMessage();
    assert.equal(m2.length, 96);
    initiator.readMessage(m2);
    const m3 = initiator.writeMessage();
    hs.ReadMessage(m3, false);
    const hash = hs.GetHandshakeHash();
    const remote = hs.GetRemotePublicKey();
    assert.deepEqual(remote, jsKey.publicKey);
    const [send, receive] = hs.Split();
    const pending = initiator.finish();
    assert.deepEqual(pending.remoteStaticKey, oracleKey.publicKey);
    assert.equal(pending.pairingCodeValue, E.deriveSasValue(hash));

    const confirm = pending.sendPairConfirmation();
    const oraclePlain = receive.DecryptWithAd(new Uint8Array(0), confirm);
    assert.deepEqual(oraclePlain, new Uint8Array([0x02]));

    const oracleConfirm = send.EncryptWithAd(new Uint8Array(0), new Uint8Array([0x02]));
    pending.receivePairConfirmation(oracleConfirm);
    const session = pending.authorize();

    const payload = E.encodeHello(jsKey.publicKey);
    const frame = session.encryptFrame(payload);
    const ciphertext = frame.subarray(2);
    const decrypted = receive.DecryptWithAd(new Uint8Array(0), ciphertext);
    assert.deepEqual(decrypted, payload);

    const replyPayload = E.utf8('oracle reply');
    const replyCiphertext = send.EncryptWithAd(new Uint8Array(0), replyPayload);
    const replyFrame = E.concat(new Uint8Array([(replyCiphertext.length >> 8) & 255, replyCiphertext.length & 255]), replyCiphertext);
    assert.deepEqual(session.decryptFrame(replyFrame), replyPayload);
    send.free();
    receive.free();
  } finally {
    try { hs.free(); } catch {}
  }
});

test('interop: noise-c initiator <-> JS responder', async () => {
  const noise = await loadOracle();
  const oracleKey = E.generateStaticKeypair();
  const jsKey = E.generateStaticKeypair();
  const hs = new noise.HandshakeState(PROTOCOL, noise.constants.NOISE_ROLE_INITIATOR);
  try {
    hs.Initialize(PROLOGUE, oracleKey.privateKey, null, null);
    const responder = new E.NoiseHandshake('responder', jsKey.privateKey);
    const m1 = hs.WriteMessage();
    responder.readMessage(m1);
    const m2 = responder.writeMessage();
    hs.ReadMessage(m2, false);
    const m3 = hs.WriteMessage();
    responder.readMessage(m3);
    const hash = hs.GetHandshakeHash();
    assert.deepEqual(hs.GetRemotePublicKey(), jsKey.publicKey);
    const [send, receive] = hs.Split();
    const pending = responder.finish();
    assert.deepEqual(pending.remoteStaticKey, oracleKey.publicKey);
    assert.equal(pending.pairingCodeValue, E.deriveSasValue(hash));

    const oracleConfirm = send.EncryptWithAd(new Uint8Array(0), new Uint8Array([0x02]));
    pending.receivePairConfirmation(oracleConfirm);
    const jsConfirm = pending.sendPairConfirmation();
    assert.deepEqual(receive.DecryptWithAd(new Uint8Array(0), jsConfirm), new Uint8Array([0x02]));
    const session = pending.authorize();

    const payload = E.encodeHello(jsKey.publicKey);
    const frame = session.encryptFrame(payload);
    assert.deepEqual(receive.DecryptWithAd(new Uint8Array(0), frame.subarray(2)), payload);

    const fromOracle = E.utf8('hello from oracle initiator');
    const ciphertext = send.EncryptWithAd(new Uint8Array(0), fromOracle);
    const frame2 = E.concat(new Uint8Array([(ciphertext.length >> 8) & 255, ciphertext.length & 255]), ciphertext);
    assert.deepEqual(session.decryptFrame(frame2), fromOracle);
    send.free();
    receive.free();
  } finally {
    try { hs.free(); } catch {}
  }
});


test('device file signature matches the Rust core reference vector', () => {
  const privateKey = fromHex('09'.repeat(32));
  const publicKey = E.derivePublicKey(privateKey);
  const offer = {
    transferId: 't-1',
    fileName: 'bericht.pdf',
    size: 3,
    chunks: 1,
    sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  };
  assert.equal(
    E.deviceSigningPublicKey(privateKey),
    '1ba0cd1ab1bc962a48aa6f6a01a8ef0115c1f51a515f5d98dee9406c66712b33',
  );
  const encoded = E.encodeFileOffer(publicKey, privateKey, offer);
  const envelope = E.parseEnvelope(encoded);
  assert.equal(envelope.payload.signer, E.deviceSigningPublicKey(privateKey));
  assert.equal(
    envelope.payload.signature,
    '5af241b5a9498d3a8db97e2b75005a579e81c490804930324db83893f3ad3c12343353dedaf139da3237ca4a8c48e3440c41dcb3f6fd322ff9759c56e089600a',
  );
  assert.equal(
    E.verifyFileOfferSignature(envelope.payload.signer, offer, envelope.payload.signature),
    true,
  );
  assert.equal(
    E.verifyFileOfferSignature(envelope.payload.signer, { ...offer, size: 4 }, envelope.payload.signature),
    false,
  );
});

test('device.announce binds the signing key and verifies official claims', () => {
  const local = E.generateStaticKeypair();
  const claim = {
    version: '0.1.0',
    artifactSha256: '',
    signature: '50b2de53107b1831cb506b4b881a89576a5ce5c8e5cb389709a2f13d2d91ec45637bf4e295c69d944d9b4dd7795a43becff1f59b2ba06b196c29d81a0b0a1200',
  };
  assert.equal(E.verifyOfficialClaim('web', '0.1.0', '', claim.signature), true);
  assert.equal(E.verifyOfficialClaim('web', '0.1.1', '', claim.signature), false);
  assert.equal(E.verifyOfficialClaim('windows', '0.1.0', '', claim.signature), false);
  assert.equal(E.verifyOfficialClaim('web', '0.1.0', '0'.repeat(64), claim.signature), false);

  const envelope = E.parseEnvelope(E.encodeDeviceAnnounce(local.publicKey, local.privateKey, {
    deviceName: 'ecosys web',
    platform: 'web',
    officialClaim: claim,
  }));
  assert.equal(envelope.type, 'device.announce');
  assert.equal(envelope.payload.official, true);
  assert.equal(envelope.payload.signingKey, E.deviceSigningPublicKey(local.privateKey));
  assert.equal(
    E.verifyDeviceAnnounce(envelope.sender, envelope.payload.signingKey, envelope.payload.signingKeySignature),
    true,
  );
  const unsigned = E.parseEnvelope(E.encodeDeviceAnnounce(local.publicKey, local.privateKey, {
    deviceName: 'ecosys web',
    platform: 'web',
  }));
  assert.equal(unsigned.payload.official, false);

  // A binding signature from another device ID or key is rejected.
  assert.equal(
    E.verifyDeviceAnnounce('noise-' + 'f'.repeat(64), envelope.payload.signingKey, envelope.payload.signingKeySignature),
    false,
  );
  // Tampering with the signing key inside a parsed envelope fails closed.
  const broken = JSON.parse(E.decodeUtf8(E.encodeDeviceAnnounce(local.publicKey, local.privateKey, {
    deviceName: 'ecosys web',
    platform: 'web',
  })));
  broken.payload.signingKey = '11'.repeat(32);
  assert.throws(() => E.parseEnvelope(JSON.stringify(broken)), /binding/i);
});
