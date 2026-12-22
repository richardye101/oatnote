import AppKit
import SwiftUI

/// Native SwiftUI design tokens & reusable components ported directly from ZDS
/// (`zds/src/styles/primitives` + `zds/src/styles/semantic`), supporting macOS Light & Dark Mode.
enum ZDS {

    // MARK: - Primitive RGB Helpers

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, alpha: Double = 1.0) -> NSColor {
        NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: alpha)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? dark : light
        })
    }

    // MARK: - Primitive Scales (exact ZDS values)

    enum Palette {
        static let white = rgb(255, 255, 255)
        static let black = rgb(0, 0, 0)

        static let blue50  = rgb(230, 239, 254)
        static let blue100 = rgb(179, 209, 253)
        static let blue200 = rgb(128, 179, 251)
        static let blue500 = rgb(0, 82, 215)
        static let blue600 = rgb(0, 68, 176)
        static let blue700 = rgb(0, 54, 137)
        static let blue900 = rgb(0, 26, 60)

        static let violet100 = rgb(237, 233, 254)
        static let violet200 = rgb(221, 214, 254)
        static let violet600 = rgb(124, 58, 237)
        static let violet700 = rgb(109, 40, 217)
        static let violet900 = rgb(76, 29, 149)

        static let green100 = rgb(220, 252, 231)
        static let green200 = rgb(187, 247, 208)
        static let green500 = rgb(34, 197, 94)
        static let green600 = rgb(22, 163, 74)
        static let green700 = rgb(21, 128, 61)
        static let green800 = rgb(22, 101, 52)
        static let green900 = rgb(20, 83, 45)

        static let amber100 = rgb(254, 243, 199)
        static let amber200 = rgb(253, 230, 138)
        static let amber500 = rgb(245, 158, 11)
        static let amber600 = rgb(217, 119, 6)
        static let amber800 = rgb(146, 64, 14)
        static let amber900 = rgb(120, 53, 15)

        static let red100 = rgb(254, 226, 226)
        static let red200 = rgb(254, 202, 202)
        static let red500 = rgb(239, 68, 68)
        static let red600 = rgb(220, 38, 38)
        static let red700 = rgb(185, 28, 28)
        static let red800 = rgb(153, 27, 27)
        static let red900 = rgb(127, 29, 29)

        static let sky100 = rgb(219, 234, 254)
        static let sky200 = rgb(191, 219, 254)
        static let sky600 = rgb(37, 99, 235)
        static let sky800 = rgb(30, 64, 175)
        static let sky900 = rgb(30, 58, 138)

        static let slate50  = rgb(248, 250, 252)
        static let slate100 = rgb(241, 245, 249)
        static let slate200 = rgb(226, 232, 240)
        static let slate300 = rgb(203, 213, 225)
        static let slate400 = rgb(148, 163, 184)
        static let slate500 = rgb(100, 116, 139)
        static let slate600 = rgb(71, 85, 105)
        static let slate700 = rgb(51, 65, 85)
        static let slate800 = rgb(30, 41, 59)
        static let slate850 = rgb(23, 32, 51)
        static let slate900 = rgb(15, 23, 42)
    }

    // MARK: - Semantic Color Tokens (Light & Dark Mode)

    static let surfaceBase   = dynamic(light: Palette.slate50, dark: Palette.slate900)
    static let surfaceRaised = dynamic(light: Palette.white, dark: Palette.slate850)
    static let surfaceMuted  = dynamic(light: Palette.slate100, dark: Palette.slate800)
    static let surfaceHover  = dynamic(light: Palette.slate100, dark: Palette.slate700)
    static let surfaceActive = dynamic(light: Palette.slate200, dark: Palette.slate600)

    static let borderDefault = dynamic(light: Palette.slate200, dark: Palette.slate700)
    static let borderSubtle  = dynamic(light: Palette.slate100, dark: Palette.slate800)
    static let borderStrong  = dynamic(light: Palette.slate300, dark: Palette.slate600)

    static let textPrimary   = dynamic(light: Palette.slate900, dark: Palette.slate50)
    static let textSecondary = dynamic(light: Palette.slate700, dark: Palette.slate300)
    static let textMuted     = dynamic(light: Palette.slate500, dark: Palette.slate400)
    static let textDisabled  = dynamic(light: Palette.slate400, dark: Palette.slate500)

    static let actionPrimary       = dynamic(light: Palette.blue500, dark: Palette.blue500)
    static let actionPrimaryHover  = dynamic(light: Palette.blue600, dark: Palette.blue600)
    static let actionPrimarySubtle = dynamic(light: Palette.blue50, dark: Palette.blue900)
    static let actionPrimaryText   = dynamic(light: Palette.blue700, dark: Palette.blue200)

    static let actionSuccess       = dynamic(light: Palette.green600, dark: Palette.green600)
    static let actionSuccessHover  = dynamic(light: Palette.green700, dark: Palette.green700)
    static let actionSuccessSubtle = dynamic(light: Palette.green100, dark: Palette.green900)
    static let actionSuccessText   = dynamic(light: Palette.green800, dark: Palette.green200)

    static let actionDanger        = dynamic(light: Palette.red600, dark: Palette.red600)
    static let actionDangerHover   = dynamic(light: Palette.red700, dark: Palette.red700)
    static let actionDangerSubtle  = dynamic(light: Palette.red100, dark: Palette.red900)
    static let actionDangerText    = dynamic(light: Palette.red800, dark: Palette.red200)

    static let actionWarning       = dynamic(light: Palette.amber600, dark: Palette.amber500)
    static let actionWarningSubtle = dynamic(light: Palette.amber100, dark: Palette.amber900)
    static let actionWarningText   = dynamic(light: Palette.amber800, dark: Palette.amber200)

    // Search highlights: every match gets the marker color; the line you're on gets a soft row tint.
    static let searchMatchNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? Palette.amber800.withAlphaComponent(0.85)
            : Palette.amber200
    }
    static let searchMatch = Color(nsColor: searchMatchNS)
    static let searchCurrentRow = dynamic(light: Palette.amber100, dark: Palette.amber900.withAlphaComponent(0.55))

    static let accentSubtle = dynamic(light: Palette.violet100, dark: Palette.violet900)
    static let accentText   = dynamic(light: Palette.violet700, dark: Palette.violet200)

    static let infoSubtle = dynamic(light: Palette.sky100, dark: Palette.sky900)
    static let infoText   = dynamic(light: Palette.sky800, dark: Palette.sky200)

    // MARK: - Spacing Scale (ZDS)

    enum Space {
        static let xxs: CGFloat = 4
        static let xs: CGFloat = 6
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
    }

    // MARK: - Radius Scale (ZDS)

    enum Radius {
        static let sm: CGFloat = 4
        static let md: CGFloat = 6
        static let lg: CGFloat = 8
        static let xl: CGFloat = 12
    }

    // MARK: - Speaker Badge Palette (deterministic per speaker name)

    struct SpeakerTheme {
        let background: Color
        let foreground: Color
    }

    static func speakerTheme(for name: String) -> SpeakerTheme {
        if name == "You" {
            return SpeakerTheme(background: actionPrimarySubtle, foreground: actionPrimaryText)
        }
        let themes: [SpeakerTheme] = [
            SpeakerTheme(background: accentSubtle, foreground: accentText),
            SpeakerTheme(background: infoSubtle, foreground: infoText),
            SpeakerTheme(background: actionSuccessSubtle, foreground: actionSuccessText),
            SpeakerTheme(background: actionWarningSubtle, foreground: actionWarningText),
            SpeakerTheme(background: actionDangerSubtle, foreground: actionDangerText)
        ]
        let hash = abs(name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
        return themes[hash % themes.count]
    }
}

