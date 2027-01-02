import SwiftUI
import UniformTypeIdentifiers

enum SidebarSelection: Hashable {
    case receive
    case files
    case device(String)
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared
    @State private var selection: SidebarSelection? = .receive
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 340)
        } detail: {
            detailView
                .frame(minWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .sheet(item: $model.incomingOfferPrompt) { prompt in
                    IncomingOfferSheet(prompt: prompt)
                        .environmentObject(model)
                }
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        Label(l10n.t("files.dropHint"), systemImage: "arrow.down.doc")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .sheet(item: $model.pairingPrompt) { prompt in
            PairingSheet(prompt: prompt)
                .environmentObject(model)
        }
        .alert(l10n.t("common.error"), isPresented: Binding(
            get: { model.alertMessage != nil },
            set: { if !$0 { model.alertMessage = nil } }
        )) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .toolbar { toolbarContent }
        .task {
            if model.devices.isEmpty {
                model.scan()
            }
        }
    }

    @ViewBuilder private var detailView: some View {
        switch selection {
        case .receive, .none:
            ReceiveView()
        case .files:
            FilesView()
        case .device(let id):
            if let device = model.devices.first(where: { $0.id == id })
                ?? (model.activePeer?.id == id ? model.activePeer : nil) {
                DeviceView(device: device)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(l10n.t("device.idle")).font(.title3.weight(.semibold))
                    Text(l10n.t("sidebar.noDevices"))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
            }
        }
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                model.scan()
            } label: {
                Label(l10n.t("toolbar.scan"), systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning)
            .help(l10n.t("menu.device.scan"))

            Button {
                model.pickFiles()
            } label: {
                Label(l10n.t("toolbar.addFiles"), systemImage: "plus")
            }
            .help(l10n.t("menu.file.addFiles"))

            if isSessionActive {
                Button {
                    model.disconnect()
                } label: {
                    Label(l10n.t("toolbar.disconnect"), systemImage: "xmark.circle")
                }
                .help(l10n.t("menu.device.disconnect"))
            }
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

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                defer { group.leave() }
                if let data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    lock.lock()
                    urls.append(url)
                    lock.unlock()
                }
            }
        }
        guard accepted else { return false }
        group.notify(queue: .main) {
            lock.lock()
            let resolved = urls
            lock.unlock()
            model.addFiles(resolved)
        }
        return true
    }
}

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared
    @Binding var selection: SidebarSelection?

    var body: some View {
        List(selection: $selection) {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l10n.t("sidebar.thisMac"))
                        Text(listenerSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "tray.and.arrow.down")
                }
                .tag(SidebarSelection.receive)
            } header: {
                Text(l10n.t("sidebar.receive"))
            }

            Section {
                if model.isScanning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(l10n.t("sidebar.scanning")).foregroundStyle(.secondary)
                    }
                }
                ForEach(model.devices) { device in
                    DeviceRow(device: device)
                        .tag(SidebarSelection.device(device.id))
                        .contextMenu {
                            Button(l10n.t("device.connect")) {
                                model.select(device: device)
                                model.connect(to: device)
                            }
                            Button(l10n.t("device.sendFiles")) {
                                model.sendQueuedFiles(to: device)
                            }
                            .disabled(model.outgoingQueue.isEmpty || model.isTransferActive)
                        }
                }
                if model.devices.isEmpty && !model.isScanning {
                    Text(l10n.t("sidebar.noDevices"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(l10n.t("sidebar.rescan")) { model.scan() }
                        .buttonStyle(.link)
                }
                Button {
                    model.scan()
                } label: {
                    Label(l10n.t("sidebar.scan"), systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(model.isScanning)
            } header: {
                Text(l10n.t("sidebar.devices"))
            }

            Section {
                Label {
                    HStack {
                        Text(l10n.t("sidebar.filesBadge"))
                        Spacer()
                        if !model.outgoingQueue.isEmpty {
                            Text("\(model.outgoingQueue.count)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                    }
                } icon: {
                    Image(systemName: "doc.on.doc")
                }
                .tag(SidebarSelection.files)
            } header: {
                Text(l10n.t("sidebar.files"))
            }
        }
        .listStyle(.sidebar)
        .onChange(of: model.selectedDeviceID) { _, newValue in
            if let newValue, model.devices.contains(where: { $0.id == newValue }) || model.activePeer?.id == newValue {
                selection = .device(newValue)
            }
        }
        .onChange(of: selection) { _, newValue in
            if case .device(let id) = newValue {
                model.selectedDeviceID = id
            }
        }
    }

    private var listenerSubtitle: String {
        switch model.listenerState {
        case .starting:
            return l10n.f("sidebar.listening", String(LANProtocol.defaultPort))
        case .ready(let port):
            return l10n.f("sidebar.listening", String(port))
        case .unavailable:
            return l10n.t("sidebar.listenerUnavailable")
        }
    }
}

struct DeviceRow: View {
    @EnvironmentObject private var model: AppModel
    let device: DiscoveredDevice

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: deviceSymbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.name).lineLimit(1)
                Text("\(model.platformLabel(device.platform)) · \(device.host)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if model.selectedDeviceID == device.id && isSessionActive {
                Image(systemName: model.isAuthenticated ? "lock.fill" : "lock.rotation")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel(L10n.shared.t("device.status"))
            }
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

    private var deviceSymbol: String {
        switch device.platform.lowercased() {
        case "windows": return "pc"
        case "ios", "ipados": return "iphone"
        case "android": return "phone"
        default: return "laptopcomputer"
        }
    }
}

/// Shared card surface with a title label.
struct Card<Content: View>: View {
    let title: String
    let systemImage: String?
    let content: () -> Content

    init(title: String, systemImage: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            if let systemImage {
                Label(title, systemImage: systemImage).font(.headline)
            } else {
                Text(title).font(.headline)
            }
        }
    }
}

/// Compact connection status shown at the top of each detail view.
struct SessionBanner: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        if let text = statusText {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if canDisconnect {
                    Button(l10n.t("device.disconnect")) {
                        model.disconnect()
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var statusText: String? {
        switch model.connectionState {
        case .idle:
            return nil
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
        case .closed(let reason):
            return l10n.f("device.closed", reason)
        }
    }

    private var symbol: String {
        switch model.connectionState {
        case .authenticated: return "lock.fill"
        case .closed: return "exclamationmark.triangle"
        case .idle: return "circle"
        default: return "lock.rotation"
        }
    }

    private var tint: Color {
        switch model.connectionState {
        case .authenticated: return .accentColor
        case .closed: return .orange
        default: return .secondary
        }
    }

    private var canDisconnect: Bool {
        switch model.connectionState {
        case .connecting, .handshaking, .pairing, .authenticating, .authenticated:
            return true
        default:
            return false
        }
    }
}

func formatBytes(_ bytes: UInt64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    return formatter.string(fromByteCount: Int64(clamping: bytes))
}
