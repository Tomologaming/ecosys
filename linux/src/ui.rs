//! GTK4/libadwaita user interface for the Ecosys Linux app.

use std::cell::RefCell;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::Receiver;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use gtk4 as gtk;
use gtk::glib;
use gtk::prelude::*;
use gtk::{gio, gdk};
use libadwaita as adw;
use adw::prelude::*;

use crate::discovery::{self, DiscoveredDevice, LAN_PORT, PROBE_TIMEOUT};
use crate::engine::{self, Command, EngineConfig, Event, Failure, OfferInfo, SessionHandle};
use crate::i18n::{format, t, Lang};
use crate::identity::{
    data_directory, default_receive_directory, DeviceIdentity, FileTrustStore,
};

const APP_ID: &str = "de.devs.ecosys.Ecosys";

struct OutboxRow {
    path: PathBuf,
    file_name: String,
    row: gtk::ListBoxRow,
    status: gtk::Label,
    progress: gtk::ProgressBar,
}

struct IncomingRow {
    row: gtk::ListBoxRow,
    status: gtk::Label,
    progress: gtk::ProgressBar,
}

struct UiState {
    lang: Lang,
    window: adw::ApplicationWindow,
    toast_overlay: adw::ToastOverlay,
    status_label: gtk::Label,
    devices_list: gtk::ListBox,
    devices_hint: gtk::Label,
    scan_button: gtk::Button,
    disconnect_button: gtk::Button,
    outbox_list: gtk::ListBox,
    outbox_empty: gtk::Label,
    send_button: gtk::Button,
    receive_folder_label: adw::ActionRow,
    incoming_list: gtk::ListBox,
    receive_dir: Arc<Mutex<PathBuf>>,
    events_rx: Receiver<Event>,
    scan_rx: Option<Receiver<Vec<DiscoveredDevice>>>,
    handle: Option<SessionHandle>,
    session_id: Option<u64>,
    connected: bool,
    authenticated: bool,
    scanning: bool,
    queue: Vec<PathBuf>,
    outbox_rows: Vec<OutboxRow>,
    incoming_row: Option<IncomingRow>,
    sas_dialog: Option<adw::MessageDialog>,
    offer_dialog: Option<adw::MessageDialog>,
    transport_active: Arc<AtomicBool>,
    engine_config: EngineConfig,
}

impl UiState {
    fn toast(&self, text: &str) {
        let toast = adw::Toast::new(text);
        toast.set_timeout(4);
        self.toast_overlay.add_toast(toast);
    }

    fn send_command(&self, command: Command) -> bool {
        match &self.handle {
            Some(handle) => handle.tx.send(command).is_ok(),
            None => false,
        }
    }

    fn set_status(&self, text: &str) {
        self.status_label.set_label(text);
    }

    fn refresh_controls(&self) {
        self.send_button
            .set_sensitive(self.authenticated && !self.queue.is_empty());
        self.disconnect_button
            .set_sensitive(self.handle.is_some());
        self.scan_button.set_sensitive(!self.scanning && !self.connected);
    }

    fn find_outbox_row(&self, file_name: &str) -> Option<usize> {
        self.outbox_rows
            .iter()
            .rposition(|row| row.file_name == file_name)
    }

    fn remove_incoming_row(&mut self) {
        if let Some(incoming) = self.incoming_row.take() {
            self.incoming_list.remove(&incoming.row);
        }
    }

    fn ensure_incoming_row(&mut self, file_name: &str) -> &IncomingRow {
        if self.incoming_row.is_none() {
            let row = gtk::ListBoxRow::new();
            row.set_activatable(false);
            row.set_selectable(false);
            let content = gtk::Box::builder()
                .orientation(gtk::Orientation::Vertical)
                .spacing(6)
                .margin_top(10)
                .margin_bottom(10)
                .margin_start(12)
                .margin_end(12)
                .build();
            let title = gtk::Label::builder().label(file_name).xalign(0.0).wrap(true).build();
            title.add_css_class("heading");
            let progress = gtk::ProgressBar::builder().fraction(0.0).build();
            let status = gtk::Label::builder().label("").xalign(0.0).wrap(true).build();
            status.add_css_class("dim-label");
            content.append(&title);
            content.append(&progress);
            content.append(&status);
            row.set_child(Some(&content));
            self.incoming_list.append(&row);
            self.incoming_row = Some(IncomingRow { row, status, progress });
        }
        self.incoming_row.as_ref().expect("row was just created")
    }

    fn close_dialogs(&mut self) {
        if let Some(dialog) = self.sas_dialog.take() {
            dialog.close();
        }
        if let Some(dialog) = self.offer_dialog.take() {
            dialog.close();
        }
    }

    fn reset_session(&mut self, reason: Option<Failure>) {
        if let Some(handle) = self.handle.take() {
            let _ = handle.tx.send(Command::Close);
        }
        self.session_id = None;
        self.connected = false;
        self.authenticated = false;
        self.close_dialogs();
        self.remove_incoming_row();
        for row in self.outbox_rows.drain(..) {
            self.outbox_list.remove(&row.row);
        }
        self.queue.clear();
        self.outbox_empty.set_visible(true);
        self.set_status(t(self.lang, "status_disconnected"));
        if let Some(reason) = reason {
            let text = failure_text(self.lang, reason);
            self.toast(&text);
        } else {
            self.toast(t(self.lang, "connection_lost"));
        }
        self.refresh_controls();
    }
}

