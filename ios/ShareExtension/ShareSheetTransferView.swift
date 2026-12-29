import SwiftUI

/// Compact transfer view shown inside the Share Extension ("Filesheet").
/// Adaptive light/dark design, standard materials only (no app-only helpers,
/// no Live Activity, no App Group). Runs the whole transfer in the foreground:
/// device list → SAS (unknown/expired devices) → big „Jetzt teilen“ button →
/// progress with warning.
@MainActor
struct ShareSheetTransferView: View {
    @ObservedObject private var model: ShareSheetTransferModel
    @ObservedObject private var bluetooth: BluetoothManager

    private let ink = EcosysTheme.ink
    private let blue = EcosysTheme.blue
    private let green = EcosysTheme.green
    private let orange = EcosysTheme.orange

    init(model: ShareSheetTransferModel) {
        _model = ObservedObject(wrappedValue: model)
        _bluetooth = ObservedObject(wrappedValue: model.bluetooth)
    }

    var body: some View {
        ZStack {
            background
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    filesCard
                    content
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
        }
        .tint(blue)
        .onChange(of: model.phase) { _, newPhase in
            switch newPhase {
            case .completed:
                EcosysHaptics.success()
            case .failed:
                EcosysHaptics.error()
            case .awaitingSAS, .cancelled:
                EcosysHaptics.warning()
            default:
                break
            }
        }
    }

    // MARK: - Background and header

