# Core protocol fuzzing

Ecosys includes two `cargo-fuzz` targets under `core/fuzz`:

- `message_parse` feeds arbitrary byte strings into the bounded `ecosys/1` envelope parser.
- `frame_decode` exercises the incremental length-prefixed frame decoder with split and coalesced input.

## Run locally

Install a nightly Rust toolchain, LLVM tools and `cargo-fuzz`, then run:

```bash
cargo install cargo-fuzz --locked
cd core/fuzz
cargo fuzz run message_parse
cargo fuzz run frame_decode
```

To run a bounded smoke test:

```bash
cargo fuzz run message_parse -- -max_total_time=60
cargo fuzz run frame_decode -- -max_total_time=60
```

The `Core Protocol Fuzz Smoke Tests` workflow runs short fuzz sessions for pull requests and pushes that touch the core, plus a weekly scheduled run and a manual dispatch option. The CI smoke duration is a regression tripwire, not exhaustive fuzz coverage.

## Security limits

A clean fuzz run does not prove the parser or protocol secure. It only reports that no crash or sanitizer-detected issue was found for the inputs explored in that run. Longer campaigns, retained regression corpora, physical-device interoperability testing and an independent cryptographic review remain necessary. Fuzzing does not replace code review, protocol analysis or platform-specific testing.