fn failure_text(lang: Lang, failure: Failure) -> String {
    let key = match failure {
        Failure::ConnectionLost => "reason_connection_lost",
        Failure::HandshakeFailed => "reason_handshake_failed",
        Failure::SasRejected => "reason_sas_rejected",
        Failure::PeerRejected => "reason_peer_rejected",
        Failure::PeerError(_) => "reason_protocol",
        Failure::InvalidMessage => "reason_invalid_message",
        Failure::HashMismatch => "reason_hash_mismatch",
        Failure::SizeMismatch => "reason_size_mismatch",
        Failure::FileTooLarge => "reason_file_too_large",
        Failure::UnsafeFileName => "reason_unsafe_file_name",
        Failure::Io => "reason_io",
        Failure::Cancelled => "reason_cancelled",
        Failure::Timeout => "reason_timeout",
        Failure::Unavailable => "reason_unavailable",
        Failure::Busy => "reason_busy",
        Failure::Declined => "reason_declined",
    };
    t(lang, key).to_owned()
}

fn format_size(bytes: u64) -> String {
    if bytes < 1024 {
        return format!("{bytes} B");
    }
    let mut value = bytes as f64;
    let mut unit = 0;
    let units = ["KB", "MB", "GB"];
    while value >= 1024.0 && unit < units.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    format!("{:.1} {}", value, units[unit])
}

fn percent(done: u64, total: u64) -> u32 {
    if total == 0 {
        return 100;
    }
    ((done.min(total) as f64 / total as f64) * 100.0).round() as u32
}

pub fn run(lang_override: Option<Lang>) {
    let lang = Lang::detect(lang_override);

    if let Err(error) = adw::init() {
        eprintln!("GTK could not be initialized: {error}");
        std::process::exit(1);
    }

    let data_dir = data_directory();
    let identity = match DeviceIdentity::load_or_create(&data_dir, None) {
        Ok(identity) => Arc::new(identity),
        Err(error) => {
            eprintln!("Ecosys identity error: {error}");
            std::process::exit(1);
        }
    };
    let trust = match FileTrustStore::open(&data_dir) {
        Ok(store) => Arc::new(Mutex::new(store)),
        Err(error) => {
            eprintln!("Ecosys trust store error: {error}");
            std::process::exit(1);
        }
    };
    let receive_dir = Arc::new(Mutex::new(default_receive_directory()));
    let (events_tx, events_rx) = std::sync::mpsc::channel();
    let engine_config = EngineConfig::new(
        Arc::clone(&identity),
        trust,
        Arc::clone(&receive_dir),
        &data_dir,
        events_tx,
    );
    let transport_active = Arc::clone(&engine_config.active);

    let app = adw::Application::builder()
        .application_id(APP_ID)
        .flags(gio::ApplicationFlags::empty())
        .build();
    app.connect_startup(|_| {
        gtk::Window::set_default_icon_name(APP_ID);
    });

    run_application(
        app,
        lang,
        receive_dir,
        events_rx,
        engine_config,
        transport_active,
    );
}

