# Ecosys WLAN/LAN Transfer (LocalSend-inspired)

Status: implemented for the iOS app, the iOS Share Extension and the Windows client
(30 December 2026). Both CI jobs passed on the code commit (Windows build including
self-test, iOS Xcode build and unit tests including the new LAN tests). Physical-device
tests are still pending for this change.

## License and attribution

LocalSend (`https://github.com/localsend/localsend`) is licensed under the **Apache
License 2.0** (upstream `LICENSE` checked on 30 December 2026). That license permits reuse
and modification, including in this project.

Ecosys does **not** copy, link or vendor LocalSend code, artwork or protocol documents. This
is an independent clean-room implementation of the same product idea: devices in the same
local network find each other and transfer files directly over TCP/WLAN without a cloud.
Ecosys keeps its own protocol (`ecosys/1`) and its own Noise XX security layer; it is not
wire-compatible with LocalSend and does not use the LocalSend name or logo. The LocalSend
credit is given because the feature was inspired by that project.

## How it works

- **Port:** TCP `53318` on both platforms (LocalSend uses `53317`; Ecosys keeps its own
  port so both apps can run side by side).
- **Discovery:** a short HTTP-style probe `GET /ecosys/info HTTP/1.0` is sent to TCP port
  `53318` on each address of the caller's local IPv4 `/24`. A listening Ecosys app answers
  with `200 OK` and a tiny JSON document:
  `{"service":"ecosys-lan","version":1,"name":"<display name>","platform":"ios|windows","port":53318}`.
  The probe carries no authentication weight. It only reveals a display name, platform and
  port inside the local network, similar to LocalSend discovery and the existing BLE local
  name advertisement. A connection that starts with a Noise handshake is never confused
  with a probe: the discovery request is ASCII `GET `, while a Noise handshake message
  starts with a two-byte length prefix whose first byte is `0x00`.
- **Noise authentication:** every real connection starts with the unchanged Noise XX
  handshake (`Noise_XX_25519_ChaChaPoly_BLAKE2s`) over the TCP stream. Frames use the same
  two-byte big-endian length prefix as the Windows RFCOMM path (`RfcommNoiseFraming` on
  Windows, `LANStreamCodec` on iOS). After the handshake the existing SAS/pin policy,
  encrypted mutual confirmation and authenticated `ecosys/1` frames are used, including the
  existing `file.offer`/`file.ack`/`file.finish`/`file.complete` flow with explicit user
  consent, private quarantine, SHA-256 and byte-count verification. There is no plaintext
  fallback and no second crypto implementation.
- **No new permissions:** iOS uses `Network.framework` (`NWListener` / `NWConnection`) and
  only adds `NSLocalNetworkUsageDescription` to the app and Share Extension `Info.plist`.
  There is no multicast, broadcast, Bonjour or App Group entitlement. Windows uses
  `StreamSocketListener`, `StreamSocket` and local `TcpClient` probes.

## iOS details

- `ios/Ecosys/LANTransport.swift` contains the discovery probe/parser, the `/24` subnet
  enumeration via `getifaddrs` (Wi-Fi/Ethernet `en*` interfaces, capped to 254 hosts), the
  TCP listener and the two-byte Noise stream framing.
- The **main app** starts a `LANListener`: it answers discovery probes and accepts inbound
  LAN Noise connections as the responder, feeding them into the same
  `BluetoothManager` Noise state machine and `TransferCoordinator` as BLE. The existing
  pairing section shows the SAS code; incoming file offers use the existing acceptance UI.
- The **Share Extension** (and the main app as sender) scans the local subnet and can pick a
  `WLAN · schnelles lokales Netz` device entry. WLAN entries are listed before Bluetooth
  entries. It connects as the Noise initiator; the ready text reports `Sicheres Verbindung
  über WLAN hergestellt` (or `… über WLAN`). The extension does not listen, so it is never
  shown as a receiver it cannot serve.
- The subnet scan runs fully asynchronously on one serial queue (no blocked worker
  threads). While the ten-second search is active it is repeated, so a device that
  starts later — or a permission prompt answered after the first probe — is still found.
- Only unicast TCP probes in the local IPv4 `/24` are used: no broadcast, no multicast and
  no Bonjour. Therefore neither the `com.apple.developer.networking.multicast` entitlement
  nor `NSBonjourServices` is needed, and the feature works with a free Apple ID
  (Sideloadly). `NSLocalNetworkUsageDescription` in both Info.plists is sufficient.
- Incoming progress is refreshed at most ten times per second and outgoing transfer state
  is persisted at most once per second, instead of once per 32 KiB chunk, so fast WLAN
  bursts do not spend the main thread on a view re-render or disk write per chunk.
- The Share Extension always starts the search, even when Bluetooth is off. Receiving on
  iOS requires the main app to be active in the foreground; iOS may suspend a backgrounded
  app and its listener.
