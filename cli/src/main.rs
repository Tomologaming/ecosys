use std::cell::RefCell;
use std::env;
use std::io::{self, Read, Write};
use std::net::{IpAddr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::ExitCode as ProcessExit;
use std::time::Duration;

use ecosys_cli::error::{CliError, ExitCode};
use ecosys_cli::i18n::Lang;
use ecosys_cli::identity::CliIdentity;
use ecosys_cli::net::{self, Device, FramedStream, LAN_PORT};
use ecosys_cli::protocol::{self, CliSession};
use ecosys_cli::transfer::{self, FileOffer};

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn main() -> ProcessExit {
    let arguments: Vec<String> = env::args().skip(1).collect();
    let (lang, rest) = match extract_lang(arguments) {
        Ok(value) => value,
        Err(message) => {
            eprintln!("ecosys: {message}");
            return ProcessExit::from(ExitCode::Usage as u8);
        }
    };

    let result = run(lang, rest);
    match result {
        Ok(code) => ProcessExit::from(code as u8),
        Err(error) => {
            eprintln!("ecosys: {}", error.message);
            ProcessExit::from(error.code as u8)
        }
    }
}

fn extract_lang(mut arguments: Vec<String>) -> Result<(Lang, Vec<String>), String> {
    let mut explicit: Option<String> = None;
    let mut rest = Vec::with_capacity(arguments.len());
    let mut index = 0;
    while index < arguments.len() {
        let argument = &arguments[index];
        if argument == "--lang" {
            if index + 1 >= arguments.len() {
                return Err("--lang needs a value (de or en).".to_string());
            }
            explicit = Some(arguments[index + 1].clone());
            index += 2;
            continue;
        }
        if let Some(value) = argument.strip_prefix("--lang=") {
            explicit = Some(value.to_string());
            index += 1;
            continue;
        }
        rest.push(arguments.remove(index));
    }
    let lang = Lang::resolve(explicit.as_deref())?;
    Ok((lang, rest))
}

fn run(lang: Lang, arguments: Vec<String>) -> Result<ExitCode, CliError> {
    let Some(command) = arguments.first().cloned() else {
        print_help(lang);
        return Ok(ExitCode::Usage);
    };
    if matches!(command.as_str(), "--help" | "-h" | "help") {
        print_help(lang);
        return Ok(ExitCode::Ok);
    }
    if matches!(command.as_str(), "--version" | "-V" | "version") {
        println!("ecosys {VERSION}");
        return Ok(ExitCode::Ok);
    }
    let rest: Vec<String> = arguments.into_iter().skip(1).collect();
    match command.as_str() {
        "receive" => run_receive(lang, rest),
        "send" => run_send(lang, rest),
        other => Err(CliError::usage(format!(
            "{} '{other}'\n{}",
            lang.t("Unbekannter Befehl:", "Unknown command:"),
            lang.t("Nutze 'ecosys --help'.", "Use 'ecosys --help'.")
        ))),
    }
}

struct ReceiveOptions {
    dir: Option<PathBuf>,
    yes: bool,
    once: bool,
    port: u16,
    name: String,
}

struct SendOptions {
    files: Vec<PathBuf>,
    host: Option<String>,
    pick: Option<usize>,
    yes: bool,
    port: u16,
    name: String,
}

fn run_receive(lang: Lang, arguments: Vec<String>) -> Result<ExitCode, CliError> {
    let options = parse_receive(lang, arguments)?;
    let target_dir = options.dir.clone().unwrap_or_else(default_download_dir);
    let identity = CliIdentity::load_or_create(lang)?;
    let listener = net::bind_listener(options.port).map_err(|error| {
        CliError::error(format!(
            "{} {}: {error}",
            lang.t("Kein Empfang auf Port", "Cannot listen on port"),
            options.port
        ))
    })?;
    println!(
        "{} {}",
        lang.t("Ecosys-CLI Empfang bereit. Port:", "Ecosys CLI receiver ready. Port:"),
        options.port
    );
    println!(
        "{} {}",
        lang.t("Zielordner:", "Target folder:"),
        target_dir.display()
    );
    println!(
        "{}",
        lang.t(
            "Warte auf ein Ecosys-Gerät im lokalen Netz … (Strg+C beendet)",
            "Waiting for an Ecosys device on the local network … (Ctrl+C quits)"
        )
    );
    let platform = platform_name();

    loop {
        let (stream, address) = listener.accept().map_err(|error| {
            CliError::error(format!(
                "{}: {error}",
                lang.t("Annehmen fehlgeschlagen", "Accept failed")
            ))
        })?;
        let mut probe = [0u8; 1];
        let _ = stream.set_read_timeout(Some(Duration::from_millis(1500)));
        match stream.peek(&mut probe) {
            Ok(0) => continue,
            Ok(_) if probe[0] == b'G' => {
                let _ = respond_to_discovery(stream, &options.name, platform, options.port);
                continue;
            }
            Ok(_) => {}
            Err(_) => continue,
        }
        let display_name = net::lookup_name(address.ip(), options.port)
            .map(|device| device.name)
            .unwrap_or_else(|| {
                format!(
                    "{} ({})",
                    lang.t("LAN-Gerät", "LAN device"),
                    address.ip()
                )
            });
        match handle_inbound(
            stream,
            address,
            &display_name,
            &identity,
            &options,
            &target_dir,
            lang,
        ) {
            Ok(()) => {
                if options.once {
                    return Ok(ExitCode::Ok);
                }
            }
            Err(error) => {
                if options.once {
                    return Err(error);
                }
                eprintln!("ecosys: {}", error.message);
                println!(
                    "{}",
                    lang.t(
                        "Warte weiter auf ein Ecosys-Gerät …",
                        "Still waiting for an Ecosys device …"
                    )
                );
            }
        }
    }
}

fn respond_to_discovery(
    mut stream: TcpStream,
    name: &str,
    platform: &str,
    port: u16,
) -> io::Result<()> {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(2)));
    let mut request = Vec::with_capacity(256);
    let mut byte = [0u8; 1];
    while request.len() < 1024 {
        match stream.read(&mut byte) {
            Ok(0) => break,
            Ok(_) => {
                request.push(byte[0]);
                if request.ends_with(b"\r\n\r\n") {
                    break;
                }
            }
            Err(_) => break,
        }
    }
    let body = serde_json::json!({
        "service": "ecosys-lan",
        "version": 1,
        "name": net::sanitize_name(name),
        "platform": platform,
        "port": port,
    })
    .to_string();
    let header = format!(
        "HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    stream.write_all(header.as_bytes())?;
    stream.write_all(body.as_bytes())?;
    stream.flush()
}

