import ActivityKit
import Foundation

enum TransferActivityStatus: String, Codable, Hashable, Sendable {
    case connecting
    case awaitingConfirmation
    case readyToShare
    case waitingForAccept
    case transferring
    case verifying
    case completed
    case failed
    case cancelled

    var label: String {
        switch self {
        case .connecting: return "Verbindung wird hergestellt"
        case .awaitingConfirmation: return "Wartet auf Bestätigung"
        case .readyToShare: return "Bereit zum Teilen"
        case .waitingForAccept: return "Wartet auf Annahme"
        case .transferring: return "Wird übertragen"
        case .verifying: return "Abschluss wird geprüft"
        case .completed: return "Abgeschlossen"
        case .failed: return "Fehlgeschlagen"
        case .cancelled: return "Abgebrochen"
        }
    }
}

struct TransferActivityAttributes: ActivityAttributes, Sendable {
    struct ContentState: Codable, Hashable, Sendable {
        var status: TransferActivityStatus
        var peerName: String
        var fileName: String
        var transferredBytes: Int64
        var totalBytes: Int64
        var itemIndex: Int
        var itemCount: Int
        var detail: String?
        var canCancel: Bool

        var progress: Double {
            guard totalBytes > 0 else {
                return status == .completed ? 1.0 : 0.0
            }
            return min(max(Double(transferredBytes) / Double(totalBytes), 0.0), 1.0)
        }

        var percent: Int {
            Int((progress * 100.0).rounded(.down))
        }

        var statusText: String { status.label }

        var byteProgressText: String {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            let sent = formatter.string(fromByteCount: max(0, transferredBytes))
            let total = formatter.string(fromByteCount: max(0, totalBytes))
            return "\(sent) / \(total)"
        }
    }

    let jobID: String
}
