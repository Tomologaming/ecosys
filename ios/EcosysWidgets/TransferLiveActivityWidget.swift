import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Local design tokens for the widget target.
///
/// The WidgetKit extension does not compile `EcosysTheme.swift`, so the dark
/// emerald / mint palette of the app, Windows client and Android app is kept
/// here as plain colours. The Live Activity always uses the dark emerald look
/// with light ink text so it stays legible on the lock screen in both system
/// appearances.
private enum WidgetTheme {
    static let page = Color(red: 0.024, green: 0.090, blue: 0.071)          // #061712
    static let pageDeep = Color(red: 0.016, green: 0.059, blue: 0.047)      // #040F0C
    static let card = Color(red: 0.071, green: 0.141, blue: 0.114)          // #12241D
    static let raised = Color(red: 0.094, green: 0.204, blue: 0.165)        // #18342A
    static let stroke = Color.white.opacity(0.14)
    static let ink = Color(red: 0.918, green: 0.965, blue: 0.937)           // #EAF6EF
    static let muted = Color(red: 0.663, green: 0.749, blue: 0.706)         // #A9BFB4
    static let faint = Color(red: 0.557, green: 0.647, blue: 0.608)         // #8EA59B
    static let accent = Color(red: 0.561, green: 0.890, blue: 0.651)        // #8FE3A6
    static let accentStrong = Color(red: 0.373, green: 0.816, blue: 0.549)  // #5FD08C
    static let accentSurface = Color(red: 0.106, green: 0.243, blue: 0.184)
    static let teal = Color(red: 0.275, green: 0.925, blue: 0.784)          // #46ECC8
    static let onAccent = Color(red: 0.020, green: 0.125, blue: 0.086)      // #052016
    static let warning = Color(red: 0.949, green: 0.784, blue: 0.475)       // #F2C879
    static let danger = Color(red: 0.941, green: 0.604, blue: 0.604)        // #F09A9A
    static let dangerSolid = Color(red: 0.878, green: 0.290, blue: 0.314)   // #E04A50
    static let dangerSurface = Color(red: 0.243, green: 0.129, blue: 0.137)
    static let warningSurface = Color(red: 0.227, green: 0.184, blue: 0.106)

    static func statusColor(for status: TransferActivityStatus) -> Color {
        switch status {
        case .completed: return accentStrong
        case .failed: return danger
        case .cancelled: return warning
        case .transferring, .verifying, .readyToShare: return teal
        case .connecting, .awaitingConfirmation, .waitingForAccept: return accent
        }
    }

    static func statusSurface(for status: TransferActivityStatus) -> Color {
        switch status {
        case .failed: return dangerSurface
        case .cancelled: return warningSurface
        default: return accentSurface
        }
    }

    static func statusSymbol(for status: TransferActivityStatus) -> String {
        switch status {
        case .completed: return "checkmark.shield.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .cancelled: return "xmark.circle.fill"
        case .verifying: return "checkmark.seal.fill"
        case .transferring: return "arrow.up.doc.fill"
        default: return "lock.shield.fill"
        }
    }
}