fn handle_inbound(
    stream: TcpStream,
    address: SocketAddr,
    display_name: &str,
    identity: &CliIdentity,
    options: &ReceiveOptions,
    target_dir: &Path,
    lang: Lang,
) -> Result<(), CliError> {
    println!(
        "{} {} ({})",
        lang.t("Verbindung von", "Connection from"),
        display_name,
        address.ip()
    );
    println!(
        "{}",
        lang.t("Starte Noise-XX-Handshake …", "Starting Noise XX handshake …")
    );
    let mut framed = FramedStream::new(stream).map_err(|error| protocol::io_error(error, lang))?;
    let pending = protocol::responder_handshake(&mut framed, identity, lang)?;

    let confirmed = protocol::complete_pairing(
        &mut framed,
        pending,
        |sas| confirm_sas(lang, display_name, sas, options.yes),
        lang,
    )?;
    let mut session = CliSession::new(framed, confirmed, *identity.public_key());
    session.set_timeout(Some(Duration::from_secs(120)));
    println!(
        "{} {} {}",
        lang.t("Sicher verbunden mit", "Securely connected to"),
        display_name,
        lang.t("(Noise XX, SAS bestätigt)", "(Noise XX, SAS confirmed)")
    );
    let _ = session.send_hello(&options.name, platform_name(), lang);

    let progress = RefCell::new(ProgressPrinter::new(lang));
    let mut on_offer = |offer: &FileOffer| -> bool {
        println!(
            "{} {}: {} ({}, {} {})",
            lang.t("Dateiangebot von", "File offer from"),
            display_name,
            offer.file_name,
            human_bytes(offer.size, lang),
            offer.chunks,
            lang.t("Chunks", "chunks")
        );
        if options.yes {
            println!(
                "{}",
                lang.t("Automatisch angenommen (--yes).", "Accepted automatically (--yes).")
            );
            true
        } else {
            ask_yes_no(
                lang.t("Datei annehmen? [j/N] ", "Accept file? [y/N] "),
            )
        }
    };
    let mut on_progress = |name: &str, done: u64, total: u64| {
        progress.borrow_mut().update(name, done, total);
    };
    let mut on_file_done = |name: &str, path: &Path| {
        progress.borrow_mut().finish_line();
        println!(
            "{} {} → {} {}",
            lang.t("Gespeichert:", "Saved:"),
            name,
            path.display(),
            lang.t("(SHA-256 geprüft)", "(SHA-256 verified)")
        );
    };
    let mut on_file_error = |name: &str, reason: &str| {
        progress.borrow_mut().finish_line();
        eprintln!(
            "ecosys: {} {}: {}",
            lang.t("Datei", "File"),
            name,
            reason
        );
    };
    let mut callbacks = transfer::ReceiveCallbacks {
        on_offer: &mut on_offer,
        on_progress: &mut on_progress,
        on_file_done: &mut on_file_done,
        on_file_error: &mut on_file_error,
    };
    let summary = transfer::receive_files(&mut session, target_dir, lang, &mut callbacks)?;
    progress.borrow_mut().finish_line();
    println!(
        "{} {} {}, {} {} {}",
        lang.t("Fertig:", "Done:"),
        summary.files,
        lang.t("Datei(en)", "file(s)"),
        human_bytes(summary.bytes, lang),
        lang.t("in", "in"),
        target_dir.display()
    );
    if summary.files == 0 && summary.rejected_offers > 0 {
        println!(
            "{}",
            lang.t(
                "Alle Dateiangebote wurden abgelehnt.",
                "All file offers were declined."
            )
        );
    }
    Ok(())
}

