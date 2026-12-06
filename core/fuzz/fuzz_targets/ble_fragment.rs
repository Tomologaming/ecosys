#![no_main]

use ecosys_core::ble_fragment::{fragment_frame, BleReassembler};
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let mut raw = BleReassembler::new();
    let _ = raw.push(data);

    if data.is_empty() || data.len() > ecosys_core::MAX_MESSAGE_SIZE {
        return;
    }
    let Ok(frame) = ecosys_core::frame::encode(data) else {
        return;
    };
    let transfer_id = if data.len() >= 4 {
        u32::from_be_bytes([data[0], data[1], data[2], data[3]])
    } else {
        0
    };
    let Ok(packets) = fragment_frame(&frame, transfer_id, 64) else {
        return;
    };

    let mut reassembler = BleReassembler::new();
    for packet in packets.iter().rev() {
        let _ = reassembler.push(packet);
    }
});
