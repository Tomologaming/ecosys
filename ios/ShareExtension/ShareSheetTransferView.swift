import SwiftUI

/// Compact transfer view shown inside the Share Extension ("Filesheet").
/// Adaptive emerald/mint glass design matching the main app, the Windows client
/// and the Android app. Standard materials only (no app-only helpers, no Live
/// Activity, no App Group). Runs the whole transfer in the foreground:
/// device list → SAS (unknown/expired devices) → big „Jetzt teilen“ button →
/// progress with warning.
@MainActor
struct ShareSheetTransferView: View {
    @ObservedObject private var model: ShareSheetTransferModel
    @ObservedObject private var bluetooth: BluetoothManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let ink = EcosysTheme.ink
    private let accent = EcosysTheme.accent

    init(model: ShareSheetTransferModel) {
        _model = ObservedObject(wrappedValue: model)
        _bluetooth = ObservedObject(wrappedValue: model.bluetooth)
    }

    var body: some View {
        ZStack {
            background
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    filesCard
                    content
                }
                .padding(.horizontal, EcosysTheme.screenPadding)
                .padding(.top, 16)
                .padding(.bottom, 28)
            }
        }
        .tint(accent)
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
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: model.phase)
    }

    // MARK: - Background and header

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: EcosysTheme.backgroundGradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(EcosysTheme.accentStrong.opacity(0.18))
                .frame(width: 260, height: 260)
                .blur(radius: 70)
                .offset(x: 140, y: -260)
            Circle()
                .fill(EcosysTheme.teal.opacity(0.14))
                .frame(width: 240, height: 240)
                .blur(radius: 70)
                .offset(x: -150, y: 220)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 46, height: 46)
                .background(
                    Color(uiColor: EcosysTheme.accentSurfaceColor),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ecosys")
                    .font(EcosysFont.title)
                    .foregroundStyle(ink)
                Text("PRIVAT. DIREKT. DEINS. · FILESHEET-TRANSFER")
                    .font(EcosysFont.section)
                    .tracking(1.2)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if case .transferring = model.phase {
                Text("\(model.percent) %")
                    .font(EcosysFont.headline.monospacedDigit())
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        Color(uiColor: EcosysTheme.accentSurfaceColor),
                        in: Capsule()
                    )
                    .accessibilityLabel("Fortschritt \(model.percent) Prozent")
            }
        }
    }

    // MARK: - Files overview

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.manifest.items.count == 1 ? "1 DATEI" : "\(model.manifest.items.count) DATEIEN")
                    .font(EcosysFont.section)
                    .tracking(1.2)
                    .foregroundStyle(EcosysTheme.muted)
                Spacer(minLength: 0)
                Text(formatBytes(model.totalBytes))
                    .font(EcosysFont.captionStrong.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
            }
            ForEach(Array(model.manifest.items.prefix(4)), id: \.id) { item in
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(item.fileName)
                        .font(EcosysFont.bodyMedium)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(formatBytes(item.byteCount))
                        .font(EcosysFont.caption.monospacedDigit())
                        .foregroundStyle(EcosysTheme.muted)
                }
                .accessibilityElement(children: .combine)
            }
            if model.manifest.items.count > 4 {
                Text("… und \(model.manifest.items.count - 4) weitere")
                    .font(EcosysFont.captionMedium)
                    .foregroundStyle(EcosysTheme.muted)
            }
            if let item = model.manifest.items.first, model.manifest.items.count == 1 {
                Text("SHA-256 \(item.sha256.prefix(16))…")
                    .font(EcosysFont.monoSmall)
                    .foregroundStyle(EcosysTheme.faint)
                    .textSelection(.enabled)
            }
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 18)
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
                tone: .success,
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
                tone: .warning,
                message: model.detailText ?? "Es wurde keine Datei als erfolgreich übertragen markiert.",
                primaryTitle: "Schließen",
                primaryAction: { model.requestDone() }
            )
        }
    }

    private var scanningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                EcosysIconTile(
                    symbol: model.selectedRoute?.symbol ?? "point.3.connected.trianglepath.dotted",
                    tone: .accent,
                    size: 42
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("Gerät auswählen")
                        .font(EcosysFont.headline)
                        .foregroundStyle(ink)
                    Text("Wähle zuerst den Weg: Bluetooth oder Netzwerk. Ecosys sucht nur über den gewählten Weg und zeigt nur die darüber gefundenen Geräte. Der Sicherheitscode erscheint nur bei neuen oder länger nicht bestätigten Geräten.")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Explicit, side-by-side path buttons. Each starts only its own
            // search and filters the device list to that path.
            HStack(spacing: 10) {
                routeButton(.bluetooth)
                routeButton(.network)
            }

            if let route = model.selectedRoute {
                if !bluetooth.status.isEmpty {
                    Text(bluetooth.status)
                        .font(EcosysFont.monoSmall)
                        .foregroundStyle(EcosysTheme.faint)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let routeDevices = bluetooth.devices(for: route)
                if routeDevices.isEmpty {
                    Text(bluetooth.isScanning(route)
                         ? "Suche über \(route.title) nach Ecosys-Geräten… Öffne Ecosys auf dem anderen Gerät."
                         : (route == .bluetooth
                            ? "Noch kein Ecosys-Gerät über Bluetooth gefunden. Prüfe Bluetooth und tippe auf „Erneut suchen“."
                            : "Noch kein Ecosys-Gerät im Netzwerk gefunden. Prüfe WLAN, lokalen Netzwerkzugriff und tippe auf „Erneut suchen“."))
                        .font(EcosysFont.footnoteMedium)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 2)
                } else {
                    Text("Über \(route.title) gefunden")
                        .font(EcosysFont.section)
                        .tracking(1.0)
                        .foregroundStyle(EcosysTheme.muted)
                    VStack(spacing: 8) {
                        ForEach(routeDevices) { device in
                            Button {
                                EcosysHaptics.tap()
                                model.selectDevice(device)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: device.icon)
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(accent)
                                        .frame(width: 40, height: 40)
                                        .background(
                                            Color(uiColor: EcosysTheme.accentSurfaceColor),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(device.name)
                                            .font(EcosysFont.bodyStrong)
                                            .foregroundStyle(ink)
                                            .lineLimit(1)
                                        Text(device.detail)
                                            .font(EcosysFont.caption)
                                            .foregroundStyle(EcosysTheme.muted)
                                    }
                                    Spacer(minLength: 0)
                                    Text("Auswählen")
                                        .font(EcosysFont.captionStrong)
                                        .foregroundStyle(EcosysTheme.onAccent)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                        .background(
                                            LinearGradient(
                                                colors: EcosysTheme.primaryButtonGradient,
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                }
                                .padding(9)
                                .background(
                                    Color(uiColor: EcosysTheme.cardFillColor),
                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                                        .strokeBorder(EcosysTheme.line, lineWidth: 1)
                                }
                                .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Wählt \(device.name) als Zielgerät über \(route.title) aus.")
                        }
                    }
                }
            } else {
                Text("Tippe auf „Bluetooth“ oder „Netzwerk“, um die Suche über genau diesen Weg zu starten.")
                    .font(EcosysFont.footnoteMedium)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    model.rescan()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise")
                            .accessibilityHidden(true)
                        Text("Erneut suchen")
                    }
                }
                .buttonStyle(EcosysSecondaryButtonStyle(fillsWidth: false))
                .disabled(model.selectedRoute.map { bluetooth.isScanning($0) } ?? true)

                Spacer(minLength: 0)

                Button {
                    EcosysHaptics.tap()
                    model.requestCancel()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill")
                            .accessibilityHidden(true)
                        Text("Abbrechen")
                    }
                }
                .buttonStyle(EcosysDestructiveButtonStyle(fillsWidth: false))
            }
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    @ViewBuilder
    private func routeButton(_ route: EcosysSearchRoute) -> some View {
        let selected = model.selectedRoute == route
        let scanning = bluetooth.isScanning(route)
        if selected {
            Button {
                EcosysHaptics.tap()
                model.chooseRoute(route)
            } label: {
                routeButtonLabel(route, scanning: scanning)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.primaryButtonGradient, cornerRadius: 14))
            .accessibilityLabel("Senden über \(route.title), ausgewählt")
            .accessibilityHint("Sucht nur über \(route.title) nach Geräten.")
        } else {
            Button {
                EcosysHaptics.tap()
                model.chooseRoute(route)
            } label: {
                routeButtonLabel(route, scanning: scanning)
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 14, foreground: accent))
            .accessibilityLabel("Senden über \(route.title)")
            .accessibilityHint("Wählt \(route.title) als Sendeweg und sucht nur darüber nach Geräten.")
        }
    }

    private func routeButtonLabel(_ route: EcosysSearchRoute, scanning: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: scanning ? "dot.radiowaves.left.and.right" : route.symbol)
                .accessibilityHidden(true)
            Text(route.title)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func connectingCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                EcosysIconTile(symbol: "lock.rotation", tone: .accent, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Verbinde mit \(name)")
                        .font(EcosysFont.headline)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    Text(model.detailText ?? "Sichere Verbindung wird aufgebaut…")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                ProgressView()
                    .tint(accent)
            }
            if let error = model.errorMessage, !error.isEmpty {
                EcosysBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .danger)
            }
            Button {
                EcosysHaptics.tap()
                model.requestCancel()
            } label: {
                secondaryActionLabel("Abbrechen", symbol: "xmark.circle.fill")
            }
            .buttonStyle(EcosysDestructiveButtonStyle())
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
        .accessibilityElement(children: .contain)
    }

    private func sasCard(code: String, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                EcosysIconTile(symbol: "lock.shield.fill", tone: .warning, size: 42)
                Text("Sicherheitscode vergleichen")
                    .font(EcosysFont.headline)
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Unbekanntes oder länger nicht bestätigtes Gerät. Vergleiche den Code auf beiden Geräten und tippe nur auf „Code stimmt überein“, wenn beide exakt denselben Code anzeigen.")
                .font(EcosysFont.footnote)
                .foregroundStyle(EcosysTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text(code)
                .font(EcosysFont.code)
                .tracking(3)
                .foregroundStyle(accent)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    Color(uiColor: EcosysTheme.accentSurfaceColor),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                }
                .accessibilityLabel("Sicherheitscode \(code)")
            VStack(alignment: .leading, spacing: 4) {
                Text("Gerät: \(deviceName)")
                    .font(EcosysFont.captionStrong)
                    .foregroundStyle(EcosysTheme.muted)
                    .lineLimit(1)
                Text("Erst nach der Bestätigung auf beiden Geräten erscheint der Teilen-Knopf.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    model.rejectSAS()
                } label: {
                    Text("Ablehnen")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: 14))

                Button {
                    EcosysHaptics.tap()
                    model.confirmSAS()
                } label: {
                    Text("Code stimmt überein")
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.primaryButtonGradient, cornerRadius: 14))
            }
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private func readyCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysBanner(
                text: "Sicher verbunden mit \(name). Erst wenn du auf „Jetzt teilen“ tippst, startet die Übertragung.",
                symbol: "checkmark.shield.fill",
                tone: .success
            )
            Button {
                EcosysHaptics.impact(.medium)
                model.share()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperplane.fill")
                        .accessibilityHidden(true)
                    Text("Jetzt teilen")
                    Spacer(minLength: 0)
                    Image(systemName: "lock.fill")
                        .font(EcosysFont.captionStrong)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.sendButtonGradient, cornerRadius: 18))
            .disabled(!bluetooth.canSend)
            .accessibilityHint("Startet die verschlüsselte Dateiübertragung an das ausgewählte Gerät.")

            HStack(spacing: 10) {
                Button {
                    EcosysHaptics.tap()
                    model.changeDevice()
                } label: {
                    secondaryActionLabel("Anderes Gerät wählen", symbol: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(EcosysSecondaryButtonStyle(fillsWidth: false))

                Spacer(minLength: 0)

                Button {
                    EcosysHaptics.tap()
                    model.requestCancel()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "xmark.circle.fill")
                            .accessibilityHidden(true)
                        Text("Abbrechen")
                    }
                }
                .buttonStyle(EcosysDestructiveButtonStyle(fillsWidth: false))
            }
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysBanner(
                text: "Wichtig: Lass das Filesheet geöffnet, wechsle nicht die App und sperre das Gerät nicht. Sonst bricht die Übertragung ab.",
                symbol: "exclamationmark.triangle.fill",
                tone: .warning
            )

            HStack(alignment: .center, spacing: 10) {
                Text("Datei wird übertragen")
                    .font(EcosysFont.headline)
                    .foregroundStyle(ink)
                Spacer(minLength: 0)
                Text("\(model.percent) %")
                    .font(EcosysFont.headline.monospacedDigit())
                    .foregroundStyle(accent)
                    .contentTransition(.numericText())
            }

            ProgressView(value: model.overallProgress)
                .progressViewStyle(.linear)
                .tint(accent)
                .animation(reduceMotion ? nil : .linear(duration: 0.25), value: model.overallProgress)

            HStack {
                Text("\(formatBytes(model.transferredBytes)) von \(formatBytes(model.totalBytes))")
                    .font(EcosysFont.captionMedium.monospacedDigit())
                    .foregroundStyle(EcosysTheme.muted)
                Spacer(minLength: 0)
            }

            if !model.currentFileName.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "doc.fill")
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(model.currentFileName)
                        .font(EcosysFont.bodyStrong)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let detail = model.detailText, !detail.isEmpty {
                Text(detail)
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.itemProgress.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.itemProgress) { item in
                        HStack(spacing: 7) {
                            Image(systemName: itemSymbol(item.state))
                                .font(EcosysFont.captionStrong)
                                .foregroundStyle(itemColor(item.state))
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text(item.fileName)
                                .font(EcosysFont.captionMedium)
                                .foregroundStyle(ink.opacity(item.state == .pending ? 0.6 : 0.92))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(itemLabel(item.state))
                                .font(EcosysFont.captionStrong)
                                .foregroundStyle(itemColor(item.state))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(11)
                .background(
                    Color(uiColor: EcosysTheme.cardFillColor),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
            }

            Button {
                EcosysHaptics.tap()
                model.requestCancel()
            } label: {
                secondaryActionLabel("Transfer abbrechen", symbol: "xmark.circle.fill")
            }
            .buttonStyle(EcosysDestructiveButtonStyle())
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private func failedCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysBanner(text: message, symbol: "exclamationmark.triangle.fill", tone: .danger)
            if let detail = model.detailText, !detail.isEmpty, !message.contains(detail) {
                Text(detail)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.canRetry {
                Button {
                    EcosysHaptics.tap()
                    model.retry()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.clockwise")
                            .accessibilityHidden(true)
                        Text("Erneut versuchen")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.primaryButtonGradient, cornerRadius: 16))
            }
            Button {
                EcosysHaptics.tap()
                model.requestDone()
            } label: {
                secondaryActionLabel("Schließen", symbol: "checkmark")
            }
            .buttonStyle(EcosysSecondaryButtonStyle(foreground: EcosysTheme.ink.opacity(0.85)))
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    private func resultCard(
        title: String,
        symbol: String,
        tone: EcosysTone,
        message: String,
        primaryTitle: String,
        primaryAction: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                EcosysIconTile(symbol: symbol, tone: tone, size: 42)
                Text(title)
                    .font(EcosysFont.headline)
                    .foregroundStyle(ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(message)
                .font(EcosysFont.footnoteMedium)
                .foregroundStyle(EcosysTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                EcosysHaptics.tap()
                primaryAction()
            } label: {
                Text(primaryTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.primaryButtonGradient, cornerRadius: 16))
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 22)
    }

    // MARK: - Small components

    private func secondaryActionLabel(_ title: String, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        case .pending: return EcosysTheme.faint
        case .active: return accent
        case .completed: return EcosysTheme.success
        case .failed: return EcosysTheme.danger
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