fn run_send(lang: Lang, arguments: Vec<String>) -> Result<ExitCode, CliError> {
    let options = parse_send(lang, arguments)?;
    if options.files.is_empty() {
        return Err(CliError::usage(lang.t(
            "Mindestens eine Datei angeben: ecosys send <datei…>",
            "Give at least one file: ecosys send <file…>",
        ).to_string()));
    }
    for file in &options.files {
        if !file.exists() {
            return Err(CliError::transfer(format!(
                "{} {}",
                lang.t("Datei nicht gefunden:", "File not found:"),
                file.display()
            )));
        }
    }
    let identity = CliIdentity::load_or_create(lang)?;

    let mut devices: Vec<Device> = Vec::new();
    if let Some(host) = &options.host {
        devices.push(Device {
            name: host.clone(),
            platform: "direct".to_string(),
            host: host.clone(),
            port: options.port,
        });
    } else {
        println!(
            "{}",
            lang.t(
                "Suche Ecosys-Geräte im lokalen Netz …",
                "Searching for Ecosys devices on the local network …"
            )
        );
        devices = net::discover(options.port, None, options.port);
        if devices.is_empty() {
            return Err(CliError::no_device(lang.t(
                "Keine Ecosys-Geräte gefunden. Prüfe, ob der Empfänger im selben Netz läuft und Port 53318 offen ist.",
                "No Ecosys devices found. Check that the receiver runs in the same network and port 53318 is open.",
            ).to_string()));
        }
    }

    let selection = if let Some(pick) = options.pick {
        if pick == 0 || pick > devices.len() {
            return Err(CliError::usage(format!(
                "{}: {} (1..{})",
                lang.t("Ungültige Geräteauswahl", "Invalid device selection"),
                pick,
                devices.len()
            )));
        }
        pick - 1
    } else if options.host.is_some() {
        0
    } else {
        println!("{}", lang.t("Gefundene Geräte:", "Found devices:"));
        for (index, device) in devices.iter().enumerate() {
            println!(
                "  [{}] {} ({}, {})",
                index + 1,
                device.name,
                device.platform,
                device.address()
            );
        }
        let mut chosen: Option<usize> = None;
        for _ in 0..3 {
            print!(
                "{}",
                lang.t(
                    format!("Gerät auswählen [1-{}]: ", devices.len()).as_str(),
                    format!("Choose device [1-{}]: ", devices.len()).as_str()
                )
            );
            let _ = io::stdout().flush();
            let mut line = String::new();
            if io::stdin().read_line(&mut line).unwrap_or(0) == 0 {
                break;
            }
            if let Ok(value) = line.trim().parse::<usize>() {
                if value >= 1 && value <= devices.len() {
                    chosen = Some(value - 1);
                    break;
                }
            }
            eprintln!(
                "{}",
                lang.t(
                    "Bitte eine gültige Nummer eingeben.",
                    "Enter a valid number."
                )
            );
        }
        match chosen {
            Some(index) => index,
            None => {
                return Err(CliError::usage(lang.t(
                    "Keine Geräteauswahl erhalten.",
                    "No device selection received.",
                ).to_string()));
            }
        }
    };
    let device = devices[selection].clone();
    println!(
        "{} {} ({})",
        lang.t("Verbinde mit", "Connecting to"),
        device.name,
        device.address()
    );
    let address = resolve_address(&device.host, device.port, lang)?;
    let stream = TcpStream::connect_timeout(&address, Duration::from_secs(8)).map_err(|error| {
        CliError::transfer(format!(
            "{} {}: {error}",
            lang.t("Verbindung fehlgeschlagen:", "Connection failed:"),
            address
        ))
    })?;
    let mut framed = FramedStream::new(stream).map_err(|error| protocol::io_error(error, lang))?;
    let pending = protocol::initiator_handshake(&mut framed, &identity, lang)?;
    let confirmed = protocol::complete_pairing(
        &mut framed,
        pending,
        |sas| confirm_sas(lang, &device.name, sas, options.yes),
        lang,
    )?;
    let mut session = CliSession::new(framed, confirmed, *identity.public_key());
    session.set_timeout(Some(Duration::from_secs(120)));
    println!(
        "{} {} {}",
        lang.t("Sicher verbunden mit", "Securely connected to"),
        device.name,
        lang.t("(Noise XX, SAS bestätigt)", "(Noise XX, SAS confirmed)")
    );
    let _ = session.send_hello(&options.name, platform_name(), lang);

    let progress = RefCell::new(ProgressPrinter::new(lang));
    let mut on_file_start = |offer: &FileOffer| {
        progress.borrow_mut().finish_line();
        println!(
            "{} {} ({}, {} {})",
            lang.t("Sende", "Sending"),
            offer.file_name,
            human_bytes(offer.size, lang),
            offer.chunks,
            lang.t("Chunks", "chunks")
        );
    };
    let mut on_file_progress = |name: &str, done: u64, total: u64| {
        progress.borrow_mut().update(name, done, total);
    };
    let mut on_file_done = |name: &str| {
        progress.borrow_mut().finish_line();
        println!(
            "{} {} {}",
            lang.t("Gesendet und bestätigt:", "Sent and confirmed:"),
            name,
            lang.t("(SHA-256 geprüft)", "(SHA-256 verified)")
        );
    };
    let mut callbacks = transfer::SendCallbacks {
        on_file_start: &mut on_file_start,
        on_progress: &mut on_file_progress,
        on_file_done: &mut on_file_done,
    };
    transfer::send_files(&mut session, &options.files, lang, &mut callbacks)?;
    progress.borrow_mut().finish_line();
    println!(
        "{} {} {}",
        lang.t("Fertig:", "Done:"),
        options.files.len(),
        lang.t("Datei(en) gesendet.", "file(s) sent.")
    );
    Ok(ExitCode::Ok)
}