fn run_application(
    app: adw::Application,
    lang: Lang,
    receive_dir: Arc<Mutex<PathBuf>>,
    events_rx: Receiver<Event>,
    engine_config: EngineConfig,
    transport_active: Arc<AtomicBool>,
) {
    let data_dir = data_directory();
    let events_cell = Rc::new(RefCell::new(Some(events_rx)));

    app.connect_activate(move |app| {
        let Some(events_rx) = events_cell.borrow_mut().take() else {
            return;
        };
        let window = adw::ApplicationWindow::builder()
            .application(app)
            .title(t(lang, "app_title"))
            .default_width(1020)
            .default_height(700)
            .build();

        let toast_overlay = adw::ToastOverlay::new();
        let toolbar_view = adw::ToolbarView::new();
        let header_bar = adw::HeaderBar::new();
        toolbar_view.add_top_bar(&header_bar);

        // ------------------------------------------------------------ sidebar
        let sidebar_box = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(12)
            .margin_top(18)
            .margin_bottom(18)
            .margin_start(18)
            .margin_end(18)
            .build();
        let connection_heading = gtk::Label::builder()
            .label(t(lang, "section_connection"))
            .xalign(0.0)
            .build();
        connection_heading.add_css_class("heading");
        sidebar_box.append(&connection_heading);

        let status_label = gtk::Label::builder()
            .label(t(lang, "status_disconnected"))
            .xalign(0.0)
            .wrap(true)
            .build();
        sidebar_box.append(&status_label);

        let connection_actions = gtk::Box::builder()
            .orientation(gtk::Orientation::Horizontal)
            .spacing(8)
            .build();
        let scan_button = gtk::Button::builder()
            .label(t(lang, "scan"))
            .icon_name("view-refresh-symbolic")
            .hexpand(true)
            .build();
        let disconnect_button = gtk::Button::builder()
            .label(t(lang, "disconnect"))
            .sensitive(false)
            .build();
        connection_actions.append(&scan_button);
        connection_actions.append(&disconnect_button);
        sidebar_box.append(&connection_actions);

        let devices_hint = gtk::Label::builder()
            .label(t(lang, "devices_hint"))
            .xalign(0.0)
            .wrap(true)
            .build();
        devices_hint.add_css_class("dim-label");
        sidebar_box.append(&devices_hint);

        let devices_list = gtk::ListBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .build();
        devices_list.add_css_class("boxed-list");
        sidebar_box.append(&devices_list);

        let config_path = data_dir.join("identity.json");
        let config_path_label = gtk::Label::builder()
            .label(format!(
                "{} · {}",
                engine_config.identity.display_name,
                engine_config.identity.public_key()[..4]
                    .iter()
                    .map(|byte| format!("{byte:02x}"))
                    .collect::<String>()
            ))
            .xalign(0.0)
            .wrap(true)
            .build();
        config_path_label.add_css_class("dim-label");
        let config_tip = config_path.display().to_string();
        config_path_label.set_tooltip_text(Some(config_tip.as_str()));
        sidebar_box.append(&config_path_label);

        let sidebar_scroll = gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vexpand(true)
            .child(&sidebar_box)
            .build();
        let sidebar_page = adw::NavigationPage::builder()
            .title(t(lang, "nav_devices"))
            .child(&sidebar_scroll)
            .build();

        // ------------------------------------------------------------ content
        let content_box = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(14)
            .margin_top(20)
            .margin_bottom(20)
            .margin_start(20)
            .margin_end(20)
            .build();

        let files_title = gtk::Label::builder()
            .label(t(lang, "files_heading"))
            .xalign(0.0)
            .build();
        files_title.add_css_class("title-1");
        let files_subtitle = gtk::Label::builder()
            .label(t(lang, "files_subtitle"))
            .xalign(0.0)
            .wrap(true)
            .build();
        files_subtitle.add_css_class("dim-label");
        content_box.append(&files_title);
        content_box.append(&files_subtitle);

        let drop_area = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(6)
            .height_request(84)
            .valign(gtk::Align::Center)
            .halign(gtk::Align::Fill)
            .build();
        drop_area.add_css_class("card");
        let drop_icon = gtk::Image::builder()
            .icon_name("folder-download-symbolic")
            .pixel_size(32)
            .build();
        let drop_hint = gtk::Label::builder()
            .label(t(lang, "drop_hint"))
            .build();
        drop_area.append(&drop_icon);
        drop_area.append(&drop_hint);
        content_box.append(&drop_area);

        let choose_button = gtk::Button::builder()
            .label(t(lang, "choose_files"))
            .icon_name("document-open-symbolic")
            .halign(gtk::Align::Start)
            .build();
        content_box.append(&choose_button);

        let outbox_empty = gtk::Label::builder()
            .label(t(lang, "outbox_empty"))
            .xalign(0.0)
            .wrap(true)
            .build();
        outbox_empty.add_css_class("dim-label");
        content_box.append(&outbox_empty);

        let outbox_list = gtk::ListBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .build();
        outbox_list.add_css_class("boxed-list");
        content_box.append(&outbox_list);

        let send_row = gtk::Box::builder()
            .orientation(gtk::Orientation::Horizontal)
            .spacing(8)
            .build();
        let send_button = gtk::Button::builder()
            .label(t(lang, "send_to_device"))
            .icon_name("document-send-symbolic")
            .sensitive(false)
            .halign(gtk::Align::Start)
            .build();
        send_button.add_css_class("suggested-action");
        send_row.append(&send_button);
        content_box.append(&send_row);

        // ------------------------------------------------------------ incoming
        let incoming_heading = gtk::Label::builder()
            .label(t(lang, "incoming_heading"))
            .xalign(0.0)
            .build();
        incoming_heading.add_css_class("title-2");
        content_box.append(&incoming_heading);

        let folder_row = adw::ActionRow::builder()
            .title(t(lang, "receive_folder"))
            .subtitle("")
            .build();
        let choose_folder_button = gtk::Button::builder()
            .label(t(lang, "choose_folder"))
            .valign(gtk::Align::Center)
            .build();
        folder_row.add_suffix(&choose_folder_button);
        let folder_list = gtk::ListBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .build();
        folder_list.add_css_class("boxed-list");
        folder_list.append(&folder_row);
        content_box.append(&folder_list);
        let receive_folder_label = folder_row.clone();

        let incoming_list = gtk::ListBox::builder()
            .selection_mode(gtk::SelectionMode::None)
            .build();
        incoming_list.add_css_class("boxed-list");
        content_box.append(&incoming_list);

        let content_scroll = gtk::ScrolledWindow::builder()
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vexpand(true)
            .child(&content_box)
            .build();
        let content_page = adw::NavigationPage::builder()
            .title(t(lang, "nav_files"))
            .child(&content_scroll)
            .build();

        let split_view = adw::NavigationSplitView::builder()
            .sidebar(&sidebar_page)
            .content(&content_page)
            .build();
        split_view.set_show_content(true);
        split_view.set_min_sidebar_width(300.0);
        toolbar_view.set_content(Some(&split_view));
        toast_overlay.set_child(Some(&toolbar_view));
        window.set_content(Some(&toast_overlay));

        let state = Rc::new(RefCell::new(UiState {
            lang,
            window: window.clone(),
            toast_overlay: toast_overlay.clone(),
            status_label: status_label.clone(),
            devices_list: devices_list.clone(),
            devices_hint: devices_hint.clone(),
            scan_button: scan_button.clone(),
            disconnect_button: disconnect_button.clone(),
            outbox_list: outbox_list.clone(),
            outbox_empty: outbox_empty.clone(),
            send_button: send_button.clone(),
            receive_folder_label: receive_folder_label.clone(),
            incoming_list: incoming_list.clone(),
            receive_dir: Arc::clone(&receive_dir),
            events_rx,
            scan_rx: None,
            handle: None,
            session_id: None,
            connected: false,
            authenticated: false,
            scanning: false,
            queue: Vec::new(),
            outbox_rows: Vec::new(),
            incoming_row: None,
            sas_dialog: None,
            offer_dialog: None,
            transport_active: Arc::clone(&transport_active),
            engine_config: EngineConfig {
                identity: Arc::clone(&engine_config.identity),
                trust: Arc::clone(&engine_config.trust),
                receive_dir: Arc::clone(&engine_config.receive_dir),
                events: engine_config.events.clone(),
                active: Arc::clone(&transport_active),
                quarantine_dir: engine_config.quarantine_dir.clone(),
            },
        }));
        update_folder_label(&state);

        // Start the LAN listener.
        let listener_config = EngineConfig {
            identity: Arc::clone(&engine_config.identity),
            trust: Arc::clone(&engine_config.trust),
            receive_dir: Arc::clone(&engine_config.receive_dir),
            events: engine_config.events.clone(),
            active: Arc::clone(&transport_active),
            quarantine_dir: engine_config.quarantine_dir.clone(),
        };
        if let Err(error) = engine::start_listener(listener_config, Arc::clone(&transport_active)) {
            let text = format(lang, "listener_failed", &[&error.to_string()]);
            state.borrow().toast(&text);
        }

        // --------------------------------------------------------- callbacks
        {
            let state = Rc::clone(&state);
            choose_button.connect_clicked(move |_| open_file_picker(&state));
        }
        {
            let state = Rc::clone(&state);
            choose_folder_button.connect_clicked(move |_| choose_receive_folder(&state));
        }
        {
            let state = Rc::clone(&state);
            send_button.connect_clicked(move |_| send_queued(&state));
        }
        {
            let state = Rc::clone(&state);
            scan_button.connect_clicked(move |_| start_scan(&state));
        }
        {
            let state = Rc::clone(&state);
            disconnect_button.connect_clicked(move |_| {
                let mut ui = state.borrow_mut();
                ui.reset_session(None);
            });
        }

        // Drag and drop onto the window.
        {
            let state = Rc::clone(&state);
            let drop_target = gtk::DropTarget::new(gdk::FileList::static_type(), gdk::DragAction::COPY);
            drop_target.connect_drop(move |_, value, _, _| {
                let mut paths = Vec::new();
                if let Ok(list) = value.get::<gdk::FileList>() {
                    for file in list.files() {
                        if let Some(path) = file.path() {
                            paths.push(path);
                        }
                    }
                }
                if !paths.is_empty() {
                    let mut ui = state.borrow_mut();
                    add_outbox_paths(&mut ui, paths);
                }
                true
            });
            window.add_controller(drop_target);
        }

        // Keyboard shortcuts as window actions.
        let scan_action = gio::SimpleAction::new("scan", None);
        {
            let state = Rc::clone(&state);
            scan_action.connect_activate(move |_, _| start_scan(&state));
        }
        window.add_action(&scan_action);

        let open_action = gio::SimpleAction::new("open-files", None);
        {
            let state = Rc::clone(&state);
            open_action.connect_activate(move |_, _| open_file_picker(&state));
        }
        window.add_action(&open_action);

        let send_action = gio::SimpleAction::new("send", None);
        {
            let state = Rc::clone(&state);
            send_action.connect_activate(move |_, _| send_queued(&state));
        }
        window.add_action(&send_action);

        let disconnect_action = gio::SimpleAction::new("disconnect", None);
        {
            let state = Rc::clone(&state);
            disconnect_action.connect_activate(move |_, _| {
                let mut ui = state.borrow_mut();
                if ui.handle.is_some() {
                    ui.reset_session(None);
                }
            });
        }
        window.add_action(&disconnect_action);

        app.set_accels_for_action("win.scan", &["<Control>r"]);
        app.set_accels_for_action("win.open-files", &["<Control>o"]);
        app.set_accels_for_action("win.send", &["<Control>s"]);
        app.set_accels_for_action("win.disconnect", &["<Control>d"]);
        app.set_accels_for_action("win.close", &["<Control>w"]);
        app.set_accels_for_action("app.quit", &["<Control>q"]);

        let quit_action = gio::SimpleAction::new("quit", None);
        {
            let app = app.clone();
            quit_action.connect_activate(move |_, _| app.quit());
        }
        app.add_action(&quit_action);

        let about_action = gio::SimpleAction::new("about", None);
        {
            let window = window.clone();
            about_action.connect_activate(move |_, _| show_about(&window, lang));
        }
        app.add_action(&about_action);

        // Header menu.
        let menu = gio::Menu::new();
        let app_section = gio::Menu::new();
        app_section.append(Some(&format!("{}…", t(lang, "scan"))), Some("win.scan"));
        app_section.append(Some(&format!("{}…", t(lang, "choose_files"))), Some("win.open-files"));
        let quit_section = gio::Menu::new();
        quit_section.append(Some(t(lang, "about")), Some("app.about"));
        quit_section.append(Some("Quit"), Some("app.quit"));
        menu.append_section(None, &app_section);
        menu.append_section(None, &quit_section);
        let menu_button = gtk::MenuButton::builder()
            .icon_name("open-menu-symbolic")
            .menu_model(&menu)
            .tooltip_text("Menu")
            .build();
        header_bar.pack_end(&menu_button);

        // Window closed: close the active session.
        {
            let state = Rc::clone(&state);
            window.connect_close_request(move |_| {
                let mut ui = state.borrow_mut();
                if let Some(handle) = ui.handle.take() {
                    let _ = handle.tx.send(Command::Close);
                }
                glib::Propagation::Proceed
            });
        }

        // Event and scan polling on the GTK main loop.
        {
            let state = Rc::clone(&state);
            glib::timeout_add_local(Duration::from_millis(50), move || {
                let events: Vec<Event> = {
                    let ui = state.borrow();
                    let mut events = Vec::new();
                    while let Ok(event) = ui.events_rx.try_recv() {
                        events.push(event);
                    }
                    events
                };
                for event in events {
                    handle_event(&state, event);
                }
                let scan_result: Option<Result<Vec<DiscoveredDevice>, ()>> = {
                    let mut ui = state.borrow_mut();
                    match &ui.scan_rx {
                        Some(rx) => match rx.try_recv() {
                            Ok(devices) => {
                                ui.scan_rx = None;
                                Some(Ok(devices))
                            }
                            Err(std::sync::mpsc::TryRecvError::Empty) => None,
                            Err(_) => {
                                ui.scan_rx = None;
                                Some(Err(()))
                            }
                        },
                        None => None,
                    }
                };
                if let Some(result) = scan_result {
                    finish_scan(&state, result);
                }
                glib::ControlFlow::Continue
            });
        }

        window.present();
    });

    let status = app.run();
    if status != glib::ExitCode::SUCCESS {
        std::process::exit(1);
    }
}