- Local network access triggers the iOS permission prompt (`NSLocalNetworkUsageDescription`).
  If access is denied, LAN discovery finds nothing and Bluetooth entries keep working.
  Check the toggle under Settings › Privacy & Security › Local Network.

## Windows details

- `windows/Ecosys.Windows/Transport/BluetoothTransport.cs` now also owns a
  `StreamSocketListener` on port `53318` (started on the first scan, which the app triggers
  on startup) and a parallel subnet discovery in `ScanAsync`. Probe answers and inbound
  Noise responder sessions reuse the existing `NoisePairingCoordinator`, `ReadLoopAsync`
  framing and `FileTransferManager`.
- LAN devices appear in the device list with the detail `WLAN · schnelles lokales Netz`,
  a WLAN icon and an ID of the form `lan:<ip>:<port>`. They are listed before Bluetooth
  entries. Selecting one connects over TCP and starts the Noise XX initiator; the existing
  pairing dialog shows the SAS code. The UI marks the connection as WLAN and shows that
  transfers run quickly over WLAN instead of the slow BLE hint.
- There is no separate on/off switch for WLAN in the app: every scan searches WLAN and
  Bluetooth together. The Settings page has a `WLAN-Einstellungen` button next to
  `Bluetooth-Einstellungen` that opens the Windows Wi-Fi settings (`ms-settings:network-wifi`).
- The subnet scan prefers physical Wi-Fi/Ethernet adapters over VPN or virtual adapters,
  so those cannot push the real LAN out of the four probed candidates.
- Fixed the crash that appeared as soon as a scan returned a device:
  `NullReferenceException` in `DeviceRow.PositionButton` (and the same latent pattern in
  `KnownPeerRow.PositionToggle`). `Height` was set in the constructor before the button
  field was assigned, and `OnSizeChanged` raises `OnResize`, which positions the button.
  The height is now set after the button exists and the positioning methods are null-safe.
- Windows Firewall may ask for permission the first time the app listens. Allow Ecosys on
  **private networks**. If the network profile is Public, inbound connections and discovery
  can be blocked; Windows and the other device must also reach each other (no client/AP
  isolation).

## Limits

- Both devices must be in the same local network segment (for example the same Wi-Fi).
  Guest Wi-Fi with client isolation, VPNs and multiple NAT layers prevent discovery or
  connections.
- Only the local IPv4 `/24` around the device address is probed (at most 254 hosts with a
  0.45 s timeout each, up to 48 probes in parallel). A device in another subnet is not
  found; Bluetooth discovery remains available.
- Receiving on iOS works while the Ecosys main app is open/active. Receiving on Windows
  works while the app is running.
- Android does not implement this LAN path yet.
- The discovery exchange is unauthenticated metadata by design, exactly like LocalSend's
  HTTP discovery and Ecosys BLE advertisements. It must never be used to authorize a
  transfer; every connection still completes Noise XX/SAS or a pinned-key confirmation
  before any file data is accepted.

## Verification

- Follow-up fixes (WLAN-first list, Windows WLAN button, crash fix, iOS scan retry and
  progress throttling): Windows project builds locally with 0 warnings and 0 errors; CI
  `build` (Windows including self-test) and `build-ios` (Xcode build and unit tests) passed
  on commit `a11eb3a`. The crash fix addresses the reported `DeviceRow.PositionButton`
  exception; physical-device validation and speed measurement are still pending.
- Rust-free Swift codec/parser tests are in `ios/EcosysTests/BLEFragmentationTests.swift`
  (`testLANStreamCodecFramesAndReassemblesAcrossChunks`,
  `testLANStreamCodecRejectsEmptyLengthPrefix`,
  `testLANInfoResponseParserRequiresCompleteValidDocument`).
- Local sandbox check: the Windows project builds with 0 warnings and 0 errors; both
  `Info.plist` files parse. Xcode is not available in the sandbox.
- CI passed on 30 December 2026 (commit `3860e60`): `build` (Windows build and
  `Ecosys.SelfTest`) and `build-ios` (Xcode build, unit tests including the three new LAN
  tests, and IPA packaging).
- Physical test plan:
  1. Connect iPhone and Windows PC to the same Wi-Fi and start Ecosys on Windows (allow
     the firewall prompt for private networks).
  2. On iPhone, share a file > 5 MB to Ecosys and select the Windows entry marked
     `WLAN · schnelles lokales Netz`.
  3. Compare the SAS code on both devices, confirm, tap `Jetzt teilen` and compare the
     ready text; it must show `über WLAN`. Measure the transfer speed.
  4. For Windows → iPhone, open the Ecosys main app on iPhone (foreground), scan on
     Windows, select the iPhone WLAN entry and confirm SAS on both devices.
  5. For iPhone → iPhone, open Ecosys on the receiving iPhone (foreground), share from the
     other iPhone via the Share Extension and select the WLAN entry.
  6. If no WLAN entry appears, check the iOS local network permission, the Windows network
     profile/firewall and that both devices have addresses in the same `/24`.
