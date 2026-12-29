import SwiftUI
import UIKit

/// Adaptive colours shared by the app and the Share Extension.
///
/// Every colour resolves from the current interface style, so the app, the
/// Filesheet and the transfer views follow the system light or dark appearance.
enum EcosysTheme {
    // Text and accents.
    static let ink = Color(uiColor: inkColor)
    static let blue = Color(uiColor: blueColor)
    static let green = Color(uiColor: greenColor)
    static let orange = Color(uiColor: orangeColor)

    // Screen background gradient.
    static let backgroundGradient = [
        Color(uiColor: backgroundTopColor),
        Color(uiColor: backgroundMiddleColor),
        Color(uiColor: backgroundBottomColor)
    ]

    // Translucent fills and strokes on top of glass and material surfaces.
    static let cardFill = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.white.withAlphaComponent(0.45)
    })
    static let cardFillStrong = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.14)
            : UIColor.white.withAlphaComponent(0.65)
    })
    static let glassStroke = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.20)
            : UIColor.white.withAlphaComponent(0.55)
    })

    // Filled primary buttons keep their brand colours in both appearances so
    // that white labels stay readable.
    static let primaryButtonSolid = Color(red: 0.20, green: 0.48, blue: 0.82)
    static let primaryButtonGradient = [
        primaryButtonSolid,
        Color(red: 0.13, green: 0.38, blue: 0.70)
    ]
    static let sendButtonGradient = [
        Color(red: 0.13, green: 0.55, blue: 0.43),
        Color(red: 0.10, green: 0.42, blue: 0.37)
    ]
    static let disabledButtonGradient = [
        Color(red: 0.55, green: 0.62, blue: 0.60),
        Color(red: 0.45, green: 0.53, blue: 0.51)
    ]

    // UIKit colours for the Share Extension import screen.
    static var inkColor: UIColor { dynamic(light: (0.08, 0.16, 0.23), dark: (0.91, 0.95, 0.99)) }
    static var blueColor: UIColor { dynamic(light: (0.20, 0.48, 0.82), dark: (0.45, 0.72, 1.00)) }
    static var backgroundTopColor: UIColor { dynamic(light: (0.89, 0.94, 0.98), dark: (0.04, 0.07, 0.12)) }
    static var backgroundMiddleColor: UIColor { dynamic(light: (0.91, 0.96, 0.93), dark: (0.05, 0.10, 0.14)) }
    static var backgroundBottomColor: UIColor { dynamic(light: (0.96, 0.95, 0.91), dark: (0.09, 0.09, 0.12)) }
    static var importBackgroundColor: UIColor { dynamic(light: (0.93, 0.96, 0.98), dark: (0.04, 0.07, 0.11)) }

    private static var greenColor: UIColor { dynamic(light: (0.15, 0.65, 0.46), dark: (0.32, 0.84, 0.62)) }
    private static var orangeColor: UIColor { dynamic(light: (0.86, 0.48, 0.12), dark: (1.00, 0.68, 0.32)) }

    private static func dynamic(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> UIColor {
        UIColor { traits in
            let components = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: components.0, green: components.1, blue: components.2, alpha: 1)
        }
    }
}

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
