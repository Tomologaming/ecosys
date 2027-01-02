//! Entry point for the Ecosys Linux app.

use ecosys_linux::i18n::Lang;

fn main() {
    let mut lang_override: Option<Lang> = None;
    let mut args = std::env::args().skip(1);
    while let Some(argument) = args.next() {
        match argument.as_str() {
            "--lang" => {
                if let Some(value) = args.next() {
                    lang_override = Lang::parse(&value);
                }
            }
            "--version" | "-V" => {
                println!("ecosys-linux {}", env!("CARGO_PKG_VERSION"));
                return;
            }
            "--help" | "-h" => {
                println!(
                    "ecosys-linux {}\n\nUsage: ecosys-linux [--lang de|en] [--version]\n\nNative GNOME/Adwaita sender and receiver for Ecosys local file transfer.\nDiscovery and transfers use TCP port 53318 in the local network.",
                    env!("CARGO_PKG_VERSION")
                );
                return;
            }
            other if other.starts_with("--lang=") => {
                lang_override = Lang::parse(&other["--lang=".len()..]);
            }
            _ => {}
        }
    }

    #[cfg(feature = "gui")]
    {
        ecosys_linux::ui::run(lang_override);
    }
    #[cfg(not(feature = "gui"))]
    {
        let _ = lang_override;
        eprintln!("ecosys-linux was built without the `gui` feature. Rebuild with default features and GTK4/libadwaita installed.");
        std::process::exit(2);
    }
}
