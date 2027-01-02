use std::fs;
use std::io::Write;
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use ecosys_cli::error::ExitCode as CliExitCode;
use ecosys_cli::identity::CliIdentity;
use ecosys_cli::i18n::Lang;
use ecosys_cli::net::{self, FramedStream};
use ecosys_cli::protocol::{self, CliSession};
use ecosys_cli::transfer::{self, ReceiveCallbacks, ReceiveSummary, SendCallbacks};

static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let counter = TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "ecosys-cli-test-{label}-{}-{counter}",
        std::process::id()
    ));
    fs::create_dir_all(&dir).unwrap();
    dir
}

fn identities() -> (CliIdentity, CliIdentity) {
    let sender = ecosys_core::generate_static_keypair().unwrap();
    let receiver = ecosys_core::generate_static_keypair().unwrap();
    (
        CliIdentity::from_keys(*sender.public_key(), *sender.private_key()),
        CliIdentity::from_keys(*receiver.public_key(), *receiver.private_key()),
    )
}

fn connect_pair() -> (FramedStream, FramedStream) {
    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let address = listener.local_addr().unwrap();
    let client_thread = std::thread::spawn(move || {
        let stream = TcpStream::connect(address).unwrap();
        FramedStream::new(stream).unwrap()
    });
    let (server_stream, _) = listener.accept().unwrap();
    let server = FramedStream::new(server_stream).unwrap();
    let client = client_thread.join().unwrap();
    // Server is the responder, client is the initiator.
    (server, client)
}

#[test]
fn handshake_pairing_and_encrypted_messaging_round_trip() {
    let lang = Lang::En;
    let (sender_identity, receiver_identity) = identities();
    let (server, client) = connect_pair();

    let receiver_thread = std::thread::spawn(move || {
        let mut stream = server;
        let pending = protocol::responder_handshake(&mut stream, &receiver_identity, lang).unwrap();
        let sas = pending.pairing_code().display();
        let confirmed = protocol::complete_pairing(
            &mut stream,
            pending,
            |code| {
                assert_eq!(code, sas);
                true
            },
            lang,
        )
        .unwrap();
        let mut session = CliSession::new(stream, confirmed, *receiver_identity.public_key());
        session.set_timeout(Some(std::time::Duration::from_secs(10)));
        let hello = session.receive_message(lang).unwrap().unwrap();
        assert_eq!(hello.payload["deviceName"], "Sender CLI");
        session.send_hello("Receiver CLI", "linux", lang).unwrap();
        (sas, session)
    });

    let mut stream = client;
    let pending = protocol::initiator_handshake(&mut stream, &sender_identity, lang).unwrap();
    let sender_sas = pending.pairing_code().display();
    let confirmed = protocol::complete_pairing(
        &mut stream,
        pending,
        |code| {
            assert_eq!(code, sender_sas);
            true
        },
        lang,
    )
    .unwrap();
    let mut sender = CliSession::new(stream, confirmed, *sender_identity.public_key());
    sender.set_timeout(Some(std::time::Duration::from_secs(10)));
    sender.send_hello("Sender CLI", "linux", lang).unwrap();
    let hello = sender.receive_message(lang).unwrap().unwrap();
    assert_eq!(hello.payload["deviceName"], "Receiver CLI");

    let (receiver_sas, _receiver_session) = receiver_thread.join().unwrap();
    assert_eq!(sender_sas, receiver_sas);
    assert_eq!(sender_sas.len(), 9);
}

