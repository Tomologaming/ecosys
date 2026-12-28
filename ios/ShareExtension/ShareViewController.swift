import UIKit
import UniformTypeIdentifiers

/// Share Extension handoff UI.
///
/// The extension never scans for Bluetooth devices, never opens a Noise
/// session and never transfers file bytes. It imports selected providers into
/// the protected App Group inbox, validates names/sizes/SHA-256, writes a
/// manifest and hands the job to the main app. The main app owns device
/// selection, SAS verification and the authenticated transfer.
final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let statusLabel = UILabel()
    private let contentCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let contentLabel = UILabel()
    private let securityCard = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
    private let shieldView = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
    private let openButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let panicButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private let scrollView = UIScrollView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let gradient = CAGradientLayer()

    private let accent = UIColor(red: 0.30, green: 0.78, blue: 0.98, alpha: 1)
    private let muted = UIColor(red: 0.69, green: 0.77, blue: 0.86, alpha: 1)

    private var inboxStore: ShareInboxStore?
    private var stagingDirectory: URL?
    private var pendingTransferID: String?
    private var importedItems: [ShareHandoffItem] = []
    private var providersToImport: [NSItemProvider] = []
    private var currentProviderIndex = 0
    private var totalImportedBytes: Int64 = 0
    private var isCancelled = false
    private var hasAttemptedAutoOpen = false

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        beginImport()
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
        subtitleLabel.attributedText = NSAttributedString(
            string: "PRIVAT. DIREKT. DEINS.",
            attributes: [.kern: 2]
        )

        statusLabel.text = "Geteilte Inhalte werden sicher importiert …"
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
        securityTitle.text = "Sichere Übergabe an die Haupt-App"
        securityTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        securityTitle.textColor = .white
        let securityDetail = UILabel()
        securityDetail.text = "Inhalte liegen nur im geschützten Ecosys-App-Group-Ordner. Geräteauswahl, Noise-XX-Handshake, SAS-Bestätigung und Dateiübertragung finden ausschließlich in der Ecosys-Haupt-App statt."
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

        styleButton(openButton, title: "In Ecosys öffnen", symbol: "arrow.up.forward.app.fill")
        openButton.isEnabled = false
        openButton.alpha = 0.48
        openButton.addTarget(self, action: #selector(openHostApp), for: .touchUpInside)

        styleButton(panicButton, title: "Panik · Auftrag löschen", symbol: "xmark.shield.fill", destructive: true)
        panicButton.addTarget(self, action: #selector(panic), for: .touchUpInside)

        closeButton.setTitle("Schließen · Auftrag bleibt erhalten", for: .normal)
        closeButton.setTitleColor(muted, for: .normal)
        closeButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        closeButton.addTarget(self, action: #selector(closeShare), for: .touchUpInside)

        hintLabel.text = "Die Haupt-App übernimmt den Auftrag auch dann, wenn sie vorher nicht geöffnet war. Schließen löscht den vorbereiteten Auftrag nicht."
        hintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = muted.withAlphaComponent(0.8)
        hintLabel.numberOfLines = 0
        hintLabel.textAlignment = .center

        let brandRow = UIStackView(arrangedSubviews: [brand, titleLabel])
        brandRow.axis = .horizontal
        brandRow.alignment = .center
        brandRow.spacing = 10
        let header = UIStackView(arrangedSubviews: [brandRow, subtitleLabel])
        header.axis = .vertical
        header.spacing = 5

        let stack = UIStackView(arrangedSubviews: [
            header, statusLabel, spinner, contentCard, securityCard, openButton, hintLabel, panicButton, closeButton
        ])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 16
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
            openButton.heightAnchor.constraint(equalToConstant: 52),
            panicButton.heightAnchor.constraint(equalToConstant: 48)
        ])
        stack.alpha = 0
        stack.transform = CGAffineTransform(translationX: 0, y: 14)
        UIView.animate(withDuration: 0.45, delay: 0.03, usingSpringWithDamping: 0.86, initialSpringVelocity: 0.3) {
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

    // MARK: - Import orchestration (main actor)

    private func beginImport() {
        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        providersToImport = providers
        guard !providers.isEmpty else {
            finishImport(error: "Kein teilbarer Inhalt gefunden.")
            return
        }
        guard providers.count <= ShareHandoffConstants.maxItems else {
            finishImport(error: "Es wurden zu viele Inhalte ausgewählt (maximal \(ShareHandoffConstants.maxItems)).")
            return
        }
        do {
            let store = try ShareInboxStore()
            store.purgeStaleStagingDirectories()
            let staging = try store.createStagingDirectory()
            inboxStore = store
            stagingDirectory = staging
            processNextProvider()
        } catch {
            finishImport(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func processNextProvider() {
        guard !isCancelled else { return }
        guard currentProviderIndex < providersToImport.count else {
            finalizeImport()
            return
        }
        guard let store = inboxStore, let staging = stagingDirectory else {
            finishImport(error: ShareHandoffError.appGroupUnavailable.localizedDescription)
            return
        }
        let provider = providersToImport[currentProviderIndex]
        let index = currentProviderIndex

        Self.importProvider(provider: provider, index: index, staging: staging, store: store) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.isCancelled else { return }
                switch result {
                case .success(let item):
                    let nextTotal = self.totalImportedBytes + item.byteCount
                    guard self.importedItems.count < ShareHandoffConstants.maxItems else {
                        self.finishImport(error: ShareHandoffError.tooManyItems.localizedDescription)
                        return
                    }
                    guard nextTotal <= ShareHandoffConstants.maxTotalBytes else {
                        self.finishImport(error: ShareHandoffError.totalTooLarge.localizedDescription)
                        return
                    }
                    self.importedItems.append(item)
                    self.totalImportedBytes = nextTotal
                    self.currentProviderIndex += 1
                    self.updateImportProgress()
                    self.processNextProvider()
                case .failure(let error):
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    self.finishImport(error: reason)
                }
            }
        }
    }

    private func updateImportProgress() {
        let processed = currentProviderIndex
        let total = providersToImport.count
        statusLabel.text = "Inhalte werden geprüft und sicher importiert (\(min(processed + 1, total)) von \(total)) …"
    }

    private func finalizeImport() {
        guard !isCancelled, let store = inboxStore, let staging = stagingDirectory else { return }
        guard !importedItems.isEmpty else {
            finishImport(error: "Kein unterstützter Datei-, Bild- oder Textinhalt gefunden.")
            return
        }
        let manifest = ShareHandoffManifest(
            version: ShareHandoffConstants.manifestVersion,
            transferId: UUID().uuidString.lowercased(),
            createdAtMillis: ShareHandoffValidator.nowMillis(),
            items: importedItems
        )
        do {
            try ShareHandoffValidator.validate(manifest)
            try store.finalizeStagingDirectory(staging, manifest: manifest)
            stagingDirectory = nil
            pendingTransferID = manifest.transferId
            spinner.stopAnimating()
            statusLabel.text = "Auftrag übernommen. Übergabe an die Ecosys-Haupt-App ist vorbereitet."
            let lines = manifest.items.map { item -> String in
                let size = ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file)
                return "• \(item.fileName) · \(size)"
            }
            contentLabel.text = lines.joined(separator: "\n")
            openButton.isEnabled = true
            openButton.alpha = 1
            hintLabel.text = "Wähle in der Ecosys-Haupt-App das Zielgerät. Schließen löscht den Auftrag nicht."
            attemptOpenHostAppIfNeeded()
        } catch {
            finishImport(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func finishImport(error: String) {
        spinner.stopAnimating()
        if let store = inboxStore, let staging = stagingDirectory {
            store.discardStagingDirectory(staging)
        }
        stagingDirectory = nil
        importedItems = []
        totalImportedBytes = 0
        statusLabel.text = error
        contentLabel.text = "Es wurde nichts an die Haupt-App übergeben."
        openButton.isEnabled = false
        openButton.alpha = 0.48
    }

    // MARK: - Background provider import (no UI work on provider queues)

    nonisolated private static func importProvider(
        provider: NSItemProvider,
        index: Int,
        staging: URL,
        store: ShareInboxStore,
        completion: @escaping (Result<ShareHandoffItem, Error>) -> Void
    ) {
        let fileLikeTypes = provider.registeredTypeIdentifiers.filter { isFileLikeType($0) }
        if let fileType = fileLikeTypes.first {
            provider.loadFileRepresentation(forTypeIdentifier: fileType) { url, error in
                if let url {
                    let result = Result<ShareHandoffItem, Error> {
                        try stageFile(
                            from: url,
                            provider: provider,
                            typeIdentifier: fileType,
                            index: index,
                            staging: staging,
                            store: store
                        )
                    }
                    DispatchQueue.main.async { completion(result) }
                    return
                }
                _ = error
                DispatchQueue.main.async {
                    importProviderFallback(
                        provider: provider,
                        index: index,
                        staging: staging,
                        store: store,
                        completion: completion
                    )
                }
            }
            return
        }
        importProviderFallback(
            provider: provider,
            index: index,
            staging: staging,
            store: store,
            completion: completion
        )
    }

    nonisolated private static func importProviderFallback(
        provider: NSItemProvider,
        index: Int,
        staging: URL,
        store: ShareInboxStore,
        completion: @escaping (Result<ShareHandoffItem, Error>) -> Void
    ) {
        // 1. A provider may only expose a file URL.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let url = item as? URL, url.isFileURL else {
                    DispatchQueue.main.async {
                        completion(.failure(ShareHandoffError.missingFile))
                    }
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                let result = Result<ShareHandoffItem, Error> {
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try stageFile(
                        from: url,
                        provider: provider,
                        typeIdentifier: provider.registeredTypeIdentifiers.first ?? UTType.data.identifier,
                        index: index,
                        staging: staging,
                        store: store
                    )
                }
                DispatchQueue.main.async { completion(result) }
            }
            return
        }

        // 2. Plain text fallback (Notes, Safari selections, etc.).
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                let result = Result<ShareHandoffItem, Error> {
                    let text: String?
                    if let string = item as? String {
                        text = string
                    } else if let attributed = item as? NSAttributedString {
                        text = attributed.string
                    } else if let data = item as? Data {
                        text = String(data: data, encoding: .utf8)
                    } else {
                        text = nil
                    }
                    guard let text, !text.isEmpty, let data = text.data(using: .utf8) else {
                        throw ShareHandoffError.missingFile
                    }
                    guard Int64(data.count) <= ShareHandoffConstants.maxTextBytes else {
                        throw ShareHandoffError.itemTooLarge
                    }
                    let itemID = UUID().uuidString.lowercased()
                    let destination = try store.stagedItemURL(in: staging, itemID: itemID)
                    let written = try ShareHandoffFileIO.writeBounded(
                        data,
                        to: destination,
                        maxBytes: ShareHandoffConstants.maxTextBytes
                    )
                    let name = ShareHandoffValidator.sanitizeFileName("Text-\(index + 1).txt", fallbackExtension: "txt")
                    return ShareHandoffItem(
                        id: itemID,
                        fileName: name,
                        contentType: "text/plain",
                        byteCount: written.byteCount,
                        sha256: written.sha256,
                        kind: .text
                    )
                }
                DispatchQueue.main.async { completion(result) }
            }
            return
        }

        // 3. Data fallback for images/movies/other binary providers that did not
        //    expose a file representation.
        let dataType = provider.registeredTypeIdentifiers.first(where: { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url)
        }) ?? UTType.data.identifier
        _ = provider.loadDataRepresentation(forTypeIdentifier: dataType) { data, _ in
            guard let data, !data.isEmpty else {
                DispatchQueue.main.async {
                    completion(.failure(ShareHandoffError.missingFile))
                }
                return
            }
            let result = Result<ShareHandoffItem, Error> {
                guard Int64(data.count) <= ShareHandoffConstants.maxFileBytes else {
                    throw ShareHandoffError.itemTooLarge
                }
                let type = UTType(dataType)
                let fallbackExt = type?.preferredFilenameExtension ?? "bin"
                let fallbackName = type?.conforms(to: .image) == true
                    ? "Bild-\(index + 1).\(fallbackExt)"
                    : "Datei-\(index + 1).\(fallbackExt)"
                let rawName = provider.suggestedName ?? fallbackName
                let name = ShareHandoffValidator.sanitizeFileName(rawName, fallbackExtension: fallbackExt)
                let mime = type?.preferredMIMEType ?? mimeTypeForFileName(name)
                let contentType = ShareHandoffValidator.isValidContentType(mime) ? mime : "application/octet-stream"
                let itemID = UUID().uuidString.lowercased()
                let destination = try store.stagedItemURL(in: staging, itemID: itemID)
                let written = try ShareHandoffFileIO.writeBounded(
                    data,
                    to: destination,
                    maxBytes: ShareHandoffConstants.maxFileBytes
                )
                return ShareHandoffItem(
                    id: itemID,
                    fileName: name,
                    contentType: contentType,
                    byteCount: written.byteCount,
                    sha256: written.sha256,
                    kind: .file
                )
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    nonisolated private static func isFileLikeType(_ identifier: String) -> Bool {
        guard let type = UTType(identifier) else { return false }
        if type.conforms(to: .url) { return false }
        return type.conforms(to: .data)
            || type.conforms(to: .content)
            || type.conforms(to: .image)
            || type.conforms(to: .movie)
            || type.conforms(to: .audio)
            || type.conforms(to: .text)
            || type.conforms(to: .pdf)
    }

    nonisolated private static func mimeTypeForFileName(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType else {
            return "application/octet-stream"
        }
        return mime
    }

    nonisolated private static func stageFile(
        from sourceURL: URL,
        provider: NSItemProvider,
        typeIdentifier: String,
        index: Int,
        staging: URL,
        store: ShareInboxStore
    ) throws -> ShareHandoffItem {
        let type = UTType(typeIdentifier)
        let fallbackExt = type?.preferredFilenameExtension
        let rawName = provider.suggestedName ?? sourceURL.lastPathComponent
        let name = ShareHandoffValidator.sanitizeFileName(
            rawName.isEmpty ? "Datei-\(index + 1)" : rawName,
            fallbackExtension: fallbackExt
        )
        let mime = type?.preferredMIMEType ?? mimeTypeForFileName(name)
        let contentType = ShareHandoffValidator.isValidContentType(mime) ? mime : "application/octet-stream"
        let itemID = UUID().uuidString.lowercased()
        let destination = try store.stagedItemURL(in: staging, itemID: itemID)
        let written = try ShareHandoffFileIO.copyBounded(
            from: sourceURL,
            to: destination,
            maxBytes: ShareHandoffConstants.maxFileBytes
        )
        return ShareHandoffItem(
            id: itemID,
            fileName: name,
            contentType: contentType,
            byteCount: written.byteCount,
            sha256: written.sha256,
            kind: .file
        )
    }

    // MARK: - Actions

    private func hostAppURL() -> URL? {
        guard let transferID = pendingTransferID,
              ShareHandoffValidator.isValidTransferID(transferID) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "ecosys"
        components.host = "transfer"
        components.path = "/\(transferID)"
        return components.url
    }

    private func attemptOpenHostAppIfNeeded() {
        guard !hasAttemptedAutoOpen else { return }
        hasAttemptedAutoOpen = true
        guard let url = hostAppURL() else { return }
        // Best effort only. iOS does not guarantee that a Share Extension may
        // open its containing app; the App Group job remains pending either way
        // and is picked up the next time the main app becomes active.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, !self.isCancelled else { return }
            self.extensionContext?.open(url, completionHandler: { _ in })
        }
    }

    @objc private func openHostApp() {
        guard let url = hostAppURL() else { return }
        extensionContext?.open(url, completionHandler: { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                if !success {
                    self.hintLabel.text = "iOS hat das automatische Öffnen nicht erlaubt. Öffne die Ecosys-App manuell; der Auftrag wartet dort sicher."
                }
            }
        })
    }

    @objc private func closeShare() {
        isCancelled = true
        // Closing must keep a finalized pending job. Only an unfinished staging
        // directory is cleaned up here.
        if pendingTransferID == nil, let store = inboxStore, let staging = stagingDirectory {
            store.discardStagingDirectory(staging)
        }
        stagingDirectory = nil
        extensionContext?.completeRequest(returningItems: nil)
    }

    @objc private func panic() {
        isCancelled = true
        if let store = inboxStore {
            if let staging = stagingDirectory {
                store.discardStagingDirectory(staging)
            }
            if let transferID = pendingTransferID {
                // Only delete a job that is still pending. A job already claimed
                // by the main app belongs to the main app's transfer coordinator.
                store.deletePendingJob(transferId: transferID)
            }
        }
        stagingDirectory = nil
        pendingTransferID = nil
        importedItems = []
        totalImportedBytes = 0
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        extensionContext?.cancelRequest(withError: NSError(domain: "EcosysShare", code: NSUserCancelledError))
    }
}
