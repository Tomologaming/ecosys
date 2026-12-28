import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

private let ecosysAccent = Color(red: 0.30, green: 0.78, blue: 0.98)
private let ecosysInk = Color(red: 0.04, green: 0.08, blue: 0.14)

struct TransferLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferActivityAttributes.self) { context in
            TransferLockScreenView(state: context.state, jobID: context.attributes.jobID)
                .activityBackgroundTint(ecosysInk)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text("Ecosys").font(.caption.bold())
                    } icon: {
                        Image(systemName: "lock.shield.fill")
                    }
                    .foregroundStyle(ecosysAccent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.percent) %")
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(ecosysAccent)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.statusText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(context.state.fileName)
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: context.state.progress)
                            .tint(ecosysAccent)
                        HStack(spacing: 8) {
                            Text(context.state.byteProgressText)
                                .font(.caption2.monospacedDigit())
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if context.state.canCancel {
                                Button(intent: CancelTransferActivityIntent(jobID: context.attributes.jobID)) {
                                    Label("Abbrechen", systemImage: "xmark.circle.fill")
                                        .font(.caption2.bold())
                                }
                                .buttonStyle(.bordered)
                                .tint(.red)
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.status == .completed ? "checkmark.shield.fill" : "lock.shield.fill")
                    .foregroundStyle(ecosysAccent)
            } compactTrailing: {
                Text("\(context.state.percent)%")
                    .font(.caption2.monospacedDigit().bold())
                    .foregroundStyle(ecosysAccent)
                    .frame(minWidth: 34)
            } minimal: {
                Image(systemName: context.state.status == .completed ? "checkmark.shield.fill" : "arrow.up.arrow.down.circle.fill")
                    .foregroundStyle(ecosysAccent)
            }
            .keylineTint(ecosysAccent)
        }
    }
}

private struct TransferLockScreenView: View {
    let state: TransferActivityAttributes.ContentState
    let jobID: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Label("Ecosys", systemImage: "lock.shield.fill")
                    .font(.caption.bold())
                    .foregroundStyle(ecosysAccent)
                Spacer(minLength: 0)
                Text(state.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(state.peerName.isEmpty ? "Ecosys-Gerät" : state.peerName)
                .font(.headline)
                .lineLimit(1)
            Text(state.fileName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ProgressView(value: state.progress)
                .tint(ecosysAccent)
            HStack {
                Text(state.byteProgressText)
                    .font(.caption2.monospacedDigit())
                Spacer(minLength: 0)
                Text("\(state.percent) %")
                    .font(.caption2.monospacedDigit().bold())
            }
            if let detail = state.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if state.canCancel {
                Button(intent: CancelTransferActivityIntent(jobID: jobID)) {
                    Label("Abbrechen", systemImage: "xmark.circle.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
        .padding(16)
    }
}