#[test]
fn sends_multiple_files_including_empty_and_multichunk_files() {
    let lang = Lang::De;
    let (sender_identity, receiver_identity) = identities();
    let source_dir = temp_dir("source");
    let target_dir = temp_dir("target");

    let small = source_dir.join("klein.txt");
    fs::write(&small, b"hallo ecosys").unwrap();
    let empty = source_dir.join("leer.bin");
    fs::write(&empty, b"").unwrap();
    let large = source_dir.join("gross.bin");
    let large_data: Vec<u8> = (0..70_000u32).map(|value| (value % 251) as u8).collect();
    fs::write(&large, &large_data).unwrap();

    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let address = listener.local_addr().unwrap();

    let receive_target = target_dir.clone();
    let receiver_thread = std::thread::spawn(move || -> (String, ReceiveSummary, Vec<String>) {
        let (stream, _) = listener.accept().unwrap();
        let mut framed = FramedStream::new(stream).unwrap();
        let pending = protocol::responder_handshake(&mut framed, &receiver_identity, lang).unwrap();
        let sas = pending.pairing_code().display();
        let confirmed = protocol::complete_pairing(&mut framed, pending, |_| true, lang).unwrap();
        let mut session = CliSession::new(framed, confirmed, *receiver_identity.public_key());
        session.set_timeout(Some(std::time::Duration::from_secs(15)));
        let _ = session.send_hello("Empfänger", "macos", lang);
        let mut offers: Vec<String> = Vec::new();
        let mut seen_bytes = 0u64;
        let mut on_offer = |offer: &ecosys_core::file_transfer::FileOffer| {
            offers.push(offer.file_name.clone());
            true
        };
        let mut on_progress = |_name: &str, done: u64, total: u64| {
            assert!(done <= total);
            seen_bytes = seen_bytes.max(done);
        };
        let mut on_done = |_name: &str, _path: &Path| {};
        let mut on_error = |name: &str, reason: &str| panic!("unexpected error for {name}: {reason}");
        let mut callbacks = ReceiveCallbacks {
            on_offer: &mut on_offer,
            on_progress: &mut on_progress,
            on_file_done: &mut on_done,
            on_file_error: &mut on_error,
        };
        let summary = transfer::receive_files(&mut session, &receive_target, lang, &mut callbacks).unwrap();
        assert!(seen_bytes > 0);
        drop(session);
        (sas, summary, offers)
    });

    let stream = TcpStream::connect(address).unwrap();
    let mut framed = FramedStream::new(stream).unwrap();
    let pending = protocol::initiator_handshake(&mut framed, &sender_identity, lang).unwrap();
    let sender_sas = pending.pairing_code().display();
    let confirmed = protocol::complete_pairing(&mut framed, pending, |_| true, lang).unwrap();
    let mut session = CliSession::new(framed, confirmed, *sender_identity.public_key());
    session.set_timeout(Some(std::time::Duration::from_secs(15)));
    let _ = session.send_hello("Sender", "linux", lang);

    let mut started: Vec<String> = Vec::new();
    let mut completed: Vec<String> = Vec::new();
    let files = vec![small.clone(), empty.clone(), large.clone()];
    {
        let mut on_start = |offer: &ecosys_core::file_transfer::FileOffer| {
            started.push(offer.file_name.clone());
        };
        let mut on_progress = |_name: &str, done: u64, total: u64| assert!(done <= total);
        let mut on_done = |name: &str| completed.push(name.to_string());
        let mut callbacks = SendCallbacks {
            on_file_start: &mut on_start,
            on_progress: &mut on_progress,
            on_file_done: &mut on_done,
        };
        transfer::send_files(&mut session, &files, lang, &mut callbacks).unwrap();
    }
    drop(session);

    let (receiver_sas, summary, offers) = receiver_thread.join().unwrap();
    assert_eq!(sender_sas, receiver_sas);
    assert_eq!(summary.files, 3);
    assert_eq!(started, vec!["klein.txt", "leer.bin", "gross.bin"]);
    assert_eq!(completed, started);
    assert_eq!(offers.len(), 3);
    assert_eq!(fs::read(target_dir.join("klein.txt")).unwrap(), b"hallo ecosys");
    assert_eq!(fs::read(target_dir.join("leer.bin")).unwrap(), b"");
    assert_eq!(fs::read(target_dir.join("gross.bin")).unwrap(), large_data);
    // Quarantine files must be gone after promotion.
    let leftovers: Vec<_> = fs::read_dir(&target_dir)
        .unwrap()
        .filter_map(|entry| entry.ok())
        .filter(|entry| entry.file_name().to_string_lossy().starts_with(".ecosys-quarantine"))
        .collect();
    assert!(leftovers.is_empty());
    let _ = fs::remove_dir_all(source_dir);
    let _ = fs::remove_dir_all(target_dir);
}

#[test]
fn declined_offer_fails_the_sender_cleanly() {
    let lang = Lang::En;
    let (sender_identity, receiver_identity) = identities();
    let source_dir = temp_dir("decline-source");
    let target_dir = temp_dir("decline-target");
    let file = source_dir.join("secret.txt");
    fs::write(&file, b"do not accept").unwrap();

    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let address = listener.local_addr().unwrap();
    let receive_target = target_dir.clone();
    let receiver_thread = std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let mut framed = FramedStream::new(stream).unwrap();
        let pending = protocol::responder_handshake(&mut framed, &receiver_identity, lang).unwrap();
        let confirmed = protocol::complete_pairing(&mut framed, pending, |_| true, lang).unwrap();
        let mut session = CliSession::new(framed, confirmed, *receiver_identity.public_key());
        session.set_timeout(Some(std::time::Duration::from_secs(10)));
        let mut declined = 0usize;
        let mut on_offer = |_offer: &ecosys_core::file_transfer::FileOffer| {
            declined += 1;
            false
        };
        let mut on_progress = |_name: &str, _done: u64, _total: u64| {};
        let mut on_done = |_name: &str, _path: &Path| {};
        let mut on_error = |_name: &str, _reason: &str| {};
        let mut callbacks = ReceiveCallbacks {
            on_offer: &mut on_offer,
            on_progress: &mut on_progress,
            on_file_done: &mut on_done,
            on_file_error: &mut on_error,
        };
        let result = transfer::receive_files(&mut session, &receive_target, lang, &mut callbacks);
        // Sender disconnects after the decline; receive_files returns cleanly.
        let _ = result;
        declined
    });

    let stream = TcpStream::connect(address).unwrap();
    let mut framed = FramedStream::new(stream).unwrap();
    let pending = protocol::initiator_handshake(&mut framed, &sender_identity, lang).unwrap();
    let confirmed = protocol::complete_pairing(&mut framed, pending, |_| true, lang).unwrap();
    let mut session = CliSession::new(framed, confirmed, *sender_identity.public_key());
    session.set_timeout(Some(std::time::Duration::from_secs(10)));
    let mut on_start = |_offer: &ecosys_core::file_transfer::FileOffer| {};
    let mut on_progress = |_name: &str, _done: u64, _total: u64| {};
    let mut on_done = |_name: &str| {};
    let mut callbacks = SendCallbacks {
        on_file_start: &mut on_start,
        on_progress: &mut on_progress,
        on_file_done: &mut on_done,
    };
    let error = transfer::send_files(&mut session, &[file.clone()], lang, &mut callbacks).unwrap_err();
    assert_eq!(error.code, CliExitCode::Transfer);
    drop(session);
    assert_eq!(receiver_thread.join().unwrap(), 1);
    assert!(!target_dir.join("secret.txt").exists());
    let _ = fs::remove_dir_all(source_dir);
    let _ = fs::remove_dir_all(target_dir);
}