fn update_folder_label(state: &Rc<RefCell<UiState>>) {
    let ui = state.borrow();
    let path = ui.receive_dir.lock().map(|guard| guard.clone()).unwrap_or_default();
    let display = if path.as_os_str().is_empty() {
        "~/.local/share/ecosys-linux".to_owned()
    } else {
        path.display().to_string()
    };
    ui.receive_folder_label.set_subtitle(&display);
}

fn start_scan(state: &Rc<RefCell<UiState>>) {
    let mut ui = state.borrow_mut();
    if ui.scanning || ui.connected {
        return;
    }
    ui.scanning = true;
    ui.scan_button.set_sensitive(false);
    ui.scan_button.set_label(t(ui.lang, "scanning"));
    ui.set_status(t(ui.lang, "status_scanning"));
    ui.devices_hint.set_label(t(ui.lang, "devices_hint"));
    let (tx, rx) = std::sync::mpsc::channel();
    ui.scan_rx = Some(rx);
    std::thread::spawn(move || {
        let devices = discovery::scan(LAN_PORT, PROBE_TIMEOUT);
        let _ = tx.send(devices);
    });
}

fn finish_scan(state: &Rc<RefCell<UiState>>, result: Result<Vec<DiscoveredDevice>, ()>) {
    let mut ui = state.borrow_mut();
    ui.scanning = false;
    ui.scan_button.set_sensitive(!ui.connected);
    ui.scan_button.set_label(t(ui.lang, "scan"));
    if !ui.connected {
        ui.set_status(t(ui.lang, "status_disconnected"));
    }
    while let Some(child) = ui.devices_list.first_child() {
        ui.devices_list.remove(&child);
    }
    match result {
        Ok(devices) if !devices.is_empty() => {
            ui.devices_hint.set_label(t(ui.lang, "devices_hint"));
            for device in devices {
                let row = adw::ActionRow::builder()
                    .title(device.name.clone())
                    .subtitle(format!("{} · {}", device.platform, device.address()))
                    .activatable(true)
                    .build();
                let icon = gtk::Image::builder()
                    .icon_name("computer-symbolic")
                    .valign(gtk::Align::Center)
                    .build();
                row.add_prefix(&icon);
                let state_clone = Rc::clone(state);
                row.connect_activated(move |_| {
                    let mut ui = state_clone.borrow_mut();
                    if ui.connected || ui.transport_active.load(Ordering::SeqCst) {
                        let text = t(ui.lang, "status_busy").to_owned();
                        ui.toast(&text);
                        return;
                    }
                    let lang = ui.lang;
                    ui.set_status(t(lang, "status_connecting"));
                    match engine::connect_to(
                        &device.host,
                        device.port,
                        device.name.clone(),
                        &ui.engine_config,
                        Arc::clone(&ui.transport_active),
                    ) {
                        Ok(handle) => {
                            ui.handle = Some(handle);
                            ui.connected = true;
                            ui.refresh_controls();
                        }
                        Err(Failure::Busy) => {
                            let text = t(lang, "status_busy").to_owned();
                            ui.toast(&text);
                            ui.set_status(t(lang, "status_disconnected"));
                        }
                        Err(reason) => {
                            let text = failure_text(lang, reason);
                            ui.toast(&text);
                            ui.set_status(t(lang, "status_disconnected"));
                        }
                    }
                });
                ui.devices_list.append(&row);
            }
        }
        _ => {
            ui.devices_hint.set_label(t(ui.lang, "no_devices"));
        }
    }
}

