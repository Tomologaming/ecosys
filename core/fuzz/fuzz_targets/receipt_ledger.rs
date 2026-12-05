#![no_main]

use ecosys_core::receipts::{DeliveryReceiptLedger, MAX_PENDING_DELIVERIES};
use ecosys_core::DeliveryStatus;
use libfuzzer_sys::fuzz_target;

fuzz_target!(|data: &[u8]| {
    let mut ledger = DeliveryReceiptLedger::default();

    // Each input byte creates one distinct pending ID. With max_len above the
    // ledger capacity, arbitrary inputs exercise FIFO eviction at the boundary.
    for (index, operation) in data.iter().enumerate() {
        let id = format!("fuzz-{index}");
        assert!(ledger.track(&id));

        // Some IDs receive one valid acknowledgement; a duplicate must be inert.
        if *operation & 1 == 1 {
            assert!(ledger.mark_delivered(&id));
            assert_eq!(ledger.status(&id), Some(DeliveryStatus::Delivered));
            assert!(!ledger.mark_delivered(&id));
        } else {
            assert_eq!(ledger.status(&id), Some(DeliveryStatus::Pending));
        }

        if index >= MAX_PENDING_DELIVERIES {
            let expired = format!("fuzz-{}", index - MAX_PENDING_DELIVERIES);
            assert_eq!(ledger.status(&expired), None);
        }

        if index % 32 == 31 {
            assert!(ledger.pending_count() <= MAX_PENDING_DELIVERIES);
        }
    }

    assert!(ledger.pending_count() <= MAX_PENDING_DELIVERIES);
});
