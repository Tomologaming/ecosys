import UIKit
import UniformTypeIdentifiers

private struct SharedFile: Codable {
    let name: String
    let contentType: String
}

private struct SharedPayload: Codable {
    let id: String
    let createdAt: Date
    let text: String?
    let files: [SharedFile]
}

final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()
    private let activity = UIActivityIndicatorView(style: .large)
    private let finishButton = UIButton(type: .system)
    private let workQueue = DispatchQueue(label: "com.tomologaming.ecosys.share", attributes: .concurrent)
    private let lock = NSLock()
    private var sharedText: String?
    private var sharedFiles: [SharedFile] = []
    private var temporaryDirectory: URL?
    private var failure: Error?

    private let appGroup = "group.com.tomologaming.ecosys"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        configureView()
        importSharedItems()
    }

    private func configureView() {
        titleLabel.text = "Mit Ecosys teilen"
        titleLabel.font = .preferredFont(forTextStyle: .title2)
        titleLabel.textAlignment = .center

        detailLabel.text = "Inhalte werden lokal für Ecosys vorbereitet."
        detailLabel.font = .preferredFont(forTextStyle: .body)
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 0

        activity.startAnimating()
        finishButton.setTitle("Fertig", for: .normal)
        finishButton.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        finishButton.isHidden = true
        finishButton.addTarget(self, action: #selector(finish), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, activity, detailLabel, finishButton])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func importSharedItems() {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            showFailure("Der gemeinsame Ecosys-Speicher ist nicht verfügbar.")
            return
        }

        let id = UUID().uuidString
        let directory = container.appendingPathComponent("SharedInbox", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            temporaryDirectory = directory
        } catch {
            showFailure("Der Inhalt konnte nicht lokal gespeichert werden.")
            return
        }

        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let group = DispatchGroup()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { [weak self] item, error in
                    defer { group.leave() }
                    guard let self else { return }
                    if let error { self.record(error); return }
                    let value: String?
                    if let text = item as? String { value = text }
                    else if let text = item as? NSString { value = text as String }
                    else if let data = item as? Data { value = String(data: data, encoding: .utf8) }
                    else { value = nil }
                    if let value, !value.isEmpty {
                        self.lock.lock()
                        self.sharedText = [self.sharedText, value].compactMap { $0 }.joined(separator: "\n")
                        self.lock.unlock()
                    }
                }
            }

            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { [weak self] item, error in
                    defer { group.leave() }
                    guard let self else { return }
                    if let error { self.record(error); return }
                    do {
                        let data: Data
                        let suggestedName: String
                        if let url = item as? URL {
                            data = try Data(contentsOf: url)
                            suggestedName = url.lastPathComponent
                        } else if let image = item as? UIImage, let jpeg = image.jpegData(compressionQuality: 0.92) {
                            data = jpeg
                            suggestedName = "Bild.jpg"
                        } else if let imageData = item as? Data {
                            data = imageData
                            suggestedName = "Bild"
                        } else {
                            return
                        }
                        guard !data.isEmpty, data.count <= 25 * 1024 * 1024 else {
                            throw NSError(domain: "EcosysShare", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bilder dürfen höchstens 25 MB groß sein."])
                        }
                        let ext = Self.safeImageExtension(for: data, suggestedName: suggestedName)
                        let filename = UUID().uuidString + ext
                        try data.write(to: directory.appendingPathComponent(filename), options: .atomic)
                        self.lock.lock()
                        self.sharedFiles.append(SharedFile(name: filename, contentType: Self.mimeType(for: ext)))
                        self.lock.unlock()
                    } catch {
                        self.record(error)
                    }
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.finishImport(id: id)
        }
    }

    private func finishImport(id: String) {
        if let failure {
            showFailure(failure.localizedDescription)
            return
        }
        guard let directory = temporaryDirectory else {
            showFailure("Der lokale Speicher konnte nicht vorbereitet werden.")
            return
        }
        lock.lock()
        let text = sharedText
        let files = sharedFiles
        lock.unlock()
        guard (text?.isEmpty == false) || !files.isEmpty else {
            showFailure("Es wurden keine unterstützten Text- oder Bildinhalte gefunden.")
            return
        }

        let payload = SharedPayload(id: id, createdAt: Date(), text: text, files: files)
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
            activity.stopAnimating()
            detailLabel.text = "Inhalt lokal an Ecosys übergeben. Die sichere Geräteübertragung ist noch nicht verfügbar; nichts wurde gesendet."
            finishButton.isHidden = false
        } catch {
            showFailure("Die Freigabe konnte nicht gespeichert werden.")
        }
    }

    private func record(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }

    private func showFailure(_ message: String) {
        DispatchQueue.main.async {
            self.activity.stopAnimating()
            self.detailLabel.text = message
            self.finishButton.isHidden = false
        }
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private static func safeImageExtension(for data: Data, suggestedName: String) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return ".png" }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return ".jpg" }
        if data.count >= 12, String(data: data[4..<8], encoding: .ascii) == "ftyp" { return ".heic" }
        let ext = URL(fileURLWithPath: suggestedName).pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff"].contains(ext) ? "." + ext : ".img"
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case ".png": return "image/png"
        case ".jpg", ".jpeg": return "image/jpeg"
        case ".heic": return "image/heic"
        case ".gif": return "image/gif"
        case ".webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }
}
