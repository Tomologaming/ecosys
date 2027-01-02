import SwiftUI

struct ReceiveView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(l10n.t("receive.title")).font(.largeTitle.bold())
                    Text(l10n.t("receive.subtitle"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SessionBanner()

                Card(title: l10n.t("sidebar.thisMac"), systemImage: "tray.and.arrow.down") {
                    HStack(spacing: 8) {
                        Image(systemName: listenerSymbol)
                            .foregroundStyle(listenerColor)
                            .accessibilityHidden(true)
                        Text(listenerText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Text(l10n.t("receive.deviceName"))
                            .foregroundStyle(.secondary)
                        Text(LANDeviceInfo.sanitizedDeviceName(model.deviceName))
                            .textSelection(.enabled)
                    }
                }

                Card(title: l10n.t("receive.folder"), systemImage: "folder") {
                    HStack(spacing: 12) {
                        Text(model.receiveDirectoryPath)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        Button(l10n.t("common.chooseFolder")) {
                            model.pickReceiveDirectory()
                        }
                    }
                    Text(l10n.t("receive.folderHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Card(title: l10n.t("receive.identityTitle"), systemImage: "key") {
                    HStack(spacing: 8) {
                        Image(systemName: model.identityReady ? "checkmark.shield" : "exclamationmark.triangle")
                            .foregroundStyle(model.identityReady ? Color.accentColor : Color.orange)
                            .accessibilityHidden(true)
                        Text(identityText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let deviceID = model.localDeviceID {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(l10n.t("receive.deviceID"))
                                .foregroundStyle(.secondary)
                            Text(deviceID)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                    }
                }

                Card(title: l10n.t("receive.receivedTitle"), systemImage: "tray.full") {
                    if model.receivedFiles.isEmpty {
                        Text(l10n.t("receive.receivedEmpty"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.receivedFiles) { file in
                            HStack(spacing: 10) {
                                Image(systemName: "doc")
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name).lineLimit(1)
                                    Text(formatBytes(file.size))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(l10n.t("common.showInFinder")) {
                                    model.revealInFinder(file.url)
                                }
                            }
                            if file.id != model.receivedFiles.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var listenerSymbol: String {
        if case .ready = model.listenerState { return "checkmark.circle.fill" }
        if case .unavailable = model.listenerState { return "exclamationmark.triangle.fill" }
        return "hourglass"
    }

    private var listenerColor: Color {
        if case .ready = model.listenerState { return .accentColor }
        if case .unavailable = model.listenerState { return .orange }
        return .secondary
    }

    private var listenerText: String {
        switch model.listenerState {
        case .starting:
            return l10n.f("receive.ready", String(LANProtocol.defaultPort))
        case .ready(let port):
            return l10n.f("receive.ready", String(port))
        case .unavailable(let message):
            return l10n.f("receive.unavailable", message)
        }
    }

    private var identityText: String {
        if model.identityReady {
            return l10n.t("receive.identityReady")
        }
        return l10n.f("receive.identityMissing", model.identityError ?? "")
    }
}