fn resolve_address(host: &str, port: u16, lang: Lang) -> Result<SocketAddr, CliError> {
    if let Ok(ip) = host.parse::<IpAddr>() {
        return Ok(SocketAddr::new(ip, port));
    }
    use std::net::ToSocketAddrs;
    (host, port)
        .to_socket_addrs()
        .ok()
        .and_then(|mut iterator| iterator.next())
        .ok_or_else(|| {
            CliError::usage(format!(
                "{} '{}'",
                lang.t("Host kann nicht aufgelöst werden:", "Cannot resolve host:"),
                host
            ))
        })
}

fn confirm_sas(lang: Lang, peer_name: &str, sas: &str, auto_yes: bool) -> bool {
    println!();
    println!(
        "  {}: {}",
        lang.t("Gerät", "Device"),
        peer_name
    );
    println!(
        "  {}:  {}",
        lang.t("SAS-Code", "SAS code"),
        sas
    );
    println!(
        "  {}",
        lang.t(
            "Vergleiche den Code auf beiden Geräten.",
            "Compare the code on both devices."
        )
    );
    if auto_yes {
        println!(
            "  {}",
            lang.t(
                "Automatisch bestätigt (--yes).",
                "Confirmed automatically (--yes)."
            )
        );
        return true;
    }
    ask_yes_no(lang.t(
        "Code auf beiden Geräten gleich? [j/N] ",
        "Code matches on both devices? [y/N] ",
    ))
}

