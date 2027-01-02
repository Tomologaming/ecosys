import SwiftUI
import UIKit

@MainActor
struct TransferView: View {
    @ObservedObject var coordinator: ShareTransferCoordinator
    @ObservedObject var bluetooth: BluetoothManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let ink = EcosysTheme.ink
    private let blue = EcosysTheme.accent
    private let green = EcosysTheme.success
    private let orange = EcosysTheme.warning

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel(IOSResumeText.t("DATEIÜBERTRAGUNG", "FILE TRANSFER"))
            outgoingCard
            incomingCard
            interruptedCard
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
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let manifest = coordinator.manifest {
                    itemList(manifest)
                    progressBlock
                }
                pendingResumePrompt
                stateContent
            }
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: coordinator.state)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: coordinator.itemProgress)
    }

    private var idleContent: some View {
        HStack(spacing: 12) {
            EcosysIconTile(symbol: "square.and.arrow.up.on.square.fill", tone: .accent)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bereit für Dateiübertragungen")
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                Text("Wähle unten Dateien aus, um sie sicher an ein anderes Ecosys-Gerät zu senden. Eingehende Dateiangebote erscheinen hier.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 12) {
            EcosysIconTile(symbol: stateSymbol, tone: stateTone)
            VStack(alignment: .leading, spacing: 4) {
                Text(coordinator.headline)
                    .font(EcosysFont.headline)
                    .foregroundStyle(ink)
                if let peer = coordinator.peerName, !peer.isEmpty {
                    Text("Ziel: \(peer)")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                }
            }
            Spacer(minLength: 0)
            if coordinator.state == .transferring {
                Text("\(coordinator.percent) %")
                    .font(EcosysFont.headline.monospacedDigit())
                    .foregroundStyle(blue)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func itemList(_ manifest: ShareHandoffManifest) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(manifest.items.count) Inhalt(e)")
                    .font(EcosysFont.section)
                    .tracking(1.0)
                    .foregroundStyle(EcosysTheme.muted)
                Spacer()
                Text(formatBytes(coordinator.totalBytes))
                    .font(EcosysFont.captionStrong.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
            }
            ForEach(manifest.items.indices, id: \.self) { index in
                let item = manifest.items[index]
                let progress = index < coordinator.itemProgress.count
                    ? coordinator.itemProgress[index]
                    : TransferItemProgress(id: item.id, fileName: item.fileName, byteCount: item.byteCount, state: .pending)
                HStack(spacing: 9) {
                    Image(systemName: itemSymbol(progress.state))
                        .font(EcosysFont.footnoteStrong)
                        .foregroundStyle(itemTone(progress.state).foreground)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.fileName)
                            .font(EcosysFont.footnoteStrong)
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(formatBytes(item.byteCount)) · \(item.contentType)")
                            .font(EcosysFont.caption)
                            .foregroundStyle(EcosysTheme.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(itemStateLabel(progress.state))
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(itemTone(progress.state).foreground)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(EcosysTheme.line, lineWidth: 1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.fileName), \(formatBytes(item.byteCount)), \(itemStateLabel(progress.state))")
            }
        }
    }

    private var progressBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: coordinator.overallProgress)
                .progressViewStyle(.linear)
                .tint(blue)
            HStack {
                Text("\(formatBytes(coordinator.transferredBytes)) / \(formatBytes(coordinator.totalBytes))")
                    .font(EcosysFont.captionMedium.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
                Spacer()
                Text("\(coordinator.percent) %")
                    .font(EcosysFont.captionStrong.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
                    .contentTransition(.numericText())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Fortschritt \(coordinator.percent) Prozent, \(formatBytes(coordinator.transferredBytes)) von \(formatBytes(coordinator.totalBytes))")
    }

    // MARK: - State-specific controls

    @ViewBuilder
    private var stateContent: some View {
        switch coordinator.state {
        case .idle:
            EmptyView()

        case .claimed:
            EcosysBanner(
                text: "Dateien werden vorbereitet. Die Gerätesuche startet gleich.",
                symbol: "tray.and.arrow.down.fill",
                tone: .accent
            )

        case .scanning:
            scanContent

        case .deviceSelected(let name):
            VStack(alignment: .leading, spacing: 9) {
                EcosysBanner(
                    text: "Gerät ausgewählt: \(name). Die Verbindung wird gleich aufgebaut.",
                    symbol: "iphone.gen3",
                    tone: .accent
                )
                cancelButton(title: "Transfer abbrechen")
            }

        case .connecting(let name):
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 9) {
                    ProgressView().tint(blue)
                    Text("Verbindung zu \(name) wird aufgebaut · Noise-XX-Handshake läuft…")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !bluetooth.status.isEmpty {
                    Text(bluetooth.status)
                        .font(EcosysFont.monoSmall)
                        .foregroundStyle(EcosysTheme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }
                cancelButton(title: "Transfer abbrechen")
            }

        case .awaitingSAS(let code, let deviceName):
            sasContent(code: code, deviceName: deviceName)

        case .authenticated(let name):
            VStack(alignment: .leading, spacing: 10) {
                EcosysBanner(
                    text: "Sicher verbunden mit \(name). Erst wenn du auf „Jetzt teilen“ tippst, wird die Übertragung gestartet.",
                    symbol: "lock.shield.fill",
                    tone: .success
                )
                shareNowButton()
                actionButton("Anderes Gerät wählen", symbol: "arrow.triangle.2.circlepath", foreground: blue) {
                    coordinator.rescanForDevice()
                }
                cancelButton(title: "Abbrechen")
            }

        case .transferring:
            VStack(alignment: .leading, spacing: 9) {
                EcosysBanner(
                    text: "App nicht schließen und Bildschirm nicht sperren – sonst bricht die Übertragung ab.",
                    symbol: "exclamationmark.triangle.fill",
                    tone: .warning
                )
                EcosysBanner(
                    text: "Datei wird übertragen. Jeder Datenblock benötigt eine authentifizierte Anwendungsbestätigung.",
                    symbol: "arrow.up.doc.fill",
                    tone: .accent
                )
                cancelButton(title: "Transfer abbrechen")
            }

        case .completed:
            VStack(alignment: .leading, spacing: 9) {
                EcosysBanner(
                    text: "Transfer abgeschlossen. Der Empfänger hat Dateigröße und SHA-256 geprüft und den Abschluss authentifiziert bestätigt.",
                    symbol: "checkmark.shield.fill",
                    tone: .success
                )
                if !coordinator.itemProgress.isEmpty {
                    actionButton("Schließen", symbol: "xmark", foreground: ink) {
                        coordinator.dismissFinishedTransfer()
                    }
                }
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 9) {
                EcosysBanner(text: message, symbol: "exclamationmark.triangle.fill", tone: .danger)
                if coordinator.canRetry {
                    actionButton("Erneut versuchen", symbol: "arrow.clockwise", foreground: blue) {
                        coordinator.retryTransfer()
                    }
                }
                if coordinator.canRetry {
                    cancelButton(title: "Auftrag abbrechen und löschen")
                } else {
                    actionButton("Schließen", symbol: "xmark", foreground: ink) {
                        coordinator.dismissFinishedTransfer()
                    }
                }
            }

        case .cancelled:
            VStack(alignment: .leading, spacing: 9) {
                EcosysBanner(
                    text: "Transfer abgebrochen. Es wurde keine Datei als erfolgreich übertragen markiert.",
                    symbol: "xmark.circle.fill",
                    tone: .warning
                )
                if coordinator.canRetry {
                    actionButton("Erneut versuchen", symbol: "arrow.clockwise", foreground: blue) {
                        coordinator.retryTransfer()
                    }
                }
                if coordinator.canRetry {
                    cancelButton(title: "Auftrag abbrechen und löschen")
                } else {
                    actionButton("Schließen", symbol: "xmark", foreground: ink) {
                        coordinator.dismissFinishedTransfer()
                    }
                }
            }
        }
    }

    private var scanContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Senden über")
                .font(EcosysFont.section)
                .tracking(1.0)
                .foregroundStyle(EcosysTheme.muted)

            // Two explicit, side-by-side path buttons. Each starts only its own
            // discovery and only shows devices found over that path.
            HStack(spacing: 10) {
                routeButton(.bluetooth)
                routeButton(.network)
            }

            if let route = coordinator.selectedRoute {
                let routeDevices = bluetooth.devices(for: route)
                HStack(spacing: 9) {
                    Image(systemName: route.symbol)
                        .foregroundStyle(blue)
                        .symbolEffect(.pulse, isActive: bluetooth.isScanning(route) && !reduceMotion)
                        .accessibilityHidden(true)
                    Text(bluetooth.isScanning(route)
                         ? "Suche über \(route.title) nach Ecosys-Geräten…"
                         : (bluetooth.status.isEmpty ? "Suche über \(route.title)…" : bluetooth.status))
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if routeDevices.isEmpty {
                    Text(bluetooth.isScanning(route)
                         ? "Suche über \(route.title) nach Ecosys-Geräten…"
                         : "Noch kein Ecosys-Gerät über \(route.title) gefunden. Öffne Ecosys auf dem anderen Gerät (gleiches Netzwerk oder Bluetooth) und starte die Suche erneut.")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Über \(route.title) gefunden")
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(EcosysTheme.muted)
                    ForEach(routeDevices) { device in
                        HStack(spacing: 11) {
                            EcosysIconTile(symbol: device.icon, tone: .accent, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(EcosysFont.footnoteStrong)
                                    .foregroundStyle(ink)
                                Text(device.detail)
                                    .font(EcosysFont.caption)
                                    .foregroundStyle(EcosysTheme.muted)
                            }
                            Spacer(minLength: 0)
                            Button {
                                EcosysHaptics.tap()
                                coordinator.selectDevice(device)
                            } label: {
                                Text("Auswählen")
                            }
                            .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 12))
                            .fixedSize()
                            .accessibilityHint("Wählt \(device.name) als Zielgerät über \(route.title) aus.")
                        }
                        .padding(10)
                        .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(EcosysTheme.line, lineWidth: 1)
                        }
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            } else {
                Text("Wähle bewusst Bluetooth oder Netzwerk. Ecosys sucht nur über den gewählten Weg und sendet nur darüber.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 9) {
                if let route = coordinator.selectedRoute {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.chooseRoute(route)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.clockwise")
                            Text("Erneut suchen")
                        }
                    }
                    .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: blue, fillsWidth: false))
                    .disabled(bluetooth.isScanning(route))
                }

                cancelButton(title: "Abbrechen", fill: false)
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private func routeButton(_ route: EcosysSearchRoute) -> some View {
        let selected = coordinator.selectedRoute == route
        let scanning = bluetooth.isScanning(route)
        if selected {
            Button {
                EcosysHaptics.tap()
                coordinator.chooseRoute(route)
            } label: {
                routeButtonLabel(route, selected: true, scanning: scanning)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 15))
            .accessibilityLabel("Senden über \(route.title), ausgewählt")
            .accessibilityHint("Sucht nur über \(route.title) nach Geräten.")
        } else {
            Button {
                EcosysHaptics.tap()
                coordinator.chooseRoute(route)
            } label: {
                routeButtonLabel(route, selected: false, scanning: scanning)
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 15, foreground: blue))
            .accessibilityLabel("Senden über \(route.title)")
            .accessibilityHint("Wählt \(route.title) als Sendeweg und sucht nur darüber nach Geräten.")
        }
    }

    private func routeButtonLabel(_ route: EcosysSearchRoute, selected: Bool, scanning: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: scanning ? "dot.radiowaves.left.and.right" : route.symbol)
                .accessibilityHidden(true)
            Text(route.title)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func sasContent(code: String, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(EcosysTheme.accent)
                    .accessibilityHidden(true)
                Text("SAS-Verifizierung erforderlich")
                    .font(EcosysFont.headline)
                    .foregroundStyle(ink)
            }
            Text("Vergleiche diesen Code auf beiden Geräten (\(deviceName)). Bestätige nur, wenn beide Geräte exakt denselben Code anzeigen.")
                .font(EcosysFont.footnote)
                .foregroundStyle(EcosysTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(EcosysFont.code)
                .tracking(3)
                .monospacedDigit()
                .foregroundStyle(blue)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color(uiColor: EcosysTheme.accentSurfaceColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                }
                .accessibilityLabel("Sicherheitscode \(code)")
            Text("Eine bloße Geräteauswahl gilt nicht als Vertrauensentscheidung. Ohne übereinstimmenden Code wird keine Datei gesendet.")
                .font(EcosysFont.caption)
                .foregroundStyle(EcosysTheme.faint)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    coordinator.rejectSAS()
                } label: {
                    Text("Ablehnen")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: 15))

                Button {
                    EcosysHaptics.tap()
                    coordinator.confirmSAS()
                } label: {
                    Text("Code stimmt überein")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 15))
            }
        }
    }

    @ViewBuilder
    private func cancelButton(title: String, fill: Bool = true) -> some View {
        if fill {
            Button {
                EcosysHaptics.tap()
                coordinator.cancelTransfer()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill")
                    Text(title)
                }
            }
            .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
        } else {
            Button {
                EcosysHaptics.tap()
                coordinator.cancelTransfer()
            } label: {
                Text(title)
                    .font(EcosysFont.button)
                    .foregroundStyle(EcosysTheme.danger)
                    .padding(.horizontal, 8)
                    .frame(minHeight: EcosysTheme.touchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func actionButton(
        _ title: String,
        symbol: String,
        foreground: Color = EcosysTheme.accent,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            EcosysHaptics.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(title)
            }
        }
        .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: foreground))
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
                    .font(EcosysFont.captionStrong)
            }
            .font(EcosysFont.buttonLarge)
        }
        .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 18))
        .disabled(!bluetooth.canSend)
        .accessibilityHint("Startet die verschlüsselte Dateiübertragung an das ausgewählte Gerät.")
    }

    // MARK: - Incoming transfer card

    @ViewBuilder
    private var incomingCard: some View {
        switch coordinator.incomingState {
        case .idle:
            EmptyView()

        case .offer(let offer, let senderName):
            incomingContainer {
                header(title: "Eingehendes Dateiangebot", symbol: "arrow.down.doc.fill", tone: .accent)
                Text("Von \(senderName)")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                EcosysBanner(
                    text: "\(offer.fileName) · \(formatBytes(Int64(offer.size)))",
                    symbol: "doc.fill",
                    tone: .accent
                )
                Text("SHA-256: \(offer.sha256.prefix(16))…\nDie Datei wird erst nach deiner ausdrücklichen Annahme in Quarantäne geschrieben, vollständig geprüft und nur bei korrekter Größe und Prüfsumme nach „Received Files“ verschoben.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if coordinator.incomingResumeChunks > 0 {
                    EcosysBanner(
                        text: IOSResumeText.t(
                            "Gespeicherter Zwischenstand: \(coordinator.incomingResumeChunks) Blöcke bereits empfangen. Nach deiner Zustimmung werden nur die fehlenden Blöcke übertragen.",
                            "Stored partial transfer: \(coordinator.incomingResumeChunks) blocks already received. After your consent only the missing blocks are sent."
                        ),
                        symbol: "arrow.clockwise.circle.fill",
                        tone: .warning
                    )
                }
                HStack(spacing: 10) {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.rejectIncomingOffer()
                    } label: {
                        Text(IOSResumeText.t("Ablehnen", "Decline"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: 15))
                    Button {
                        EcosysHaptics.tap()
                        coordinator.acceptIncomingOffer()
                    } label: {
                        Text(coordinator.incomingResumeChunks > 0
                             ? IOSResumeText.t("Fortsetzen", "Resume")
                             : IOSResumeText.t("Annehmen", "Accept"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 15))
                }
            }

        case .receiving(let offer, let receivedBytes):
            incomingContainer {
                header(title: "Datei wird empfangen", symbol: "arrow.down.circle.fill", tone: .accent)
                Text(offer.fileName)
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                let total = max(1, Int64(offer.size))
                let progress = min(max(Double(receivedBytes) / Double(total), 0), 1)
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(blue)
                HStack {
                    Text("\(formatBytes(receivedBytes)) / \(formatBytes(Int64(offer.size)))")
                        .font(EcosysFont.captionMedium.monospacedDigit())
                        .foregroundStyle(EcosysTheme.muted)
                    Spacer()
                    Text("\(Int((progress * 100).rounded(.down))) %")
                        .font(EcosysFont.captionStrong.monospacedDigit())
                        .foregroundStyle(EcosysTheme.muted)
                        .contentTransition(.numericText())
                }
                Button {
                    EcosysHaptics.tap()
                    coordinator.cancelIncomingTransfer()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                        Text("Empfang abbrechen")
                    }
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
            }

        case .saved(let fileName, _):
            incomingContainer {
                header(title: "Datei gespeichert", symbol: "checkmark.shield.fill", tone: .success)
                EcosysBanner(
                    text: "\(fileName) wurde verifiziert und nach „Received Files“ verschoben. Die Quarantänedatei wurde entfernt.",
                    symbol: "doc.badge.checkmark.fill",
                    tone: .success
                )
                actionButton("Schließen", symbol: "xmark", foreground: ink) {
                    coordinator.dismissIncomingResult()
                }
            }

        case .failed(let message):
            incomingContainer {
                header(title: "Empfang fehlgeschlagen", symbol: "exclamationmark.triangle.fill", tone: .danger)
                EcosysBanner(text: message, symbol: "xmark.octagon.fill", tone: .danger)
                actionButton("Schließen", symbol: "xmark", foreground: ink) {
                    coordinator.dismissIncomingResult()
                }
            }

        case .cancelled:
            incomingContainer {
                header(title: "Empfang abgebrochen", symbol: "xmark.circle.fill", tone: .warning)
                EcosysBanner(
                    text: "Die Quarantänedatei wurde gelöscht. Es wurde keine Datei gespeichert.",
                    symbol: "trash.fill",
                    tone: .warning
                )
                actionButton("Schließen", symbol: "xmark", foreground: ink) {
                    coordinator.dismissIncomingResult()
                }
            }
        }
    }

    private func incomingContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            content()
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: coordinator.incomingState)
    }

    // MARK: - Pending outgoing resume prompt

    @ViewBuilder
    private var pendingResumePrompt: some View {
        if let record = coordinator.pendingOutgoingResume {
            VStack(alignment: .leading, spacing: 10) {
                EcosysBanner(
                    text: IOSResumeText.t(
                        "Zwischenstand für \(record.fileName) gefunden: \(record.sentChunks) von \(record.chunks) Blöcken wurden bereits bestätigt.",
                        "Partial transfer for \(record.fileName) found: \(record.sentChunks) of \(record.chunks) blocks were already confirmed."
                    ),
                    symbol: "arrow.clockwise.circle.fill",
                    tone: .warning
                )
                HStack(spacing: 10) {
                    Button {
                        EcosysHaptics.tap()
                        coordinator.declineOutgoingResume()
                    } label: {
                        Text(IOSResumeText.t("Neu senden", "Send again"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 15, foreground: ink))
                    .accessibilityHint(IOSResumeText.t(
                        "Verwirft den Zwischenstand und beginnt von vorn.",
                        "Discards the partial transfer and starts from the beginning."
                    ))
                    Button {
                        EcosysHaptics.tap()
                        coordinator.confirmOutgoingResume()
                    } label: {
                        Text(IOSResumeText.t("Fortsetzen", "Resume"))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 15))
                    .accessibilityHint(IOSResumeText.t(
                        "Sendet nur die noch fehlenden Blöcke.",
                        "Sends only the missing blocks."
                    ))
                }
            }
        }
    }

    // MARK: - Interrupted transfers list

    @ViewBuilder
    private var interruptedCard: some View {
        if !coordinator.interruptedTransfers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header(
                    title: IOSResumeText.t("Abgebrochene Übertragungen", "Interrupted transfers"),
                    symbol: "arrow.clockwise.circle.fill",
                    tone: .warning
                )
                ForEach(coordinator.interruptedTransfers) { item in
                    interruptedRow(item)
                }
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: coordinator.interruptedTransfers)
        }
    }

    private func interruptedRow(_ item: InterruptedTransferItem) -> some View {
        let percent = Int((item.progress * 100).rounded(.down))
        let direction = item.direction == .incoming
            ? IOSResumeText.t("Eingang", "Incoming")
            : IOSResumeText.t("Ausgang", "Outgoing")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.fileName)
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text("\(percent) %")
                    .font(EcosysFont.captionStrong.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
            }
            ProgressView(value: item.progress)
                .progressViewStyle(.linear)
                .tint(orange)
            Text("\(direction) · \(formatBytes(item.completedBytes)) / \(formatBytes(item.totalBytes))")
                .font(EcosysFont.captionMedium.monospacedDigit())
                .foregroundStyle(EcosysTheme.muted)
            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    coordinator.discardInterruptedTransfer(id: item.id)
                } label: {
                    Text(IOSResumeText.t("Verwerfen", "Discard"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
                .accessibilityLabel(IOSResumeText.t(
                    "\(item.fileName) verwerfen",
                    "Discard \(item.fileName)"
                ))
                Button {
                    EcosysHaptics.tap()
                    coordinator.resumeInterruptedTransfer(id: item.id)
                } label: {
                    Text(IOSResumeText.t("Fortsetzen", "Resume"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: EcosysTheme.innerCorner))
                .accessibilityLabel(IOSResumeText.t(
                    "\(item.fileName) fortsetzen",
                    "Resume \(item.fileName)"
                ))
            }
        }
        .padding(12)
        .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: EcosysTheme.innerCorner, style: .continuous))
    }

    private func header(title: String, symbol: String, tone: EcosysTone) -> some View {
        HStack(spacing: 10) {
            EcosysIconTile(symbol: symbol, tone: tone, size: 38)
            Text(title)
                .font(EcosysFont.headline)
                .foregroundStyle(ink)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Helpers

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }

    private var stateTone: EcosysTone {
        switch coordinator.state {
        case .completed, .authenticated: return .success
        case .failed: return .danger
        case .cancelled, .awaitingSAS: return .warning
        case .connecting, .deviceSelected, .scanning, .claimed, .transferring, .idle: return .accent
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

    private func itemTone(_ state: TransferItemProgress.ItemState) -> EcosysTone {
        switch state {
        case .pending: return .neutral
        case .active: return .accent
        case .completed: return .success
        case .failed: return .danger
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
