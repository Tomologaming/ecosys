#![no_main]

use ecosys_core::ValidatedMessage;
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    // Arbitrary bytes must never panic or bypass the bounded v1 validator.
    let _ = ValidatedMessage::parse(data);
});
