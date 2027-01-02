import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Directly reachable main areas. Each function has its own area so the user
/// never has to pass through another page to reach it.
private enum EcosysArea: String, CaseIterable {
    case files
    case clipboard
    case text
    case camera
    case devices

    var title: String {
        switch self {
        case .files: return "Dateien"
        case .clipboard: return "Zwischenablage"
        case .text: return "Text"
        case .camera: return "Kamera"
        case .devices: return "Geräte"
        }
    }

    var shortTitle: String {
        switch self {
        case .files: return "Dateien"
        case .clipboard: return "Ablage"
        case .text: return "Text"
        case .camera: return "Kamera"
        case .devices: return "Geräte"
        }
    }

    var symbol: String {
        switch self {
        case .files: return "folder.fill"
        case .clipboard: return "doc.on.clipboard"
        case .text: return "text.bubble.fill"
        case .camera: return "video.fill"
        case .devices: return "dot.radiowaves.left.and.right"
        }
    }
}

@MainActor
struct ContentView: View {
    @StateObject private var bluetooth: BluetoothManager
    @StateObject private var transferCoordinator: ShareTransferCoordinator
    @StateObject private var clipboard: ClipboardCoordinator
    @StateObject private var camera: ContinuityCameraController
    @StateObject private var noiseCore = IOSNoiseCoreStatus()
    @StateObject private var nfc = NfcCoordinator()
    @State private var draftMessage = ""
    /// Explicit send path for text messages (no automatic selection).
    @State private var textSendRoute: EcosysSearchRoute?
    /// Search path chosen in the "Geräte in der Nähe" section.
    @State private var nearbyRoute: EcosysSearchRoute?
    /// Active main area. Every function is reachable directly from the tab bar.
    @State private var activeArea: EcosysArea = .devices
    /// Full device search only opens when a new device is needed.
    @State private var showsDeviceSearch = false
    @State private var deviceSearchHint: String?
    @State private var isDevicePickerPresented = false
    @State private var isFileImporterPresented = false
    @State private var isBrowserFileImporterPresented = false
    @State private var isOfflineManifestImporterPresented = false
    @State private var isOfflineFileImporterPresented = false
    @State private var pendingOfflineManifestURL: URL?
    @State private var offlineVerificationMessage: String?
    @State private var offlineVerificationIsError = false
    @State private var fileSelectionError: String?
    @State private var pendingOpenURLs: [URL] = []
    @State private var openURLBatchTask: Task<Void, Never>?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init() {
        let manager = BluetoothManager()
        _bluetooth = StateObject(wrappedValue: manager)
        _transferCoordinator = StateObject(wrappedValue: ShareTransferCoordinator(bluetooth: manager))
        _clipboard = StateObject(wrappedValue: ClipboardCoordinator(bluetooth: manager))
        _camera = StateObject(wrappedValue: ContinuityCameraController(bluetooth: manager))
    }