fn open_file_picker(state: &Rc<RefCell<UiState>>) {
    let (window, lang) = {
        let ui = state.borrow();
        (ui.window.clone(), ui.lang)
    };
    let dialog = gtk::FileDialog::builder()
        .title(t(lang, "choose_files"))
        .modal(true)
        .build();
    let state_clone = Rc::clone(state);
    dialog.open_multiple(Some(&window), None::<&gio::Cancellable>, move |result| {
        let Ok(model) = result else { return; };
        let mut paths = Vec::new();
        for index in 0..model.n_items() {
            if let Some(file) = model
                .item(index)
                .and_then(|item| item.downcast::<gio::File>().ok())
            {
                if let Some(path) = file.path() {
                    paths.push(path);
                }
            }
        }
        if paths.is_empty() {
            return;
        }
        let mut ui = state_clone.borrow_mut();
        add_outbox_paths(&mut ui, paths);
    });
}

fn choose_receive_folder(state: &Rc<RefCell<UiState>>) {
    let (window, lang) = {
        let ui = state.borrow();
        (ui.window.clone(), ui.lang)
    };
    let dialog = gtk::FileDialog::builder()
        .title(t(lang, "select_folder"))
        .modal(true)
        .build();
    let state_clone = Rc::clone(state);
    dialog.select_folder(Some(&window), None::<&gio::Cancellable>, move |result| {
        let Ok(folder) = result else { return; };
        let Some(path) = folder.path() else { return; };
        let receive_dir = {
            let ui = state_clone.borrow();
            Arc::clone(&ui.receive_dir)
        };
        if let Ok(mut guard) = receive_dir.lock() {
            *guard = path.clone();
        }
        update_folder_label(&state_clone);
        let ui = state_clone.borrow();
        let text = format(ui.lang, "receive_folder_updated", &[&path.display().to_string()]);
        ui.toast(&text);
    });
}

