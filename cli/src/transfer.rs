//! Acknowledged `file.*` sender and receiver over an authorized session.
//!
//! The CLI uses the acknowledged flow (`file.offer`, `file.accept`, `file.ack`,
//! `file.finish`, `file.complete`) from `protocol/messages.md` and also
//! accepts the legacy streaming ending (`file.start` + `file.complete`) from
//! Windows and Android senders.

use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use ecosys_core::file_transfer::{
    ChunkDisposition, FileTransferReceiver, MAX_FILE_BYTES, MAX_FILE_CHUNK_BYTES,
};
pub use ecosys_core::file_transfer::FileOffer;
use ecosys_core::message::{encode_file_message, MessageKind, ValidatedMessage};
use sha2::{Digest, Sha256};

use crate::error::{CliError, ExitCode};
use crate::i18n::Lang;
use crate::protocol::{next_identifier, now_millis, CliSession, MESSAGE_TIMEOUT};

static QUARANTINE_COUNTER: AtomicU64 = AtomicU64::new(0);

pub struct SendCallbacks<'a> {
    pub on_file_start: &'a mut dyn FnMut(&FileOffer),
    pub on_progress: &'a mut dyn FnMut(&str, u64, u64),
    pub on_file_done: &'a mut dyn FnMut(&str),
}

pub struct ReceiveCallbacks<'a> {
    /// Called after the offer passed core validation. Return true to accept.
    pub on_offer: &'a mut dyn FnMut(&FileOffer) -> bool,
    pub on_progress: &'a mut dyn FnMut(&str, u64, u64),
    pub on_file_done: &'a mut dyn FnMut(&str, &Path),
    pub on_file_error: &'a mut dyn FnMut(&str, &str),
}

#[derive(Default)]
pub struct ReceiveSummary {
    pub files: usize,
    pub bytes: u64,
    pub rejected_offers: usize,
}

fn payload_str<'a>(payload: &'a serde_json::Value, key: &str) -> Option<&'a str> {
    payload.get(key).and_then(|value| value.as_str())
}

fn send_file_message(
    session: &mut CliSession,
    message_type: &str,
    payload: serde_json::Value,
    lang: Lang,
) -> Result<(), CliError> {
    let key = session.local_public_key;
    let envelope = encode_file_message(
        message_type,
        &next_identifier("file"),
        &key,
        now_millis(),
        payload,
    )
    .map_err(|error| {
        CliError::transfer(format!(
            "{} ({message_type}): {error}",
            lang.t("Nachricht konnte nicht kodiert werden", "Could not encode message")
        ))
    })?;
    session.send_envelope(&envelope)
}

fn error_text(code: &str, message: Option<&str>) -> String {
    match message {
        Some(text) if !text.is_empty() => format!("{code}: {text}"),
        _ => code.to_string(),
    }
}

/// Send one file offer and stream the file using per-chunk acknowledgements.
pub fn send_files(
    session: &mut CliSession,
    files: &[PathBuf],
    lang: Lang,
    callbacks: &mut SendCallbacks<'_>,
) -> Result<(), CliError> {
    session.set_timeout(Some(MESSAGE_TIMEOUT));
    for file_path in files {
        send_one_file(session, file_path, lang, callbacks)?;
    }
    Ok(())
}

