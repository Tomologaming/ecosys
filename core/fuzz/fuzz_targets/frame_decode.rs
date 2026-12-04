#![no_main]

use ecosys_core::frame::FrameDecoder;
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    // Exercise the same byte stream across two arbitrary callback boundaries.
    let split = data.len() / 2;
    let mut decoder = FrameDecoder::new();
    let _ = decoder.push(&data[..split]);
    let _ = decoder.push(&data[split..]);

    // A fresh decoder also exercises single-callback and coalesced-frame input.
    let mut whole = FrameDecoder::new();
    let _ = whole.push(data);
});