fn add_outbox_paths(ui: &mut UiState, paths: Vec<PathBuf>) {
    let mut added = 0usize;
    for path in paths {
        let is_file = std::fs::metadata(&path).map(|meta| meta.is_file()).unwrap_or(false);
        if !is_file {
            continue;
        }
        if ui.queue.contains(&path) || ui.outbox_rows.iter().any(|row| row.path == path) {
            continue;
        }
        let file_name = path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_else(|| path.to_string_lossy().into_owned());
        let row = gtk::ListBoxRow::new();
        row.set_activatable(false);
        row.set_selectable(false);
        let content = gtk::Box::builder()
            .orientation(gtk::Orientation::Vertical)
            .spacing(6)
            .margin_top(10)
            .margin_bottom(10)
            .margin_start(12)
            .margin_end(12)
            .build();
        let title = gtk::Label::builder().label(&file_name).xalign(0.0).wrap(true).build();
        title.add_css_class("heading");
        let progress = gtk::ProgressBar::builder().fraction(0.0).build();
        let status = gtk::Label::builder()
            .label(t(ui.lang, "file_queued"))
            .xalign(0.0)
            .wrap(true)
            .build();
        status.add_css_class("dim-label");
        content.append(&title);
        content.append(&progress);
        content.append(&status);
        row.set_child(Some(&content));
        ui.outbox_list.append(&row);
        ui.outbox_rows.push(OutboxRow { path: path.clone(), file_name, row, status, progress });
        ui.queue.push(path);
        added += 1;
    }
    if added > 0 {
        ui.outbox_empty.set_visible(false);
        let text = format(ui.lang, "files_added", &[&added.to_string()]);
        ui.toast(&text);
    }
    ui.refresh_controls();
}

fn send_queued(state: &Rc<RefCell<UiState>>) {
    let mut ui = state.borrow_mut();
    if ui.queue.is_empty() {
        ui.toast(t(ui.lang, "no_files_selected"));
        return;
    }
    if !ui.authenticated {
        ui.toast(t(ui.lang, "not_connected"));
        return;
    }
    let paths = std::mem::take(&mut ui.queue);
    if !ui.send_command(Command::SendFiles(paths.clone())) {
        ui.toast(t(ui.lang, "not_connected"));
        ui.queue = paths;
    }
    ui.refresh_controls();
}

