#![no_main]

use ecosys_core::message::MessageReplayGuard;
use ecosys_core::ValidatedMessage;
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let remote_static_key = [0x5au8; 32];

    // Arbitrary bytes must never panic or bypass the bounded v1 validator.
    let _ = ValidatedMessage::parse(data);

    // Peer-bound corpus seeds keep valid envelopes in the mutation queue. Their
    // mutated headers exercise both accepted and rejected sender-binding paths.
    if let Ok(message) = ValidatedMessage::parse_for_peer(data, &remote_static_key) {
        let mut replay = MessageReplayGuard::default();
        assert!(replay.accept(&message).is_ok());
        assert!(replay.accept(&message).is_err());
    }
});
