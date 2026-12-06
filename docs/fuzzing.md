# Core protocol fuzzing

Ecosys has three `cargo-fuzz` targets under `core/fuzz`:

- `message_parse` sends arbitrary bytes through the bounded `ecosys/1` parser and peer-binding check. It also generates a valid peer-bound text envelope to exercise the success path and verifies that the replay guard rejects a duplicate message ID.
- `frame_decode` exercises the incremental length-prefixed frame decoder with split and coalesced input.
- `receipt_ledger` generates unique outgoing IDs, exercises valid and duplicate receipts, and verifies the bounded FIFO eviction behavior.
- `ble_fragment` exercises malformed fragment packets and generates valid fragmented frames, including reverse-order reassembly.

## Seed corpora

The checked-in corpora are part of the regression inputs:

- `corpus/message_parse` contains valid hello, multiline text and receipt envelopes, valid peer-bound text/receipt envelopes for the fixed fuzz key, as well as invalid message type, timestamp and payload-shape examples. The peer-bound seeds let mutations explore both accepted and rejected sender-binding paths.
- `corpus/frame_decode` contains a valid 8 KiB length-prefixed frame.
- `corpus/receipt_ledger` contains more than 4,096 unique-ID operations to cross the ledger's configured capacity.

When a campaign finds a crash, libFuzzer writes a reproducer under `core/fuzz/artifacts`. CI uploads this directory even when the fuzz step fails; uploaded artifacts are retained for 30 days. Any confirmed issue should be minimized, reviewed and added to the relevant checked-in corpus before the fix is considered complete.

## Run locally

Install a nightly Rust toolchain, LLVM tools and `cargo-fuzz`, then run:

```bash
cargo install cargo-fuzz --locked
cd core/fuzz
cargo fuzz run message_parse -- -max_len=16384
cargo fuzz run frame_decode -- -max_len=16384
cargo fuzz run receipt_ledger -- -max_len=16384
```

A bounded local smoke run:

```bash
cargo fuzz run message_parse -- -max_total_time=60 -max_len=16384
cargo fuzz run frame_decode -- -max_total_time=60 -max_len=16384
cargo fuzz run receipt_ledger -- -max_total_time=60 -max_len=16384
```

## CI campaigns

The `Core Protocol Fuzz Tests` workflow has two levels:

- Pull requests and pushes touching the core run a 45-second smoke campaign per target.
- The weekly schedule and manual workflow dispatch run a 10-minute campaign per target.

Both levels use a maximum input size of 16 KiB, report libFuzzer statistics and upload crash reproducers when present. The extended job is a repeatable longer campaign, not an exhaustive or multi-day security audit.

## Security limits

A clean fuzz run only means that no crash or sanitizer-detected issue was found for the inputs explored in that run. It does not prove the protocol or cryptographic implementation secure. The current targets cover the bounded application parser, sender binding/replay handling, frame decoder and delivery receipt ledger; they do not replace a full Noise state-machine audit, platform review, physical-device interoperability testing or independent cryptographic review. Longer continuous campaigns and a separately retained, reviewed regression corpus remain future work.