// MARK: - Press Scale Button Style (better-ui: scales to 0.96 over 150ms easeOut)

struct ZDSPressStyle: ButtonStyle {
    var enabled: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(enabled && configuration.isPressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - ZDS Button

enum ZDSButtonVariant {
    case primary
    case success
    case danger
    case neutral
    case ghost
}

struct ZDSButton: View {
    let title: String?
    let systemImage: String?
    var variant: ZDSButtonVariant = .neutral
    var opticalPlayNudge: Bool = false
    var isDisabled: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @State private var isHovering = false

    init(
        _ title: String? = nil,
        systemImage: String? = nil,
        variant: ZDSButtonVariant = .neutral,
        opticalPlayNudge: Bool = false,
        isDisabled: Bool = false,
        helpText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.variant = variant
        self.opticalPlayNudge = opticalPlayNudge
        self.isDisabled = isDisabled
        self.helpText = helpText
        self.action = action
    }

    private var foregroundColor: Color {
        switch variant {
        case .primary, .success, .danger:
            return .white
        case .neutral:
            return ZDS.textPrimary
        case .ghost:
            return isHovering ? ZDS.textPrimary : ZDS.textMuted
        }
    }

    private var backgroundColor: Color {
        switch variant {
        case .primary:
            return isHovering ? ZDS.actionPrimaryHover : ZDS.actionPrimary
        case .success:
            return isHovering ? ZDS.actionSuccessHover : ZDS.actionSuccess
        case .danger:
            return isHovering ? ZDS.actionDangerHover : ZDS.actionDanger
        case .neutral:
            return isHovering ? ZDS.surfaceActive : ZDS.surfaceMuted
        case .ghost:
            return isHovering ? ZDS.surfaceHover : .clear
        }
    }

    private var borderColor: Color {
        switch variant {
        case .neutral:
            return ZDS.borderDefault
        default:
            return .clear
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: title == nil ? .medium : .semibold))
                        .offset(x: opticalPlayNudge ? 1 : 0)
                }
                if let title {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                }
            }
            .foregroundStyle(foregroundColor)
            // Optical alignment (better-ui): 2pt less padding on the leading icon side when paired with text
            .padding(.leading, (systemImage != nil && title != nil) ? 9 : (title == nil ? 7 : 11))
            .padding(.trailing, title == nil ? 7 : 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                    .fill(backgroundColor)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ZDS.Radius.md, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 0.75)
            )
        }
        .buttonStyle(ZDSPressStyle(enabled: !isDisabled))
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1.0)
        .onHover { isHovering = $0 }
        .help(helpText ?? "")
    }
}

// MARK: - ZDS Feedback Status Badge

enum ZDSBadgeTone {
    case success
    case danger
    case warning
    case info
    case neutral
}

struct ZDSStatusBadge: View {
    let text: String
    var systemImage: String? = nil
    var showDot: Bool = false
    var tone: ZDSBadgeTone = .neutral

    private var background: Color {
        switch tone {
        case .success: return ZDS.actionSuccessSubtle
        case .danger: return ZDS.actionDangerSubtle
        case .warning: return ZDS.actionWarningSubtle
        case .info: return ZDS.infoSubtle
        case .neutral: return ZDS.surfaceMuted
        }
    }

    private var foreground: Color {
        switch tone {
        case .success: return ZDS.actionSuccessText
        case .danger: return ZDS.actionDangerText
        case .warning: return ZDS.actionWarningText
        case .info: return ZDS.infoText
        case .neutral: return ZDS.textSecondary
        }
    }

    private var dotColor: Color {
        switch tone {
        case .success: return ZDS.actionSuccess
        case .danger: return ZDS.actionDanger
        case .warning: return ZDS.actionWarning
        case .info: return ZDS.actionPrimary
        case .neutral: return ZDS.textMuted
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .fixedSize()
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(background))
    }
}
