# Ecosys Architecture

Ecosys is a direct, serverless device-to-device application. Bluetooth discovery and connection
are platform-specific; the shared Rust crate owns the Noise XX security state machine, trust
authorization, encrypted sessions and bounded framing.

## Layers

### Shared Rust security core

- Noise_XX_25519_ChaChaPoly_BLAKE2s handshake and static device identities.
- SAS derivation, mutual encrypted pairing confirmation and pinned-key authorization.
- Encrypted session/frame operations with terminal closure on malformed or unauthenticated input.
- Bounded incremental frame decoding. It returns opaque frame payloads; application parsing is
  intentionally outside this layer.

The core is exposed through JNI on Android and C ABIs on iOS and Windows. Each native shell owns
its platform storage and user interface; platform code must not reimplement the cryptographic
protocol.

### Platform security storage

- Android: non-exportable Android Keystore AES-256-GCM wrapping key protects the Noise private
  key and authenticated trust-pin record.
- iOS/iPadOS: device-only Apple Keychain records store the Noise keypair and remote static-key
  pins. X25519 private-key use still requires a brief in-process copy; Secure Enclave
  non-exportability is not claimed.
- Windows: DPAPI CurrentUser protects the Noise identity record and remote static-key pin list.
  The identity record is atomically written and is never silently regenerated when a saved record
  is corrupt or missing its protected key material.

### Transport shells

- Android: Classic Bluetooth RFCOMM client/server.
- iOS/iPadOS: CoreBluetooth central and peripheral.
- Windows: RFCOMM plus BLE GATT client/server, and a WLAN/LAN TCP transport (port 53318,
  HTTP-style local subnet discovery, Noise-authenticated stream).
- iOS/iPadOS: CoreBluetooth plus a WLAN/LAN TCP transport (port 53318, local subnet
  discovery, main-app listener, Share-extension scanner/initiator).
- Web: Web Bluetooth GATT central and Noise XX initiator with a locally bundled protocol
  module; local file selection/staging, encrypted file sending and receiving (in-memory
  quarantine, signed SHA-256 verification, explicit browser download save), visible SAS
  confirmation and no persistent identity.

## Current integration boundary (30 December 2026)

| Platform | Rust binding and protected identity | Live Noise pairing | Authenticated application frames |
|---|---|---|---|
| Android | Implemented (JNI + Keystore) | Implemented over RFCOMM | Authenticated frames + `ecosys/1` validation, peer binding, replay protection, receive-side UI routing, encrypted text/receipts, consent-gated file send/receive and per-peer consented text clipboard sharing (source implemented, not compiled or tested here) |
| iOS/iPadOS | Implemented (C ABI + Keychain) | Implemented over CoreBluetooth | Authenticated frames + `ecosys/1` validation, peer binding, replay protection, encrypted text send, delivery receipts and iPhone-to-iPhone Share-Sheet file transfer with Swift BLE fragmentation (compact Share Extension foreground view without App Group, in-app file picker with explicit „Jetzt teilen“, 15-minute SAS skip rule for pinned keys; source/unit tests, Xcode/CI and physical validation pending); per-peer consented text clipboard sharing (source implemented, not compiled or tested here) |
| Windows | Implemented (C ABI + .NET + DPAPI) | Implemented over RFCOMM and BLE GATT | Authenticated frames + `ecosys/1` validation, peer binding, replay protection, receive-side UI routing, encrypted text/receipts, BLE fragmentation, consent-gated file send/receive over RFCOMM and BLE and per-peer consented text clipboard sharing with foreground polling (source implemented; Windows build passes, app/device validation pending) |
| Web | Bundled JS Noise module (memory-only identity) | Implemented over Web Bluetooth as central/initiator (no persistent pin store) | Authenticated `ecosys/1` validation, sender binding, replay protection, signed `device.announce`/file offers; encrypted file send and receive (explicit accept/reject, 32 KiB chunks, SHA-256 recheck, save via browser download). Automated protocol/DOM tests pass; physical browser↔device validation pending |