fn send_one_file(
    session: &mut CliSession,
    file_path: &Path,
    lang: Lang,
    callbacks: &mut SendCallbacks<'_>,
) -> Result<(), CliError> {
    let metadata = fs::metadata(file_path).map_err(|error| {
        CliError::transfer(format!(
            "{} {}: {error}",
            lang.t("Datei kann nicht gelesen werden:", "Cannot read file:"),
            file_path.display()
        ))
    })?;
    if !metadata.is_file() {
        return Err(CliError::transfer(format!(
            "{} {}",
            lang.t("Kein reguläre Datei:", "Not a regular file:"),
            file_path.display()
        )));
    }
    if metadata.len() > MAX_FILE_BYTES {
        return Err(CliError::transfer(format!(
            "{} {} ({} > 100 MiB)",
            lang.t("Datei ist zu groß:", "File is too large:"),
            file_path.display(),
            metadata.len()
        )));
    }
    let file_name = file_path
        .file_name()
        .and_then(|name| name.to_str())
        .ok_or_else(|| {
            CliError::transfer(format!(
                "{} {}",
                lang.t("Dateiname ist nicht gültig:", "Invalid file name:"),
                file_path.display()
            ))
        })?
        .to_string();

    let size = metadata.len();
    let chunks = ((size + MAX_FILE_CHUNK_BYTES as u64 - 1) / MAX_FILE_CHUNK_BYTES as u64) as u32;
    let sha256 = hash_file(file_path, lang)?;
    let offer = FileOffer {
        transfer_id: next_identifier("transfer"),
        file_name,
        size,
        chunks,
        sha256,
    };
    offer.validate().map_err(|_| {
        CliError::transfer(format!(
            "{} '{}' {}",
            lang.t("Dateiname oder Größe wird vom Protokoll abgelehnt:", "File name or size is rejected by the protocol:"),
            offer.file_name,
            lang.t("(keine versteckten Namen, Pfadtrenner, Doppelpunkte oder Steuerzeichen)", "(no hidden names, path separators, colons or control characters)")
        ))
    })?;
    (callbacks.on_file_start)(&offer);
    (callbacks.on_progress)(&offer.file_name, 0, size);

    send_file_message(
        session,
        "file.offer",
        serde_json::json!({
            "transferId": offer.transfer_id,
            "fileName": offer.file_name,
            "size": offer.size,
            "chunks": offer.chunks,
            "sha256": offer.sha256,
        }),
        lang,
    )?;

    // Wait for accept or reject/error. The receiver may wait for a human.
    session.set_timeout(Some(MESSAGE_TIMEOUT));
    loop {
        let message = next_message(session, lang)?;
        match message.kind {
            MessageKind::FileAccept => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    break;
                }
            }
            MessageKind::FileReject => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    return Err(CliError::transfer(lang.t(
                        "Das andere Gerät hat die Datei abgelehnt.",
                        "The other device declined the file.",
                    ).to_string()));
                }
            }
            MessageKind::FileError => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    return Err(CliError::transfer(format!(
                        "{}: {}",
                        lang.t("Empfänger meldet Fehler", "Receiver reported an error"),
                        error_text(
                            payload_str(&message.payload, "code").unwrap_or("unknown"),
                            payload_str(&message.payload, "message")
                        )
                    )));
                }
            }
            MessageKind::FileCancel => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    return Err(cancel_error(lang));
                }
            }
            MessageKind::Hello | MessageKind::HelloAck | MessageKind::Ping | MessageKind::Pong => {}
            _ => {
                return Err(protocol_error(lang));
            }
        }
    }

    let mut file = File::open(file_path).map_err(|error| {
        CliError::transfer(format!(
            "{} {}: {error}",
            lang.t("Datei kann nicht geöffnet werden:", "Cannot open file:"),
            file_path.display()
        ))
    })?;
    let mut buffer = vec![0u8; MAX_FILE_CHUNK_BYTES];
    let mut sent_bytes = 0u64;
    for index in 0..chunks {
        let read = read_full(&mut file, &mut buffer).map_err(|error| {
            CliError::transfer(format!(
                "{}: {error}",
                lang.t("Datei kann nicht gelesen werden", "Could not read file")
            ))
        })?;
        if read == 0 {
            let _ = send_file_message(
                session,
                "file.cancel",
                serde_json::json!({ "transferId": offer.transfer_id }),
                lang,
            );
            return Err(CliError::transfer(lang.t(
                "Datei wurde während des Sendens verändert.",
                "File changed while sending.",
            ).to_string()));
        }
        send_file_message(
            session,
            "file.chunk",
            serde_json::json!({
                "transferId": offer.transfer_id,
                "index": index,
                "data": base64_encode(&buffer[..read]),
            }),
            lang,
        )?;

        wait_for_ack(session, &offer.transfer_id, index, lang)?;
        sent_bytes += read as u64;
        (callbacks.on_progress)(&offer.file_name, sent_bytes, size);
        if index == 0 && read != MAX_FILE_CHUNK_BYTES && chunks > 1 {
            return Err(protocol_error(lang));
        }
    }

    send_file_message(
        session,
        "file.finish",
        serde_json::json!({
            "transferId": offer.transfer_id,
            "sha256": offer.sha256,
        }),
        lang,
    )?;

    loop {
        let message = next_message(session, lang)?;
        match message.kind {
            MessageKind::FileComplete => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    let digest = payload_str(&message.payload, "sha256").unwrap_or("");
                    if digest != offer.sha256 {
                        return Err(CliError::transfer(lang.t(
                            "Prüfsumme der Bestätigung stimmt nicht überein.",
                            "Confirmation checksum does not match.",
                        ).to_string()));
                    }
                    (callbacks.on_file_done)(&offer.file_name);
                    return Ok(());
                }
            }
            MessageKind::FileError => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    return Err(CliError::transfer(format!(
                        "{}: {}",
                        lang.t("Empfänger meldet Fehler", "Receiver reported an error"),
                        error_text(
                            payload_str(&message.payload, "code").unwrap_or("unknown"),
                            payload_str(&message.payload, "message")
                        )
                    )));
                }
            }
            MessageKind::FileCancel => {
                if payload_str(&message.payload, "transferId") == Some(offer.transfer_id.as_str()) {
                    return Err(cancel_error(lang));
                }
            }
            MessageKind::FileAck => {}
            MessageKind::Hello | MessageKind::HelloAck | MessageKind::Ping | MessageKind::Pong => {}
            _ => return Err(protocol_error(lang)),
        }
    }
}

