//! Small German/English translation table for the Linux app.
//!
//! Language is chosen with `--lang de|en`, otherwise from LC_ALL/LC_MESSAGES/LANG.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lang {
    De,
    En,
}

impl Lang {
    pub fn detect(override_lang: Option<Lang>) -> Lang {
        if let Some(lang) = override_lang {
            return lang;
        }
        for key in ["LC_ALL", "LC_MESSAGES", "LANG"] {
            if let Ok(value) = std::env::var(key) {
                let lower = value.to_lowercase();
                if lower.starts_with("de") {
                    return Lang::De;
                }
                if lower.starts_with("en") {
                    return Lang::En;
                }
            }
        }
        Lang::En
    }

    pub fn parse(value: &str) -> Option<Lang> {
        match value.to_lowercase().as_str() {
            "de" | "de-de" | "german" | "deutsch" => Some(Lang::De),
            "en" | "en-us" | "en-gb" | "english" => Some(Lang::En),
            _ => None,
        }
    }
}

pub fn t(lang: Lang, key: &'static str) -> &'static str {
    match lang {
        Lang::De => match key {
            "app_title" => "Ecosys",
            "nav_devices" => "Geräte",
            "nav_files" => "Dateien",
            "section_connection" => "Verbindung",
            "status_disconnected" => "Nicht verbunden",
            "status_scanning" => "Suche Geräte im lokalen Netz …",
            "status_connecting" => "Verbinde …",
            "status_sas_waiting" => "SAS-Code auf beiden Geräten vergleichen",
            "status_waiting_confirm" => "SAS-Code auf beiden Geräten vergleichen",
            "status_connected" => "Sicher verbunden mit {peer}",
            "status_busy" => "Es ist bereits eine Verbindung aktiv.",
            "scan" => "Geräte suchen",
            "scanning" => "Suche läuft …",
            "no_devices" => "Keine Ecosys-Geräte gefunden. Beide Geräte müssen im selben WLAN-Netz sein.",
            "devices_hint" => "Wähle ein Gerät, um eine sichere Verbindung aufzubauen.",
            "connect" => "Verbinden",
            "disconnect" => "Trennen",
            "files_heading" => "Dateien senden",
            "files_subtitle" => "Ziehe Dateien ins Fenster oder wähle sie aus.",
            "choose_files" => "Dateien auswählen …",
            "drop_hint" => "Dateien hier ablegen",
            "send_to_device" => "Senden",
            "outbox_empty" => "Noch keine Dateien ausgewählt.",
            "incoming_heading" => "Empfang",
            "receive_folder" => "Zielordner",
            "choose_folder" => "Ordner wählen …",
            "file_queued" => "Bereit",
            "file_waiting_accept" => "Warte auf Annahme durch das andere Gerät …",
            "file_sending" => "Wird gesendet …",
            "file_sent" => "Gesendet und vom Empfänger bestätigt.",
            "file_rejected" => "Vom anderen Gerät abgelehnt.",
            "file_cancelled" => "Abgebrochen.",
            "file_failed" => "Fehlgeschlagen: {reason}",
            "file_receiving" => "Wird empfangen und geprüft …",
            "file_received" => "Empfangen und per SHA-256 geprüft: {path}",
            "file_offer_pending" => "Dateiangebot – warte auf deine Entscheidung.",
            "offer_heading" => "Dateiangebot",
            "offer_body" => "{peer} möchte „{name}“ ({size}) senden. Erst nach deiner Zustimmung werden Daten übertragen.",
            "accept" => "Annehmen",
            "reject" => "Ablehnen",
            "sas_heading" => "Sicherheitscode vergleichen",
            "sas_body" => "Prüfe, ob der Code auf beiden Geräten gleich ist.\n\nMöchtest du die Verbindung mit {peer} herstellen?",
            "sas_confirm" => "Code stimmt überein",
            "sas_reject" => "Ablehnen",
            "sas_verified" => "Code bestätigt – warte auf die Bestätigung des anderen Geräts …",
            "listener_failed" => "LAN-Empfang nicht verfügbar: {reason}",
            "about" => "Über Ecosys",
            "about_comments" => "Sicherer Dateiaustausch im lokalen Netz mit Noise XX, SAS-Bestätigung und SHA-256-Prüfung.",
            "about_website" => "ecosys.devs.surf",
            "cancel_transfer" => "Abbrechen",
            "connection_lost" => "Verbindung getrennt.",
            "receive_folder_updated" => "Zielordner geändert: {path}",
            "files_added" => "{count} Datei(en) hinzugefügt.",
            "no_files_selected" => "Keine sendbaren Dateien ausgewählt.",
            "not_connected" => "Verbinde zuerst ein Gerät.",
            "peer_error" => "Das andere Gerät meldet: {reason}",
            "reason_connection_lost" => "Verbindung verloren",
            "reason_handshake_failed" => "Sicherer Verbindungsaufbau fehlgeschlagen",
            "reason_sas_rejected" => "SAS-Code nicht bestätigt",
            "reason_peer_rejected" => "Vom anderen Gerät abgelehnt",
            "reason_invalid_message" => "Ungültige oder manipulierte Nachricht",
            "reason_hash_mismatch" => "SHA-256-Prüfung fehlgeschlagen – Datei wurde verworfen",
            "reason_size_mismatch" => "Dateigröße stimmt nicht überein – Datei wurde verworfen",
            "reason_file_too_large" => "Datei ist größer als 100 MB",
            "reason_unsafe_file_name" => "Dateiname ist nicht erlaubt",
            "reason_io" => "Datei- oder Netzwerkfehler",
            "reason_cancelled" => "Abgebrochen",
            "reason_timeout" => "Zeitüberschreitung",
            "reason_unavailable" => "Sicherer Kanal nicht verfügbar",
            "reason_busy" => "Anderer Transfer läuft bereits",
            "reason_declined" => "Abgelehnt",
            "reason_protocol" => "Protokollfehler",
            "filter_files" => "Alle Dateien",
            "select_folder" => "Zielordner wählen",
            _ => key,
        },
        Lang::En => match key {
            "app_title" => "Ecosys",
            "nav_devices" => "Devices",
            "nav_files" => "Files",
            "section_connection" => "Connection",
            "status_disconnected" => "Not connected",
            "status_scanning" => "Searching for devices on the local network …",
            "status_connecting" => "Connecting …",
            "status_sas_waiting" => "Compare the SAS code on both devices",
            "status_waiting_confirm" => "Compare the SAS code on both devices",
            "status_connected" => "Securely connected to {peer}",
            "status_busy" => "A connection is already active.",
            "scan" => "Search devices",
            "scanning" => "Searching …",
            "no_devices" => "No Ecosys devices found. Both devices must be on the same Wi-Fi network.",
            "devices_hint" => "Pick a device to start a secure connection.",
            "connect" => "Connect",
            "disconnect" => "Disconnect",
            "files_heading" => "Send files",
            "files_subtitle" => "Drop files into the window or choose them.",
            "choose_files" => "Choose files …",
            "drop_hint" => "Drop files here",
            "send_to_device" => "Send",
            "outbox_empty" => "No files selected yet.",
            "incoming_heading" => "Receive",
            "receive_folder" => "Destination folder",
            "choose_folder" => "Choose folder …",
            "file_queued" => "Ready",
            "file_waiting_accept" => "Waiting for the other device to accept …",
            "file_sending" => "Sending …",
            "file_sent" => "Sent and confirmed by the receiver.",
            "file_rejected" => "Declined by the other device.",
            "file_cancelled" => "Cancelled.",
            "file_failed" => "Failed: {reason}",
            "file_receiving" => "Receiving and verifying …",
            "file_received" => "Received and verified via SHA-256: {path}",
            "file_offer_pending" => "File offer – waiting for your decision.",
            "offer_heading" => "File offer",
            "offer_body" => "{peer} wants to send “{name}” ({size}). No data is transferred until you accept.",
            "accept" => "Accept",
            "reject" => "Decline",
            "sas_heading" => "Compare security code",
            "sas_body" => "Check that the code is the same on both devices.\n\nConnect to {peer}?",
            "sas_confirm" => "Codes match",
            "sas_reject" => "Decline",
            "sas_verified" => "Code confirmed – waiting for the other device …",
            "listener_failed" => "LAN receiving is unavailable: {reason}",
            "about" => "About Ecosys",
            "about_comments" => "Secure local file transfer with Noise XX, SAS confirmation and SHA-256 verification.",
            "about_website" => "ecosys.devs.surf",
            "cancel_transfer" => "Cancel",
            "connection_lost" => "Connection closed.",
            "receive_folder_updated" => "Destination folder changed: {path}",
            "files_added" => "{count} file(s) added.",
            "no_files_selected" => "No sendable files selected.",
            "not_connected" => "Connect to a device first.",
            "peer_error" => "The other device reported: {reason}",
            "reason_connection_lost" => "Connection lost",
            "reason_handshake_failed" => "Secure connection setup failed",
            "reason_sas_rejected" => "SAS code not confirmed",
            "reason_peer_rejected" => "Declined by the other device",
            "reason_invalid_message" => "Invalid or tampered message",
            "reason_hash_mismatch" => "SHA-256 check failed – file discarded",
            "reason_size_mismatch" => "File size mismatch – file discarded",
            "reason_file_too_large" => "File is larger than 100 MB",
            "reason_unsafe_file_name" => "File name is not allowed",
            "reason_io" => "File or network error",
            "reason_cancelled" => "Cancelled",
            "reason_timeout" => "Timed out",
            "reason_unavailable" => "Secure channel unavailable",
            "reason_busy" => "Another transfer is active",
            "reason_declined" => "Declined",
            "reason_protocol" => "Protocol error",
            "filter_files" => "All files",
            "select_folder" => "Choose destination folder",
            _ => key,
        },
    }
}

/// Replaces `{name}`-style placeholders in order of `values`.
pub fn format(lang: Lang, key: &'static str, values: &[&str]) -> String {
    let mut template = t(lang, key).to_owned();
    // Named placeholders used by the table, in a stable replacement order.
    let names = ["peer", "name", "size", "path", "reason", "count"];
    let mut remaining = values.iter();
    for name in names {
        let placeholder = format!("{{{name}}}");
        while template.contains(&placeholder) {
            if let Some(value) = remaining.next() {
                template = template.replacen(&placeholder, value, 1);
            } else {
                break;
            }
        }
    }
    template
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn both_languages_have_text_for_core_keys() {
        for lang in [Lang::De, Lang::En] {
            assert_eq!(t(lang, "nav_devices"), if lang == Lang::De { "Geräte" } else { "Devices" });
            assert_ne!(t(lang, "sas_heading"), "sas_heading");
        }
    }

    #[test]
    fn format_replaces_named_placeholders() {
        let text = format(Lang::En, "status_connected", &["192.168.1.5"]);
        assert_eq!(text, "Securely connected to 192.168.1.5");
    }

    #[test]
    fn language_override_wins() {
        assert_eq!(Lang::detect(Some(Lang::De)), Lang::De);
        assert_eq!(Lang::parse("de"), Some(Lang::De));
        assert_eq!(Lang::parse("EN"), Some(Lang::En));
    }
}