fn ask_yes_no(prompt: &str) -> bool {
    print!("{prompt}");
    let _ = io::stdout().flush();
    let mut line = String::new();
    if io::stdin().read_line(&mut line).unwrap_or(0) == 0 {
        return false;
    }
    matches!(
        line.trim().to_ascii_lowercase().as_str(),
        "y" | "yes" | "j" | "ja"
    )
}

fn parse_receive(lang: Lang, arguments: Vec<String>) -> Result<ReceiveOptions, CliError> {
    let mut options = ReceiveOptions {
        dir: None,
        yes: false,
        once: false,
        port: LAN_PORT,
        name: default_name(),
    };
    let mut index = 0;
    while index < arguments.len() {
        match arguments[index].as_str() {
            "--dir" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--dir needs a folder".to_string()))?;
                options.dir = Some(PathBuf::from(value));
            }
            "--yes" | "-y" => options.yes = true,
            "--once" => options.once = true,
            "--port" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--port needs a value".to_string()))?;
                options.port = value
                    .parse::<u16>()
                    .map_err(|_| CliError::usage(format!("Invalid port: {value}")))?;
            }
            "--name" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--name needs a value".to_string()))?;
                options.name = net::sanitize_name(value);
            }
            "--help" | "-h" => {
                print_receive_help(lang);
                std::process::exit(ExitCode::Ok as i32);
            }
            other => {
                return Err(CliError::usage(format!(
                    "{} '{other}'",
                    lang.t("Unerwartetes Argument:", "Unexpected argument:")
                )));
            }
        }
        index += 1;
    }
    Ok(options)
}