fn wait_for_ack(
    session: &mut CliSession,
    transfer_id: &str,
    index: u32,
    lang: Lang,
) -> Result<(), CliError> {
    loop {
        let message = next_message(session, lang)?;
        match message.kind {
            MessageKind::FileAck => {
                if payload_str(&message.payload, "transferId") != Some(transfer_id) {
                    return Err(protocol_error(lang));
                }
                let ack_index = message.payload.get("index").and_then(|v| v.as_u64());
                match ack_index {
                    Some(value) if value == index as u64 => return Ok(()),
                    Some(value) if value < index as u64 => continue,
                    _ => return Err(protocol_error(lang)),
                }
            }
            MessageKind::FileError => {
                if payload_str(&message.payload, "transferId") == Some(transfer_id) {
                    return Err(CliError::transfer(format!(
                        "{}: {}",
                        lang.t("Empfänger meldet Fehler", "Receiver reported an error"),
                        error_text(
                            payload_str(&message.payload, "code").unwrap_or("unknown"),
                            payload_str(&message.payload, "message")
                        )
                    )));
                }
                return Err(protocol_error(lang));
            }
            MessageKind::FileCancel => return Err(cancel_error(lang)),
            MessageKind::FileComplete => return Err(protocol_error(lang)),
            MessageKind::Hello | MessageKind::HelloAck | MessageKind::Ping | MessageKind::Pong => {}
            _ => return Err(protocol_error(lang)),
        }
    }
}

fn next_message(session: &mut CliSession, lang: Lang) -> Result<ValidatedMessage, CliError> {
    match session.receive_message(lang)? {
        Some(message) => Ok(message),
        None => Err(CliError::transfer(lang.t(
            "Das andere Gerät hat die Verbindung getrennt.",
            "The other device closed the connection.",
        ).to_string())),
    }
}

fn cancel_error(lang: Lang) -> CliError {
    CliError::transfer(lang.t(
        "Übertragung wurde abgebrochen.",
        "Transfer was cancelled.",
    ).to_string())
}

fn protocol_error(lang: Lang) -> CliError {
    CliError::new(
        ExitCode::Security,
        lang.t(
            "Unerwartete oder ungültige Protokollnachricht. Verbindung wird geschlossen.",
            "Unexpected or invalid protocol message. Closing the connection.",
        ).to_string(),
    )
}

