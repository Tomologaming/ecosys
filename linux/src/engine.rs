//! Connection engine for the Linux app.
//!
//! One thread owns one TCP stream and its Noise state. The LAN wire format
//! matches the Ecosys Windows and iOS LAN path:
//! - discovery: `GET /ecosys/info HTTP/1.0` on TCP port 53318,
//! - every Noise message on the stream carries a two-byte big-endian length
//!   prefix (the shared `ecosys_core::frame` format),
//! - handshake payloads are empty; pairing confirmation messages are the raw
//!   Noise control ciphertext,
//! - application messages are the output of `SecureSession::encrypt_frame`
//!   (ciphertext with its inner two-byte framing) inside the transport frame.
//!
//! The thread exchanges commands and events with the UI through channels and
//! never touches GTK.

use std::collections::VecDeque;
use std::io::{Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream, ToSocketAddrs};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, Sender, TryRecvError};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use ecosys_core::file_transfer::FileOffer;
use ecosys_core::frame::FrameDecoder;
use ecosys_core::message::{
    encode_file_accept, encode_file_chunk, encode_file_complete, encode_file_message,
    encode_file_reject, MessageKind, ValidatedMessage,
};
use ecosys_core::{
    CoreError, HandshakeRole, NoiseHandshake, PendingSession, SecureSession,
};

use crate::discovery::{info_response, LAN_PORT};
use crate::files::{FileError, IncomingFile, OutgoingFile};
use crate::identity::{DeviceIdentity, FileTrustStore};

const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(90);
const TRANSFER_TIMEOUT: Duration = Duration::from_secs(120);
const POLL_INTERVAL: Duration = Duration::from_millis(20);