fn handle_event(state: &Rc<RefCell<UiState>>, event: Event) {
    match event {
        Event::SessionOpened { id, peer, incoming, handle } => {
            let mut ui = state.borrow_mut();
            if ui.session_id.is_none() {
                ui.session_id = Some(id);
                ui.handle = Some(handle);
                ui.connected = true;
                if incoming {
                    let text = format(ui.lang, "status_connecting", &[&peer]);
                    ui.set_status(&text);
                }
            } else if ui.session_id != Some(id) {
                let _ = handle.tx.send(Command::Close);
            }
            ui.refresh_controls();
        }
        Event::SasReady { id, peer, code } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            let text = t(ui.lang, "status_sas_waiting").to_owned();
            ui.set_status(&text);
            let Some(handle) = ui.handle.clone() else { return; };
            if let Some(dialog) = ui.sas_dialog.take() {
                dialog.close();
            }
            ui.sas_dialog = Some(show_sas_dialog(state, ui.window.clone(), ui.lang, &peer, &code, handle));
        }
        Event::SasLocalConfirmed { id } => {
            let ui = state.borrow();
            if ui.session_id == Some(id) && !ui.authenticated {
                ui.set_status(t(ui.lang, "sas_verified"));
            }
        }
        Event::Authenticated { id, peer } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            ui.authenticated = true;
            ui.connected = true;
            ui.close_dialogs();
            let text = format(ui.lang, "status_connected", &[&peer]);
            ui.set_status(&text);
            ui.refresh_controls();
        }
        Event::Closed { id, reason, .. } => {
            let mut ui = state.borrow_mut();
            if ui.session_id == Some(id) {
                ui.reset_session(reason);
            } else if ui.handle.is_none() && reason.is_some() {
                if let Some(reason) = reason {
                    let text = failure_text(ui.lang, reason);
                    ui.toast(&text);
                }
            }
        }
        Event::IncomingOffer { id, peer, offer } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            {
                let row = ui.ensure_incoming_row(&offer.file_name);
                row.status.set_label(t(lang, "file_offer_pending"));
                row.progress.set_fraction(0.0);
            }
            let Some(handle) = ui.handle.clone() else { return; };
            if let Some(dialog) = ui.offer_dialog.take() {
                dialog.close();
            }
            ui.offer_dialog = Some(show_offer_dialog(
                state,
                ui.window.clone(),
                ui.lang,
                &peer,
                &offer,
                handle,
            ));
        }
        Event::IncomingRejected { id, .. } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            ui.close_dialogs();
            ui.remove_incoming_row();
            let text = t(ui.lang, "reason_declined").to_owned();
            ui.toast(&text);
        }
        Event::IncomingProgress { id, progress } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            let done = progress.done;
            let total = progress.total;
            let row = ui.ensure_incoming_row(&progress.file_name);
            row.progress
                .set_fraction(if total == 0 { 1.0 } else { done as f64 / total as f64 });
            row.status.set_label(&format!(
                "{} {}% ({} / {})",
                t(lang, "file_receiving"),
                percent(done, total),
                format_size(done),
                format_size(total)
            ));
            ui.refresh_controls();
        }
        Event::IncomingFinished { id, file_name, path } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            {
                let row = ui.ensure_incoming_row(&file_name);
                row.progress.set_fraction(1.0);
                row.status
                    .set_label(&format(lang, "file_received", &[&path.display().to_string()]));
            }
            ui.close_dialogs();
            let text = format(lang, "file_received", &[&path.display().to_string()]);
            ui.toast(&text);
        }
        Event::IncomingFailed { id, reason, .. } => {
            let mut ui = state.borrow_mut();
            if ui.session_id != Some(id) {
                return;
            }
            ui.close_dialogs();
            ui.remove_incoming_row();
            let text = failure_text(ui.lang, reason);
            ui.toast(&text);
        }
        Event::OutgoingQueued { id, progress } | Event::OutgoingWaiting { id, progress } => {
            let ui = state.borrow();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            if let Some(index) = ui.find_outbox_row(&progress.file_name) {
                let row = &ui.outbox_rows[index];
                row.progress.set_fraction(0.0);
                row.status.set_label(t(lang, "file_waiting_accept"));
            }
        }
        Event::OutgoingRejected { id, file_name } => {
            let ui = state.borrow();
            if ui.session_id != Some(id) {
                return;
            }
            if let Some(index) = ui.find_outbox_row(&file_name) {
                let row = &ui.outbox_rows[index];
                row.progress.set_fraction(0.0);
                row.status.set_label(t(ui.lang, "file_rejected"));
            }
            let text = t(ui.lang, "file_rejected").to_owned();
            ui.toast(&text);
        }
        Event::OutgoingProgress { id, progress } => {
            let ui = state.borrow();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            if let Some(index) = ui.find_outbox_row(&progress.file_name) {
                let row = &ui.outbox_rows[index];
                row.progress.set_fraction(if progress.total == 0 {
                    1.0
                } else {
                    progress.done as f64 / progress.total as f64
                });
                row.status.set_label(&format!(
                    "{} {}% ({} / {})",
                    t(lang, "file_sending"),
                    percent(progress.done, progress.total),
                    format_size(progress.done),
                    format_size(progress.total)
                ));
            }
        }
        Event::OutgoingFinished { id, file_name } => {
            let ui = state.borrow();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            if let Some(index) = ui.find_outbox_row(&file_name) {
                let row = &ui.outbox_rows[index];
                row.progress.set_fraction(1.0);
                row.status.set_label(t(lang, "file_sent"));
            }
            let text = t(lang, "file_sent").to_owned();
            ui.toast(&text);
            ui.refresh_controls();
        }
        Event::OutgoingFailed { id, file_name, reason } => {
            let ui = state.borrow();
            if ui.session_id != Some(id) {
                return;
            }
            let lang = ui.lang;
            let reason_text = failure_text(lang, reason);
            if let Some(index) = ui.find_outbox_row(&file_name) {
                let row = &ui.outbox_rows[index];
                row.progress.set_fraction(0.0);
                if reason == Failure::Cancelled {
                    row.status.set_label(t(lang, "file_cancelled"));
                } else {
                    row.status
                        .set_label(&format(lang, "file_failed", &[&reason_text]));
                }
            }
            ui.toast(&reason_text);
            ui.refresh_controls();
        }
        Event::ListenerFailed { reason } => {
            let ui = state.borrow();
            let text = format(ui.lang, "listener_failed", &[&reason]);
            ui.toast(&text);
        }
        Event::Notice { id, message } => {
            let ui = state.borrow();
            if ui.session_id == Some(id) {
                let text = failure_text(ui.lang, message);
                ui.toast(&text);
            }
        }
    }
}