fn parse_send(lang: Lang, arguments: Vec<String>) -> Result<SendOptions, CliError> {
    let mut options = SendOptions {
        files: Vec::new(),
        host: None,
        pick: None,
        yes: false,
        port: LAN_PORT,
        name: default_name(),
    };
    let mut positional_only = false;
    let mut index = 0;
    while index < arguments.len() {
        let argument = arguments[index].as_str();
        if positional_only {
            options.files.push(PathBuf::from(argument));
            index += 1;
            continue;
        }
        match argument {
            "--" => positional_only = true,
            "--host" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--host needs a value".to_string()))?;
                options.host = Some(value.clone());
            }
            "--pick" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--pick needs a value".to_string()))?;
                options.pick = Some(value.parse::<usize>().map_err(|_| {
                    CliError::usage(format!("Invalid device number: {value}"))
                })?);
            }
            "--yes" | "-y" => options.yes = true,
            "--port" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--port needs a value".to_string()))?;
                options.port = value
                    .parse::<u16>()
                    .map_err(|_| CliError::usage(format!("Invalid port: {value}")))?;
            }
            "--name" => {
                index += 1;
                let value = arguments.get(index).ok_or_else(|| CliError::usage("--name needs a value".to_string()))?;
                options.name = net::sanitize_name(value);
            }
            "--help" | "-h" => {
                print_send_help(lang);
                std::process::exit(ExitCode::Ok as i32);
            }
            other if other.starts_with("--") => {
                return Err(CliError::usage(format!(
                    "{} '{other}'",
                    lang.t("Unbekannte Option:", "Unknown option:")
                )));
            }
            other => options.files.push(PathBuf::from(other)),
        }
        index += 1;
    }
    Ok(options)
}

fn default_download_dir() -> PathBuf {
    if let Some(home) = env::var_os("HOME") {
        let home = PathBuf::from(home);
        let downloads = home.join("Downloads");
        if downloads.is_dir() {
            return downloads;
        }
        return home;
    }
    env::current_dir().unwrap_or_else(|_| PathBuf::from("."))
}

fn default_name() -> String {
    let raw = env::var("ECOSYS_NAME")
        .ok()
        .filter(|value| !value.trim().is_empty())
        .or_else(|| {
            env::var("HOSTNAME")
                .ok()
                .filter(|value| !value.trim().is_empty())
        })
        .or_else(|| {
            std::fs::read_to_string("/etc/hostname")
                .ok()
                .map(|value| value.trim().to_string())
                .filter(|value| !value.is_empty())
        })
        .unwrap_or_else(|| "Ecosys-CLI".to_string());
    net::sanitize_name(&raw)
}

fn platform_name() -> &'static str {
    if cfg!(target_os = "macos") {
        "macos"
    } else {
        "linux"
    }
}

fn human_bytes(bytes: u64, lang: Lang) -> String {
    if bytes < 1024 {
        return format!("{bytes} B");
    }
    let kib = bytes as f64 / 1024.0;
    if kib < 1024.0 {
        return format!("{kib:.1} KiB");
    }
    let mib = kib / 1024.0;
    if lang.is_de() {
        format!("{:.1} MiB", mib).replace('.', ",")
    } else {
        format!("{mib:.1} MiB")
    }
}

struct ProgressPrinter {
    lang: Lang,
    tty: bool,
    last_bucket: u64,
    line_open: bool,
    last_name: String,
}

impl ProgressPrinter {
    fn new(lang: Lang) -> Self {
        Self {
            lang,
            tty: unsafe { libc::isatty(libc::STDOUT_FILENO) == 1 },
            last_bucket: u64::MAX,
            line_open: false,
            last_name: String::new(),
        }
    }

    fn update(&mut self, name: &str, done: u64, total: u64) {
        if name != self.last_name {
            self.finish_line();
            self.last_name = name.to_string();
            self.last_bucket = u64::MAX;
        }
        let percent = if total == 0 {
            100
        } else {
            ((done.min(total) * 100) / total) as u64
        };
        let bucket = percent / 10;
        let complete = done >= total;
        if self.tty {
            let bar_len = 20usize;
            let filled = ((percent as usize * bar_len) / 100).min(bar_len);
            let bar = format!("{}{}", "#".repeat(filled), "-".repeat(bar_len - filled));
            print!(
                "\r  {}: [{}] {:3}% ({} / {})",
                name,
                bar,
                percent,
                human_bytes(done, self.lang),
                human_bytes(total, self.lang)
            );
            let _ = io::stdout().flush();
            self.line_open = true;
            if complete {
                self.finish_line();
            }
        } else if bucket != self.last_bucket {
            println!(
                "{}: {} {}% ({} / {})",
                name,
                self.lang.t("Fortschritt", "Progress"),
                percent,
                human_bytes(done, self.lang),
                human_bytes(total, self.lang)
            );
            self.last_bucket = bucket;
        }
    }

