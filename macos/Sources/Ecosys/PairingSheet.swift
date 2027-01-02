import SwiftUI

struct PairingSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared
    let prompt: PairingPrompt

    private var current: PairingPrompt {
        model.pairingPrompt ?? prompt
    }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(spacing: 4) {
                Text(l10n.t("pairing.title")).font(.title2.bold())
                Text(l10n.f("pairing.device", current.deviceName))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 8) {
                Text(l10n.t("pairing.codeLabel"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Text(current.code)
                    .font(.system(size: 44, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityLabel(l10n.t("pairing.codeLabel") + " " + current.code)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 10)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            }

            Text(l10n.t("pairing.instruction"))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if current.isPinned {
                Label(l10n.t("device.pinnedHint"), systemImage: "pin")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            confirmationStatus

            HStack(spacing: 12) {
                Button(role: .cancel) {
                    model.rejectPairing()
                } label: {
                    Text(l10n.t("pairing.reject"))
                        .frame(minWidth: 110)
                }
                .disabled(current.localConfirmed)

                Button {
                    model.confirmPairing()
                } label: {
                    Text(l10n.t("pairing.confirm"))
                        .frame(minWidth: 190)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(current.localConfirmed)
            }

            Text(l10n.t("pairing.note"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .frame(width: 500)
        .interactiveDismissDisabled(true)
    }

    @ViewBuilder private var confirmationStatus: some View {
        if current.localConfirmed && !current.remoteConfirmed {
            Label(l10n.t("pairing.localConfirmed"), systemImage: "hourglass")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if current.remoteConfirmed && !current.localConfirmed {
            Label(l10n.t("pairing.remoteConfirmed"), systemImage: "checkmark.circle")
                .font(.callout)
                .foregroundStyle(Color.accentColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct IncomingOfferSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared
    let prompt: IncomingOfferPrompt

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 40))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            Text(l10n.t("receive.offerTitle")).font(.title2.bold())

            Text(l10n.f(
                "receive.offerDetail",
                prompt.senderName,
                prompt.offer.fileName,
                formatBytes(prompt.offer.size)
            ))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            Text("\(l10n.t("receive.folder")): \(model.receiveDirectoryPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)

            Text(l10n.t("receive.offerHint"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                Button(role: .cancel) {
                    model.declineIncomingOffer()
                } label: {
                    Text(l10n.t("receive.decline"))
                        .frame(minWidth: 110)
                }
                Button {
                    model.acceptIncomingOffer()
                } label: {
                    Text(l10n.t("receive.accept"))
                        .frame(minWidth: 130)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(26)
        .frame(width: 480)
        .interactiveDismissDisabled(true)
    }
}
