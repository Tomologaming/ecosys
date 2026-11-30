import Foundation
import Combine

struct ShareInboxEntry: Identifiable, Codable {
    let id: String
    let createdAt: Date
    let text: String?
    let files: [ShareInboxFile]
    var directoryName: String { id }
}

struct ShareInboxFile: Codable, Identifiable {
    var id: String { name }
    let name: String
    let contentType: String
}

@MainActor
final class ShareInboxStore: ObservableObject {
    @Published private(set) var entries: [ShareInboxEntry] = []
    private let appGroup = "group.com.tomologaming.ecosys"

    func refresh() {
        guard let root = inboxURL else { entries = []; return }
        do {
            let folders = try FileManager.default.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            entries = folders.compactMap { folder in
                guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")) else { return nil }
                return try? JSONDecoder().decode(ShareInboxEntry.self, from: data)
            }.sorted { $0.createdAt > $1.createdAt }
        } catch {
            entries = []
        }
    }

    func delete(_ entry: ShareInboxEntry) {
        guard let root = inboxURL else { return }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(entry.directoryName, isDirectory: true))
        refresh()
    }

    private var inboxURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("SharedInbox", isDirectory: true)
    }
}
