import SwiftUI
import OmniVoiceCore

struct OmniGlassCard<Content: View>: View {
    let theme: OmniVoiceTheme
    var cornerRadius: CGFloat = 14
    var strong: Bool = false
    var interactive: Bool = false
    var padding: CGFloat = 14
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let effectiveRadius = theme.look.cardRadius(forRequested: cornerRadius)
        let shape = RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
        let accent = Color(themeColor: theme.resolvedPalette(for: colorScheme).accentText)

        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fontDesign(theme.look.bodyFontDesign)
            .themeSurface(theme, cornerRadius: effectiveRadius, strong: strong, interactive: interactive)
            .overlay {
                if theme.look == .liquidGlass {
                    shape.stroke(
                        accent.opacity(colorScheme == .dark ? (strong ? 0.24 : 0.14) : (strong ? 0.22 : 0.14)),
                        lineWidth: 0.75
                    )
                }
            }
    }
}

struct OmniStatusPill: View {
    let title: String
    let tint: Color
    var systemImage: String? = nil
    var pulsing: Bool = false
    var theme: OmniVoiceTheme? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let cornerRadius = theme?.look.pillRadius ?? 999
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let useGlass = theme?.look.usesGlassMaterial ?? true
        let borderWidth = theme?.look.strokeWidth ?? 0.75

        HStack(spacing: 5) {
            if pulsing {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                    .overlay {
                        Circle()
                            .stroke(tint.opacity(0.35), lineWidth: 2)
                            .frame(width: 10, height: 10)
                    }
            } else if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
            }

            Text(title)
                .font(.caption2.weight(.semibold))
                .fontDesign(theme?.look.bodyFontDesign ?? .default)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .modifier(OmniPillLookModifier(
            tint: tint,
            shape: shape,
            useGlass: useGlass,
            borderWidth: borderWidth,
            isDark: colorScheme == .dark
        ))
    }
}

struct OmniKeycapBadge: View {
    let shortcut: String
    let theme: OmniVoiceTheme

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let radius = min(6, max(2, theme.look.pillRadius))
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let accent = Color(themeColor: theme.resolvedPalette(for: colorScheme).accentText)

        Text(shortcut)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(accent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                shape.fill(accent.opacity(colorScheme == .dark ? 0.14 : 0.10))
            )
            .overlay {
                shape.stroke(accent.opacity(theme.look == .brutalistInk ? 0.80 : 0.28), lineWidth: theme.look.strokeWidth)
            }
    }
}

struct OmniWorkspaceTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let theme: OmniVoiceTheme
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let effectiveRadius = theme.look.cardRadius(forRequested: 12)
        let shape = RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
        let accent = Color(themeColor: theme.resolvedPalette(for: colorScheme).accentText)
        let iconRadius = min(13, max(3, theme.look.pillRadius))

        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accent)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: iconRadius, style: .continuous)
                            .fill(accent.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    )

                Text(title)
                    .font(.caption.weight(.semibold))
                    .fontDesign(theme.look.headerFontDesign)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.caption2)
                    .fontDesign(theme.look.bodyFontDesign)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .themeSurface(theme, cornerRadius: effectiveRadius, strong: false, interactive: true)
            .overlay {
                if theme.look == .liquidGlass {
                    shape.stroke(
                        accent.opacity(isHovered ? 0.42 : 0.16),
                        lineWidth: isHovered ? 1 : 0.75
                    )
                } else if theme.look == .omniGlass && isHovered {
                    shape.stroke(
                        accent.opacity(colorScheme == .dark ? 0.65 : 0.55),
                        lineWidth: 1.0
                    )
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHovered = hovering
            }
        }
    }
}

private struct OmniPillLookModifier<S: InsettableShape>: ViewModifier {
    let tint: Color
    let shape: S
    let useGlass: Bool
    let borderWidth: CGFloat
    let isDark: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if useGlass, #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(tint.opacity(0.08)), in: shape)
                .overlay {
                    shape.stroke(tint.opacity(isDark ? 0.28 : 0.24), lineWidth: borderWidth)
                }
        } else {
            content
                .background(tint.opacity(isDark ? 0.16 : 0.11), in: shape)
                .overlay {
                    shape.stroke(tint.opacity(0.35), lineWidth: borderWidth)
                }
        }
    }
}

/// High-contrast prominent button style that renders crisp white text over a solid tinted
/// rounded rectangle without losing foreground legibility inside macOS 26 `.glassEffect(...)`
/// containers (where native `.buttonStyle(.borderedProminent)` can composite labels invisibly).
struct OmniProminentButtonStyle: ButtonStyle {
    enum Size {
        case mini
        case small
        case regular