struct Incoming {
    offer: FileOffer,
    receiver: FileTransferReceiver,
    file: Option<File>,
    quarantine: PathBuf,
    received_bytes: u64,
}

impl Incoming {
    fn cleanup(&mut self) {
        self.file.take();
        let _ = fs::remove_file(&self.quarantine);
    }
}

/// Receive files until the peer disconnects. Every offer needs consent through
/// `on_offer`; chunks are validated by the shared Rust receiver, written to a
/// private quarantine file and verified by SHA-256 before promotion.
pub fn receive_files(
    session: &mut CliSession,
    target_dir: &Path,
    lang: Lang,
    callbacks: &mut ReceiveCallbacks<'_>,
) -> Result<ReceiveSummary, CliError> {
    let mut summary = ReceiveSummary::default();
    let mut active: Option<Incoming> = None;

    let result = (|| -> Result<(), CliError> {
        loop {
            let Some(message) = session.receive_message(lang)? else {
                break;
            };
            match message.kind {
                MessageKind::Hello | MessageKind::HelloAck | MessageKind::Ping | MessageKind::Pong => {}
                MessageKind::FileOffer => {
                    let Some(transfer_id) = payload_str(&message.payload, "transferId") else {
                        return Err(protocol_error(lang));
                    };
                    if let Some(current) = active.as_mut() {
                        if !send_file_error(session, transfer_id, "busy", None, lang).is_ok() {
                            return Err(protocol_error(lang));
                        }
                        let _ = current;
                        continue;
                    }
                    let offer = match parse_offer(&message.payload) {
                        Some(offer) => offer,
                        None => {
                            let _ = send_file_error(session, transfer_id, "invalid_transfer", None, lang);
                            return Err(protocol_error(lang));
                        }
                    };
                    let mut receiver = match FileTransferReceiver::new(offer.clone()) {
                        Ok(receiver) => receiver,
                        Err(_) => {
                            let _ = send_file_error(session, &offer.transfer_id, "invalid_transfer", None, lang);
                            return Err(protocol_error(lang));
                        }
                    };
                    if !(callbacks.on_offer)(&offer) {
                        summary.rejected_offers += 1;
                        send_file_message(
                            session,
                            "file.reject",
                            serde_json::json!({ "transferId": offer.transfer_id }),
                            lang,
                        )?;
                        (callbacks.on_file_error)(&offer.file_name, lang.t("abgelehnt", "declined"));
                        continue;
                    }
                    if let Err(error) = fs::create_dir_all(target_dir) {
                        let _ = send_file_error(session, &offer.transfer_id, "io_failure", None, lang);
                        return Err(CliError::transfer(format!(
                            "{} {}: {error}",
                            lang.t("Zielordner kann nicht angelegt werden:", "Cannot create target directory:"),
                            target_dir.display()
                        )));
                    }
                    let counter = QUARANTINE_COUNTER.fetch_add(1, Ordering::Relaxed);
                    let quarantine = target_dir.join(format!(
                        ".ecosys-quarantine-{}-{counter}.part",
                        std::process::id()
                    ));
                    let file = match OpenOptions::new().write(true).create_new(true).open(&quarantine) {
                        Ok(file) => file,
                        Err(error) => {
                            let _ = send_file_error(session, &offer.transfer_id, "io_failure", None, lang);
                            return Err(CliError::transfer(format!(
                                "{} {}: {error}",
                                lang.t("Quarantänedatei kann nicht angelegt werden:", "Cannot create quarantine file:"),
                                quarantine.display()
                            )));
                        }
                    };
                    receiver.accept().map_err(|_| protocol_error(lang))?;
                    send_file_message(
                        session,
                        "file.accept",
                        serde_json::json!({ "transferId": offer.transfer_id }),
                        lang,
                    )?;
                    (callbacks.on_progress)(&offer.file_name, 0, offer.size);
                    active = Some(Incoming {
                        offer,
                        receiver,
                        file: Some(file),
                        quarantine,
                        received_bytes: 0,
                    });
                }
                MessageKind::FileChunk => {
                    let transfer_id = payload_str(&message.payload, "transferId").unwrap_or("");
                    let index = message.payload.get("index").and_then(|v| v.as_u64());
                    let data = payload_str(&message.payload, "data");
                    let current = active.as_mut().ok_or_else(|| protocol_error(lang))?;
                    if current.offer.transfer_id != transfer_id {
                        current.cleanup();
                        active = None;
                        let _ = send_file_error(session, transfer_id, "invalid_transfer", None, lang);
                        return Err(protocol_error(lang));
                    }
                    let index = match index {
                        Some(value) if value <= u32::MAX as u64 => value as u32,
                        _ => {
                            let id = current.offer.transfer_id.clone();
                            current.cleanup();
                            active = None;
                            let _ = send_file_error(session, &id, "invalid_chunk", None, lang);
                            return Err(CliError::transfer(lang.t(
                                "Ungültiger Chunk-Index.",
                                "Invalid chunk index.",
                            ).to_string()));
                        }
                    };
                    let bytes = match data.and_then(|text| crate::base64::decode(text).ok()) {
                        Some(bytes) if !bytes.is_empty() && bytes.len() <= MAX_FILE_CHUNK_BYTES => bytes,
                        _ => {
                            let id = current.offer.transfer_id.clone();
                            current.cleanup();
                            active = None;
                            let _ = send_file_error(session, &id, "invalid_chunk", None, lang);
                            return Err(CliError::transfer(lang.t(
                                "Ungültige Chunk-Daten.",
                                "Invalid chunk data.",
                            ).to_string()));
                        }
                    };
                    match current.receiver.accept_chunk(index, &bytes) {
                        Ok(ChunkDisposition::Accepted) => {
                            let write_result = current
                                .file
                                .as_mut()
                                .ok_or_else(|| protocol_error(lang))
                                .and_then(|file| {
                                    file.write_all(&bytes)
                                        .and_then(|_| file.flush())
                                        .map_err(|error| {
                                            CliError::transfer(format!(
                                                "{}: {error}",
                                                lang.t("Schreiben fehlgeschlagen", "Write failed")
                                            ))
                                        })
                                });
                            if let Err(error) = write_result {
                                let id = current.offer.transfer_id.clone();
                                current.cleanup();
                                active = None;
                                let _ = send_file_error(session, &id, "io_failure", None, lang);
                                return Err(error);
                            }
                            current.received_bytes += bytes.len() as u64;
                            let name = current.offer.file_name.clone();
                            let done = current.received_bytes;
                            let total = current.offer.size;
                            let id = current.offer.transfer_id.clone();
                            (callbacks.on_progress)(&name, done, total);
                            send_file_message(
                                session,
                                "file.ack",
                                serde_json::json!({ "transferId": id, "index": index }),
                                lang,
                            )?;
                        }
                        Ok(ChunkDisposition::Duplicate) => {
                            let id = current.offer.transfer_id.clone();
                            send_file_message(
                                session,
                                "file.ack",
                                serde_json::json!({ "transferId": id, "index": index }),
                                lang,
                            )?;
                        }
                        Err(_) => {
                            let id = current.offer.transfer_id.clone();
                            let name = current.offer.file_name.clone();
                            current.cleanup();
                            active = None;
                            let _ = send_file_error(session, &id, "invalid_chunk", None, lang);
                            (callbacks.on_file_error)(&name, lang.t("ungültige Chunk-Reihenfolge oder Größe", "invalid chunk order or size"));
                            return Err(CliError::transfer(lang.t(
                                "Ungültiger Chunk empfangen. Datei wurde verworfen.",
                                "Invalid chunk received. File was discarded.",
                            ).to_string()));
                        }
                    }
                }
                MessageKind::FileFinish => {
                    let transfer_id = payload_str(&message.payload, "transferId").unwrap_or("").to_string();
                    let digest = payload_str(&message.payload, "sha256").unwrap_or("").to_string();
                    let mut current = match active.take() {
                        Some(current) if current.offer.transfer_id == transfer_id => current,
                        Some(mut other) => {
                            other.cleanup();
                            return Err(CliError::transfer(format!(
                                "{}: {} -> {}",
                                lang.t("Übertragungs-ID passt nicht", "Transfer ID mismatch"),
                                other.offer.transfer_id,
                                transfer_id
                            )));
                        }
                        None => return Err(protocol_error(lang)),
                    };
                    if digest != current.offer.sha256 {
                        current.cleanup();
                        let name = current.offer.file_name.clone();
                        let _ = send_file_error(session, &transfer_id, "hash_mismatch", None, lang);
                        (callbacks.on_file_error)(&name, lang.t("Prüfsumme stimmt nicht", "Checksum mismatch"));
                        return Err(CliError::transfer(lang.t(
                            "Angekündigte Prüfsumme stimmt nicht mit dem Angebot überein. Datei wurde verworfen.",
                            "Announced checksum does not match the offer. File was discarded.",
                        ).to_string()));
                    }
                    finish_incoming(
                        session,
                        &mut current,
                        target_dir,
                        true,
                        lang,
                        callbacks,
                        &mut summary,
                    )?;
                }
                MessageKind::FileComplete => {
                    // Legacy streaming sender (Windows/Android): completion
                    // signal without a prior file.finish. Verify and promote,
                    // but send no extra reply.
                    let transfer_id = payload_str(&message.payload, "transferId").unwrap_or("").to_string();
                    let digest = payload_str(&message.payload, "sha256").unwrap_or("").to_string();
                    let Some(mut current) = active.take() else {
                        continue;
                    };
                    if current.offer.transfer_id != transfer_id || digest != current.offer.sha256 {
                        current.cleanup();
                        let name = current.offer.file_name.clone();
                        (callbacks.on_file_error)(&name, lang.t("Prüfsumme oder Übertragungs-ID stimmt nicht", "Checksum or transfer ID mismatch"));
                        return Err(CliError::transfer(lang.t(
                            "Abschlussmeldung passt nicht zum Angebot. Datei wurde verworfen.",
                            "Completion message does not match the offer. File was discarded.",
                        ).to_string()));
                    }
                    finish_incoming(
                        session,
                        &mut current,
                        target_dir,
                        false,
                        lang,
                        callbacks,
                        &mut summary,
                    )?;
                }
                MessageKind::FileCancel => {
                    let transfer_id = payload_str(&message.payload, "transferId").unwrap_or("");
                    if let Some(mut current) = active.take() {
                        if current.offer.transfer_id == transfer_id {
                            let name = current.offer.file_name.clone();
                            current.cleanup();
                            (callbacks.on_file_error)(&name, lang.t("vom Absender abgebrochen", "cancelled by sender"));
                        } else {
                            active = Some(current);
                        }
                    }
                }
                MessageKind::FileError => {
                    let transfer_id = payload_str(&message.payload, "transferId").unwrap_or("");
                    let code = payload_str(&message.payload, "code").unwrap_or("unknown");
                    if let Some(mut current) = active.take() {
                        if current.offer.transfer_id == transfer_id {
                            let name = current.offer.file_name.clone();
                            current.cleanup();
                            (callbacks.on_file_error)(&name, &error_text(code, None));
                            return Err(CliError::transfer(format!(
                                "{}: {}",
                                lang.t("Absender meldet Fehler", "Sender reported an error"),
                                error_text(code, payload_str(&message.payload, "message"))
                            )));
                        }
                        active = Some(current);
                    }
                }
                MessageKind::FileAck | MessageKind::FileReject | MessageKind::FileAccept => {
                    // A receiver never receives these from its sender.
                    if let Some(mut current) = active.take() {
                        current.cleanup();
                    }
                    return Err(protocol_error(lang));
                }
                _ => {
                    // Text, receipt, clipboard and other v1 messages are not
                    // part of the CLI file flow and are ignored safely.
                }
            }
        }
        Ok(())
    })();

    if let Some(mut current) = active.take() {
        current.cleanup();
        if result.is_ok() {
            return Err(CliError::transfer(lang.t(
                "Verbindung wurde während einer Übertragung getrennt. Unvollständige Datei wurde gelöscht.",
                "Connection closed during a transfer. Incomplete file was deleted.",
            ).to_string()));
        }
    }
    result?;
    // Finish the last file before returning its summary.
    Ok(summary)
}