A transport connection never authenticates a peer. All three native transports authenticate/decrypt frames through the shared Rust session, validate `ecosys/1`, bind sender IDs to the remote Noise static key and reject replayed message IDs before dispatch. Validated hello, text, receipt, clipboard and file messages are routed to the native UI. User-initiated text is encoded by Rust and sent only through the authenticated Noise session; validated receipts update the session-scoped delivery ledger. On all three platforms, files are offered and accepted only after explicit user consent, written solely to private quarantine after Rust validates each chunk, verified against the offered byte count and SHA-256 and only then published under a safe non-colliding local name (Windows `Downloads\Ecosys`, iOS `Documents/Received Files`, Android app-specific `Download/Ecosys`); partial files are deleted on rejection, protocol error or disconnect. Windows (RFCOMM and fragmented BLE) and Android (RFCOMM) use the shared `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow. iOS implements the Share-Sheet flow (`file.offer`/`ack`/`finish`/`complete`); iOS and Windows share the same BLE framing (shared Rust fragmenter for every Noise message, handshake and encrypted frames) and are compatible over BLE because the Windows receiver sends `file.ack` and answers `file.finish` with `file.complete` while the iOS receiver accepts the legacy Windows `file.complete`. Android has no BLE transport, so Android↔iOS file transfer remains impossible. BLE file transfer is slower than RFCOMM/Wi-Fi. A LocalSend-inspired WLAN/LAN fast path (no LocalSend code) is implemented in source on Windows and iOS: an unauthenticated HTTP-style probe discovers peers on TCP port 53318, and every real connection runs the same Noise XX/SAS handshake, encrypted `ecosys/1` frames and file protocol over the TCP stream. Receiving on iOS requires the main app to be active; Windows needs firewall permission for private networks. Physical WLAN validation and Android support remain outstanding. Text clipboard sharing is implemented in source as described below; physical validation remains outstanding.

Clipboard sync carries `text/plain` only and uses the same authenticated encrypted-frame path. Per-peer consent is stored as a Noise-bound `noise-…` device ID allowlist (Windows JSON allowlist, Android SharedPreferences string set, iOS UserDefaults array); clipboard text and hashes are never stored or logged. Sending requires local allowlisting and the peer's `clipboard.state` with `enabled: true`; receiving requires local allowlisting. Unknown formats are ignored, Rust validates the hash/byte length/65,536-code-point limit and 60 KiB envelope, and echo suppression prevents automatic ping-pong. Polling is active/foreground only on all platforms. Android and iOS source is not compiled in this workspace and physical cross-platform clipboard tests remain outstanding; see `docs/clipboard-sync.md`.

## Security state and release gate

The intended progression is:

disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated

Only the final state may permit application data, and only through the Rust encrypted-frame API.
No platform may fall back to plaintext. Clipboard sharing is gated behind explicit per-peer consent, a Noise-authenticated session and a dedicated send path; device validation is still outstanding. File transfer is enabled on Android (RFCOMM) and Windows (RFCOMM/BLE) with the shared Rust v1 flow, and on iOS as the Share-Sheet flow over the same BLE framing as Windows, behind explicit recipient consent, quarantine cleanup and SHA-256 verification. iOS and Windows are compatible over BLE (Windows receiver sends `file.ack` and answers `file.finish` with `file.complete`; the iOS receiver accepts the legacy Windows `file.complete`); Android has no BLE transport, so Android↔iOS file transfer is not possible. Only the legacy Windows/Android flow has no chunk ACK wait, resume or delivery confirmation; the iOS Share-Sheet flow uses bounded acknowledgements and retries. Disconnect/reconnect validation, cross-platform physical file-transfer tests, real BLE MTU tests, further fuzzing and independent cryptographic review remain release gates.
