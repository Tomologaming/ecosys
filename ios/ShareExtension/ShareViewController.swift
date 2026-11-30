import UIKit
import UniformTypeIdentifiers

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
    private let spinner = UIActivityIndicatorView(style: .large)
    private let gradient = CAGradientLayer()
    private var imported = ImportedShare()
    private var isCancelled = false
    private var temporaryFiles: [URL] = []

    private let accent = UIColor(red: 0.30, green: 0.78, blue: 0.98, alpha: 1)
    private let muted = UIColor(red: 0.69, green: 0.77, blue: 0.86, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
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
            header, statusLabel, spinner, contentCard, securityCard, sendButton, panicButton, closeButton
        ])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 18
        stack.setCustomSpacing(26, after: header)
        stack.setCustomSpacing(8, after: statusLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -22),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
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
            self.statusLabel.text = "Inhalt bereit. Wähle ein vertrauenswürdiges Gerät, sobald sichere Sitzungen verfügbar sind."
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
        temporaryFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        if let directory = imported.temporaryDirectory { try? FileManager.default.removeItem(at: directory) }
        imported.text = nil
        imported.imageCount = 0
        imported.totalBytes = 0
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        extensionContext?.cancelRequest(withError: NSError(domain: "EcosysShare", code: NSUserCancelledError))
    }
}
