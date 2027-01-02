import SwiftUI

struct DeviceView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared
    let device: DiscoveredDevice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name).font(.largeTitle.bold())
                    Text("\(l10n.t("device.platform")): \(model.platformLabel(device.platform))")
                        .foregroundStyle(.secondary)
                }

                SessionBanner()

                Card(title: l10n.t("device.title"), systemImage: "laptopcomputer.and.iphone") {
                    HStack {
                        Text(l10n.t("device.address")).foregroundStyle(.secondary)
                        Text(device.host).textSelection(.enabled)
                        Spacer()
                    }
                    HStack {
                        Text(l10n.t("device.port")).foregroundStyle(.secondary)
                        Text(String(device.port))
                        Spacer()
                    }
                    HStack {
                        Text(l10n.t("device.status")).foregroundStyle(.secondary)
                        Text(statusText).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }
                    if model.isAuthenticated {
                        Label(l10n.t("device.authenticatedHint"), systemImage: "checkmark.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        if isSessionActive {
                            Button(role: .destructive) {
                                model.disconnect()
                            } label: {
                                Label(l10n.t("device.disconnect"), systemImage: "xmark.circle")
                            }
                            .controlSize(.large)
                        } else {
                            Button {
                                model.connect(to: device)
                            } label: {
                                Label(l10n.t("device.connect"), systemImage: "link")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                            .disabled(!model.identityReady)
                        }

                        Button {
                            model.sendQueuedFiles(to: device)
                        } label: {
                            Label(
                                l10n.f("device.sendFiles", String(model.outgoingQueue.count)),
                                systemImage: "paperplane.fill"
                            )
                        }
                        .controlSize(.large)
                        .disabled(model.outgoingQueue.isEmpty || model.isTransferActive)
                    }
                    Text(l10n.t("device.sendHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private var statusText: String {
        switch model.connectionState {
        case .idle, .closed:
            return l10n.t("device.idle")
        case .connecting(let name):
            return l10n.f("device.connecting", name)
        case .handshaking:
            return l10n.t("device.handshaking")
        case .pairing:
            return l10n.t("device.pairing")
        case .authenticating:
            return l10n.t("device.authenticating")
        case .authenticated(let peer):
            return l10n.f("device.authenticated", peer)
        }
    }
}
