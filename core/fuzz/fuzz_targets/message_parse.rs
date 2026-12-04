#![no_main]

use ecosys_core::message::{device_id_from_static_key, MessageReplayGuard};
use ecosys_core::ValidatedMessage;
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let remote_static_key = [0x5au8; 32];

    // Arbitrary bytes must never panic or bypass the bounded v1 validator.
    let _ = ValidatedMessage::parse(data);
    let _ = ValidatedMessage::parse_for_peer(data, &remote_static_key);

    // Keep a valid, peer-bound message in the mutation path so fuzzing reaches
    // successful sender-binding and replay-guard branches, not only errors.
    // The leading character also keeps the generated text valid for empty input.
    let sender = device_id_from_static_key(&remote_static_key);
    let mut text = String::from("0");
    text.push_str(
        &data.iter()
            .take(8191)
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>(),
    );
    let valid = format!(
        "{{\"protocol\":\"ecosys/1\",\"type\":\"text\",\"messageId\":\"fuzz-generated\",\"sender\":\"{sender}\",\"timestamp\":0,\"payload\":{{\"text\":\"{text}\"}}}}"
    );

    let message = ValidatedMessage::parse_for_peer(valid.as_bytes(), &remote_static_key)
        .expect("generated peer-bound text envelope must validate");
    let mut replay = MessageReplayGuard::default();
    assert!(replay.accept(&message).is_ok());
    assert!(replay.accept(&message).is_err());
});
