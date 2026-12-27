import ActivityKit
import Foundation

/// ActivityKit wrapper for outgoing and incoming transfers.
///
/// The Live Activity is a display surface only. It never transfers data and
/// does not grant background execution. Updates are throttled because iOS
/// limits how often a Live Activity may be updated.
@MainActor
final class TransferLiveActivityManager {
    private var activity: Activity<TransferActivityAttributes>?
    private var lastState: TransferActivityAttributes.ContentState?
    private var lastUpdate = Date.distantPast

    init() {
        if let existing = Activity<TransferActivityAttributes>.activities.first {
            self.activity = existing
            self.lastState = existing.content.state
        }
    }

    var isSupported: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func start(jobID: String, state: TransferActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if let activity {
            if activity.attributes.jobID == jobID {
                update(state: state, force: true)
                return
            }
            let old = activity
            Task {
                await old.end(
                    nil as ActivityContent<TransferActivityAttributes.ContentState>?,
                    dismissalPolicy: .immediate
                )
            }
            self.activity = nil
        }
        endOrphanedActivities(except: jobID)
        do {
            let attributes = TransferActivityAttributes(jobID: jobID)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
            let requested = try Activity.request(attributes: attributes, content: content, pushType: nil)
            activity = requested
            lastState = state
            lastUpdate = Date()
        } catch {
            activity = nil
        }
    }

    func update(state: TransferActivityAttributes.ContentState, force: Bool = false) {
        guard let activity else { return }
        if !force, let last = lastState {
            let sameStatus = last.status == state.status
            let sameFile = last.fileName == state.fileName && last.itemIndex == state.itemIndex
            let sameBytes = last.transferredBytes == state.transferredBytes
            let samePeer = last.peerName == state.peerName
            let sameDetail = last.detail == state.detail
            if sameStatus && sameFile && sameBytes && samePeer && sameDetail {
                return
            }
            if sameStatus && sameFile && samePeer && Date().timeIntervalSince(lastUpdate) < 0.5 {
                return
            }
        }
        lastState = state
        lastUpdate = Date()
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
        Task { await activity.update(content) }
    }

    func finish(state: TransferActivityAttributes.ContentState, keepVisibleFor seconds: TimeInterval? = nil) {
        guard let activity else { return }
        lastState = state
        let content = ActivityContent(state: state, staleDate: nil)
        let policy: ActivityUIDismissalPolicy = seconds.map { .after(Date().addingTimeInterval($0)) } ?? .immediate
        self.activity = nil
        Task {
            await activity.update(content)
            await activity.end(content, dismissalPolicy: policy)
        }
    }

    func endAllOrphans() {
        let activities = Activity<TransferActivityAttributes>.activities
        activity = nil
        lastState = nil
        for item in activities {
            Task {
                await item.end(
                    nil as ActivityContent<TransferActivityAttributes.ContentState>?,
                    dismissalPolicy: .immediate
                )
            }
        }
    }

    private func endOrphanedActivities(except jobID: String) {
        for item in Activity<TransferActivityAttributes>.activities where item.attributes.jobID != jobID {
            Task {
                await item.end(
                    nil as ActivityContent<TransferActivityAttributes.ContentState>?,
                    dismissalPolicy: .immediate
                )
            }
        }
    }
}
