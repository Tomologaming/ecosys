import AppIntents
import Foundation

/// Cancel channel between the Live Activity button and the app's transfer
/// coordinator. The intent is a `LiveActivityIntent`, so iOS executes it in
/// the app's process, not in the widget extension. No App Group is used: the
/// fallback uses the app's standard defaults because the intent executes in
/// the app's process.
enum TransferActivityCancelChannel {
    static let notificationName = Notification.Name("com.tomologaming.ecosys.cancelTransfer")
    static let defaultsKey = "ecosys.pendingCancelTransferID"

    static func requestCancel(jobID: String) {
        guard !jobID.isEmpty else { return }
        UserDefaults.standard.set(jobID, forKey: defaultsKey)
        NotificationCenter.default.post(name: notificationName, object: jobID)
    }

    static func consumePendingCancel() -> String? {
        guard let jobID = UserDefaults.standard.string(forKey: defaultsKey),
              !jobID.isEmpty else {
            return nil
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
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
