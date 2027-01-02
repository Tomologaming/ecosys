// ecosys /web app logic: local file selection, Web Bluetooth GATT transport,
// Noise-XX handshake + SAS confirmation and authenticated file sending and
// receiving with signed SHA-256 verification and browser download saving.
(() => {
  'use strict';

  const E = window.EcosysNoise;

  // Ecosys BLE UUIDs, identical across the native BLE implementations.
  const SERVICE = '6e6f4d4f-0002-4d4f-4d4f-45434f595300';
  const TX = '6e6f4d4f-0003-4d4f-4d4f-45434f595300';
  const RX = '6e6f4d4f-0004-4d4f-4d4f-45434f595300';
  const FILE_CHUNK = 32 * 1024;
  const MIN_PACKET = 20;
  const MAX_WRITE_PACKET = 512;
  const HANDSHAKE_TIMEOUT_MS = 45000;
  const PAIRING_TIMEOUT_MS = 90000;
  const ACCEPT_TIMEOUT_MS = 120000;
  const TRANSFER_STEP_TIMEOUT_MS = 90000;
  const MAX_ATTEMPTS = 3;
  const OFFICIAL_TIMEOUT_MS = 5000;
  const OFFICIAL_ONLY_KEY = 'ecosys.requireOfficialClients';

  const queue = [];

  const state = {
    device: null,
    tx: null,
    rx: null,
    reassembler: null,
    maxPacket: MIN_PACKET,
    identity: null,
    handshake: null,
    pending: null,
    session: null,
    phase: 'disconnected',
    localConfirmed: false,
    remoteConfirmed: false,
    peerName: null,
    peerOfficial: null,
    officialOnly: false,
    buildClaim: null,
    mode: 'send',
    transfer: null,
    sendQueue: [],
    sending: false,
    stopSending: false,
    connecting: false,
    peerSigningKeys: new Map(),
    incoming: null,
    receivedItems: [],
    completedTransfers: new Map(),
    timers: { handshake: null, pairing: null, transfer: null, official: null },
    writeChain: Promise.resolve(),
    messageChain: Promise.resolve(),
    toastTimer: null,
  };

  const $ = id => document.getElementById(id);
  const filePicker = $('filePicker');
  const dropzone = $('dropzone');
  const queueNode = $('queue');
  const sasDialog = $('sasDialog');
  const help = $('helpDialog');

  const formatBytes = n => {
    if (!n) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    let i = 0, v = n;
    while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
    return `${v.toLocaleString('de-DE', { maximumFractionDigits: i ? 1 : 0 })} ${units[i]}`;
  };

  function uid() {
    if (crypto.randomUUID) return crypto.randomUUID();
    return `${Date.now()}-${Math.random().toString(16).slice(2)}`;
  }

  function toast(message, kind = '') {
    const el = $('toast');
    el.textContent = message;
    el.className = `toast show ${kind}`;
    clearTimeout(state.toastTimer);
    state.toastTimer = setTimeout(() => { el.className = 'toast'; }, 4600);
  }

  function setState(title, text, connected = false) {
    $('stateTitle').textContent = title;
    $('stateText').textContent = text;
    $('connectionName').textContent = connected ? (state.device?.name || 'Ecosys-Gerät') : '—';
    $('stateIcon').classList.toggle('connected', connected);
    const label = $('connectButton').querySelector('span');
    if (label) label.textContent = connected || state.phase !== 'disconnected' ? 'Verbindung trennen' : 'Bluetooth-Gerät suchen';
    $('connectButton').classList.toggle('btn-primary', connected);
    $('connectButton').classList.toggle('btn-secondary', !connected);
    updateSecureLine();
    updateSendControls();
  }

  function updateSecureLine() {
    const el = $('secureName');
    if (!el) return;
    if (state.phase === 'secure' && state.session?.isActive()) {
      let suffix = ' · Build-Status unbekannt';
      if (state.peerOfficial) {
        suffix = state.peerOfficial.official
          ? ` · offizieller Build${state.peerOfficial.version ? ' v' + state.peerOfficial.version : ''}`
          : ' · kein offizieller Build';
      }
      el.textContent = `Noise XX · SAS bestätigt${suffix}`;
    }
    else if (state.phase === 'pairing') el.textContent = 'SAS-Code wird geprüft';
    else if (state.phase === 'handshaking') el.textContent = 'Handshake läuft';
    else el.textContent = '—';
  }

  function updatePeerIntegrityUi() {
    const warning = $('peerOfficialWarning');
    const info = state.peerOfficial;
    if (warning) {
      if (state.phase === 'secure' && info && !info.official) {
        warning.textContent = `Warnung: Das Gegenüber ist kein offizieller Ecosys-Build${info.version ? ' (v' + info.version + ')' : ''}. Verbindung nicht verifiziert.`;
        warning.hidden = false;
      } else if (state.phase === 'secure' && !info) {
        warning.textContent = 'Build-Status des Gegenübers noch unbekannt. Warte auf die Build-Ankündigung …';
        warning.hidden = false;
      } else {
        warning.textContent = '';
        warning.hidden = true;
      }
    }
    const checkbox = $('officialOnly');
    if (checkbox) checkbox.checked = state.officialOnly;
    updateSecureLine();
  }

  function updateBuildStatusUi() {
    const el = $('buildStatus');
    if (!el) return;
    el.textContent = state.buildClaim
      ? `Ecosys Web · offizieller Build v${state.buildClaim.version}`
      : 'Ecosys Web · inoffizieller Build (kein gültiger Build-Ausweis)';
  }

  async function loadBuildAttestation() {
    try {
      if (typeof fetch !== 'function') return;
      const response = await fetch('ecosys-build.json', { cache: 'no-store' });
      if (!response.ok) return;
      const value = await response.json();
      const verified = E.verifyBuildAttestation(value);
      if (verified && verified.platform === 'web') {
        state.buildClaim = verified;
      }
    } catch {
      // Missing or invalid attestation means this is not an official build.
    } finally {
      updateBuildStatusUi();
    }
  }

  function handlePeerAnnounce(payload, envelope) {
    if (envelope?.sender && typeof payload.signingKey === 'string') {
      state.peerSigningKeys.set(envelope.sender, payload.signingKey);
    }
    const official = payload.official === true &&
      E.verifyOfficialClaim(payload.platform, payload.officialVersion || '', payload.officialArtifactSha256 || '', payload.officialSignature || '');
    state.peerOfficial = {
      official,
      version: official ? payload.officialVersion : (payload.officialVersion || null),
      platform: payload.platform,
    };
    clearTimer('official');
    updatePeerIntegrityUi();
    if (official) {
      toast(`Offizieller Ecosys-Build des Gegenübers bestätigt${payload.officialVersion ? ' (v' + payload.officialVersion + ')' : ''}.`, 'info');
    } else {
      toast('Warnung: Das Gegenüber ist kein offizieller Ecosys-Build. Verbindung nicht verifiziert.', 'error');
      if (state.officialOnly) {
        failSession('Nur offizielle Clients zugelassen: Die Verbindung zu einem nicht offiziellen Client wurde getrennt.');
      }
    }
  }

  function iconFor(file) {
    const ext = (file.name.split('.').pop() || 'FILE').toUpperCase().slice(0, 4);
    return ext === 'JPEG' ? 'JPG' : ext;
  }

  function canShareFiles() {
    try {
      return !!(navigator.share && navigator.canShare && queue.length &&
        navigator.canShare({ files: queue.map(x => x.file) }));
    } catch {
      return false;
    }
  }

  function updateSendControls() {
    const sendButton = $('sendButton');
    const sendLabel = $('sendLabel');
    const ready = queue.filter(x => x.state === 'ready' || x.state === 'error' || !x.state).length;
    const secure = state.phase === 'secure' && !!state.session && state.session.isActive();
    const busy = !!state.transfer || state.sending;
    const live = secure && ready > 0 && !busy;

    sendButton.disabled = !live;
    if (state.phase === 'disconnected') {
      sendLabel.textContent = 'Sicherer Kanal fehlt';
      $('sendHint').textContent = 'Senden ist nur nach authentifizierter Noise-XX-Sitzung und bestätigtem SAS-Code möglich. Es gibt keinen Klartext-Fallback.';
    } else if (state.phase === 'handshaking') {
      sendLabel.textContent = 'Noise-XX-Handshake läuft';
      $('sendHint').textContent = 'Der verschlüsselte Kanal wird aufgebaut. Senden bleibt bis zur Bestätigung gesperrt.';
    } else if (state.phase === 'pairing') {
      sendLabel.textContent = 'SAS-Code bestätigen';
      $('sendHint').textContent = 'Vergleiche den SAS-Code auf beiden Geräten und bestätige ihn. Erst danach wird gesendet.';
    } else if (busy) {
      sendLabel.textContent = 'Übertragung läuft …';
      $('sendHint').textContent = 'Dateien werden einzeln verschlüsselt übertragen und vom Gerät bestätigt.';
    } else if (ready === 0) {
      sendLabel.textContent = 'Dateien auswählen';
      $('sendHint').textContent = 'Sicherer Kanal steht. Wähle Dateien aus, um sie verschlüsselt zu senden.';
    } else {
      sendLabel.textContent = `Senden (${ready})`;
      $('sendHint').textContent = 'Dateien werden als verschlüsselte Noise-XX-Frames gesendet. Das Gerät muss jedes Angebot zuerst annehmen.';
    }
    $('shareButton').hidden = !canShareFiles();
    $('clearQueue').hidden = queue.length === 0 || busy;
  }

  function renderQueue() {
    queueNode.replaceChildren();
    const total = queue.reduce((n, x) => n + x.file.size, 0);
    $('queueCount').textContent = `${queue.length} ${queue.length === 1 ? 'Datei' : 'Dateien'}`;
    $('queueSize').textContent = formatBytes(total);
    updateSendControls();

    if (!queue.length) {
      const empty = document.createElement('div');
      empty.className = 'empty-queue';
      empty.textContent = 'Noch keine Dateien ausgewählt.';
      queueNode.append(empty);
      return;
    }

    queue.forEach(item => {
      const row = document.createElement('div');
      row.className = 'file-row';

      const isImage = item.file.type.startsWith('image/');
      const thumb = document.createElement(isImage ? 'img' : 'div');
      thumb.className = isImage ? 'thumb' : 'thumb type';
      if (isImage) {
        if (!item.url) item.url = URL.createObjectURL(item.file);
        thumb.src = item.url;
        thumb.alt = `Vorschau von ${item.file.name}`;
      } else {
        thumb.textContent = iconFor(item.file);
        thumb.setAttribute('aria-hidden', 'true');
      }

      const meta = document.createElement('div');
      meta.className = 'file-meta';
      const name = document.createElement('div');
      name.className = 'file-name';
      name.textContent = item.file.name;
      name.title = item.file.name;
      const detail = document.createElement('div');
      detail.className = 'file-detail';
      detail.textContent = item.file.type || 'Datei';
      meta.append(name, detail);
      if (item.state && item.state !== 'ready') {
        const status = document.createElement('div');
        status.className = `file-state ${item.state}`;
        status.textContent = item.note || (item.state === 'sending' ? 'Wird gesendet …' : item.state === 'sent' ? 'Gesendet' : 'Fehler');
        meta.append(status);
      }

      const size = document.createElement('span');
      size.className = 'file-size';
      size.textContent = formatBytes(item.file.size);

      const remove = document.createElement('button');
      remove.className = 'remove';
      remove.type = 'button';
      remove.setAttribute('aria-label', `${item.file.name} aus der Auswahl entfernen`);
      remove.textContent = '×';
      remove.disabled = item.state === 'sending';
      remove.addEventListener('click', () => removeItem(item.id));

      row.append(thumb, meta, size, remove);
      queueNode.append(row);
    });
  }

  function addFiles(list) {
    const existing = new Set(queue.map(x => `${x.file.name}|${x.file.size}|${x.file.lastModified}`));
    let added = 0;
    for (const file of Array.from(list || [])) {
      const key = `${file.name}|${file.size}|${file.lastModified}`;
      if (existing.has(key)) continue;
      existing.add(key);
      queue.push({ id: uid(), file, url: null, state: 'ready', note: '' });
      added++;
    }
    renderQueue();
    if (added) toast(`${added} ${added === 1 ? 'Datei' : 'Dateien'} hinzugefügt.`, 'info');
  }

  function removeItem(id) {
    const i = queue.findIndex(x => x.id === id);
    if (i < 0) return;
    if (queue[i].state === 'sending') return;
    if (queue[i].url) URL.revokeObjectURL(queue[i].url);
    queue.splice(i, 1);
    renderQueue();
  }

  filePicker.addEventListener('change', e => {
    addFiles(e.target.files);
    filePicker.value = '';
  });
  dropzone.addEventListener('keydown', e => {
    if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault();
      filePicker.click();
    }
  });
  ['dragenter', 'dragover'].forEach(type => dropzone.addEventListener(type, e => {
    e.preventDefault();
    dropzone.classList.add('is-over');
  }));
  ['dragleave', 'drop'].forEach(type => dropzone.addEventListener(type, e => {
    e.preventDefault();
    dropzone.classList.remove('is-over');
  }));
  dropzone.addEventListener('drop', e => addFiles(e.dataTransfer?.files));

  $('clearQueue').addEventListener('click', () => {
    if (state.transfer || state.sending) return;
    queue.forEach(x => { if (x.url) URL.revokeObjectURL(x.url); });
    queue.splice(0);
    renderQueue();
    $('transferStatus').classList.remove('show');
  });

  // ---------------------------------------------------------------------
  // Progress UI
  // ---------------------------------------------------------------------

  function setProgress(pct, text, showCancel = false) {
    const clamped = Math.max(0, Math.min(100, pct));
    $('transferStatus').classList.add('show');
    $('progressBar').style.width = `${clamped}%`;
    $('progress').setAttribute('aria-valuenow', String(Math.round(clamped)));
    $('transferText').textContent = text;
    $('cancelTransfer').hidden = !showCancel;
    $('cancelTransfer').disabled = false;
  }

  // ---------------------------------------------------------------------
  // Mode switch (send / receive)
  // ---------------------------------------------------------------------

  function setMode(mode) {
    state.mode = mode === 'receive' ? 'receive' : 'send';
    const sendTab = $('modeSend');
    const receiveTab = $('modeReceive');
    if (sendTab && receiveTab) {
      const receiving = state.mode === 'receive';
      sendTab.classList.toggle('active', !receiving);
      receiveTab.classList.toggle('active', receiving);
      sendTab.setAttribute('aria-selected', String(!receiving));
      receiveTab.setAttribute('aria-selected', String(receiving));
      $('sendPanel').hidden = receiving;
      $('receivePanel').hidden = !receiving;
    }
    updateSendControls();
    renderIncoming();
  }

  function renderIncoming() {
    const empty = $('incomingEmpty');
    const offerBox = $('incomingOffer');
    const list = $('receivedList');
    if (!empty || !offerBox || !list) return;
    const incoming = state.incoming;
    empty.hidden = !!incoming || state.receivedItems.length > 0;
    offerBox.hidden = !incoming;
    if (incoming) {
      $('incomingName').textContent = incoming.fileName;
      $('incomingName').title = incoming.fileName;
      $('incomingSize').textContent = formatBytes(incoming.size);
      $('acceptOffer').hidden = incoming.stage !== 'offer';
      $('rejectOffer').hidden = incoming.stage !== 'offer';
      $('acceptOffer').disabled = incoming.stage !== 'offer';
      $('rejectOffer').disabled = incoming.stage !== 'offer';
      const progress = $('incomingProgress');
      const receiving = incoming.stage === 'receiving' || incoming.stage === 'verifying';
      progress.hidden = !receiving;
      progress.classList.toggle('show', receiving);
      if (incoming.stage === 'offer') {
        $('incomingDetail').textContent = 'Eingehendes Dateiangebot · signierte SHA-256-Prüfsumme bestätigt. Annahme nur nach deiner Zustimmung.';
      } else if (incoming.stage === 'receiving') {
        $('incomingDetail').textContent = 'Datei wird verschlüsselt empfangen und im Browser geprüft …';
      } else if (incoming.stage === 'verifying') {
        $('incomingDetail').textContent = 'Prüfsumme und Signatur werden geprüft …';
      } else if (incoming.stage === 'error') {
        $('incomingDetail').textContent = incoming.error || 'Empfang fehlgeschlagen.';
      }
      if (receiving) {
        const pct = incoming.size === 0 ? 100 : (incoming.receivedBytes / incoming.size) * 100;
        const clamped = Math.max(0, Math.min(100, pct));
        $('incomingProgressBar').style.width = `${clamped}%`;
        $('incomingProgressBarWrap').setAttribute('aria-valuenow', String(Math.round(clamped)));
        $('incomingProgressText').textContent = incoming.stage === 'verifying'
          ? `Prüfe ${incoming.fileName} …`
          : `Empfange ${incoming.fileName} · ${formatBytes(incoming.receivedBytes)} von ${formatBytes(incoming.size)} (${Math.round(clamped)} %)`;
      }
    }

    list.replaceChildren();
    if (!state.receivedItems.length) {
      if (!incoming) {
        const note = document.createElement('div');
        note.className = 'empty-queue';
        note.textContent = 'Noch keine Dateien empfangen.';
        list.append(note);
      }
      return;
    }
    state.receivedItems.forEach(item => {
      const row = document.createElement('div');
      row.className = 'file-row';
      const thumb = document.createElement('div');
      thumb.className = 'thumb type';
      thumb.textContent = iconFor({ name: item.fileName, type: '' });
      thumb.setAttribute('aria-hidden', 'true');
      const meta = document.createElement('div');
      meta.className = 'file-meta';
      const name = document.createElement('div');
      name.className = 'file-name';
      name.textContent = item.fileName;
      name.title = item.fileName;
      const detail = document.createElement('div');
      detail.className = 'file-detail';
      detail.textContent = `SHA-256 und Gerätesignatur geprüft${item.saved ? ' · gespeichert' : ''}`;
      meta.append(name, detail);
      const size = document.createElement('span');
      size.className = 'file-size';
      size.textContent = formatBytes(item.size);
      const save = document.createElement('button');
      save.className = 'btn btn-primary save-incoming';
      save.type = 'button';
      save.textContent = item.saved ? 'Erneut speichern' : 'Speichern';
      save.setAttribute('aria-label', `${item.fileName} über den Browser speichern`);
      save.addEventListener('click', () => downloadReceived(item));
      row.append(thumb, meta, size);
      const rowWrap = document.createElement('div');
      rowWrap.className = 'received-row';
      rowWrap.append(row, save);
      list.append(rowWrap);
    });
  }

  function downloadReceived(item) {
    if (!item.url) return;
    const link = document.createElement('a');
    link.href = item.url;
    link.download = item.fileName;
    link.rel = 'noopener';
    link.style.display = 'none';
    document.body.appendChild(link);
    link.click();
    link.remove();
    item.saved = true;
    renderIncoming();
    toast(`„${item.fileName}“ wird über den Browser-Download gespeichert.`, 'info');
  }

  // ---------------------------------------------------------------------
  // BLE transport + Noise-XX session
  // ---------------------------------------------------------------------

  function setTimer(name, ms, fn) {
    clearTimer(name);
    state.timers[name] = setTimeout(() => {
      state.timers[name] = null;
      fn();
    }, ms);
  }

  function clearTimer(name) {
    if (state.timers[name]) {
      clearTimeout(state.timers[name]);
      state.timers[name] = null;
    }
  }

  function clearAllTimers() {
    for (const name of Object.keys(state.timers)) clearTimer(name);
  }

  async function writePacket(packet) {
    const tx = state.tx;
    if (!tx) throw new Error('Keine aktive Bluetooth-Verbindung.');
    const label = 'GATT operation already in progress';
    for (let attempt = 0; attempt < 6; attempt++) {
      try {
        if (tx.properties?.writeWithoutResponse && typeof tx.writeValueWithoutResponse === 'function') {
          await tx.writeValueWithoutResponse(packet);
        } else if (typeof tx.writeValueWithResponse === 'function') {
          await tx.writeValueWithResponse(packet);
        } else {
          await tx.writeValue(packet);
        }
        return;
      } catch (err) {
        if (attempt < 5 && String(err?.message || err).includes(label)) {
          await new Promise(resolve => setTimeout(resolve, 25));
          continue;
        }
        throw err;
      }
    }
  }

  function sendBle(message) {
    if (!state.tx) return Promise.reject(new Error('Keine aktive Bluetooth-Verbindung.'));
    if (!(message instanceof Uint8Array) || message.length < 3) {
      return Promise.reject(new Error('Ungültige Nachricht zum Senden.'));
    }
    const writer = new E.BleFrameWriter(message);
    const packets = [];
    while (!writer.isDone()) packets.push(writer.nextPacket(state.maxPacket));

    const run = async () => {
      for (const packet of packets) {
        if (!state.tx || !state.device?.gatt?.connected) {
          throw new Error('Bluetooth-Verbindung getrennt.');
        }
        await writePacket(packet);
      }
    };
    const operation = state.writeChain.then(run, run);
    state.writeChain = operation.catch(() => {});
    return operation;
  }

  async function sendEnvelope(bytes) {
    if (!state.session || !state.session.isActive()) {
      throw new Error('Keine authentifizierte Noise-XX-Sitzung.');
    }
    const frame = state.session.encryptFrame(bytes);
    await sendBle(frame);
  }

  function onNotification(event) {
    const value = event?.target?.value;
    if (!value) return;
    const packet = new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
    if (!packet.length || !state.reassembler) return;
    // The native periphery fragments outgoing notifications to its negotiated
    // ATT payload size. Use the observed notification size as our conservative
    // upper bound for writes (capped at the Web Bluetooth 512-byte write limit).
    state.maxPacket = Math.max(MIN_PACKET, Math.min(MAX_WRITE_PACKET, Math.max(state.maxPacket, packet.length)));

    let message;
    try {
      message = state.reassembler.push(packet);
    } catch {
      failSession('Ungültiges BLE-Fragment empfangen. Verbindung wurde getrennt.');
      return;
    }
    if (!message) return;
    state.messageChain = state.messageChain
      .then(() => handleIncomingMessage(message))
      .catch(err => failSession(describeNoiseError(err)));
  }

  function describeNoiseError(err) {
    if (err?.code === 'pairing_rejected') return 'Das Gerät hat die SAS-Bestätigung abgelehnt. Verbindung wurde getrennt.';
    if (err?.code === 'invalid_handshake') return 'Noise-XX-Handshake ungültig. Verbindung wurde getrennt.';
    if (err?.code === 'decrypt_failed') return 'Verschlüsselter Frame konnte nicht authentifiziert werden. Verbindung wurde getrennt.';
    if (err?.code === 'invalid_message') return 'Ungültige oder nicht authentische Nachricht verworfen. Verbindung wurde getrennt.';
    return `Sicherheitsfehler: ${err?.message || err}. Verbindung wurde getrennt.`;
  }

  async function handleIncomingMessage(message) {
    if (state.phase === 'handshaking' && state.handshake) {
      state.handshake.readMessage(message);
      const finalMessage = state.handshake.writeMessage();
      await sendBle(finalMessage);
      const pending = state.handshake.finish();
      state.handshake = null;
      state.pending = pending;
      state.phase = 'pairing';
      state.localConfirmed = false;
      state.remoteConfirmed = false;
      clearTimer('handshake');
      setTimer('pairing', PAIRING_TIMEOUT_MS, async () => {
        try {
          if (state.pending && state.tx) await sendBle(state.pending.sendPairRejection());
        } catch {}
        failSession('SAS-Bestätigung abgelaufen. Verbindung wurde getrennt.');
      });
      showSasDialog(pending.pairingCode);
      setState('SAS-Code vergleichen', 'Vergleiche den achtstelligen Code mit der Anzeige auf dem Ecosys-Gerät.', true);
      return;
    }

    if (state.phase === 'pairing' && state.pending) {
      state.pending.receivePairConfirmation(message);
      state.remoteConfirmed = true;
      if (!state.localConfirmed) {
        setState('SAS auf dem Gerät bestätigt', 'Bestätige den Code jetzt auch im Browser, falls noch nicht geschehen.', true);
      }
      await maybeAuthorize();
      return;
    }

    if ((state.phase === 'secure' || state.phase === 'sending') && state.session) {
      const plaintext = state.session.decryptFrame(message);
      const envelope = state.session.validateEnvelope(plaintext);
      await handleEnvelope(envelope);
      return;
    }

    throw new E.NoiseError('Unerwartete Daten ohne aktive Noise-XX-Sitzung verworfen.', 'invalid_state');
  }

  function showSasDialog(code) {
    $('sasCode').textContent = code;
    $('sasConfirm').disabled = false;
    $('sasReject').disabled = false;
    if (!sasDialog.open) sasDialog.showModal();
  }

  function closeSasDialog() {
    if (sasDialog.open) sasDialog.close();
  }

  async function confirmSas() {
    if (!state.pending || state.localConfirmed || state.phase !== 'pairing') return;
    $('sasConfirm').disabled = true;
    $('sasReject').disabled = true;
    try {
      state.localConfirmed = true;
      const confirmation = state.pending.sendPairConfirmation();
      await sendBle(confirmation);
      closeSasDialog();
      if (!state.session) {
        setState('SAS bestätigt', 'Warte auf die verschlüsselte Gegenbestätigung des Geräts …', true);
      }
      await maybeAuthorize();
    } catch (err) {
      failSession(describeNoiseError(err));
    }
  }

  async function rejectSas() {
    const pending = state.pending;
    if (!pending) return;
    try {
      if (!pending.localRejected && !pending.remoteRejected && state.tx) {
        await sendBle(pending.sendPairRejection());
      }
    } catch {}
    closeSasDialog();
    failSession('SAS-Code abgelehnt. Verbindung wurde getrennt.');
  }

  async function maybeAuthorize() {
    if (!state.pending || !state.localConfirmed || !state.remoteConfirmed) return;
    const session = state.pending.authorize();
    state.pending = null;
    state.session = session;
    state.phase = 'secure';
    clearTimer('pairing');
    closeSasDialog();
    updateSecureLine();
    setState('Sicher verbunden', 'Noise XX authentifiziert. Verschlüsselte Dateiübertragung ist bereit.', true);
    const hello = E.encodeHello(state.identity.publicKey, {
      deviceName: 'ecosys web',
      platform: 'web',
      capabilities: ['hello', 'device.announce', 'file.offer', 'file.receive', 'file.ack', 'file.finish'],
    });
    await sendEnvelope(hello);
    state.peerOfficial = null;
    updatePeerIntegrityUi();
    const announce = E.encodeDeviceAnnounce(state.identity.publicKey, state.identity.privateKey, {
      deviceName: 'ecosys web',
      platform: 'web',
      officialClaim: state.buildClaim,
    });
    await sendEnvelope(announce);
    setTimer('official', OFFICIAL_TIMEOUT_MS, () => {
      if (state.phase !== 'secure' || state.peerOfficial) return;
      state.peerOfficial = { official: false, version: null, platform: null };
      updatePeerIntegrityUi();
      if (state.officialOnly) {
        failSession('Nur offizielle Clients zugelassen: Das Gerät hat keinen gültigen Build-Ausweis angekündigt.');
      } else {
        toast('Warnung: Kein Build-Ausweis vom Gegenüber erhalten. Verbindung nicht verifiziert.', 'error');
      }
    });
  }

  async function connectBluetooth() {
    if (state.device?.gatt?.connected || state.phase !== 'disconnected') {
      disconnectDevice();
      return;
    }
    if (!window.isSecureContext) {
      toast('Bluetooth und Verschlüsselung im Browser brauchen eine sichere HTTPS-Seite.', 'error');
      return;
    }
    if (!navigator.bluetooth) {
      if (await shareFromIOS()) return;
      showHelp();
      return;
    }
    if (!E || typeof crypto?.subtle?.digest !== 'function') {
      toast('Verschlüsselung im Browser ist nicht verfügbar (ecosys-noise.js oder WebCrypto fehlt).', 'error');
      return;
    }

    state.connecting = true;
    $('connectButton').disabled = true;
    const label = $('connectButton').querySelector('span');
    if (label) label.textContent = 'Geräteauswahl öffnen …';
    try {
      const device = await navigator.bluetooth.requestDevice({
        filters: [{ services: [SERVICE] }],
        optionalServices: [SERVICE],
      });
      device.addEventListener('gattserverdisconnected', onGattDisconnected);

      const server = await device.gatt.connect();
      const service = await server.getPrimaryService(SERVICE);
      const tx = await service.getCharacteristic(TX);
      const rx = await service.getCharacteristic(RX);
      await rx.startNotifications();

      state.device = device;
      state.tx = tx;
      state.rx = rx;
      state.reassembler = new E.BleFrameReassembler();
      state.maxPacket = MIN_PACKET;
      state.writeChain = Promise.resolve();
      state.messageChain = Promise.resolve();
      state.session = null;
      state.pending = null;
      state.handshake = null;
      state.localConfirmed = false;
      state.remoteConfirmed = false;
      state.peerName = null;
      state.stopSending = false;

      // Fresh in-memory identity per connection. It is never persisted, so each
      // connection is a first-time pairing with an explicit SAS comparison.
      state.identity = E.generateStaticKeypair();
      state.handshake = new E.NoiseHandshake('initiator', state.identity.privateKey);
      state.phase = 'handshaking';

      rx.addEventListener('characteristicvaluechanged', onNotification);
      setState(`${device.name || 'Ecosys-Gerät'} · Noise XX läuft`, 'Sende ersten Handshake-Schritt …', true);
      setTimer('handshake', HANDSHAKE_TIMEOUT_MS, () => failSession('Noise-XX-Handshake abgelaufen. Bitte erneut verbinden.'));

      const first = state.handshake.writeMessage();
      await sendBle(first);
      setState(`${device.name || 'Ecosys-Gerät'} · Noise XX läuft`, 'Warte auf Antwort des Ecosys-Geräts …', true);
      toast(`Verbunden mit ${device.name || 'Ecosys-Gerät'}. Verschlüsselter Kanal wird aufgebaut.`, 'info');
    } catch (err) {
      detachGatt();
      cleanupSession();
      if (err?.name === 'NotFoundError') {
        toast('Kein Gerät ausgewählt. Aktiviere Ecosys-Bluetooth und versuche es erneut.', 'info');
      } else {
        toast(`Bluetooth konnte nicht verbunden werden: ${err?.message || err}`, 'error');
      }
      setState('Noch nicht verbunden', 'Erst suchen, dann Gerät auswählen.');
    } finally {
      state.connecting = false;
      $('connectButton').disabled = false;
      updateSendControls();
    }
  }

  function detachGatt() {
    if (state.rx) {
      try { state.rx.removeEventListener('characteristicvaluechanged', onNotification); } catch {}
    }
    if (state.device) {
      try { state.device.removeEventListener('gattserverdisconnected', onGattDisconnected); } catch {}
    }
  }

  function onGattDisconnected() {
    detachGatt();
    cleanupSession();
    setState('Verbindung getrennt', 'Das Gerät ist nicht mehr verbunden.');
    hideProgressOnDisconnect();
    toast('Bluetooth-Verbindung getrennt.', 'info');
  }

  function disconnectDevice() {
    const device = state.device;
    detachGatt();
    cleanupSession();
    try { device?.gatt?.disconnect(); } catch {}
    setState('Verbindung getrennt', 'Das Gerät ist nicht mehr verbunden.');
    hideProgressOnDisconnect();
    toast('Bluetooth-Verbindung getrennt.', 'info');
  }

  function hideProgressOnDisconnect() {
    if (!state.transfer) $('transferStatus').classList.remove('show');
  }

  function cleanupSession() {
    clearAllTimers();
    closeSasDialog();
    state.peerOfficial = null;
    updatePeerIntegrityUi();
    if (state.pending) {
      try { state.pending.close(); } catch {}
      state.pending = null;
    }
    if (state.session) {
      try { state.session.close(); } catch {}
      state.session = null;
    }
    if (state.handshake) {
      try { state.handshake.close(); } catch {}
      state.handshake = null;
    }
    if (state.identity) {
      try { state.identity.privateKey.fill(0); } catch {}
      state.identity = null;
    }
    state.peerSigningKeys.clear();
    state.completedTransfers.clear();
    if (state.incoming) {
      for (const chunk of state.incoming.chunksData || []) {
        if (chunk instanceof Uint8Array) chunk.fill(0);
      }
      state.incoming = null;
    }
    renderIncoming();
    if (state.transfer) {
      const transfer = state.transfer;
      state.transfer = null;
      clearTimer('transfer');
      if (transfer.item) {
        if (transfer.item.state === 'sending') {
          transfer.item.state = 'error';
          transfer.item.note = 'Verbindung getrennt';
        }
      }
      if (transfer.resolve) transfer.resolve(false);
    }
    for (const item of state.sendQueue) {
      if (item.state === 'queued') item.state = 'ready';
    }
    state.sendQueue = [];
    state.sending = false;
    state.stopSending = false;
    state.localConfirmed = false;
    state.remoteConfirmed = false;
    state.peerName = null;
    state.phase = 'disconnected';
    if (state.reassembler) state.reassembler.reset();
    state.reassembler = null;
    state.identity = null;
    state.maxPacket = MIN_PACKET;
    state.messageChain = Promise.resolve();
    state.writeChain = Promise.resolve();
    state.device = null;
    state.tx = null;
    state.rx = null;
    updateSecureLine();
    renderQueue();
  }

  function failSession(message) {
    if (state.phase === 'disconnected' && !state.session && !state.pending && !state.handshake) return;
    toast(message, 'error');
    const device = state.device;
    detachGatt();
    cleanupSession();
    try { device?.gatt?.disconnect(); } catch {}
    setState('Sicherheitsfehler', message);
    hideProgressOnDisconnect();
  }

  // ---------------------------------------------------------------------
  // Authenticated envelopes + file sending
  // ---------------------------------------------------------------------

  async function handleEnvelope(envelope) {
    const payload = envelope.payload;
    switch (envelope.type) {
      case 'hello':
        state.peerName = payload.deviceName;
        toast(`${payload.deviceName} (${payload.platform}) ist Noise-authentifiziert.`, 'info');
        break;
      case 'device.announce':
        handlePeerAnnounce(payload, envelope);
        break;
      case 'file.accept':
        if (state.transfer && state.transfer.transferId === payload.transferId && state.transfer.stage === 'awaiting-accept') {
          clearTimer('transfer');
          state.transfer.stage = 'sending';
          await sendNextChunk();
        }
        break;
      case 'file.reject':
        if (state.transfer && state.transfer.transferId === payload.transferId) {
          failTransfer('Das Gerät hat die Datei abgelehnt.', 'declined', false);
        }
        break;
      case 'file.ack':
        if (state.transfer && state.transfer.transferId === payload.transferId) {
          await handleChunkAck(payload.index);
        }
        break;
      case 'file.complete':
        if (state.transfer && state.transfer.transferId === payload.transferId) {
          if (payload.sha256 !== state.transfer.sha256) {
            failTransfer('Das Gerät meldet eine andere Prüfsumme. Datei gilt als nicht gesendet.', 'hash_mismatch', true);
          } else if (state.transfer.stage === 'awaiting-complete') {
            finishTransferSuccess();
          }
        } else if (state.incoming && state.incoming.transferId === payload.transferId) {
          await handleIncomingFinish(payload, false);
        }
        break;
      case 'file.cancel':
        if (state.transfer && state.transfer.transferId === payload.transferId) {
          failTransfer('Das Gerät hat die Übertragung abgebrochen.', 'cancelled', false);
        } else if (state.incoming && state.incoming.transferId === payload.transferId) {
          failIncomingTransfer('Das Gerät hat den Empfang abgebrochen.', 'cancelled', false);
        }
        break;
      case 'file.error':
        if (state.transfer && state.transfer.transferId === payload.transferId) {
          failTransfer(`Das Gerät meldet einen Fehler: ${payload.code}${payload.message ? ` (${payload.message})` : ''}.`, payload.code, false);
        } else if (state.incoming && state.incoming.transferId === payload.transferId) {
          failIncomingTransfer(`Das Gerät meldet einen Fehler: ${payload.code}${payload.message ? ` (${payload.message})` : ''}.`, payload.code, false);
        }
        break;
      case 'file.chunk':
        await handleIncomingChunk(payload);
        break;
      case 'file.finish':
        await handleIncomingFinish(payload, true);
        break;
      case 'file.offer':
      case 'file.start':
        await handleIncomingOffer(payload, envelope.sender);
        break;
      default:
        // hello.ack, ping, pong, text, receipt, clipboard.* and unexpected file
        // control messages are validated by the session but not used by /web.
        break;
    }
  }

  async function sha256Hex(buffer) {
    const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', buffer));
    let out = '';
    for (const byte of digest) out += byte.toString(16).padStart(2, '0');
    return out;
  }

  // ---------------------------------------------------------------------
  // Authenticated file receiving (signed offer + explicit consent)
  // ---------------------------------------------------------------------

  async function sendFileErrorBestEffort(transferId, code, message) {
    if (!state.session?.isActive() || !state.identity) return;
    try {
      const safeCode = E.FILE_ERROR_CODES.includes(code) ? code : 'protocol_error';
      await sendEnvelope(E.encodeFileError(state.identity.publicKey, transferId, safeCode, message));
    } catch {
      // Best effort; the peer also sees a timeout or disconnect.
    }
  }

  async function rejectIncomingOfferReason(transferId, reason, code = 'invalid_transfer') {
    toast(reason, 'error');
    await sendFileErrorBestEffort(transferId, code, undefined);
  }

  async function handleIncomingOffer(payload, sender) {
    if (state.incoming) {
      await sendFileErrorBestEffort(payload.transferId, 'busy', undefined);
      toast('Zweites Dateiangebot während eines laufenden Empfangs abgelehnt.', 'info');
      return;
    }
    if (state.transfer || state.sending) {
      await sendFileErrorBestEffort(payload.transferId, 'busy', undefined);
      toast('Dateiangebot abgelehnt: Im Browser läuft bereits ein Dateiversand.', 'info');
      return;
    }
    const pinned = state.peerSigningKeys.get(sender);
    if (!pinned) {
      await rejectIncomingOfferReason(payload.transferId, 'Dateiangebot abgelehnt: Der Geräteschlüssel des Absenders wurde noch nicht bestätigt.');
      return;
    }
    if (payload.signer !== pinned) {
      await rejectIncomingOfferReason(payload.transferId, 'Dateiangebot abgelehnt: Die Prüfsumme ist nicht an den angekündigten Geräteschlüssel gebunden – möglicherweise manipuliert.');
      return;
    }
    state.incoming = {
      transferId: payload.transferId,
      fileName: payload.fileName,
      size: payload.size,
      chunks: payload.chunks,
      sha256: payload.sha256,
      signer: payload.signer,
      signature: payload.signature,
      sender,
      stage: 'offer',
      chunksData: [],
      receivedBytes: 0,
      nextIndex: 0,
      error: '',
    };
    setMode('receive');
    renderIncoming();
    toast(`Eingehendes Dateiangebot von ${state.peerName || 'Ecosys-Gerät'}: „${payload.fileName}“. Bitte ausdrücklich annehmen.`, 'info');
  }

  async function acceptIncomingOffer() {
    const incoming = state.incoming;
    if (!incoming || incoming.stage !== 'offer' || !state.session?.isActive() || !state.identity) return;
    incoming.stage = 'receiving';
    renderIncoming();
    try {
      await sendEnvelope(E.encodeFileControl('file.accept', state.identity.publicKey, incoming.transferId));
    } catch (err) {
      failIncomingTransfer(`Annahme konnte nicht gesendet werden: ${err?.message || err}`, 'protocol_error', false);
    }
  }

  async function rejectIncomingOffer() {
    const incoming = state.incoming;
    if (!incoming || incoming.stage !== 'offer') return;
    const transferId = incoming.transferId;
    clearActiveIncoming();
    if (state.session?.isActive() && state.identity) {
      try {
        await sendEnvelope(E.encodeFileControl('file.reject', state.identity.publicKey, transferId));
      } catch {}
    }
    toast('Eingehendes Dateiangebot abgelehnt.', 'info');
  }

  function clearActiveIncoming() {
    const incoming = state.incoming;
    if (incoming) {
      for (const chunk of incoming.chunksData || []) {
        if (chunk instanceof Uint8Array) chunk.fill(0);
      }
    }
    state.incoming = null;
    renderIncoming();
  }

  async function failIncomingTransfer(reason, code, sendError) {
    const incoming = state.incoming;
    if (!incoming) return;
    const transferId = incoming.transferId;
    clearActiveIncoming();
    toast(reason, 'error');
    if (sendError && code) await sendFileErrorBestEffort(transferId, code, undefined);
  }

  async function handleIncomingChunk(payload) {
    const incoming = state.incoming;
    if (!incoming || incoming.transferId !== payload.transferId) {
      await sendFileErrorBestEffort(payload.transferId, 'invalid_transfer', undefined);
      toast('Unerwarteter Datei-Chunk ohne passenden Empfang verworfen.', 'error');
      return;
    }
    if (incoming.stage !== 'receiving') {
      await failIncomingTransfer('Protokollfehler: Ein Datei-Chunk kam vor deiner Zustimmung. Es wurde nichts gespeichert.', 'protocol_error', true);
      return;
    }
    if (payload.index !== incoming.nextIndex) {
      await failIncomingTransfer('Protokollfehler: Unerwartete Blockreihenfolge. Empfang abgebrochen.', 'invalid_chunk', true);
      return;
    }
    let bytes;
    try {
      bytes = E.base64Decode(payload.data);
    } catch {
      await failIncomingTransfer('Der Datei-Chunk ist ungültig. Empfang abgebrochen.', 'invalid_chunk', true);
      return;
    }
    const expected = payload.index === incoming.chunks - 1
      ? incoming.size - payload.index * FILE_CHUNK
      : FILE_CHUNK;
    if (bytes.length !== expected || bytes.length > FILE_CHUNK) {
      bytes.fill(0);
      await failIncomingTransfer('Die Blockgröße passt nicht zum Dateiangebot. Empfang abgebrochen.', 'invalid_chunk', true);
      return;
    }
    incoming.chunksData.push(bytes);
    incoming.receivedBytes += bytes.length;
    incoming.nextIndex += 1;
    renderIncoming();
    if (!state.session?.isActive() || !state.identity) {
      failIncomingTransfer('Verbindung getrennt – Empfang abgebrochen.', 'io_failure', false);
      return;
    }
    try {
      await sendEnvelope(E.encodeFileAck(state.identity.publicKey, incoming.transferId, payload.index));
    } catch (err) {
      failIncomingTransfer(`Blockbestätigung konnte nicht gesendet werden: ${err?.message || err}`, 'io_failure', false);
    }
  }

  async function handleIncomingFinish(payload, acknowledge) {
    const incoming = state.incoming;
    if (!incoming || incoming.transferId !== payload.transferId) {
      const completed = state.completedTransfers.get(payload.transferId);
      if (acknowledge && completed && completed === payload.sha256 && state.session?.isActive() && state.identity) {
        try {
          await sendEnvelope(E.encodeFileComplete(state.identity.publicKey, payload.transferId, payload.sha256));
        } catch {}
      }
      return;
    }
    if (incoming.stage !== 'receiving') {
      await failIncomingTransfer('Protokollfehler: Unerwartetes Dateiende. Empfang abgebrochen.', 'protocol_error', true);
      return;
    }
    if (incoming.nextIndex !== incoming.chunks || incoming.receivedBytes !== incoming.size) {
      await failIncomingTransfer('Die Datei ist unvollständig. Sie wurde verworfen und nicht gespeichert.', 'size_mismatch', true);
      return;
    }
    if (payload.sha256 !== incoming.sha256) {
      await failIncomingTransfer('Die Datei ist beschädigt oder manipuliert: Abweichende SHA-256-Prüfsumme. Sie wurde verworfen.', 'hash_mismatch', true);
      return;
    }
    incoming.stage = 'verifying';
    renderIncoming();
    const all = new Uint8Array(incoming.size);
    let offset = 0;
    for (const chunk of incoming.chunksData) { all.set(chunk, offset); offset += chunk.length; }
    let actual;
    try {
      actual = await sha256Hex(all);
    } catch {
      all.fill(0);
      await failIncomingTransfer('Prüfsumme konnte im Browser nicht berechnet werden.', 'io_failure', true);
      return;
    }
    if (actual !== incoming.sha256) {
      all.fill(0);
      await failIncomingTransfer('Die Datei ist beschädigt oder manipuliert: SHA-256-Prüfung fehlgeschlagen. Sie wurde verworfen.', 'hash_mismatch', true);
      return;
    }
    if (acknowledge && state.session?.isActive() && state.identity) {
      try {
        await sendEnvelope(E.encodeFileComplete(state.identity.publicKey, incoming.transferId, incoming.sha256));
      } catch (err) {
        all.fill(0);
        await failIncomingTransfer(`Abschlussbestätigung konnte nicht gesendet werden: ${err?.message || err}`, 'io_failure', false);
        return;
      }
    }
    finalizeIncoming(incoming, all);
  }

  function finalizeIncoming(incoming, bytes) {
    let url = null;
    try {
      const blob = new Blob([bytes], { type: 'application/octet-stream' });
      if (typeof URL !== 'undefined' && typeof URL.createObjectURL === 'function') {
        url = URL.createObjectURL(blob);
      }
    } catch {
      url = null;
    }
    state.receivedItems.push({
      id: uid(),
      fileName: incoming.fileName,
      size: incoming.size,
      sha256: incoming.sha256,
      signer: incoming.signer,
      url,
      saved: false,
    });
    state.completedTransfers.set(incoming.transferId, incoming.sha256);
    if (state.completedTransfers.size > 16) {
      state.completedTransfers.delete(state.completedTransfers.keys().next().value);
    }
    for (const chunk of incoming.chunksData) {
      if (chunk instanceof Uint8Array) chunk.fill(0);
    }
    state.incoming = null;
    renderIncoming();
    toast(`„${incoming.fileName}“ wurde verschlüsselt empfangen, per SHA-256 und Gerätesignatur geprüft. Jetzt speichern.`);
  }

  function updateTransferProgress(transfer) {
    const done = Math.min(transfer.size, transfer.index * FILE_CHUNK);
    const pct = transfer.size === 0 ? 100 : (done / transfer.size) * 100;
    setProgress(pct,
      `Sende ${transfer.fileName} · ${formatBytes(done)} von ${formatBytes(transfer.size)} (${Math.round(pct)} %)`,
      true);
  }

  async function startSending() {
    if (!state.session || !state.session.isActive() || state.phase !== 'secure' || state.transfer || state.sending) {
      return;
    }
    const items = queue.filter(item => item.state === 'ready' || item.state === 'error' || !item.state);
    if (!items.length) return;

    for (const item of items) { item.state = 'queued'; item.note = ''; }
    state.sendQueue = items;
    state.sending = true;
    state.stopSending = false;
    renderQueue();

    for (const item of state.sendQueue) {
      if (state.stopSending || !state.session?.isActive()) {
        if (item.state === 'queued') item.state = 'ready';
        continue;
      }
      const ok = await sendOneFile(item);
      if (!ok) {
        state.stopSending = true;
      }
    }
    for (const item of state.sendQueue) {
      if (item.state === 'queued') { item.state = 'ready'; item.note = ''; }
    }
    state.sendQueue = [];
    state.sending = false;
    state.stopSending = false;
    renderQueue();
  }

  async function sendOneFile(item) {
    const file = item.file;
    if (!E.isValidFileName(file.name)) {
      item.state = 'error';
      item.note = 'Dateiname ist für die Übertragung nicht erlaubt.';
      renderQueue();
      toast(`„${file.name}“ kann wegen des Dateinamens nicht gesendet werden.`, 'error');
      return false;
    }
    if (file.size > E.MAX_FILE_BYTES) {
      item.state = 'error';
      item.note = 'Datei ist größer als 100 MiB.';
      renderQueue();
      toast(`„${file.name}“ ist größer als 100 MiB und kann nicht gesendet werden.`, 'error');
      return false;
    }

    item.state = 'sending';
    item.note = 'Prüfsumme wird berechnet …';
    renderQueue();
    setProgress(0, `${file.name} wird vorbereitet (SHA-256) …`, true);

    let sha256;
    try {
      sha256 = await sha256Hex(await file.arrayBuffer());
    } catch (err) {
      item.state = 'error';
      item.note = 'Datei konnte nicht gelesen werden.';
      renderQueue();
      toast(`Datei konnte nicht gelesen werden: ${err?.message || err}`, 'error');
      return false;
    }
    if (state.stopSending || !state.session?.isActive()) {
      item.state = 'ready';
      item.note = '';
      renderQueue();
      return false;
    }

    const chunks = Math.ceil(file.size / FILE_CHUNK);
    const transferId = E.randomId('t');
    const transfer = {
      item,
      file,
      fileName: file.name,
      size: file.size,
      chunks,
      sha256,
      transferId,
      index: 0,
      attempts: 0,
      stage: 'awaiting-accept',
      currentChunk: null,
      resolve: null,
    };

    return new Promise(async resolve => {
      transfer.resolve = resolve;
      state.transfer = transfer;
      item.note = 'Warte auf Annahme durch das Gerät …';
      renderQueue();
      setProgress(0, `Sende ${file.name} · warte auf Annahme durch das Gerät …`, true);

      try {
        const offer = E.encodeFileOffer(state.identity.publicKey, state.identity.privateKey, {
          transferId,
          fileName: file.name,
          size: file.size,
          chunks,
          sha256,
        });
        await sendEnvelope(offer);
        setTimer('transfer', ACCEPT_TIMEOUT_MS, () => {
          failTransfer('Zeitüberschreitung: Das Gerät hat das Dateiangebot nicht angenommen.', 'timeout', true);
        });
      } catch (err) {
        failTransfer(`Senden fehlgeschlagen: ${err?.message || err}`, 'io_failure', false);
      }
    });
  }

  async function sendNextChunk() {
    const transfer = state.transfer;
    if (!transfer || !state.session?.isActive()) return;
    if (transfer.index >= transfer.chunks) {
      await sendFileFinish();
      return;
    }
    const start = transfer.index * FILE_CHUNK;
    const end = Math.min(transfer.size, start + FILE_CHUNK);
    try {
      const bytes = new Uint8Array(await transfer.file.slice(start, end).arrayBuffer());
      if (bytes.length !== end - start) throw new Error('Datei hat sich während des Sendens verändert.');
      transfer.currentChunk = bytes;
      transfer.attempts = 1;
      transfer.stage = 'awaiting-ack';
      await transmitCurrentChunk();
    } catch (err) {
      failTransfer(`Senden fehlgeschlagen: ${err?.message || err}`, 'io_failure', true);
    }
  }

  async function transmitCurrentChunk() {
    const transfer = state.transfer;
    if (!transfer || !state.session?.isActive()) return;
    const envelope = E.encodeFileChunk(state.identity.publicKey, transfer.transferId, transfer.index, transfer.currentChunk);
    updateTransferProgress(transfer);
    transfer.item.note = `Block ${transfer.index + 1}/${transfer.chunks} wird gesendet …`;
    renderQueue();
    await sendEnvelope(envelope);
    setTimer('transfer', TRANSFER_STEP_TIMEOUT_MS, () => retryChunkOrFail());
  }

  async function retryChunkOrFail() {
    const transfer = state.transfer;
    if (!transfer || transfer.stage !== 'awaiting-ack' || !state.session?.isActive()) return;
    if (transfer.attempts >= MAX_ATTEMPTS) {
      failTransfer(`Zeitüberschreitung bei Block ${transfer.index + 1}.`, 'timeout', true);
      return;
    }
    transfer.attempts += 1;
    try {
      await transmitCurrentChunk();
    } catch (err) {
      failTransfer(`Senden fehlgeschlagen: ${err?.message || err}`, 'io_failure', true);
    }
  }

  async function handleChunkAck(index) {
    const transfer = state.transfer;
    if (!transfer) return;
    if (index < transfer.index) return; // stale duplicate ack
    if (transfer.stage !== 'awaiting-ack' || index !== transfer.index) {
      failTransfer('Protokollfehler: unerwartete Blockbestätigung.', 'protocol_error', true);
      return;
    }
    clearTimer('transfer');
    transfer.index += 1;
    if (transfer.currentChunk) {
      transfer.currentChunk.fill(0);
      transfer.currentChunk = null;
    }
    if (transfer.index >= transfer.chunks) {
      await sendFileFinish();
    } else {
      await sendNextChunk();
    }
  }

  async function sendFileFinish() {
    const transfer = state.transfer;
    if (!transfer || !state.session?.isActive()) return;
    transfer.stage = 'awaiting-complete';
    transfer.attempts = 1;
    try {
      await transmitFinish();
    } catch (err) {
      failTransfer(`Senden fehlgeschlagen: ${err?.message || err}`, 'io_failure', true);
    }
  }

  async function transmitFinish() {
    const transfer = state.transfer;
    if (!transfer || !state.session?.isActive()) return;
    const envelope = E.encodeFileFinish(state.identity.publicKey, transfer.transferId, transfer.sha256);
    setProgress(100, `Sende ${transfer.fileName} · warte auf Abschlussbestätigung des Geräts …`, true);
    transfer.item.note = 'Warte auf Abschlussbestätigung …';
    renderQueue();
    await sendEnvelope(envelope);
    setTimer('transfer', TRANSFER_STEP_TIMEOUT_MS, () => retryFinishOrFail());
  }

  async function retryFinishOrFail() {
    const transfer = state.transfer;
    if (!transfer || transfer.stage !== 'awaiting-complete' || !state.session?.isActive()) return;
    if (transfer.attempts >= MAX_ATTEMPTS) {
      failTransfer('Zeitüberschreitung bei der Abschlussbestätigung.', 'timeout', true);
      return;
    }
    transfer.attempts += 1;
    try {
      await transmitFinish();
    } catch (err) {
      failTransfer(`Senden fehlgeschlagen: ${err?.message || err}`, 'io_failure', true);
    }
  }

  function finishTransferSuccess() {
    const transfer = state.transfer;
    if (!transfer) return;
    clearTimer('transfer');
    state.transfer = null;
    if (transfer.currentChunk) transfer.currentChunk.fill(0);
    transfer.item.state = 'sent';
    transfer.item.note = 'Gesendet · vom Gerät per SHA-256 bestätigt';
    setProgress(100, `${transfer.fileName} wurde verschlüsselt gesendet und vom Gerät bestätigt.`, false);
    renderQueue();
    toast(`„${transfer.fileName}“ wurde verschlüsselt gesendet und bestätigt.`);
    if (transfer.resolve) transfer.resolve(true);
  }

  async function failTransfer(reason, code, sendCancel) {
    const transfer = state.transfer;
    if (!transfer) return;
    clearTimer('transfer');
    state.transfer = null;
    if (transfer.currentChunk) transfer.currentChunk.fill(0);
    transfer.item.state = 'error';
    transfer.item.note = reason;
    setProgress(0, reason, false);
    renderQueue();
    toast(reason, 'error');
    if (sendCancel && state.session?.isActive() && state.identity) {
      try {
        const envelope = code === 'cancelled'
          ? E.encodeFileControl('file.cancel', state.identity.publicKey, transfer.transferId)
          : E.encodeFileError(state.identity.publicKey, transfer.transferId, E.FILE_ERROR_CODES.includes(code) ? code : 'protocol_error', undefined);
        await sendEnvelope(envelope);
      } catch {}
    }
    if (transfer.resolve) transfer.resolve(false);
  }

  async function cancelActiveTransfer() {
    const transfer = state.transfer;
    state.stopSending = true;
    for (const item of state.sendQueue) {
      if (item.state === 'queued') { item.state = 'ready'; item.note = ''; }
    }
    if (!transfer) {
      // Cancel while the next file is still being hashed/prepared.
      if ($('transferStatus')) $('transferStatus').classList.remove('show');
      renderQueue();
      return;
    }
    const reason = 'Übertragung wurde abgebrochen.';
    const transferId = transfer.transferId;
    clearTimer('transfer');
    state.transfer = null;
    if (transfer.currentChunk) transfer.currentChunk.fill(0);
    transfer.item.state = 'ready';
    transfer.item.note = '';
    setProgress(0, reason, false);
    renderQueue();
    toast(reason, 'info');
    if (state.session?.isActive() && state.identity) {
      try {
        await sendEnvelope(E.encodeFileControl('file.cancel', state.identity.publicKey, transferId));
      } catch {}
    }
    if (transfer.resolve) transfer.resolve(false);
  }

  // ---------------------------------------------------------------------
  // Share sheet (iOS fallback) + events
  // ---------------------------------------------------------------------

  async function shareFromIOS() {
    if (!canShareFiles()) return false;
    try {
      await navigator.share({ files: queue.map(x => x.file), title: 'Mit Ecosys teilen' });
      toast('Teilen-Dialog geschlossen. Eine Ecosys-Geräteübertragung aus der Website hat nicht stattgefunden.', 'info');
      return true;
    } catch (err) {
      if (err?.name === 'AbortError') {
        toast('Teilen abgebrochen. Die Dateien bleiben in deiner Auswahl.', 'info');
        return true;
      }
      toast(`Teilen nicht möglich: ${err?.message || err}`, 'error');
      return true;
    }
  }

  $('modeSend')?.addEventListener('click', () => setMode('send'));
  $('modeReceive')?.addEventListener('click', () => setMode('receive'));
  $('acceptOffer')?.addEventListener('click', () => { acceptIncomingOffer(); });
  $('rejectOffer')?.addEventListener('click', () => { rejectIncomingOffer(); });
  $('connectButton').addEventListener('click', connectBluetooth);
  $('shareButton').addEventListener('click', shareFromIOS);
  $('sendButton').addEventListener('click', () => { startSending(); });
  $('cancelTransfer').addEventListener('click', () => { cancelActiveTransfer(); });
  $('sasConfirm').addEventListener('click', () => { confirmSas(); });
  $('sasReject').addEventListener('click', () => { rejectSas(); });
  sasDialog.addEventListener('cancel', event => {
    event.preventDefault();
    rejectSas();
  });

  function showHelp() { if (!help.open) help.showModal(); }
  $('helpTop').addEventListener('click', showHelp);
  $('helpFooter').addEventListener('click', e => { e.preventDefault(); showHelp(); });
  $('closeHelp').addEventListener('click', () => help.close());
  $('understood').addEventListener('click', () => help.close());
  help.addEventListener('click', e => { if (e.target === help) help.close(); });

  try { state.officialOnly = localStorage.getItem(OFFICIAL_ONLY_KEY) === '1'; } catch {}
  const officialOnlyToggle = $('officialOnly');
  if (officialOnlyToggle) {
    officialOnlyToggle.checked = state.officialOnly;
    officialOnlyToggle.addEventListener('change', () => {
      state.officialOnly = officialOnlyToggle.checked;
      try { localStorage.setItem(OFFICIAL_ONLY_KEY, state.officialOnly ? '1' : '0'); } catch {}
      if (state.officialOnly && state.phase === 'secure' && !state.peerOfficial?.official) {
        failSession('Nur offizielle Clients zugelassen: Die Verbindung zu einem nicht offiziellen Client wurde getrennt.');
      }
    });
  }
  loadBuildAttestation();

  function checkPlatform() {
    const ble = !!navigator.bluetooth;
    const share = !!(navigator.share && navigator.canShare);
    if (ble && window.isSecureContext) {
      $('connectTip').textContent = 'Chromium-Web-Bluetooth erkannt. Wähle ein Ecosys-Gerät mit BLE-Empfänger (Windows oder iPhone/iPad mit aktiver App). Der SAS-Code muss auf beiden Seiten übereinstimmen.';
      $('chipWindows').classList.add('active');
      $('chipIOS').classList.add('active');
      const banner = $('browserBanner');
      banner.textContent = 'Web Bluetooth ist verfügbar. Der Browser baut eine verschlüsselte Noise-XX-Sitzung auf und fragt vor dem Verbinden um Erlaubnis. Ein SAS-Code wird nur bei echtem Ecosys-BLE-Gegenüber angezeigt.';
      banner.classList.add('show');
      $('platformNote').textContent = 'Chromium kann eine lokale BLE-Verbindung zu Windows und iOS (mit aktiver Ecosys-App) aufbauen. Die Android-App nutzt RFCOMM und ist per Web Bluetooth nicht erreichbar. Der Browser sendet und empfängt nur verschlüsselt und nur nach bestätigtem SAS-Code.';
    } else if (share) {
      $('connectTip').textContent = 'Dieser Browser unterstützt kein Web Bluetooth. Du kannst ausgewählte Dateien über das System-Teilen-Menü an die installierte App übergeben.';
      $('chipIOS').classList.add('active');
      const banner = $('browserBanner');
      banner.textContent = 'Direktes Bluetooth ist in diesem Browser nicht verfügbar. „Mit iOS teilen“ öffnet nur das System-Teilen-Menü; die Website kann den Abschluss der App-Übertragung nicht überprüfen.';
      banner.classList.add('show');
      $('platformNote').textContent = 'Web Bluetooth ist in iOS Safari nicht verfügbar. Die Teilen-Schaltfläche übergibt Dateien an die Ecosys-App, falls Ecosys dort erscheint; die Website kann den Abschluss der App-Übertragung nicht überprüfen.';
    } else {
      $('connectTip').textContent = 'Für die verschlüsselte Direktverbindung brauchst du HTTPS und einen Chromium-Browser mit Web Bluetooth.';
      $('platformNote').textContent = 'Dieser Browser bietet keine direkte Ecosys-BLE-Verbindung und keine Dateiübergabe über das Teilen-Menü. Die Auswahl und Vorschau deiner Dateien funktioniert trotzdem lokal.';
    }
  }

  checkPlatform();
  renderQueue();
  setMode('send');
  setState('Noch nicht verbunden', 'Erst suchen, dann Gerät auswählen.');
})();
