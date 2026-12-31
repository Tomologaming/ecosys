import SwiftUI
import UIKit

/// Shared Ecosys design tokens for the iOS app and the Share Extension.
///
/// The palette mirrors the dark emerald / mint design of the Windows client and
/// the Android app (deep green surfaces, clear glass cards, mint accent, teal
/// secondary accent, semantic warning/error tones). Every colour is adaptive so
/// the app keeps working in system light and dark appearance, and every text
/// pair meets WCAG AA contrast in its appearance. Typography uses Dynamic Type
/// text styles (`EcosysFont`) so the whole UI scales with the user's text size.
enum EcosysTheme {
    // MARK: - Text and brand accents

    static let ink = Color(uiColor: inkColor)
    static let muted = Color(uiColor: mutedColor)
    static let faint = Color(uiColor: faintColor)
    static let accent = Color(uiColor: accentColor)
    static let accentStrong = Color(uiColor: accentStrongColor)
    static let teal = Color(uiColor: tealColor)
    static let onAccent = Color(uiColor: onAccentColor)
    static let success = Color(uiColor: successColor)
    static let warning = Color(uiColor: warningColor)
    static let danger = Color(uiColor: dangerColor)
    static let dangerSolid = Color(uiColor: dangerSolidColor)

    // Legacy names kept so older call sites and the Share Extension keep compiling.
    static let blue = accent
    static let green = success
    static let orange = warning

    // MARK: - Surfaces

    static let surface = Color(uiColor: surfaceColor)
    static let surfaceRaised = Color(uiColor: surfaceRaisedColor)
    static let line = Color(uiColor: lineColor)
    static let cardFill = Color(uiColor: cardFillColor)
    static let cardFillStrong = Color(uiColor: cardFillStrongColor)
    static let glassStroke = Color(uiColor: glassStrokeColor)
    static let glassStrokeStrong = Color(uiColor: glassStrokeStrongColor)
    static let shadow = Color(uiColor: shadowColor)

    static let backgroundGradient = [
        Color(uiColor: backgroundTopColor),
        Color(uiColor: backgroundMiddleColor),
        Color(uiColor: backgroundBottomColor)
    ]
    static let heroGradient = [
        Color(uiColor: heroTopColor),
        Color(uiColor: heroBottomColor)
    ]
    static let cardGradient = [
        Color(uiColor: cardTopColor),
        Color(uiColor: cardBottomColor)
    ]

    // MARK: - Filled buttons

    /// Mint primary button: gradient from bright mint to emerald with dark text
    /// (`onAccent`) for strong contrast in both appearances.
    static let primaryButtonSolid = Color(uiColor: accentStrongColor)
    static let primaryButtonGradient = [
        Color(red: 0.647, green: 0.929, blue: 0.733),
        Color(red: 0.373, green: 0.816, blue: 0.549)
    ]
    /// Teal "send" variant used for actions that transfer data.
    static let sendButtonGradient = [
        Color(red: 0.561, green: 0.933, blue: 0.878),
        Color(red: 0.235, green: 0.776, blue: 0.690)
    ]
    static let disabledButtonGradient = [
        Color(uiColor: disabledTopColor),
        Color(uiColor: disabledBottomColor)
    ]
    /// Label colour on disabled primary buttons (readable in both appearances).
    static let disabledButtonText = Color(uiColor: disabledTextColor)

    // MARK: - Layout metrics

    static let screenPadding: CGFloat = 18
    static let cardPadding: CGFloat = 16
    static let cardCorner: CGFloat = 22
    static let innerCorner: CGFloat = 14
    static let controlCorner: CGFloat = 16
    static let touchTarget: CGFloat = 44

    // MARK: - UIKit colours

