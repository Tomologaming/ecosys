import test from 'node:test';
import assert from 'node:assert/strict';
import { JSDOM, VirtualConsole } from 'jsdom';
import { webcrypto } from 'node:crypto';
import crypto from 'node:crypto';
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { dirname, extname, join, normalize, resolve } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const webRoot = resolve(here, '..', '..');
const MIME = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.png': 'image/png',
  '.css': 'text/css; charset=utf-8',
};

function startStaticServer() {
  const server = createServer(async (req, res) => {
    try {
      const urlPath = new URL(req.url, 'http://127.0.0.1').pathname;
      const relative = urlPath === '/' || urlPath === '/index.html' ? 'index.html' : urlPath.replace(/^\/+/, '');
      const filePath = resolve(webRoot, normalize(relative));
      if (!filePath.startsWith(webRoot)) {
        res.writeHead(403).end();
        return;
      }
      const body = await readFile(filePath);
      res.writeHead(200, { 'content-type': MIME[extname(filePath)] || 'application/octet-stream' });
      res.end(body);
    } catch {
      res.writeHead(404).end();
    }
  });
  return new Promise(resolvePromise => {
    server.listen(0, '127.0.0.1', () => resolvePromise({ server, port: server.address().port }));
  });
}

const sleep = ms => new Promise(r => setTimeout(r, ms));

