import SwiftUI

@main
struct EcosysApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 940, minHeight: 620)
        }
        .commands {
            AppCommands(model: model)
        }
        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L10n.shared.t("menu.file.addFiles")) {
                model.pickFiles()
            }
            .keyboardShortcut("o", modifiers: .command)

            Button(L10n.shared.t("menu.file.chooseFolder")) {
                model.pickReceiveDirectory()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Divider()

            Button(L10n.shared.t("menu.device.scan")) {
                model.scan()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.isScanning)

            Button(L10n.shared.t("menu.device.disconnect")) {
                model.disconnect()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!isSessionActive)
        }
    }

    private var isSessionActive: Bool {
        switch model.connectionState {
        case .connecting, .handshaking, .pairing, .authenticating, .authenticated:
            return true
        default:
            return false
        }
    }
}