fn finish_incoming(
    session: &mut CliSession,
    current: &mut Incoming,
    target_dir: &Path,
    send_complete: bool,
    lang: Lang,
    callbacks: &mut ReceiveCallbacks<'_>,
    summary: &mut ReceiveSummary,
) -> Result<(), CliError> {
    let name = current.offer.file_name.clone();
    let verify_result = current.receiver.finish();
    if verify_result.is_err() {
        current.cleanup();
        let _ = send_file_error(session, &current.offer.transfer_id, "hash_mismatch", None, lang);
        (callbacks.on_file_error)(&name, lang.t("Prüfsumme stimmt nicht", "Checksum mismatch"));
        return Err(CliError::transfer(lang.t(
            "SHA-256- oder Größenprüfung fehlgeschlagen. Datei wurde verworfen.",
            "SHA-256 or size verification failed. File was discarded.",
        ).to_string()));
    }
    current.file.take();
    let on_disk = fs::metadata(&current.quarantine).map(|metadata| metadata.len()).unwrap_or(u64::MAX);
    let on_disk_digest = hash_file(&current.quarantine, lang).unwrap_or_default();
    if on_disk != current.offer.size || on_disk_digest != current.offer.sha256 {
        current.cleanup();
        let _ = send_file_error(session, &current.offer.transfer_id, "hash_mismatch", None, lang);
        (callbacks.on_file_error)(&name, lang.t("Prüfsumme auf Datenträger stimmt nicht", "On-disk checksum mismatch"));
        return Err(CliError::transfer(lang.t(
            "SHA-256- oder Größenprüfung der geschriebenen Datei fehlgeschlagen. Datei wurde verworfen.",
            "SHA-256 or size verification of the written file failed. File was discarded.",
        ).to_string()));
    }
    let destination = unique_destination(target_dir, &name, lang)?;
    if let Err(error) = fs::rename(&current.quarantine, &destination) {
        current.cleanup();
        let _ = send_file_error(session, &current.offer.transfer_id, "io_failure", None, lang);
        return Err(CliError::transfer(format!(
            "{} {}: {error}",
            lang.t("Datei konnte nicht gespeichert werden:", "Could not save file:"),
            destination.display()
        )));
    }
    if send_complete {
        send_file_message(
            session,
            "file.complete",
            serde_json::json!({
                "transferId": current.offer.transfer_id,
                "sha256": current.offer.sha256,
            }),
            lang,
        )?;
    }
    summary.files += 1;
    summary.bytes += current.offer.size;
    (callbacks.on_file_done)(&name, &destination);
    Ok(())
}

