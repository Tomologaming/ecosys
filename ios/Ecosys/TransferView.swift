import SwiftUI
import UIKit

@MainActor
struct TransferView: View {
    @ObservedObject var coordinator: ShareTransferCoordinator
    @ObservedObject var bluetooth: BluetoothManager

    private let ink = EcosysTheme.ink
    private let blue = EcosysTheme.blue
    private let green = EcosysTheme.green
    private let orange = EcosysTheme.orange

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("DATEIÜBERTRAGUNG")
            outgoingCard
            incomingCard
        }
        .onChange(of: coordinator.state) { _, newState in
            switch newState {
            case .completed:
                EcosysHaptics.success()
            case .failed:
                EcosysHaptics.error()
            case .cancelled:
                EcosysHaptics.warning()
            default:
                break
            }
        }
        .onChange(of: coordinator.incomingState) { _, newState in
            switch newState {
            case .saved:
                EcosysHaptics.success()
            case .failed:
                EcosysHaptics.error()
            case .cancelled:
                EcosysHaptics.warning()
            default:
                break
            }
        }
    }

    // MARK: - Outgoing transfer card

    @ViewBuilder
    private var outgoingCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if coordinator.manifest == nil && coordinator.state == .idle {
                idleContent
            } else {
                headerRow
                if let detail = coordinator.detailText, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let manifest = coordinator.manifest {
                    itemList(manifest)
                    progressBlock
                }
                stateContent
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private var idleContent: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.and.arrow.up.on.square.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(blue)
                .frame(width: 42, height: 42)
                .liquidGlass(cornerRadius: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bereit für Dateiübertragungen")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink)
                Text("Wähle unten Dateien aus, um sie sicher an ein anderes Ecosys-Gerät zu senden. Eingehende Dateiangebote erscheinen hier.")
                    .font(.system(size: 12))
                    .foregroundStyle(ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(stateColor.opacity(0.16))
                    .frame(width: 42, height: 42)
                Image(systemName: stateSymbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(stateColor)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(coordinator.headline)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
                if let peer = coordinator.peerName, !peer.isEmpty {
                    Text("Ziel: \(peer)")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.64))
                }
            }
            Spacer(minLength: 0)
            if coordinator.state == .transferring {
                Text("\(coordinator.percent) %")
                    .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(blue)
            }
        }
    }

    private func itemList(_ manifest: ShareHandoffManifest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(manifest.items.count) Inhalt(e)")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ink.opacity(0.55))
                Spacer()
                Text(formatBytes(coordinator.totalBytes))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.55))
            }
            ForEach(manifest.items.indices, id: \.self) { index in
                let item = manifest.items[index]
                let progress = index < coordinator.itemProgress.count
                    ? coordinator.itemProgress[index]
                    : TransferItemProgress(id: item.id, fileName: item.fileName, byteCount: item.byteCount, state: .pending)
                HStack(spacing: 9) {
                    Image(systemName: itemSymbol(progress.state))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(itemColor(progress.state))
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.fileName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                        Text("\(formatBytes(item.byteCount)) · \(item.contentType)")
                            .font(.system(size: 10))
                            .foregroundStyle(ink.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(itemStateLabel(progress.state))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(itemColor(progress.state))
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
                .background(EcosysTheme.cardFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
        }
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 5) {
            ProgressView(value: coordinator.overallProgress)
                .progressViewStyle(.linear)
                .tint(blue)
            HStack {
                Text("\(formatBytes(coordinator.transferredBytes)) / \(formatBytes(coordinator.totalBytes))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.62))
                Spacer()
                Text("\(coordinator.percent) %")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.62))
            }
        }
    }

    // MARK: - State-specific controls

    @ViewBuilder
    private var stateContent: some View {
        switch coordinator.state {
        case .idle:
            EmptyView()

        case .claimed:
            infoPill("Dateien werden vorbereitet. Die Gerätesuche startet gleich.", symbol: "tray.and.arrow.down.fill", color: blue)

        case .scanning:
            scanContent

        case .deviceSelected(let name):
            VStack(alignment: .leading, spacing: 9) {
                infoPill("Gerät ausgewählt: \(name). Die Verbindung wird gleich aufgebaut.", symbol: "iphone.gen3", color: blue)
                cancelButton(title: "Transfer abbrechen")
            }

        case .connecting(let name):
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 9) {
                    ProgressView().tint(blue)
                    Text("Verbindung zu \(name) wird aufgebaut · Noise-XX-Handshake läuft…")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.7))
                }
                if !bluetooth.status.isEmpty {
                    Text(bluetooth.status)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(ink.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                cancelButton(title: "Transfer abbrechen")
            }

        case .awaitingSAS(let code, let deviceName):
            sasContent(code: code, deviceName: deviceName)

        case .authenticated(let name):
            VStack(alignment: .leading, spacing: 10) {
                infoPill("Sicher verbunden mit \(name). Erst wenn du auf „Jetzt teilen“ tippst, wird die Übertragung gestartet.", symbol: "lock.shield.fill", color: green)
                shareNowButton()
                Button {
                    EcosysHaptics.tap()
                    coordinator.rescanForDevice()
                } label: {
                    actionLabel("Anderes Gerät wählen", symbol: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.plain)
                .foregroundStyle(blue)
                cancelButton(title: "Abbrechen")
            }

        case .transferring:
            VStack(alignment: .leading, spacing: 9) {
                warningBanner("App nicht schließen und Bildschirm nicht sperren – sonst bricht die Übertragung ab.")
                infoPill("Datei wird übertragen. Jeder Datenblock benötigt eine authentifizierte Anwendungsbestätigung.", symbol: "arrow.up.doc.fill", color: blue)
                cancelButton(title: "Transfer abbrechen")
            }

        case .completed:
            VStack(alignment: .leading, spacing: 9) {
                infoPill("Transfer abgeschlossen. Der Empfänger hat Dateigröße und SHA-256 geprüft und den Abschluss authentifiziert bestätigt.", symbol: "checkmark.shield.fill", color: green)
                if !coordinator.itemProgress.isEmpty {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.dismissFinishedTransfer()
                    } label: {
                        actionLabel("Schließen", symbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ink)
                }
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 9) {
                infoPill(message, symbol: "exclamationmark.triangle.fill", color: .red)
                if coordinator.canRetry {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.retryTransfer()
                    } label: {
                        actionLabel("Erneut versuchen", symbol: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(blue)
                }
                if coordinator.canRetry {
                    cancelButton(title: "Auftrag abbrechen und löschen")
                } else {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.dismissFinishedTransfer()
                    } label: {
                        actionLabel("Schließen", symbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ink)
                }
            }

        case .cancelled:
            VStack(alignment: .leading, spacing: 9) {
                infoPill("Transfer abgebrochen. Es wurde keine Datei als erfolgreich übertragen markiert.", symbol: "xmark.circle.fill", color: orange)
                if coordinator.canRetry {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.retryTransfer()
                    } label: {
                        actionLabel("Erneut versuchen", symbol: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(blue)
                }
                if coordinator.canRetry {
                    cancelButton(title: "Auftrag abbrechen und löschen")
                } else {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.dismissFinishedTransfer()
                    } label: {
                        actionLabel("Schließen", symbol: "xmark")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ink)
                }
            }
        }
    }

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !bluetooth.isReady {
                infoPill(bluetooth.status.isEmpty ? "Bluetooth ist nicht verfügbar." : bluetooth.status, symbol: "bluetooth.slash", color: orange)
            } else {
                HStack(spacing: 9) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .foregroundStyle(blue)
                        .symbolEffect(.pulse, isActive: bluetooth.isScanning)
                    Text(bluetooth.status)
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if bluetooth.devices.isEmpty {
                Text(bluetooth.isScanning
                     ? "Suche nach Ecosys-Geräten in der Nähe…"
                     : "Noch kein Ecosys-iPhone gefunden. Öffne Ecosys auf dem anderen iPhone und starte die Suche erneut.")
                    .font(.system(size: 12))
                    .foregroundStyle(ink.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(bluetooth.devices) { device in
                    HStack(spacing: 11) {
                        Image(systemName: device.icon)
                            .font(.system(size: 18))
                            .foregroundStyle(blue)
                            .frame(width: 38, height: 38)
                            .liquidGlass(cornerRadius: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(ink)
                            Text("Ecosys-iPhone · \(device.detail)")
                                .font(.system(size: 11))
                                .foregroundStyle(ink.opacity(0.6))
                        }
                        Spacer(minLength: 0)
                        Button {
                            EcosysHaptics.tap()
                            coordinator.selectDevice(device)
                        } label: {
                            Text("Auswählen")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(EcosysTheme.cardFill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
            }

            HStack(spacing: 9) {
                Button {
                    EcosysHaptics.tap()
                    if bluetooth.isReady {
                        bluetooth.scanForTransfer()
                    }
                } label: {
                    actionLabel("Erneut suchen", symbol: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle(bluetooth.isReady ? blue : ink.opacity(0.4))
                .disabled(!bluetooth.isReady || bluetooth.isScanning)

                cancelButton(title: "Abbrechen", fill: false)
            }
        }
    }

    private func sasContent(code: String, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("SAS-Verifizierung erforderlich")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(ink)
            Text("Vergleiche diesen Code auf beiden Geräten (\(deviceName)). Bestätige nur, wenn beide Geräte exakt denselben Code anzeigen.")
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(.system(size: 32, weight: .bold, design: .monospaced))
                .tracking(3)
                .foregroundStyle(blue)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("Sicherheitscode \(code)")
            Text("Eine bloße Geräteauswahl gilt nicht als Vertrauensentscheidung. Ohne übereinstimmenden Code wird keine Datei gesendet.")
                .font(.system(size: 11))
                .foregroundStyle(ink.opacity(0.58))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    coordinator.rejectSAS()
                } label: {
                    Text("Ablehnen")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                Button {
                    EcosysHaptics.tap()
                    coordinator.confirmSAS()
                } label: {
                    Text("Code stimmt überein")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func cancelButton(title: String, fill: Bool = true) -> some View {
        Button {
            EcosysHaptics.tap()
            coordinator.cancelTransfer()
        } label: {
            if fill {
                actionLabel(title, symbol: "xmark.circle.fill")
                    .foregroundStyle(.red)
            } else {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(.vertical, 8)
            }
        }
        .buttonStyle(.plain)
    }

    private func shareNowButton() -> some View {
        Button {
            EcosysHaptics.impact(.medium)
            coordinator.beginTransferFromUser()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "paperplane.fill")
                Text("Jetzt teilen")
                Spacer(minLength: 0)
                Image(systemName: "lock.fill")
                    .font(.system(size: 12, weight: .bold))
            }
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 17)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: EcosysTheme.primaryButtonGradient,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(!bluetooth.canSend)
        .opacity(bluetooth.canSend ? 1 : 0.55)
        .accessibilityHint("Startet die verschlüsselte Dateiübertragung an das ausgewählte Gerät.")
    }

    private func warningBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(orange)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func infoPill(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func actionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
            Text(title)
        }
        .font(.system(size: 13, weight: .semibold))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 11)
        .liquidGlass(cornerRadius: 14)
    }

    // MARK: - Incoming transfer card

    @ViewBuilder
    private var incomingCard: some View {
        switch coordinator.incomingState {
        case .idle:
            EmptyView()

        case .offer(let offer, let senderName):
            incomingContainer {
                header(title: "Eingehendes Dateiangebot", symbol: "arrow.down.doc.fill", color: blue)
                Text("Von \(senderName)")
                    .font(.system(size: 12))
                    .foregroundStyle(ink.opacity(0.62))
                infoPill("\(offer.fileName) · \(formatBytes(Int64(offer.size)))", symbol: "doc.fill", color: blue)
                Text("SHA-256: \(offer.sha256.prefix(16))…\nDie Datei wird erst nach deiner ausdrücklichen Annahme in Quarantäne geschrieben, vollständig geprüft und nur bei korrekter Größe und Prüfsumme nach „Received Files“ verschoben.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.rejectIncomingOffer()
                    } label: {
                        Text("Ablehnen")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    Button {
                        EcosysHaptics.tap()
                        coordinator.acceptIncomingOffer()
                    } label: {
                        Text("Annehmen")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .receiving(let offer, let receivedBytes):
            incomingContainer {
                header(title: "Datei wird empfangen", symbol: "arrow.down.circle.fill", color: blue)
                Text(offer.fileName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                let total = max(1, Int64(offer.size))
                let progress = min(max(Double(receivedBytes) / Double(total), 0), 1)
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(blue)
                HStack {
                    Text("\(formatBytes(receivedBytes)) / \(formatBytes(Int64(offer.size)))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(ink.opacity(0.62))
                    Spacer()
                    Text("\(Int((progress * 100).rounded(.down))) %")
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(ink.opacity(0.62))
                }
                Button {
                    EcosysHaptics.tap()
                    coordinator.cancelIncomingTransfer()
                } label: {
                    actionLabel("Empfang abbrechen", symbol: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }

        case .saved(let fileName, _):
            incomingContainer {
                header(title: "Datei gespeichert", symbol: "checkmark.shield.fill", color: green)
                infoPill("\(fileName) wurde verifiziert und nach „Received Files“ verschoben. Die Quarantänedatei wurde entfernt.", symbol: "doc.badge.checkmark.fill", color: green)
                Button {
                    EcosysHaptics.tap()
                    coordinator.dismissIncomingResult()
                } label: {
                    actionLabel("Schließen", symbol: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink)
            }

        case .failed(let message):
            incomingContainer {
                header(title: "Empfang fehlgeschlagen", symbol: "exclamationmark.triangle.fill", color: .red)
                infoPill(message, symbol: "xmark.octagon.fill", color: .red)
                Button {
                    EcosysHaptics.tap()
                    coordinator.dismissIncomingResult()
                } label: {
                    actionLabel("Schließen", symbol: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink)
            }

        case .cancelled:
            incomingContainer {
                header(title: "Empfang abgebrochen", symbol: "xmark.circle.fill", color: orange)
                infoPill("Die Quarantänedatei wurde gelöscht. Es wurde keine Datei gespeichert.", symbol: "trash.fill", color: orange)
                Button {
                    EcosysHaptics.tap()
                    coordinator.dismissIncomingResult()
                } label: {
                    actionLabel("Schließen", symbol: "xmark")
                }
                .buttonStyle(.plain)
                .foregroundStyle(ink)
            }
        }
    }

    private func incomingContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private func header(title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ink)
        }
    }

    // MARK: - Helpers

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .tracking(1.5)
            .foregroundStyle(ink.opacity(0.62))
            .padding(.leading, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private var stateColor: Color {
        switch coordinator.state {
        case .completed, .authenticated: return green
        case .failed: return .red
        case .cancelled: return orange
        case .awaitingSAS, .connecting, .deviceSelected, .scanning, .claimed: return blue
        case .transferring: return blue
        case .idle: return blue
        }
    }

    private var stateSymbol: String {
        switch coordinator.state {
        case .idle: return "tray.and.arrow.down"
        case .claimed: return "tray.and.arrow.down.fill"
        case .scanning: return "dot.radiowaves.left.and.right"
        case .deviceSelected: return "iphone.gen3"
        case .connecting: return "link"
        case .awaitingSAS: return "number.circle.fill"
        case .authenticated: return "lock.shield.fill"
        case .transferring: return "arrow.up.doc.fill"
        case .completed: return "checkmark.shield.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        }
    }

    private func itemSymbol(_ state: TransferItemProgress.ItemState) -> String {
        switch state {
        case .pending: return "circle"
        case .active: return "arrow.up.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func itemColor(_ state: TransferItemProgress.ItemState) -> Color {
        switch state {
        case .pending: return ink.opacity(0.35)
        case .active: return blue
        case .completed: return green
        case .failed: return .red
        }
    }

    private func itemStateLabel(_ state: TransferItemProgress.ItemState) -> String {
        switch state {
        case .pending: return "Wartet"
        case .active: return "Aktiv"
        case .completed: return "Fertig"
        case .failed: return "Fehler"
        }
    }
}
