import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share Extension for the small foreground transfer view ("Filesheet").
///
/// No App Group is used. Selected providers are copied into a private,
/// temporary session directory owned by this extension, validated (names,
/// limits, SHA-256) and transferred directly from here over the authenticated
/// Noise session. The main app is neither launched nor needed for the handoff.
final class ShareViewController: UIViewController {
    private let limits = ShareOutgoingLimits.shareSheet
    private var ink: UIColor { EcosysTheme.inkColor }
    private var blue: UIColor { EcosysTheme.blueColor }

    private let importContainer = UIView()
    private let gradient = CAGradientLayer()
    private let glowTop = CAGradientLayer()
    private let glowBottom = CAGradientLayer()
    private let scrollView = UIScrollView()
    private let importCard = UIView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let hintLabel = UILabel()
    private let cancelButton = UIButton(type: .system)

    private var localStore: ShareInboxStore?
    private var sessionDirectory: URL?
    private var stagingDirectory: URL?
    private var importedItems: [ShareHandoffItem] = []
    private var providersToImport: [NSItemProvider] = []
    private var currentProviderIndex = 0
    private var totalImportedBytes: Int64 = 0
    private var isCancelled = false
    private var isClosing = false
    private var hasShownImportError = false
    private var transferModel: ShareSheetTransferModel?
    private var hostingController: UIHostingController<ShareSheetTransferView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        buildImportInterface()
        _ = registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: ShareViewController, _) in
            controller.applyAppearance()
        }
        beginImport()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = importContainer.bounds
        gradient.frame = bounds
        let glowSize = max(bounds.width, bounds.height) * 0.85
        glowTop.frame = CGRect(
            x: bounds.maxX - glowSize * 0.62,
            y: -glowSize * 0.42,
            width: glowSize,
            height: glowSize
        )
        glowBottom.frame = CGRect(
            x: -glowSize * 0.45,
            y: bounds.maxY - glowSize * 0.55,
            width: glowSize,
            height: glowSize
        )
    }

    private func applyAppearance() {
        let traits = traitCollection
        view.backgroundColor = EcosysTheme.importBackgroundColor.resolvedColor(with: traits)
        gradient.colors = [
            EcosysTheme.backgroundTopColor.resolvedColor(with: traits).cgColor,
            EcosysTheme.backgroundMiddleColor.resolvedColor(with: traits).cgColor,
            EcosysTheme.backgroundBottomColor.resolvedColor(with: traits).cgColor
        ]
        let accent = EcosysTheme.accentStrongColor.resolvedColor(with: traits)
        glowTop.colors = [accent.withAlphaComponent(0.26).cgColor, accent.withAlphaComponent(0).cgColor]
        let teal = EcosysTheme.tealColor.resolvedColor(with: traits)
        glowBottom.colors = [teal.withAlphaComponent(0.20).cgColor, teal.withAlphaComponent(0).cgColor]

        titleLabel.textColor = ink
        subtitleLabel.textColor = EcosysTheme.mutedColor.resolvedColor(with: traits)
        statusLabel.textColor = hasShownImportError
            ? EcosysTheme.dangerColor.resolvedColor(with: traits)
            : EcosysTheme.inkColor.resolvedColor(with: traits).withAlphaComponent(0.9)
        hintLabel.textColor = EcosysTheme.mutedColor.resolvedColor(with: traits)
        cancelButton.setTitleColor(EcosysTheme.dangerColor.resolvedColor(with: traits), for: .normal)
        cancelButton.backgroundColor = EcosysTheme.dangerSurfaceColor.resolvedColor(with: traits)
        cancelButton.layer.borderColor = EcosysTheme.dangerLineColor.resolvedColor(with: traits).cgColor

        importCard.backgroundColor = EcosysTheme.cardFillColor.resolvedColor(with: traits)
        importCard.layer.borderColor = EcosysTheme.glassStrokeColor.resolvedColor(with: traits).cgColor
        importCard.layer.shadowColor = EcosysTheme.shadowColor.resolvedColor(with: traits).cgColor
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard !isClosing else { return }
        isCancelled = true
        transferModel?.cancelTransfer()
        transferModel?.teardown()
        transferModel = nil
        if let staging = stagingDirectory {
            localStore?.discardStagingDirectory(staging)
            stagingDirectory = nil
        }
        cleanupSession()
    }

    // MARK: - Import UI

    private func scaledFont(
        _ style: UIFont.TextStyle,
        size: CGFloat,
        weight: UIFont.Weight,
        design: UIFontDescriptor.SystemDesign = .rounded
    ) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let rounded = base.fontDescriptor.withDesign(design).map { UIFont(descriptor: $0, size: size) } ?? base
        return UIFontMetrics(forTextStyle: style).scaledFont(for: rounded)
    }

    private func buildImportInterface() {
        importContainer.frame = view.bounds
        importContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(importContainer)

        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        importContainer.layer.insertSublayer(gradient, at: 0)

        glowTop.type = .radial
        glowTop.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowTop.endPoint = CGPoint(x: 1, y: 1)
        glowBottom.type = .radial
        glowBottom.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowBottom.endPoint = CGPoint(x: 1, y: 1)
        importContainer.layer.insertSublayer(glowTop, above: gradient)
        importContainer.layer.insertSublayer(glowBottom, above: glowTop)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = false
        importContainer.addSubview(scrollView)

        importCard.translatesAutoresizingMaskIntoConstraints = false
        importCard.layer.cornerRadius = 26
        importCard.layer.cornerCurve = .continuous
        importCard.layer.borderWidth = 1
        importCard.layer.shadowRadius = 20
        importCard.layer.shadowOpacity = 1
        importCard.layer.shadowOffset = CGSize(width: 0, height: 10)
        scrollView.addSubview(importCard)

        let icon = UIImageView(image: UIImage(systemName: "point.3.connected.trianglepath.dotted"))
        icon.tintColor = blue
        icon.contentMode = .scaleAspectFit
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 50).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 50).isActive = true
        icon.isAccessibilityElement = false

        titleLabel.text = "Ecosys"
        titleLabel.font = scaledFont(.title1, size: 26, weight: .bold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ink
        titleLabel.accessibilityTraits = .header

        let titleRow = UIStackView(arrangedSubviews: [icon, titleLabel])
        titleRow.axis = .vertical
        titleRow.alignment = .center
        titleRow.spacing = 10

        subtitleLabel.attributedText = NSAttributedString(
            string: "PRIVAT. DIREKT. DEINS. · FILESHEET-TRANSFER",
            attributes: [.kern: 1.2]
        )
        subtitleLabel.font = scaledFont(.caption2, size: 11, weight: .bold)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = EcosysTheme.mutedColor
        subtitleLabel.numberOfLines = 0
        subtitleLabel.textAlignment = .center

        spinner.color = blue
        spinner.accessibilityLabel = "Inhalte werden vorbereitet"
        spinner.startAnimating()

        statusLabel.text = "Inhalte werden vorbereitet …"
        statusLabel.font = scaledFont(.subheadline, size: 15, weight: .semibold)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = ink.withAlphaComponent(0.9)
        statusLabel.numberOfLines = 0
        statusLabel.textAlignment = .center

        hintLabel.text = "Kleine Übertragung direkt im Filesheet per Bluetooth oder im selben Netzwerk: maximal \(limits.maxItems) Inhalte, \(formatLimit(limits.maxFileBytes)) pro Datei und \(formatLimit(limits.maxTotalBytes)) gesamt. Die Ecosys-App muss nicht geöffnet werden."
        hintLabel.font = scaledFont(.footnote, size: 12, weight: .medium)
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = EcosysTheme.mutedColor
        hintLabel.numberOfLines = 0
        hintLabel.textAlignment = .center

        cancelButton.setTitle("Abbrechen", for: .normal)
        cancelButton.setTitleColor(.systemRed, for: .normal)
        cancelButton.titleLabel?.font = scaledFont(.callout, size: 15, weight: .semibold)
        cancelButton.titleLabel?.adjustsFontForContentSizeCategory = true
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 176).isActive = true
        cancelButton.layer.cornerRadius = 14
        cancelButton.layer.cornerCurve = .continuous
        cancelButton.layer.borderWidth = 1
        cancelButton.addTarget(self, action: #selector(closeWithoutTransfer), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleRow, subtitleLabel, spinner, statusLabel, hintLabel, cancelButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.setCustomSpacing(2, after: titleRow)
        stack.setCustomSpacing(18, after: subtitleLabel)
        stack.setCustomSpacing(10, after: spinner)
        stack.setCustomSpacing(22, after: hintLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        importCard.addSubview(stack)
        // Centre the card while it fits, and let the scroll view scroll when
        // Dynamic Type makes the card taller than the sheet.
        let centerY = importCard.centerYAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerYAnchor)
        centerY.priority = .defaultLow
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: importContainer.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: importContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: importContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: importContainer.bottomAnchor),
            importCard.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 22),
            importCard.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -22),
            importCard.topAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.topAnchor, constant: 24),
            importCard.bottomAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            centerY,
            stack.topAnchor.constraint(equalTo: importCard.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: importCard.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: importCard.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: importCard.bottomAnchor, constant: -22)
        ])
        applyAppearance()
    }

    private func formatLimit(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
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
        guard providers.count <= limits.maxItems else {
            finishImport(error: "Es wurden zu viele Inhalte ausgewählt (maximal \(limits.maxItems)).")
            return
        }
        do {
            let (store, session) = try makeSessionStore()
            localStore = store
            sessionDirectory = session
            let staging = try store.createStagingDirectory()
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
        guard let store = localStore, let staging = stagingDirectory else {
            finishImport(error: "Der temporäre Übergabeordner ist nicht verfügbar.")
            return
        }
        let provider = providersToImport[currentProviderIndex]
        let index = currentProviderIndex

        Self.importProvider(provider: provider, index: index, staging: staging, store: store, limits: limits) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, !self.isCancelled, !self.hasShownImportError else { return }
                switch result {
                case .success(let item):
                    let nextTotal = self.totalImportedBytes + item.byteCount
                    guard self.importedItems.count < self.limits.maxItems else {
                        self.finishImport(error: "Es wurden zu viele Inhalte ausgewählt (maximal \(self.limits.maxItems)).")
                        return
                    }
                    guard nextTotal <= self.limits.maxTotalBytes else {
                        self.finishImport(error: ShareOutgoingJobError.totalTooLarge(self.limits.maxTotalBytes).localizedDescription)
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
        statusLabel.text = "Inhalte werden geprüft und vorbereitet (\(min(processed + 1, total)) von \(total)) …"
    }

    private func finalizeImport() {
        guard !isCancelled, let store = localStore, let staging = stagingDirectory else { return }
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
            guard manifest.totalBytes <= limits.maxTotalBytes else {
                throw ShareOutgoingJobError.totalTooLarge(limits.maxTotalBytes)
            }
            try store.finalizeStagingDirectory(staging, manifest: manifest)
            stagingDirectory = nil
            let claim = store.claimNextJob(preferredTransferId: manifest.transferId)
            guard let job = claim.job else {
                store.deletePendingJob(transferId: manifest.transferId)
                throw ShareHandoffError.ioFailure
            }
            showTransfer(job)
        } catch {
            finishImport(error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    private func finishImport(error: String) {
        guard !hasShownImportError else { return }
        hasShownImportError = true
        EcosysHaptics.error()
        spinner.stopAnimating()
        if let staging = stagingDirectory {
            localStore?.discardStagingDirectory(staging)
            stagingDirectory = nil
        }
        importedItems = []
        totalImportedBytes = 0
        statusLabel.text = error
        statusLabel.textColor = EcosysTheme.dangerColor.resolvedColor(with: traitCollection)
        cancelButton.setTitle("Schließen", for: .normal)
        hintLabel.text = "Es wurde nichts übertragen. Tippe auf „Schließen“, um zum Filesheet zurückzukehren."
        UIAccessibility.post(notification: .announcement, argument: error)
    }

    // MARK: - Transfer view handoff

    private func showTransfer(_ job: ClaimedShareJob) {
        spinner.stopAnimating()
        let bluetooth = BluetoothManager(restoreIdentifiers: false)
        let model = ShareSheetTransferModel(job: job, bluetooth: bluetooth)
        model.onDone = { [weak self] in self?.closeShare(cancelled: false) }
        model.onCancel = { [weak self] in self?.closeShare(cancelled: true) }
        transferModel = model

        let host = UIHostingController(rootView: ShareSheetTransferView(model: model))
        host.view.backgroundColor = .clear
        addChild(host)
        importContainer.removeFromSuperview()
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)
        hostingController = host
        model.start()
    }

    private func makeSessionStore() throws -> (store: ShareInboxStore, session: URL) {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("EcosysShareSessions", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        let cutoff = Date().addingTimeInterval(-3600)
        if let entries = try? manager.contentsOfDirectory(
            at: base,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) {
            for entry in entries {
                let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff {
                    try? manager.removeItem(at: entry)
                }
            }
        }
        let session = base.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        try manager.createDirectory(at: session, withIntermediateDirectories: false)
        let store = try ShareInboxStore(rootURL: session.appendingPathComponent("Inbox", isDirectory: true))
        return (store, session)
    }

    private func cleanupSession() {
        if let directory = sessionDirectory {
            try? FileManager.default.removeItem(at: directory)
        }
        sessionDirectory = nil
        localStore = nil
    }

    // MARK: - Background provider import (no UI work on provider queues)

    nonisolated private static func importProvider(
        provider: NSItemProvider,
        index: Int,
        staging: URL,
        store: ShareInboxStore,
        limits: ShareOutgoingLimits,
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
                            store: store,
                            limits: limits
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
                        limits: limits,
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
            limits: limits,
            completion: completion
        )
    }

    nonisolated private static func importProviderFallback(
        provider: NSItemProvider,
        index: Int,
        staging: URL,
        store: ShareInboxStore,
        limits: ShareOutgoingLimits,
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
                        store: store,
                        limits: limits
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
                        throw ShareOutgoingJobError.itemTooLarge(ShareHandoffConstants.maxTextBytes)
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
                guard Int64(data.count) <= limits.maxFileBytes else {
                    throw ShareOutgoingJobError.itemTooLarge(limits.maxFileBytes)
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
                    maxBytes: limits.maxFileBytes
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
        store: ShareInboxStore,
        limits: ShareOutgoingLimits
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
            maxBytes: limits.maxFileBytes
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

    @objc private func closeWithoutTransfer() {
        EcosysHaptics.warning()
        closeShare(cancelled: true)
    }

    private func closeShare(cancelled: Bool) {
        guard !isClosing else { return }
        isClosing = true
        isCancelled = true
        if let staging = stagingDirectory {
            localStore?.discardStagingDirectory(staging)
            stagingDirectory = nil
        }
        transferModel?.cancelTransfer()
        transferModel?.teardown()
        transferModel = nil
        hostingController?.willMove(toParent: nil)
        hostingController?.view.removeFromSuperview()
        hostingController?.removeFromParent()
        hostingController = nil
        cleanupSession()
        if cancelled {
            extensionContext?.cancelRequest(withError: NSError(
                domain: "EcosysShare",
                code: NSUserCancelledError,
                userInfo: [NSLocalizedDescriptionKey: "Der Nutzer hat den Transfer abgebrochen."]
            ))
        } else {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }
}
