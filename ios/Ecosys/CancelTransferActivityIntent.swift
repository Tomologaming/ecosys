import AppIntents
import Foundation

/// Shared cancel channel between the Live Activity button and the app's
/// transfer coordinator. The intent is a `LiveActivityIntent`, so iOS executes
/// it in the app's process, not in the widget extension. The App Group
/// fallback makes the request durable if the coordinator has not observed the
/// notification yet.
enum TransferActivityCancelChannel {
    /// Must match `ShareHandoffConstants.appGroupIdentifier`; kept local so
    /// the widget extension does not need to compile ShareInboxStore.
    static let appGroupIdentifier = "group.com.tomologaming.ecosys"
    static let notificationName = Notification.Name("com.tomologaming.ecosys.cancelTransfer")
    static let defaultsKey = "ecosys.pendingCancelTransferID"

    static func requestCancel(jobID: String) {
        guard !jobID.isEmpty else { return }
        UserDefaults(suiteName: appGroupIdentifier)?
            .set(jobID, forKey: defaultsKey)
        NotificationCenter.default.post(name: notificationName, object: jobID)
    }

    static func consumePendingCancel() -> String? {
        guard let defaults = UserDefaults(suiteName: appGroupIdentifier),
              let jobID = defaults.string(forKey: defaultsKey),
              !jobID.isEmpty else {
            return nil
        }
        defaults.removeObject(forKey: defaultsKey)
        return jobID
    }
}

struct CancelTransferActivityIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Transfer abbrechen" }
    static var openAppWhenRun: Bool { false }

    @Parameter(title: "Auftrags-ID")
    var jobID: String

    init() {}

    init(jobID: String) {
        self.jobID = jobID
    }

    func perform() async throws -> some IntentResult {
        TransferActivityCancelChannel.requestCancel(jobID: jobID)
        return .result()
    }
}