fn send_file_error(
    session: &mut CliSession,
    transfer_id: &str,
    code: &str,
    message: Option<&str>,
    lang: Lang,
) -> Result<(), CliError> {
    let mut payload = serde_json::json!({
        "transferId": transfer_id,
        "code": code,
    });
    if let Some(text) = message {
        if !text.is_empty() && text.len() <= 200 && !text.chars().any(char::is_control) {
            payload["message"] = serde_json::Value::String(text.to_string());
        }
    }
    send_file_message(session, "file.error", payload, lang)
}

fn parse_offer(payload: &serde_json::Value) -> Option<FileOffer> {
    Some(FileOffer {
        transfer_id: payload_str(payload, "transferId")?.to_string(),
        file_name: payload_str(payload, "fileName")?.to_string(),
        size: payload.get("size")?.as_u64()?,
        chunks: u32::try_from(payload.get("chunks")?.as_u64()?).ok()?,
        sha256: payload_str(payload, "sha256")?.to_string(),
    })
}

fn read_full(file: &mut File, buffer: &mut [u8]) -> std::io::Result<usize> {
    let mut total = 0;
    while total < buffer.len() {
        match file.read(&mut buffer[total..]) {
            Ok(0) => break,
            Ok(read) => total += read,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        }
    }
    Ok(total)
}

