import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
struct ContentView: View {
    @StateObject private var bluetooth: BluetoothManager
    @StateObject private var transferCoordinator: ShareTransferCoordinator
    @StateObject private var clipboard: ClipboardCoordinator
    @StateObject private var noiseCore = IOSNoiseCoreStatus()
    @StateObject private var nfc = NfcCoordinator()
    @State private var draftMessage = ""
    @State private var isFileImporterPresented = false
    @State private var fileSelectionError: String?
    @State private var pendingOpenURLs: [URL] = []
    @State private var openURLBatchTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let manager = BluetoothManager()
        _bluetooth = StateObject(wrappedValue: manager)
        _transferCoordinator = StateObject(wrappedValue: ShareTransferCoordinator(bluetooth: manager))
        _clipboard = StateObject(wrappedValue: ClipboardCoordinator(bluetooth: manager))
    }

    private let ink = EcosysTheme.ink
    private let blue = EcosysTheme.blue
    private let green = EcosysTheme.green

    var body: some View {
        ZStack {
            background

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    hero
                    statusCard
                    TransferView(coordinator: transferCoordinator, bluetooth: bluetooth)
                    fileSendSection
                    clipboardSection
                    securityCard
                    deviceCard
                    if !transferCoordinator.isTransferFlowActive {
                        nearbySection
                    }
                    testSection
                    knownPeersSection
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 30)
            }
        }
        .tint(blue)
        .onAppear {
            transferCoordinator.handleScenePhaseActive()
            clipboard.setActive(true)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                transferCoordinator.handleScenePhaseActive()
                clipboard.setActive(true)
            } else {
                clipboard.setActive(false)
            }
        }
        .onOpenURL(perform: handleOpenURL)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.data, .content],
            allowsMultipleSelection: true,
            onCompletion: handleFileSelection
        )
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                nfc.cancel()
            }
        }
        .onDisappear {
            nfc.cancel()
        }
        .overlay { pairingOverlay }
    }

    // MARK: - Encrypted text clipboard

    private var clipboardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("ZWISCHENABLAGE")

            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { clipboard.isSharingEnabled },
                    set: { clipboard.setSharing($0) }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Zwischenablage teilen")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ink)
                        Text("Nur Text · verschlüsselt · nur für dieses gekoppelte Gerät")
                            .font(.system(size: 11))
                            .foregroundStyle(ink.opacity(0.58))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(blue)
                .disabled(!clipboard.canConfigureSharing)
                .opacity(clipboard.canConfigureSharing ? 1 : 0.6)
                .accessibilityHint("Erlaubt das Teilen der Text-Zwischenablage mit dem aktuell authentifizierten gekoppelten Gerät.")

                Text(clipboard.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(ink.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    tapHaptic()
                    clipboard.sendNow()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard")
                        Text("Jetzt senden")
                        Spacer()
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(15)
                    .frame(maxWidth: .infinity)
                    .background(
                        LinearGradient(
                            colors: clipboard.canSendNow
                                ? EcosysTheme.sendButtonGradient
                                : EcosysTheme.disabledButtonGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!clipboard.canSendNow)
                .opacity(clipboard.canSendNow ? 1 : 0.55)
                .accessibilityHint("Sendet die aktuelle Text-Zwischenablage verschlüsselt an das gekoppelte Gerät.")

                if let event = clipboard.eventText {
                    Text(event)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ink.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let error = clipboard.errorText {
                    Text(error)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Automatisch nur, solange Ecosys aktiv ist. iOS kann beim Lesen der Zwischenablage eine Einfüge-Bestätigung anzeigen.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .liquidGlass(cornerRadius: 22)
        }
    }

    // MARK: - In-app file selection

    private var isFileSendBusy: Bool {
        transferCoordinator.isTransferFlowActive || transferCoordinator.isPreparingFiles
    }

    private var fileSendSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("DATEIEN SENDEN")

            VStack(alignment: .leading, spacing: 12) {
                Text("Wähle Dateien aus „Dateien“ (Auf meinem iPhone, iCloud Drive oder andere Orte) oder teile eine Datei in einer anderen App über „Teilen“ → „Ecosys“ („Öffnen in“). Ecosys prüft Größe und SHA-256 und überträgt sie verschlüsselt per Bluetooth.")
                    .font(.system(size: 13))
                    .foregroundStyle(ink.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    tapHaptic()
                    fileSelectionError = nil
                    isFileImporterPresented = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill.badge.plus")
                        Text("Dateien auswählen")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(17)
                    .frame(maxWidth: .infinity)
                    .background(
                        LinearGradient(
                            colors: isFileSendBusy
                                ? EcosysTheme.disabledButtonGradient
                                : EcosysTheme.primaryButtonGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(isFileSendBusy)
                .opacity(isFileSendBusy ? 0.6 : 1)
                .accessibilityHint("Öffnet die Dateiauswahl. Die Dateien werden nur verschlüsselt per Bluetooth übertragen.")

                if transferCoordinator.isPreparingFiles {
                    HStack(spacing: 9) {
                        ProgressView().tint(blue)
                        Text("Dateien werden geprüft und vorbereitet…")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ink.opacity(0.7))
                    }
                }

                if let message = fileSelectionError ?? transferCoordinator.prepareError {
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    tapHaptic()
                    guard let localFingerprint = bluetooth.localNoiseFingerprint else {
                        nfc.showError("NFC ist nicht verfügbar: Die lokale Geräte-ID konnte nicht geladen werden.")
                        return
                    }
                    if let code = bluetooth.pendingPairingCode, let digits = NfcToken.normalizedSAS(code) {
                        // A pairing is waiting for the SAS comparison: confirm it
                        // by NFC so the file flow can continue.
                        nfc.scanForPairing(sasDigits: digits, localFingerprint: localFingerprint) {
                            guard bluetooth.pendingPairingCode != nil else { return }
                            bluetooth.confirmPairing()
                        }
                    } else {
                        nfc.scanForSend(localFingerprint: localFingerprint) {
                            if case .authenticated = transferCoordinator.state {
                                transferCoordinator.beginTransferFromUser()
                                nfc.setStatus("NFC bestätigt – Übertragung wird gestartet.")
                            } else {
                                nfc.setStatus("NFC bestätigt – wähle ein Gerät und tippe dann auf „Jetzt teilen“.")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "wave.3.right.circle.fill")
                        Text(nfc.isScanning ? "NFC aktiv – Geräte aneinanderhalten…" : "Mit NFC senden")
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink)
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .liquidGlass(cornerRadius: 18)
                }
                .buttonStyle(.plain)
                .disabled(nfc.isScanning)
                .opacity(nfc.isScanning ? 0.65 : 1)
                .accessibilityLabel("Mit NFC senden")
                .accessibilityHint("Startet die Übertragung per NFC-Berührung. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein. Die Datei läuft danach über den vorhandenen sicheren Transport.")
                if let error = nfc.errorMessage {
                    Text(error)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let status = nfc.statusMessage {
                    Text(status)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(blue)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("NFC ist auf dem iPhone nur ein Leser: Das andere Gerät muss ein Android-Telefon mit NFC-Modus sein. Im iOS-Share-Sheet ist NFC nicht verfügbar; NFC startet hier in der App.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)

                Text(transferCoordinator.isTransferFlowActive
                     ? "Während einer laufenden Übertragung ist die Dateiauswahl gesperrt."
                     : "Danach wählst du das Zielgerät. Bei einem neuen Gerät wird der Sicherheitscode auf beiden Geräten verglichen; erst mit „Jetzt teilen“ startet die Übertragung.")
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .liquidGlass(cornerRadius: 22)
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            fileSelectionError = nil
            tapHaptic()
            transferCoordinator.prepareInAppFiles(urls)
        case .failure(let error):
            let nsError = error as NSError
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) || error is CancellationError {
                return
            }
            fileSelectionError = error.localizedDescription
        }
    }

    // MARK: - Files opened from other apps

    /// Handles files sent to Ecosys through the system Share Sheet app row
    /// („Teilen“ → „Ecosys“) or „Öffnen in“ (document types in Info.plist).
    /// iOS can deliver one URL per call for a multi-file selection, so URLs
    /// arriving in quick succession are briefly collected and then staged as
    /// one job through the same validation and outbox path as the file picker.
    private func handleOpenURL(_ url: URL) {
        guard url.isFileURL else { return }
        pendingOpenURLs.append(url)
        openURLBatchTask?.cancel()
        openURLBatchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            let urls = pendingOpenURLs
            pendingOpenURLs = []
            openURLBatchTask = nil
            guard !urls.isEmpty else { return }
            fileSelectionError = nil
            guard !isFileSendBusy else {
                fileSelectionError = "Es läuft bereits eine Übertragung. Bitte schließe sie zuerst ab."
                return
            }
            transferCoordinator.prepareInAppFiles(urls)
        }
    }

    private var background: some View {
        ZStack {
            LinearGradient(
                colors: EcosysTheme.backgroundGradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(blue.opacity(0.15))
                .frame(width: 250, height: 250)
                .blur(radius: 55)
                .offset(x: 150, y: -300)
            Circle()
                .fill(green.opacity(0.13))
                .frame(width: 240, height: 240)
                .blur(radius: 60)
                .offset(x: -150, y: 170)
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ecosys")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .tracking(-1.2)
                    Text("PRIVAT. DIREKT. DEINS.")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .tracking(2.1)
                        .foregroundStyle(ink.opacity(0.62))
                }
                Spacer()
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(blue)
                    .frame(width: 54, height: 54)
                    .liquidGlass(cornerRadius: 18)
                    .accessibilityHidden(true)
            }

            Text("Deine Geräte, direkt verbunden.")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(ink.opacity(0.78))
        }
        .foregroundStyle(ink)
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: 28)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ecosys. Deine Geräte, direkt verbunden. Ohne Cloud.")
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.16))
                    .frame(width: 42, height: 42)
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ink)
                Text(bluetooth.status)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: bluetooth.isReady ? "checkmark.circle.fill" : "wave.3.right")
                .font(.system(size: 20))
                .foregroundStyle(statusColor)
                .accessibilityHidden(true)
        }
        .padding(16)
        .liquidGlass(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    private var securityCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((noiseCore.isReady ? green : Color.orange).opacity(0.16))
                    .frame(width: 42, height: 42)
                Image(systemName: noiseCore.isReady ? "lock.shield.fill" : "exclamationmark.shield.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(noiseCore.isReady ? green : Color.orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(noiseCore.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                Text(noiseCore.detail)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .liquidGlass(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 13) {
            sectionLabel("DIESES GERÄT")

            HStack(spacing: 13) {
                Image(systemName: "iphone.gen3")
                    .font(.system(size: 25, weight: .medium))
                    .foregroundStyle(blue)
                    .frame(width: 52, height: 52)
                    .liquidGlass(cornerRadius: 17)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(UIDevice.current.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(ink)
                    Text("iPhone · Ecosys")
                        .font(.system(size: 13))
                        .foregroundStyle(ink.opacity(0.60))
                }
                Spacer()
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(green)
                    .font(.system(size: 18))
                    .accessibilityLabel("Bereit")
            }
            .padding(16)
            .liquidGlass(cornerRadius: 22)
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("GERÄTE IN DER NÄHE")

            if bluetooth.devices.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: bluetooth.isScanning ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(blue)
                        .symbolEffect(.pulse, isActive: bluetooth.isScanning)
                        .accessibilityHidden(true)
                    Text(bluetooth.isScanning ? "Suche läuft…" : "Noch keine Geräte gefunden")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ink)
                    Text("Starte eine Suche und öffne Ecosys auf dem anderen Gerät.")
                        .font(.system(size: 13))
                        .foregroundStyle(ink.opacity(0.62))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(.horizontal, 16)
                .liquidGlass(cornerRadius: 22)
            } else {
                ForEach(bluetooth.devices) { device in
                    HStack(spacing: 12) {
                        Image(systemName: device.icon)
                            .font(.system(size: 20))
                            .foregroundStyle(blue)
                            .frame(width: 44, height: 44)
                            .liquidGlass(cornerRadius: 14)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(device.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ink)
                            Text(bluetooth.connectedName == device.name ? "Verbunden" : device.detail)
                                .font(.system(size: 12))
                                .foregroundStyle(bluetooth.connectedName == device.name ? green : ink.opacity(0.62))
                        }
                        Spacer(minLength: 4)
                        Button {
                            tapHaptic()
                            bluetooth.connect(to: device)
                        } label: {
                            Text(bluetooth.connectedName == device.name ? "Trennen" : "Verbinden")
                                .font(.system(size: 13, weight: .semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .liquidGlass(cornerRadius: 15)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(blue)
                        .accessibilityHint(bluetooth.connectedName == device.name
                            ? "Trennt die bestehende Verbindung."
                            : "Baut eine Verbindung zu \(device.name) auf (WLAN oder Bluetooth).")
                    }
                    .padding(13)
                    .liquidGlass(cornerRadius: 22)
                }
            }

            Button {
                tapHaptic()
                bluetooth.scan()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: bluetooth.isScanning ? "dot.radiowaves.left.and.right" : "magnifyingglass")
                    Text(bluetooth.isScanning ? "Suche läuft…" : "Geräte suchen")
                }
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .liquidGlass(cornerRadius: 19)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ink)
            .disabled(bluetooth.isScanning)
            .opacity(bluetooth.isScanning ? 0.72 : 1)
            .accessibilityHint("Sucht zehn Sekunden lang nach Ecosys-Geräten in der Nähe.")
        }
    }

    /// Modal-looking SAS prompt shown above every screen so the code cannot be
    /// missed while the user has to confirm or reject the pairing.
    @ViewBuilder
    private var pairingOverlay: some View {
        if let code = bluetooth.pendingPairingCode, !transferCoordinator.isTransferFlowActive {
            ZStack {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(blue)
                        Text("Sicherheitscode vergleichen")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(ink)
                    }
                    Text("Öffne Ecosys auf dem anderen Gerät. Beide Geräte müssen denselben Code anzeigen und ihn bestätigen. Erst dann wird die Verbindung hergestellt.")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(code)
                        .font(.system(size: 38, weight: .bold, design: .monospaced))
                        .tracking(3)
                        .foregroundStyle(blue)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityLabel("Sicherheitscode \(code)")
                    Text("Bestätige nur, wenn du die Verbindung selbst auf dem anderen Gerät gestartet hast. Stimmt der Code nicht überein oder lehnst du ab, wird die Verbindung sofort beendet.")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            tapHaptic()
                            bluetooth.rejectPairing()
                        } label: {
                            Text("Ablehnen")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        Button {
                            tapHaptic()
                            bluetooth.confirmPairing()
                        } label: {
                            Text("Code stimmt überein")
                                .font(.system(size: 14, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(EcosysTheme.primaryButtonSolid, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button {
                            tapHaptic()
                            guard let context = bluetooth.nfcPairingContext else {
                                nfc.showError("NFC-Kontext nicht verfügbar. Bitte erneut verbinden.")
                                return
                            }
                            nfc.scanForPairing(
                                sasDigits: context.sasDigits,
                                localFingerprint: context.localFingerprint
                            ) {
                                guard bluetooth.pendingPairingCode != nil else { return }
                                bluetooth.confirmPairing()
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "wave.3.right.circle.fill")
                                Text(nfc.isScanning ? "NFC aktiv – Geräte aneinanderhalten…" : "Mit NFC authentifizieren")
                                Spacer(minLength: 0)
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 12, weight: .bold))
                            }
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 13)
                            .frame(maxWidth: .infinity)
                            .background(EcosysTheme.cardFillStrong, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(nfc.isScanning)
                        .opacity(nfc.isScanning ? 0.65 : 1)
                        .accessibilityLabel("Mit NFC authentifizieren")
                        .accessibilityHint("Bestätigt diesen Sicherheitscode per NFC. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein.")
                        if let error = nfc.errorMessage {
                            Text(error)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let status = nfc.statusMessage {
                            Text(status)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(blue)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("NFC auf dem iPhone liest nur. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein; iOS-Geräte können kein NFC-Tag emulieren.")
                            .font(.system(size: 11))
                            .foregroundStyle(ink.opacity(0.55))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
                .frame(maxWidth: 420)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(EcosysTheme.glassStroke, lineWidth: 1)
                }
                .padding(24)
            }
            .transition(.opacity)
            .zIndex(10)
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("SICHERE TEXTNACHRICHT")

            TextField("Nachricht eingeben …", text: $draftMessage, axis: .vertical)
                .lineLimit(2...5)
                .padding(14)
                .liquidGlass(cornerRadius: 16)
                .accessibilityLabel("Sichere Textnachricht")

            Button {
                tapHaptic()
                bluetooth.sendText(draftMessage)
                draftMessage = ""
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperplane.fill")
                    Text("Verschlüsselt senden")
                    Spacer()
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .bold))
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(17)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: bluetooth.canSend
                            ? EcosysTheme.sendButtonGradient
                            : EcosysTheme.disabledButtonGradient,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!bluetooth.canSend || draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(bluetooth.canSend ? 1 : 0.55)
            .accessibilityHint("Wird ausschließlich über den authentifizierten, verschlüsselten Noise-Kanal gesendet.")

            Text(bluetooth.canSend
                 ? "Nachrichten werden verschlüsselt übertragen. Die Zustellung wird vom Gegenüber bestätigt."
                 : "Erst nach erfolgreicher Noise-XX-Authentifizierung und Freigabe des verschlüsselten Datenkanals möglich.")
                .font(.system(size: 12))
                .foregroundStyle(ink.opacity(0.58))
                .padding(.leading, 3)

            if let lastMessage = bluetooth.lastMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "text.bubble.fill")
                        .foregroundStyle(blue)
                        .accessibilityHidden(true)
                    Text(lastMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(ink.opacity(0.82))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(15)
                .liquidGlass(cornerRadius: 18)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.snappy(duration: 0.25), value: bluetooth.lastMessage)
    }

    private var knownPeersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionLabel("BEKANNTE GERÄTE")

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Frühere Verbindungen")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ink)
                    Spacer(minLength: 0)
                    if !bluetooth.knownPeers.isEmpty {
                        Text("\(bluetooth.knownPeers.count)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ink.opacity(0.55))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .liquidGlass(cornerRadius: 10)
                            .accessibilityLabel("\(bluetooth.knownPeers.count) bekannte Geräte")
                    }
                }

                if bluetooth.knownPeers.isEmpty {
                    Text("Noch keine Geräte bekannt. Ein Eintrag entsteht erst nach sicherer Kopplung.")
                        .font(.system(size: 12))
                        .foregroundStyle(ink.opacity(0.62))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(bluetooth.knownPeers) { peer in
                        knownPeerRow(peer)
                    }

                    if unconfirmedPeerCount > 0 {
                        Button {
                            tapHaptic()
                            bluetooth.clearPeerHistory()
                        } label: {
                            Text("Verlauf leeren")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .liquidGlass(cornerRadius: 15)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(ink)
                        .accessibilityHint("Entfernt Geräte, die du nicht bestätigt hast. Bestätigte Geräte bleiben im Verlauf.")
                    }
                }
            }
            .padding(16)
            .liquidGlass(cornerRadius: 22)

            Text("Eine lokale Freigabe ist keine kryptografische Geräteidentität. Sichere Kopplung wird noch integriert.")
                .font(.system(size: 11))
                .foregroundStyle(ink.opacity(0.55))
                .padding(.leading, 3)
        }
    }

    private func knownPeerRow(_ peer: KnownPeer) -> some View {
        HStack(spacing: 12) {
            Image(systemName: peer.trusted ? "checkmark.seal.fill" : "person.crop.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(peer.trusted ? green : ink.opacity(0.5))
                .frame(width: 38, height: 38)
                .liquidGlass(cornerRadius: 13)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(peer.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ink)
                Text(peerDetail(peer))
                    .font(.system(size: 11))
                    .foregroundStyle(ink.opacity(0.6))
            }

            Spacer(minLength: 4)

            Button {
                tapHaptic()
                bluetooth.setTrusted(peer.id, !peer.trusted)
            } label: {
                Text(peer.trusted ? "Freigabe entziehen" : "Lokal freigeben")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .liquidGlass(cornerRadius: 14)
            }
            .buttonStyle(.plain)
            .foregroundStyle(peer.trusted ? ink.opacity(0.75) : blue)
            .accessibilityHint(peer.trusted
                ? "Nimmt die lokale Freigabe für \(peer.name) zurück."
                : "Merkt sich \(peer.name) als lokal freigegeben. Das ist keine kryptografische Bestätigung.")
        }
        .padding(12)
        .liquidGlass(cornerRadius: 18)
    }

    private func peerDetail(_ peer: KnownPeer) -> String {
        var parts = [
            peer.platform,
            "zuletzt \(KnownPeers.describeLastSeen(now: KnownPeers.now(), lastSeen: peer.lastSeen))"
        ]
        if peer.trusted { parts.append("lokal freigegeben, nicht kryptografisch") }
        return parts.joined(separator: " · ")
    }

    private var unconfirmedPeerCount: Int {
        bluetooth.knownPeers.filter { !$0.trusted }.count
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield")
            Text("Gerät zu Gerät. Kein Cloud-Konto nötig.")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(ink.opacity(0.55))
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .tracking(1.5)
            .foregroundStyle(ink.opacity(0.62))
            .padding(.leading, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private var statusColor: Color {
        if bluetooth.canSend { return green }
        if bluetooth.isTransportConnected { return Color.orange }
        return bluetooth.isReady ? blue : Color.orange
    }

    private var statusTitle: String {
        if bluetooth.isNoiseAuthenticated { return "Noise-XX authentifiziert · App-Daten gesperrt" }
        if bluetooth.isTransportConnected { return "Verbunden · sicherer Kanal fehlt" }
        return bluetooth.isReady ? "Bereit" : "Bluetooth nicht bereit – WLAN möglich"
    }

    private func tapHaptic() {
        EcosysHaptics.tap()
    }
}

extension View {
    @ViewBuilder
    func liquidGlass(cornerRadius: CGFloat) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            self
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(EcosysTheme.glassStroke, lineWidth: 1)
                }
        }
    }
}