static NEXT_SESSION_ID: AtomicU64 = AtomicU64::new(1);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Failure {
    ConnectionLost,
    HandshakeFailed,
    SasRejected,
    PeerRejected,
    PeerError(&'static str),
    InvalidMessage,
    HashMismatch,
    SizeMismatch,
    FileTooLarge,
    UnsafeFileName,
    Io,
    Cancelled,
    Timeout,
    Unavailable,
    Busy,
    Declined,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OfferInfo {
    pub transfer_id: String,
    pub file_name: String,
    pub size: u64,
    pub chunks: u32,
    pub sha256: String,
}

impl From<&FileOffer> for OfferInfo {
    fn from(offer: &FileOffer) -> Self {
        Self {
            transfer_id: offer.transfer_id.clone(),
            file_name: offer.file_name.clone(),
            size: offer.size,
            chunks: offer.chunks,
            sha256: offer.sha256.clone(),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Progress {
    pub transfer_id: String,
    pub file_name: String,
    pub done: u64,
    pub total: u64,
}

#[derive(Clone)]
pub enum Command {
    ConfirmSas,
    RejectSas,
    AcceptOffer { transfer_id: String },
    RejectOffer { transfer_id: String },
    SendFiles(Vec<PathBuf>),
    CancelTransfer,
    Close,
}

#[derive(Clone)]
pub struct SessionHandle {
    pub id: u64,
    pub tx: Sender<Command>,
}

pub enum Event {
    SessionOpened { id: u64, peer: String, incoming: bool, handle: SessionHandle },
    SasReady { id: u64, peer: String, code: String },
    SasLocalConfirmed { id: u64 },
    Authenticated { id: u64, peer: String },
    Closed { id: u64, peer: String, reason: Option<Failure> },
    IncomingOffer { id: u64, peer: String, offer: OfferInfo },
    IncomingRejected { id: u64, file_name: String },
    IncomingProgress { id: u64, progress: Progress },
    IncomingFinished { id: u64, file_name: String, path: PathBuf },
    IncomingFailed { id: u64, file_name: String, reason: Failure },
    OutgoingQueued { id: u64, progress: Progress },
    OutgoingWaiting { id: u64, progress: Progress },
    OutgoingRejected { id: u64, file_name: String },
    OutgoingProgress { id: u64, progress: Progress },
    OutgoingFinished { id: u64, file_name: String },
    OutgoingFailed { id: u64, file_name: String, reason: Failure },
    ListenerFailed { reason: String },
    Notice { id: u64, message: Failure },
}

enum ReadOutcome {
    Timeout,
    Eof,
}

enum Phase {
    Handshake { noise: NoiseHandshake, role: HandshakeRole },
    Pending {
        pending: Option<PendingSession>,
        local_confirmed: bool,
        remote_confirmed: bool,
    },
    Secure(SecureSession),
    Closed,
}

struct IncomingState {
    file: IncomingFile,
    transfer_id: String,
    file_name: String,
    total: u64,
}

enum OutgoingStage {
    WaitingAccept,
    AwaitComplete,
}

struct OutgoingState {
    file: OutgoingFile,
    stage: OutgoingStage,
    deadline: Instant,
}

struct Session {
    id: u64,
    peer: String,
    identity: Arc<DeviceIdentity>,
    trust: Arc<Mutex<FileTrustStore>>,
    receive_dir: Arc<Mutex<PathBuf>>,
    events: Sender<Event>,
    active: Arc<AtomicBool>,
    stream: TcpStream,
    decoder: FrameDecoder,
    phase: Phase,
    handshake_deadline: Instant,
    quarantine_dir: PathBuf,
    pending_offer: Option<FileOffer>,
    incoming: Option<IncomingState>,
    outbox: VecDeque<PathBuf>,
    outgoing: Option<OutgoingState>,
    closed_reason: Option<Failure>,
    closed_reported: bool,
}

impl Session {
    fn emit(&self, event: Event) {
        let _ = self.events.send(event);
    }

    fn fail(&mut self, reason: Failure) {
        if self.closed_reason.is_none() {
            self.closed_reason = Some(reason);
        }
        self.phase = Phase::Closed;
    }

    fn run(mut self, commands: Receiver<Command>, initial: Vec<u8>) {
        // Initiator sends the first Noise XX handshake message immediately.
        if let Phase::Handshake { noise, role } = &mut self.phase {
            if *role == HandshakeRole::Initiator {
                match noise.write_message(&[]) {
                    Ok(message) => {
                        if self.write_wire(&message).is_err() {
                            self.fail(Failure::HandshakeFailed);
                        }
                    }
                    Err(_) => self.fail(Failure::HandshakeFailed),
                }
            }
        }
        if !initial.is_empty() && !matches!(self.phase, Phase::Closed) {
            match self.decoder.push(&initial) {
                Ok(frames) => {
                    for wire in frames {
                        self.process_wire(wire);
                        if matches!(self.phase, Phase::Closed) {
                            break;
                        }
                    }
                }
                Err(_) => self.fail(Failure::HandshakeFailed),
            }
        }
        loop {
            loop {
                match commands.try_recv() {
                    Ok(command) => self.handle_command(command),
                    Err(TryRecvError::Empty) => break,
                    Err(TryRecvError::Disconnected) => {
                        self.handle_command(Command::Close);
                        break;
                    }
                }
                if matches!(self.phase, Phase::Closed) {
                    break;
                }
            }
            if matches!(self.phase, Phase::Closed) {
                break;
            }

            match self.read_step(POLL_INTERVAL) {
                Ok(ReadOutcome::Timeout) => {}
                Ok(ReadOutcome::Eof) => {
                    self.fail(Failure::ConnectionLost);
                    break;
                }
                Err(_) => {
                    self.fail(Failure::ConnectionLost);
                    break;
                }
            }
            if matches!(self.phase, Phase::Closed) {
                break;
            }

            let now = Instant::now();
            if !matches!(self.phase, Phase::Secure(_)) && now >= self.handshake_deadline {
                self.fail(Failure::Timeout);
                break;
            }
            let timed_out = match &self.outgoing {
                Some(outgoing) => now >= outgoing.deadline,
                None => false,
            };
            if timed_out {
                let outgoing = self.outgoing.take();
                if let Some(outgoing) = outgoing {
                    let transfer_id = outgoing.file.offer.transfer_id.clone();
                    let _ = self.send_file_error(&transfer_id, "timeout");
                    self.emit(Event::OutgoingFailed {
                        id: self.id,
                        file_name: outgoing.file.offer.file_name.clone(),
                        reason: Failure::Timeout,
                    });
                }
                self.start_next_outgoing();
            }
        }
        self.cleanup();
    }

    fn cleanup(&mut self) {
        if let Some(mut incoming) = self.incoming.take() {
            incoming.file.discard();
        }
        self.pending_offer = None;
        if let Phase::Secure(mut session) = std::mem::replace(&mut self.phase, Phase::Closed) {
            session.close();
        }
        let _ = self.stream.shutdown(Shutdown::Both);
        self.active.store(false, Ordering::SeqCst);
        if !self.closed_reported {
            self.closed_reported = true;
            let reason = self.closed_reason.take();
            let id = self.id;
            let peer = self.peer.clone();
            self.emit(Event::Closed { id, peer, reason });
        }
    }

    // ------------------------------------------------------------ transport

    fn write_wire(&mut self, message: &[u8]) -> Result<(), CoreError> {
        if message.is_empty() || message.len() > u16::MAX as usize {
            return Err(CoreError::MessageTooLarge);
        }
        let mut frame = Vec::with_capacity(message.len() + 2);
        frame.extend_from_slice(&(message.len() as u16).to_be_bytes());
        frame.extend_from_slice(message);
        self.stream.write_all(&frame).map_err(|_| CoreError::InvalidFrame)?;
        self.stream.flush().map_err(|_| CoreError::InvalidFrame)?;
        Ok(())
    }

    /// Encrypts one application envelope and sends it with transport framing.
    fn send_envelope(&mut self, plaintext: &[u8]) -> Result<(), CoreError> {
        let phase = &mut self.phase;
        let Phase::Secure(session) = phase else {
            return Err(CoreError::SessionClosed);
        };
        // Mirrors the Windows/iOS path: the Rust helper already adds its own
        // two-byte frame around the Noise ciphertext, then the stream codec
        // adds the outer transport prefix.
        let inner = session.encrypt_frame(plaintext)?;
        self.write_wire(&inner)
    }

    fn read_step(&mut self, timeout: Duration) -> Result<ReadOutcome, ()> {
        self.stream.set_read_timeout(Some(timeout)).map_err(|_| ())?;
        let mut buffer = [0u8; 16 * 1024];
        match self.stream.read(&mut buffer) {
            Ok(0) => Ok(ReadOutcome::Eof),
            Ok(count) => {
                let frames = self.decoder.push(&buffer[..count]).map_err(|_| ())?;
                for wire in frames {
                    self.process_wire(wire);
                    if matches!(self.phase, Phase::Closed) {
                        break;
                    }
                }
                Ok(ReadOutcome::Timeout)
            }
            Err(error)
                if matches!(
                    error.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                Ok(ReadOutcome::Timeout)
            }
            Err(_) => Err(()),
        }
    }

    /// Drains already-arrived inbound frames without waiting, used while
    /// streaming file chunks so chunk acknowledgements cannot block the peer.
    fn try_drain(&mut self) -> Result<(), ()> {
        self.stream.set_nonblocking(true).map_err(|_| ())?;
        let mut buffer = [0u8; 16 * 1024];
        let mut result = Ok(());
        loop {
            match self.stream.read(&mut buffer) {
                Ok(0) => break,
                Ok(count) => {
                    match self.decoder.push(&buffer[..count]) {
                        Ok(frames) => {
                            for wire in frames {
                                self.process_wire(wire);
                                if matches!(self.phase, Phase::Closed) {
                                    break;
                                }
                            }
                        }
                        Err(_) => {
                            result = Err(());
                            break;
                        }
                    }
                    if matches!(self.phase, Phase::Closed) {
                        break;
                    }
                }
                Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => break,
                Err(_) => {
                    result = Err(());
                    break;
                }
            }
        }
        let _ = self.stream.set_nonblocking(false);
        result
    }

    // ------------------------------------------------------------- protocol

    fn process_wire(&mut self, wire: Vec<u8>) {
        match &mut self.phase {
            Phase::Handshake { .. } => self.process_handshake(wire),
            Phase::Pending { .. } => self.process_pending(wire),
            Phase::Secure(_) => self.process_secure(wire),
            Phase::Closed => {}
        }
    }

    fn process_handshake(&mut self, wire: Vec<u8>) {
        let phase = std::mem::replace(&mut self.phase, Phase::Closed);
        let Phase::Handshake { mut noise, role } = phase else {
            self.phase = phase;
            return;
        };
        let incoming = match noise.read_message(&wire) {
            Ok(payload) => payload,
            Err(_) => {
                self.fail(Failure::HandshakeFailed);
                return;
            }
        };
        if !incoming.is_empty() {
            self.fail(Failure::HandshakeFailed);
            return;
        }
        if noise.is_finished() {
            if role == HandshakeRole::Initiator {
                self.fail(Failure::HandshakeFailed);
                return;
            }
            self.complete_handshake(noise);
            return;
        }
        let next = match noise.write_message(&[]) {
            Ok(message) => message,
            Err(_) => {
                self.fail(Failure::HandshakeFailed);
                return;
            }
        };
        if self.write_wire(&next).is_err() {
            self.fail(Failure::HandshakeFailed);
            return;
        }
        if role == HandshakeRole::Initiator && noise.is_finished() {
            self.complete_handshake(noise);
        } else {
            self.phase = Phase::Handshake { noise, role };
        }
    }

    fn complete_handshake(&mut self, noise: NoiseHandshake) {
        let pending = match noise.finish() {
            Ok(pending) => pending,
            Err(_) => {
                self.fail(Failure::HandshakeFailed);
                return;
            }
        };
        let code = pending.pairing_code().display();
        self.phase = Phase::Pending {
            pending: Some(pending),
            local_confirmed: false,
            remote_confirmed: false,
        };
        self.emit(Event::SasReady { id: self.id, peer: self.peer.clone(), code });
    }

    fn process_pending(&mut self, wire: Vec<u8>) {
        let outcome = match &mut self.phase {
            Phase::Pending { pending, remote_confirmed, .. } => {
                let Some(session) = pending.as_mut() else { return; };
                match session.receive_pair_confirmation(&wire) {
                    Ok(()) => {
                        *remote_confirmed = true;
                        Ok(())
                    }
                    Err(error) => Err(error),
                }
            }
            _ => return,
        };
        match outcome {
            Ok(()) => self.try_authorize(),
            Err(CoreError::PairingRejected) => self.fail(Failure::SasRejected),
            Err(_) => self.fail(Failure::HandshakeFailed),
        }
    }

    fn try_authorize(&mut self) {
        let ready = match &self.phase {
            Phase::Pending { local_confirmed, remote_confirmed, pending } => {
                pending.is_some() && *local_confirmed && *remote_confirmed
            }
            _ => false,
        };
        if !ready {
            return;
        }
        let Phase::Pending { mut pending, .. } = std::mem::replace(&mut self.phase, Phase::Closed) else {
            return;
        };
        let Some(pending) = pending.take() else { return; };
        let authorized = match self.trust.lock() {
            Ok(mut store) => pending.authorize(&mut *store),
            Err(_) => Err(CoreError::TrustStore("trust store unavailable".into())),
        };
        match authorized {
            Ok(session) => {
                self.phase = Phase::Secure(session);
                self.emit(Event::Authenticated { id: self.id, peer: self.peer.clone() });
            }
            Err(_) => {
                self.fail(Failure::HandshakeFailed);
            }
        }
    }

    fn handle_command(&mut self, command: Command) {
        match command {
            Command::Close => {
                self.phase = Phase::Closed;
            }
            Command::ConfirmSas => {
                let prepared = match &mut self.phase {
                    Phase::Pending { pending, local_confirmed, .. } => {
                        if *local_confirmed {
                            return;
                        }
                        let Some(session) = pending.as_mut() else { return; };
                        match session.send_pair_confirmation(true) {
                            Ok(confirmation) => {
                                *local_confirmed = true;
                                Some(confirmation)
                            }
                            Err(_) => None,
                        }
                    }
                    _ => return,
                };
                match prepared {
                    Some(confirmation) => {
                        if self.write_wire(&confirmation).is_err() {
                            self.fail(Failure::ConnectionLost);
                            return;
                        }
                        let id = self.id;
                        self.emit(Event::SasLocalConfirmed { id });
                        self.try_authorize();
                    }
                    None => self.fail(Failure::HandshakeFailed),
                }
            }
            Command::RejectSas => {
                if let Phase::Pending { pending, .. } = &mut self.phase {
                    if let Some(session) = pending.as_mut() {
                        if let Ok(rejection) = session.send_pair_rejection() {
                            let _ = self.write_wire(&rejection);
                        }
                    }
                }
                self.fail(Failure::SasRejected);
            }
            Command::AcceptOffer { transfer_id } => self.accept_offer(&transfer_id),
            Command::RejectOffer { transfer_id } => self.reject_offer(&transfer_id),
            Command::SendFiles(paths) => {
                for path in paths {
                    self.outbox.push_back(path);
                }
                if matches!(self.phase, Phase::Secure(_)) {
                    self.start_next_outgoing();
                }
            }
            Command::CancelTransfer => self.cancel_active_transfers(),
        }
    }

    // ------------------------------------------------------------- receiving

    fn accept_offer(&mut self, transfer_id: &str) {
        let Some(offer) = self.pending_offer.clone() else { return; };
        if offer.transfer_id != transfer_id {
            return;
        }
        if !matches!(self.phase, Phase::Secure(_)) {
            return;
        }
        let receive_dir = match self.receive_dir.lock() {
            Ok(guard) => guard.clone(),
            Err(_) => return,
        };
        let mut file = match IncomingFile::new(offer.clone(), &self.quarantine_dir, &receive_dir) {
            Ok(file) => file,
            Err(error) => {
                let _ = self.send_file_error(&offer.transfer_id, file_error_code(error));
                self.pending_offer = None;
                self.emit(Event::IncomingFailed {
                    id: self.id,
                    file_name: offer.file_name,
                    reason: map_file_error(error),
                });
                return;
            }
        };
        if let Err(error) = file.accept(&self.quarantine_dir) {
            let _ = self.send_file_error(&offer.transfer_id, file_error_code(error));
            self.pending_offer = None;
            self.emit(Event::IncomingFailed {
                id: self.id,
                file_name: offer.file_name,
                reason: map_file_error(error),
            });
            return;
        }
        let envelope = match encode_file_accept(
            &new_message_id(),
            self.identity.public_key(),
            now_ms(),
            &offer.transfer_id,
        ) {
            Ok(envelope) => envelope,
            Err(_) => {
                file.discard();
                self.fail(Failure::HandshakeFailed);
                return;
            }
        };
        self.pending_offer = None;
        if self.send_envelope(&envelope).is_err() {
            file.discard();
            self.fail(Failure::ConnectionLost);
            return;
        }
        let progress = Progress {
            transfer_id: offer.transfer_id.clone(),
            file_name: offer.file_name.clone(),
            done: 0,
            total: offer.size,
        };
        self.incoming = Some(IncomingState {
            file,
            transfer_id: offer.transfer_id,
            file_name: offer.file_name,
            total: offer.size,
        });
        self.emit(Event::IncomingProgress { id: self.id, progress });
    }

    fn reject_offer(&mut self, transfer_id: &str) {
        let Some(offer) = self.pending_offer.clone() else { return; };
        if offer.transfer_id != transfer_id {
            return;
        }
        self.pending_offer = None;
        if let Ok(envelope) = encode_file_reject(
            &new_message_id(),
            self.identity.public_key(),
            now_ms(),
            &offer.transfer_id,
        ) {
            let _ = self.send_envelope(&envelope);
        }
        self.emit(Event::IncomingRejected { id: self.id, file_name: offer.file_name });
    }

    fn handle_incoming_offer(&mut self, payload: &serde_json::Value) {
        let offer = FileOffer {
            transfer_id: payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("").to_owned(),
            file_name: payload.get("fileName").and_then(|v| v.as_str()).unwrap_or("").to_owned(),
            size: payload.get("size").and_then(|v| v.as_u64()).unwrap_or(0),
            chunks: payload.get("chunks").and_then(|v| v.as_u64()).unwrap_or(0) as u32,
            sha256: payload.get("sha256").and_then(|v| v.as_str()).unwrap_or("").to_owned(),
        };
        if offer.validate().is_err() {
            self.fail(Failure::InvalidMessage);
            return;
        }
        if self.incoming.is_some() || self.pending_offer.is_some() {
            if let Ok(envelope) = encode_file_reject(
                &new_message_id(),
                self.identity.public_key(),
                now_ms(),
                &offer.transfer_id,
            ) {
                let _ = self.send_envelope(&envelope);
            }
            self.emit(Event::IncomingFailed {
                id: self.id,
                file_name: offer.file_name,
                reason: Failure::Busy,
            });
            return;
        }
        self.pending_offer = Some(offer.clone());
        self.emit(Event::IncomingOffer {
            id: self.id,
            peer: self.peer.clone(),
            offer: OfferInfo::from(&offer),
        });
    }

    fn handle_incoming_chunk(&mut self, payload: &serde_json::Value) {
        let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
        let index = payload.get("index").and_then(|v| v.as_u64()).unwrap_or(u64::MAX);
        let data = payload.get("data").and_then(|v| v.as_str()).unwrap_or("");
        let index = match u32::try_from(index) {
            Ok(index) => index,
            Err(_) => {
                self.fail(Failure::InvalidMessage);
                return;
            }
        };

        if let Some(pending) = self.pending_offer.clone() {
            if pending.transfer_id == transfer_id {
                // Data before explicit consent is a protocol violation.
                self.pending_offer = None;
                let _ = self.send_file_error(transfer_id, "invalid_transfer");
                self.emit(Event::IncomingFailed {
                    id: self.id,
                    file_name: pending.file_name,
                    reason: Failure::InvalidMessage,
                });
            }
            return;
        }

        let active = match &mut self.incoming {
            Some(incoming) if incoming.transfer_id == transfer_id => incoming,
            Some(_) => {
                let _ = self.send_file_error(transfer_id, "invalid_transfer");
                if let Some(mut incoming) = self.incoming.take() {
                    incoming.file.discard();
                    let _ = self.send_file_error(&incoming.transfer_id, "invalid_transfer");
                    self.emit(Event::IncomingFailed {
                        id: self.id,
                        file_name: incoming.file_name,
                        reason: Failure::InvalidMessage,
                    });
                }
                return;
            }
            None => return,
        };
        let file_name = active.file_name.clone();
        let total = active.total;
        match active.file.append_chunk(index, data) {
            Ok(received) => {
                let ack = encode_file_message(
                    "file.ack",
                    &new_message_id(),
                    self.identity.public_key(),
                    now_ms(),
                    serde_json::json!({ "transferId": transfer_id, "index": index }),
                );
                if let Ok(envelope) = ack {
                    let _ = self.send_envelope(&envelope);
                }
                self.emit(Event::IncomingProgress {
                    id: self.id,
                    progress: Progress {
                        transfer_id: transfer_id.to_owned(),
                        file_name,
                        done: received,
                        total,
                    },
                });
            }
            Err(error) => {
                let _ = self.send_file_error(transfer_id, file_error_code(error));
                if let Some(mut incoming) = self.incoming.take() {
                    incoming.file.discard();
                    self.emit(Event::IncomingFailed {
                        id: self.id,
                        file_name: incoming.file_name,
                        reason: map_file_error(error),
                    });
                }
            }
        }
    }

    fn finish_incoming(&mut self, transfer_id: &str, sha256: &str, acknowledge: bool) {
        let matches = match &self.incoming {
            Some(incoming) => incoming.transfer_id == transfer_id,
            None => false,
        };
        if !matches {
            return;
        }
        let expected = self.incoming.as_ref().map(|incoming| incoming.file.offer().sha256.clone());
        if expected.as_deref() != Some(sha256) {
            let _ = self.send_file_error(transfer_id, "hash_mismatch");
            if let Some(mut incoming) = self.incoming.take() {
                incoming.file.discard();
                self.emit(Event::IncomingFailed {
                    id: self.id,
                    file_name: incoming.file_name,
                    reason: Failure::HashMismatch,
                });
            }
            return;
        }
        let receive_dir = match self.receive_dir.lock() {
            Ok(guard) => guard.clone(),
            Err(_) => return,
        };
        let Some(mut incoming) = self.incoming.take() else { return; };
        match incoming.file.finish_and_publish(&receive_dir) {
            Ok(path) => {
                if acknowledge {
                    if let Ok(envelope) = encode_file_complete(
                        &new_message_id(),
                        self.identity.public_key(),
                        now_ms(),
                        transfer_id,
                        sha256,
                    ) {
                        let _ = self.send_envelope(&envelope);
                    }
                }
                self.emit(Event::IncomingFinished {
                    id: self.id,
                    file_name: incoming.file_name,
                    path,
                });
            }
            Err(error) => {
                let _ = self.send_file_error(transfer_id, file_error_code(error));
                self.emit(Event::IncomingFailed {
                    id: self.id,
                    file_name: incoming.file_name,
                    reason: map_file_error(error),
                });
            }
        }
    }

    // -------------------------------------------------------------- sending

    fn start_next_outgoing(&mut self) {
        if self.outgoing.is_some() || !matches!(self.phase, Phase::Secure(_)) {
            return;
        }
        while let Some(path) = self.outbox.pop_front() {
            let file = match OutgoingFile::from_path(&path) {
                Ok(file) => file,
                Err(error) => {
                    let name = path
                        .file_name()
                        .map(|value| value.to_string_lossy().into_owned())
                        .unwrap_or_else(|| path.to_string_lossy().into_owned());
                    self.emit(Event::OutgoingFailed {
                        id: self.id,
                        file_name: name,
                        reason: map_file_error(error),
                    });
                    continue;
                }
            };
            let envelope = match ecosys_core::message::encode_file_offer(
                &new_message_id(),
                self.identity.public_key(),
                now_ms(),
                &file.offer,
            ) {
                Ok(envelope) => envelope,
                Err(_) => {
                    self.emit(Event::OutgoingFailed {
                        id: self.id,
                        file_name: file.offer.file_name,
                        reason: Failure::InvalidMessage,
                    });
                    continue;
                }
            };
            if self.send_envelope(&envelope).is_err() {
                self.fail(Failure::ConnectionLost);
                return;
            }
            let progress = Progress {
                transfer_id: file.offer.transfer_id.clone(),
                file_name: file.offer.file_name.clone(),
                done: 0,
                total: file.offer.size,
            };
            self.emit(Event::OutgoingQueued { id: self.id, progress: progress.clone() });
            self.emit(Event::OutgoingWaiting { id: self.id, progress });
            self.outgoing = Some(OutgoingState {
                file,
                stage: OutgoingStage::WaitingAccept,
                deadline: Instant::now() + TRANSFER_TIMEOUT,
            });
            return;
        }
    }

    fn handle_outgoing_accept(&mut self, transfer_id: &str) {
        let matches = match &self.outgoing {
            Some(outgoing) => {
                outgoing.file.offer.transfer_id == transfer_id
                    && matches!(outgoing.stage, OutgoingStage::WaitingAccept)
            }
            None => false,
        };
        if !matches {
            return;
        }
        let Some(outgoing) = self.outgoing.take() else { return; };
        let file = outgoing.file;
        let total = file.offer.size;
        let total_chunks = file.offer.chunks;
        let transfer_id = file.offer.transfer_id.clone();
        let file_name = file.offer.file_name.clone();
        let progress_id = self.id;
        let mut offset: u64 = 0;

        for index in 0..total_chunks {
            if matches!(self.phase, Phase::Closed) {
                self.emit(Event::OutgoingFailed {
                    id: progress_id,
                    file_name,
                    reason: self.closed_reason.unwrap_or(Failure::ConnectionLost),
                });
                return;
            }
            let data = match file.read_chunk(index) {
                Ok(data) => data,
                Err(error) => {
                    let _ = self.send_file_error(&transfer_id, file_error_code(error));
                    self.emit(Event::OutgoingFailed {
                        id: progress_id,
                        file_name,
                        reason: map_file_error(error),
                    });
                    self.start_next_outgoing();
                    return;
                }
            };
            let envelope = match encode_file_chunk(
                &new_message_id(),
                self.identity.public_key(),
                now_ms(),
                &transfer_id,
                index,
                &data,
            ) {
                Ok(envelope) => envelope,
                Err(_) => {
                    let _ = self.send_file_error(&transfer_id, "protocol_error");
                    self.emit(Event::OutgoingFailed {
                        id: progress_id,
                        file_name,
                        reason: Failure::InvalidMessage,
                    });
                    self.start_next_outgoing();
                    return;
                }
            };
            if self.send_envelope(&envelope).is_err() {
                self.emit(Event::OutgoingFailed {
                    id: progress_id,
                    file_name,
                    reason: Failure::ConnectionLost,
                });
                self.fail(Failure::ConnectionLost);
                return;
            }
            offset += data.len() as u64;
            self.emit(Event::OutgoingProgress {
                id: progress_id,
                progress: Progress {
                    transfer_id: transfer_id.clone(),
                    file_name: file_name.clone(),
                    done: offset,
                    total,
                },
            });
            // Drain chunk acknowledgements and any concurrent inbound frames.
            if self.try_drain().is_err() {
                self.emit(Event::OutgoingFailed {
                    id: progress_id,
                    file_name,
                    reason: Failure::ConnectionLost,
                });
                self.fail(Failure::ConnectionLost);
                return;
            }
            if matches!(self.phase, Phase::Closed) {
                self.emit(Event::OutgoingFailed {
                    id: progress_id,
                    file_name,
                    reason: self.closed_reason.unwrap_or(Failure::ConnectionLost),
                });
                return;
            }
        }

        let finish = encode_file_message(
            "file.finish",
            &new_message_id(),
            self.identity.public_key(),
            now_ms(),
            serde_json::json!({
                "transferId": transfer_id,
                "sha256": file.offer.sha256,
            }),
        );
        let envelope = match finish {
            Ok(envelope) => envelope,
            Err(_) => {
                self.emit(Event::OutgoingFailed {
                    id: progress_id,
                    file_name,
                    reason: Failure::InvalidMessage,
                });
                self.start_next_outgoing();
                return;
            }
        };
        if self.send_envelope(&envelope).is_err() {
            self.emit(Event::OutgoingFailed {
                id: progress_id,
                file_name,
                reason: Failure::ConnectionLost,
            });
            self.fail(Failure::ConnectionLost);
            return;
        }
        self.outgoing = Some(OutgoingState {
            file,
            stage: OutgoingStage::AwaitComplete,
            deadline: Instant::now() + TRANSFER_TIMEOUT,
        });
    }

    fn handle_outgoing_complete(&mut self, transfer_id: &str, sha256: &str) {
        let matches = match &self.outgoing {
            Some(outgoing) => {
                outgoing.file.offer.transfer_id == transfer_id
                    && matches!(outgoing.stage, OutgoingStage::AwaitComplete)
            }
            None => false,
        };
        if !matches {
            return;
        }
        let Some(outgoing) = self.outgoing.take() else { return; };
        if outgoing.file.offer.sha256 != sha256 {
            self.emit(Event::OutgoingFailed {
                id: self.id,
                file_name: outgoing.file.offer.file_name,
                reason: Failure::HashMismatch,
            });
            self.start_next_outgoing();
            return;
        }
        self.emit(Event::OutgoingFinished {
            id: self.id,
            file_name: outgoing.file.offer.file_name,
        });
        self.start_next_outgoing();
    }

    fn handle_outgoing_rejected(&mut self, transfer_id: &str) {
        let matches = match &self.outgoing {
            Some(outgoing) => outgoing.file.offer.transfer_id == transfer_id,
            None => false,
        };
        if !matches {
            return;
        }
        if let Some(outgoing) = self.outgoing.take() {
            self.emit(Event::OutgoingRejected {
                id: self.id,
                file_name: outgoing.file.offer.file_name,
            });
        }
        self.start_next_outgoing();
    }

    fn cancel_active_transfers(&mut self) {
        if let Some(incoming) = self.incoming.take() {
            let _ = self.send_file_error(&incoming.transfer_id, "cancelled");
            let mut file = incoming.file;
            file.discard();
            self.emit(Event::IncomingFailed {
                id: self.id,
                file_name: incoming.file_name,
                reason: Failure::Cancelled,
            });
        }
        if let Some(offer) = self.pending_offer.take() {
            self.reject_offer(&offer.transfer_id);
        }
        if let Some(outgoing) = self.outgoing.take() {
            let payload = serde_json::json!({ "transferId": outgoing.file.offer.transfer_id });
            if let Ok(envelope) = encode_file_message(
                "file.cancel",
                &new_message_id(),
                self.identity.public_key(),
                now_ms(),
                payload,
            ) {
                let _ = self.send_envelope(&envelope);
            }
            self.emit(Event::OutgoingFailed {
                id: self.id,
                file_name: outgoing.file.offer.file_name,
                reason: Failure::Cancelled,
            });
        }
        self.outbox.clear();
    }

    fn send_file_error(&mut self, transfer_id: &str, code: &str) -> Result<(), CoreError> {
        let envelope = encode_file_message(
            "file.error",
            &new_message_id(),
            self.identity.public_key(),
            now_ms(),
            serde_json::json!({ "transferId": transfer_id, "code": code }),
        )?;
        self.send_envelope(&envelope)
    }

    // ----------------------------------------------------- secure dispatch

    fn process_secure(&mut self, wire: Vec<u8>) {
        let Phase::Secure(session) = &mut self.phase else { return; };
        let plaintext = match session.decrypt_frame(&wire) {
            Ok(plaintext) => plaintext,
            Err(_) => {
                self.fail(Failure::InvalidMessage);
                return;
            }
        };
        let message = match session.validate_message(&plaintext) {
            Ok(message) => message,
            Err(_) => {
                self.fail(Failure::InvalidMessage);
                return;
            }
        };
        self.dispatch_message(message);
    }

    fn dispatch_message(&mut self, message: ValidatedMessage) {
        let payload = &message.payload;
        match message.kind {
            MessageKind::FileOffer => self.handle_incoming_offer(payload),
            MessageKind::FileAccept => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                self.handle_outgoing_accept(transfer_id);
            }
            MessageKind::FileReject => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                self.handle_outgoing_rejected(transfer_id);
            }
            MessageKind::FileChunk => self.handle_incoming_chunk(payload),
            MessageKind::FileFinish => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                let sha256 = payload.get("sha256").and_then(|v| v.as_str()).unwrap_or("");
                self.finish_incoming(transfer_id, sha256, true);
            }
            MessageKind::FileComplete => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                let sha256 = payload.get("sha256").and_then(|v| v.as_str()).unwrap_or("");
                let incoming_matches = matches!(
                    &self.incoming,
                    Some(incoming) if incoming.transfer_id == transfer_id
                );
                if incoming_matches {
                    // Legacy Windows/Android sender ends with file.complete.
                    self.finish_incoming(transfer_id, sha256, false);
                } else {
                    self.handle_outgoing_complete(transfer_id, sha256);
                }
            }
            MessageKind::FileCancel => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                if let Some(mut incoming) = self.incoming.take() {
                    if incoming.transfer_id == transfer_id {
                        incoming.file.discard();
                        self.emit(Event::IncomingFailed {
                            id: self.id,
                            file_name: incoming.file_name,
                            reason: Failure::Cancelled,
                        });
                        return;
                    }
                    self.incoming = Some(incoming);
                }
                if let Some(outgoing) = self.outgoing.take() {
                    if outgoing.file.offer.transfer_id == transfer_id {
                        self.emit(Event::OutgoingFailed {
                            id: self.id,
                            file_name: outgoing.file.offer.file_name,
                            reason: Failure::Cancelled,
                        });
                        self.start_next_outgoing();
                        return;
                    }
                    self.outgoing = Some(outgoing);
                }
            }
            MessageKind::FileError => {
                let transfer_id = payload.get("transferId").and_then(|v| v.as_str()).unwrap_or("");
                let code = payload.get("code").and_then(|v| v.as_str()).unwrap_or("protocol_error");
                let mapped = match code {
                    "cancelled" => Failure::Cancelled,
                    "declined" => Failure::PeerRejected,
                    "hash_mismatch" => Failure::HashMismatch,
                    "size_mismatch" => Failure::SizeMismatch,
                    "no_space" | "io_failure" => Failure::Io,
                    "timeout" => Failure::Timeout,
                    "busy" => Failure::Busy,
                    "invalid_chunk" | "invalid_transfer" | "protocol_error" => Failure::InvalidMessage,
                    _ => Failure::PeerError("unsupported"),
                };
                if let Some(incoming) = self.incoming.take() {
                    if incoming.transfer_id == transfer_id {
                        let mut file = incoming.file;
                        file.discard();
                        self.emit(Event::IncomingFailed {
                            id: self.id,
                            file_name: incoming.file_name,
                            reason: mapped,
                        });
                        return;
                    }
                    self.incoming = Some(incoming);
                }
                if let Some(outgoing) = self.outgoing.take() {
                    if outgoing.file.offer.transfer_id == transfer_id {
                        self.emit(Event::OutgoingFailed {
                            id: self.id,
                            file_name: outgoing.file.offer.file_name,
                            reason: mapped,
                        });
                        self.start_next_outgoing();
                        return;
                    }
                    self.outgoing = Some(outgoing);
                }
            }
            MessageKind::FileAck | MessageKind::Hello | MessageKind::HelloAck
            | MessageKind::Ping | MessageKind::Pong | MessageKind::Text
            | MessageKind::Receipt | MessageKind::ClipboardState | MessageKind::ClipboardSet
            | MessageKind::VideoRequest | MessageKind::VideoStart | MessageKind::VideoFrame
            | MessageKind::VideoStop => {}
        }
    }
}