    static var inkColor: UIColor { dynamic(light: (0.039, 0.122, 0.094), dark: (0.918, 0.965, 0.937)) }
    static var inkMutedColor: UIColor { mutedColor }
    static var mutedColor: UIColor { dynamic(light: (0.231, 0.345, 0.302), dark: (0.663, 0.749, 0.706)) }
    static var faintColor: UIColor { dynamic(light: (0.337, 0.447, 0.416), dark: (0.557, 0.647, 0.608)) }
    static var accentColor: UIColor { dynamic(light: (0.055, 0.478, 0.322), dark: (0.561, 0.890, 0.651)) }
    static var accentStrongColor: UIColor { dynamic(light: (0.184, 0.682, 0.471), dark: (0.373, 0.816, 0.549)) }
    static var blueColor: UIColor { accentColor }
    static var tealColor: UIColor { dynamic(light: (0.071, 0.557, 0.522), dark: (0.275, 0.925, 0.784)) }
    static var onAccentColor: UIColor { UIColor(red: 0.020, green: 0.125, blue: 0.086, alpha: 1) }
    static var successColor: UIColor { dynamic(light: (0.082, 0.498, 0.337), dark: (0.486, 0.910, 0.643)) }
    static var warningColor: UIColor { dynamic(light: (0.604, 0.357, 0.000), dark: (0.949, 0.784, 0.475)) }
    static var dangerColor: UIColor { dynamic(light: (0.702, 0.149, 0.118), dark: (0.941, 0.604, 0.604)) }
    static var dangerSolidColor: UIColor { dynamic(light: (0.788, 0.204, 0.227), dark: (0.878, 0.290, 0.314)) }

    static var surfaceColor: UIColor { dynamic(light: (0.957, 0.980, 0.969), dark: (0.071, 0.141, 0.114)) }
    static var surfaceRaisedColor: UIColor { dynamic(light: (1.0, 1.0, 1.0), dark: (0.102, 0.196, 0.153)) }
    static var lineColor: UIColor { dynamicAlpha(light: (0.0, 0.0, 0.0, 0.08), dark: (1.0, 1.0, 1.0, 0.10)) }

    static var cardFillColor: UIColor { dynamicAlpha(light: (1.0, 1.0, 1.0, 0.72), dark: (1.0, 1.0, 1.0, 0.06)) }
    static var cardFillStrongColor: UIColor { dynamicAlpha(light: (1.0, 1.0, 1.0, 0.92), dark: (1.0, 1.0, 1.0, 0.12)) }
    static var glassStrokeColor: UIColor { dynamicAlpha(light: (1.0, 1.0, 1.0, 0.80), dark: (1.0, 1.0, 1.0, 0.12)) }
    static var glassStrokeStrongColor: UIColor { dynamicAlpha(light: (0.0, 0.0, 0.0, 0.08), dark: (1.0, 1.0, 1.0, 0.24)) }
    static var shadowColor: UIColor { dynamicAlpha(light: (0.02, 0.12, 0.09, 0.10), dark: (0.0, 0.0, 0.0, 0.38)) }

    static var backgroundTopColor: UIColor { dynamic(light: (0.918, 0.961, 0.937), dark: (0.024, 0.059, 0.047)) }
    static var backgroundMiddleColor: UIColor { dynamic(light: (0.949, 0.976, 0.957), dark: (0.031, 0.086, 0.067)) }
    static var backgroundBottomColor: UIColor { dynamic(light: (0.898, 0.945, 0.918), dark: (0.039, 0.133, 0.098)) }
    static var importBackgroundColor: UIColor { dynamic(light: (0.937, 0.969, 0.949), dark: (0.020, 0.059, 0.043)) }

    static var heroTopColor: UIColor { dynamic(light: (0.863, 0.945, 0.902), dark: (0.122, 0.329, 0.251)) }
    static var heroBottomColor: UIColor { dynamic(light: (0.941, 0.973, 0.953), dark: (0.039, 0.125, 0.098)) }
    static var cardTopColor: UIColor { dynamicAlpha(light: (1.0, 1.0, 1.0, 0.88), dark: (0.094, 0.204, 0.165, 1.0)) }
    static var cardBottomColor: UIColor { dynamicAlpha(light: (1.0, 1.0, 1.0, 0.64), dark: (0.051, 0.122, 0.098, 1.0)) }

    static var disabledTopColor: UIColor { dynamic(light: (0.776, 0.871, 0.827), dark: (0.243, 0.361, 0.314)) }
    static var disabledBottomColor: UIColor { dynamic(light: (0.698, 0.820, 0.761), dark: (0.208, 0.314, 0.275)) }
    static var disabledTextColor: UIColor { dynamic(light: (0.102, 0.243, 0.192), dark: (0.882, 0.941, 0.914)) }