    fn finish_line(&mut self) {
        if self.line_open {
            println!();
            self.line_open = false;
        }
    }
}

fn print_help(lang: Lang) {
    if lang.is_de() {
        println!(
            "ecosys {VERSION} – Ecosys-Dateien per Kommandozeile senden und empfangen\n\
\n\
AUFRUF:\n\
  ecosys receive [Optionen]        Auf ein Gerät warten und Dateien empfangen\n\
  ecosys send [Optionen] <datei…>  Ecosys-Geräte suchen und Dateien senden\n\
\n\
GLOBAL:\n\
  --lang de|en        Sprache (Standard: Systemsprache)\n\
  --port <port>       LAN-Port (Standard: {LAN_PORT})\n\
  --name <name>       Anzeigename in der Gerätesuche\n\
  --yes, -y           Alle Bestätigungen automatisch akzeptieren (SAS wird weiter angezeigt)\n\
  --help, -h          Hilfe anzeigen\n\
  --version           Version anzeigen\n\
\n\
EMPFANGEN:\n\
  --dir <ordner>      Zielordner (Standard: ~/Downloads)\n\
  --once              Nach der ersten Sitzung beenden\n\
\n\
SENDEN:\n\
  --host <ip>         Direkt verbinden, ohne Suche\n\
  --pick <nr>         Gerät aus der Liste auswählen (für Skripte)\n\
\n\
SICHERHEIT:\n\
  Jede Verbindung nutzt Noise XX, zeigt einen SAS-Code und verlangt die\n\
  Bestätigung auf beiden Geräten. Dateien werden nur nach SHA-256-Prüfung\n\
  in den Zielordner geschrieben. Exit-Codes: 0 ok, 1 Fehler, 2 Aufruf,\n\
  3 kein Gerät, 4 Sicherheit/Paarung, 5 Übertragung."
        );
    } else {
        println!(
            "ecosys {VERSION} – send and receive Ecosys files from the command line\n\
\n\
USAGE:\n\
  ecosys receive [options]        Wait for a device and receive files\n\
  ecosys send [options] <file…>   Find Ecosys devices and send files\n\
\n\
GLOBAL:\n\
  --lang de|en        Language (default: system language)\n\
  --port <port>       LAN port (default: {LAN_PORT})\n\
  --name <name>       Display name for device discovery\n\
  --yes, -y           Accept all confirmations automatically (SAS is still shown)\n\
  --help, -h          Show help\n\
  --version           Show version\n\
\n\
RECEIVE:\n\
  --dir <folder>      Target folder (default: ~/Downloads)\n\
  --once              Exit after the first session\n\
\n\
SEND:\n\
  --host <ip>         Connect directly without discovery\n\
  --pick <n>          Choose a device from the list (for scripts)\n\
\n\
SECURITY:\n\
  Every connection uses Noise XX, shows an SAS code and requires confirmation\n\
  on both devices. Files are written to the target folder only after SHA-256\n\
  verification. Exit codes: 0 ok, 1 error, 2 usage, 3 no device, 4 security or\n\
  pairing, 5 transfer."
        );
    }
}

fn print_receive_help(lang: Lang) {
    if lang.is_de() {
        println!("ecosys receive [--dir <ordner>] [--once] [--yes] [--port <port>] [--name <name>] [--lang de|en]");
    } else {
        println!("ecosys receive [--dir <folder>] [--once] [--yes] [--port <port>] [--name <name>] [--lang de|en]");
    }
}

fn print_send_help(lang: Lang) {
    if lang.is_de() {
        println!("ecosys send [--host <ip>] [--pick <nr>] [--yes] [--port <port>] [--name <name>] [--lang de|en] <datei…>");
    } else {
        println!("ecosys send [--host <ip>] [--pick <n>] [--yes] [--port <port>] [--name <name>] [--lang de|en] <file…>");
    }
}