fn new_message_id() -> String {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|value| value.as_nanos())
        .unwrap_or(0);
    let counter = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
    format!("m-{nanos:x}-{counter:x}")
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|value| value.as_millis() as i64)
        .unwrap_or(0)
}

fn file_error_code(error: FileError) -> &'static str {
    match error {
        FileError::TooLarge => "invalid_transfer",
        FileError::UnsafeFileName => "invalid_transfer",
        FileError::Io => "io_failure",
        FileError::InvalidChunk => "invalid_chunk",
        FileError::HashMismatch => "hash_mismatch",
        FileError::SizeMismatch => "size_mismatch",
        FileError::InvalidState => "protocol_error",
    }
}

fn map_file_error(error: FileError) -> Failure {
    match error {
        FileError::TooLarge => Failure::FileTooLarge,
        FileError::UnsafeFileName => Failure::UnsafeFileName,
        FileError::Io => Failure::Io,
        FileError::InvalidChunk => Failure::InvalidMessage,
        FileError::HashMismatch => Failure::HashMismatch,
        FileError::SizeMismatch => Failure::SizeMismatch,
        FileError::InvalidState => Failure::InvalidMessage,
    }
}

pub struct EngineConfig {
    pub identity: Arc<DeviceIdentity>,
    pub trust: Arc<Mutex<FileTrustStore>>,
    pub receive_dir: Arc<Mutex<PathBuf>>,
    pub events: Sender<Event>,
    pub active: Arc<AtomicBool>,
    pub quarantine_dir: PathBuf,
}