test('browser flow: Web Bluetooth + Noise XX + SAS + encrypted file sending', { timeout: 30000 }, async () => {
  const { server, port } = await startStaticServer();
  const errors = [];
  const virtualConsole = new VirtualConsole();
  virtualConsole.on('jsdomError', err => errors.push('jsdomError: ' + err.message));
  virtualConsole.on('error', (...args) => errors.push('console.error: ' + args.join(' ')));

  let dom;
  try {
    dom = await JSDOM.fromURL(`http://127.0.0.1:${port}/`, {
      runScripts: 'dangerously',
      resources: 'usable',
      pretendToBeVisual: true,
      virtualConsole,
      beforeParse(window) {
        Object.defineProperty(window, 'crypto', { value: webcrypto, configurable: true });
        Object.defineProperty(window, 'isSecureContext', { value: true, configurable: true });
        Object.defineProperty(window.navigator, 'bluetooth', {
          value: { requestDevice: async () => makeDevice() },
          configurable: true,
        });
        window.HTMLDialogElement.prototype.showModal = function () { this.setAttribute('open', ''); };
        window.HTMLDialogElement.prototype.close = function () { this.removeAttribute('open'); };
        window.File = File;
        window.URL.createObjectURL = () => 'blob:mock';
        window.URL.revokeObjectURL = () => {};

        const peer = {
          log: [],
          packetsHex: [],
          received: [],
          clientHello: null,
          sas: null,
          sasText: null,
          offer: null,
        };
        window.__peer = peer;

        function toHex(bytes) {
          return Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('');
        }

        function makeDevice() {
          const E = window.EcosysNoise;
          const MAX_PACKET = 64; // simulated negotiated ATT payload
          const listeners = {};
          let rxListener = null;
          const tx = {
            properties: { writeWithoutResponse: true },
            writeValueWithoutResponse: async packet => { await handlePacket(packet); },
            writeValueWithResponse: async packet => { await handlePacket(packet); },
          };
          const rx = {
            value: null,
            startNotifications: async () => {},
            addEventListener: (type, cb) => { if (type === 'characteristicvaluechanged') rxListener = cb; },
            removeEventListener: () => { rxListener = null; },
            notify(packet) {
              rx.value = new window.DataView(packet.buffer.slice(packet.byteOffset, packet.byteOffset + packet.byteLength));
              if (rxListener) rxListener({ target: rx });
            },
          };

          let responder = null;
          let pending = null;
          let session = null;
          let reassembler = null;
          let phase = 'handshake';
          const offerState = { bytes: [], localPub: null };

          async function sendRaw(message) {
            const writer = new E.BleFrameWriter(message);
            while (!writer.isDone()) {
              const packet = writer.nextPacket(MAX_PACKET);
              peer.packetsHex.push(toHex(packet));
              rx.notify(packet);
              await sleep(0);
            }
          }

          async function sendEnvelope(bytes) {
            await sendRaw(session.encryptFrame(bytes));
          }

          async function handlePacket(packet) {
            peer.packetsHex.push(toHex(packet));
            let message;
            try {
              message = reassembler.push(new window.Uint8Array(packet));
            } catch (err) {
              peer.log.push('fragment-error:' + err.message);
              return;
            }
            if (!message) return;
            if (phase === 'handshake') {
              responder.readMessage(message);
              await sendRaw(responder.writeMessage());
              phase = 'wait-m3';
              return;
            }
            if (phase === 'wait-m3') {
              responder.readMessage(message);
              pending = responder.finish();
              responder = null;
              peer.sas = pending.pairingCodeValue;
              peer.sasText = pending.pairingCode;
              phase = 'pairing';
              peer.log.push('handshake-complete');
              return;
            }
            if (phase === 'pairing') {
              pending.receivePairConfirmation(message);
              peer.log.push('browser-sas-confirmed');
              // The simulated native user confirms the same SAS right after.
              await sendRaw(pending.sendPairConfirmation());
              session = pending.authorize();
              pending = null;
              phase = 'secure';
              peer.log.push('authorized');
              const hello = E.encodeHello(offerState.localPub, {
                deviceName: 'Test PC',
                platform: 'windows',
                capabilities: ['hello', 'file.offer', 'file.ack', 'file.finish'],
              });
              await sendEnvelope(hello);
              return;
            }
            const plaintext = session.decryptFrame(message);
            const env = session.validateEnvelope(plaintext);
            peer.log.push('env:' + env.type);
            const payload = env.payload;
            if (env.type === 'hello') {
              peer.clientHello = payload;
            } else if (env.type === 'file.offer' || env.type === 'file.start') {
              peer.offer = { ...payload };
              offerState.bytes = [];
              await sendEnvelope(E.encodeFileControl('file.accept', offerState.localPub, payload.transferId));
            } else if (env.type === 'file.chunk') {
              offerState.bytes.push(new Uint8Array(Buffer.from(payload.data, 'base64')));
              await sendEnvelope(E.encodeFileAck(offerState.localPub, payload.transferId, payload.index));
            } else if (env.type === 'file.finish') {
              let total = 0;
              for (const b of offerState.bytes) total += b.length;
              const all = new Uint8Array(total);
              let offset = 0;
              for (const b of offerState.bytes) { all.set(b, offset); offset += b.length; }
              const digestBytes = new Uint8Array(await webcrypto.subtle.digest('SHA-256', all));
              const digest = Array.from(digestBytes, b => b.toString(16).padStart(2, '0')).join('');
              if (digest !== peer.offer.sha256 || digest !== payload.sha256 || all.length !== peer.offer.size) {
                await sendEnvelope(E.encodeFileError(offerState.localPub, payload.transferId, 'hash_mismatch'));
              } else {
                peer.received.push({ name: peer.offer.fileName, bytes: Array.from(all), sha256: digest });
                await sendEnvelope(E.encodeFileComplete(offerState.localPub, payload.transferId, digest));
              }
            }
          }

          const device = {
            name: 'Test PC',
            gatt: {
              connected: false,
              connect: async () => {
                device.gatt.connected = true;
                const keypair = E.generateStaticKeypair();
                offerState.localPub = keypair.publicKey;
                responder = new E.NoiseHandshake('responder', keypair.privateKey);
                reassembler = new E.BleFrameReassembler();
                return {
                  getPrimaryService: async () => ({
                    getCharacteristic: async uuid => (uuid.toLowerCase().includes('-0003-') ? tx : rx),
                  }),
                };
              },
              disconnect: () => {
                device.gatt.connected = false;
                for (const cb of (listeners.gattserverdisconnected || [])) cb({ type: 'gattserverdisconnected' });
              },
            },
            addEventListener: (type, cb) => { (listeners[type] ||= []).push(cb); },
            removeEventListener: (type, cb) => { listeners[type] = (listeners[type] || []).filter(x => x !== cb); },
          };
          return device;
        }
      },
    });

    const window = dom.window;
    const document = window.document;
    await new Promise(resolvePromise => window.addEventListener('load', resolvePromise));
    await sleep(100);

    const $ = id => document.getElementById(id);
    const waitFor = async (fn, ms = 15000) => {
      const start = Date.now();
      while (Date.now() - start < ms) {
        if (fn()) return;
        await sleep(25);
      }
      throw new Error('timeout waiting for UI state');
    };

    assert.equal(typeof window.EcosysNoise, 'object');
    assert.equal($('sendButton').disabled, true);

    const fileA = crypto.randomBytes(70000);
    const fileB = Buffer.from('Geheime Notiz 12345\n', 'utf8');
    const files = [
      new File([fileA], 'bericht.bin', { type: 'application/octet-stream' }),
      new File([fileB], 'notiz.txt', { type: 'text/plain' }),
    ];
    Object.defineProperty($('filePicker'), 'files', { value: files, configurable: true });
    $('filePicker').dispatchEvent(new window.Event('change'));
    await sleep(50);
    assert.equal($('queueCount').textContent, '2 Dateien');

    // Connect: the browser must start Noise XX and stop before any plaintext.
    $('connectButton').click();
    await waitFor(() => $('sasDialog').hasAttribute('open'));
    assert.match($('sasCode').textContent, /^\d{4} \d{4}$/);
    assert.equal($('sasCode').textContent, window.__peer.sasText);
    assert.equal($('sendButton').disabled, true, 'sending must stay blocked until SAS is confirmed');

    $('sasConfirm').click();
    await waitFor(() => $('secureName').textContent.includes('SAS bestätigt'));
    await waitFor(() => window.__peer.clientHello !== null);
    assert.equal(window.__peer.clientHello.deviceName, 'ecosys web');
    assert.equal($('sendButton').disabled, false);

    $('sendButton').click();
    await waitFor(() => window.__peer.received.length === 2);
    await waitFor(() => document.querySelectorAll('.file-state.sent').length === 2 && $('sendLabel').textContent === 'Dateien auswählen');

    const received = window.__peer.received;
    const expectedA = crypto.createHash('sha256').update(fileA).digest('hex');
    const expectedB = crypto.createHash('sha256').update(fileB).digest('hex');
    assert.equal(received[0].name, 'bericht.bin');
    assert.equal(received[0].sha256, expectedA);
    assert.equal(received[0].bytes.length, fileA.length);
    assert.equal(received[1].name, 'notiz.txt');
    assert.equal(received[1].sha256, expectedB);
    assert.equal(received[1].bytes.length, fileB.length);
    assert.ok($('transferText').textContent.includes('bestätigt'));

    // No file name, note text or file content is visible on the wire.
    const wire = window.__peer.packetsHex.join('');
    for (const needle of [
      'bericht.bin',
      'notiz.txt',
      Buffer.from('bericht.bin').toString('hex'),
      Buffer.from('Geheime Notiz').toString('hex'),
      fileA.subarray(0, 16).toString('hex'),
    ]) {
      assert.ok(!wire.includes(needle), 'plaintext leaked on wire: ' + needle);
    }

    $('connectButton').click();
    await waitFor(() => $('stateTitle').textContent.includes('getrennt'));
    assert.match($('stateTitle').textContent, /getrennt/);
    assert.equal($('sendButton').disabled, true);
    assert.equal($('secureName').textContent, '—');
    if (window.__peer.log.some(entry => entry.startsWith('fragment-error'))) {
      throw new Error('peer saw invalid BLE fragments');
    }
    assert.deepEqual(errors, []);
  } finally {
    try { dom?.window?.close(); } catch {}
    server.close();
  }
});