#[test]
fn local_sas_rejection_aborts_pairing_on_both_sides() {
    let lang = Lang::En;
    let (sender_identity, receiver_identity) = identities();
    let (server, client) = connect_pair();
    let receiver_thread = std::thread::spawn(move || {
        let mut stream = server;
        let pending = protocol::responder_handshake(&mut stream, &receiver_identity, lang).unwrap();
        protocol::complete_pairing(&mut stream, pending, |_| false, lang).err().unwrap()
    });
    let mut stream = client;
    let pending = protocol::initiator_handshake(&mut stream, &sender_identity, lang).unwrap();
    let error = protocol::complete_pairing(&mut stream, pending, |_| true, lang).err().unwrap();
    assert_eq!(error.code, CliExitCode::Security);
    let receiver_error = receiver_thread.join().unwrap();
    assert_eq!(receiver_error.code, CliExitCode::Security);
}

#[test]
fn discovery_response_parser_accepts_document_and_rejects_others() {
    let body = r#"{"service":"ecosys-lan","version":1,"name":"Momo Mac","platform":"macos","port":53318}"#;
    let response = format!(
        "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
        body.len(),
        body
    );
    let device = net::parse_probe_response(response.as_bytes(), "192.168.1.20").unwrap();
    assert_eq!(device.name, "Momo Mac");
    assert_eq!(device.platform, "macos");
    assert_eq!(device.port, 53318);
    assert!(net::parse_probe_response(b"HTTP/1.0 404 Not Found\r\n\r\n", "10.0.0.2").is_none());
    assert!(net::parse_probe_response(b"HTTP/1.0 200 OK\r\n\r\n{\"service\":\"other\"}", "10.0.0.3").is_none());
}

#[test]
fn base64_decoder_is_strict() {
    assert_eq!(ecosys_cli::base64::decode("aGVsbG8=").unwrap(), b"hello");
    assert_eq!(ecosys_cli::base64::decode("AA==").unwrap(), vec![0]);
    assert!(ecosys_cli::base64::decode("aGVsbG8").is_err());
    assert!(ecosys_cli::base64::decode("aGVs bG8=").is_err());
    assert!(ecosys_cli::base64::decode("====").is_err());
    assert!(ecosys_cli::base64::decode("ab=c").is_err());
}

#[test]
fn destination_names_cannot_escape_and_collisions_are_renamed() {
    let dir = temp_dir("names");
    // Traversal and unsafe names are rejected even if they bypassed the offer.
    assert!(transfer::unique_destination(&dir, "../evil.txt", Lang::En).is_err());
    assert!(transfer::unique_destination(&dir, "sub/evil.txt", Lang::En).is_err());
    assert!(transfer::unique_destination(&dir, ".hidden", Lang::En).is_err());
    assert!(transfer::unique_destination(&dir, "a:b.txt", Lang::En).is_err());

    let path = transfer::unique_destination(&dir, "bericht.pdf", Lang::En).unwrap();
    assert_eq!(path, dir.join("bericht.pdf"));
    let mut file = std::fs::File::create(&path).unwrap();
    file.write_all(b"one").unwrap();
    drop(file);
    let second = transfer::unique_destination(&dir, "bericht.pdf", Lang::En).unwrap();
    assert_eq!(second, dir.join("bericht (1).pdf"));
    fs::write(&second, b"two").unwrap();
    let third = transfer::unique_destination(&dir, "bericht.pdf", Lang::En).unwrap();
    assert_eq!(third, dir.join("bericht (2).pdf"));
    // Result always stays inside the target directory.
    assert_eq!(second.parent(), Some(dir.as_path()));
    let _ = fs::remove_dir_all(dir);
}