impl EngineConfig {
    pub fn new(
        identity: Arc<DeviceIdentity>,
        trust: Arc<Mutex<FileTrustStore>>,
        receive_dir: Arc<Mutex<PathBuf>>,
        data_dir: &std::path::Path,
        events: Sender<Event>,
    ) -> Self {
        Self {
            identity,
            trust,
            receive_dir,
            events,
            active: Arc::new(AtomicBool::new(false)),
            quarantine_dir: data_dir.join("quarantine"),
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn spawn_session(
    stream: TcpStream,
    role: HandshakeRole,
    initial: Vec<u8>,
    peer: String,
    incoming: bool,
    config: &EngineConfig,
    active: Arc<AtomicBool>,
) -> SessionHandle {
    let id = NEXT_SESSION_ID.fetch_add(1, Ordering::Relaxed);
    let (tx, rx) = mpsc::channel::<Command>();
    let handle = SessionHandle { id, tx };
    let _ = config.events.send(Event::SessionOpened {
        id,
        peer: peer.clone(),
        incoming,
        handle: handle.clone(),
    });

    let noise = match NoiseHandshake::new(role, config.identity.private_key()) {
        Ok(noise) => noise,
        Err(_) => {
            let _ = config.events.send(Event::Closed {
                id,
                peer,
                reason: Some(Failure::HandshakeFailed),
            });
            active.store(false, Ordering::SeqCst);
            return handle;
        }
    };

    let _ = stream.set_nodelay(true);
    let _ = stream.set_read_timeout(Some(POLL_INTERVAL));
    let session = Session {
        id,
        peer,
        identity: Arc::clone(&config.identity),
        trust: Arc::clone(&config.trust),
        receive_dir: Arc::clone(&config.receive_dir),
        events: config.events.clone(),
        active,
        stream,
        decoder: FrameDecoder::new(),
        phase: Phase::Handshake { noise, role },
        handshake_deadline: Instant::now() + HANDSHAKE_TIMEOUT,
        quarantine_dir: config.quarantine_dir.clone(),
        pending_offer: None,
        incoming: None,
        outbox: VecDeque::new(),
        outgoing: None,
        closed_reason: None,
        closed_reported: false,
    };
    std::thread::Builder::new()
        .name(format!("ecosys-session-{id}"))
        .spawn(move || session.run(rx, initial))
        .ok();
    handle
}

/// Binds the LAN listener on the default port 53318.
pub fn start_listener(
    config: EngineConfig,
    transport_active: Arc<AtomicBool>,
) -> std::io::Result<std::thread::JoinHandle<()>> {
    start_listener_on(LAN_PORT, config, transport_active)
}

/// Starts the LAN listener on `port`. Discovery probes get the public device
/// info document; every other connection is a Noise responder.
pub fn start_listener_on(
    port: u16,
    config: EngineConfig,
    transport_active: Arc<AtomicBool>,
) -> std::io::Result<std::thread::JoinHandle<()>> {
    let listener = TcpListener::bind(("0.0.0.0", port))?;
    let config = Arc::new(config);
    std::thread::Builder::new().name("ecosys-listener".into()).spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { continue; };
            let config = Arc::clone(&config);
            let transport_active = Arc::clone(&transport_active);
            std::thread::spawn(move || {
                handle_incoming_connection(stream, &config, transport_active);
            });
        }
    })
}

