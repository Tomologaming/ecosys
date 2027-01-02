import AppKit
import SwiftUI

struct FilesView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(l10n.t("files.title")).font(.largeTitle.bold())
                    Text(l10n.t("files.connectFirst"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SessionBanner()

                Card(title: l10n.t("files.queueTitle"), systemImage: "doc.on.doc") {
                    if model.outgoingQueue.isEmpty {
                        emptyQueue
                    } else {
                        ForEach(model.outgoingQueue) { file in
                            queueRow(file)
                        }
                        Divider()
                        HStack(spacing: 10) {
                            Button(l10n.t("files.addFiles")) {
                                model.pickFiles()
                            }
                            Button(l10n.t("files.clearQueue")) {
                                model.clearQueue()
                            }
                            .disabled(model.isTransferActive)
                        }
                    }
                }

                sendControls

                Card(title: l10n.t("files.transfersTitle"), systemImage: "arrow.up.arrow.down") {
                    if model.transfers.isEmpty {
                        Text(l10n.t("files.transfersEmpty"))
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(model.transfers) { record in
                            TransferRow(record: record)
                            if record.id != model.transfers.last?.id {
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptyQueue: some View {
        VStack(spacing: 10) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(l10n.t("files.queueEmpty"))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(l10n.t("files.addFiles")) {
                model.pickFiles()
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    private func queueRow(_ file: QueuedFile) -> some View {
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
            Button {
                model.removeQueuedFile(file.id)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(model.isTransferActive)
            .help(l10n.t("common.remove"))
            .accessibilityLabel(l10n.t("common.remove"))
        }
    }

    private var sendControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button {
                    model.sendQueuedFiles()
                } label: {
                    Label(sendButtonTitle, systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(model.outgoingQueue.isEmpty || model.isTransferActive)

                if model.isTransferActive {
                    Button(role: .destructive) {
                        model.cancelActiveTransfer()
                    } label: {
                        Text(l10n.t("files.cancelTransfer"))
                    }
                    .controlSize(.large)
                }
            }
            Text(sendHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var sendButtonTitle: String {
        if let device = model.selectedDevice {
            return l10n.f("files.send", device.name)
        }
        if let peer = model.connectedPeerName {
            return l10n.f("files.send", peer)
        }
        return l10n.t("files.sendOnDevice")
    }

    private var sendHint: String {
        if model.selectedDevice == nil && !model.isAuthenticated {
            return l10n.t("files.sendNoDevice")
        }
        return l10n.t("files.connectFirst")
    }
}

struct TransferRow: View {
    @ObservedObject private var l10n = L10n.shared
    let record: TransferRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: record.kind == .outgoing ? "arrow.up.circle" : "arrow.down.circle")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.fileName).lineLimit(1)
                    Text(directionLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if record.isActive {
                    Text("\(percent)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if case .completed(let path) = record.state, let path, record.kind == .incoming {
                    Button(l10n.t("common.showInFinder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    }
                }
            }
            if record.isActive {
                ProgressView(value: record.progress)
                    .progressViewStyle(.linear)
            }
            HStack(spacing: 6) {
                Text(stateText)
                    .font(.caption)
                    .foregroundStyle(stateColor)
                    .fixedSize(horizontal: false, vertical: true)
                if record.isActive && record.totalBytes > 0 {
                    Text("· \(formatBytes(record.transferredBytes)) / \(formatBytes(record.totalBytes))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var directionLine: String {
        let direction = record.kind == .outgoing ? l10n.t("files.title") : l10n.t("receive.title")
        return "\(direction) · \(record.peerName) · \(formatBytes(record.totalBytes))"
    }

    private var percent: Int {
        Int((record.progress * 100).rounded(.down))
    }

    private var stateColor: Color {
        switch record.state {
        case .completed: return .accentColor
        case .failed: return .red
        case .cancelled: return .secondary
        default: return .secondary
        }
    }

    private var stateText: String {
        switch record.state {
        case .preparing:
            return l10n.f("files.preparing", record.fileName)
        case .waitingForAcceptance:
            if record.kind == .outgoing {
                return l10n.f("files.waitingOffer", record.fileName, record.peerName)
            }
            return l10n.t("receive.offerTitle")
        case .transferring:
            if record.kind == .outgoing {
                let totalChunks = max(1, Int(FileTransferRules.chunkCount(for: record.totalBytes) ?? 1))
                let current = min(totalChunks, Int(record.transferredBytes / UInt64(FileTransferRules.chunkBytes)) + 1)
                return l10n.f("files.sending", record.fileName, String(current), String(totalChunks))
            }
            return l10n.f(
                "receive.receiving",
                record.fileName,
                formatBytes(record.transferredBytes),
                formatBytes(record.totalBytes)
            )
        case .verifying:
            if record.kind == .outgoing {
                return l10n.f("files.verifyingOut", record.fileName)
            }
            return l10n.f("receive.verifying", record.fileName)
        case .completed:
            if record.kind == .incoming {
                return l10n.f("receive.saved", record.fileName)
            }
            return l10n.f("files.completed", record.fileName)
        case .failed(let message):
            return message
        case .cancelled(let message):
            return message
        }
    }
}
