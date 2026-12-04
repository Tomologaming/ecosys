//! Strict, bounded validation for decrypted `ecosys/1` application envelopes.
//!
//! This parser must only be called after Noise frame authentication. It does
//! not establish peer identity: callers must bind `sender` to the authenticated
//! peer's locally stored device identity before dispatching user data.

use serde::Deserialize;
use serde_json::Value;

use crate::CoreError;

pub const PROTOCOL_V1: &str = "ecosys/1";
pub const MAX_ENVELOPE_BYTES: usize = 60 * 1024;
pub const MAX_IDENTIFIER_BYTES: usize = 128;
pub const MAX_TEXT_BYTES: usize = 16 * 1024;
pub const MAX_DEVICE_NAME_BYTES: usize = 64;
pub const MAX_CAPABILITIES: usize = 32;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum MessageKind {
    Hello,
    HelloAck,
    Ping,
    Pong,
    Text,
    Receipt,
}

impl MessageKind {
    fn parse(value: &str) -> Result<Self, CoreError> {
        match value {
            "hello" => Ok(Self::Hello),
            "hello.ack" => Ok(Self::HelloAck),
            "ping" => Ok(Self::Ping),
            "pong" => Ok(Self::Pong),
            "text" => Ok(Self::Text),
            "receipt" => Ok(Self::Receipt),
            _ => Err(CoreError::InvalidMessage),
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Envelope {
    protocol: String,
    #[serde(rename = "type")]
    message_type: String,
    message_id: String,
    sender: String,
    timestamp: i64,
    payload: Value,
}

/// A validated envelope. Payload remains JSON data so platform dispatchers can
/// map the small, versioned schema into native UI models without reparsing JSON.
#[derive(Clone, Debug, PartialEq)]
pub struct ValidatedMessage {
    pub kind: MessageKind,
    pub message_id: String,
    pub sender: String,
    pub timestamp: i64,
    pub payload: Value,
}

impl ValidatedMessage {
    pub fn parse(input: &[u8]) -> Result<Self, CoreError> {
        if input.is_empty() || input.len() > MAX_ENVELOPE_BYTES {
            return Err(CoreError::InvalidMessage);
        }
        let envelope: Envelope =
            serde_json::from_slice(input).map_err(|_| CoreError::InvalidMessage)?;

        if envelope.protocol != PROTOCOL_V1
            || !valid_identifier(&envelope.message_id)
            || !valid_identifier(&envelope.sender)
            || envelope.timestamp < 0
            || !envelope.payload.is_object()
        {
            return Err(CoreError::InvalidMessage);
        }

        let kind = MessageKind::parse(&envelope.message_type)?;
        validate_payload(kind, &envelope.payload)?;

        Ok(Self {
            kind,
            message_id: envelope.message_id,
            sender: envelope.sender,
            timestamp: envelope.timestamp,
            payload: envelope.payload,
        })
    }
}

fn valid_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= MAX_IDENTIFIER_BYTES
        && value.bytes().all(|byte| {
            byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-' | b'.' | b':')
        })
}

fn required_string<'a>(payload: &'a Value, key: &str, max_bytes: usize) -> Result<&'a str, CoreError> {
    let value = payload.get(key).and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if value.is_empty() || value.len() > max_bytes || value.chars().any(char::is_control) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(value)
}