    private let ink = EcosysTheme.ink
    private let blue = EcosysTheme.accent

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 520
            ZStack {
                background

                VStack(spacing: 0) {
                    chromeHeader(compact: compact)

                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            areaContent
                            footer
                        }
                        .padding(.horizontal, EcosysTheme.screenPadding)
                        .padding(.top, 16)
                        .padding(.bottom, 32)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: transferCoordinator.isTransferFlowActive)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: bluetooth.devices.count)
                    }
                }
            }
        }
        .tint(blue)
        .onAppear {
            let controller = camera
            bluetooth.onVideoMessage = { [weak controller] kind, payload in
                // BluetoothManager delivers authenticated envelopes on the main queue.
                controller?.handleVideoMessage(kind: kind, payload: payload)
            }
            camera.setAppActive(scenePhase == .active)
            transferCoordinator.handleScenePhaseActive()
            clipboard.setActive(true)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                camera.setAppActive(true)
                transferCoordinator.handleScenePhaseActive()
                clipboard.setActive(true)
            } else {
                // Foreground capture only: leaving the app (including the Share
                // Sheet or lock screen) stops the camera immediately.
                camera.setAppActive(false)
                clipboard.setActive(false)
            }
        }
        .onChange(of: bluetooth.authenticatedSessionID) { oldSession, newSession in
            if newSession == nil {
                if oldSession != nil { camera.handleSecureSessionLost() }
            } else if oldSession != nil && oldSession != newSession {
                camera.handleSecureSessionChanged()
            }
        }
        .onOpenURL(perform: handleOpenURL)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: [.data, .content],
            allowsMultipleSelection: true,
            onCompletion: handleFileSelection
        )
        .fileImporter(
            isPresented: $isBrowserFileImporterPresented,
            allowedContentTypes: [.data, .content],
            allowsMultipleSelection: true,
            onCompletion: handleBrowserFileSelection
        )
        .fileImporter(
            isPresented: $isOfflineManifestImporterPresented,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                pendingOfflineManifestURL = urls.first
                offlineVerificationMessage = nil
                if urls.first != nil { isOfflineFileImporterPresented = true }
            case .failure:
                offlineVerificationIsError = true
                offlineVerificationMessage = "Manifest konnte nicht ausgewählt werden."
            }
        }
        .fileImporter(
            isPresented: $isOfflineFileImporterPresented,
            allowedContentTypes: [.data, .content],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let fileURL = urls.first { verifyOfflineFile(fileURL: fileURL) }
            case .failure:
                offlineVerificationIsError = true
                offlineVerificationMessage = "Datei konnte nicht ausgewählt werden."
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                nfc.cancel()
            }
        }
        .onDisappear {
            bluetooth.onVideoMessage = nil
            camera.setAppActive(false)
            nfc.cancel()
        }
        .overlay { pairingOverlay }
        .sheet(isPresented: $isDevicePickerPresented) {
            devicePickerSheet
        }
    }

    // MARK: - Areas

    @ViewBuilder
    private var areaContent: some View {
        if bluetooth.isNoiseAuthenticated && bluetooth.peerIsOfficial != true {
            EcosysBanner(
                text: officialPeerWarningText,
                symbol: "exclamationmark.shield.fill",
                tone: .danger
            )
            .accessibilityLabel(officialPeerWarningText)
        }
        if let warning = bluetooth.peerSigningKeyWarning {
            EcosysBanner(text: warning, symbol: "key.slash.fill", tone: .warning)
        }
        switch activeArea {
        case .files:
            browserSendSection
            TransferView(coordinator: transferCoordinator, bluetooth: bluetooth)
            fileSendSection
        case .clipboard:
            clipboardSection
        case .text:
            testSection
        case .camera:
            ContinuityCameraView(camera: camera)
        case .devices:
            hero
            statusCard
            if !transferCoordinator.isTransferFlowActive {
                nearbySection
            }
            browserSendSection
            securityCard
            clientIntegritySection
            deviceCard
            knownPeersSection
        }
    }

    private var officialPeerWarningText: String {
        if bluetooth.peerIsOfficial == false {
            return bluetooth.peerBuildStatusText
                ?? "Warnung: Das verbundene Gerät ist kein offizieller Ecosys-Build."
        }
        return "Warnung: Das verbundene Gerät hat noch keinen gültigen offiziellen Build-Ausweis gesendet."
    }

    private var clientIntegritySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("CLIENT-SCHUTZ")
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { bluetooth.allowOnlyOfficialClients },
                    set: { bluetooth.allowOnlyOfficialClients = $0 }
                )) {
                    Text("Nur offizielle Clients zulassen")
                        .font(EcosysFont.bodyStrong)
                        .foregroundStyle(ink)
                }
                .tint(EcosysTheme.accent)
                .accessibilityHint("Lehnt Verbindungen zu unsignierten oder fremden Clients ab. Verbindungen werden dann getrennt.")

                Text("Offizielle Builds tragen eine mit dem Ecosys-Projektschlüssel signierte Bestätigung. Unsichere oder fremde Clients werden angezeigt und können abgelehnt werden.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().overlay(EcosysTheme.line)

                Button {
                    tapHaptic()
                    offlineVerificationMessage = nil
                    isOfflineManifestImporterPresented = true
                } label: {
                    Label("Offline-Datei prüfen…", systemImage: "checkmark.shield")
                        .font(EcosysFont.footnoteStrong)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.controlCorner, foreground: ink))
                .accessibilityHint("Wählt zuerst das Manifest und dann die Datei. Geprüft wird gegen die lokal bekannten Geräteschlüssel.")

                Text("Offline-Prüfung: Manifest (.json) und Datei werden nur lokal gegen bekannte, gekoppelte Geräteschlüssel und SHA-256 geprüft.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)

                if let message = offlineVerificationMessage {
                    EcosysBanner(
                        text: message,
                        symbol: offlineVerificationIsError ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                        tone: offlineVerificationIsError ? .danger : .success
                    )
                }
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        }
    }

    private func verifyOfflineFile(fileURL: URL) {
        guard let manifestURL = pendingOfflineManifestURL else { return }
        let manifestAccess = manifestURL.startAccessingSecurityScopedResource()
        let fileAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if manifestAccess { manifestURL.stopAccessingSecurityScopedResource() }
            if fileAccess { fileURL.stopAccessingSecurityScopedResource() }
        }
        let result = IOSOfflineFileVerification.verify(
            fileURL: fileURL,
            manifestURL: manifestURL,
            pinnedKeys: bluetooth.allPinnedSigningKeys()
        )
        switch result {
        case .verified:
            offlineVerificationIsError = false
        default:
            offlineVerificationIsError = true
        }
        offlineVerificationMessage = result.message
    }

    // MARK: - Fixed header, device bar and area navigation

    private func chromeHeader(compact: Bool) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(EcosysTheme.accent)
                    .accessibilityHidden(true)
                Text("Ecosys")
                    .font(compact ? EcosysFont.headline : EcosysFont.title)
                    .foregroundStyle(ink)
                if !compact {
                    Text("PRIVAT. DIREKT. DEINS.")
                        .font(EcosysFont.section)
                        .tracking(1.6)
                        .foregroundStyle(EcosysTheme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "lock.shield")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(EcosysTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, EcosysTheme.screenPadding)
            .padding(.top, 6)

            deviceBar(compact: compact)
            areaTabs(compact: compact)
        }
        .padding(.bottom, 10)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                LinearGradient(
                    colors: EcosysTheme.backgroundGradient,
                    startPoint: .top,
                    endPoint: .bottom
                )
                .opacity(0.72)
                VStack {
                    Spacer(minLength: 0)
                    Rectangle()
                        .fill(EcosysTheme.line)
                        .frame(height: 1)
                }
            }
        }
    }

    private func areaTabs(compact: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(EcosysArea.allCases, id: \.self) { area in
                let selected = activeArea == area
                Button {
                    tapHaptic()
                    activeArea = area
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: area.symbol)
                            .accessibilityHidden(true)
                        if !compact {
                            Text(area.shortTitle)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                    }
                    .font(EcosysFont.captionStrong)
                    .foregroundStyle(selected ? EcosysTheme.onAccent : ink)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(selected
                                  ? AnyShapeStyle(LinearGradient(
                                        colors: EcosysTheme.primaryButtonGradient,
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing))
                                  : AnyShapeStyle(Color.clear))
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(area.title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityHint("Öffnet den Bereich \(area.title).")
            }
        }
        .padding(5)
        .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(EcosysTheme.line, lineWidth: 1)
        }
        .padding(.horizontal, EcosysTheme.screenPadding)
    }

    private func deviceBar(compact: Bool) -> some View {
        let tone = deviceBarTone
        return Button {
            tapHaptic()
            isDevicePickerPresented = true
        } label: {
            HStack(spacing: 10) {
                EcosysIconTile(symbol: deviceBarSymbol, tone: tone, size: compact ? 34 : 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(deviceBarName)
                        .font(compact ? EcosysFont.footnoteStrong : EcosysFont.bodyStrong)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                    if compact {
                        Text("\(deviceBarPlatform) · \(deviceBarCompactState)")
                            .font(EcosysFont.caption)
                            .foregroundStyle(tone == .success ? EcosysTheme.success : EcosysTheme.muted)
                            .lineLimit(1)
                    } else {
                        Text("\(deviceBarPlatform) · \(deviceBarState)")
                            .font(EcosysFont.footnote)
                            .foregroundStyle(tone == .success ? EcosysTheme.success : EcosysTheme.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(EcosysFont.captionStrong)
                        .accessibilityHidden(true)
                    Text(compact ? "Wechseln" : "Gerät wechseln")
                        .font(EcosysFont.captionStrong)
                        .lineLimit(1)
                }
                .foregroundStyle(EcosysTheme.accent)
                Image(systemName: "chevron.down")
                    .font(EcosysFont.captionStrong)
                    .foregroundStyle(EcosysTheme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, compact ? 8 : 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: EcosysTheme.cardFillStrongColor), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Zielgerät: \(deviceBarName), \(deviceBarPlatform), \(deviceBarState)")
        .accessibilityHint("Öffnet die Geräteauswahl. Dort kannst du das Zielgerät wechseln oder ein neues Gerät suchen.")
        .padding(.horizontal, EcosysTheme.screenPadding)
    }

    private var deviceBarName: String {
        if let peer = bluetooth.authenticatedPeerName ?? bluetooth.connectedName, !peer.isEmpty {
            return peer
        }
        if bluetooth.isTransportConnected { return "Ecosys-Gerät" }
        return "Kein Gerät verbunden"
    }

    private var deviceBarPlatform: String {
        if let platform = bluetooth.authenticatedPeerPlatform {
            return platformLabel(platform)
        }
        if bluetooth.isTransportConnected {
            if let peer = matchedKnownPeer {
                return platformLabel(peer.platform)
            }
            return "Unbekannt"
        }
        return "Zielgerät wählen"
    }

    private var matchedKnownPeer: KnownPeer? {
        if let id = bluetooth.authenticatedPeerDeviceID,
           let peer = bluetooth.knownPeers.first(where: { $0.id == id }) {
            return peer
        }
        let name = deviceBarName
        return bluetooth.knownPeers.first(where: { $0.name == name })
    }

    private var deviceBarState: String {
        if bluetooth.canSend {
            return "Verbunden · verschlüsselt (\(bluetooth.activeTransportName))"
        }
        if bluetooth.isNoiseAuthenticated {
            return "Verbunden · sicherer Kanal wird freigegeben"
        }
        if bluetooth.isTransportConnected {
            return "Verbunden · Handshake läuft"
        }
        return "Nicht verbunden"
    }

    private var deviceBarCompactState: String {
        if bluetooth.canSend { return "Verschlüsselt" }
        if bluetooth.isNoiseAuthenticated { return "Authentifiziert" }
        if bluetooth.isTransportConnected { return "Handshake läuft" }
        return "Nicht verbunden"
    }

    private var deviceBarTone: EcosysTone {
        if bluetooth.canSend { return .success }
        if bluetooth.isTransportConnected { return .warning }
        return .neutral
    }

    private var deviceBarSymbol: String {
        guard bluetooth.isTransportConnected else { return "dot.radiowaves.left.and.right" }
        switch deviceBarPlatform.lowercased() {
        case let value where value.contains("ios") || value.contains("iphone") || value.contains("ipad"):
            return "iphone"
        case let value where value.contains("windows"):
            return "laptopcomputer"
        case let value where value.contains("android"):
            return "phone"
        case let value where value.contains("mac"):
            return "laptopcomputer"
        default:
            return "desktopcomputer"
        }
    }

    private func platformLabel(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.isEmpty { return "Unbekannt" }
        if value.contains("ios") || value.contains("iphone") || value.contains("ipad") { return "iOS" }
        if value.contains("android") { return "Android" }
        if value.contains("windows") || value == "win" { return "Windows" }
        if value.contains("mac") { return "macOS" }
        if value.contains("linux") { return "Linux" }
        if value.contains("web") || value.contains("browser") { return "Browser" }
        if value.contains("unbekannt") { return "Unbekannt" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Device switcher

    private var devicePickerSheet: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    Text("Zielgerät")
                        .font(EcosysFont.title)
                        .foregroundStyle(ink)
                    Spacer(minLength: 0)
                    Button {
                        tapHaptic()
                        isDevicePickerPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(EcosysTheme.muted)
                            .frame(width: 36, height: 36)
                            .background(Color(uiColor: EcosysTheme.cardFillStrongColor), in: Circle())
                            .overlay(Circle().strokeBorder(EcosysTheme.line, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Geräteauswahl schließen")
                }

                Text("Tippe auf ein Gerät, um es als Ziel zu wählen. Die vollständige Suche startest du nur, wenn du ein neues Gerät brauchst.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                EcosysSectionLabel("VERBUNDEN / AUSGEWÄHLT")
                HStack(spacing: 12) {
                    EcosysIconTile(symbol: deviceBarSymbol, tone: deviceBarTone, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(deviceBarName)
                            .font(EcosysFont.bodyStrong)
                            .foregroundStyle(ink)
                        Text("\(deviceBarPlatform) · \(deviceBarState)")
                            .font(EcosysFont.footnote)
                            .foregroundStyle(deviceBarTone == .success ? EcosysTheme.success : EcosysTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if bluetooth.isTransportConnected {
                        Button {
                            tapHaptic()
                            bluetooth.disconnect()
                            isDevicePickerPresented = false
                        } label: {
                            Text("Trennen")
                        }
                        .buttonStyle(EcosysSecondaryButtonStyle(
                            cornerRadius: EcosysTheme.innerCorner,
                            foreground: EcosysTheme.danger,
                            fillsWidth: false
                        ))
                        .accessibilityHint("Trennt die bestehende Verbindung.")
                    }
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlass(cornerRadius: EcosysTheme.cardCorner)

                let discovered = bluetooth.devices
                if !discovered.isEmpty {
                    EcosysSectionLabel("GEFUNDEN")
                    ForEach(discovered) { device in
                        devicePickerRow(
                            name: device.name,
                            detail: "\(device.detail) · \(device.route.title)",
                            icon: device.icon,
                            actionTitle: "Als Ziel wählen"
                        ) {
                            tapHaptic()
                            isDevicePickerPresented = false
                            showsDeviceSearch = false
                            deviceSearchHint = nil
                            bluetooth.connect(to: device)
                        }
                    }
                }

                EcosysSectionLabel("BEKANNTE GERÄTE")
                if bluetooth.nonBrowserKnownPeers.isEmpty {
                    Text("Noch keine Geräte bekannt. Nutze „Neues Gerät suchen“, um ein Gerät zu finden und sicher zu koppeln.")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(EcosysTheme.cardPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
                } else {
                    ForEach(bluetooth.nonBrowserKnownPeers) { peer in
                        devicePickerRow(
                            name: peer.name,
                            detail: "\(platformLabel(peer.platform)) · zuletzt \(KnownPeers.describeLastSeen(now: KnownPeers.now(), lastSeen: peer.lastSeen))",
                            icon: "person.crop.circle",
                            actionTitle: "Wählen"
                        ) {
                            selectKnownPeer(peer)
                        }
                    }
                }

                Button {
                    tapHaptic()
                    isDevicePickerPresented = false
                    deviceSearchHint = nil
                    activeArea = .devices
                    showsDeviceSearch = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.magnifyingglass")
                        Text("Neues Gerät suchen")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(EcosysFont.captionStrong)
                    }
                }
                .buttonStyle(EcosysPrimaryButtonStyle())
                .accessibilityHint("Öffnet auf der Geräte-Seite die Suche mit getrennten Knöpfen für Bluetooth und Netzwerk.")
            }
            .padding(20)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func devicePickerRow(
        name: String,
        detail: String,
        icon: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            EcosysIconTile(symbol: icon, tone: .accent, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                    .lineLimit(1)
                Text(detail)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: action) {
                Text(actionTitle)
            }
            .buttonStyle(EcosysSecondaryButtonStyle(
                cornerRadius: EcosysTheme.innerCorner,
                foreground: EcosysTheme.accent,
                fillsWidth: false
            ))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(EcosysTheme.line, lineWidth: 1)
        }
    }

    private func selectKnownPeer(_ peer: KnownPeer) {
        tapHaptic()
        if let discovered = bluetooth.devices.first(where: { $0.name == peer.name }) {
            isDevicePickerPresented = false
            showsDeviceSearch = false
            deviceSearchHint = nil
            bluetooth.connect(to: discovered)
            return
        }
        if bluetooth.isTransportConnected && deviceBarName == peer.name {
            isDevicePickerPresented = false
            return
        }
        isDevicePickerPresented = false
        activeArea = .devices
        showsDeviceSearch = true
        deviceSearchHint = "Wähle Bluetooth oder Netzwerk, um \(peer.name) zu suchen und als Zielgerät zu verbinden."
    }

    // MARK: - Encrypted text clipboard

    private var clipboardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("ZWISCHENABLAGE")

            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { clipboard.isSharingEnabled },
                    set: { clipboard.setSharing($0) }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Zwischenablage teilen")
                            .font(EcosysFont.bodyStrong)
                            .foregroundStyle(ink)
                        Text("Nur Text · verschlüsselt · nur für dieses gekoppelte Gerät")
                            .font(EcosysFont.caption)
                            .foregroundStyle(EcosysTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(EcosysTheme.accentStrong)
                .disabled(!clipboard.canConfigureSharing)
                .opacity(clipboard.canConfigureSharing ? 1 : 0.6)
                .accessibilityHint("Erlaubt das Teilen der Text-Zwischenablage mit dem aktuell authentifizierten gekoppelten Gerät.")

                Text(clipboard.statusText)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    tapHaptic()
                    clipboard.sendNow()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.on.clipboard")
                        Text("Jetzt senden")
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(EcosysFont.captionStrong)
                    }
                }
                .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.sendButtonGradient))
                .disabled(!clipboard.canSendNow)
                .accessibilityHint("Sendet die aktuelle Text-Zwischenablage verschlüsselt an das gekoppelte Gerät.")

                if let event = clipboard.eventText {
                    EcosysBanner(text: event, symbol: "checkmark.circle.fill", tone: .success)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if let error = clipboard.errorText {
                    EcosysBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .danger)
                        .transition(.opacity)
                }

                Text("Automatisch nur, solange Ecosys aktiv ist. iOS kann beim Lesen der Zwischenablage eine Einfüge-Bestätigung anzeigen.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: clipboard.eventText)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: clipboard.errorText)
        }
    }

    // MARK: - In-app file selection

    private var isFileSendBusy: Bool {
        transferCoordinator.isTransferFlowActive || transferCoordinator.isPreparingFiles
    }

    private var fileSendSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("DATEIEN SENDEN")

            VStack(alignment: .leading, spacing: 12) {
                Text("Wähle Dateien aus „Dateien“ (Auf meinem iPhone, iCloud Drive oder andere Orte) oder teile eine Datei in einer anderen App über „Teilen“ → „Ecosys“ („Öffnen in“). Ecosys prüft Größe und SHA-256 und überträgt sie verschlüsselt. Im nächsten Schritt wählst du den Weg aus: Bluetooth oder Netzwerk.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    tapHaptic()
                    fileSelectionError = nil
                    isFileImporterPresented = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill.badge.plus")
                        Text("Dateien auswählen")
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(EcosysFont.captionStrong)
                    }
                }
                .buttonStyle(EcosysPrimaryButtonStyle())
                .disabled(isFileSendBusy)
                .accessibilityHint("Öffnet die Dateiauswahl. Die Dateien werden nur verschlüsselt über den danach gewählten Weg (Bluetooth oder Netzwerk) übertragen.")

                if transferCoordinator.isPreparingFiles {
                    HStack(spacing: 9) {
                        ProgressView().tint(blue)
                        Text("Dateien werden geprüft und vorbereitet…")
                            .font(EcosysFont.footnoteMedium)
                            .foregroundStyle(EcosysTheme.muted)
                    }
                    .transition(.opacity)
                }

                if let message = fileSelectionError ?? transferCoordinator.prepareError {
                    EcosysBanner(text: message, symbol: "exclamationmark.triangle.fill", tone: .danger)
                        .transition(.opacity)
                }

                Button {
                    tapHaptic()
                    guard let localFingerprint = bluetooth.localNoiseFingerprint else {
                        nfc.showError("NFC kann nicht gestartet werden: Die lokale Geräte-ID konnte nicht geladen werden.")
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
                            .font(EcosysFont.captionStrong)
                    }
                }
                .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.controlCorner, foreground: ink))
                .disabled(nfc.isScanning)
                .accessibilityLabel("Mit NFC senden")
                .accessibilityHint("Startet die Übertragung per NFC-Berührung. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein. Die Datei läuft danach über den vorhandenen sicheren Transport.")
                if let error = nfc.errorMessage {
                    EcosysBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .danger)
                        .transition(.opacity)
                }
                if let status = nfc.statusMessage {
                    EcosysBanner(text: status, symbol: "wave.3.right.circle.fill", tone: .accent)
                        .transition(.opacity)
                }
                Text("NFC ist auf dem iPhone nur ein Leser: Das andere Gerät muss ein Android-Telefon mit NFC-Modus sein. Im iOS-Share-Sheet ist NFC nicht verfügbar; NFC startet hier in der App.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)

                Text(transferCoordinator.isTransferFlowActive
                     ? "Während einer laufenden Übertragung ist die Dateiauswahl gesperrt."
                     : "Danach wählst du das Zielgerät. Bei einem neuen Gerät wird der Sicherheitscode auf beiden Geräten verglichen; erst mit „Jetzt teilen“ startet die Übertragung.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: nfc.errorMessage)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: nfc.statusMessage)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: fileSelectionError)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: transferCoordinator.prepareError)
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

    private func handleBrowserFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            fileSelectionError = nil
            tapHaptic()
            transferCoordinator.prepareBrowserFiles(urls)
        case .failure(let error):
            let nsError = error as NSError
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) || error is CancellationError {
                return
            }
            fileSelectionError = error.localizedDescription
        }
    }

    // MARK: - Browser (dedicated target, never part of the normal device list)

    private var browserSendSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("BROWSER")

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    EcosysIconTile(
                        symbol: "globe",
                        tone: bluetooth.isBrowserPeerAuthenticated ? .success : .accent,
                        size: 44
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        Text("An Browser senden")
                            .font(EcosysFont.bodyStrong)
                            .foregroundStyle(ink)
                        Text("Browser erscheinen getrennt von normalen Geräten.")
                            .font(EcosysFont.caption)
                            .foregroundStyle(EcosysTheme.muted)
                    }
                }

                browserStep(1, "Lass Ecosys auf diesem iPhone im Vordergrund geöffnet.")
                browserStep(2, "Öffne https://ecosys.devs.surf/web/ in Chrome oder Edge auf einem Computer oder Android-Handy und wechsle zu „Empfangen“.")
                browserStep(3, "Wähle dieses iPhone im Bluetooth-Dialog und vergleiche den SAS-Code auf beiden Geräten. Bestätige ihn auf beiden Seiten.")
                browserStep(4, "Wähle hier Dateien und tippe dann auf „An Browser senden“.")

                Text("Der Browser braucht Web Bluetooth (Chromium). Safari auf dem iPhone/iPad unterstützt kein Web Bluetooth und kann nicht direkt empfangen.")
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.faint)
                    .fixedSize(horizontal: false, vertical: true)

                if let code = bluetooth.pendingPairingCode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Sicherheitscode vergleichen")
                            .font(EcosysFont.footnoteStrong)
                            .foregroundStyle(ink)
                        Text(code)
                            .font(EcosysFont.code)
                            .tracking(3)
                            .monospacedDigit()
                            .foregroundStyle(blue)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(uiColor: EcosysTheme.accentSurfaceColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                            }
                            .accessibilityLabel("Sicherheitscode \(code)")
                        HStack(spacing: 10) {
                            Button {
                                tapHaptic()
                                browserRejectSas()
                            } label: {
                                Text("Ablehnen")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: 14))
                            Button {
                                tapHaptic()
                                browserConfirmSas()
                            } label: {
                                Text("Code stimmt überein")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 14))
                        }
                    }
                    .padding(12)
                    .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(EcosysTheme.line, lineWidth: 1)
                    }
                }

                EcosysBanner(
                    text: browserStatusText,
                    symbol: bluetooth.isBrowserPeerAuthenticated ? "checkmark.shield.fill" : "globe",
                    tone: browserStatusTone
                )

                if transferCoordinator.isBrowserTarget, let manifest = transferCoordinator.manifest {
                    browserProgressContent(manifest)
                } else {
                    Button {
                        tapHaptic()
                        fileSelectionError = nil
                        isBrowserFileImporterPresented = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill.badge.plus")
                            Text("Dateien für Browser auswählen")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(EcosysFont.captionStrong)
                        }
                    }
                    .buttonStyle(EcosysPrimaryButtonStyle())
                    .disabled(isFileSendBusy)
                    .accessibilityHint("Öffnet die Dateiauswahl für eine verschlüsselte Übertragung an den Browser. Gesendet wird erst nach deinem Tipp auf „An Browser senden“.")

                    if let message = fileSelectionError ?? transferCoordinator.prepareError {
                        EcosysBanner(text: message, symbol: "exclamationmark.triangle.fill", tone: .danger)
                    }
                }
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: bluetooth.pendingPairingCode)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: bluetooth.isBrowserPeerAuthenticated)
            .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: transferCoordinator.state)
        }
    }

    private func browserStep(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Text("\(number)")
                .font(EcosysFont.captionStrong.monospacedDigit())
                .foregroundStyle(EcosysTheme.accent)
                .frame(width: 20, height: 20)
                .background(Color(uiColor: EcosysTheme.accentSurfaceColor), in: Circle())
                .accessibilityHidden(true)
            Text(text)
                .font(EcosysFont.footnote)
                .foregroundStyle(EcosysTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var browserStatusText: String {
        if bluetooth.isBrowserPeerAuthenticated {
            return "Sicher mit Browser verbunden (Noise XX · SAS bestätigt)."
        }
        if bluetooth.pendingPairingCode != nil {
            return "SAS-Code auf beiden Geräten vergleichen und bestätigen."
        }
        if bluetooth.isTransportConnected {
            return bluetooth.authenticatedPeerPlatform == nil
                ? "Verbindung im Aufbau. Warte auf die authentifizierte Browser-Anmeldung …"
                : "Das verbundene Gerät ist kein Browser. Trenne es, um an einen Browser zu senden."
        }
        return "Warte auf Browser: Ecosys ist als BLE-Gerät sichtbar, solange die App im Vordergrund ist."
    }

    private var browserStatusTone: EcosysTone {
        if bluetooth.isBrowserPeerAuthenticated { return .success }
        if bluetooth.pendingPairingCode != nil || bluetooth.isTransportConnected { return .warning }
        return .accent
    }

    private func browserConfirmSas() {
        if case .awaitingSAS = transferCoordinator.state {
            transferCoordinator.confirmSAS()
        } else {
            bluetooth.confirmPairing()
        }
    }

    private func browserRejectSas() {
        if case .awaitingSAS = transferCoordinator.state {
            transferCoordinator.rejectSAS()
        } else {
            bluetooth.rejectPairing()
            bluetooth.disconnect()
        }
    }

    @ViewBuilder
    private func browserProgressContent(_ manifest: ShareHandoffManifest) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(manifest.items.indices, id: \.self) { index in
                let item = manifest.items[index]
                let progress = index < transferCoordinator.itemProgress.count
                    ? transferCoordinator.itemProgress[index]
                    : TransferItemProgress(id: item.id, fileName: item.fileName, byteCount: item.byteCount, state: .pending)
                HStack(spacing: 8) {
                    Image(systemName: itemSymbol(progress.state))
                        .foregroundStyle(itemTone(progress.state).foreground)
                        .accessibilityHidden(true)
                    Text(item.fileName)
                        .font(EcosysFont.footnoteStrong)
                        .foregroundStyle(ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text(itemStateLabel(progress.state))
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(itemTone(progress.state).foreground)
                }
            }

            if transferCoordinator.state == .transferring {
                ProgressView(value: transferCoordinator.overallProgress)
                    .progressViewStyle(.linear)
                    .tint(blue)
                HStack {
                    Text("\(transferCoordinator.percent) % · \(coordinatorDetail)")
                        .font(EcosysFont.caption)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            } else if let detail = transferCoordinator.detailText, !detail.isEmpty {
                Text(detail)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch transferCoordinator.state {
            case .authenticated:
                Button {
                    tapHaptic()
                    transferCoordinator.beginBrowserSend()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "paperplane.fill")
                        Text("An Browser senden")
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(EcosysFont.captionStrong)
                    }
                    .font(EcosysFont.buttonLarge)
                }
                .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 18))
                .disabled(!bluetooth.isBrowserPeerAuthenticated || !bluetooth.canSend)
                .accessibilityHint("Startet die verschlüsselte Dateiübertragung an den verbundenen Browser.")
            case .completed:
                EcosysBanner(text: "Der Browser hat den Empfang bestätigt und die Datei per SHA-256 geprüft.", symbol: "checkmark.shield.fill", tone: .success)
                Button {
                    tapHaptic()
                    transferCoordinator.dismissFinishedTransfer()
                } label: {
                    Text("Schließen")
                }
                .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: ink))
            case .failed(let message):
                EcosysBanner(text: message, symbol: "exclamationmark.triangle.fill", tone: .danger)
                if transferCoordinator.canRetry {
                    HStack(spacing: 10) {
                        Button {
                            tapHaptic()
                            transferCoordinator.retryTransfer()
                        } label: {
                            Text("Erneut versuchen")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: blue))
                        Button {
                            tapHaptic()
                            transferCoordinator.cancelTransfer()
                        } label: {
                            Text("Auftrag abbrechen")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
                    }
                } else {
                    Button {
                        tapHaptic()
                        transferCoordinator.dismissFinishedTransfer()
                    } label: {
                        Text("Schließen")
                    }
                    .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: ink))
                }
            case .cancelled:
                EcosysBanner(text: "Übertragung abgebrochen. Es wurde keine Datei als erfolgreich übertragen markiert.", symbol: "xmark.circle.fill", tone: .warning)
                if transferCoordinator.canRetry {
                    HStack(spacing: 10) {
                        Button {
                            tapHaptic()
                            transferCoordinator.retryTransfer()
                        } label: {
                            Text("Erneut versuchen")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: blue))
                        Button {
                            tapHaptic()
                            transferCoordinator.cancelTransfer()
                        } label: {
                            Text("Auftrag abbrechen")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
                    }
                } else {
                    Button {
                        tapHaptic()
                        transferCoordinator.dismissFinishedTransfer()
                    } label: {
                        Text("Schließen")
                    }
                    .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: ink))
                }
            case .transferring:
                Button {
                    tapHaptic()
                    transferCoordinator.cancelTransfer()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                        Text("Transfer abbrechen")
                    }
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
            default:
                Button {
                    tapHaptic()
                    transferCoordinator.cancelTransfer()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                        Text("Auftrag abbrechen")
                    }
                }
                .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.innerCorner))
            }
        }
    }

    private var coordinatorDetail: String {
        transferCoordinator.detailText ?? ""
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
            RadialGradient(
                colors: [EcosysTheme.accentStrong.opacity(0.22), .clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 300
            )
            RadialGradient(
                colors: [EcosysTheme.teal.opacity(0.16), .clear],
                center: .bottomLeading,
                startRadius: 10,
                endRadius: 320
            )
        }
        .ignoresSafeArea()
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ecosys")
                        .font(EcosysFont.display)
                        .tracking(-0.8)
                        .foregroundStyle(ink)
                    Text("PRIVAT. DIREKT. DEINS.")
                        .font(EcosysFont.section)
                        .tracking(2.0)
                        .foregroundStyle(EcosysTheme.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(EcosysTheme.accent)
                    .frame(width: 54, height: 54)
                    .background(
                        Color(uiColor: EcosysTheme.accentSurfaceColor),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                    }
                    .accessibilityHidden(true)
            }
            Text("Deine Geräte, direkt verbunden.")
                .font(EcosysFont.bodyMedium)
                .foregroundStyle(ink.opacity(0.82))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: EcosysTheme.heroGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [EcosysTheme.accent.opacity(0.55), EcosysTheme.glassStroke],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: EcosysTheme.shadow, radius: 20, x: 0, y: 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ecosys. Deine Geräte, direkt verbunden. Ohne Cloud.")
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusTone.surface)
                    .frame(width: 42, height: 42)
                Circle()
                    .fill(statusTone.foreground)
                    .frame(width: 10, height: 10)
            }
            .overlay {
                Circle()
                    .strokeBorder(statusTone.border, lineWidth: 1)
                    .frame(width: 42, height: 42)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle)
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                Text(bluetooth.status)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: bluetooth.isReady ? "checkmark.circle.fill" : "wave.3.right")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(statusTone.foreground)
                .accessibilityHidden(true)
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        .accessibilityElement(children: .combine)
    }

    private var securityCard: some View {
        HStack(spacing: 12) {
            EcosysIconTile(
                symbol: noiseCore.isReady ? "lock.shield.fill" : "exclamationmark.shield.fill",
                tone: noiseCore.isReady ? .success : .warning
            )
            VStack(alignment: .leading, spacing: 4) {
                Text(noiseCore.title)
                    .font(EcosysFont.bodyStrong)
                    .foregroundStyle(ink)
                Text(noiseCore.detail)
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(EcosysTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        .accessibilityElement(children: .combine)
    }

    private var deviceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("DIESES GERÄT")

            HStack(spacing: 13) {
                EcosysIconTile(symbol: "iphone.gen3", tone: .accent, size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(UIDevice.current.name)
                        .font(EcosysFont.headline)
                        .foregroundStyle(ink)
                    Text("iPhone · Ecosys")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(EcosysTheme.success)
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityLabel("Bereit")
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("GERÄTE IN DER NÄHE")

            if !showsDeviceSearch {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Die Suche nach Geräten öffnet sich nur, wenn du ein neues Gerät brauchst. Bluetooth und Netzwerk werden dabei getrennt gesucht.")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        tapHaptic()
                        deviceSearchHint = nil
                        showsDeviceSearch = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "plus.magnifyingglass")
                            Text("Neues Gerät suchen")
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(EcosysFont.captionStrong)
                        }
                    }
                    .buttonStyle(EcosysPrimaryButtonStyle())
                    .accessibilityHint("Öffnet die Suche mit getrennten Knöpfen für Bluetooth und Netzwerk.")
                }
                .padding(EcosysTheme.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            } else {
            if let hint = deviceSearchHint {
                EcosysBanner(text: hint, symbol: "magnifyingglass", tone: .accent)
            }

            // Two separate, side-by-side search buttons. Each starts only its
            // own discovery path; there is no automatic switch between them.
            HStack(spacing: 10) {
                nearbyRouteButton(.bluetooth)
                nearbyRouteButton(.network)
            }

            if let route = nearbyRoute {
                let routeDevices = bluetooth.devices(for: route)
                if routeDevices.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: bluetooth.isScanning(route) ? "dot.radiowaves.left.and.right" : route.symbol)
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(EcosysTheme.accent)
                            .symbolEffect(.pulse, isActive: bluetooth.isScanning(route) && !reduceMotion)
                            .accessibilityHidden(true)
                        Text(bluetooth.isScanning(route) ? "Suche über \(route.title) läuft…" : "Noch keine Geräte über \(route.title) gefunden")
                            .font(EcosysFont.bodyStrong)
                            .foregroundStyle(ink)
                        Text(route == .bluetooth
                             ? "Öffne Ecosys auf dem anderen Gerät und aktiviere Bluetooth. Tippe dann erneut auf „Bluetooth“."
                             : "Öffne Ecosys auf dem anderen Gerät im selben Netzwerk. Tippe dann erneut auf „Netzwerk“.")
                            .font(EcosysFont.footnote)
                            .foregroundStyle(EcosysTheme.muted)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 26)
                    .padding(.horizontal, 16)
                    .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
                    .accessibilityElement(children: .combine)
                    .transition(.opacity)
                } else {
                    Text("Über \(route.title) gefunden")
                        .font(EcosysFont.captionStrong)
                        .foregroundStyle(EcosysTheme.muted)
                        .padding(.leading, 3)
                    ForEach(routeDevices) { device in
                        let isConnected = bluetooth.activeTransportRoute == route && bluetooth.connectedName == device.name
                        HStack(spacing: 12) {
                            EcosysIconTile(symbol: device.icon, tone: isConnected ? .success : .accent, size: 44)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(device.name)
                                    .font(EcosysFont.bodyStrong)
                                    .foregroundStyle(ink)
                                Text(isConnected ? "Verbunden über \(route.title)" : device.detail)
                                    .font(EcosysFont.footnote)
                                    .foregroundStyle(isConnected ? EcosysTheme.success : EcosysTheme.muted)
                            }
                            Spacer(minLength: 4)
                            Button {
                                tapHaptic()
                                bluetooth.connect(to: device)
                                if !isConnected {
                                    showsDeviceSearch = false
                                    deviceSearchHint = nil
                                }
                            } label: {
                                Text(isConnected ? "Trennen" : "Verbinden")
                            }
                            .buttonStyle(EcosysSecondaryButtonStyle(
                                cornerRadius: EcosysTheme.innerCorner,
                                foreground: isConnected ? EcosysTheme.danger : EcosysTheme.accent,
                                fillsWidth: false
                            ))
                            .accessibilityHint(isConnected
                                ? "Trennt die bestehende Verbindung."
                                : "\(route.connectHint) \(device.name) wird als Zielgerät verwendet.")
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
            } else {
                Text("Wähle Bluetooth oder Netzwerk. Ecosys sucht nur über den gewählten Weg und zeigt nur diese Geräte an.")
                    .font(EcosysFont.footnote)
                    .foregroundStyle(EcosysTheme.muted)
                    .padding(EcosysTheme.cardPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .liquidGlass(cornerRadius: EcosysTheme.cardCorner)
            }

            if let route = nearbyRoute {
                Button {
                    tapHaptic()
                    bluetooth.scan(route)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: bluetooth.isScanning(route) ? "dot.radiowaves.left.and.right" : "magnifyingglass")
                        Text(bluetooth.isScanning(route) ? "Suche über \(route.title) läuft…" : "Erneut über \(route.title) suchen")
                    }
                }
                .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 19, foreground: ink))
                .disabled(bluetooth.isScanning(route))
                .accessibilityHint("Sucht zehn Sekunden lang nur über \(route.title) nach Ecosys-Geräten.")
            }

            Button {
                tapHaptic()
                deviceSearchHint = nil
                showsDeviceSearch = false
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "xmark")
                    Text("Suche schließen")
                }
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 19, foreground: ink))
            .accessibilityHint("Schließt die Gerätesuche. Gefundene Geräte bleiben in der Liste dieses Bereichs.")
            }
        }
    }

    @ViewBuilder
    private func nearbyRouteButton(_ route: EcosysSearchRoute) -> some View {
        let selected = nearbyRoute == route
        let scanning = bluetooth.isScanning(route)
        if selected {
            Button {
                tapHaptic()
                nearbyRoute = route
                bluetooth.scan(route)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: scanning ? "dot.radiowaves.left.and.right" : route.symbol)
                        .accessibilityHidden(true)
                    Text(scanning ? "\(route.title) sucht…" : route.title)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 19))
            .disabled(scanning)
            .accessibilityLabel("Suche über \(route.title), ausgewählt")
            .accessibilityHint("Sucht nur über \(route.title) nach Ecosys-Geräten.")
        } else {
            Button {
                tapHaptic()
                nearbyRoute = route
                bluetooth.scan(route)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: scanning ? "dot.radiowaves.left.and.right" : route.symbol)
                        .accessibilityHidden(true)
                    Text(route.title)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 19, foreground: ink))
            .disabled(scanning)
            .accessibilityLabel("Suche über \(route.title)")
            .accessibilityHint("Sucht nur über \(route.title) nach Ecosys-Geräten.")
        }
    }

    /// Modal-looking SAS prompt shown above every screen so the code cannot be
    /// missed while the user has to confirm or reject the pairing.
    @ViewBuilder
    private var pairingOverlay: some View {
        if let code = bluetooth.pendingPairingCode, !transferCoordinator.isTransferFlowActive {
            ZStack {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                ScrollView(.vertical, showsIndicators: false) {
                  VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(EcosysTheme.accent)
                            .accessibilityHidden(true)
                        Text("Sicherheitscode vergleichen")
                            .font(EcosysFont.title)
                            .foregroundStyle(ink)
                    }
                    Text("Öffne Ecosys auf dem anderen Gerät. Beide Geräte müssen denselben Code anzeigen und ihn bestätigen. Erst dann wird die Verbindung hergestellt.")
                        .font(EcosysFont.bodyStrong)
                        .foregroundStyle(ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(code)
                        .font(EcosysFont.codeLarge)
                        .tracking(3)
                        .foregroundStyle(EcosysTheme.accent)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(uiColor: EcosysTheme.accentSurfaceColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                        }
                        .accessibilityLabel("Sicherheitscode \(code)")
                    Text("Bestätige nur, wenn du die Verbindung selbst auf dem anderen Gerät gestartet hast. Stimmt der Code nicht überein oder lehnst du ab, wird die Verbindung sofort beendet.")
                        .font(EcosysFont.caption)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            tapHaptic()
                            bluetooth.rejectPairing()
                        } label: {
                            Text("Ablehnen")
                        }
                        .buttonStyle(EcosysDestructiveButtonStyle(cornerRadius: EcosysTheme.controlCorner, fillsWidth: false))

                        Button {
                            tapHaptic()
                            bluetooth.confirmPairing()
                        } label: {
                            Text("Code stimmt überein")
                        }
                        .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: EcosysTheme.controlCorner))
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
                                    .font(EcosysFont.captionStrong)
                            }
                        }
                        .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.controlCorner, foreground: ink))
                        .disabled(nfc.isScanning)
                        .accessibilityLabel("Mit NFC authentifizieren")
                        .accessibilityHint("Bestätigt diesen Sicherheitscode per NFC. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein.")
                        if let error = nfc.errorMessage {
                            EcosysBanner(text: error, symbol: "exclamationmark.triangle.fill", tone: .danger)
                        }
                        if let status = nfc.statusMessage {
                            EcosysBanner(text: status, symbol: "wave.3.right.circle.fill", tone: .accent)
                        }
                        Text("NFC auf dem iPhone liest nur. Das andere Gerät muss ein Android-Telefon mit eingeschaltetem NFC-Modus sein; iOS-Geräte können kein NFC-Tag emulieren.")
                            .font(EcosysFont.caption)
                            .foregroundStyle(EcosysTheme.faint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                  .padding(20)
                  .frame(maxWidth: 420)
                  .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                  .background(
                      Color(uiColor: EcosysTheme.cardTopColor),
                      in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                  )
                  .overlay {
                      RoundedRectangle(cornerRadius: 26, style: .continuous)
                          .strokeBorder(EcosysTheme.glassStrokeStrong, lineWidth: 1)
                  }
                  .shadow(color: EcosysTheme.shadow, radius: 30, x: 0, y: 16)
                  .padding(22)
                  .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                  .accessibilityElement(children: .contain)
                }
                .frame(maxWidth: .infinity)
                .defaultScrollAnchor(.center)
                .scrollBounceBehavior(.basedOnSize)
            }
            .zIndex(10)
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: bluetooth.pendingPairingCode)
        }
    }

    private var testSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("SICHERE TEXTNACHRICHT")

            TextField("Nachricht eingeben …", text: $draftMessage, axis: .vertical)
                .font(EcosysFont.body)
                .foregroundStyle(ink)
                .lineLimit(2...5)
                .padding(14)
                .background(Color(uiColor: EcosysTheme.surfaceColor), in: RoundedRectangle(cornerRadius: EcosysTheme.controlCorner, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: EcosysTheme.controlCorner, style: .continuous)
                        .strokeBorder(EcosysTheme.line, lineWidth: 1)
                }
                .accessibilityLabel("Sichere Textnachricht")

            Text("Senden über")
                .font(EcosysFont.section)
                .tracking(1.0)
                .foregroundStyle(EcosysTheme.muted)
            HStack(spacing: 10) {
                textRouteButton(.bluetooth)
                textRouteButton(.network)
            }

            Button {
                tapHaptic()
                guard let route = textSendRoute,
                      route == bluetooth.activeTransportRoute,
                      bluetooth.canSend else { return }
                bluetooth.sendText(draftMessage, via: route)
                draftMessage = ""
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "paperplane.fill")
                    Text("Verschlüsselt senden")
                    Spacer(minLength: 0)
                    Image(systemName: "lock.fill")
                        .font(EcosysFont.captionStrong)
                }
            }
            .buttonStyle(EcosysPrimaryButtonStyle(gradient: EcosysTheme.sendButtonGradient))
            .disabled(!canSendTextViaSelectedRoute || draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityHint("Wird ausschließlich über den gewählten Weg und den authentifizierten, verschlüsselten Noise-Kanal gesendet.")

            Text(textSendHint)
                .font(EcosysFont.caption)
                .foregroundStyle(EcosysTheme.muted)
                .padding(.leading, 3)
                .fixedSize(horizontal: false, vertical: true)

            if let lastMessage = bluetooth.lastMessage {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "text.bubble.fill")
                        .foregroundStyle(EcosysTheme.accent)
                        .accessibilityHidden(true)
                    Text(lastMessage)
                        .font(EcosysFont.mono)
                        .foregroundStyle(ink.opacity(0.9))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .liquidGlass(cornerRadius: EcosysTheme.innerCorner)
                .transition(.opacity.combined(with: .move(edge: .top)))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Letzte Nachricht: \(lastMessage)")
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: bluetooth.lastMessage)
    }

    private var knownPeersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            EcosysSectionLabel("BEKANNTE GERÄTE")

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Frühere Verbindungen")
                        .font(EcosysFont.bodyStrong)
                        .foregroundStyle(ink)
                    Spacer(minLength: 0)
                    if !bluetooth.nonBrowserKnownPeers.isEmpty {
                        Text("\(bluetooth.nonBrowserKnownPeers.count)")
                            .font(EcosysFont.captionStrong)
                            .monospacedDigit()
                            .foregroundStyle(EcosysTheme.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color(uiColor: EcosysTheme.accentSurfaceColor), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(Color(uiColor: EcosysTheme.accentLineColor), lineWidth: 1)
                            }
                            .accessibilityLabel("\(bluetooth.nonBrowserKnownPeers.count) bekannte Geräte")
                    }
                }

                if bluetooth.nonBrowserKnownPeers.isEmpty {
                    Text("Noch keine Geräte bekannt. Ein Eintrag entsteht erst nach sicherer Kopplung.")
                        .font(EcosysFont.footnote)
                        .foregroundStyle(EcosysTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(bluetooth.nonBrowserKnownPeers) { peer in
                        knownPeerRow(peer)
                    }

                    if unconfirmedPeerCount > 0 {
                        Button {
                            tapHaptic()
                            bluetooth.clearPeerHistory()
                        } label: {
                            Text("Verlauf leeren")
                        }
                        .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: EcosysTheme.innerCorner, foreground: ink))
                        .accessibilityHint("Entfernt Geräte, die du nicht bestätigt hast. Bestätigte Geräte bleiben im Verlauf.")
                    }
                }
            }
            .padding(EcosysTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(cornerRadius: EcosysTheme.cardCorner)

            Text("Eine lokale Freigabe ist keine kryptografische Geräteidentität. Sichere Kopplung wird noch integriert.")
                .font(EcosysFont.caption)
                .foregroundStyle(EcosysTheme.faint)
                .padding(.leading, 3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func knownPeerRow(_ peer: KnownPeer) -> some View {
        HStack(spacing: 12) {
            EcosysIconTile(
                symbol: peer.trusted ? "checkmark.seal.fill" : "person.crop.circle",
                tone: peer.trusted ? .success : .neutral,
                size: 38
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(peer.name)
                    .font(EcosysFont.footnoteStrong)
                    .foregroundStyle(ink)
                Text(peerDetail(peer))
                    .font(EcosysFont.caption)
                    .foregroundStyle(EcosysTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button {
                tapHaptic()
                bluetooth.setTrusted(peer.id, !peer.trusted)
            } label: {
                Text(peer.trusted ? "Freigabe entziehen" : "Lokal freigeben")
            }
            .buttonStyle(EcosysSecondaryButtonStyle(
                cornerRadius: EcosysTheme.innerCorner,
                foreground: peer.trusted ? EcosysTheme.muted : EcosysTheme.accent,
                fillsWidth: false
            ))
            .accessibilityHint(peer.trusted
                ? "Nimmt die lokale Freigabe für \(peer.name) zurück."
                : "Merkt sich \(peer.name) als lokal freigegeben. Das ist keine kryptografische Bestätigung.")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: EcosysTheme.cardFillColor), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(EcosysTheme.line, lineWidth: 1)
        }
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
        bluetooth.nonBrowserKnownPeers.filter { !$0.trusted }.count
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Image(systemName: "lock.shield")
                .accessibilityHidden(true)
            Text("Gerät zu Gerät. Kein Cloud-Konto nötig.")
        }
        .font(EcosysFont.captionMedium)
        .foregroundStyle(EcosysTheme.faint)
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func textRouteButton(_ route: EcosysSearchRoute) -> some View {
        let selected = textSendRoute == route
        if selected {
            Button {
                tapHaptic()
                textSendRoute = route
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: route.symbol)
                        .accessibilityHidden(true)
                    Text(route.title)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysPrimaryButtonStyle(cornerRadius: 15))
            .accessibilityLabel("Text senden über \(route.title), ausgewählt")
        } else {
            Button {
                tapHaptic()
                textSendRoute = route
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: route.symbol)
                        .accessibilityHidden(true)
                    Text(route.title)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(EcosysSecondaryButtonStyle(cornerRadius: 15, foreground: ink))
            .accessibilityLabel("Text senden über \(route.title)")
            .accessibilityHint("Wählt \(route.title) als Sendeweg für Textnachrichten.")
        }
    }

    private var canSendTextViaSelectedRoute: Bool {
        guard let route = textSendRoute else { return false }
        return bluetooth.canSend && bluetooth.activeTransportRoute == route
    }

    private var textSendHint: String {
        guard let route = textSendRoute else {
            return "Wähle Bluetooth oder Netzwerk als Sendeweg. Ecosys entscheidet nicht automatisch."
        }
        if bluetooth.canSend && bluetooth.activeTransportRoute == route {
            return "Sichere Verbindung über \(route.title) aktiv. Nachrichten werden verschlüsselt übertragen. Die Zustellung wird vom Gegenüber bestätigt."
        }
        if bluetooth.canSend {
            return "Die aktive Verbindung nutzt einen anderen Weg. Wähle den passenden Weg oder verbinde dich über \(route.title)."
        }
        return "Erst nach erfolgreicher Noise-XX-Authentifizierung über \(route.title) und Freigabe des verschlüsselten Datenkanals möglich."
    }

    private var statusTone: EcosysTone {
        if bluetooth.canSend { return .success }
        if bluetooth.isTransportConnected { return .warning }
        return bluetooth.isReady ? .accent : .warning
    }

    private var statusTitle: String {
        if bluetooth.isNoiseAuthenticated { return "Noise-XX authentifiziert · App-Daten gesperrt" }
        if bluetooth.isTransportConnected { return "Verbunden · sicherer Kanal fehlt" }
        return bluetooth.isReady ? "Bereit" : "Bluetooth nicht bereit – Netzwerk möglich"
    }

    private func tapHaptic() {
        EcosysHaptics.tap()
    }
}