struct TransferLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransferActivityAttributes.self) { context in
            TransferLockScreenView(state: context.state, jobID: context.attributes.jobID)
                .activityBackgroundTint(WidgetTheme.page)
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label {
                        Text("Ecosys")
                            .font(.system(.caption, design: .rounded).weight(.bold))
                            .foregroundStyle(WidgetTheme.ink)
                    } icon: {
                        Image(systemName: "lock.shield.fill")
                    }
                    .foregroundStyle(WidgetTheme.accent)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Ecosys")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text("\(context.state.percent) %")
                        .font(.system(.caption, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(WidgetTheme.accent)
                        .contentTransition(.numericText())
                        .accessibilityLabel("\(context.state.percent) Prozent")
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: WidgetTheme.statusSymbol(for: context.state.status))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(WidgetTheme.statusColor(for: context.state.status))
                                .accessibilityHidden(true)
                            Text(context.state.statusText)
                                .font(.system(.caption2, design: .rounded).weight(.semibold))
                                .foregroundStyle(WidgetTheme.statusColor(for: context.state.status))
                                .lineLimit(1)
                        }
                        Text(context.state.fileName)
                            .font(.system(.caption, design: .rounded).weight(.medium))
                            .foregroundStyle(WidgetTheme.ink)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        ProgressView(value: context.state.progress)
                            .progressViewStyle(.linear)
                            .tint(WidgetTheme.accent)
                        HStack(spacing: 8) {
                            Text(context.state.byteProgressText)
                                .font(.system(.caption2, design: .rounded).monospacedDigit())
                                .foregroundStyle(WidgetTheme.muted)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if context.state.canCancel {
                                Button(intent: CancelTransferActivityIntent(jobID: context.attributes.jobID)) {
                                    Label("Abbrechen", systemImage: "xmark.circle.fill")
                                        .font(.system(.caption2, design: .rounded).weight(.bold))
                                        .foregroundStyle(WidgetTheme.danger)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(WidgetTheme.dangerSurface, in: Capsule())
                                        .overlay {
                                            Capsule().strokeBorder(WidgetTheme.danger.opacity(0.35), lineWidth: 1)
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Transfer abbrechen")
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.status == .completed ? "checkmark.shield.fill" : "lock.shield.fill")
                    .foregroundStyle(WidgetTheme.statusColor(for: context.state.status))
                    .accessibilityLabel("Ecosys")
            } compactTrailing: {
                Text("\(context.state.percent)%")
                    .font(.system(.caption2, design: .rounded).weight(.bold).monospacedDigit())
                    .foregroundStyle(WidgetTheme.statusColor(for: context.state.status))
                    .contentTransition(.numericText())
                    .frame(minWidth: 34)
            } minimal: {
                Image(systemName: context.state.status == .completed ? "checkmark.shield.fill" : "arrow.up.arrow.down.circle.fill")
                    .foregroundStyle(WidgetTheme.statusColor(for: context.state.status))
                    .accessibilityLabel("Ecosys")
            }
            .keylineTint(WidgetTheme.accent)
        }
    }
}

private struct TransferLockScreenView: View {
    let state: TransferActivityAttributes.ContentState
    let jobID: String

    private var statusColor: Color { WidgetTheme.statusColor(for: state.status) }
    private var statusSurface: Color { WidgetTheme.statusSurface(for: state.status) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label {
                    Text("Ecosys")
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(WidgetTheme.ink)
                } icon: {
                    Image(systemName: "lock.shield.fill")
                }
                .foregroundStyle(WidgetTheme.accent)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Ecosys")

                Spacer(minLength: 0)

                HStack(spacing: 4) {
                    Image(systemName: WidgetTheme.statusSymbol(for: state.status))
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(state.statusText)
                        .font(.system(.caption2, design: .rounded).weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(statusColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(statusSurface, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(state.peerName.isEmpty ? "Ecosys-Gerät" : state.peerName)
                    .font(.system(.headline, design: .rounded).weight(.semibold))
                    .foregroundStyle(WidgetTheme.ink)
                    .lineLimit(1)
                Text(state.fileName)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(WidgetTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: state.progress)
                    .progressViewStyle(.linear)
                    .tint(WidgetTheme.accent)
                HStack {
                    Text(state.byteProgressText)
                        .font(.system(.caption2, design: .rounded).monospacedDigit())
                        .foregroundStyle(WidgetTheme.muted)
                    Spacer(minLength: 0)
                    Text("\(state.percent) %")
                        .font(.system(.caption2, design: .rounded).weight(.bold).monospacedDigit())
                        .foregroundStyle(WidgetTheme.accent)
                        .contentTransition(.numericText())
                }
            }

            if let detail = state.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(.caption2, design: .rounded))
                    .foregroundStyle(WidgetTheme.faint)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if state.canCancel {
                Button(intent: CancelTransferActivityIntent(jobID: jobID)) {
                    Label("Abbrechen", systemImage: "xmark.circle.fill")
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .foregroundStyle(WidgetTheme.danger)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(WidgetTheme.dangerSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(WidgetTheme.danger.opacity(0.35), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Transfer abbrechen")
                .accessibilityHint("Bricht die laufende Übertragung ab.")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            ZStack {
                LinearGradient(
                    colors: [WidgetTheme.raised, WidgetTheme.page],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(WidgetTheme.accent.opacity(0.06))
            }
        }
    }
}