    // Tone surfaces and borders for banners, pills and badges.
    static var accentSurfaceColor: UIColor { dynamic(light: (0.878, 0.953, 0.914), dark: (0.106, 0.243, 0.184)) }
    static var accentLineColor: UIColor { dynamic(light: (0.686, 0.867, 0.761), dark: (0.184, 0.360, 0.282)) }
    static var warningSurfaceColor: UIColor { dynamic(light: (0.992, 0.945, 0.863), dark: (0.227, 0.184, 0.106)) }
    static var warningLineColor: UIColor { dynamic(light: (0.922, 0.800, 0.588), dark: (0.427, 0.337, 0.169)) }
    static var dangerSurfaceColor: UIColor { dynamic(light: (0.984, 0.902, 0.898), dark: (0.243, 0.129, 0.137)) }
    static var dangerLineColor: UIColor { dynamic(light: (0.922, 0.714, 0.706), dark: (0.478, 0.220, 0.239)) }
    static var neutralSurfaceColor: UIColor { dynamic(light: (0.929, 0.957, 0.941), dark: (0.094, 0.180, 0.145)) }

    private static func dynamic(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> UIColor {
        dynamicAlpha(light: (light.0, light.1, light.2, 1), dark: (dark.0, dark.1, dark.2, 1))
    }

    private static func dynamicAlpha(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> UIColor {
        UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        }
    }
}

// MARK: - Typography (Dynamic Type)

/// Relative text styles. All sizes follow the system text size setting
/// (Dynamic Type); the rounded design gives the UI a soft, native iOS voice.
enum EcosysFont {
    static let display = Font.system(.largeTitle, design: .rounded, weight: .bold)
    static let title = Font.system(.title3, design: .rounded, weight: .bold)
    static let headline = Font.system(.headline, design: .rounded, weight: .semibold)
    static let body = Font.system(.subheadline, design: .rounded, weight: .regular)
    static let bodyMedium = Font.system(.subheadline, design: .rounded, weight: .medium)
    static let bodyStrong = Font.system(.subheadline, design: .rounded, weight: .semibold)
    static let callout = Font.system(.callout, design: .rounded, weight: .regular)
    static let calloutMedium = Font.system(.callout, design: .rounded, weight: .medium)
    static let footnote = Font.system(.footnote, design: .rounded, weight: .regular)
    static let footnoteMedium = Font.system(.footnote, design: .rounded, weight: .medium)
    static let footnoteStrong = Font.system(.footnote, design: .rounded, weight: .semibold)
    static let caption = Font.system(.caption, design: .rounded, weight: .regular)
    static let captionMedium = Font.system(.caption, design: .rounded, weight: .medium)
    static let captionStrong = Font.system(.caption, design: .rounded, weight: .semibold)
    static let section = Font.system(.caption2, design: .rounded, weight: .bold)
    static let button = Font.system(.callout, design: .rounded, weight: .semibold)
    static let buttonLarge = Font.system(.headline, design: .rounded, weight: .bold)
    static let mono = Font.system(.footnote, design: .monospaced, weight: .regular)
    static let monoSmall = Font.system(.caption, design: .monospaced, weight: .regular)
    static let code = Font.system(.title2, design: .monospaced, weight: .bold)
    static let codeLarge = Font.system(.largeTitle, design: .monospaced, weight: .bold)
}

// MARK: - Semantic tones

enum EcosysTone: Equatable {
    case neutral
    case accent
    case success
    case warning
    case danger

    var foreground: Color {
        switch self {
        case .neutral: return EcosysTheme.muted
        case .accent: return EcosysTheme.accent
        case .success: return EcosysTheme.success
        case .warning: return EcosysTheme.warning
        case .danger: return EcosysTheme.danger
        }
    }

    var surface: Color {
        switch self {
        case .neutral: return Color(uiColor: EcosysTheme.neutralSurfaceColor)
        case .accent, .success: return Color(uiColor: EcosysTheme.accentSurfaceColor)
        case .warning: return Color(uiColor: EcosysTheme.warningSurfaceColor)
        case .danger: return Color(uiColor: EcosysTheme.dangerSurfaceColor)
        }
    }

    var border: Color {
        switch self {
        case .neutral: return EcosysTheme.line
        case .accent, .success: return Color(uiColor: EcosysTheme.accentLineColor)
        case .warning: return Color(uiColor: EcosysTheme.warningLineColor)
        case .danger: return Color(uiColor: EcosysTheme.dangerLineColor)
        }
    }

    var solidFill: Color {
        switch self {
        case .neutral: return EcosysTheme.muted
        case .accent: return EcosysTheme.accent
        case .success: return EcosysTheme.success
        case .warning: return EcosysTheme.warning
        case .danger: return EcosysTheme.dangerSolid
        }
    }