/// SHA-256 of a local file as 64 lowercase hex characters.
pub fn hash_file(path: &Path, lang: Lang) -> Result<String, CliError> {
    let mut file = File::open(path).map_err(|error| {
        CliError::transfer(format!(
            "{} {}: {error}",
            lang.t("Datei kann nicht geöffnet werden:", "Cannot open file:"),
            path.display()
        ))
    })?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 64 * 1024];
    loop {
        let read = file.read(&mut buffer).map_err(|error| {
            CliError::transfer(format!(
                "{}: {error}",
                lang.t("Datei kann nicht gelesen werden", "Could not read file")
            ))
        })?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write as _;
        let _ = write!(hex, "{byte:02x}");
    }
    Ok(hex)
}

/// Pick a collision-safe path inside `target_dir`. The peer-supplied name is
/// only accepted as one normal path component; nothing can escape the folder.
pub fn unique_destination(target_dir: &Path, file_name: &str, lang: Lang) -> Result<PathBuf, CliError> {
    if !is_safe_component(file_name) {
        return Err(CliError::security(format!(
            "{} '{}'",
            lang.t("Unsicherer Dateiname wurde abgelehnt:", "Unsafe file name was rejected:"),
            file_name
        )));
    }
    let direct = target_dir.join(file_name);
    if !direct.exists() {
        return Ok(direct);
    }
    let (stem, extension) = split_extension(file_name);
    for counter in 1..=10_000u32 {
        let suffix = format!(" ({counter})");
        let max_stem = 255usize
            .saturating_sub(suffix.len())
            .saturating_sub(extension.len() + 1);
        let bounded_stem = truncate_utf8(stem, max_stem);
        let candidate = format!("{bounded_stem}{suffix}.{extension}");
        if !is_safe_component(&candidate) {
            continue;
        }
        let path = target_dir.join(&candidate);
        if !path.exists() {
            return Ok(path);
        }
    }
    Err(CliError::transfer(lang.t(
        "Kein freier Dateiname im Zielordner gefunden.",
        "No free file name found in the target folder.",
    ).to_string()))
}

