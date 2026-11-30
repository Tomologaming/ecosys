import UIKit
import UniformTypeIdentifiers
import CoreBluetooth

private struct ImportedShare {
    var text: String?
    var imageCount = 0
    var totalBytes = 0
    var temporaryDirectory: URL?
}

final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let statusLabel = UILabel()
    private let contentCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let contentLabel = UILabel()
    private let shieldView = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
    private let sendButton = UIButton(type: .system)
    private let panicButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let scanButton = UIButton(type: .system)
    private let bluetoothStatusLabel = UILabel()
    private let devicesStack = UIStackView()
    private let scrollView = UIScrollView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let gradient = CAGradientLayer()
    private var imported = ImportedShare()
    private var isCancelled = false
    private var temporaryFiles: [URL] = []
    private var central: CBCentralManager!
    private var discoveredDevices: [UUID: (name: String, peripheral: CBPeripheral)] = [:]
    private var selectedDeviceID: UUID?
    private var scanGeneration = 0
    private let ecosysServiceUUID = CBUUID(string: "6E6F4D4F-0002-4D4F-4D4F-45434F595300")

    private let accent = UIColor(red: 0.30, green: 0.78, blue: 0.98, alpha: 1)
    private let muted = UIColor(red: 0.69, green: 0.77, blue: 0.86, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        central = CBCentralManager(delegate: self, queue: .main)
        importSelectedContent()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        gradient.frame = view.bounds
    }

    private func buildInterface() {
        view.backgroundColor = UIColor(red: 0.035, green: 0.065, blue: 0.12, alpha: 1)
        gradient.colors = [
            UIColor(red: 0.035, green: 0.09, blue: 0.17, alpha: 1).cgColor,
            UIColor(red: 0.055, green: 0.12, blue: 0.21, alpha: 1).cgColor,
            UIColor(red: 0.025, green: 0.045, blue: 0.09, alpha: 1).cgColor
        ]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        view.layer.insertSublayer(gradient, at: 0)

        let brand = UIImageView(image: UIImage(systemName: "point.3.connected.trianglepath.dotted"))
        brand.tintColor = accent
        brand.contentMode = .scaleAspectFit
        brand.translatesAutoresizingMaskIntoConstraints = false
        brand.widthAnchor.constraint(equalToConstant: 30).isActive = true
        brand.heightAnchor.constraint(equalToConstant: 30).isActive = true

        titleLabel.text = "Ecosys"
        titleLabel.font = .systemFont(ofSize: 28, weight: .bold)
        titleLabel.textColor = .white
        subtitleLabel.text = "PRIVAT. DIREKT. DEINS."
        subtitleLabel.font = .systemFont(ofSize: 10, weight: .bold)
        subtitleLabel.textColor = accent
        subtitleLabel.attributedText = NSAttributedString(string: "PRIVAT. DIREKT. DEINS.", attributes: [.kern: 2])

        statusLabel.text = "Geteilten Inhalt wird vorbereitet …"
        statusLabel.font = .systemFont(ofSize: 14, weight: .medium)
        statusLabel.textColor = muted
        statusLabel.numberOfLines = 0

        contentLabel.font = .systemFont(ofSize: 14, weight: .medium)
        contentLabel.textColor = .white
        contentLabel.numberOfLines = 0
        contentCard.layer.cornerRadius = 20
        contentCard.clipsToBounds = true
        contentCard.layer.borderWidth = 1
        contentCard.layer.borderColor = UIColor.white.withAlphaComponent(0.12).cgColor
        contentCard.contentView.addSubview(contentLabel)
        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            contentLabel.leadingAnchor.constraint(equalTo: contentCard.contentView.leadingAnchor, constant: 18),
            contentLabel.trailingAnchor.constraint(equalTo: contentCard.contentView.trailingAnchor, constant: -18),
            contentLabel.topAnchor.constraint(equalTo: contentCard.contentView.topAnchor, constant: 18),
            contentLabel.bottomAnchor.constraint(equalTo: contentCard.contentView.bottomAnchor, constant: -18)
        ])

        shieldView.tintColor = accent
        shieldView.contentMode = .scaleAspectFit
        shieldView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)

        let securityTitle = UILabel()
        securityTitle.text = "Sicherheitsstatus"
        securityTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        securityTitle.textColor = .white
        let securityDetail = UILabel()
        securityDetail.text = "Lokale Vorschau aktiv · verschlüsselte Gerätesitzung noch nicht verfügbar"
        securityDetail.font = .systemFont(ofSize: 12)
        securityDetail.textColor = muted
        securityDetail.numberOfLines = 0
        let securityStack = UIStackView(arrangedSubviews: [securityTitle, securityDetail])
        securityStack.axis = .vertical
        securityStack.spacing = 4
        let securityRow = UIStackView(arrangedSubviews: [shieldView, securityStack])
        securityRow.axis = .horizontal
        securityRow.alignment = .center
        securityRow.spacing = 12
        securityRow.translatesAutoresizingMaskIntoConstraints = false
        let securityCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        securityCard.layer.cornerRadius = 18
        securityCard.clipsToBounds = true
        securityCard.contentView.addSubview(securityRow)
        NSLayoutConstraint.activate([
            securityRow.leadingAnchor.constraint(equalTo: securityCard.contentView.leadingAnchor, constant: 16),
            securityRow.trailingAnchor.constraint(equalTo: securityCard.contentView.trailingAnchor, constant: -16),
            securityRow.topAnchor.constraint(equalTo: securityCard.contentView.topAnchor, constant: 14),
            securityRow.bottomAnchor.constraint(equalTo: securityCard.contentView.bottomAnchor, constant: -14),
            shieldView.widthAnchor.constraint(equalToConstant: 30),
            shieldView.heightAnchor.constraint(equalToConstant: 30)
        ])

        spinner.color = accent
        spinner.startAnimating()

        let devicesTitle = UILabel()
        devicesTitle.text = "GERÄTE IN DER NÄHE"
        devicesTitle.font = .systemFont(ofSize: 10, weight: .bold)
        devicesTitle.textColor = accent
        devicesTitle.attributedText = NSAttributedString(string: "GERÄTE IN DER NÄHE", attributes: [.kern: 1.5])
        bluetoothStatusLabel.text = "Bluetooth wird initialisiert …"
        bluetoothStatusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        bluetoothStatusLabel.textColor = muted
        bluetoothStatusLabel.numberOfLines = 0
        devicesStack.axis = .vertical
        devicesStack.spacing = 8
        styleButton(scanButton, title: "Erneut suchen", symbol: "arrow.clockwise")
        scanButton.addTarget(self, action: #selector(scanAgain), for: .touchUpInside)
        let discoveryStack = UIStackView(arrangedSubviews: [devicesTitle, bluetoothStatusLabel, devicesStack, scanButton])
        discoveryStack.axis = .vertical
        discoveryStack.spacing = 10
        discoveryStack.translatesAutoresizingMaskIntoConstraints = false
        let discoveryCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        discoveryCard.layer.cornerRadius = 18
        discoveryCard.clipsToBounds = true
        discoveryCard.contentView.addSubview(discoveryStack)
        NSLayoutConstraint.activate([
            discoveryStack.leadingAnchor.constraint(equalTo: discoveryCard.contentView.leadingAnchor, constant: 16),
            discoveryStack.trailingAnchor.constraint(equalTo: discoveryCard.contentView.trailingAnchor, constant: -16),
            discoveryStack.topAnchor.constraint(equalTo: discoveryCard.contentView.topAnchor, constant: 16),
            discoveryStack.bottomAnchor.constraint(equalTo: discoveryCard.contentView.bottomAnchor, constant: -16),
            scanButton.heightAnchor.constraint(equalToConstant: 42)
        ])

        styleButton(sendButton, title: "Sicheres Senden", symbol: "arrow.up.right")
        sendButton.isEnabled = false
        sendButton.alpha = 0.48
        sendButton.addTarget(self, action: #selector(sendUnavailable), for: .touchUpInside)
        styleButton(panicButton, title: "Panik · abbrechen & löschen", symbol: "xmark.shield.fill", destructive: true)
        panicButton.addTarget(self, action: #selector(panic), for: .touchUpInside)
        closeButton.setTitle("Schließen", for: .normal)
        closeButton.setTitleColor(muted, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        closeButton.addTarget(self, action: #selector(closeShare), for: .touchUpInside)

        let brandRow = UIStackView(arrangedSubviews: [brand, titleLabel])
        brandRow.axis = .horizontal
        brandRow.alignment = .center
        brandRow.spacing = 10
        let header = UIStackView(arrangedSubviews: [brandRow, subtitleLabel])
        header.axis = .vertical
        header.spacing = 5

        let stack = UIStackView(arrangedSubviews: [
            header, statusLabel, spinner, contentCard, discoveryCard, securityCard, sendButton, panicButton, closeButton
        ])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 18
        stack.setCustomSpacing(26, after: header)
        stack.setCustomSpacing(8, after: statusLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -44),
            sendButton.heightAnchor.constraint(equalToConstant: 52),
            panicButton.heightAnchor.constraint(equalToConstant: 48)
        ])
        stack.alpha = 0
        stack.transform = CGAffineTransform(translationX: 0, y: 14)
        UIView.animate(withDuration: 0.55, delay: 0.05, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.3) {
            stack.alpha = 1
            stack.transform = .identity
        }
    }

    private func styleButton(_ button: UIButton, title: String, symbol: String, destructive: Bool = false) {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 9
        config.cornerStyle = .large
        config.baseBackgroundColor = destructive
            ? UIColor.systemRed.withAlphaComponent(0.18)
            : UIColor(red: 0.12, green: 0.48, blue: 0.68, alpha: 1)
        config.baseForegroundColor = destructive ? UIColor.systemRed : .white
        button.configuration = config
        button.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
    }

    @objc private func scanAgain() {
        guard central.state == .poweredOn else {
            bluetoothStatusLabel.text = bluetoothUnavailableMessage(for: central.state)
            return
        }
        scanForEcosysDevices()
    }

    private func scanForEcosysDevices() {
        guard central.state == .poweredOn else { return }
        scanGeneration += 1
        let generation = scanGeneration
        discoveredDevices.removeAll()
        selectedDeviceID = nil
        renderDiscoveredDevices()
        bluetoothStatusLabel.text = "Suche nach Ecosys-Geräten …"
        scanButton.isEnabled = false
        scanButton.alpha = 0.6
        central.stopScan()
        // Match BluetoothManager: scan without a service filter because some Windows
        // BLE stacks omit the service UUID from the first advertisement.
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.scanGeneration == generation else { return }
            self.central.stopScan()
            self.scanButton.isEnabled = true
            self.scanButton.alpha = 1
            self.bluetoothStatusLabel.text = self.discoveredDevices.isEmpty
                ? "Keine Ecosys-Geräte gefunden. Prüfe Bluetooth auf dem anderen Gerät."
                : "\(self.discoveredDevices.count) Ecosys-Gerät(e) gefunden · noch nicht authentifiziert"
        }
    }

    private func bluetoothUnavailableMessage(for state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return "Bluetooth ist ausgeschaltet."
        case .unauthorized: return "Bluetooth-Berechtigung fehlt. Bitte in iOS-Einstellungen erlauben."
        case .unsupported: return "Bluetooth LE wird nicht unterstützt."
        case .resetting, .unknown: return "Bluetooth wird initialisiert …"
        case .poweredOn: return "Bluetooth bereit."
        @unknown default: return "Bluetooth-Status nicht verfügbar."
        }
    }

    private func renderDiscoveredDevices() {
        devicesStack.arrangedSubviews.forEach { view in
            devicesStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let sorted = discoveredDevices.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        guard !sorted.isEmpty else {
            let empty = UILabel()
            empty.text = "Noch keine Geräte gefunden"
            empty.font = .systemFont(ofSize: 12)
            empty.textColor = muted
            devicesStack.addArrangedSubview(empty)
            return
        }
        for item in sorted {
            let id = item.peripheral.identifier
            var config = UIButton.Configuration.filled()
            config.cornerStyle = .large
            config.image = UIImage(systemName: "laptopcomputer.and.iphone")
            config.imagePadding = 10
            config.title = item.name
            config.subtitle = selectedDeviceID == id
                ? "Ausgewählt · noch nicht authentifiziert"
                : "Bluetooth LE · noch nicht authentifiziert"
            config.baseBackgroundColor = selectedDeviceID == id
                ? accent.withAlphaComponent(0.22)
                : UIColor.white.withAlphaComponent(0.06)
            config.baseForegroundColor = .white
            config.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 12, bottom: 11, trailing: 12)
            let button = UIButton(configuration: config)
            button.contentHorizontalAlignment = .leading
            button.addAction(UIAction { [weak self] _ in
                self?.selectedDeviceID = id
                self?.renderDiscoveredDevices()
                self?.bluetoothStatusLabel.text = "\(item.name) ausgewählt. Eine sichere Sitzung ist noch nicht verfügbar."
            }, for: .touchUpInside)
            devicesStack.addArrangedSubview(button)
        }
    }

    private func importSelectedContent() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        let group = DispatchGroup()
        let lock = NSLock()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("EcosysShare-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            imported.temporaryDirectory = directory
        } catch {
            showImportError("Temporärer Speicher konnte nicht vorbereitet werden.")
            return
        }

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] item, error in
                    defer { group.leave() }
                    guard let self, !self.isCancelled, error == nil else { return }
                    let value = (item as? String) ?? (item as? NSString).map { $0 as String }
                    guard let value, !value.isEmpty, value.utf8.count <= 1_048_576 else { return }
                    lock.lock()
                    self.imported.text = [self.imported.text, value].compactMap { $0 }.joined(separator: "\n")
                    lock.unlock()
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { [weak self] item, error in
                    defer { group.leave() }
                    guard let self, !self.isCancelled, error == nil else { return }
                    do {
                        let data: Data
                        if let url = item as? URL { data = try Data(contentsOf: url) }
                        else if let image = item as? UIImage, let jpeg = image.jpegData(compressionQuality: 0.92) { data = jpeg }
                        else if let imageData = item as? Data { data = imageData }
                        else { return }
                        guard !data.isEmpty, data.count <= 25 * 1024 * 1024 else { return }
                        let file = directory.appendingPathComponent(UUID().uuidString + ".image")
                        try data.write(to: file, options: .atomic)
                        lock.lock()
                        self.temporaryFiles.append(file)
                        self.imported.imageCount += 1
                        self.imported.totalBytes += data.count
                        lock.unlock()
                    } catch { }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.spinner.stopAnimating()
            guard self.imported.text != nil || self.imported.imageCount > 0 else {
                self.showImportError("Kein unterstützter Text- oder Bildinhalt gefunden. Einzelne Dateien können zu groß sein.")
                return
            }
            let textSummary = self.imported.text.map { "Text · \($0.count) Zeichen" }
            let imageSummary = self.imported.imageCount > 0 ? "\(self.imported.imageCount) Bild(er) · \(ByteCountFormatter.string(fromByteCount: Int64(self.imported.totalBytes), countStyle: .file))" : nil
            self.contentLabel.text = [textSummary, imageSummary].compactMap { $0 }.joined(separator: "\n")
            self.statusLabel.text = "Inhalt bereit. Wähle ein gefundenes Ecosys-Gerät aus."
            self.sendButton.isEnabled = false
            self.sendButton.alpha = 0.48
            UIView.transition(with: self.contentLabel, duration: 0.3, options: .transitionCrossDissolve) { }
        }
    }

    private func showImportError(_ message: String) {
        DispatchQueue.main.async {
            self.spinner.stopAnimating()
            self.statusLabel.text = message
            self.contentLabel.text = "Es wurde nichts gesendet."
        }
    }

    @objc private func sendUnavailable() {
        let alert = UIAlertController(title: "Noch nicht verfügbar", message: "Ecosys aktiviert das Senden erst, wenn die Geräteverbindung authentifiziert und verschlüsselt ist.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    @objc private func closeShare() {
        isCancelled = true
        if let directory = imported.temporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        extensionContext?.completeRequest(returningItems: nil)
    }

    @objc private func panic() {
        isCancelled = true
        central.stopScan()
        temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        if let directory = imported.temporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        imported.text = nil
        imported.imageCount = 0
        imported.totalBytes = 0
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        extensionContext?.cancelRequest(withError: NSError(domain: "EcosysShare", code: NSUserCancelledError))
    }
}

extension ShareViewController: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothStatusLabel.text = bluetoothUnavailableMessage(for: central.state)
        if central.state == .poweredOn {
            scanForEcosysDevices()
        } else {
            central.stopScan()
            scanButton.isEnabled = false
            scanButton.alpha = 0.5
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasEcosysService = advertisedServices.contains(ecosysServiceUUID)
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let advertisedName = localName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = advertisedName?.isEmpty == false ? advertisedName! : (peripheral.name ?? "Ecosys device")
        let hasEcosysName = advertisedName?.localizedCaseInsensitiveCompare("Ecosys") == .orderedSame
        guard hasEcosysService || hasEcosysName else { return }
        guard discoveredDevices[peripheral.identifier] == nil else { return }
        discoveredDevices[peripheral.identifier] = (name, peripheral)
        renderDiscoveredDevices()
        bluetoothStatusLabel.text = "\(discoveredDevices.count) Ecosys-Gerät(e) gefunden"
    }
}
