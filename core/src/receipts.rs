//! Bounded sender-side delivery receipt tracking.
//!
//! The platform calls this ledger only after the shared SecureSession has
//! authenticated and peer-bound an incoming `receipt` envelope. It tracks
//! message IDs, not message content, and is intentionally session-scoped.

use std::collections::{HashMap, VecDeque};

/// Maximum number of unexpired outgoing message IDs retained per session.
pub const MAX_PENDING_DELIVERIES: usize = 4096;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DeliveryStatus {
    Pending,
    Delivered,
}

/// Bounded in-memory receipt state. Closing a session should drop the ledger.
#[derive(Default)]
pub struct DeliveryReceiptLedger {
    states: HashMap<String, DeliveryStatus>,
    order: VecDeque<String>,
}

impl DeliveryReceiptLedger {
    /// Record a successfully encrypted/sent message ID.
    ///
    /// Returns false for malformed IDs or an ID already present in the
    /// current window. IDs use the same ASCII alphabet as ecosys/1 identifiers.
    pub fn track(&mut self, message_id: &str) -> bool {
        if !valid_id(message_id) || self.states.contains_key(message_id) {
            return false;
        }
        let id = message_id.to_owned();
        self.states.insert(id.clone(), DeliveryStatus::Pending);
        self.order.push_back(id);
        if self.order.len() > MAX_PENDING_DELIVERIES {
            if let Some(expired) = self.order.pop_front() {
                self.states.remove(&expired);
            }
        }
        true
    }

    /// Mark a known outgoing message as delivered.
    ///
    /// Unknown, expired and duplicate receipts return false. The caller must
    /// first validate the receipt and authenticate its sender with SecureSession.
    pub fn mark_delivered(&mut self, received_message_id: &str) -> bool {
        match self.states.get_mut(received_message_id) {
            Some(status @ DeliveryStatus::Pending) => {
                *status = DeliveryStatus::Delivered;
                true
            }
            _ => false,
        }
    }

    pub fn status(&self, message_id: &str) -> Option<DeliveryStatus> {
        self.states.get(message_id).copied()
    }

    pub fn pending_count(&self) -> usize {
        self.states.values().filter(|status| **status == DeliveryStatus::Pending).count()
    }

    pub fn clear(&mut self) {
        self.states.clear();
        self.order.clear();
    }
}

fn valid_id(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tracks_and_acknowledges_only_known_pending_messages() {
        let mut ledger = DeliveryReceiptLedger::default();
        assert!(ledger.track("msg-1"));
        assert_eq!(ledger.status("msg-1"), Some(DeliveryStatus::Pending));
        assert_eq!(ledger.pending_count(), 1);
        assert!(ledger.mark_delivered("msg-1"));
        assert_eq!(ledger.status("msg-1"), Some(DeliveryStatus::Delivered));
        assert_eq!(ledger.pending_count(), 0);
        assert!(!ledger.mark_delivered("msg-1"));
        assert!(!ledger.mark_delivered("unknown"));
    }

    #[test]
    fn rejects_invalid_and_duplicate_ids() {
        let mut ledger = DeliveryReceiptLedger::default();
        assert!(!ledger.track(""));
        assert!(!ledger.track("bad id"));
        assert!(!ledger.track(&"x".repeat(129)));
        assert!(ledger.track("same"));
        assert!(!ledger.track("same"));
    }

    #[test]
    fn bounds_memory_and_evicts_oldest_entries() {
        let mut ledger = DeliveryReceiptLedger::default();
        for index in 0..MAX_PENDING_DELIVERIES {
            assert!(ledger.track(&format!("message-{index}")));
        }
        assert_eq!(ledger.states.len(), MAX_PENDING_DELIVERIES);
        assert!(ledger.track("newest"));
        assert_eq!(ledger.states.len(), MAX_PENDING_DELIVERIES);
        assert_eq!(ledger.status("message-0"), None);
        assert_eq!(ledger.status("newest"), Some(DeliveryStatus::Pending));
    }

    #[test]
    fn clear_drops_all_session_state() {
        let mut ledger = DeliveryReceiptLedger::default();
        assert!(ledger.track("message-1"));
        ledger.clear();
        assert_eq!(ledger.status("message-1"), None);
        assert_eq!(ledger.pending_count(), 0);
    }
}