    private var background: some View {
        LinearGradient(
            colors: EcosysTheme.backgroundGradient,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(blue)
                Text("Ecosys")
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(ink)
                Spacer(minLength: 0)
                if case .transferring = model.phase {
                    Text("\(model.percent) %")
                        .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(blue)
                }
            }
            Text("PRIVAT. DIREKT. DEINS. · FILESHEET-TRANSFER")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(ink.opacity(0.58))
        }
    }

    // MARK: - Files overview

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(model.manifest.items.count == 1 ? "1 DATEI" : "\(model.manifest.items.count) DATEIEN")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(ink.opacity(0.55))
                Spacer(minLength: 0)
                Text(formatBytes(model.totalBytes))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.55))
            }
            ForEach(Array(model.manifest.items.prefix(4)), id: \.id) { item in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(blue)
                    Text(item.fileName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(formatBytes(item.byteCount))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(ink.opacity(0.55))
                }
            }
            if model.manifest.items.count > 4 {
                Text("… und \(model.manifest.items.count - 4) weitere")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ink.opacity(0.55))
            }
            if let item = model.manifest.items.first, model.manifest.items.count == 1 {
                Text("SHA-256 \(item.sha256.prefix(16))…")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(ink.opacity(0.45))
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 18)
    }

    // MARK: - Phases

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .scanning:
            scanningCard
        case .connecting(let name):
            connectingCard(name: name)
        case .awaitingSAS(let code, let deviceName):
            sasCard(code: code, deviceName: deviceName)
        case .ready(let name):
            readyCard(name: name)
        case .transferring:
            progressCard
        case .completed:
            resultCard(
                title: "Transfer abgeschlossen",
                symbol: "checkmark.shield.fill",
                color: green,
                message: model.detailText ?? "Alle Dateien wurden verifiziert übertragen.",
                primaryTitle: "Fertig",
                primaryAction: { model.requestDone() }
            )
        case .failed(let message):
            failedCard(message: message)
        case .cancelled:
            resultCard(
                title: "Transfer abgebrochen",
                symbol: "xmark.circle.fill",
                color: orange,
                message: model.detailText ?? "Es wurde keine Datei als erfolgreich übertragen markiert.",
                primaryTitle: "Schließen",
                primaryAction: { model.requestDone() }
            )
        }
    }

    private var scanningCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: bluetooth.isReady ? "dot.radiowaves.left.and.right" : "bluetooth.slash")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(bluetooth.isReady ? blue : orange)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bluetooth.isReady ? "Gerät auswählen" : "Bluetooth nicht bereit")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(bluetooth.isReady
                         ? "Wähle das Ecosys-Gerät in der Nähe aus. Der Sicherheitscode erscheint nur bei neuen oder länger nicht bestätigten Geräten."
                         : "Aktiviere Bluetooth, damit Ecosys das andere Gerät finden kann.")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !bluetooth.status.isEmpty {
                Text(bluetooth.status)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(ink.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if bluetooth.devices.isEmpty {
                Text(bluetooth.isScanning
                     ? "Suche nach Ecosys-Geräten in der Nähe… Öffne Ecosys auf dem anderen Gerät."
                     : (bluetooth.isReady ? "Noch kein Ecosys-Gerät gefunden. Tippe auf „Erneut suchen“." : "Erlaube Bluetooth in den Einstellungen oder aktiviere es."))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 8) {
                    ForEach(bluetooth.devices) { device in
                        Button {
                            EcosysHaptics.tap()
                            model.selectDevice(device)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "iphone.gen3")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(blue)
                                    .frame(width: 38, height: 38)
                                    .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name)
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(ink)
                                        .lineLimit(1)
                                    Text("Ecosys-Gerät in der Nähe")
                                        .font(.system(size: 11))
                                        .foregroundStyle(ink.opacity(0.58))
                                }
                                Spacer(minLength: 0)
                                Text("Auswählen")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .padding(9)
                            .background(EcosysTheme.cardFill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack(spacing: 12) {
                Button {
                    EcosysHaptics.tap()
                    model.rescan()
                } label: {
                    secondaryLabel("Erneut suchen", symbol: "arrow.clockwise")
                }
                .buttonStyle(.plain)
                .foregroundStyle((bluetooth.isReady && !bluetooth.isScanning) ? blue : ink.opacity(0.38))
                .disabled(!bluetooth.isReady || bluetooth.isScanning)

                Spacer(minLength: 0)

                Button {
                    EcosysHaptics.tap()
                    model.requestCancel()
                } label: {
                    Text("Abbrechen")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.red)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private func connectingCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 11) {
                ProgressView()
                    .tint(blue)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Verbinde mit \(name)")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(model.detailText ?? "Sichere Verbindung wird aufgebaut…")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = model.errorMessage, !error.isEmpty {
                infoPill(error, symbol: "exclamationmark.triangle.fill", color: .red)
            }
            Button {
                EcosysHaptics.tap()
                model.requestCancel()
            } label: {
                secondaryLabel("Abbrechen", symbol: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private func sasCard(code: String, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(orange)
                Text("Sicherheitscode vergleichen")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
            }
            Text("Unbekanntes oder länger nicht bestätigtes Gerät. Vergleiche den Code auf beiden Geräten und tippe nur auf „Code stimmt überein“, wenn beide exakt denselben Code anzeigen.")
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.68))
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(.system(size: 32, weight: .bold, design: .monospaced))
                .tracking(3)
                .foregroundStyle(blue)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("Sicherheitscode \(code)")
            VStack(alignment: .leading, spacing: 4) {
                Text("Gerät: \(deviceName)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.6))
                    .lineLimit(1)
                Text("Erst nach der Bestätigung auf beiden Geräten erscheint der Teilen-Knopf.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    model.rejectSAS()
                } label: {
                    Text("Ablehnen")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    EcosysHaptics.tap()
                    model.confirmSAS()
                } label: {
                    Text("Code stimmt überein")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private func readyCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            infoPill(
                "Sicher verbunden mit \(name). Erst wenn du auf „Jetzt teilen“ tippst, startet die Übertragung.",
                symbol: "checkmark.shield.fill",
                color: green
            )
            Button {
                EcosysHaptics.impact(.medium)
                model.share()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 17, weight: .bold))
                    Text("Jetzt teilen")
                        .font(.system(size: 18, weight: .bold))
                    Spacer(minLength: 0)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .bold))
                }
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
            .opacity(bluetooth.canSend ? 1 : 0.5)

            HStack(spacing: 12) {
                Button {
                    EcosysHaptics.tap()
                    model.changeDevice()
                } label: {
                    secondaryLabel("Anderes Gerät wählen", symbol: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.plain)
                .foregroundStyle(blue)

                Spacer(minLength: 0)

                Button {
                    EcosysHaptics.tap()
                    model.requestCancel()
                } label: {
                    Text("Abbrechen")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.red)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            warningBanner("Wichtig: Lass das Filesheet geöffnet, wechsle nicht die App und sperre das Gerät nicht. Sonst bricht die Übertragung ab.")

            HStack(alignment: .center, spacing: 10) {
                Text("Datei wird übertragen")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
                Spacer(minLength: 0)
                Text("\(model.percent) %")
                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(blue)
            }

            ProgressView(value: model.overallProgress)
                .progressViewStyle(.linear)
                .tint(blue)

            HStack {
                Text("\(formatBytes(model.transferredBytes)) von \(formatBytes(model.totalBytes))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(ink.opacity(0.62))
                Spacer(minLength: 0)
            }

            if !model.currentFileName.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "doc.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(blue)
                    Text(model.currentFileName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let detail = model.detailText, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.itemProgress.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.itemProgress) { item in
                        HStack(spacing: 7) {
                            Image(systemName: itemSymbol(item.state))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(itemColor(item.state))
                                .frame(width: 16)
                            Text(item.fileName)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ink.opacity(item.state == .pending ? 0.55 : 0.85))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(itemLabel(item.state))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(itemColor(item.state))
                        }
                    }
                }
                .padding(10)
                .background(EcosysTheme.cardFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }

            Button {
                EcosysHaptics.tap()
                model.requestCancel()
            } label: {
                secondaryLabel("Transfer abbrechen", symbol: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private func failedCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            infoPill(message, symbol: "exclamationmark.triangle.fill", color: .red)
            if let detail = model.detailText, !detail.isEmpty, !message.contains(detail) {
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.canRetry {
                Button {
                    EcosysHaptics.tap()
                    model.retry()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                        Text("Erneut versuchen")
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            Button {
                EcosysHaptics.tap()
                model.requestDone()
            } label: {
                secondaryLabel("Schließen", symbol: "checkmark")
                    .foregroundStyle(ink.opacity(0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    private func resultCard(
        title: String,
        symbol: String,
        color: Color,
        message: String,
        primaryTitle: String,
        primaryAction: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ink)
            }
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                EcosysHaptics.tap()
                primaryAction()
            } label: {
                Text(primaryTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shareCard(cornerRadius: 22)
    }

    // MARK: - Small components

    private func infoPill(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func warningBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(orange)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ink.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(orange.opacity(0.32), lineWidth: 1)
        }
    }

    private func secondaryLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
            Text(title)
                .font(.system(size: 13, weight: .semibold))
        }
        .padding(.vertical, 8)
    }

    private func itemSymbol(_ state: ShareSheetTransferModel.ItemProgress.State) -> String {
        switch state {
        case .pending: return "circle"
        case .active: return "arrow.up.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func itemColor(_ state: ShareSheetTransferModel.ItemProgress.State) -> Color {
        switch state {
        case .pending: return ink.opacity(0.45)
        case .active: return blue
        case .completed: return green
        case .failed: return .red
        }
    }

    private func itemLabel(_ state: ShareSheetTransferModel.ItemProgress.State) -> String {
        switch state {
        case .pending: return "Wartet"
        case .active: return "Läuft"
        case .completed: return "Bestätigt"
        case .failed: return "Fehler"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

private extension View {
    func shareCard(cornerRadius: CGFloat) -> some View {
        self
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(EcosysTheme.glassStroke, lineWidth: 1)
            }
    }
}