fn required_text(payload: &Value) -> Result<(), CoreError> {
    let value = payload.get("text").and_then(Value::as_str).ok_or(CoreError::InvalidMessage)?;
    if value.is_empty() || value.len() > MAX_TEXT_BYTES
        || value.chars().any(|character| character.is_control() && character != '\n' && character != '\t')
    {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

fn validate_capabilities(payload: &Value) -> Result<(), CoreError> {
    let values = payload.get("capabilities").and_then(Value::as_array)
        .ok_or(CoreError::InvalidMessage)?;
    if values.len() > MAX_CAPABILITIES || values.iter().any(|value| {
        value.as_str().map_or(true, |item| item.is_empty() || item.len() > 48
            || !item.bytes().all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-' | b'_')))
    }) {
        return Err(CoreError::InvalidMessage);
    }
    Ok(())
}

fn validate_payload(kind: MessageKind, payload: &Value) -> Result<(), CoreError> {
    match kind {
        MessageKind::Hello => {
            required_string(payload, "deviceName", MAX_DEVICE_NAME_BYTES)?;
            required_string(payload, "platform", 16)?;
            validate_capabilities(payload)?;
        }
        MessageKind::HelloAck => validate_capabilities(payload)?,
        MessageKind::Ping | MessageKind::Pong => {
            if !payload.as_object().is_some_and(|object| object.is_empty()) {
                return Err(CoreError::InvalidMessage);
            }
        }
        MessageKind::Text => required_text(payload)?,
        MessageKind::Receipt => {
            let id = payload.get("receivedMessageId").and_then(Value::as_str)
                .ok_or(CoreError::InvalidMessage)?;
            if !valid_identifier(id) || payload.get("status").and_then(Value::as_str) != Some("delivered") {
                return Err(CoreError::InvalidMessage);
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn envelope(kind: &str, payload: &str) -> Vec<u8> {
        format!(r#"{{"protocol":"ecosys/1","type":"{kind}","messageId":"m-1","sender":"device_1","timestamp":1770000000000,"payload":{payload}}}"#).into_bytes()
    }

    #[test]
    fn accepts_hello_text_and_delivery_receipt() {
        assert_eq!(ValidatedMessage::parse(&envelope("hello", r#"{"deviceName":"Laptop","platform":"windows","capabilities":["hello","text"]}"#)).unwrap().kind, MessageKind::Hello);
        assert_eq!(ValidatedMessage::parse(&envelope("text", r#"{"text":"Hallo\nWelt 👋"}"#)).unwrap().kind, MessageKind::Text);
        assert_eq!(ValidatedMessage::parse(&envelope("receipt", r#"{"receivedMessageId":"m-1","status":"delivered"}"#)).unwrap().kind, MessageKind::Receipt);
    }

    #[test]
    fn rejects_missing_or_wrong_envelope_fields() {
        assert!(ValidatedMessage::parse(br#"{"protocol":"ecosys/1","type":"ping","messageId":"m","sender":"d","timestamp":1}"#).is_err());
        assert!(ValidatedMessage::parse(&envelope("unknown", "{}")).is_err());
        assert!(ValidatedMessage::parse(&envelope("ping", "[]")).is_err());
        assert!(ValidatedMessage::parse(&envelope("ping", "{}")).is_ok());
    }

    #[test]
    fn rejects_invalid_ids_timestamps_and_protocol_versions() {
        let bad = br#"{"protocol":"ecosys/2","type":"ping","messageId":"m","sender":"d","timestamp":1,"payload":{}}"#;
        assert!(ValidatedMessage::parse(bad).is_err());
        let bad = br#"{"protocol":"ecosys/1","type":"ping","messageId":"m","sender":"d","timestamp":-1,"payload":{}}"#;
        assert!(ValidatedMessage::parse(bad).is_err());
    }

    #[test]
    fn enforces_text_and_capability_bounds() {
        let huge = format!(r#"{{"protocol":"ecosys/1","type":"text","messageId":"m","sender":"d","timestamp":1,"payload":{{"text":"{}"}}}}"#, "x".repeat(MAX_TEXT_BYTES + 1));
        assert!(ValidatedMessage::parse(huge.as_bytes()).is_err());
        let many = format!(r#"{{"protocol":"ecosys/1","type":"hello","messageId":"m","sender":"d","timestamp":1,"payload":{{"deviceName":"Phone","platform":"ios","capabilities":[{}]}}}}"#, (0..=MAX_CAPABILITIES).map(|_| r#""text""#).collect::<Vec<_>>().join(","));
        assert!(ValidatedMessage::parse(many.as_bytes()).is_err());
    }

    #[test]
    fn permits_multiline_text_but_rejects_other_control_characters_and_bad_receipts() {
        assert!(ValidatedMessage::parse(&envelope("text", r#"{"text":"line one\nline two\tindented"}"#)).is_ok());
        assert!(ValidatedMessage::parse(&envelope("text", r#"{"text":"bad\rtext"}"#)).is_err());
        assert!(ValidatedMessage::parse(&envelope("receipt", r#"{"receivedMessageId":"m","status":"read"}"#)).is_err());
    }
}
