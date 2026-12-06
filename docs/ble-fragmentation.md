# Bounded BLE frame fragmentation (ECF1)

## Scope

ECF1 splits a complete, length-prefixed Noise ciphertext frame into ATT-sized packets. It is a transport framing layer only: it does not authenticate peers, encrypt data, parse application envelopes, or change Noise session semantics. The receiving platform must pass the completed frame into the existing authenticated Rust session receive path.

## Packet layout

All integer fields are unsigned and big-endian.

| Offset | Length | Field |
| --- | ---: | --- |
| 0 | 4 | ASCII magic: ECF1 |
| 4 | 4 | Transfer ID |
| 8 | 2 | Zero-based fragment index |
| 10 | 2 | Total fragment count |
| 12 | 4 | Complete frame length in bytes |
| 16 | variable | Opaque frame fragment |

The negotiated ATT value length includes the 16-byte header. Each fragment payload must be non-empty. A sender must split the complete encoded frame, including its existing two-byte frame-length prefix.

## Bounds and receiver behavior

- Complete frame length is at most 65,537 bytes (the existing 65,535-byte payload limit plus its two-byte prefix).
- A transfer contains at most 4,096 fragments.
- One reassembly is active per reassembler instance.
- Fragments may arrive out of order.
- A byte-identical duplicate is ignored; a conflicting duplicate aborts and clears the transfer.
- A transfer ID or metadata change while a transfer is active aborts and clears it.
- Reassembly succeeds only when all declared fragments are present and their combined length exactly matches the declared frame length.
- The reconstructed bytes must pass the existing frame decoder before being returned.
- The platform owner must apply a timeout and call reset on timeout, disconnect, pairing/session teardown, or transport replacement.

## Integration status

The shared Rust codec and unit tests are implemented. Android, iOS and Windows BLE callbacks do not yet use ECF1; until those adapters and physical-device interoperability tests are complete, oversized BLE application messages must continue to fail closed. Do not enable a plaintext fallback or bypass the Noise session.