fn show_sas_dialog(
    state: &Rc<RefCell<UiState>>,
    window: adw::ApplicationWindow,
    lang: Lang,
    peer: &str,
    code: &str,
    handle: SessionHandle,
) -> adw::MessageDialog {
    let body = format(lang, "sas_body", &[peer]);
    let dialog = adw::MessageDialog::new(Some(&window), Some(t(lang, "sas_heading")), Some(body.as_str()));
    let code_label = gtk::Label::new(None);
    code_label.set_markup(&format!(
        "<span font_family='monospace' size='xx-large' weight='bold'>{}</span>",
        code
    ));
    code_label.set_margin_top(12);
    code_label.set_margin_bottom(12);
    dialog.set_extra_child(Some(&code_label));
    dialog.add_response("reject", t(lang, "sas_reject"));
    dialog.add_response("confirm", t(lang, "sas_confirm"));
    dialog.set_response_appearance("confirm", adw::ResponseAppearance::Suggested);
    dialog.set_response_appearance("reject", adw::ResponseAppearance::Destructive);
    dialog.set_default_response(Some("confirm"));
    dialog.set_close_response("reject");

    let state_clone = Rc::clone(state);
    dialog.connect_response(None, move |dialog, response| {
        dialog.close();
        {
            let mut ui = state_clone.borrow_mut();
            ui.sas_dialog = None;
        }
        let command = if response == "confirm" {
            Command::ConfirmSas
        } else {
            Command::RejectSas
        };
        let _ = handle.tx.send(command);
    });
    dialog.present();
    dialog
}

fn show_offer_dialog(
    state: &Rc<RefCell<UiState>>,
    window: adw::ApplicationWindow,
    lang: Lang,
    peer: &str,
    offer: &OfferInfo,
    handle: SessionHandle,
) -> adw::MessageDialog {
    let body = format(
        lang,
        "offer_body",
        &[peer, &offer.file_name, &format_size(offer.size)],
    );
    let dialog = adw::MessageDialog::new(Some(&window), Some(t(lang, "offer_heading")), Some(body.as_str()));
    dialog.add_response("reject", t(lang, "reject"));
    dialog.add_response("accept", t(lang, "accept"));
    dialog.set_response_appearance("accept", adw::ResponseAppearance::Suggested);
    dialog.set_response_appearance("reject", adw::ResponseAppearance::Destructive);
    dialog.set_default_response(Some("reject"));
    dialog.set_close_response("reject");

    let state_clone = Rc::clone(state);
    let transfer_id = offer.transfer_id.clone();
    dialog.connect_response(None, move |dialog, response| {
        dialog.close();
        {
            let mut ui = state_clone.borrow_mut();
            ui.offer_dialog = None;
        }
        let command = if response == "accept" {
            Command::AcceptOffer { transfer_id: transfer_id.clone() }
        } else {
            Command::RejectOffer { transfer_id: transfer_id.clone() }
        };
        let _ = handle.tx.send(command);
    });
    dialog.present();
    dialog
}

fn show_about(window: &adw::ApplicationWindow, lang: Lang) {
    let about = adw::AboutWindow::builder()
        .application_name(t(lang, "app_title"))
        .application_icon("de.devs.ecosys.Ecosys")
        .developer_name("Ecosys")
        .version(env!("CARGO_PKG_VERSION"))
        .comments(t(lang, "about_comments"))
        .website("https://ecosys.devs.surf/")
        .build();
    about.set_transient_for(Some(window));
    about.present();
}