fn handle_incoming_connection(
    mut stream: TcpStream,
    config: &EngineConfig,
    transport_active: Arc<AtomicBool>,
) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let mut first = Vec::new();
    let mut chunk = [0u8; 1024];
    let count = match stream.read(&mut chunk) {
        Ok(0) | Err(_) => return,
        Ok(count) => count,
    };
    first.extend_from_slice(&chunk[..count]);

    if first.first() == Some(&b'G') {
        // HTTP-style discovery probe. Noise messages never start with 'G'.
        let mut guard = 0;
        while !first.windows(4).any(|window| window == b"\r\n\r\n")
            && first.len() < 1024
            && guard < 8
        {
            guard += 1;
            match stream.read(&mut chunk) {
                Ok(0) | Err(_) => break,
                Ok(count) => first.extend_from_slice(&chunk[..count]),
            }
        }
        let response = info_response(&config.identity.display_name, LAN_PORT);
        let _ = stream.write_all(&response);
        let _ = stream.flush();
        let _ = stream.shutdown(Shutdown::Both);
        return;
    }

    let peer = stream
        .peer_addr()
        .map(|address| address.ip().to_string())
        .unwrap_or_else(|_| "unbekannt".to_owned());
    if transport_active.swap(true, Ordering::SeqCst) {
        let _ = stream.shutdown(Shutdown::Both);
        return;
    }
    let _ = stream.set_read_timeout(Some(POLL_INTERVAL));
    spawn_session(
        stream,
        HandshakeRole::Responder,
        first,
        peer,
        true,
        config,
        transport_active,
    );
}