    /// Foreground colour on top of `solidFill`.
    var onSolid: Color {
        switch self {
        case .neutral, .warning: return EcosysTheme.onAccent
        case .accent, .success: return EcosysTheme.onAccent
        case .danger: return .white
        }
    }
}

// MARK: - Shared building blocks

/// Glass card surface: material plus the emerald card gradient, a soft top-lit
/// border and a light shadow. Uses Liquid Glass on iOS 26 and up.
extension View {
    @ViewBuilder
    func liquidGlass(cornerRadius: CGFloat = EcosysTheme.cardCorner) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(
                            LinearGradient(
                                colors: EcosysTheme.cardGradient,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [EcosysTheme.glassStrokeStrong, EcosysTheme.glassStroke],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .shadow(color: EcosysTheme.shadow, radius: 16, x: 0, y: 8)
        }
    }

    /// Alias kept for readability in new call sites.
    func ecosysCard(cornerRadius: CGFloat = EcosysTheme.cardCorner) -> some View {
        liquidGlass(cornerRadius: cornerRadius)
    }

    /// Expands a control to the full card width when `enabled` is true.
    @ViewBuilder
    func ecosysFullWidth(_ enabled: Bool) -> some View {
        if enabled {
            self.frame(maxWidth: .infinity)
        } else {
            self
        }
    }
}

/// Small uppercase section label above a group of cards.
struct EcosysSectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(EcosysFont.section)
            .tracking(1.4)
            .foregroundStyle(EcosysTheme.muted)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Inline info / warning / error banner with a tinted surface and border.
struct EcosysBanner: View {
    let text: String
    var symbol: String = "info.circle.fill"
    var tone: EcosysTone = .accent

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(EcosysFont.footnoteStrong)
                .foregroundStyle(tone.foreground)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(text)
                .font(EcosysFont.footnoteMedium)
                .foregroundStyle(EcosysTheme.ink.opacity(0.88))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tone.surface, in: RoundedRectangle(cornerRadius: EcosysTheme.innerCorner, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: EcosysTheme.innerCorner, style: .continuous)
                .strokeBorder(tone.border, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Rounded icon tile used at the leading edge of cards and rows.
struct EcosysIconTile: View {
    let symbol: String
    var tone: EcosysTone = .accent
    var size: CGFloat = 42

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(tone.foreground)
            .frame(width: size, height: size)
            .background(tone.surface, in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .strokeBorder(tone.border, lineWidth: 1)
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Button styles

/// Primary action: mint gradient fill, dark text, 50 pt minimum height and a
/// subtle press animation that honours Reduce Motion.
struct EcosysPrimaryButtonStyle: ButtonStyle {
    var gradient: [Color] = EcosysTheme.primaryButtonGradient
    var cornerRadius: CGFloat = EcosysTheme.controlCorner
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EcosysFont.button)
            .foregroundStyle(isEnabled ? EcosysTheme.onAccent : EcosysTheme.disabledButtonText)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(minHeight: 50)
            .frame(maxWidth: .infinity)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: isEnabled ? gradient : EcosysTheme.disabledButtonGradient,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(isEnabled ? 0.30 : 0.10), lineWidth: 1)
            }
            .shadow(color: EcosysTheme.shadow, radius: isEnabled ? 12 : 0, x: 0, y: isEnabled ? 6 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Secondary action: glass fill, accent text, 44 pt minimum touch target.
struct EcosysSecondaryButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = EcosysTheme.innerCorner
    var foreground: Color = EcosysTheme.accent
    var fillsWidth: Bool = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EcosysFont.button)
            .foregroundStyle(isEnabled ? foreground : EcosysTheme.faint)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: EcosysTheme.cardFillStrongColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(EcosysTheme.line, lineWidth: 1)
            }
            .ecosysFullWidth(fillsWidth)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Destructive or negative action: soft danger surface and danger text.
struct EcosysDestructiveButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = EcosysTheme.innerCorner
    var fillsWidth: Bool = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(EcosysFont.button)
            .foregroundStyle(isEnabled ? EcosysTheme.danger : EcosysTheme.faint)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color(uiColor: EcosysTheme.dangerSurfaceColor))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(uiColor: EcosysTheme.dangerLineColor), lineWidth: 1)
            }
            .ecosysFullWidth(fillsWidth)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - Haptics

/// Haptic feedback shared by the app and the Share Extension.
@MainActor
enum EcosysHaptics {
    /// Light tap for buttons, device selection and secondary actions.
    static func tap() {
        impact(.light)
    }

    /// Stronger impact for actions that start a transfer.
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    /// Success, warning and error feedback for transfer outcomes.
    static func success() { notification(.success) }
    static func warning() { notification(.warning) }
    static func error() { notification(.error) }

    private static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(type)
    }
}
