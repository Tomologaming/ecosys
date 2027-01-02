# Build and install the Ecosys Linux GTK4/libadwaita app.
#
# System packages (Ubuntu 24.04+):
#   sudo apt-get install build-essential pkg-config libgtk-4-dev libadwaita-1-dev
# System packages (Fedora 40+):
#   sudo dnf install gcc pkgconf-pkg-config gtk4-devel libadwaita-devel
# Rust 1.80 or newer is required.

PREFIX ?= /usr/local
DESTDIR ?=

APP_ID := de.devs.ecosys.Ecosys
BIN := target/release/ecosys-linux

.PHONY: all build test install uninstall clean

all: build

build:
	cargo build --manifest-path Cargo.toml --release

test:
	cargo test --manifest-path Cargo.toml --no-default-features

install: build
	install -Dm755 $(BIN) $(DESTDIR)$(PREFIX)/bin/ecosys-linux
	install -Dm644 data/$(APP_ID).desktop $(DESTDIR)$(PREFIX)/share/applications/$(APP_ID).desktop
	install -Dm644 data/$(APP_ID).metainfo.xml $(DESTDIR)$(PREFIX)/share/metainfo/$(APP_ID).metainfo.xml
	install -Dm644 icons/hicolor/scalable/apps/$(APP_ID).svg $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/$(APP_ID).svg
	@echo "Installed. Run 'ecosys-linux' or start Ecosys from the application menu."
	@echo "If the icon does not appear yet: gtk-update-icon-cache -f -t $(DESTDIR)$(PREFIX)/share/icons/hicolor"

uninstall:
	rm -f $(DESTDIR)$(PREFIX)/bin/ecosys-linux
	rm -f $(DESTDIR)$(PREFIX)/share/applications/$(APP_ID).desktop
	rm -f $(DESTDIR)$(PREFIX)/share/metainfo/$(APP_ID).metainfo.xml
	rm -f $(DESTDIR)$(PREFIX)/share/icons/hicolor/scalable/apps/$(APP_ID).svg

clean:
	cargo clean --manifest-path Cargo.toml