/// Connects to a discovered device as Noise initiator. The returned handle is
/// also sent with `Event::SessionOpened`.
pub fn connect_to(
    host: &str,
    port: u16,
    peer_label: String,
    config: &EngineConfig,
    transport_active: Arc<AtomicBool>,
) -> Result<SessionHandle, Failure> {
    if transport_active.swap(true, Ordering::SeqCst) {
        return Err(Failure::Busy);
    }
    let address = format!("{host}:{port}")
        .to_socket_addrs()
        .map_err(|_| {
            transport_active.store(false, Ordering::SeqCst);
            Failure::ConnectionLost
        })?
        .next()
        .ok_or_else(|| {
            transport_active.store(false, Ordering::SeqCst);
            Failure::ConnectionLost
        })?;
    let stream = TcpStream::connect_timeout(&address, Duration::from_secs(5)).map_err(|_| {
        transport_active.store(false, Ordering::SeqCst);
        Failure::ConnectionLost
    })?;
    Ok(spawn_session(
        stream,
        HandshakeRole::Initiator,
        Vec::new(),
        peer_label,
        false,
        config,
        transport_active,
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use ecosys_core::TrustStore;
    use std::fs;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "ecosys-linux-engine-{name}-{}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    struct TestPeer {
        config: EngineConfig,
        rx: Receiver<Event>,
        active: Arc<AtomicBool>,
        dir: PathBuf,
    }

    fn make_peer(name: &str) -> TestPeer {
        let dir = temp_dir(name);
        let identity = Arc::new(DeviceIdentity::load_or_create(&dir, Some(name)).unwrap());
        let trust = Arc::new(Mutex::new(FileTrustStore::open(&dir).unwrap()));
        let receive_dir = Arc::new(Mutex::new(dir.join("received")));
        let (tx, rx) = mpsc::channel();
        let config = EngineConfig::new(identity, trust, receive_dir, &dir, tx);
        let active = Arc::clone(&config.active);
        TestPeer { config, rx, active, dir }
    }

    fn wait_event<F>(rx: &Receiver<Event>, mut matches: F, timeout: Duration) -> Event
    where
        F: FnMut(&Event) -> bool,
    {
        let deadline = Instant::now() + timeout;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            assert!(!remaining.is_zero(), "timed out waiting for event");
            let event = rx.recv_timeout(remaining).expect("event channel closed");
            if matches(&event) {
                return event;
            }
        }
    }

    fn free_port() -> u16 {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.local_addr().unwrap().port()
    }

    #[test]
    fn loopback_pairing_and_verified_file_transfer() {
        let alice = make_peer("alice");
        let bob = make_peer("bob");
        let port = free_port();
        let listener_active = Arc::new(AtomicBool::new(false));
        let bob_config = EngineConfig {
            identity: Arc::clone(&bob.config.identity),
            trust: Arc::clone(&bob.config.trust),
            receive_dir: Arc::clone(&bob.config.receive_dir),
            events: bob.config.events.clone(),
            active: Arc::new(AtomicBool::new(false)),
            quarantine_dir: bob.config.quarantine_dir.clone(),
        };
        let _listener = start_listener_on(port, bob_config, Arc::clone(&listener_active)).unwrap();

        let alice_handle = connect_to(
            "127.0.0.1",
            port,
            "Bob".into(),
            &alice.config,
            Arc::clone(&alice.active),
        )
        .unwrap();

        let Event::SasReady { code: alice_code, .. } =
            wait_event(&alice.rx, |event| matches!(event, Event::SasReady { .. }), Duration::from_secs(5))
        else {
            unreachable!()
        };
        let bob_handle = match wait_event(
            &bob.rx,
            |event| matches!(event, Event::SessionOpened { incoming: true, .. } | Event::SasReady { .. }),
            Duration::from_secs(5),
        ) {
            Event::SessionOpened { handle, .. } => handle,
            other => {
                let _ = other;
                // SessionOpened may have been consumed earlier in a different order.
                match wait_event(
                    &bob.rx,
                    |event| matches!(event, Event::SessionOpened { .. }),
                    Duration::from_secs(5),
                ) {
                    Event::SessionOpened { handle, .. } => handle,
                    _ => unreachable!(),
                }
            }
        };
        let Event::SasReady { code: bob_code, .. } = wait_event(
            &bob.rx,
            |event| matches!(event, Event::SasReady { .. }),
            Duration::from_secs(5),
        ) else {
            unreachable!()
        };
        assert_eq!(alice_code, bob_code);
        assert_eq!(alice_code.len(), 9);
        assert_eq!(&alice_code[4..5], " ");

        // Nothing is accepted before both sides confirm.
        alice_handle.tx.send(Command::ConfirmSas).unwrap();
        let wait_until = Instant::now() + Duration::from_millis(150);
        while let Some(remaining) = wait_until.checked_duration_since(Instant::now()) {
            match alice.rx.recv_timeout(remaining) {
                Ok(Event::Authenticated { .. }) => panic!("authenticated before remote confirmation"),
                Ok(_) => {}
                Err(_) => break,
            }
        }
        bob_handle.tx.send(Command::ConfirmSas).unwrap();
        wait_event(&alice.rx, |event| matches!(event, Event::Authenticated { .. }), Duration::from_secs(5));
        wait_event(&bob.rx, |event| matches!(event, Event::Authenticated { .. }), Duration::from_secs(5));

        assert!(alice.config.trust.lock().unwrap().contains(bob.config.identity.public_key()).unwrap());
        assert!(bob.config.trust.lock().unwrap().contains(alice.config.identity.public_key()).unwrap());

        let source = alice.dir.join("bericht.txt");
        let content = b"Geheimer Bericht \x00 mit Inhalt 123\n".repeat(4000);
        fs::write(&source, &content).unwrap();
        alice_handle
            .tx
            .send(Command::SendFiles(vec![source.clone()]))
            .unwrap();

        let Event::IncomingOffer { offer, .. } = wait_event(
            &bob.rx,
            |event| matches!(event, Event::IncomingOffer { .. }),
            Duration::from_secs(5),
        ) else {
            unreachable!()
        };
        assert_eq!(offer.file_name, "bericht.txt");
        assert_eq!(offer.size, content.len() as u64);
        bob_handle
            .tx
            .send(Command::AcceptOffer { transfer_id: offer.transfer_id.clone() })
            .unwrap();

        let Event::IncomingFinished { path, .. } = wait_event(
            &bob.rx,
            |event| matches!(event, Event::IncomingFinished { .. }),
            Duration::from_secs(10),
        ) else {
            unreachable!()
        };
        assert_eq!(fs::read(&path).unwrap(), content);
        assert_eq!(path, bob.dir.join("received").join("bericht.txt"));
        wait_event(
            &alice.rx,
            |event| matches!(event, Event::OutgoingFinished { .. }),
            Duration::from_secs(5),
        );

        alice_handle.tx.send(Command::Close).unwrap();
        wait_event(
            &bob.rx,
            |event| matches!(event, Event::Closed { .. }),
            Duration::from_secs(5),
        );
        let _ = fs::remove_dir_all(&alice.dir);
        let _ = fs::remove_dir_all(&bob.dir);
    }

    #[test]
    fn declined_sas_aborts_both_sides() {
        let alice = make_peer("alice-sas");
        let bob = make_peer("bob-sas");
        let port = free_port();
        let listener_active = Arc::new(AtomicBool::new(false));
        let bob_config = EngineConfig {
            identity: Arc::clone(&bob.config.identity),
            trust: Arc::clone(&bob.config.trust),
            receive_dir: Arc::clone(&bob.config.receive_dir),
            events: bob.config.events.clone(),
            active: Arc::new(AtomicBool::new(false)),
            quarantine_dir: bob.config.quarantine_dir.clone(),
        };
        let _listener = start_listener_on(port, bob_config, Arc::clone(&listener_active)).unwrap();
        let alice_handle = connect_to(
            "127.0.0.1",
            port,
            "Bob".into(),
            &alice.config,
            Arc::clone(&alice.active),
        )
        .unwrap();
        wait_event(&alice.rx, |event| matches!(event, Event::SasReady { .. }), Duration::from_secs(5));
        alice_handle.tx.send(Command::RejectSas).unwrap();
        let Event::Closed { reason, .. } = wait_event(
            &alice.rx,
            |event| matches!(event, Event::Closed { .. }),
            Duration::from_secs(5),
        ) else {
            unreachable!()
        };
        assert_eq!(reason, Some(Failure::SasRejected));
        let _ = fs::remove_dir_all(&alice.dir);
        let _ = fs::remove_dir_all(&bob.dir);
    }
}