fn is_safe_component(name: &str) -> bool {
    if name.is_empty() || name.len() > 255 || name.starts_with('.') {
        return false;
    }
    if name.chars().any(|c| c.is_control() || matches!(c, '/' | '\\' | ':')) {
        return false;
    }
    let mut components = Path::new(name).components();
    matches!((components.next(), components.next()), (Some(Component::Normal(_)), None))
}

fn split_extension(name: &str) -> (&str, &str) {
    match name.rsplit_once('.') {
        Some((stem, extension)) if !stem.is_empty() && !extension.is_empty() => (stem, extension),
        _ => (name, ""),
    }
}

fn truncate_utf8(value: &str, max_bytes: usize) -> &str {
    if value.len() <= max_bytes {
        return value;
    }
    let mut end = max_bytes;
    while end > 0 && !value.is_char_boundary(end) {
        end -= 1;
    }
    &value[..end]
}

/// Standard RFC 4648 Base64 with padding (same alphabet as the Rust encoder).
pub fn base64_encode(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut output = String::with_capacity((input.len() + 2) / 3 * 4);
    for chunk in input.chunks(3) {
        let first = chunk[0] as u32;
        let second = chunk.get(1).copied().unwrap_or(0) as u32;
        let third = chunk.get(2).copied().unwrap_or(0) as u32;
        let triple = (first << 16) | (second << 8) | third;
        output.push(TABLE[((triple >> 18) & 0x3F) as usize] as char);
        output.push(TABLE[((triple >> 12) & 0x3F) as usize] as char);
        output.push(if chunk.len() > 1 { TABLE[((triple >> 6) & 0x3F) as usize] as char } else { '=' });
        output.push(if chunk.len() > 2 { TABLE[(triple & 0x3F) as usize] as char } else { '=' });
    }
    output
}

#[allow(dead_code)]
fn _unused_timeout() -> Duration {
    MESSAGE_TIMEOUT
}