        var horizontalPadding: CGFloat {
            switch self {
            case .mini: return 8
            case .small: return 11
            case .regular: return 14
            }
        }

        var verticalPadding: CGFloat {
            switch self {
            case .mini: return 3.5
            case .small: return 5
            case .regular: return 7
            }
        }

        var font: Font {
            switch self {
            case .mini: return .caption2.weight(.semibold)
            case .small: return .caption.weight(.semibold)
            case .regular: return .callout.weight(.semibold)
            }
        }

        var cornerRadius: CGFloat {
            switch self {
            case .mini: return 6
            case .small: return 7
            case .regular: return 9
            }
        }
    }

    var tint: Color
    var size: Size = .small

    func makeBody(configuration: Configuration) -> some View {
        OmniProminentButtonBody(
            configuration: configuration,
            tint: tint,
            size: size
        )
    }
}

private struct OmniProminentButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let tint: Color
    let size: OmniProminentButtonStyle.Size

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
        let fillOpacity: Double = !isEnabled ? 0.42 : (configuration.isPressed ? 0.78 : (isHovered ? 0.96 : 0.88))

        configuration.label
            .font(size.font)
            .foregroundStyle(Color.white.opacity(isEnabled ? 0.98 : 0.72))
            .lineLimit(1)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .background {
                shape.fill(tint.opacity(fillOpacity))
            }
            .overlay {
                shape.stroke(Color.white.opacity(isHovered ? 0.28 : 0.16), lineWidth: 0.75)
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

/// High-contrast secondary bordered button style that stays crisp and readable inside
/// macOS 26 `.glassEffect(...)` and Liquid Glass cards in both dark and light appearances.
struct OmniSecondaryButtonStyle: ButtonStyle {
    var size: OmniProminentButtonStyle.Size = .small

    func makeBody(configuration: Configuration) -> some View {
        OmniSecondaryButtonBody(configuration: configuration, size: size)
    }
}

/// Type-erased wrapper so views can switch cleanly between prominent and secondary button styles.
struct AnyButtonStyle: ButtonStyle {
    private let builder: (Configuration) -> AnyView

    init<S: ButtonStyle>(_ style: S) {
        self.builder = { configuration in
            AnyView(style.makeBody(configuration: configuration))
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        builder(configuration)
    }
}

private struct OmniSecondaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let size: OmniProminentButtonStyle.Size

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size.cornerRadius, style: .continuous)
        let baseFill: Color = colorScheme == .dark ? .white : .black
        let fillOpacity: Double = !isEnabled
            ? 0.06
            : (configuration.isPressed ? 0.22 : (isHovered ? 0.18 : 0.12))
        let strokeOpacity: Double = !isEnabled ? 0.10 : (isHovered ? 0.34 : 0.22)

        configuration.label
            .font(size.font)
            .foregroundStyle(Color.primary.opacity(isEnabled ? 0.94 : 0.42))
            .lineLimit(1)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .background {
                shape.fill(baseFill.opacity(fillOpacity))
            }
            .overlay {
                shape.stroke(baseFill.opacity(strokeOpacity), lineWidth: 0.85)
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { hovering in
                isHovered = hovering
            }
    }
}

/// Compact `?` help badge: hover for a one-line tooltip, click to open a plain-English
/// popover explaining what a model, section, or control does.
struct OmniHelpPopoverButton: View {
    let title: String
    let shortTip: String
    let detail: String
    var bullets: [String] = []

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isHovered || isPresented ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(shortTip)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.callout.weight(.semibold))
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !bullets.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(bullets, id: \.self) { bullet in
                            HStack(alignment: .top, spacing: 6) {
                                Text("•")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                                Text(bullet)
                                    .font(.caption2)
                                    .foregroundStyle(.primary.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .frame(width: 310, alignment: .leading)
        }
    }
}

enum OmniTimestampFormatter {
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, h:mm a"
        return formatter
    }()

    static func relativeLabel(for date: Date, fallback: String) -> String {
        guard date > .distantPast else { return fallback }
        let now = Date()
        let delta = now.timeIntervalSince(date)
        if delta < 45 {
            return "Just now"
        } else if delta < 3600 {
            let mins = max(1, Int((delta / 60).rounded()))
            return "\(mins)m ago"
        } else if Calendar.current.isDateInToday(date) {
            return timeFormatter.string(from: date)
        } else {
            return dateTimeFormatter.string(from: date)
        }
    }
}
